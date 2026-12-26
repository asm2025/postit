//! Opt-in live tests against a real Discord webhook.
//!
//! THIS POSTS FOR REAL. It runs only with `POSTIT_LIVE_TESTS=1`, reading
//! `POSTIT_DISCORD_WEBHOOK`. It posts each format, a post mentioning `@everyone`, a silent
//! post, 2,000 emoji, and files totaling just under and just over 25 MB, printing each link
//! or refusal for a person to judge in Discord.
#![allow(
    clippy::unwrap_used,
    clippy::panic,
    clippy::expect_used,
    clippy::too_many_lines,
    clippy::type_complexity
)]

mod common;

use std::collections::BTreeMap;

use async_trait::async_trait;
use bytes::Bytes;
use postit_agent_discord::{DiscordAgent, DiscordConfig};
use postit_agent_kit::testkit::TestContext;
use postit_core::{
    Agent, AgentClient, AgentError, CredentialFields, Credentials, DeliveryId, MediaAsset,
    MediaAssetId, MediaAssetState, MediaItem, MediaKind, PostKind, PublishMode, PublishOutcome,
    PublishProgress, PublishRequest, UserId, Variant,
};
use secrecy::SecretString;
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

fn fields(url: &str) -> CredentialFields {
    let secret = BTreeMap::from([("webhook_url".to_owned(), SecretString::from(url.to_owned()))]);
    CredentialFields::from_parts(Map::new(), secret)
}

fn png(shade: u8) -> Vec<u8> {
    let img = image::RgbaImage::from_pixel(64, 64, image::Rgba([shade, 180, 40, 255]));
    let mut out = std::io::Cursor::new(Vec::new());
    img.write_to(&mut out, image::ImageFormat::Png).unwrap();
    out.into_inner()
}

fn asset(kind: MediaKind, mime: &str, bytes: u64) -> MediaAsset {
    MediaAsset {
        id: MediaAssetId::from_uuid(Uuid::now_v7()),
        owner_id: UserId::from_uuid(Uuid::now_v7()),
        kind,
        mime: mime.to_owned(),
        bytes,
        width: Some(64),
        height: Some(64),
        duration_ms: None,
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
}

impl Live {
    async fn connect() -> Option<Self> {
        if std::env::var("POSTIT_LIVE_TESTS").as_deref() != Ok("1") {
            return None;
        }
        let url = std::env::var("POSTIT_DISCORD_WEBHOOK").expect("POSTIT_DISCORD_WEBHOOK");
        let fields = fields(&url);
        let test = TestContext::new().with_credentials(Credentials::Fields(fields.clone()));
        let agent = DiscordAgent::new(DiscordConfig::new(
            Url::parse("https://api.example.com/").unwrap(),
        ));
        let found = agent
            .verify_credentials(&test.check_context(Value::Null), &fields)
            .await
            .unwrap();
        let target = found.accounts[0].remote_id.clone();
        let client = agent
            .create_client(test.agent_context(Value::Null))
            .unwrap();
        client
            .account_info(&common::account(&target))
            .await
            .unwrap();
        Some(Self {
            test,
            client,
            target,
        })
    }

    fn store(&self, kind: MediaKind, mime: &str, bytes: &[u8]) -> MediaAsset {
        let a = asset(kind, mime, bytes.len() as u64);
        self.test
            .media_store
            .insert_owned(a.owner_id, a.id, Bytes::copy_from_slice(bytes));
        a
    }

    fn store_shared(&self, mime: &str, bytes: &Bytes) -> MediaAsset {
        let a = asset(MediaKind::Image, mime, bytes.len() as u64);
        self.test
            .media_store
            .insert_owned(a.owner_id, a.id, bytes.clone());
        a
    }

    async fn send(
        &self,
        text: &str,
        media: &[MediaAsset],
        options: Map<String, Value>,
    ) -> Result<Option<String>, String> {
        let variant = Variant {
            target: common::account(&self.target),
            kind: PostKind::Post,
            text: text.to_owned(),
            media: media
                .iter()
                .map(|a| MediaItem {
                    asset: a.id,
                    alt_text: None,
                })
                .collect(),
            link: None,
            tags: Vec::new(),
            disclose_ai_generated: false,
            reply_to: None,
            email: None,
            options,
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
                    idempotency_key: DeliveryId::from_uuid(Uuid::now_v7()),
                    formats: &[],
                    earlier_attempt: None,
                    known_posts: &[],
                },
                &NoCancel,
            )
            .await
            .map_err(|err| format!("{err:?}"))?;
        match outcome {
            PublishOutcome::Published(receipt) => Ok(receipt.remote_url.map(|u| u.to_string())),
            other => Err(format!("{other:?}")),
        }
    }
}

#[tokio::test]
#[ignore = "posts to a real Discord channel; set POSTIT_LIVE_TESTS=1"]
async fn live_formats() {
    let Some(live) = Live::connect().await else {
        return;
    };
    let image = live.store(MediaKind::Image, "image/png", &png(10));
    let image2 = live.store(MediaKind::Image, "image/png", &png(120));
    let video = live.store(MediaKind::Video, "video/mp4", MP4);
    let silent = Map::from_iter([("silent".to_owned(), json!(true))]);
    let cases: Vec<(&str, String, Vec<MediaAsset>, Map<String, Value>)> = vec![
        (
            "text",
            "postit live test: text".to_owned(),
            vec![],
            Map::new(),
        ),
        (
            "image",
            "postit live test: image".to_owned(),
            vec![image.clone()],
            Map::new(),
        ),
        (
            "video",
            "postit live test: video".to_owned(),
            vec![video],
            Map::new(),
        ),
        (
            "carousel",
            "postit live test: carousel".to_owned(),
            vec![image.clone(), image2.clone()],
            Map::new(),
        ),
        (
            "everyone",
            "@everyone postit live test: mentions must not notify".to_owned(),
            vec![],
            Map::new(),
        ),
        (
            "silent",
            "postit live test: silent".to_owned(),
            vec![],
            silent,
        ),
        ("2000 emoji", "😀".repeat(2_000), vec![], Map::new()),
    ];
    for (what, text, media, options) in cases {
        match live.send(&text, &media, options).await {
            Ok(link) => println!("{what}: {link:?}"),
            Err(err) => println!("{what}: refused: {err}"),
        }
    }
    // Two files totaling 24.60 MiB (just under 25 MiB) and 25.18 MiB (just over 25 MiB).
    let under = Bytes::from(vec![1_u8; 12_900_000]);
    let over = Bytes::from(vec![2_u8; 13_200_000]);
    let a = live.store_shared("image/png", &under);
    let b = live.store_shared("image/png", &under);
    match live
        .send(
            "postit live test: files just under the limit",
            &[a.clone(), b],
            Map::new(),
        )
        .await
    {
        Ok(link) => println!("just under: {link:?}"),
        Err(err) => println!("just under: refused: {err}"),
    }
    let a = live.store_shared("image/png", &over);
    let b = live.store_shared("image/png", &over);
    match live
        .send(
            "postit live test: files just over the limit",
            &[a, b],
            Map::new(),
        )
        .await
    {
        Ok(link) => println!("just over: {link:?}"),
        Err(err) => println!("just over: refused: {err}"),
    }
}
