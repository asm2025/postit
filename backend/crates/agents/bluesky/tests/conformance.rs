//! The conformance suite against the Bluesky agent on a fake HTTPS PDS.
#![allow(
    clippy::unwrap_used,
    clippy::expect_used,
    clippy::panic,
    clippy::needless_pass_by_value
)]

mod common;

use std::collections::HashMap;
use std::sync::Arc;
use std::sync::Mutex;
use std::sync::atomic::{AtomicUsize, Ordering};
use std::time::Duration;

use async_trait::async_trait;
use bytes::Bytes;
use common::{
    ACCESS, DID, Fx, HANDLE, PASSWORD, REFRESH, body_json, mount_get, mount_post, session_json,
};
use postit_agent_bluesky::BlueskyAgent;
use postit_agent_kit::testkit::conformance::{
    ConformanceFixture, CredentialSamples, Fault, Faults, run_conformance,
};
use postit_agent_kit::testkit::{TestContext, responders};
use postit_core::{
    Agent, AgentContext, AgentError, Credentials, DeliveryId, MediaAsset, MediaAssetId,
    MediaAssetState, MediaItem, MediaKind, PostKind, PublishMode, PublishOutcome, PublishProgress,
    PublishRequest, UserId, Variant,
};
use serde_json::{Map, Value, json};
use url::Url;
use uuid::Uuid;
use wiremock::{MockServer, Request, ResponseTemplate};

const BAD_PASSWORD: &str = "zzzz-yyyy-xxxx-wwww";

const CREATE_SESSION: &str = "com.atproto.server.createSession";
const REFRESH_SESSION: &str = "com.atproto.server.refreshSession";
const GET_PROFILE: &str = "app.bsky.actor.getProfile";
const RESOLVE_HANDLE: &str = "com.atproto.identity.resolveHandle";
const GET_RECORD: &str = "com.atproto.repo.getRecord";
const CREATE_RECORD: &str = "com.atproto.repo.createRecord";
const UPLOAD_BLOB: &str = "com.atproto.repo.uploadBlob";
const GET_SERVICE_AUTH: &str = "com.atproto.server.getServiceAuth";
const VIDEO_LIMITS: &str = "app.bsky.video.getUploadLimits";
const VIDEO_UPLOAD: &str = "app.bsky.video.uploadVideo";
const VIDEO_JOB_STATUS: &str = "app.bsky.video.getJobStatus";

#[derive(Default)]
struct Counters {
    remote: AtomicUsize,
    mutating: AtomicUsize,
}

#[derive(Default)]
struct State {
    records: HashMap<String, Value>,
    /// While true, `getRecord` fails so a lost `createRecord` answer cannot be confirmed.
    after_accept: bool,
    video_uploads: usize,
}

/// A small PDS that keeps records by key, with a switch for the conformance faults.
struct Pds {
    state: Mutex<State>,
    counters: Counters,
    armed: Mutex<Option<Fault>>,
}

impl Pds {
    fn new() -> Self {
        Self {
            state: Mutex::default(),
            counters: Counters::default(),
            armed: Mutex::default(),
        }
    }

    fn remote(&self) {
        self.counters.remote.fetch_add(1, Ordering::SeqCst);
    }

    fn mutated(&self) {
        self.counters.mutating.fetch_add(1, Ordering::SeqCst);
    }

    fn armed(&self) -> Option<Fault> {
        *self.armed.lock().unwrap()
    }

    fn fault_response(fault: Fault) -> Option<ResponseTemplate> {
        match fault {
            Fault::Unauthorized => Some(ResponseTemplate::new(401).set_body_json(json!({
                "error": "AuthenticationRequired",
                "message": "bad password",
            }))),
            Fault::RateLimited(after) => Some(match after {
                Some(delay) => ResponseTemplate::new(429)
                    .insert_header("retry-after", delay.as_secs().to_string()),
                None => ResponseTemplate::new(429),
            }),
            Fault::ServerError => Some(ResponseTemplate::new(500).set_body_json(json!({
                "error": "InternalServerError",
            }))),
            Fault::AcceptedThenLost | Fault::LostBeforeAccept | Fault::Malformed => None,
        }
    }

    fn create_session(&self, request: &Request) -> ResponseTemplate {
        self.remote();
        if let Some(response) = self.armed().and_then(Self::fault_response) {
            return response;
        }
        let body = body_json(request);
        let password = body["password"].as_str().unwrap_or_default();
        if password == PASSWORD {
            ResponseTemplate::new(200).set_body_json(session_json(ACCESS, REFRESH))
        } else {
            ResponseTemplate::new(401).set_body_json(json!({
                "error": "AuthenticationRequired",
                "message": "bad password",
            }))
        }
    }

    fn refresh_session(&self, _request: &Request) -> ResponseTemplate {
        self.remote();
        ResponseTemplate::new(200).set_body_json(session_json(ACCESS, REFRESH))
    }

    fn get_profile(&self, _request: &Request) -> ResponseTemplate {
        self.remote();
        ResponseTemplate::new(200).set_body_json(common::profile(Some("Ann"), HANDLE, None))
    }

    fn resolve_handle(&self, request: &Request) -> ResponseTemplate {
        self.remote();
        if query_param(request, "handle").as_deref() == Some(HANDLE) {
            ResponseTemplate::new(200).set_body_json(json!({"did": DID}))
        } else {
            ResponseTemplate::new(400).set_body_json(json!({
                "error": "HandleNotFound",
                "message": "unable to resolve handle",
            }))
        }
    }

    fn get_record(&self, request: &Request) -> ResponseTemplate {
        self.remote();
        let state = self.state.lock().unwrap();
        if state.after_accept {
            return ResponseTemplate::new(500).set_body_json(json!({
                "error": "InternalServerError",
            }));
        }
        let rkey = query_param(request, "rkey").unwrap_or_default();
        match state.records.get(&rkey) {
            Some(record) => ResponseTemplate::new(200).set_body_json(json!({
                "uri": format!("at://{DID}/app.bsky.feed.post/{rkey}"),
                "cid": "cid-record",
                "value": record,
            })),
            None => ResponseTemplate::new(400).set_body_json(json!({
                "error": "RecordNotFound",
                "message": "Record not found",
            })),
        }
    }

    fn create_record(&self, request: &Request) -> ResponseTemplate {
        self.remote();
        let body = body_json(request);
        let rkey = body["rkey"].as_str().unwrap_or_default().to_owned();
        let record = body.get("record").cloned().unwrap_or(Value::Null);
        let uri = format!("at://{DID}/app.bsky.feed.post/{rkey}");
        match self.armed() {
            Some(Fault::ServerError) => Self::fault_response(Fault::ServerError).unwrap(),
            Some(Fault::AcceptedThenLost) => {
                self.store(&rkey, record);
                self.state.lock().unwrap().after_accept = true;
                responders::dropped()
            }
            Some(Fault::LostBeforeAccept) => {
                // The platform did not act, so this is not counted as a mutation.
                responders::dropped()
            }
            Some(Fault::Malformed) => {
                self.store(&rkey, record);
                self.state.lock().unwrap().after_accept = true;
                responders::malformed_json()
            }
            _ => {
                self.store(&rkey, record);
                ResponseTemplate::new(200).set_body_json(json!({
                    "uri": uri,
                    "cid": "cid-new",
                }))
            }
        }
    }

    fn store(&self, rkey: &str, record: Value) {
        self.state
            .lock()
            .unwrap()
            .records
            .insert(rkey.to_owned(), record);
        self.mutated();
    }

    fn upload_blob(&self, request: &Request) -> ResponseTemplate {
        self.remote();
        self.mutated();
        let mime = request
            .headers
            .get("content-type")
            .and_then(|value| value.to_str().ok())
            .unwrap_or("application/octet-stream");
        ResponseTemplate::new(200).set_body_json(json!({
            "blob": {
                "$type": "blob",
                "ref": {"$link": "blob-1"},
                "mimeType": mime,
                "size": request.body.len(),
            },
        }))
    }

    fn get_service_auth(&self, _request: &Request) -> ResponseTemplate {
        self.remote();
        ResponseTemplate::new(200).set_body_json(json!({"token": "service-token"}))
    }

    fn video_limits(&self, _request: &Request) -> ResponseTemplate {
        self.remote();
        ResponseTemplate::new(200).set_body_json(json!({
            "canUpload": true,
            "remainingDailyVideos": 5,
            "remainingDailyBytes": 100_000_000,
        }))
    }

    fn upload_video(&self, request: &Request) -> ResponseTemplate {
        self.remote();
        self.mutated();
        self.state.lock().unwrap().video_uploads += 1;
        let size = request.body.len();
        ResponseTemplate::new(200).set_body_json(json!({
            "jobStatus": {
                "jobId": "job-1",
                "did": DID,
                "state": "JOB_STATE_COMPLETED",
                "blob": {
                    "$type": "blob",
                    "ref": {"$link": "video-1"},
                    "mimeType": "video/mp4",
                    "size": size,
                },
            },
        }))
    }

    fn job_status(&self, _request: &Request) -> ResponseTemplate {
        self.remote();
        ResponseTemplate::new(200).set_body_json(json!({
            "jobStatus": {
                "jobId": "job-1",
                "did": DID,
                "state": "JOB_STATE_COMPLETED",
                "blob": {
                    "$type": "blob",
                    "ref": {"$link": "video-1"},
                    "mimeType": "video/mp4",
                    "size": 0,
                },
            },
        }))
    }

    fn record_count(&self) -> usize {
        self.state.lock().unwrap().records.len()
    }

    fn records(&self) -> Vec<Value> {
        self.state
            .lock()
            .unwrap()
            .records
            .values()
            .cloned()
            .collect()
    }

    fn video_uploads(&self) -> usize {
        self.state.lock().unwrap().video_uploads
    }

    async fn mount(self: &Arc<Self>, server: &MockServer) {
        let pds = Arc::clone(self);
        mount_post(server, CREATE_SESSION, move |request: &Request| {
            pds.create_session(request)
        })
        .await;
        let pds = Arc::clone(self);
        mount_post(server, REFRESH_SESSION, move |request: &Request| {
            pds.refresh_session(request)
        })
        .await;
        let pds = Arc::clone(self);
        mount_get(server, GET_PROFILE, move |request: &Request| {
            pds.get_profile(request)
        })
        .await;
        let pds = Arc::clone(self);
        mount_get(server, RESOLVE_HANDLE, move |request: &Request| {
            pds.resolve_handle(request)
        })
        .await;
        let pds = Arc::clone(self);
        mount_get(server, GET_RECORD, move |request: &Request| {
            pds.get_record(request)
        })
        .await;
        let pds = Arc::clone(self);
        mount_post(server, CREATE_RECORD, move |request: &Request| {
            pds.create_record(request)
        })
        .await;
        let pds = Arc::clone(self);
        mount_post(server, UPLOAD_BLOB, move |request: &Request| {
            pds.upload_blob(request)
        })
        .await;
        let pds = Arc::clone(self);
        mount_get(server, GET_SERVICE_AUTH, move |request: &Request| {
            pds.get_service_auth(request)
        })
        .await;
        let pds = Arc::clone(self);
        mount_get(server, VIDEO_LIMITS, move |request: &Request| {
            pds.video_limits(request)
        })
        .await;
        let pds = Arc::clone(self);
        mount_post(server, VIDEO_UPLOAD, move |request: &Request| {
            pds.upload_video(request)
        })
        .await;
        let pds = Arc::clone(self);
        mount_get(server, VIDEO_JOB_STATUS, move |request: &Request| {
            pds.job_status(request)
        })
        .await;
    }
}

fn query_param(request: &Request, name: &str) -> Option<String> {
    request
        .url
        .query_pairs()
        .find(|(key, _)| key == name)
        .map(|(_, value)| value.into_owned())
}

#[async_trait]
impl Faults for Pds {
    async fn arm(&self, fault: Fault) {
        *self.armed.lock().unwrap() = Some(fault);
    }

    async fn clear(&self) {
        *self.armed.lock().unwrap() = None;
        self.state.lock().unwrap().after_accept = false;
    }

    fn remote_calls(&self) -> usize {
        self.counters.remote.load(Ordering::SeqCst)
    }

    fn mutating_calls(&self) -> usize {
        self.counters.mutating.load(Ordering::SeqCst)
    }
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
        target: common::account(DID),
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

async fn fixture(
    wrap: impl FnOnce(BlueskyAgent) -> Arc<dyn Agent>,
) -> (ConformanceFixture, Fx, Arc<Pds>) {
    let fx = Fx::start_with_timeout(Duration::from_secs(1)).await;
    let pds = Arc::new(Pds::new());
    pds.mount(&fx.tls.mock).await;
    let video_host = Url::parse(&format!("https://{}", fx.server_field())).unwrap();

    let mut base = TestContext::new();
    base.http = fx.ctx.http.clone();
    let valid_fields = fx.fields();
    let test = Arc::new(base.with_credentials(Credentials::Fields(valid_fields.clone())));
    let image = asset(MediaKind::Image, "image/jpeg", (64, 64), None);
    let first = asset(MediaKind::Image, "image/png", (64, 64), None);
    let second = asset(MediaKind::Image, "image/png", (64, 64), None);
    let video = asset(MediaKind::Video, "video/mp4", (640, 360), Some(3_000));
    for a in [&image, &first, &second, &video] {
        test.media_store
            .insert_owned(a.owner_id, a.id, Bytes::from(vec![9_u8; 2_048]));
    }
    let samples = vec![
        sample("Hello", &[]),
        sample("A picture", &[&image]),
        sample("Two pictures", &[&first, &second]),
        sample("A clip", &[&video]),
    ];
    let clock: Arc<dyn postit_core::Clock> = test.clock.clone();
    let agent = BlueskyAgent::new(clock).with_video_host(video_host);
    let context: Arc<dyn Fn() -> AgentContext + Send + Sync> = {
        let test = Arc::clone(&test);
        Arc::new(move || test.agent_context(Value::Null))
    };
    let faults: Arc<dyn Faults> = Arc::clone(&pds) as Arc<dyn Faults>;
    let invalid_fields = common::fields(HANDLE, BAD_PASSWORD, Some(&fx.server_field()));
    (
        ConformanceFixture {
            agent: wrap(agent),
            context,
            check_context: test.check_context(Value::Null),
            account: common::account(DID),
            samples,
            assets: vec![image, first, second, video],
            credentials: Some(CredentialSamples {
                valid: valid_fields,
                invalid: invalid_fields,
            }),
            recipients: Vec::new(),
            secrets: vec![PASSWORD.to_owned(), ACCESS.to_owned(), REFRESH.to_owned()],
            faults,
            deduplicates: true,
        },
        fx,
        pds,
    )
}

#[tokio::test]
async fn bluesky_passes_conformance() {
    let (fixture, _fx, _pds) = fixture(|agent| Arc::new(agent)).await;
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

/// The video sample publishes through the mocked video service, not the real one.
#[tokio::test]
async fn video_sample_uses_the_mocked_video_service() {
    let (fixture, _fx, pds) = fixture(|agent| Arc::new(agent)).await;
    let sample = fixture
        .samples
        .iter()
        .find(|variant| {
            variant.media.iter().any(|item| {
                fixture
                    .assets
                    .iter()
                    .any(|asset| asset.id == item.asset && asset.kind == MediaKind::Video)
            })
        })
        .expect("the fixture has a video sample");
    let assets: Vec<MediaAsset> = sample
        .media
        .iter()
        .filter_map(|item| fixture.assets.iter().find(|a| a.id == item.asset).cloned())
        .collect();
    let client = fixture
        .agent
        .create_client((fixture.context)())
        .expect("a client");
    let formats = fixture.agent.descriptor().formats.clone();
    let request = PublishRequest {
        variant: sample,
        assets: &assets,
        mode: PublishMode::Live,
        native_publish_at: None,
        container_ref: None,
        idempotency_key: DeliveryId::from_uuid(Uuid::now_v7()),
        formats: &formats,
        earlier_attempt: None,
        known_posts: &[],
    };
    let outcome = client.publish(request, &NoCancel).await.unwrap();
    let PublishOutcome::Published(receipt) = outcome else {
        panic!("{outcome:?}");
    };
    assert!(
        receipt
            .remote_url
            .as_ref()
            .is_some_and(|url| url.as_str().starts_with("https://bsky.app/profile/")),
        "{:?}",
        receipt.remote_url
    );
    assert_eq!(pds.video_uploads(), 1);
    assert_eq!(pds.record_count(), 1);
    let records = pds.records();
    assert_eq!(records[0]["embed"]["$type"], "app.bsky.embed.video");
}
