//! A TLS PDS for Bluesky engine tests, plus the fixture: real settings, real media service,
//! real account and publishing services over a test PDS.
#![allow(dead_code, clippy::unwrap_used, clippy::expect_used, clippy::panic)]

use std::collections::{BTreeSet, HashMap};
use std::io::Write as _;
use std::net::SocketAddr;
use std::sync::{Arc, Mutex, PoisonError};
use std::time::Duration;

use base64::Engine as _;
use base64::engine::general_purpose::STANDARD;
use bytes::Bytes;
use chrono::{DateTime, Utc};
use futures::StreamExt as _;
use postit_agent_bluesky::BlueskyAgent;
use postit_agent_kit::testkit::responders;
use postit_api::dto_publishing::DeliveryDto;
use postit_config::{Environment, Settings};
use postit_core::{
    AccountId, AgentRegistry, Clock, DeliveryId, MediaAssetId, PlatformId, PostId, PostKind,
    PostVersion, UserId,
};
use postit_data::OwnerScope;
use postit_data::app_settings::AppSettingsRepo;
use postit_data::audit::AuditContext;
use postit_data::platforms::PlatformRepo;
use postit_data::posts::{NewPost, PostMediaItem, PostRepo};
use postit_data::publishing::{Delivery, DeliveryRepo, Dispatch};
use postit_data::testkit::seed_user;
use postit_jobs::JobQueue;
use postit_mail::MailOutbox;
use postit_oauth::{AccountError, AccountService, CredentialCheck};
use postit_publishing::{PublishDelivery, PublishInput, PublishingService, run_publish};
use postit_server::compose;
use rustls::pki_types::{CertificateDer, PrivateKeyDer, PrivatePkcs8KeyDer};
use serde_json::{Map, Value, json};
use sqlx::PgPool;
use tempfile::NamedTempFile;
use tokio::net::{TcpListener, TcpStream};
use tokio::task::JoinHandle;
use tokio_rustls::TlsAcceptor;
use url::Url;
use uuid::Uuid;
use wiremock::matchers::{method, path};
use wiremock::{Mock, MockServer, Request, ResponseTemplate};

pub const HANDLE: &str = "ann.bsky.social";
pub const PASSWORD: &str = "abcd-efgh-ijkl-mnop";
pub const NEW_PASSWORD: &str = "wxyz-1234-5678-90ab";
pub const DID: &str = "did:plc:annannannannannannannann";
pub const ACCESS: &str = "access-token-1";
pub const REFRESH: &str = "refresh-token-1";
pub const SERVICE_TOKEN: &str = "service-token-secret-123";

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

/// A throwaway test CA and a server certificate it signed, for `localhost`, `pds.test`, and
/// `127.0.0.1`, valid for ten years. Test material only.
const CA_PEM: &str = "\
-----BEGIN CERTIFICATE-----
MIIBmDCCAT2gAwIBAgIUEn9tHRt6s6YITInoobBcUhp4DBUwCgYIKoZIzj0EAwIw
GTEXMBUGA1UEAwwOcG9zdGl0LXRlc3QtY2EwHhcNMjYxMjI2MDgzOTA3WhcNMzYx
MjIzMDgzOTA3WjAZMRcwFQYDVQQDDA5wb3N0aXQtdGVzdC1jYTBZMBMGByqGSM49
AgEGCCqGSM49AwEHA0IABAzrNvsaAEeNEdic4ZEZ4lUzPVo9S44oklkcwIcYtVSO
ai91pnduKRw0vAYmRge7JekEt2ccpMHfDzPB+gi1CgejYzBhMB0GA1UdDgQWBBS9
z3WehbdPq6WAOKcGt9Oxev0gVTAfBgNVHSMEGDAWgBS9z3WehbdPq6WAOKcGt9Ox
ev0gVTAPBgNVHRMBAf8EBTADAQH/MA4GA1UdDwEB/wQEAwIBBjAKBggqhkjOPQQD
AgNJADBGAiEAiDduvcjLJWiT+p+f+iYT//C1JVSp6qO9kR8/hUmDakYCIQCGJs7O
lSLsnw1YE5efyg/4e8YNP2qJ4yoyS1k9dSNN7g==
-----END CERTIFICATE-----
";

const LEAF_PEM: &str = "\
-----BEGIN CERTIFICATE-----
MIIBzjCCAXSgAwIBAgIUG5M59jbaHowzyyAZVf5GDabC/HQwCgYIKoZIzj0EAwIw
GTEXMBUGA1UEAwwOcG9zdGl0LXRlc3QtY2EwHhcNMjYxMjI2MDgzOTA4WhcNMzYx
MjIzMDgzOTA4WjAWMRQwEgYDVQQDDAtwb3N0aXQtdGVzdDBZMBMGByqGSM49AgEG
CCqGSM49AwEHA0IABKA+owY+Jibu6G4FGb/UTNKvtZrQ0xxRUNz29JgHhzqZSU3l
UXDamsp0D5T4tybJ95SuHmsRGuVba7mkr3C4D76jgZwwgZkwJAYDVR0RBB0wG4IJ
bG9jYWxob3N0gghwZHMudGVzdIcEfwAAATAMBgNVHRMBAf8EAjAAMA4GA1UdDwEB
/wQEAwIHgDATBgNVHSUEDDAKBggrBgEFBQcDATAdBgNVHQ4EFgQU4XIr/1YGvcE0
tc3cbKsur0D0UFUwHwYDVR0jBBgwFoAUvc91noW3T6ulgDinBrfTsXr9IFUwCgYI
KoZIzj0EAwIDSAAwRQIhAI5QDWK4QgqBjE9lHGtD7F9z+KZkCl+ZSpreb44kVAc/
AiBKIzPRj/KTjyalG2XdYsk0rQ8JvW674uIiRPktDk5x2g==
-----END CERTIFICATE-----
";

const KEY_PEM: &str = "\
-----BEGIN PRIVATE KEY-----
MIGHAgEAMBMGByqGSM49AgEGCCqGSM49AwEHBG0wawIBAQQgIKO3atr363Ru+n5J
S/UIGi8gpT0EYhG2gHdD/KezIkehRANCAASgPqMGPiYm7uhuBRm/1EzSr7Wa0NMc
UVDc9vSYB4c6mUlN5VFw2prKdA+U+LcmyfeUrh5rERrlW2u5pK9wuA++
-----END PRIVATE KEY-----
";

pub const VIDEO_MP4: &[u8] = include_bytes!("../../../media/tests/fixtures/landscape.mp4");

fn pem_der(pem: &str) -> Vec<u8> {
    let body: String = pem
        .lines()
        .filter(|line| !line.starts_with("-----"))
        .collect();
    STANDARD.decode(body).expect("valid test PEM")
}

fn server_config() -> Arc<rustls::ServerConfig> {
    let _ = rustls::crypto::ring::default_provider().install_default();
    let cert = CertificateDer::from(pem_der(LEAF_PEM));
    let key = PrivateKeyDer::Pkcs8(PrivatePkcs8KeyDer::from(pem_der(KEY_PEM)));
    let config = rustls::ServerConfig::builder()
        .with_no_client_auth()
        .with_single_cert(vec![cert], key)
        .expect("test server certificate is valid");
    Arc::new(config)
}

/// A wiremock server reachable over `https` through a local TLS proxy.
pub struct TlsMock {
    pub mock: MockServer,
    pub port: u16,
    pub addr: SocketAddr,
    task: JoinHandle<()>,
}

impl Drop for TlsMock {
    fn drop(&mut self) {
        self.task.abort();
    }
}

impl TlsMock {
    pub async fn start() -> Self {
        let mock = MockServer::start().await;
        let upstream = *mock.address();
        let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
        let addr = listener.local_addr().unwrap();
        let acceptor = TlsAcceptor::from(server_config());
        let task = tokio::spawn(async move {
            loop {
                let Ok((stream, _)) = listener.accept().await else {
                    break;
                };
                let acceptor = acceptor.clone();
                tokio::spawn(async move {
                    let Ok(mut tls) = acceptor.accept(stream).await else {
                        return;
                    };
                    let Ok(mut upstream) = TcpStream::connect(upstream).await else {
                        return;
                    };
                    let _ = tokio::io::copy_bidirectional(&mut tls, &mut upstream).await;
                });
            }
        });
        Self {
            mock,
            port: addr.port(),
            addr,
            task,
        }
    }

    pub fn host_port(&self) -> String {
        format!("127.0.0.1:{}", self.port)
    }

    pub fn origin(&self) -> Url {
        Url::parse(&format!("https://127.0.0.1:{}", self.port)).unwrap()
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum CreateBehavior {
    Ok,
    DropAfterStore,
    DropWithoutStore,
    Refuse,
}

#[derive(Debug, Clone)]
pub struct Uploaded {
    pub bytes: usize,
    pub mime: String,
}

#[derive(Debug, Clone, Copy)]
pub struct VideoLimits {
    pub can_upload: bool,
    pub remaining_videos: u64,
    pub remaining_bytes: u64,
}

impl Default for VideoLimits {
    fn default() -> Self {
        Self {
            can_upload: true,
            remaining_videos: 5,
            remaining_bytes: 100_000_000,
        }
    }
}

struct State {
    passwords: BTreeSet<String>,
    create: CreateBehavior,
    records: HashMap<String, Value>,
    record_writes: usize,
    uploads: Vec<Uploaded>,
    video_uploads: usize,
    service_tokens_issued: usize,
}

/// A small PDS that keeps records by key, with switches for lost answers and video limits.
pub struct Pds {
    state: Mutex<State>,
    video: Mutex<VideoLimits>,
}

impl Pds {
    pub fn new() -> Self {
        Self {
            state: Mutex::new(State {
                passwords: BTreeSet::from([PASSWORD.to_owned()]),
                create: CreateBehavior::Ok,
                records: HashMap::new(),
                record_writes: 0,
                uploads: Vec::new(),
                video_uploads: 0,
                service_tokens_issued: 0,
            }),
            video: Mutex::new(VideoLimits::default()),
        }
    }

    pub fn accept_only_password(&self, password: &str) {
        let mut state = self.state.lock().unwrap_or_else(PoisonError::into_inner);
        state.passwords = BTreeSet::from([password.to_owned()]);
    }

    pub fn accept_no_password(&self) {
        self.state
            .lock()
            .unwrap_or_else(PoisonError::into_inner)
            .passwords
            .clear();
    }

    pub fn set_create_behavior(&self, behavior: CreateBehavior) {
        self.state
            .lock()
            .unwrap_or_else(PoisonError::into_inner)
            .create = behavior;
    }

    pub fn set_video_limits(&self, limits: VideoLimits) {
        *self.video.lock().unwrap_or_else(PoisonError::into_inner) = limits;
    }

    pub fn record_count(&self) -> usize {
        self.state
            .lock()
            .unwrap_or_else(PoisonError::into_inner)
            .records
            .len()
    }

    pub fn record_writes(&self) -> usize {
        self.state
            .lock()
            .unwrap_or_else(PoisonError::into_inner)
            .record_writes
    }

    pub fn records(&self) -> Vec<Value> {
        self.state
            .lock()
            .unwrap_or_else(PoisonError::into_inner)
            .records
            .values()
            .cloned()
            .collect()
    }

    pub fn uploads(&self) -> Vec<Uploaded> {
        self.state
            .lock()
            .unwrap_or_else(PoisonError::into_inner)
            .uploads
            .clone()
    }

    pub fn video_uploads(&self) -> usize {
        self.state
            .lock()
            .unwrap_or_else(PoisonError::into_inner)
            .video_uploads
    }

    pub fn service_tokens_issued(&self) -> usize {
        self.state
            .lock()
            .unwrap_or_else(PoisonError::into_inner)
            .service_tokens_issued
    }

    fn store(&self, rkey: &str, record: Value) {
        let mut state = self.state.lock().unwrap_or_else(PoisonError::into_inner);
        state.records.insert(rkey.to_owned(), record);
        state.record_writes += 1;
    }

    fn create_session(&self, request: &Request) -> ResponseTemplate {
        let body: Value = serde_json::from_slice(&request.body).unwrap_or(Value::Null);
        let password = body["password"].as_str().unwrap_or_default();
        let accepted = self
            .state
            .lock()
            .unwrap_or_else(PoisonError::into_inner)
            .passwords
            .contains(password);
        if accepted {
            ResponseTemplate::new(200).set_body_json(session_json())
        } else {
            ResponseTemplate::new(401).set_body_json(json!({
                "error": "AuthenticationRequired",
                "message": "bad password",
            }))
        }
    }

    #[allow(clippy::unused_self)] // called through the endpoint macro
    fn refresh_session(&self, _request: &Request) -> ResponseTemplate {
        ResponseTemplate::new(200).set_body_json(session_json())
    }

    #[allow(clippy::unused_self)] // called through the endpoint macro
    fn get_profile(&self, _request: &Request) -> ResponseTemplate {
        ResponseTemplate::new(200).set_body_json(json!({
            "did": DID,
            "handle": HANDLE,
            "displayName": "Ann",
        }))
    }

    #[allow(clippy::unused_self)] // called through the endpoint macro
    fn resolve_handle(&self, request: &Request) -> ResponseTemplate {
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
        let state = self.state.lock().unwrap_or_else(PoisonError::into_inner);
        let rkey = query_param(request, "rkey").unwrap_or_default();
        let repo = query_param(request, "repo").unwrap_or_else(|| DID.to_owned());
        match state.records.get(&rkey) {
            Some(record) => ResponseTemplate::new(200).set_body_json(json!({
                "uri": format!("at://{repo}/app.bsky.feed.post/{rkey}"),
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
        let body: Value = serde_json::from_slice(&request.body).unwrap_or(Value::Null);
        let rkey = body["rkey"].as_str().unwrap_or_default().to_owned();
        let repo = body["repo"].as_str().unwrap_or(DID).to_owned();
        let record = body.get("record").cloned().unwrap_or(Value::Null);
        let behavior = self
            .state
            .lock()
            .unwrap_or_else(PoisonError::into_inner)
            .create;
        let uri = format!("at://{repo}/app.bsky.feed.post/{rkey}");
        match behavior {
            CreateBehavior::Ok => {
                self.store(&rkey, record);
                ResponseTemplate::new(200).set_body_json(json!({"uri": uri, "cid": "cid-new"}))
            }
            CreateBehavior::DropAfterStore => {
                self.store(&rkey, record);
                responders::dropped()
            }
            CreateBehavior::DropWithoutStore => responders::dropped(),
            CreateBehavior::Refuse => ResponseTemplate::new(400).set_body_json(json!({
                "error": "InvalidRequest",
                "message": "planted platform words",
            })),
        }
    }

    fn upload_blob(&self, request: &Request) -> ResponseTemplate {
        let mime = request
            .headers
            .get("content-type")
            .and_then(|value| value.to_str().ok())
            .unwrap_or("application/octet-stream")
            .to_owned();
        let mut state = self.state.lock().unwrap_or_else(PoisonError::into_inner);
        let size = request.body.len();
        state.uploads.push(Uploaded {
            bytes: size,
            mime: mime.clone(),
        });
        let link = format!("blob-{}", state.uploads.len());
        ResponseTemplate::new(200).set_body_json(json!({
            "blob": {
                "$type": "blob",
                "ref": {"$link": link},
                "mimeType": mime,
                "size": size,
            },
        }))
    }

    fn get_service_auth(&self, _request: &Request) -> ResponseTemplate {
        self.state
            .lock()
            .unwrap_or_else(PoisonError::into_inner)
            .service_tokens_issued += 1;
        ResponseTemplate::new(200).set_body_json(json!({"token": SERVICE_TOKEN}))
    }

    fn video_limits(&self, _request: &Request) -> ResponseTemplate {
        let limits = *self.video.lock().unwrap_or_else(PoisonError::into_inner);
        ResponseTemplate::new(200).set_body_json(json!({
            "canUpload": limits.can_upload,
            "remainingDailyVideos": limits.remaining_videos,
            "remainingDailyBytes": limits.remaining_bytes,
        }))
    }

    fn completed_video_job(&self, request: &Request) -> ResponseTemplate {
        let mut state = self.state.lock().unwrap_or_else(PoisonError::into_inner);
        state.video_uploads += 1;
        let size = request.body.len();
        ResponseTemplate::new(200).set_body_json(json!({
            "jobStatus": {
                "jobId": "job-1",
                "did": DID,
                "state": "JOB_STATE_COMPLETED",
                "blob": {
                    "$type": "blob",
                    "ref": {"$link": "video-blob-1"},
                    "mimeType": "video/mp4",
                    "size": size,
                },
            },
        }))
    }

    #[allow(clippy::unused_self)] // called through the endpoint macro
    fn job_status(&self, _request: &Request) -> ResponseTemplate {
        ResponseTemplate::new(200).set_body_json(json!({
            "jobStatus": {
                "jobId": "job-1",
                "did": DID,
                "state": "JOB_STATE_COMPLETED",
                "blob": {
                    "$type": "blob",
                    "ref": {"$link": "video-blob-1"},
                    "mimeType": "video/mp4",
                    "size": 0,
                },
            },
        }))
    }

    async fn mount(self: &Arc<Self>, server: &MockServer) {
        macro_rules! get {
            ($method:expr, $handler:ident) => {{
                let pds = Arc::clone(self);
                Mock::given(method("GET"))
                    .and(path(format!("/xrpc/{}", $method)))
                    .respond_with(move |request: &Request| pds.$handler(request))
                    .mount(server)
                    .await;
            }};
        }
        macro_rules! post {
            ($method:expr, $handler:ident) => {{
                let pds = Arc::clone(self);
                Mock::given(method("POST"))
                    .and(path(format!("/xrpc/{}", $method)))
                    .respond_with(move |request: &Request| pds.$handler(request))
                    .mount(server)
                    .await;
            }};
        }
        post!(CREATE_SESSION, create_session);
        post!(REFRESH_SESSION, refresh_session);
        get!(GET_PROFILE, get_profile);
        get!(RESOLVE_HANDLE, resolve_handle);
        get!(GET_RECORD, get_record);
        post!(CREATE_RECORD, create_record);
        post!(UPLOAD_BLOB, upload_blob);
        get!(GET_SERVICE_AUTH, get_service_auth);
        get!(VIDEO_LIMITS, video_limits);
        post!(VIDEO_UPLOAD, completed_video_job);
        get!(VIDEO_JOB_STATUS, job_status);
    }
}

impl Default for Pds {
    fn default() -> Self {
        Self::new()
    }
}

fn session_json() -> Value {
    json!({
        "did": DID,
        "handle": HANDLE,
        "accessJwt": ACCESS,
        "refreshJwt": REFRESH,
    })
}

fn query_param(request: &Request, name: &str) -> Option<String> {
    request
        .url
        .query_pairs()
        .find(|(key, _)| key == name)
        .map(|(_, value)| value.into_owned())
}

/// Everything a PDS test needs to keep alive: the TLS proxy, the PDS, and its CA file.
pub struct World {
    pub tls: TlsMock,
    pub pds: Arc<Pds>,
    pub ca: NamedTempFile,
}

pub async fn world() -> World {
    let tls = TlsMock::start().await;
    let pds = Arc::new(Pds::new());
    pds.mount(&tls.mock).await;
    let mut ca = NamedTempFile::new().unwrap();
    ca.write_all(CA_PEM.as_bytes()).unwrap();
    ca.flush().unwrap();
    World { tls, pds, ca }
}

/// A controllable clock for the delivery engine and the agent.
#[derive(Debug)]
pub struct ManualClock {
    now: Mutex<DateTime<Utc>>,
}

impl ManualClock {
    pub fn new(now: DateTime<Utc>) -> Self {
        Self {
            now: Mutex::new(now),
        }
    }

    pub fn set(&self, now: DateTime<Utc>) {
        *self.now.lock().unwrap_or_else(PoisonError::into_inner) = now;
    }
}

impl Clock for ManualClock {
    fn now(&self) -> DateTime<Utc> {
        *self.now.lock().unwrap_or_else(PoisonError::into_inner)
    }
}

fn bluesky() -> PlatformId {
    PlatformId::new("bluesky").unwrap()
}

fn noisy_rgb(w: u32, h: u32) -> image::RgbImage {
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
    image::RgbImage::from_raw(w, h, data).unwrap()
}

/// A real JPEG over 2,000,000 bytes, so the agent has to send a smaller copy.
pub fn large_noisy_jpeg() -> Vec<u8> {
    let img = noisy_rgb(2000, 1500);
    let mut out = Vec::new();
    image::codecs::jpeg::JpegEncoder::new_with_quality(&mut out, 95)
        .encode(
            img.as_raw(),
            img.width(),
            img.height(),
            image::ExtendedColorType::Rgb8,
        )
        .unwrap();
    assert!(
        out.len() > 2_000_000,
        "the large JPEG is {} bytes",
        out.len()
    );
    out
}

/// A small real PNG.
pub fn png(shade: u8) -> Vec<u8> {
    let img = image::RgbaImage::from_pixel(40, 20, image::Rgba([shade, 200, 30, 255]));
    let mut out = std::io::Cursor::new(Vec::new());
    img.write_to(&mut out, image::ImageFormat::Png).unwrap();
    out.into_inner()
}

pub struct Fx {
    pub pool: PgPool,
    pub pds: Arc<Pds>,
    pub settings: Settings,
    pub clock: Arc<ManualClock>,
    pub accounts: AccountService,
    pub publishing: PublishingService,
    pub media: compose::Media,
    pub scope: OwnerScope,
    pub owner: UserId,
    pub server_field: String,
    _dir: tempfile::TempDir,
    _media: tempfile::TempDir,
}

pub async fn fixture(
    pool: &PgPool,
    world: &World,
    allow_private: bool,
    now: DateTime<Utc>,
    owner: Option<UserId>,
) -> Fx {
    let media_dir = tempfile::tempdir().unwrap();
    let dir = crate::campaign::config_dir(media_dir.path());
    let mut settings: Settings = crate::campaign::settings(&dir);
    settings.media.public_base_url = Some(Url::parse("https://media.example.com").unwrap());
    settings.http.extra_ca_files = vec![world.ca.path().to_path_buf()];
    settings.http.request_timeout = Duration::from_secs(2);
    settings.http.connect_timeout = Duration::from_secs(1);
    settings.accounts.allow_private_hosts = allow_private;

    let clock = Arc::new(ManualClock::new(now));
    let clock_trait: Arc<dyn Clock> = clock.clone();
    let agent = BlueskyAgent::new(Arc::clone(&clock_trait)).with_video_host(world.tls.origin());
    let mut agents = AgentRegistry::new();
    agents.register(Arc::new(agent)).unwrap();
    let registered = vec![(bluesky(), "Bluesky".to_owned())];
    PlatformRepo::upsert_registered(pool, &registered)
        .await
        .unwrap();
    let configs = postit_server::platforms::resolve_platform_configs(&settings, &agents).unwrap();
    let ids = compose::system_ids();
    let media = compose::media_service(&settings, pool, &ids, &clock_trait).unwrap();
    let http = postit_http::build_client(&settings.http).unwrap();
    let vault = postit_vault::Vault::from_settings(&settings.vault).unwrap();
    let jobs = JobQueue::new(pool.clone(), Arc::clone(&ids), Arc::clone(&clock_trait));
    let outbox = MailOutbox::new(jobs.clone());
    let notifier = compose::notifier(&settings, &ids, &clock_trait, &jobs, &outbox);
    let accounts = compose::account_service(
        &settings,
        Environment::Development,
        pool,
        &http,
        &vault,
        Arc::new(postit_oauth::PlatformCatalog::new(agents, configs)),
        &media,
        &compose::email_links(&settings).unwrap(),
        &notifier,
        &jobs,
        &ids,
        &clock_trait,
    )
    .unwrap();
    {
        let mut conn = pool.acquire().await.unwrap();
        AppSettingsRepo::seed_defaults(&mut conn, true)
            .await
            .unwrap();
    }
    let owner = match owner {
        Some(owner) => owner,
        None => seed_user(pool, "active").await,
    };
    let publishing = compose::publishing(compose::PublishingParts {
        settings: &settings,
        pool,
        accounts: &accounts,
        media: &media,
        notifier: &notifier,
        jobs: &jobs,
        ids: &ids,
        clock: &clock_trait,
        shutdown: tokio_util::sync::CancellationToken::new(),
        compiled_platforms: vec![bluesky()],
    });
    Fx {
        pool: pool.clone(),
        pds: Arc::clone(&world.pds),
        settings,
        clock,
        accounts,
        publishing,
        media,
        scope: OwnerScope::own(owner),
        owner,
        server_field: world.tls.host_port(),
        _dir: dir,
        _media: media_dir,
    }
}

impl Fx {
    pub fn values(&self, password: &str) -> Map<String, Value> {
        let Value::Object(values) = json!({
            "handle": HANDLE,
            "app_password": password,
            "server": self.server_field,
        }) else {
            unreachable!()
        };
        values
    }

    pub async fn start_credentials(&self, password: &str) -> Result<CredentialCheck, AccountError> {
        self.accounts
            .start_credentials(&self.scope, &bluesky(), self.values(password))
            .await
    }

    pub async fn connect_with(&self, password: &str) -> Result<AccountId, AccountError> {
        let check = self.start_credentials(password).await?;
        let confirmed = self
            .accounts
            .confirm(
                &self.scope,
                check.pending.unwrap().0.as_str(),
                None,
                AuditContext::default(),
            )
            .await?;
        Ok(confirmed.connected[0].0.id)
    }

    pub async fn connect(&self) -> AccountId {
        self.connect_with(PASSWORD).await.unwrap()
    }

    pub async fn upload(&self, name: &str, bytes: Vec<u8>) -> MediaAssetId {
        let declared = bytes.len() as u64;
        let stream =
            futures::stream::iter(vec![Ok::<_, std::io::Error>(Bytes::from(bytes))]).boxed();
        self.media
            .service
            .upload(&self.scope, name, declared, stream)
            .await
            .unwrap()
            .id
    }

    pub async fn publish_job(
        &self,
        text: &str,
        media: &[MediaAssetId],
        accounts: &[AccountId],
        smaller_copies: &[(AccountId, MediaAssetId)],
    ) -> Vec<Dispatch> {
        let post = PostId::from_uuid(Uuid::now_v7());
        let mut tx = self.pool.begin().await.unwrap();
        PostRepo::create(
            &mut tx,
            &self.scope,
            NewPost {
                id: post,
                kind: PostKind::Post,
                reply_to: None,
                campaign_id: None,
                text: text.to_owned(),
                link: None,
                tags: vec![],
                disclose_ai_generated: false,
            },
        )
        .await
        .unwrap();
        let locked = PostRepo::lock(&mut tx, &self.scope, post, None)
            .await
            .unwrap();
        let mut version = locked.post().version;
        if !media.is_empty() {
            let items: Vec<PostMediaItem> = media
                .iter()
                .enumerate()
                .map(|(i, id)| PostMediaItem {
                    media_id: *id,
                    position: i32::try_from(i).unwrap(),
                    alt_text: None,
                })
                .collect();
            PostRepo::set_media(&mut tx, &locked, &items).await.unwrap();
            version += 1;
        }
        tx.commit().await.unwrap();
        self.publishing
            .create_job(
                &self.scope,
                post,
                PublishInput {
                    targets: accounts.to_vec(),
                    at: None,
                    native_schedule: false,
                    dry_run: false,
                    confirm: true,
                    if_match: PostVersion(version),
                    smaller_copies: smaller_copies.to_vec(),
                },
                AuditContext::default(),
            )
            .await
            .unwrap()
            .deliveries
    }

    pub async fn run(&self, dispatch: Dispatch) {
        run_publish(&self.publishing, PublishDelivery::from(dispatch))
            .await
            .unwrap();
    }

    /// The delivery's current job, with its generation as stored now.
    pub async fn current(&self, delivery: DeliveryId) -> PublishDelivery {
        let generation: i32 =
            sqlx::query_scalar("SELECT dispatch_gen FROM deliveries WHERE id = $1")
                .bind(delivery.as_uuid())
                .fetch_one(&self.pool)
                .await
                .unwrap();
        PublishDelivery {
            delivery: delivery.as_uuid(),
            dispatch_gen: generation,
        }
    }

    pub async fn run_current(&self, delivery: DeliveryId) {
        let job = self.current(delivery).await;
        run_publish(&self.publishing, job).await.unwrap();
    }

    pub async fn delivery(&self, delivery: DeliveryId) -> Delivery {
        let mut conn = self.pool.acquire().await.unwrap();
        DeliveryRepo::get(&mut conn, &self.scope, delivery)
            .await
            .unwrap()
    }

    pub async fn answer(&self, delivery: DeliveryId) -> DeliveryDto {
        let row = self.delivery(delivery).await;
        let resumes_at = self.publishing.resumes_at(&row, self.clock.now());
        DeliveryDto::new(row, None, Vec::new(), resumes_at)
    }

    pub async fn state(&self, delivery: DeliveryId) -> String {
        sqlx::query_scalar("SELECT state FROM deliveries WHERE id = $1")
            .bind(delivery.as_uuid())
            .fetch_one(&self.pool)
            .await
            .unwrap()
    }

    pub async fn account_status(&self, account: AccountId) -> (String, String) {
        sqlx::query_as(
            "SELECT a.status, g.status FROM connected_accounts a \
             JOIN account_grants g ON g.id = a.grant_id WHERE a.id = $1",
        )
        .bind(account.as_uuid())
        .fetch_one(&self.pool)
        .await
        .unwrap()
    }
}
