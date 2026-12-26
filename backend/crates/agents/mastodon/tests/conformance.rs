//! The conformance suite against the Mastodon agent on a fake HTTPS server.
#![allow(
    clippy::unwrap_used,
    clippy::expect_used,
    clippy::panic,
    clippy::needless_pass_by_value
)]

mod common;

use std::collections::BTreeMap;
use std::sync::Arc;
use std::time::Duration;

use async_trait::async_trait;
use bytes::Bytes;
use common::mock_server::{MockMastodon, StatusBehavior};
use common::{ACCESS_TOKEN, ACCOUNT_ID, Fx, SERVER_DOMAIN};
use postit_agent_kit::testkit::TestContext;
use postit_agent_kit::testkit::conformance::{
    ConformanceFixture, CredentialSamples, Fault, run_conformance,
};
use postit_agent_mastodon::MastodonAgent;
use postit_core::{
    AgentContext, AgentError, Clock, CredentialFields, Credentials, DeliveryId, MediaAsset,
    MediaAssetId, MediaAssetState, MediaItem, MediaKind, PostKind, PublishMode, PublishOutcome,
    PublishProgress, PublishRequest, UserId, Variant,
};
use secrecy::SecretString;
use serde_json::{Map, Value, json};
use uuid::Uuid;

fn fields_with_token(server: &str, token: &str) -> CredentialFields {
    let mut plain = Map::new();
    plain.insert("server".to_owned(), json!(server));
    let secret = BTreeMap::from([(
        "access_token".to_owned(),
        SecretString::from(token.to_owned()),
    )]);
    CredentialFields::from_parts(plain, secret)
}

fn asset(kind: MediaKind, mime: &str, dims: (u32, u32), ms: Option<u64>) -> MediaAsset {
    MediaAsset {
        id: MediaAssetId::from_uuid(Uuid::now_v7()),
        owner_id: UserId::from_uuid(Uuid::now_v7()),
        kind,
        mime: mime.to_owned(),
        bytes: 2_048,
        width: Some(dims.0),
        height: Some(dims.1),
        duration_ms: ms,
        sha256: None,
        state: MediaAssetState::Ready,
        derived_from: None,
        animated: false,
    }
}

fn sample(text: &str, assets: &[&MediaAsset]) -> Variant {
    Variant {
        target: common::account(&format!("{SERVER_DOMAIN}/{ACCOUNT_ID}")),
        kind: PostKind::Post,
        text: text.to_owned(),
        media: assets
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
        options: Map::new(),
    }
}

async fn fixture_with(
    lock: bool,
    delay: Option<Duration>,
    post_timeout: Duration,
) -> (ConformanceFixture, Fx, Arc<MockMastodon>) {
    let fx = Fx::start_with_post_timeout(post_timeout).await;
    let mut base = TestContext::new();
    base.http = fx.ctx.http.clone();
    let valid_fields = fields_with_token(&fx.server_field(), ACCESS_TOKEN);
    let test = Arc::new(base.with_credentials(Credentials::Fields(valid_fields.clone())));
    let mock = Arc::new(MockMastodon::new(lock));
    let clock: Arc<dyn Clock> = test.clock.clone();
    mock.set_clock(Arc::clone(&clock));
    if let Some(delay) = delay {
        mock.set_first_post_delay(delay);
    }
    mock.mount(&fx.tls.mock).await;

    let image = asset(MediaKind::Image, "image/jpeg", (64, 64), None);
    let first = asset(MediaKind::Image, "image/png", (64, 64), None);
    let second = asset(MediaKind::Image, "image/png", (64, 64), None);
    let video = asset(MediaKind::Video, "video/mp4", (640, 360), Some(3_000));
    for asset in [&image, &first, &second, &video] {
        test.media_store
            .insert_owned(asset.owner_id, asset.id, Bytes::from(vec![9_u8; 2_048]));
    }
    // A media sample first: the agent uploads before it posts, and the suite's live checks
    // exercise that path.
    let samples = vec![
        sample("A picture", &[&image]),
        sample("Hello", &[]),
        sample("Two pictures", &[&first, &second]),
        sample("A clip", &[&video]),
    ];
    let agent = MastodonAgent::new(clock)
        .with_post_timeout(post_timeout)
        .with_poll_interval(Duration::from_millis(5));
    let context: Arc<dyn Fn() -> AgentContext + Send + Sync> = {
        let test = Arc::clone(&test);
        Arc::new(move || test.agent_context(Value::Null))
    };
    let faults: Arc<dyn postit_agent_kit::testkit::conformance::Faults> =
        Arc::clone(&mock) as Arc<dyn postit_agent_kit::testkit::conformance::Faults>;
    let invalid_fields = fields_with_token(&fx.server_field(), "wrong-token");
    (
        ConformanceFixture {
            agent: Arc::new(agent),
            context,
            check_context: test.check_context(Value::Null),
            account: common::account(&format!("{SERVER_DOMAIN}/{ACCOUNT_ID}")),
            samples,
            assets: vec![image, first, second, video],
            credentials: Some(CredentialSamples {
                valid: valid_fields,
                invalid: invalid_fields,
            }),
            recipients: Vec::new(),
            secrets: vec![ACCESS_TOKEN.to_owned()],
            faults,
            deduplicates: lock,
        },
        fx,
        mock,
    )
}

#[tokio::test]
async fn mastodon_passes_conformance() {
    let (fixture, _fx, mock) = fixture_with(true, None, Duration::from_secs(1)).await;
    let report = run_conformance(fixture).await;
    report.assert_passed();
    assert_eq!(report.skipped, ["oauth_config_fields", "direct"]);
    let uploads = mock.uploads();
    assert!(
        uploads.len() >= 12,
        "the live checks uploaded media: {uploads:?}"
    );
    assert!(
        uploads.iter().all(|upload| upload.bytes == 2_048),
        "{uploads:?}"
    );
}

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

fn own_assets(fixture: &ConformanceFixture, sample: &Variant) -> Vec<MediaAsset> {
    sample
        .media
        .iter()
        .filter_map(|item| {
            fixture
                .assets
                .iter()
                .find(|asset| asset.id == item.asset)
                .cloned()
        })
        .collect()
}

/// Sends the same key twice while the first status POST is still waiting for its answer.
async fn concurrent_same_key(
    fixture: &ConformanceFixture,
    mock: &MockMastodon,
) -> Vec<Result<PublishOutcome, AgentError>> {
    let sample = fixture.samples[0].clone();
    let assets = own_assets(fixture, &sample);
    let formats = fixture.agent.descriptor().formats.clone();
    let key = DeliveryId::from_uuid(Uuid::now_v7());
    let agent = Arc::clone(&fixture.agent);
    let context = Arc::clone(&fixture.context);
    let first = {
        let sample = sample.clone();
        let assets = assets.clone();
        let formats = formats.clone();
        tokio::spawn(async move {
            let client = agent.create_client(context()).unwrap();
            let request = PublishRequest {
                variant: &sample,
                assets: &assets,
                mode: PublishMode::Live,
                native_publish_at: None,
                container_ref: None,
                idempotency_key: key,
                formats: &formats,
                earlier_attempt: None,
                known_posts: &[],
            };
            client.publish(request, &NoCancel).await
        })
    };
    tokio::time::timeout(Duration::from_secs(5), mock.wait_first_post_started())
        .await
        .expect("the first status request reached the server");
    let client = fixture.agent.create_client((fixture.context)()).unwrap();
    let request = PublishRequest {
        variant: &sample,
        assets: &assets,
        mode: PublishMode::Live,
        native_publish_at: None,
        container_ref: None,
        idempotency_key: key,
        formats: &formats,
        earlier_attempt: None,
        known_posts: &[],
    };
    let second = client.publish(request, &NoCancel).await;
    let first = first.await.unwrap();
    vec![first, second]
}

fn remote_ids(outcomes: &[Result<PublishOutcome, AgentError>]) -> Vec<String> {
    outcomes
        .iter()
        .map(|outcome| match outcome {
            Ok(PublishOutcome::Published(receipt)) => receipt
                .remote_id
                .clone()
                .unwrap_or_else(|| panic!("a published receipt has a remote ID: {outcome:?}")),
            other => panic!("expected a published post: {other:?}"),
        })
        .collect()
}

/// On Mastodon 4.5 a repeat sent while the first request is running lands after it and posts
/// twice.
#[tokio::test]
async fn without_the_key_lock_a_repeat_while_running_posts_twice() {
    let (fixture, _fx, mock) =
        fixture_with(false, Some(Duration::from_secs(1)), Duration::from_secs(3)).await;
    let outcomes = concurrent_same_key(&fixture, &mock).await;
    let ids = remote_ids(&outcomes);
    assert_eq!(ids.len(), 2);
    assert_ne!(ids[0], ids[1], "each request made its own post: {ids:?}");
    assert_eq!(mock.status_count(), 2);
}

/// Without the lock, the key is kept after the first request finishes, so a later repeat still
/// returns the first post.
#[tokio::test]
async fn without_the_key_lock_a_repeat_after_the_first_finishes_gets_the_first_post() {
    let (fixture, _fx, mock) = fixture_with(false, None, Duration::from_secs(1)).await;
    let sample = fixture.samples[0].clone();
    let assets = own_assets(&fixture, &sample);
    let formats = fixture.agent.descriptor().formats.clone();
    let key = DeliveryId::from_uuid(Uuid::now_v7());
    let client = fixture.agent.create_client((fixture.context)()).unwrap();
    fixture.faults.arm(Fault::AcceptedThenLost).await;
    let first = {
        let request = PublishRequest {
            variant: &sample,
            assets: &assets,
            mode: PublishMode::Live,
            native_publish_at: None,
            container_ref: None,
            idempotency_key: key,
            formats: &formats,
            earlier_attempt: None,
            known_posts: &[],
        };
        client.publish(request, &NoCancel).await
    };
    assert!(
        matches!(first, Err(AgentError::OutcomeUnknown { .. })),
        "{first:?}"
    );
    fixture.faults.clear().await;
    assert_eq!(mock.status_count(), 1);
    let stored = mock.statuses().remove(0);
    let request = PublishRequest {
        variant: &sample,
        assets: &assets,
        mode: PublishMode::Live,
        native_publish_at: None,
        container_ref: None,
        idempotency_key: key,
        formats: &formats,
        earlier_attempt: None,
        known_posts: &[],
    };
    let second = client.publish(request, &NoCancel).await.unwrap();
    let PublishOutcome::Published(receipt) = second else {
        panic!("{second:?}");
    };
    assert_eq!(receipt.remote_id.as_deref(), Some(stored.id.as_str()));
    assert_eq!(mock.status_count(), 1);
}

/// A stored key still answers its status when the server would now refuse a new post.
#[tokio::test]
async fn stored_key_answers_even_when_posts_are_refused() {
    let (fixture, _fx, mock) = fixture_with(false, None, Duration::from_secs(1)).await;
    let sample = fixture.samples[1].clone();
    let assets = own_assets(&fixture, &sample);
    let formats = fixture.agent.descriptor().formats.clone();
    let key = DeliveryId::from_uuid(Uuid::now_v7());
    let client = fixture.agent.create_client((fixture.context)()).unwrap();
    let request = || PublishRequest {
        variant: &sample,
        assets: &assets,
        mode: PublishMode::Live,
        native_publish_at: None,
        container_ref: None,
        idempotency_key: key,
        formats: &formats,
        earlier_attempt: None,
        known_posts: &[],
    };
    let first = client.publish(request(), &NoCancel).await.unwrap();
    let PublishOutcome::Published(first) = first else {
        panic!("{first:?}");
    };
    assert_eq!(mock.status_count(), 1);

    mock.set_status_behavior(StatusBehavior::Refused);
    let second = client.publish(request(), &NoCancel).await.unwrap();
    let PublishOutcome::Published(second) = second else {
        panic!("{second:?}");
    };
    assert_eq!(second.remote_id, first.remote_id);
    assert_eq!(second.remote_url, first.remote_url);
    assert_eq!(mock.status_count(), 1);
}

/// From Mastodon 4.6 the running request holds the key, so a repeat gets the first post.
#[tokio::test]
async fn with_the_key_lock_a_repeat_while_running_gets_the_first_post() {
    let (fixture, _fx, mock) =
        fixture_with(true, Some(Duration::from_secs(1)), Duration::from_secs(3)).await;
    let outcomes = concurrent_same_key(&fixture, &mock).await;
    let ids = remote_ids(&outcomes);
    assert_eq!(ids.len(), 2);
    assert_eq!(
        ids[0], ids[1],
        "the repeat returned the first post: {ids:?}"
    );
    assert_eq!(mock.status_count(), 1);
}
