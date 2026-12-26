//! The conformance suite against the Discord agent on a fake Discord API.
#![allow(clippy::unwrap_used, clippy::panic, clippy::needless_pass_by_value)]

mod common;

use std::sync::atomic::{AtomicUsize, Ordering};
use std::sync::{Arc, Mutex};
use std::time::Duration;

use async_trait::async_trait;
use bytes::Bytes;
use common::{CHANNEL, GUILD, WEBHOOK_URL, fields, webhook_path};
use postit_agent_discord::{DiscordAgent, DiscordConfig};
use postit_agent_kit::testkit::conformance::{
    ConformanceFixture, CredentialSamples, Fault, Faults, run_conformance,
};
use postit_agent_kit::testkit::{TestContext, responders};
use postit_core::{
    AccountInfo, AccountRef, Agent, AgentClient, AgentContext, AgentDescriptor, AgentError,
    CredentialCheckContext, CredentialFields, Credentials, Discovered, FormatSpec, MediaAsset,
    MediaAssetId, MediaAssetState, MediaItem, MediaKind, OptionsSchema, PostKind, PublishOutcome,
    PublishProgress, PublishReceipt, PublishRequest, ReconcileOutcome, ReconcileRequest, UserId,
    Variant, Violation,
};
use serde_json::{Map, Value, json};
use url::Url;
use uuid::Uuid;
use wiremock::matchers::{method, path};
use wiremock::{Match, Mock, MockServer, Request, Respond, ResponseTemplate};

#[derive(Default)]
struct Counters {
    remote: AtomicUsize,
    mutating: AtomicUsize,
}

type Armed = Arc<Mutex<Option<Fault>>>;

struct WhileArmed(Armed);

impl Match for WhileArmed {
    fn matches(&self, _: &Request) -> bool {
        self.0.lock().unwrap().is_some()
    }
}

struct Counted<R> {
    counters: Arc<Counters>,
    mutating: bool,
    inner: R,
}

impl<R: Respond> Respond for Counted<R> {
    fn respond(&self, request: &Request) -> ResponseTemplate {
        self.counters.remote.fetch_add(1, Ordering::SeqCst);
        if self.mutating {
            self.counters.mutating.fetch_add(1, Ordering::SeqCst);
        }
        self.inner.respond(request)
    }
}

struct DiscordFaults {
    _server: MockServer,
    counters: Arc<Counters>,
    armed: Armed,
}

fn info() -> ResponseTemplate {
    ResponseTemplate::new(200).set_body_json(json!({
        "type": 1, "name": "Conformance", "channel_id": CHANNEL, "guild_id": GUILD
    }))
}

fn message() -> ResponseTemplate {
    ResponseTemplate::new(200).set_body_json(json!({"id": "555", "channel_id": CHANNEL}))
}

impl DiscordFaults {
    async fn start() -> (Self, String) {
        let server = MockServer::start().await;
        let counters = Arc::new(Counters::default());
        let armed: Armed = Arc::default();
        Mock::given(method("GET"))
            .and(path(webhook_path()))
            .respond_with(Counted {
                counters: Arc::clone(&counters),
                mutating: false,
                inner: |_: &Request| info(),
            })
            .mount(&server)
            .await;
        Mock::given(method("POST"))
            .and(path(webhook_path()))
            .respond_with(Counted {
                counters: Arc::clone(&counters),
                mutating: true,
                inner: |_: &Request| message(),
            })
            .mount(&server)
            .await;
        let fault_armed = Arc::clone(&armed);
        Mock::given(method("POST"))
            .and(path(webhook_path()))
            .and(WhileArmed(Arc::clone(&armed)))
            .respond_with(Counted {
                counters: Arc::clone(&counters),
                mutating: true,
                inner: move |_: &Request| match (*fault_armed.lock().unwrap()).unwrap() {
                    Fault::Unauthorized => ResponseTemplate::new(401).set_body_json(json!({
                        "code": 0, "message": "401: Unauthorized"
                    })),
                    Fault::RateLimited(after) => match after {
                        Some(delay) => ResponseTemplate::new(429).set_body_json(json!({
                            "message": "You are being rate limited.",
                            "retry_after": delay.as_secs_f64()
                        })),
                        None => ResponseTemplate::new(429).set_body_string("rate limited"),
                    },
                    Fault::ServerError => ResponseTemplate::new(500),
                    Fault::Malformed => ResponseTemplate::new(200).set_body_string("<html>"),
                    Fault::AcceptedThenLost | Fault::LostBeforeAccept => responders::dropped(),
                },
            })
            .with_priority(1)
            .mount(&server)
            .await;
        let uri = server.uri();
        (
            Self {
                _server: server,
                counters,
                armed,
            },
            uri,
        )
    }
}

#[async_trait]
impl Faults for DiscordFaults {
    async fn arm(&self, fault: Fault) {
        *self.armed.lock().unwrap() = Some(fault);
    }

    async fn clear(&self) {
        *self.armed.lock().unwrap() = None;
    }

    fn remote_calls(&self) -> usize {
        self.counters.remote.load(Ordering::SeqCst)
    }

    fn mutating_calls(&self) -> usize {
        self.counters.mutating.load(Ordering::SeqCst)
    }
}

fn asset(kind: MediaKind, mime: &str, dims: (u32, u32)) -> MediaAsset {
    MediaAsset {
        id: MediaAssetId::from_uuid(Uuid::now_v7()),
        owner_id: UserId::from_uuid(Uuid::now_v7()),
        kind,
        mime: mime.to_owned(),
        bytes: 2_048,
        width: Some(dims.0),
        height: Some(dims.1),
        duration_ms: (kind == MediaKind::Video).then_some(3_000),
        sha256: None,
        state: MediaAssetState::Ready,
        derived_from: None,
        animated: false,
    }
}

fn sample(text: &str, assets: &[&MediaAsset]) -> Variant {
    Variant {
        target: common::account(CHANNEL),
        kind: PostKind::Post,
        text: text.to_owned(),
        media: assets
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
    }
}

async fn fixture(wrap: impl FnOnce(DiscordAgent) -> Arc<dyn Agent>) -> ConformanceFixture {
    let (faults, uri) = DiscordFaults::start().await;
    let test =
        Arc::new(TestContext::new().with_credentials(Credentials::Fields(fields(WEBHOOK_URL))));
    let image = asset(MediaKind::Image, "image/jpeg", (64, 64));
    let first = asset(MediaKind::Image, "image/png", (64, 64));
    let second = asset(MediaKind::Image, "image/jpeg", (64, 64));
    let video = asset(MediaKind::Video, "video/mp4", (640, 360));
    for a in [&image, &first, &second, &video] {
        test.media_store
            .insert_owned(a.owner_id, a.id, Bytes::from(vec![9_u8; 2_048]));
    }
    let samples = vec![
        sample("Hello", &[]),
        sample("A picture", &[&image]),
        sample("A clip", &[&video]),
        sample("Two pictures", &[&first, &second]),
    ];
    let agent = DiscordAgent::new(DiscordConfig {
        api_base: Url::parse(&uri).unwrap(),
        public_url: Url::parse("https://api.example.com/").unwrap(),
        upload_timeout: Duration::from_secs(1),
    });
    let context: Arc<dyn Fn() -> AgentContext + Send + Sync> = {
        let test = Arc::clone(&test);
        Arc::new(move || test.agent_context(Value::Null))
    };
    ConformanceFixture {
        agent: wrap(agent),
        context,
        check_context: test.check_context(Value::Null),
        account: common::account(CHANNEL),
        samples,
        assets: vec![image, first, second, video],
        credentials: Some(CredentialSamples {
            valid: fields(WEBHOOK_URL),
            invalid: fields("https://example.com/not-a-webhook"),
        }),
        recipients: Vec::new(),
        secrets: vec![common::TOKEN.to_owned(), WEBHOOK_URL.to_owned()],
        faults: Arc::new(faults),
        deduplicates: false,
    }
}

#[tokio::test]
async fn discord_passes_conformance() {
    let report = run_conformance(fixture(|agent| Arc::new(agent)).await).await;
    report.assert_passed();
    assert_eq!(
        report.skipped,
        ["idempotency", "oauth_config_fields", "direct"]
    );
}

/// An agent that puts the token in its publish errors, as a careless mapping would.
struct Leaky(DiscordAgent);

struct LeakyClient(Box<dyn AgentClient>);

#[async_trait]
impl Agent for Leaky {
    fn descriptor(&self) -> &AgentDescriptor {
        self.0.descriptor()
    }

    fn create_client(&self, ctx: AgentContext) -> Result<Box<dyn AgentClient>, AgentError> {
        Ok(Box::new(LeakyClient(self.0.create_client(ctx)?)))
    }

    async fn verify_credentials(
        &self,
        ctx: &CredentialCheckContext,
        fields: &CredentialFields,
    ) -> Result<Discovered, AgentError> {
        self.0.verify_credentials(ctx, fields).await
    }
}

#[async_trait]
impl AgentClient for LeakyClient {
    async fn account_info(&self, account: &AccountRef) -> Result<AccountInfo, AgentError> {
        self.0.account_info(account).await
    }

    async fn discover_accounts(&self) -> Result<Discovered, AgentError> {
        self.0.discover_accounts().await
    }

    async fn publish_options(&self, account: &AccountRef) -> Result<OptionsSchema, AgentError> {
        self.0.publish_options(account).await
    }

    async fn validate(
        &self,
        variant: &Variant,
        media: &[MediaAsset],
        formats: &[FormatSpec],
    ) -> Result<Vec<Violation>, AgentError> {
        self.0.validate(variant, media, formats).await
    }

    async fn publish(
        &self,
        request: PublishRequest<'_>,
        progress: &dyn PublishProgress,
    ) -> Result<PublishOutcome, AgentError> {
        self.0
            .publish(request, progress)
            .await
            .map_err(|err| match err {
                AgentError::Remote { status, code, .. } => AgentError::Remote {
                    status,
                    code,
                    message: format!("failed with token {}", common::TOKEN),
                },
                AgentError::Authentication { .. } => AgentError::Authentication {
                    message: format!("{WEBHOOK_URL} was refused"),
                    reason: None,
                },
                other => other,
            })
    }

    async fn status(
        &self,
        account: &AccountRef,
        receipt: &PublishReceipt,
    ) -> Result<PublishOutcome, AgentError> {
        self.0.status(account, receipt).await
    }

    async fn reconcile(
        &self,
        request: ReconcileRequest<'_>,
    ) -> Result<ReconcileOutcome, AgentError> {
        self.0.reconcile(request).await
    }
}

#[tokio::test]
async fn conformance_catches_a_token_leak() {
    let report = run_conformance(fixture(|agent| Arc::new(Leaky(agent))).await).await;
    assert!(
        report.failures.iter().any(|f| f.check == "redaction"),
        "{:#?}",
        report.failures
    );
}
