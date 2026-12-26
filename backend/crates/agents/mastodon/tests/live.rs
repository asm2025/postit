//! Opt-in live tests against a real Mastodon account.
//!
//! THIS POSTS FOR REAL. It runs only with `POSTIT_LIVE_TESTS=1`, reading
//! `POSTIT_MASTODON_SERVER` and `POSTIT_MASTODON_TOKEN`. It prints the server's version, runs
//! the connect checks and proves they created no status, then posts with follower visibility:
//! text with a link and a mention, a large photo, a video, and a content warning. It sends one
//! key twice in a row. Run it with
//! `cargo test -p postit-agent-mastodon --test live -- --ignored --nocapture`.
#![allow(
    clippy::unwrap_used,
    clippy::expect_used,
    clippy::panic,
    clippy::too_many_lines
)]

mod common;

use std::collections::{BTreeMap, BTreeSet};
use std::sync::Arc;
use std::time::Duration;

use async_trait::async_trait;
use bytes::Bytes;
use image::codecs::jpeg::JpegEncoder;
use image::{ExtendedColorType, RgbImage};
use postit_agent_kit::testkit::{FakeShrinker, TestContext};
use postit_agent_mastodon::{Instance, MastodonAgent, credentials};
use postit_config::HttpSettings;
use postit_core::{
    Agent, AgentClient, AgentError, CredentialFields, Credentials, DeliveryId, HttpHandles,
    MediaAsset, MediaAssetId, MediaAssetState, MediaItem, MediaKind, PostKind, PreparedImage,
    PublishMode, PublishOutcome, PublishProgress, PublishRequest, SystemClock, UserId, Variant,
};
use postit_http::{AddressPolicy, agent_handles, build_client, build_public_client};
use secrecy::{ExposeSecret as _, SecretString};
use serde_json::{Map, Value, json};
use url::Url;
use uuid::Uuid;

struct NoCancel;

#[async_trait]
impl PublishProgress for NoCancel {
    async fn save_container_ref(&self, _container_ref: &str) -> Result<(), AgentError> {
        Ok(())
    }

    fn cancel_requested(&self) -> bool {
        false
    }
}

const MP4: &[u8] = include_bytes!("../../../media/tests/fixtures/landscape.mp4");

type Case = (&'static str, String, Vec<MediaAsset>, Map<String, Value>);

fn fields(server: &str, token: &str) -> CredentialFields {
    let mut plain = Map::new();
    plain.insert("server".to_owned(), Value::String(server.to_owned()));
    let secret = BTreeMap::from([(
        "access_token".to_owned(),
        SecretString::from(token.to_owned()),
    )]);
    CredentialFields::from_parts(plain, secret)
}

fn noisy_rgb(w: u32, h: u32) -> RgbImage {
    const TILE: usize = 256;
    let mut state = 0x9E37_79B9_u32;
    let mut tile = Vec::with_capacity(TILE * TILE * 3);
    for _ in 0..TILE * TILE {
        state ^= state << 13;
        state ^= state >> 17;
        state ^= state << 5;
        let b = state.to_le_bytes();
        tile.extend_from_slice(&[b[0], b[1], b[2]]);
    }
    let row_bytes = usize::try_from(w).unwrap() * 3;
    let mut data = Vec::with_capacity(row_bytes * usize::try_from(h).unwrap());
    for y in 0..usize::try_from(h).unwrap() {
        let row_start = (y % TILE) * TILE * 3;
        let row = &tile[row_start..row_start + TILE * 3];
        let mut remaining = row_bytes;
        while remaining > 0 {
            let take = remaining.min(row.len());
            data.extend_from_slice(&row[..take]);
            remaining -= take;
        }
    }
    RgbImage::from_raw(w, h, data).unwrap()
}

fn encode_jpeg(img: &RgbImage, quality: u8) -> Vec<u8> {
    let mut out = Vec::new();
    JpegEncoder::new_with_quality(&mut out, quality)
        .encode(
            img.as_raw(),
            img.width(),
            img.height(),
            ExtendedColorType::Rgb8,
        )
        .unwrap();
    out
}

fn handles() -> HttpHandles {
    let settings = HttpSettings {
        connect_timeout: Duration::from_secs(10),
        request_timeout: Duration::from_secs(30),
        user_agent: "postit-agent-mastodon-live-test/0".to_owned(),
        extra_ca_files: Vec::new(),
    };
    let standard = build_client(&settings).unwrap();
    let user_hosts = build_public_client(
        &settings,
        AddressPolicy {
            allow_private: true,
        },
    )
    .unwrap();
    let web_pages = postit_http::testkit::build_test_page_client(
        &settings,
        AddressPolicy {
            allow_private: true,
        },
        &[],
        false,
    )
    .unwrap();
    agent_handles(standard, user_hosts, web_pages)
}

async fn get_json(client: &reqwest::Client, url: Url, token: Option<&SecretString>) -> Value {
    let mut request = client.get(url);
    if let Some(token) = token {
        request = request.bearer_auth(token.expose_secret());
    }
    let response = request.send().await.unwrap();
    let status = response.status();
    let text = response.text().await.unwrap();
    assert!(status.is_success(), "GET answered {status}: {text}");
    serde_json::from_str(&text).unwrap()
}

async fn status_ids(
    client: &reqwest::Client,
    origin: &Url,
    token: &SecretString,
    account_id: &str,
) -> BTreeSet<String> {
    let url = Url::parse(&format!(
        "{}/api/v1/accounts/{account_id}/statuses?limit=40",
        origin.as_str().trim_end_matches('/')
    ))
    .unwrap();
    get_json(client, url, Some(token))
        .await
        .as_array()
        .unwrap()
        .iter()
        .filter_map(|status| status["id"].as_str().map(str::to_owned))
        .collect()
}

fn asset(kind: MediaKind, mime: &str, bytes: u64, dims: (u32, u32), ms: Option<u64>) -> MediaAsset {
    MediaAsset {
        id: MediaAssetId::from_uuid(Uuid::now_v7()),
        owner_id: UserId::from_uuid(Uuid::now_v7()),
        kind,
        mime: mime.to_owned(),
        bytes,
        width: Some(dims.0),
        height: Some(dims.1),
        duration_ms: ms,
        sha256: None,
        state: MediaAssetState::Ready,
        derived_from: None,
        animated: false,
    }
}

struct Live {
    test: TestContext,
    client: Box<dyn AgentClient>,
    target: String,
    mention: String,
}

impl Live {
    /// Connects with the token in `POSTIT_MASTODON_TOKEN`. `None` unless `POSTIT_LIVE_TESTS=1`.
    async fn connect() -> Option<Self> {
        if std::env::var("POSTIT_LIVE_TESTS").as_deref() != Ok("1") {
            return None;
        }
        let server = std::env::var("POSTIT_MASTODON_SERVER").expect("POSTIT_MASTODON_SERVER");
        let token = std::env::var("POSTIT_MASTODON_TOKEN").expect("POSTIT_MASTODON_TOKEN");
        let fields = fields(&server, &token);
        let parsed = credentials::parse(&fields).unwrap();
        let http = handles();
        let standard = postit_agent_kit::standard(&http).unwrap().clone();

        // The server's version, read before anything else.
        let instance_url = Url::parse(&format!(
            "{}/api/v2/instance",
            parsed.server.as_str().trim_end_matches('/')
        ))
        .unwrap();
        let instance: Instance =
            serde_json::from_value(get_json(&standard, instance_url, None).await).unwrap();
        println!(
            "Mastodon server version: {} ({})",
            instance.version().unwrap_or("unknown"),
            instance
                .domain()
                .unwrap_or(parsed.server.host_str().unwrap_or("unknown"))
        );

        // The account and its posts before the scope checks.
        let account_url = Url::parse(&format!(
            "{}/api/v1/accounts/verify_credentials",
            parsed.server.as_str().trim_end_matches('/')
        ))
        .unwrap();
        let account = get_json(&standard, account_url, Some(&parsed.access_token)).await;
        let account_id = account["id"].as_str().expect("the account ID").to_owned();
        let before = status_ids(&standard, &parsed.server, &parsed.access_token, &account_id).await;

        let mut test = TestContext::new();
        test.http = http;
        let store = Arc::clone(&test.media_store);
        let shrinker = Arc::new(FakeShrinker::for_store(store));
        // The large photo's smaller copy: well under a small server limit and upright.
        shrinker.set_result(PreparedImage {
            bytes: Bytes::from(encode_jpeg(&noisy_rgb(1000, 750), 80)),
            mime: "image/jpeg".to_owned(),
            width: Some(1000),
            height: Some(750),
        });
        let test = test
            .with_shrinker(shrinker)
            .with_credentials(Credentials::Fields(fields.clone()));
        let agent =
            MastodonAgent::new(Arc::new(SystemClock)).with_poll_interval(Duration::from_secs(1));
        let found = agent
            .verify_credentials(&test.check_context(Value::Null), &fields)
            .await
            .unwrap();
        let discovered = &found.accounts[0];
        let after = status_ids(&standard, &parsed.server, &parsed.access_token, &account_id).await;
        assert_eq!(
            before, after,
            "the connect scope checks created or removed a status"
        );
        println!(
            "scope checks: {} statuses before and after; empty post and upload probes were refused",
            after.len()
        );
        let handle = discovered
            .handle
            .clone()
            .unwrap_or_else(|| discovered.display_name.clone());
        let mention = if handle.starts_with('@') {
            handle
        } else {
            format!("@{handle}")
        };
        let client = agent
            .create_client(test.agent_context(Value::Null))
            .unwrap();
        Some(Self {
            test,
            client,
            target: discovered.remote_id.clone(),
            mention,
        })
    }

    fn store(
        &self,
        kind: MediaKind,
        mime: &str,
        dims: (u32, u32),
        ms: Option<u64>,
        bytes: &[u8],
    ) -> MediaAsset {
        let asset = asset(kind, mime, bytes.len() as u64, dims, ms);
        self.test
            .media_store
            .insert_owned(asset.owner_id, asset.id, Bytes::copy_from_slice(bytes));
        asset
    }

    async fn send(
        &self,
        key: DeliveryId,
        text: &str,
        media: &[MediaAsset],
        options: &Map<String, Value>,
    ) -> Result<Option<String>, String> {
        let variant = Variant {
            target: common::account(&self.target),
            kind: PostKind::Post,
            text: text.to_owned(),
            media: media
                .iter()
                .map(|asset| MediaItem {
                    asset: asset.id,
                    alt_text: None,
                })
                .collect(),
            link: None,
            tags: Vec::new(),
            disclose_ai_generated: false,
            reply_to: None,
            email: None,
            options: options.clone(),
        };
        let outcome = self
            .client
            .publish(
                PublishRequest {
                    variant: &variant,
                    assets: media,
                    mode: PublishMode::Live,
                    native_publish_at: None,
                    container_ref: None,
                    idempotency_key: key,
                    formats: &[],
                    earlier_attempt: None,
                    known_posts: &[],
                },
                &NoCancel,
            )
            .await
            .map_err(|err| format!("{err:?}"))?;
        match outcome {
            PublishOutcome::Published(receipt) => Ok(receipt.remote_url.map(|url| url.to_string())),
            other => Err(format!("{other:?}")),
        }
    }
}

fn private() -> Map<String, Value> {
    let map = json!({"visibility": "private"});
    map.as_object().cloned().unwrap_or_default()
}

#[tokio::test]
#[ignore = "posts to a real Mastodon account; set POSTIT_LIVE_TESTS=1"]
async fn live_formats() {
    let Some(live) = Live::connect().await else {
        return;
    };
    let large_source = encode_jpeg(&noisy_rgb(2000, 1500), 95);
    println!("large photo source: {} bytes", large_source.len());
    let large_photo = live.store(
        MediaKind::Image,
        "image/jpeg",
        (2000, 1500),
        None,
        &large_source,
    );
    let video = live.store(MediaKind::Video, "video/mp4", (320, 240), Some(1_000), MP4);
    let mention_text = format!("postit live test: https://example.com/ {}", live.mention);
    let mut warning = private();
    warning.insert(
        "content_warning".to_owned(),
        Value::String("postit live test warning".to_owned()),
    );
    let cases: Vec<Case> = vec![
        (
            "text with link and mention",
            mention_text,
            vec![],
            private(),
        ),
        (
            "large photo",
            "postit live test: large photo".to_owned(),
            vec![large_photo],
            private(),
        ),
        (
            "video",
            "postit live test: video".to_owned(),
            vec![video],
            private(),
        ),
        (
            "content warning",
            "postit live test: content warning".to_owned(),
            vec![],
            warning,
        ),
    ];
    for (what, text, media, options) in cases {
        let key = DeliveryId::from_uuid(Uuid::now_v7());
        match live.send(key, &text, &media, &options).await {
            Ok(link) => println!("{what}: {link:?}"),
            Err(err) => println!("{what}: refused: {err}"),
        }
    }

    // The same key twice in a row: the second publish returns the first post.
    let key = DeliveryId::from_uuid(Uuid::now_v7());
    let text = "postit live test: same key twice";
    match live.send(key, text, &[], &private()).await {
        Ok(first) => {
            println!("same key, first: {first:?}");
            match live.send(key, text, &[], &private()).await {
                Ok(second) => {
                    println!("same key, second: {second:?}");
                    assert_eq!(second, first, "the same key made a second post");
                }
                Err(err) => println!("same key, second refused: {err}"),
            }
        }
        Err(err) => println!("same key, first refused: {err}"),
    }
}
