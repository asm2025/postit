//! Bluesky video uploads: service tokens, streaming, job continuation, limits, and failures.
#![allow(
    clippy::unwrap_used,
    clippy::expect_used,
    clippy::panic,
    clippy::too_many_lines,
    clippy::cloned_ref_to_slice_refs,
    clippy::needless_pass_by_value,
    clippy::map_unwrap_or,
    clippy::assert_is_empty
)]

mod common;

use std::sync::atomic::{AtomicBool, AtomicUsize, Ordering};
use std::sync::{Arc, Mutex};
use std::time::Duration;

use async_trait::async_trait;
use bytes::Bytes;
use chrono::{TimeZone as _, Utc};
use common::{
    ACCESS, DID, Fx, REFRESH, TlsMock, body_json, mount_get, mount_post, requests_to,
    server_config, session_json, session_json_with_did_doc,
};
use postit_agent_bluesky::BlueskyAgent;
use postit_core::{
    Agent as _, AgentClient, AgentContext, AgentError, Clock as _, DeliveryId, MediaAsset,
    MediaAssetId, MediaAssetState, MediaItem, MediaKind, PostKind, PublishMode, PublishOutcome,
    PublishProgress, PublishRequest, RetryClass, UserId, Variant,
};
use serde_json::{Value, json};
use tokio::io::{AsyncReadExt as _, AsyncWriteExt as _};
use tokio::net::TcpListener;
use tokio_rustls::TlsAcceptor;
use url::Url;
use uuid::Uuid;
use wiremock::{MockServer, Request, ResponseTemplate};

const GET_RECORD: &str = "com.atproto.repo.getRecord";
const CREATE_RECORD: &str = "com.atproto.repo.createRecord";
const GET_SERVICE_AUTH: &str = "com.atproto.server.getServiceAuth";
const GET_UPLOAD_LIMITS: &str = "app.bsky.video.getUploadLimits";
const UPLOAD_VIDEO: &str = "app.bsky.video.uploadVideo";
const GET_JOB_STATUS: &str = "app.bsky.video.getJobStatus";

struct Progress {
    saved: Mutex<Vec<String>>,
    cancel: AtomicBool,
}

impl Progress {
    fn new() -> Self {
        Self {
            saved: Mutex::new(Vec::new()),
            cancel: AtomicBool::new(false),
        }
    }

    fn saved(&self) -> Vec<String> {
        self.saved.lock().unwrap().clone()
    }
}

#[async_trait]
impl PublishProgress for Progress {
    async fn save_container_ref(&self, container_ref: &str) -> Result<(), AgentError> {
        self.saved.lock().unwrap().push(container_ref.to_owned());
        Ok(())
    }

    fn cancel_requested(&self) -> bool {
        self.cancel.load(Ordering::SeqCst)
    }
}

#[derive(Debug, Clone)]
struct ServiceAuthCall {
    aud: String,
    lxm: String,
    exp: String,
    token: String,
}

fn delivery(n: u128) -> DeliveryId {
    DeliveryId::from_uuid(Uuid::from_u128(n))
}

fn video_asset(n: u128, bytes: u64) -> MediaAsset {
    MediaAsset {
        id: MediaAssetId::from_uuid(Uuid::from_u128(n)),
        owner_id: UserId::from_uuid(Uuid::from_u128(1)),
        kind: MediaKind::Video,
        mime: "video/mp4".to_owned(),
        bytes,
        width: Some(1920),
        height: Some(1080),
        duration_ms: Some(10_000),
        sha256: None,
        state: MediaAssetState::Ready,
        animated: false,
        derived_from: None,
    }
}

fn variant(asset: &MediaAsset, alt: Option<&str>) -> Variant {
    Variant {
        target: common::account(DID),
        kind: PostKind::Post,
        text: "a clip".to_owned(),
        media: vec![MediaItem {
            asset: asset.id,
            alt_text: alt.map(str::to_owned),
        }],
        link: None,
        tags: Vec::new(),
        disclose_ai_generated: false,
        reply_to: None,
        email: None,
        options: serde_json::Map::new(),
    }
}

fn request<'a>(
    variant: &'a Variant,
    asset: &'a MediaAsset,
    key: DeliveryId,
    container_ref: Option<&'a str>,
) -> PublishRequest<'a> {
    PublishRequest {
        variant,
        assets: std::slice::from_ref(asset),
        mode: PublishMode::Live,
        native_publish_at: None,
        container_ref,
        idempotency_key: key,
        formats: &[],
        earlier_attempt: None,
        known_posts: &[],
    }
}

fn query_param(request: &Request, name: &str) -> Option<String> {
    request
        .url
        .query_pairs()
        .find(|(key, _)| key == name)
        .map(|(_, value)| value.into_owned())
}

fn header<'a>(request: &'a Request, name: &str) -> Option<&'a str> {
    request
        .headers
        .get(name)
        .and_then(|value| value.to_str().ok())
}

fn bearer(request: &Request) -> Option<String> {
    header(request, "authorization").map(str::to_owned)
}

fn blob_ref(link: &str) -> Value {
    json!({
        "$type": "blob",
        "ref": {"$link": link},
        "mimeType": "video/mp4",
        "size": 1024,
    })
}

fn completed_job(job_id: &str, blob: Value) -> Value {
    json!({
        "jobStatus": {
            "jobId": job_id,
            "did": DID,
            "state": "JOB_STATE_COMPLETED",
            "blob": blob,
        }
    })
}

fn running_job(job_id: &str) -> Value {
    json!({
        "jobStatus": {
            "jobId": job_id,
            "did": DID,
            "state": "JOB_STATE_ENCODING",
        }
    })
}

fn record_not_found() -> ResponseTemplate {
    ResponseTemplate::new(400).set_body_json(json!({
        "error": "RecordNotFound",
        "message": "Record not found",
    }))
}

fn create_ok_for(request: &Request) -> ResponseTemplate {
    let body = body_json(request);
    let rkey = body["rkey"].as_str().unwrap_or_default();
    ResponseTemplate::new(200).set_body_json(json!({
        "uri": format!("at://{DID}/app.bsky.feed.post/{rkey}"),
        "cid": "cid-new",
    }))
}

async fn mount_get_json(
    server: &MockServer,
    xrpc: &str,
    respond: impl wiremock::Respond + 'static,
) {
    mount_get(server, xrpc, respond).await;
}

async fn mount_post_json(
    server: &MockServer,
    xrpc: &str,
    respond: impl wiremock::Respond + 'static,
) {
    mount_post(server, xrpc, respond).await;
}

async fn mount_service_auth(server: &MockServer, calls: Arc<Mutex<Vec<ServiceAuthCall>>>) {
    let next = AtomicUsize::new(0);
    mount_get_json(server, GET_SERVICE_AUTH, move |request: &Request| {
        let aud = query_param(request, "aud").unwrap_or_default();
        let lxm = query_param(request, "lxm").unwrap_or_default();
        let exp = query_param(request, "exp").unwrap_or_default();
        let number = next.fetch_add(1, Ordering::SeqCst) + 1;
        let token = format!("service-token-{number}");
        calls.lock().unwrap().push(ServiceAuthCall {
            aud,
            lxm,
            exp,
            token: token.clone(),
        });
        ResponseTemplate::new(200).set_body_json(json!({"token": token}))
    })
    .await;
}

async fn mount_maybe_record_not_found(server: &MockServer) {
    mount_get_json(server, GET_RECORD, |_: &Request| record_not_found()).await;
}

async fn mount_create_record(server: &MockServer) {
    mount_post_json(server, CREATE_RECORD, |request: &Request| {
        create_ok_for(request)
    })
    .await;
}

fn video_client_on(fx: &Fx, video_host: &str) -> Box<dyn AgentClient> {
    let clock: Arc<dyn postit_core::Clock> =
        Arc::clone(&fx.ctx.clock) as Arc<dyn postit_core::Clock>;
    let agent = BlueskyAgent::new(clock).with_video_host(Url::parse(video_host).unwrap());
    let ctx = fx.context_with(fx.fields());
    agent.create_client(ctx.agent_context(Value::Null)).unwrap()
}

fn video_client(fx: &Fx) -> Box<dyn AgentClient> {
    video_client_on(fx, &fx.tls.mock.uri())
}

/// A clock that advances two seconds on every read, so a ten-minute poll timeout passes in a
/// few dozen polls without real waiting.
struct AdvancingClock {
    now: Mutex<chrono::DateTime<Utc>>,
    step: chrono::Duration,
}

impl AdvancingClock {
    fn new() -> Self {
        Self {
            now: Mutex::new(Utc.with_ymd_and_hms(2026, 1, 1, 0, 0, 0).unwrap()),
            step: chrono::Duration::seconds(2),
        }
    }
}

impl postit_core::Clock for AdvancingClock {
    fn now(&self) -> chrono::DateTime<Utc> {
        let mut guard = self.now.lock().unwrap();
        let current = *guard;
        *guard = current + self.step;
        current
    }
}

fn clocked_video_client(
    fx: &Fx,
    interval: Duration,
    clock: Arc<AdvancingClock>,
) -> Box<dyn AgentClient> {
    let clock_trait: Arc<dyn postit_core::Clock> = clock;
    let agent = BlueskyAgent::new(Arc::clone(&clock_trait))
        .with_video_host(Url::parse(&fx.tls.mock.uri()).unwrap())
        .with_video_poll_interval(interval);
    let base = fx.context_with(fx.fields());
    let ctx = AgentContext {
        config: Value::Null,
        http: base.http.clone(),
        credentials: base.credentials.clone(),
        media_store: base.media_store.clone(),
        media_host: base.media_host.clone(),
        link_signer: Arc::new(postit_agent_kit::testkit::FakeLinkSigner),
        shrinker: base.shrinker.clone(),
        clock: clock_trait,
    };
    agent.create_client(ctx).unwrap()
}

async fn video_fx_setup() -> (Fx, Arc<Mutex<Vec<ServiceAuthCall>>>) {
    let fx = Fx::start().await;
    fx.mount_create(session_json(ACCESS, REFRESH)).await;
    mount_maybe_record_not_found(&fx.tls.mock).await;
    mount_create_record(&fx.tls.mock).await;
    let calls = Arc::new(Mutex::new(Vec::new()));
    mount_service_auth(&fx.tls.mock, Arc::clone(&calls)).await;
    (fx, calls)
}

async fn start_video_fx() -> (Fx, Box<dyn AgentClient>, Arc<Mutex<Vec<ServiceAuthCall>>>) {
    let (fx, calls) = video_fx_setup().await;
    let client = video_client(&fx);
    (fx, client, calls)
}

async fn start_clocked_video_fx(
    interval: Duration,
) -> (
    Fx,
    Box<dyn AgentClient>,
    Arc<AdvancingClock>,
    Arc<Mutex<Vec<ServiceAuthCall>>>,
) {
    let (fx, calls) = video_fx_setup().await;
    let clock = Arc::new(AdvancingClock::new());
    let client = clocked_video_client(&fx, interval, Arc::clone(&clock));
    (fx, client, clock, calls)
}

async fn mount_limits_ok(mock: &MockServer) {
    mount_get_json(mock, GET_UPLOAD_LIMITS, |_: &Request| {
        ResponseTemplate::new(200).set_body_json(json!({"canUpload": true}))
    })
    .await;
}

fn completed_upload(blob: Value) -> impl wiremock::Respond + 'static {
    move |_: &Request| {
        ResponseTemplate::new(200).set_body_json(completed_job("job-1", blob.clone()))
    }
}

fn store_video(fx: &Fx, asset: &MediaAsset, bytes: Vec<u8>) {
    fx.ctx.media_store.insert(asset.id, Bytes::from(bytes));
}

fn find_header_end(bytes: &[u8]) -> Option<usize> {
    bytes
        .windows(4)
        .position(|window| window == b"\r\n\r\n")
        .map(|index| index + 4)
}

fn content_length(head: &str) -> usize {
    head.lines()
        .find_map(|line| {
            let (name, value) = line.split_once(':')?;
            name.eq_ignore_ascii_case("content-length")
                .then(|| value.trim().parse().ok())
                .flatten()
        })
        .unwrap_or(0)
}

/// A minimal video service over TLS: limits pass, uploads start a running job, and a request
/// whose path names `drop_path` is read and then answered with a reset connection.
async fn fake_video_service(drop_path: &'static str) -> (String, tokio::task::JoinHandle<()>) {
    let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
    let addr = listener.local_addr().unwrap();
    let acceptor = TlsAcceptor::from(server_config());
    let task = tokio::spawn(async move {
        while let Ok((stream, _)) = listener.accept().await {
            let acceptor = acceptor.clone();
            tokio::spawn(async move {
                let Ok(mut tls) = acceptor.accept(stream).await else {
                    return;
                };
                let mut buf = Vec::new();
                let mut chunk = [0_u8; 1024];
                let header_end = loop {
                    let Ok(n) = tls.read(&mut chunk).await else {
                        return;
                    };
                    if n == 0 {
                        return;
                    }
                    buf.extend_from_slice(&chunk[..n]);
                    if let Some(end) = find_header_end(&buf) {
                        break end;
                    }
                };
                let head = String::from_utf8_lossy(&buf[..header_end]).into_owned();
                let length = content_length(&head);
                while buf.len() < header_end + length {
                    let Ok(n) = tls.read(&mut chunk).await else {
                        return;
                    };
                    if n == 0 {
                        return;
                    }
                    buf.extend_from_slice(&chunk[..n]);
                }
                let target = head.lines().next().unwrap_or_default();
                if target.contains(drop_path) {
                    drop(tls);
                    return;
                }
                let body = if target.contains("app.bsky.video.getUploadLimits") {
                    json!({"canUpload": true})
                } else if target.contains("app.bsky.video.uploadVideo") {
                    running_job("job-1")
                } else {
                    return;
                };
                let body = body.to_string();
                let response = format!(
                    "HTTP/1.1 200 OK\r\ncontent-type: application/json\r\ncontent-length: {}\r\nconnection: close\r\n\r\n{body}",
                    body.len()
                );
                let _ = tls.write_all(response.as_bytes()).await;
                let _ = tls.shutdown().await;
            });
        }
    });
    (format!("https://127.0.0.1:{}", addr.port()), task)
}

fn calls_for<'a>(calls: &'a [ServiceAuthCall], lxm: &str) -> Vec<&'a ServiceAuthCall> {
    calls.iter().filter(|call| call.lxm == lxm).collect()
}

#[tokio::test]
async fn service_token_audience() {
    // The upload token is for the typed server's host; the limits token is for the video
    // service itself.
    let (fx, client, calls) = start_video_fx().await;
    mount_limits_ok(&fx.tls.mock).await;
    let asset = video_asset(50, 1024);
    store_video(&fx, &asset, vec![3; 1024]);
    mount_post_json(
        &fx.tls.mock,
        UPLOAD_VIDEO,
        completed_upload(blob_ref("video-1")),
    )
    .await;
    let v = variant(&asset, Some("A clip"));
    let outcome = client
        .publish(request(&v, &asset, delivery(1), None), &Progress::new())
        .await
        .unwrap();
    assert!(matches!(outcome, PublishOutcome::Published(_)));
    let calls = calls.lock().unwrap().clone();
    let uploads = calls_for(&calls, "com.atproto.repo.uploadBlob");
    assert_eq!(uploads.len(), 1, "{calls:?}");
    let expected_aud = format!("did:web:127.0.0.1%3A{}", fx.tls.port);
    assert_eq!(uploads[0].aud, expected_aud);
    assert_eq!(
        uploads[0].exp,
        (fx.ctx.clock.now().timestamp() + 1800).to_string()
    );
    let limits = calls_for(&calls, "app.bsky.video.getUploadLimits");
    assert_eq!(limits.len(), 1, "{calls:?}");
    assert_eq!(limits[0].aud, "did:web:video.bsky.app");

    let limit_requests = requests_to(&fx.tls.mock, GET_UPLOAD_LIMITS).await;
    assert_eq!(limit_requests.len(), 1);
    assert_eq!(
        bearer(&limit_requests[0]),
        Some(format!("Bearer {}", limits[0].token))
    );
    let upload_requests = requests_to(&fx.tls.mock, UPLOAD_VIDEO).await;
    assert_eq!(upload_requests.len(), 1);
    assert_eq!(
        bearer(&upload_requests[0]),
        Some(format!("Bearer {}", uploads[0].token))
    );
    assert_eq!(
        query_param(&upload_requests[0], "did").as_deref(),
        Some(DID)
    );
    let creates = requests_to(&fx.tls.mock, CREATE_RECORD).await;
    assert_eq!(creates.len(), 1);
    let record = &body_json(&creates[0])["record"];
    assert_eq!(record["embed"]["$type"], "app.bsky.embed.video");
    assert_eq!(record["embed"]["video"], blob_ref("video-1"));
    assert_eq!(record["embed"]["alt"], "A clip");
    assert_eq!(
        record["embed"]["aspectRatio"],
        json!({"width": 1920, "height": 1080})
    );

    // The real server named by the DID document is the audience, not the typed server.
    let typed = TlsMock::start().await;
    let real = TlsMock::start().await;
    let fx = Fx::on(typed);
    let real_endpoint = format!("https://127.0.0.1:{}", real.port);
    fx.mount_create(session_json_with_did_doc(
        ACCESS,
        REFRESH,
        &json!({
            "id": DID,
            "service": [{
                "id": "#atproto_pds",
                "type": "AtprotoPersonalDataServer",
                "serviceEndpoint": real_endpoint,
            }],
        }),
    ))
    .await;
    mount_maybe_record_not_found(&real.mock).await;
    mount_create_record(&real.mock).await;
    let real_calls = Arc::new(Mutex::new(Vec::new()));
    mount_service_auth(&real.mock, Arc::clone(&real_calls)).await;
    mount_get_json(&real.mock, GET_UPLOAD_LIMITS, |_: &Request| {
        ResponseTemplate::new(200).set_body_json(json!({"canUpload": true}))
    })
    .await;
    mount_post_json(
        &real.mock,
        UPLOAD_VIDEO,
        completed_upload(blob_ref("video-real")),
    )
    .await;
    let client = video_client_on(&fx, &real.mock.uri());
    let asset = video_asset(51, 1024);
    store_video(&fx, &asset, vec![4; 1024]);
    let v = variant(&asset, None);
    client
        .publish(request(&v, &asset, delivery(2), None), &Progress::new())
        .await
        .unwrap();
    let calls = real_calls.lock().unwrap().clone();
    let uploads = calls_for(&calls, "com.atproto.repo.uploadBlob");
    assert_eq!(uploads.len(), 1, "{calls:?}");
    assert_eq!(uploads[0].aud, format!("did:web:127.0.0.1%3A{}", real.port));
    assert_ne!(
        uploads[0].aud,
        format!("did:web:127.0.0.1%3A{}", fx.tls.port)
    );
    let limits = calls_for(&calls, "app.bsky.video.getUploadLimits");
    assert_eq!(limits.len(), 1);
    assert_eq!(limits[0].aud, "did:web:video.bsky.app");
}

#[tokio::test]
async fn video_is_streamed() {
    let (fx, client, _calls) = start_video_fx().await;
    mount_limits_ok(&fx.tls.mock).await;
    let asset = video_asset(52, 4096);
    let bytes = vec![7_u8; 4096];
    store_video(&fx, &asset, bytes.clone());
    mount_post_json(
        &fx.tls.mock,
        UPLOAD_VIDEO,
        completed_upload(blob_ref("video-streamed")),
    )
    .await;
    let v = variant(&asset, None);
    let outcome = client
        .publish(request(&v, &asset, delivery(3), None), &Progress::new())
        .await
        .unwrap();
    assert!(matches!(outcome, PublishOutcome::Published(_)));
    let uploads = requests_to(&fx.tls.mock, UPLOAD_VIDEO).await;
    assert_eq!(uploads.len(), 1);
    let upload = &uploads[0];
    assert_eq!(header(upload, "content-length"), Some("4096"));
    assert_eq!(header(upload, "content-type"), Some("video/mp4"));
    assert_eq!(upload.body, bytes);
    assert!(requests_to(&fx.tls.mock, GET_JOB_STATUS).await.is_empty());
    let creates = requests_to(&fx.tls.mock, CREATE_RECORD).await;
    assert_eq!(
        body_json(&creates[0])["record"]["embed"]["video"],
        blob_ref("video-streamed")
    );
}

#[tokio::test]
async fn job_is_saved_and_continued() {
    let (fx, client, _clock, calls) = start_clocked_video_fx(Duration::from_millis(1)).await;
    mount_limits_ok(&fx.tls.mock).await;
    let asset = video_asset(53, 1024);
    store_video(&fx, &asset, vec![5; 1024]);
    mount_post_json(&fx.tls.mock, UPLOAD_VIDEO, |_: &Request| {
        ResponseTemplate::new(200).set_body_json(running_job("job-1"))
    })
    .await;
    let done = Arc::new(AtomicBool::new(false));
    let flag = Arc::clone(&done);
    mount_get_json(&fx.tls.mock, GET_JOB_STATUS, move |_: &Request| {
        if flag.load(Ordering::SeqCst) {
            ResponseTemplate::new(200).set_body_json(completed_job("job-1", blob_ref("video-1")))
        } else {
            ResponseTemplate::new(200).set_body_json(running_job("job-1"))
        }
    })
    .await;
    let v = variant(&asset, None);
    let key = delivery(4);
    let progress = Progress::new();
    let err = client
        .publish(request(&v, &asset, key, None), &progress)
        .await
        .unwrap_err();
    assert_eq!(err.retry_class(), RetryClass::Retryable, "{err:?}");
    assert_eq!(progress.saved(), ["job-1"]);
    assert!(requests_to(&fx.tls.mock, CREATE_RECORD).await.is_empty());
    assert_eq!(requests_to(&fx.tls.mock, UPLOAD_VIDEO).await.len(), 1);

    // The next attempt continues the saved job and does not upload again.
    done.store(true, Ordering::SeqCst);
    let v = variant(&asset, None);
    let outcome = client
        .publish(request(&v, &asset, key, Some("job-1")), &Progress::new())
        .await
        .unwrap();
    assert!(matches!(outcome, PublishOutcome::Published(_)));
    assert_eq!(requests_to(&fx.tls.mock, UPLOAD_VIDEO).await.len(), 1);
    let creates = requests_to(&fx.tls.mock, CREATE_RECORD).await;
    assert_eq!(creates.len(), 1);
    assert_eq!(
        body_json(&creates[0])["record"]["embed"]["video"],
        blob_ref("video-1")
    );
    let recorded = calls.lock().unwrap().clone();
    let job_tokens = calls_for(&recorded, "app.bsky.video.getJobStatus");
    assert!(!job_tokens.is_empty(), "{recorded:?}");
    assert!(
        job_tokens
            .iter()
            .all(|call| call.aud == "did:web:video.bsky.app"),
        "{job_tokens:?}"
    );
    let job_requests = requests_to(&fx.tls.mock, GET_JOB_STATUS).await;
    let last_bearer = bearer(job_requests.last().unwrap()).unwrap();
    let last_token = last_bearer.strip_prefix("Bearer ").unwrap();
    assert!(
        job_tokens.iter().any(|call| call.token == last_token),
        "last poll did not use a job-status token: {last_token}"
    );
}

#[tokio::test]
async fn lost_job_is_started_again() {
    let (fx, client, _calls) = start_video_fx().await;
    mount_limits_ok(&fx.tls.mock).await;
    let asset = video_asset(54, 1024);
    store_video(&fx, &asset, vec![6; 1024]);
    mount_post_json(&fx.tls.mock, UPLOAD_VIDEO, |_: &Request| {
        ResponseTemplate::new(200).set_body_json(running_job("job-2"))
    })
    .await;
    mount_get_json(
        &fx.tls.mock,
        GET_JOB_STATUS,
        |request: &Request| match query_param(request, "jobId").as_deref() {
            Some("gone-job") => ResponseTemplate::new(400).set_body_json(json!({
                "error": "JobNotFound",
                "message": "no such job",
            })),
            Some("job-2") => ResponseTemplate::new(200)
                .set_body_json(completed_job("job-2", blob_ref("new-video"))),
            _ => ResponseTemplate::new(404),
        },
    )
    .await;
    let v = variant(&asset, None);
    let outcome = client
        .publish(
            request(&v, &asset, delivery(5), Some("gone-job")),
            &Progress::new(),
        )
        .await
        .unwrap();
    assert!(matches!(outcome, PublishOutcome::Published(_)));
    let jobs = requests_to(&fx.tls.mock, GET_JOB_STATUS).await;
    assert_eq!(query_param(&jobs[0], "jobId").as_deref(), Some("gone-job"));
    assert_eq!(requests_to(&fx.tls.mock, UPLOAD_VIDEO).await.len(), 1);
    let creates = requests_to(&fx.tls.mock, CREATE_RECORD).await;
    assert_eq!(
        body_json(&creates[0])["record"]["embed"]["video"],
        blob_ref("new-video")
    );
}

/// The same video posted before: the service answers the upload itself with
/// `409 already_exists` and the finished job's ID.
#[tokio::test]
async fn video_already_processed_is_followed_to_its_job() {
    let (fx, client, _calls) = start_video_fx().await;
    mount_limits_ok(&fx.tls.mock).await;
    let asset = video_asset(56, 1024);
    store_video(&fx, &asset, vec![8; 1024]);
    mount_post_json(&fx.tls.mock, UPLOAD_VIDEO, |_: &Request| {
        ResponseTemplate::new(409).set_body_json(json!({
            "jobId": "job-1",
            "did": DID,
            "state": "JOB_STATE_COMPLETED",
            "error": "already_exists",
            "message": "Video already processed",
        }))
    })
    .await;
    mount_get_json(&fx.tls.mock, GET_JOB_STATUS, |_: &Request| {
        ResponseTemplate::new(200).set_body_json(completed_job("job-1", blob_ref("known-video")))
    })
    .await;
    let v = variant(&asset, None);
    let progress = Progress::new();
    let outcome = client
        .publish(request(&v, &asset, delivery(7), None), &progress)
        .await
        .unwrap();
    assert!(matches!(outcome, PublishOutcome::Published(_)));
    assert_eq!(progress.saved(), ["job-1"]);
    let creates = requests_to(&fx.tls.mock, CREATE_RECORD).await;
    assert_eq!(
        body_json(&creates[0])["record"]["embed"]["video"],
        blob_ref("known-video")
    );
}

#[tokio::test]
async fn already_exists_with_a_file_is_success() {
    let (fx, client, _calls) = start_video_fx().await;
    mount_limits_ok(&fx.tls.mock).await;
    let asset = video_asset(55, 1024);
    store_video(&fx, &asset, vec![7; 1024]);
    mount_post_json(&fx.tls.mock, UPLOAD_VIDEO, |_: &Request| {
        ResponseTemplate::new(200).set_body_json(running_job("job-1"))
    })
    .await;
    mount_get_json(&fx.tls.mock, GET_JOB_STATUS, |_: &Request| {
        ResponseTemplate::new(200).set_body_json(json!({
            "jobStatus": {
                "jobId": "job-1",
                "did": DID,
                "state": "JOB_STATE_FAILED",
                "error": "already_exists",
                "message": "already exists",
                "blob": blob_ref("existing-video"),
            }
        }))
    })
    .await;
    let v = variant(&asset, None);
    let outcome = client
        .publish(request(&v, &asset, delivery(6), None), &Progress::new())
        .await
        .unwrap();
    assert!(matches!(outcome, PublishOutcome::Published(_)));
    let creates = requests_to(&fx.tls.mock, CREATE_RECORD).await;
    assert_eq!(creates.len(), 1);
    assert_eq!(
        body_json(&creates[0])["record"]["embed"]["video"],
        blob_ref("existing-video")
    );
}

#[tokio::test]
async fn slow_job_ends_as_retryable() {
    let (fx, client, clock, _calls) = start_clocked_video_fx(Duration::from_millis(1)).await;
    mount_limits_ok(&fx.tls.mock).await;
    let asset = video_asset(56, 1024);
    store_video(&fx, &asset, vec![8; 1024]);
    mount_post_json(&fx.tls.mock, UPLOAD_VIDEO, |_: &Request| {
        ResponseTemplate::new(200).set_body_json(running_job("job-1"))
    })
    .await;
    mount_get_json(&fx.tls.mock, GET_JOB_STATUS, |_: &Request| {
        ResponseTemplate::new(200).set_body_json(running_job("job-1"))
    })
    .await;
    let v = variant(&asset, None);
    let progress = Progress::new();
    let started = clock.now();
    let err = client
        .publish(request(&v, &asset, delivery(7), None), &progress)
        .await
        .unwrap_err();
    let finished = clock.now();
    let elapsed = finished - started;
    assert_eq!(err.retry_class(), RetryClass::Retryable, "{err:?}");
    assert!(matches!(err, AgentError::Transport { .. }), "{err:?}");
    assert!(
        elapsed >= chrono::Duration::seconds(600),
        "the ten-minute poll timeout passed too early: {elapsed:?}"
    );
    // The advancing test clock adds a step per `now()` call, so the measured span runs a
    // little past the ten-minute deadline; keep the upper bound loose enough for that.
    assert!(
        elapsed < chrono::Duration::seconds(650),
        "the ten-minute poll timeout passed too late: {elapsed:?}"
    );
    assert_eq!(progress.saved(), ["job-1"]);
    assert!(requests_to(&fx.tls.mock, CREATE_RECORD).await.is_empty());
    assert!(requests_to(&fx.tls.mock, GET_JOB_STATUS).await.len() > 1);
}

#[tokio::test]
async fn cannot_upload_is_never_authentication() {
    let cases = [
        (
            "email",
            401,
            json!({"canUpload": false, "message": "email is not verified"}),
        ),
        (
            "no videos",
            200,
            json!({"canUpload": false, "remainingDailyVideos": 0}),
        ),
        (
            "no bytes",
            401,
            json!({"canUpload": false, "remainingDailyBytes": 0}),
        ),
        (
            "file larger than what is left",
            200,
            json!({"canUpload": true, "remainingDailyBytes": 1000}),
        ),
    ];
    let midnight = Utc.with_ymd_and_hms(2026, 1, 2, 0, 0, 0).unwrap();
    for (label, status, limits) in cases {
        let (fx, client, _calls) = start_video_fx().await;
        let limits = limits.clone();
        mount_get_json(&fx.tls.mock, GET_UPLOAD_LIMITS, move |_: &Request| {
            ResponseTemplate::new(status).set_body_json(limits.clone())
        })
        .await;
        let asset = video_asset(57, 4096);
        store_video(&fx, &asset, vec![9; 4096]);
        let v = variant(&asset, None);
        let err = client
            .publish(request(&v, &asset, delivery(8), None), &Progress::new())
            .await
            .unwrap_err();
        assert!(
            !matches!(err, AgentError::Authentication { .. }),
            "{label}: {err:?}"
        );
        if label == "email" {
            assert_eq!(err.retry_class(), RetryClass::Permanent, "{label}: {err:?}");
            assert_eq!(
                err.reason().map(|message| message.en.as_ref()),
                Some(
                    "Bluesky does not let this account upload videos. Check that its email address is verified."
                )
            );
        } else {
            assert!(
                matches!(err, AgentError::Quota { resets_at: Some(at), .. } if at == midnight),
                "{label}: {err:?}"
            );
            assert_eq!(err.retry_class(), RetryClass::QuotaExceeded, "{label}");
        }
        assert!(
            requests_to(&fx.tls.mock, UPLOAD_VIDEO).await.is_empty(),
            "{label}: uploaded anyway"
        );
    }

    // The upload endpoint itself can say canUpload: false on a 401; it is never Authentication.
    let (fx, client, _calls) = start_video_fx().await;
    mount_limits_ok(&fx.tls.mock).await;
    mount_post_json(&fx.tls.mock, UPLOAD_VIDEO, |_: &Request| {
        ResponseTemplate::new(401).set_body_json(json!({
            "canUpload": false,
            "message": "this account may not upload",
        }))
    })
    .await;
    let asset = video_asset(58, 1024);
    store_video(&fx, &asset, vec![4; 1024]);
    let v = variant(&asset, None);
    let err = client
        .publish(request(&v, &asset, delivery(82), None), &Progress::new())
        .await
        .unwrap_err();
    assert!(!matches!(err, AgentError::Authentication { .. }), "{err:?}");
    assert_eq!(err.retry_class(), RetryClass::Permanent, "{err:?}");
    assert_eq!(
        err.reason().map(|message| message.en.as_ref()),
        Some(
            "Bluesky does not let this account upload videos. Check that its email address is verified."
        )
    );
    assert!(requests_to(&fx.tls.mock, GET_JOB_STATUS).await.is_empty());
    assert!(requests_to(&fx.tls.mock, CREATE_RECORD).await.is_empty());
}

#[tokio::test]
async fn refused_service_token_is_renewed_once() {
    // A refused limits token is renewed once and the call succeeds.
    let (fx, client, calls) = start_video_fx().await;
    let attempts = Arc::new(AtomicUsize::new(0));
    let counter = Arc::clone(&attempts);
    mount_get_json(&fx.tls.mock, GET_UPLOAD_LIMITS, move |_: &Request| {
        if counter.fetch_add(1, Ordering::SeqCst) == 0 {
            ResponseTemplate::new(401).set_body_json(json!({
                "error": "invalid_token",
                "message": "invalid token",
            }))
        } else {
            ResponseTemplate::new(200).set_body_json(json!({"canUpload": true}))
        }
    })
    .await;
    mount_post_json(
        &fx.tls.mock,
        UPLOAD_VIDEO,
        completed_upload(blob_ref("video-1")),
    )
    .await;
    let asset = video_asset(58, 1024);
    store_video(&fx, &asset, vec![1; 1024]);
    let v = variant(&asset, None);
    let outcome = client
        .publish(request(&v, &asset, delivery(9), None), &Progress::new())
        .await
        .unwrap();
    assert!(matches!(outcome, PublishOutcome::Published(_)));
    assert_eq!(requests_to(&fx.tls.mock, GET_UPLOAD_LIMITS).await.len(), 2);
    let recorded = calls.lock().unwrap().clone();
    assert_eq!(
        calls_for(&recorded, "app.bsky.video.getUploadLimits").len(),
        2
    );
    let limit_requests = requests_to(&fx.tls.mock, GET_UPLOAD_LIMITS).await;
    assert_ne!(
        bearer(&limit_requests[0]),
        bearer(&limit_requests[1]),
        "the renewed token must be a new one"
    );

    // An upload token is renewed once too.
    let (fx, client, calls) = start_video_fx().await;
    mount_limits_ok(&fx.tls.mock).await;
    let uploads = Arc::new(AtomicUsize::new(0));
    let counter = Arc::clone(&uploads);
    mount_post_json(&fx.tls.mock, UPLOAD_VIDEO, move |_: &Request| {
        if counter.fetch_add(1, Ordering::SeqCst) == 0 {
            ResponseTemplate::new(401).set_body_json(json!({
                "error": "missing_token",
                "message": "missing token",
            }))
        } else {
            ResponseTemplate::new(200).set_body_json(completed_job("job-1", blob_ref("video-1")))
        }
    })
    .await;
    let asset = video_asset(59, 1024);
    store_video(&fx, &asset, vec![2; 1024]);
    let v = variant(&asset, None);
    let outcome = client
        .publish(request(&v, &asset, delivery(10), None), &Progress::new())
        .await
        .unwrap();
    assert!(matches!(outcome, PublishOutcome::Published(_)));
    assert_eq!(requests_to(&fx.tls.mock, UPLOAD_VIDEO).await.len(), 2);
    let recorded = calls.lock().unwrap().clone();
    assert_eq!(calls_for(&recorded, "com.atproto.repo.uploadBlob").len(), 2);

    // After one renewal, a refused token becomes Transport, never Authentication.
    let (fx, client, calls) = start_video_fx().await;
    mount_get_json(&fx.tls.mock, GET_UPLOAD_LIMITS, |_: &Request| {
        ResponseTemplate::new(401).set_body_json(json!({
            "error": "missing_identity",
            "message": "missing identity",
        }))
    })
    .await;
    let asset = video_asset(60, 1024);
    store_video(&fx, &asset, vec![3; 1024]);
    let v = variant(&asset, None);
    let err = client
        .publish(request(&v, &asset, delivery(11), None), &Progress::new())
        .await
        .unwrap_err();
    assert!(!matches!(err, AgentError::Authentication { .. }), "{err:?}");
    assert!(matches!(err, AgentError::Transport { .. }), "{err:?}");
    assert_eq!(err.retry_class(), RetryClass::Retryable);
    assert_eq!(requests_to(&fx.tls.mock, GET_UPLOAD_LIMITS).await.len(), 2);
    let recorded = calls.lock().unwrap().clone();
    assert_eq!(
        calls_for(&recorded, "app.bsky.video.getUploadLimits").len(),
        2
    );
    assert!(requests_to(&fx.tls.mock, UPLOAD_VIDEO).await.is_empty());

    // A refused job-status token is renewed once, and the renewed token is used.
    let (fx, client, calls) = start_video_fx().await;
    mount_limits_ok(&fx.tls.mock).await;
    mount_post_json(&fx.tls.mock, UPLOAD_VIDEO, |_: &Request| {
        ResponseTemplate::new(200).set_body_json(running_job("job-1"))
    })
    .await;
    let attempts = Arc::new(AtomicUsize::new(0));
    let counter = Arc::clone(&attempts);
    mount_get_json(&fx.tls.mock, GET_JOB_STATUS, move |_: &Request| {
        if counter.fetch_add(1, Ordering::SeqCst) == 0 {
            ResponseTemplate::new(401).set_body_json(json!({
                "error": "invalid_token",
                "message": "invalid token",
            }))
        } else {
            ResponseTemplate::new(200).set_body_json(completed_job("job-1", blob_ref("video-1")))
        }
    })
    .await;
    let asset = video_asset(63, 1024);
    store_video(&fx, &asset, vec![4; 1024]);
    let v = variant(&asset, None);
    let outcome = client
        .publish(request(&v, &asset, delivery(14), None), &Progress::new())
        .await
        .unwrap();
    assert!(matches!(outcome, PublishOutcome::Published(_)));
    let job_requests = requests_to(&fx.tls.mock, GET_JOB_STATUS).await;
    assert_eq!(job_requests.len(), 2);
    assert_ne!(bearer(&job_requests[0]), bearer(&job_requests[1]));
    let recorded = calls.lock().unwrap().clone();
    let job_tokens = calls_for(&recorded, "app.bsky.video.getJobStatus");
    assert_eq!(job_tokens.len(), 2, "{recorded:?}");
    assert!(
        job_tokens
            .iter()
            .all(|call| call.aud == "did:web:video.bsky.app"),
        "{job_tokens:?}"
    );
}

#[tokio::test]
async fn failed_job() {
    // A bad file is permanent, with a fixed message.
    let (fx, client, _calls) = start_video_fx().await;
    mount_limits_ok(&fx.tls.mock).await;
    let asset = video_asset(61, 1024);
    store_video(&fx, &asset, vec![1; 1024]);
    mount_post_json(&fx.tls.mock, UPLOAD_VIDEO, |_: &Request| {
        ResponseTemplate::new(200).set_body_json(running_job("job-1"))
    })
    .await;
    mount_get_json(&fx.tls.mock, GET_JOB_STATUS, |_: &Request| {
        ResponseTemplate::new(200).set_body_json(json!({
            "jobStatus": {
                "jobId": "job-1",
                "did": DID,
                "state": "JOB_STATE_FAILED",
                "failureCode": "validation_failure",
                "error": "Unsupported or corrupt video",
                "message": "the file could not be read",
            }
        }))
    })
    .await;
    let v = variant(&asset, None);
    let err = client
        .publish(request(&v, &asset, delivery(12), None), &Progress::new())
        .await
        .unwrap_err();
    assert_eq!(err.retry_class(), RetryClass::Permanent, "{err:?}");
    assert_eq!(
        err.reason().map(|message| message.en.as_ref()),
        Some("Bluesky could not process this video.")
    );
    assert!(requests_to(&fx.tls.mock, CREATE_RECORD).await.is_empty());

    // A service failure is retried.
    let (fx, client, _calls) = start_video_fx().await;
    mount_limits_ok(&fx.tls.mock).await;
    let asset = video_asset(62, 1024);
    store_video(&fx, &asset, vec![2; 1024]);
    mount_post_json(&fx.tls.mock, UPLOAD_VIDEO, |_: &Request| {
        ResponseTemplate::new(200).set_body_json(running_job("job-1"))
    })
    .await;
    mount_get_json(&fx.tls.mock, GET_JOB_STATUS, |_: &Request| {
        ResponseTemplate::new(200).set_body_json(json!({
            "jobStatus": {
                "jobId": "job-1",
                "did": DID,
                "state": "JOB_STATE_FAILED",
                "failureCode": "generic_failure",
                "message": "worker crashed",
            }
        }))
    })
    .await;
    let v = variant(&asset, None);
    let err = client
        .publish(request(&v, &asset, delivery(13), None), &Progress::new())
        .await
        .unwrap_err();
    assert_eq!(err.retry_class(), RetryClass::Retryable, "{err:?}");
    assert!(matches!(err, AgentError::Transport { .. }), "{err:?}");
    assert!(requests_to(&fx.tls.mock, CREATE_RECORD).await.is_empty());
}

#[tokio::test]
async fn upload_connection_reset_is_retryable() {
    let (fx, _calls) = video_fx_setup().await;
    let asset = video_asset(71, 1024);
    store_video(&fx, &asset, vec![3; 1024]);
    let (host, task) = fake_video_service("app.bsky.video.uploadVideo").await;
    let client = video_client_on(&fx, &host);
    let v = variant(&asset, None);
    let err = client
        .publish(request(&v, &asset, delivery(15), None), &Progress::new())
        .await
        .unwrap_err();
    assert_eq!(err.retry_class(), RetryClass::Retryable, "{err:?}");
    assert!(matches!(err, AgentError::Transport { .. }), "{err:?}");
    assert!(requests_to(&fx.tls.mock, CREATE_RECORD).await.is_empty());
    task.abort();
}

#[tokio::test]
async fn poll_connection_reset_is_retryable() {
    let (fx, _calls) = video_fx_setup().await;
    let asset = video_asset(72, 1024);
    store_video(&fx, &asset, vec![4; 1024]);
    let (host, task) = fake_video_service("app.bsky.video.getJobStatus").await;
    let client = video_client_on(&fx, &host);
    let v = variant(&asset, None);
    let err = client
        .publish(request(&v, &asset, delivery(16), None), &Progress::new())
        .await
        .unwrap_err();
    assert_eq!(err.retry_class(), RetryClass::Retryable, "{err:?}");
    assert!(matches!(err, AgentError::Transport { .. }), "{err:?}");
    assert!(requests_to(&fx.tls.mock, CREATE_RECORD).await.is_empty());
    task.abort();
}
