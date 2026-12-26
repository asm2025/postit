//! The conformance suite against the Mastodon agent on a fake HTTPS server.
#![allow(
    clippy::unwrap_used,
    clippy::expect_used,
    clippy::panic,
    clippy::needless_pass_by_value
)]

mod common;

use std::collections::{BTreeMap, HashMap};
use std::sync::atomic::{AtomicUsize, Ordering};
use std::sync::{Arc, Mutex, PoisonError};
use std::time::{Duration, Instant};

use async_trait::async_trait;
use bytes::Bytes;
use chrono::{DateTime, SecondsFormat, Utc};
use common::{ACCESS_TOKEN, ACCOUNT_ID, Fx, SERVER_DOMAIN, account_json, instance_json};
use postit_agent_kit::testkit::conformance::{
    ConformanceFixture, CredentialSamples, Fault, Faults, run_conformance,
};
use postit_agent_kit::testkit::{TestContext, responders};
use postit_agent_mastodon::MastodonAgent;
use postit_core::{
    AgentContext, AgentError, Clock, CredentialFields, Credentials, DeliveryId, MediaAsset,
    MediaAssetId, MediaAssetState, MediaItem, MediaKind, PostKind, PublishMode, PublishOutcome,
    PublishProgress, PublishRequest, UserId, Variant,
};
use secrecy::SecretString;
use serde_json::{Map, Value, json};
use uuid::Uuid;
use wiremock::matchers::{method, path, path_regex};
use wiremock::{Mock, MockServer, Request, ResponseTemplate};

const AUTH: &str = "Bearer mastodon-access-token-abc123";
const SOURCE_PATH: &str = r"^/api/v1/statuses/[^/]+/source$";
const MEDIA_ITEM_PATH: &str = r"^/api/v1/media/[^/]+$";
const IDEMPOTENCY_LIFE: Duration = Duration::from_secs(3600);

#[derive(Default)]
struct Counters {
    remote: AtomicUsize,
    mutating: AtomicUsize,
}

struct StatusRecord {
    id: String,
    text: String,
    spoiler_text: String,
    media: usize,
    url: String,
    created_at: String,
}

struct KeyRecord {
    status_id: String,
    url: String,
    expires: Instant,
    finished: bool,
}

struct State {
    statuses: Vec<StatusRecord>,
    keys: HashMap<String, KeyRecord>,
    next_id: u64,
    next_media: u64,
    armed: Option<Fault>,
    key_lock: bool,
    now: DateTime<Utc>,
    first_post_delay: Option<Duration>,
    first_post_signaled: bool,
}

/// A small Mastodon server with a key lock or without one, and a switch for the conformance
/// faults.
struct MockMastodon {
    state: Mutex<State>,
    counters: Counters,
    first_started: tokio::sync::Notify,
}

impl MockMastodon {
    fn new(now: DateTime<Utc>, key_lock: bool) -> Self {
        Self {
            state: Mutex::new(State {
                statuses: Vec::new(),
                keys: HashMap::new(),
                next_id: 0,
                next_media: 0,
                armed: None,
                key_lock,
                now,
                first_post_delay: None,
                first_post_signaled: false,
            }),
            counters: Counters::default(),
            first_started: tokio::sync::Notify::new(),
        }
    }

    fn remote(&self) {
        self.counters.remote.fetch_add(1, Ordering::SeqCst);
    }

    fn mutated(&self) {
        self.counters.mutating.fetch_add(1, Ordering::SeqCst);
    }

    fn armed(&self) -> Option<Fault> {
        self.state
            .lock()
            .unwrap_or_else(PoisonError::into_inner)
            .armed
    }

    fn now(&self) -> DateTime<Utc> {
        self.state
            .lock()
            .unwrap_or_else(PoisonError::into_inner)
            .now
    }

    fn set_first_post_delay(&self, delay: Duration) {
        let mut state = self.state.lock().unwrap_or_else(PoisonError::into_inner);
        state.first_post_delay = Some(delay);
        state.first_post_signaled = false;
    }

    fn status_count(&self) -> usize {
        self.state
            .lock()
            .unwrap_or_else(PoisonError::into_inner)
            .statuses
            .len()
    }

    fn authorized(request: &Request) -> bool {
        request
            .headers
            .get("authorization")
            .and_then(|value| value.to_str().ok())
            == Some(AUTH)
    }

    fn unauthorized() -> ResponseTemplate {
        ResponseTemplate::new(401).set_body_json(json!({"error": "The access token is invalid"}))
    }

    fn fault_response(now: DateTime<Utc>, fault: Fault) -> Option<ResponseTemplate> {
        match fault {
            Fault::Unauthorized => Some(Self::unauthorized()),
            Fault::RateLimited(after) => Some(match after {
                Some(delay) => {
                    let reset = now
                        + chrono::Duration::from_std(delay)
                            .unwrap_or_else(|_| chrono::Duration::zero());
                    ResponseTemplate::new(429).insert_header(
                        "x-ratelimit-reset",
                        reset.to_rfc3339_opts(SecondsFormat::Secs, true),
                    )
                }
                None => ResponseTemplate::new(429),
            }),
            Fault::ServerError => {
                Some(ResponseTemplate::new(500).set_body_json(json!({"error": "server_error"})))
            }
            Fault::AcceptedThenLost | Fault::LostBeforeAccept | Fault::Malformed => None,
        }
    }

    fn existing_key(&self, key: &str) -> Option<(String, String)> {
        let state = self.state.lock().unwrap_or_else(PoisonError::into_inner);
        let record = state.keys.get(key)?;
        let usable = Instant::now() < record.expires && (state.key_lock || record.finished);
        usable.then(|| (record.status_id.clone(), record.url.clone()))
    }

    fn store_status(
        &self,
        pairs: &[(String, String)],
        created_at: DateTime<Utc>,
        key: Option<&str>,
        finished: bool,
    ) -> (String, String) {
        let text = pairs
            .iter()
            .find(|(name, _)| name == "status")
            .map_or_default(|(_, value)| value.clone());
        let spoiler_text = pairs
            .iter()
            .find(|(name, _)| name == "spoiler_text")
            .map_or_default(|(_, value)| value.clone());
        let media = pairs
            .iter()
            .filter(|(name, _)| name == "media_ids[]")
            .count();
        let mut state = self.state.lock().unwrap_or_else(PoisonError::into_inner);
        state.next_id += 1;
        let id = state.next_id.to_string();
        let url = format!("https://{SERVER_DOMAIN}/@ann/{id}");
        state.statuses.push(StatusRecord {
            id: id.clone(),
            text,
            spoiler_text,
            media,
            url: url.clone(),
            created_at: created_at.to_rfc3339_opts(SecondsFormat::Millis, true),
        });
        if let Some(key) = key {
            state.keys.insert(
                key.to_owned(),
                KeyRecord {
                    status_id: id.clone(),
                    url: url.clone(),
                    expires: Instant::now() + IDEMPOTENCY_LIFE,
                    finished,
                },
            );
        }
        drop(state);
        self.mutated();
        (id, url)
    }

    fn status_json(status: &StatusRecord) -> Value {
        json!({
            "id": status.id,
            "created_at": status.created_at,
            "url": status.url,
            "spoiler_text": status.spoiler_text,
            "media_attachments": (0..status.media)
                .map(|i| json!({"id": format!("a{i}")}))
                .collect::<Vec<_>>(),
            "content": format!("<p>{}</p>", status.text),
            "reblog": Value::Null,
        })
    }

    fn handle_instance(&self) -> ResponseTemplate {
        self.remote();
        ResponseTemplate::new(200).set_body_json(instance_json())
    }

    fn handle_verify(&self, request: &Request) -> ResponseTemplate {
        self.remote();
        if Self::authorized(request) {
            ResponseTemplate::new(200).set_body_json(account_json())
        } else {
            Self::unauthorized()
        }
    }

    fn handle_list(&self, request: &Request) -> ResponseTemplate {
        self.remote();
        if !Self::authorized(request) {
            return Self::unauthorized();
        }
        let max_id = query_param(request, "max_id").and_then(|value| value.parse::<u64>().ok());
        let limit = query_param(request, "limit")
            .and_then(|value| value.parse::<usize>().ok())
            .unwrap_or(20);
        let state = self.state.lock().unwrap_or_else(PoisonError::into_inner);
        let mut statuses: Vec<&StatusRecord> = state
            .statuses
            .iter()
            .filter(|status| {
                max_id.is_none_or(|max| status.id.parse::<u64>().is_ok_and(|id| id < max))
            })
            .collect();
        statuses.sort_by(|a, b| {
            b.created_at.cmp(&a.created_at).then_with(|| {
                b.id.parse::<u64>()
                    .unwrap_or_default()
                    .cmp(&a.id.parse::<u64>().unwrap_or_default())
            })
        });
        let body: Vec<Value> = statuses
            .into_iter()
            .take(limit)
            .map(Self::status_json)
            .collect();
        ResponseTemplate::new(200).set_body_json(Value::Array(body))
    }

    fn handle_source(&self, request: &Request) -> ResponseTemplate {
        self.remote();
        if !Self::authorized(request) {
            return Self::unauthorized();
        }
        let segments: Vec<&str> = request.url.path().split('/').collect();
        let id = segments
            .get(segments.len().saturating_sub(2))
            .copied()
            .unwrap_or_default();
        let state = self.state.lock().unwrap_or_else(PoisonError::into_inner);
        match state.statuses.iter().find(|status| status.id == id) {
            Some(status) => ResponseTemplate::new(200).set_body_json(json!({
                "id": status.id,
                "text": status.text,
                "spoiler_text": status.spoiler_text,
            })),
            None => ResponseTemplate::new(404).set_body_json(json!({"error": "Record not found"})),
        }
    }

    fn handle_upload(&self, request: &Request) -> ResponseTemplate {
        self.remote();
        if !Self::authorized(request) {
            return Self::unauthorized();
        }
        if find_bytes(&request.body, b"name=\"file\"").is_none() {
            return ResponseTemplate::new(422)
                .set_body_json(json!({"error": "Validation failed: File can't be blank"}));
        }
        let mut state = self.state.lock().unwrap_or_else(PoisonError::into_inner);
        state.next_media += 1;
        let id = format!("m{}", state.next_media);
        drop(state);
        self.mutated();
        ResponseTemplate::new(200).set_body_json(json!({"id": id, "url": Value::Null}))
    }

    fn handle_media_item(&self, request: &Request) -> ResponseTemplate {
        self.remote();
        if !Self::authorized(request) {
            return Self::unauthorized();
        }
        let segments: Vec<&str> = request.url.path().split('/').collect();
        let id = segments.last().copied().unwrap_or_default();
        ResponseTemplate::new(200).set_body_json(json!({"id": id, "url": Value::Null}))
    }

    fn handle_post_status(&self, request: &Request) -> ResponseTemplate {
        self.remote();
        if !Self::authorized(request) {
            return Self::unauthorized();
        }
        let pairs: Vec<(String, String)> = url::form_urlencoded::parse(&request.body)
            .into_owned()
            .collect();
        if !pairs.iter().any(|(name, _)| name == "status") {
            return ResponseTemplate::new(422)
                .set_body_json(json!({"error": "Validation failed: Status can't be blank"}));
        }
        let now = self.now();
        let key = header(request, "idempotency-key").map(str::to_owned);
        if let Some(fault) = self.armed() {
            match fault {
                Fault::AcceptedThenLost => {
                    self.store_status(&pairs, now, key.as_deref(), false);
                    return responders::dropped();
                }
                Fault::Malformed => {
                    self.store_status(&pairs, now, key.as_deref(), false);
                    return responders::malformed_json();
                }
                Fault::LostBeforeAccept => return responders::dropped(),
                other => {
                    if let Some(response) = Self::fault_response(now, other) {
                        return response;
                    }
                }
            }
        }
        if let Some(key) = &key
            && let Some((id, url)) = self.existing_key(key)
        {
            return ResponseTemplate::new(200).set_body_json(json!({"id": id, "url": url}));
        }
        let delay = {
            let mut state = self.state.lock().unwrap_or_else(PoisonError::into_inner);
            if state.first_post_delay.is_some() && !state.first_post_signaled {
                state.first_post_signaled = true;
                state.first_post_delay
            } else {
                None
            }
        };
        let (id, url) = self.store_status(&pairs, now, key.as_deref(), delay.is_none());
        let mut response = ResponseTemplate::new(200).set_body_json(json!({"id": id, "url": url}));
        if let Some(delay) = delay {
            self.first_started.notify_one();
            response = response.set_delay(delay);
        }
        response
    }

    async fn mount(self: &Arc<Self>, server: &MockServer) {
        let mock = Arc::clone(self);
        Mock::given(method("GET"))
            .and(path("/api/v2/instance"))
            .respond_with(move |_: &Request| mock.handle_instance())
            .mount(server)
            .await;
        let mock = Arc::clone(self);
        Mock::given(method("GET"))
            .and(path("/api/v1/accounts/verify_credentials"))
            .respond_with(move |request: &Request| mock.handle_verify(request))
            .mount(server)
            .await;
        let mock = Arc::clone(self);
        Mock::given(method("GET"))
            .and(path(format!("/api/v1/accounts/{ACCOUNT_ID}/statuses")))
            .respond_with(move |request: &Request| mock.handle_list(request))
            .mount(server)
            .await;
        let mock = Arc::clone(self);
        Mock::given(method("GET"))
            .and(path_regex(SOURCE_PATH))
            .respond_with(move |request: &Request| mock.handle_source(request))
            .mount(server)
            .await;
        let mock = Arc::clone(self);
        Mock::given(method("GET"))
            .and(path_regex(MEDIA_ITEM_PATH))
            .respond_with(move |request: &Request| mock.handle_media_item(request))
            .mount(server)
            .await;
        let mock = Arc::clone(self);
        Mock::given(method("POST"))
            .and(path("/api/v2/media"))
            .respond_with(move |request: &Request| mock.handle_upload(request))
            .mount(server)
            .await;
        let mock = Arc::clone(self);
        Mock::given(method("POST"))
            .and(path("/api/v1/statuses"))
            .respond_with(move |request: &Request| mock.handle_post_status(request))
            .mount(server)
            .await;
    }
}

#[async_trait]
impl Faults for MockMastodon {
    async fn arm(&self, fault: Fault) {
        self.state
            .lock()
            .unwrap_or_else(PoisonError::into_inner)
            .armed = Some(fault);
    }

    async fn clear(&self) {
        self.state
            .lock()
            .unwrap_or_else(PoisonError::into_inner)
            .armed = None;
    }

    fn remote_calls(&self) -> usize {
        self.counters.remote.load(Ordering::SeqCst)
    }

    fn mutating_calls(&self) -> usize {
        self.counters.mutating.load(Ordering::SeqCst)
    }
}

fn header<'a>(request: &'a Request, name: &str) -> Option<&'a str> {
    request
        .headers
        .get(name)
        .and_then(|value| value.to_str().ok())
}

fn query_param(request: &Request, name: &str) -> Option<String> {
    request
        .url
        .query_pairs()
        .find(|(key, _)| key == name)
        .map(|(_, value)| value.into_owned())
}

fn find_bytes(haystack: &[u8], needle: &[u8]) -> Option<usize> {
    haystack
        .windows(needle.len())
        .position(|window| window == needle)
}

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
) -> (ConformanceFixture, Fx, Arc<MockMastodon>) {
    let fx = Fx::start_with_post_timeout(Duration::from_secs(1)).await;
    let mock = Arc::new(MockMastodon::new(fx.ctx.clock.now(), lock));
    if let Some(delay) = delay {
        mock.set_first_post_delay(delay);
    }
    mock.mount(&fx.tls.mock).await;

    let mut base = TestContext::new();
    base.http = fx.ctx.http.clone();
    let valid_fields = fields_with_token(&fx.server_field(), ACCESS_TOKEN);
    let test = Arc::new(base.with_credentials(Credentials::Fields(valid_fields.clone())));
    let image = asset(MediaKind::Image, "image/jpeg", (64, 64), None);
    let first = asset(MediaKind::Image, "image/png", (64, 64), None);
    let second = asset(MediaKind::Image, "image/png", (64, 64), None);
    let video = asset(MediaKind::Video, "video/mp4", (640, 360), Some(3_000));
    for asset in [&image, &first, &second, &video] {
        test.media_store
            .insert_owned(asset.owner_id, asset.id, Bytes::from(vec![9_u8; 2_048]));
    }
    let samples = vec![
        sample("Hello", &[]),
        sample("A picture", &[&image]),
        sample("Two pictures", &[&first, &second]),
        sample("A clip", &[&video]),
    ];
    let clock: Arc<dyn Clock> = test.clock.clone();
    let agent = MastodonAgent::new(clock)
        .with_post_timeout(Duration::from_secs(1))
        .with_poll_interval(Duration::from_millis(5));
    let context: Arc<dyn Fn() -> AgentContext + Send + Sync> = {
        let test = Arc::clone(&test);
        Arc::new(move || test.agent_context(Value::Null))
    };
    let faults: Arc<dyn Faults> = Arc::clone(&mock) as Arc<dyn Faults>;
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
    let (fixture, _fx, _mock) = fixture_with(true, None).await;
    let report = run_conformance(fixture).await;
    report.assert_passed();
    assert_eq!(report.skipped, ["oauth_config_fields", "direct"]);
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

/// Sends the same key twice while the first status POST is still waiting for its answer.
async fn concurrent_same_key(
    fixture: &ConformanceFixture,
    mock: &MockMastodon,
) -> Vec<Result<PublishOutcome, AgentError>> {
    let sample = fixture.samples[0].clone();
    let formats = fixture.agent.descriptor().formats.clone();
    let key = DeliveryId::from_uuid(Uuid::now_v7());
    let agent = Arc::clone(&fixture.agent);
    let context = Arc::clone(&fixture.context);
    let first = {
        let sample = sample.clone();
        let formats = formats.clone();
        tokio::spawn(async move {
            let client = agent.create_client(context()).unwrap();
            let request = PublishRequest {
                variant: &sample,
                assets: &[],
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
    mock.first_started.notified().await;
    let client = fixture.agent.create_client((fixture.context)()).unwrap();
    let request = PublishRequest {
        variant: &sample,
        assets: &[],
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
    let (fixture, _fx, mock) = fixture_with(false, Some(Duration::from_millis(400))).await;
    let outcomes = concurrent_same_key(&fixture, &mock).await;
    let ids = remote_ids(&outcomes);
    assert_eq!(ids.len(), 2);
    assert_ne!(ids[0], ids[1], "each request made its own post: {ids:?}");
    assert_eq!(mock.status_count(), 2);
}

/// From Mastodon 4.6 the running request holds the key, so a repeat gets the first post.
#[tokio::test]
async fn with_the_key_lock_a_repeat_while_running_gets_the_first_post() {
    let (fixture, _fx, mock) = fixture_with(true, Some(Duration::from_millis(400))).await;
    let outcomes = concurrent_same_key(&fixture, &mock).await;
    let ids = remote_ids(&outcomes);
    assert_eq!(ids.len(), 2);
    assert_eq!(
        ids[0], ids[1],
        "the repeat returned the first post: {ids:?}"
    );
    assert_eq!(mock.status_count(), 1);
}
