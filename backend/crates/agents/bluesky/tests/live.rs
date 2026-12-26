//! Opt-in live tests against a real Bluesky account.
//!
//! THIS POSTS FOR REAL. It runs only with `POSTIT_LIVE_TESTS=1`, reading
//! `POSTIT_BLUESKY_HANDLE` and `POSTIT_BLUESKY_APP_PASSWORD`. It posts a text with a link, a
//! mention, and a tag; a large photo; a GIF under 2 MB; a video; and a link card, printing each
//! post's link. It sends one post with the same key twice and prints the second answer. Run it
//! with `cargo test -p postit-agent-bluesky --test live -- --ignored --nocapture`.
#![allow(
    clippy::unwrap_used,
    clippy::expect_used,
    clippy::panic,
    clippy::too_many_lines
)]

mod common;

use std::collections::BTreeMap;
use std::sync::Arc;

use async_trait::async_trait;
use bytes::Bytes;
use image::codecs::gif::{GifEncoder, Repeat};
use image::codecs::jpeg::JpegEncoder;
use image::{ExtendedColorType, RgbImage, RgbaImage};
use postit_agent_bluesky::BlueskyAgent;
use postit_agent_kit::testkit::{FakeShrinker, TestContext};
use postit_core::{
    Agent, AgentClient, AgentError, CredentialFields, Credentials, DeliveryId, MediaAsset,
    MediaAssetId, MediaAssetState, MediaItem, MediaKind, PostKind, PreparedImage, PublishMode,
    PublishOutcome, PublishProgress, PublishRequest, SystemClock, UserId, Variant,
};
use secrecy::SecretString;
use serde_json::{Map, Value};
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

fn fields(handle: &str, app_password: &str) -> CredentialFields {
    let mut plain = Map::new();
    plain.insert("handle".to_owned(), Value::String(handle.to_owned()));
    let secret = BTreeMap::from([(
        "app_password".to_owned(),
        SecretString::from(app_password.to_owned()),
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

/// A GIF of a few frames, under 2 MB.
fn animated_gif() -> Vec<u8> {
    let mut out = Vec::new();
    {
        let mut encoder = GifEncoder::new(&mut out);
        encoder.set_repeat(Repeat::Infinite).unwrap();
        for shade in [10_u8, 70, 140, 210] {
            encoder
                .encode_frame(image::Frame::new(RgbaImage::from_pixel(
                    160,
                    120,
                    image::Rgba([shade, 120, 200, 255]),
                )))
                .unwrap();
        }
    }
    assert!(out.len() < 2_000_000, "the GIF is too large");
    out
}

fn asset(
    kind: MediaKind,
    mime: &str,
    bytes: u64,
    dims: (u32, u32),
    ms: Option<u64>,
    animated: bool,
) -> MediaAsset {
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
        animated,
    }
}

struct Live {
    test: TestContext,
    client: Box<dyn AgentClient>,
    target: String,
    handle: String,
}

impl Live {
    /// Connects with the app password in `POSTIT_BLUESKY_APP_PASSWORD`. `None` unless
    /// `POSTIT_LIVE_TESTS=1`.
    async fn connect() -> Option<Self> {
        if std::env::var("POSTIT_LIVE_TESTS").as_deref() != Ok("1") {
            return None;
        }
        let handle = std::env::var("POSTIT_BLUESKY_HANDLE").expect("POSTIT_BLUESKY_HANDLE");
        let password =
            std::env::var("POSTIT_BLUESKY_APP_PASSWORD").expect("POSTIT_BLUESKY_APP_PASSWORD");
        let fields = fields(&handle, &password);
        let test = TestContext::new();
        let store = Arc::clone(&test.media_store);
        let shrinker = Arc::new(FakeShrinker::for_store(store));
        // The large photo's smaller copy: well under 2 MB and upright.
        shrinker.set_result(PreparedImage {
            bytes: Bytes::from(encode_jpeg(&noisy_rgb(1000, 750), 80)),
            mime: "image/jpeg".to_owned(),
            width: Some(1000),
            height: Some(750),
        });
        let test = test
            .with_shrinker(shrinker)
            .with_credentials(Credentials::Fields(fields.clone()));
        let agent = BlueskyAgent::new(Arc::new(SystemClock));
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
            handle: handle.trim_start_matches('@').to_owned(),
        })
    }

    fn store(
        &self,
        kind: MediaKind,
        mime: &str,
        dims: (u32, u32),
        ms: Option<u64>,
        animated: bool,
        bytes: &[u8],
    ) -> MediaAsset {
        let a = asset(kind, mime, bytes.len() as u64, dims, ms, animated);
        self.test
            .media_store
            .insert_owned(a.owner_id, a.id, Bytes::copy_from_slice(bytes));
        a
    }

    async fn send(
        &self,
        key: DeliveryId,
        text: &str,
        media: &[MediaAsset],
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
            options: Map::new(),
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
            PublishOutcome::Published(receipt) => Ok(receipt.remote_url.map(|u| u.to_string())),
            other => Err(format!("{other:?}")),
        }
    }
}

#[tokio::test]
#[ignore = "posts to a real Bluesky account; set POSTIT_LIVE_TESTS=1"]
async fn live_formats() {
    let Some(live) = Live::connect().await else {
        return;
    };
    let large_source = encode_jpeg(&noisy_rgb(2000, 1500), 95);
    assert!(
        large_source.len() > 2_000_000,
        "the large photo is only {} bytes",
        large_source.len()
    );
    let large_photo = live.store(
        MediaKind::Image,
        "image/jpeg",
        (2000, 1500),
        None,
        false,
        &large_source,
    );
    let gif = live.store(
        MediaKind::Image,
        "image/gif",
        (160, 120),
        None,
        true,
        &animated_gif(),
    );
    let video = live.store(
        MediaKind::Video,
        "video/mp4",
        (320, 240),
        Some(1_000),
        false,
        MP4,
    );
    let mention_text = format!(
        "postit live test: @{} #postit https://example.com/",
        live.handle
    );
    let cases: Vec<(&str, String, Vec<MediaAsset>)> = vec![
        ("text with link, mention, and tag", mention_text, vec![]),
        (
            "large photo",
            "postit live test: large photo".to_owned(),
            vec![large_photo],
        ),
        (
            "gif under 2 MB",
            "postit live test: gif".to_owned(),
            vec![gif],
        ),
        ("video", "postit live test: video".to_owned(), vec![video]),
        (
            "link card",
            "postit live test: link card https://example.com/".to_owned(),
            vec![],
        ),
    ];
    for (what, text, media) in cases {
        let key = DeliveryId::from_uuid(Uuid::now_v7());
        match live.send(key, &text, &media).await {
            Ok(link) => println!("{what}: {link:?}"),
            Err(err) => println!("{what}: refused: {err}"),
        }
    }

    // The same key twice: the second publish answers with the first post.
    let key = DeliveryId::from_uuid(Uuid::now_v7());
    let text = "postit live test: same key twice";
    match live.send(key, text, &[]).await {
        Ok(first) => {
            println!("same key, first: {first:?}");
            match live.send(key, text, &[]).await {
                Ok(second) => println!("same key, second: {second:?}"),
                Err(err) => println!("same key, second refused: {err}"),
            }
        }
        Err(err) => println!("same key, first refused: {err}"),
    }
}
