//! Opt-in live tests against a real Slack incoming webhook.
//!
//! THIS POSTS FOR REAL. It runs only with `POSTIT_LIVE_TESTS=1`, reading `POSTIT_SLACK_WEBHOOK`
//! and `POSTIT_SLACK_IMAGE_URL` (a public image that stands in for the media host). It first
//! checks the empty-message answer, then posts the cases below and prints each result. Use a
//! test channel: a mistake here notifies everyone in it.
#![allow(
    clippy::unwrap_used,
    clippy::panic,
    clippy::expect_used,
    clippy::too_many_lines,
    clippy::type_complexity
)]

mod common;

use std::sync::Arc;
use std::time::Duration;

use async_trait::async_trait;
use common::fields;
use postit_agent_kit::testkit::TestContext;
use postit_agent_slack::{SlackAgent, SlackConfig};
use postit_core::{
    Agent, AgentClient, AgentError, Credentials, DeliveryId, MediaAsset, MediaAssetId,
    MediaAssetState, MediaError, MediaHost, MediaItem, MediaKind, PostKind, PublishMode,
    PublishOutcome, PublishProgress, PublishRequest, UserId, Variant,
};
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

/// Returns the same public image URL for every asset.
struct FixedHost(Url);

impl MediaHost for FixedHost {
    fn public_url(&self, _asset: &MediaAsset, _ttl: Duration) -> Result<Url, MediaError> {
        Ok(self.0.clone())
    }
}

fn asset(mime: &str) -> MediaAsset {
    MediaAsset {
        id: MediaAssetId::from_uuid(Uuid::now_v7()),
        owner_id: UserId::from_uuid(Uuid::now_v7()),
        kind: MediaKind::Image,
        mime: mime.to_owned(),
        bytes: 100,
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
    client: Box<dyn AgentClient>,
    target: String,
}

impl Live {
    async fn connect() -> Option<Self> {
        if std::env::var("POSTIT_LIVE_TESTS").as_deref() != Ok("1") {
            return None;
        }
        let url = std::env::var("POSTIT_SLACK_WEBHOOK").expect("POSTIT_SLACK_WEBHOOK");
        let image_url = std::env::var("POSTIT_SLACK_IMAGE_URL").expect("POSTIT_SLACK_IMAGE_URL");
        let channel =
            std::env::var("POSTIT_SLACK_CHANNEL").unwrap_or_else(|_| "postit-live".to_owned());
        let fields = fields(&url, &channel);
        let test = TestContext::new().with_credentials(Credentials::Fields(fields.clone()));
        let agent = SlackAgent::new(SlackConfig::default());
        match agent
            .verify_credentials(&test.check_context(Value::Null), &fields)
            .await
        {
            Ok(found) => {
                let target = found.accounts[0].remote_id.clone();
                let mut ctx = test.agent_context(Value::Null);
                ctx.media_host = Arc::new(FixedHost(Url::parse(&image_url).unwrap()));
                let client = agent.create_client(ctx).unwrap();
                Some(Self { client, target })
            }
            Err(err) => {
                println!("empty-message check failed; stopping: {err:?}");
                None
            }
        }
    }

    async fn send(
        &self,
        text: &str,
        media: &[MediaAsset],
        alt: Option<&str>,
        options: Map<String, Value>,
    ) -> Result<String, String> {
        let variant = Variant {
            target: common::account(&self.target),
            kind: PostKind::Post,
            text: text.to_owned(),
            media: media
                .iter()
                .map(|a| MediaItem {
                    asset: a.id,
                    alt_text: alt.map(str::to_owned),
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
        Ok(match outcome {
            PublishOutcome::Published(_) => "published (Slack gives no link)".to_owned(),
            other => format!("{other:?}"),
        })
    }
}

#[tokio::test]
#[ignore = "posts to a real Slack channel; set POSTIT_LIVE_TESTS=1"]
async fn live_formats() {
    let Some(live) = Live::connect().await else {
        return;
    };
    let one = asset("image/jpeg");
    let three = [asset("image/png"), asset("image/png"), asset("image/png")];
    let no_preview = Map::from_iter([("no_link_preview".to_owned(), json!(true))]);
    let mentions = "<!channel> @here @channel *bold* postit live test";
    let cases: Vec<(
        &str,
        String,
        Vec<MediaAsset>,
        Option<&str>,
        Map<String, Value>,
    )> = vec![
        (
            "mentions and bold",
            mentions.to_owned(),
            vec![],
            None,
            Map::new(),
        ),
        (
            "4000 characters",
            "a".repeat(4_000),
            vec![],
            None,
            Map::new(),
        ),
        (
            "one image",
            "postit live test: one image".to_owned(),
            vec![one.clone()],
            None,
            Map::new(),
        ),
        (
            "three images",
            "postit live test: three images".to_owned(),
            three.to_vec(),
            None,
            no_preview.clone(),
        ),
        (
            "image with mentions and URL",
            format!("{mentions} https://example.com/a?b=1&c=2"),
            vec![one.clone()],
            Some("a plain caption"),
            Map::new(),
        ),
        (
            "image with mentions only in alt (no text)",
            String::new(),
            vec![one.clone()],
            Some("<!channel> @here @channel @everyone"),
            no_preview,
        ),
    ];
    for (what, text, media, alt, options) in cases {
        match live.send(&text, &media, alt, options).await {
            Ok(result) => println!("{what}: {result}"),
            Err(err) => println!("{what}: refused: {err}"),
        }
    }
}
