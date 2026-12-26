//! Validating and publishing Slack posts.
#![allow(
    clippy::unwrap_used,
    clippy::expect_used,
    clippy::needless_pass_by_value,
    clippy::cloned_ref_to_slice_refs,
    clippy::assigning_clones,
    clippy::panic
)]

mod common;

use std::sync::atomic::{AtomicBool, Ordering};
use std::time::Duration;

use async_trait::async_trait;
use chrono::Utc;
use common::{Fx, WEBHOOK_URL, account, fields};
use postit_agent_kit::testkit::TestContext;
use postit_agent_kit::testkit::responders;
use postit_agent_slack::{SlackAgent, SlackConfig};
use postit_core::{
    Agent, AgentError, Credentials, DeliveryId, MediaAsset, MediaAssetId, MediaAssetState,
    MediaItem, MediaKind, PostKind, PublishMode, PublishOutcome, PublishProgress, PublishRequest,
    ReconcileRequest, RetryClass, UserId, Variant, ViolationCode,
};
use serde_json::{Value, json};
use url::Url;
use uuid::Uuid;
use wiremock::ResponseTemplate;

struct Progress(AtomicBool);

#[async_trait]
impl PublishProgress for Progress {
    async fn save_container_ref(&self, _container_ref: &str) -> Result<(), AgentError> {
        Ok(())
    }

    fn cancel_requested(&self) -> bool {
        self.0.load(Ordering::SeqCst)
    }
}

fn progress() -> Progress {
    Progress(AtomicBool::new(false))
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

fn variant(text: &str, items: &[(MediaAsset, Option<&str>)], options: Value) -> Variant {
    Variant {
        target: account("T12345678/general"),
        kind: PostKind::Post,
        text: text.to_owned(),
        media: items
            .iter()
            .map(|(asset, alt)| MediaItem {
                asset: asset.id,
                alt_text: alt.map(str::to_owned),
            })
            .collect(),
        link: None,
        tags: Vec::new(),
        disclose_ai_generated: false,
        reply_to: None,
        email: None,
        options: options.as_object().cloned().unwrap_or_default(),
    }
}

fn request<'a>(
    variant: &'a Variant,
    assets: &'a [MediaAsset],
    mode: PublishMode,
) -> PublishRequest<'a> {
    PublishRequest {
        variant,
        assets,
        mode,
        native_publish_at: None,
        container_ref: None,
        idempotency_key: DeliveryId::from_uuid(Uuid::nil()),
        formats: &[],
        earlier_attempt: None,
        known_posts: &[],
    }
}

async fn publish(
    fx: &Fx,
    variant: &Variant,
    assets: &[MediaAsset],
) -> Result<PublishOutcome, AgentError> {
    fx.client()
        .publish(request(variant, assets, PublishMode::Live), &progress())
        .await
}

fn ok() -> ResponseTemplate {
    ResponseTemplate::new(200).set_body_string("ok")
}

#[tokio::test]
async fn text_post() {
    let fx = Fx::start(ok()).await;
    let receipt = match publish(&fx, &variant("hello", &[], json!({})), &[])
        .await
        .unwrap()
    {
        PublishOutcome::Published(receipt) => receipt,
        other => panic!("{other:?}"),
    };
    assert_eq!(receipt.remote_id, None);
    assert_eq!(receipt.remote_url, None);

    let requests = fx.server.received_requests().await.unwrap();
    assert_eq!(requests.len(), 1);
    assert_eq!(requests[0].method.as_str(), "POST");
    let body: Value = serde_json::from_slice(&requests[0].body).unwrap();
    assert_eq!(body["text"], "hello");
    assert_eq!(body["unfurl_links"], true);
    assert_eq!(body["unfurl_media"], true);
    assert!(body.get("blocks").is_none());
}

#[tokio::test]
async fn images_are_signed_for_a_year() {
    let fx = Fx::start(ok()).await;
    let first = asset("image/jpeg");
    let second = asset("image/png");
    let items = [(first.clone(), Some("one")), (second.clone(), None)];
    let v = variant("two pictures", &items, json!({}));
    match publish(&fx, &v, &[first.clone(), second.clone()])
        .await
        .unwrap()
    {
        PublishOutcome::Published(_) => {}
        other => panic!("{other:?}"),
    }
    let year = Duration::from_hours(365 * 24);
    assert_eq!(
        fx.ctx.media_host.issued(),
        vec![(first.id, year), (second.id, year)]
    );
    let requests = fx.server.received_requests().await.unwrap();
    let body: Value = serde_json::from_slice(&requests[0].body).unwrap();
    let image_blocks: Vec<_> = body["blocks"]
        .as_array()
        .unwrap()
        .iter()
        .filter(|b| b["type"] == "image")
        .collect();
    assert_eq!(image_blocks.len(), 2);
    assert!(
        image_blocks[0]["image_url"]
            .as_str()
            .unwrap()
            .starts_with("https://media.test/")
    );
    assert_eq!(image_blocks[0]["alt_text"], "one");
    assert_eq!(image_blocks[1]["alt_text"], "Image");
}

#[tokio::test]
async fn body_must_be_ok() {
    let cases = [
        (
            "other body",
            ResponseTemplate::new(200).set_body_string("nope"),
        ),
        ("500", ResponseTemplate::new(500).set_body_string("oops")),
        ("dropped", responders::dropped()),
    ];
    for (label, template) in cases {
        let fx = Fx::start(template).await;
        let err = publish(&fx, &variant("hello", &[], json!({})), &[])
            .await
            .unwrap_err();
        assert_eq!(err.retry_class(), RetryClass::Ambiguous, "{label}: {err:?}");
        assert!(
            matches!(err, AgentError::OutcomeUnknown { .. }),
            "{label}: {err:?}"
        );
        let requests = fx.server.received_requests().await.unwrap();
        assert_eq!(requests.len(), 1, "{label}");
    }
}

#[tokio::test]
async fn dry_run_makes_no_call() {
    let fx = Fx::start(ok()).await;
    let v = variant("hello", &[], json!({}));
    let outcome = fx
        .client()
        .publish(request(&v, &[], PublishMode::DryRun), &progress())
        .await
        .unwrap();
    assert!(
        matches!(outcome, PublishOutcome::Simulated { .. }),
        "{outcome:?}"
    );
    assert!(fx.server.received_requests().await.unwrap().is_empty());
}

#[tokio::test]
async fn cancel_before_send_posts_nothing() {
    let fx = Fx::start(ok()).await;
    let v = variant("hello", &[], json!({}));
    let err = fx
        .client()
        .publish(
            request(&v, &[], PublishMode::Live),
            &Progress(AtomicBool::new(true)),
        )
        .await
        .unwrap_err();
    assert_eq!(err, AgentError::Canceled);
    assert!(fx.server.received_requests().await.unwrap().is_empty());
}

#[tokio::test]
async fn missing_asset_posts_nothing() {
    let fx = Fx::start(ok()).await;
    let missing = asset("image/png");
    let v = variant("x", &[(missing, None)], json!({}));
    let err = publish(&fx, &v, &[]).await.unwrap_err();
    let AgentError::Validation(violations) = &err else {
        panic!("{err:?}")
    };
    assert_eq!(violations[0].code, ViolationCode::MediaMissing);
    assert_eq!(violations[0].path.as_deref(), Some("media[0]"));
    assert!(fx.server.received_requests().await.unwrap().is_empty());
}

#[tokio::test]
async fn refused_connection_stays_retryable() {
    let closed = {
        let listener = std::net::TcpListener::bind("127.0.0.1:0").unwrap();
        listener.local_addr().unwrap().port()
    };
    let agent = SlackAgent::new(SlackConfig {
        api_base: Url::parse(&format!("http://127.0.0.1:{closed}/services/")).unwrap(),
    });
    let ctx =
        TestContext::new().with_credentials(Credentials::Fields(fields(WEBHOOK_URL, "general")));
    let client = agent.create_client(ctx.agent_context(Value::Null)).unwrap();
    let v = variant("hello", &[], json!({}));
    let err = client
        .publish(request(&v, &[], PublishMode::Live), &progress())
        .await
        .unwrap_err();
    assert_eq!(err.retry_class(), RetryClass::Retryable, "{err:?}");
}

#[tokio::test]
async fn reconcile_is_unsupported() {
    let fx = Fx::start(ok()).await;
    let v = variant("hello", &[], json!({}));
    let err = fx
        .client()
        .reconcile(ReconcileRequest {
            variant: &v,
            container_ref: None,
            attempted_at: Utc::now(),
            unknown_since: Utc::now(),
            idempotency_key: DeliveryId::from_uuid(Uuid::nil()),
            known_posts: &[],
        })
        .await
        .unwrap_err();
    assert!(matches!(err, AgentError::Unsupported { .. }), "{err:?}");
}
