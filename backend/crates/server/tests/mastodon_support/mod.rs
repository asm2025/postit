//! A TLS Mastodon server for engine tests, plus the fixture: real settings, real media
//! service, real account and publishing services over a test Mastodon server.
//!
//! Each Mastodon test binary compiles this module and uses a different subset of its helpers,
//! so a helper used by only one binary carries a targeted `#[allow(dead_code)]`.
#![allow(clippy::unwrap_used, clippy::expect_used, clippy::panic)]

use std::collections::{HashMap, HashSet};
use std::io::Write as _;
use std::sync::{Arc, Mutex, PoisonError};
use std::time::Duration;

use base64::Engine as _;
use base64::engine::general_purpose::STANDARD;
use bytes::Bytes;
use chrono::{DateTime, SecondsFormat, Utc};
use futures::StreamExt as _;
use postit_agent_kit::testkit::responders;
use postit_agent_mastodon::MastodonAgent;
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
use postit_data::publishing::{Delivery, DeliveryRepo, Dispatch};
use postit_data::testkit::seed_user;
use postit_jobs::JobQueue;
use postit_mail::MailOutbox;
use postit_oauth::{AccountError, AccountService, CredentialCheck};
use postit_publishing::reconcile::run_reconcile;
use postit_publishing::{
    PostDraft, PostMediaInput, PublishDelivery, PublishInput, PublishingService, ReconcileDelivery,
    run_publish,
};
use postit_server::compose;
use rustls::pki_types::{CertificateDer, PrivateKeyDer, PrivatePkcs8KeyDer};
use serde_json::{Map, Value, json};
use sqlx::PgPool;
use tempfile::NamedTempFile;
use tokio::net::{TcpListener, TcpStream};
use tokio::task::JoinHandle;
use tokio_rustls::TlsAcceptor;
use wiremock::matchers::{method, path, path_regex};
use wiremock::{Mock, MockServer, Request, ResponseTemplate};

pub const SERVER_DOMAIN: &str = "social.example";
pub const ACCOUNT_ID: &str = "42";
pub const USERNAME: &str = "ann";
pub const ACCT: &str = "ann@social.example";
pub const DISPLAY_NAME: &str = "Ann Example";
pub const ACCESS_TOKEN: &str = "mastodon-access-token-abc123";
pub const AVATAR: &str = "https://cdn.example/ann.png";

const SOURCE_PATH: &str = r"^/api/v1/statuses/[^/]+/source$";
const MEDIA_ITEM_PATH: &str = r"^/api/v1/media/[^/]+$";

include!("../../../agents/mastodon/tests/common/test_tls.rs");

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
            task,
        }
    }

    pub fn host_port(&self) -> String {
        format!("127.0.0.1:{}", self.port)
    }
}

#[allow(dead_code)]
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum StatusBehavior {
    Ok,
    LostAfterStore,
    LostBeforeStore,
    Refused,
}

#[allow(dead_code)]
#[derive(Debug, Clone)]
pub struct Uploaded {
    pub bytes: usize,
    pub mime: String,
}

#[allow(dead_code)]
#[derive(Debug, Clone)]
pub struct StatusView {
    pub id: String,
    pub text: String,
    pub spoiler_text: String,
    pub url: String,
    pub media_count: usize,
    pub created_at: DateTime<Utc>,
    pub visible: bool,
}

#[derive(Clone)]
struct StatusRecord {
    id: String,
    text: String,
    spoiler_text: String,
    media_count: usize,
    url: String,
    created_at: DateTime<Utc>,
    visible: bool,
}

struct KeyRecord {
    status_id: String,
    url: String,
    expires_at: DateTime<Utc>,
    finished: bool,
}

struct State {
    max_characters: u32,
    max_media_attachments: u32,
    image_size_limit: u64,
    image_matrix_limit: u64,
    video_size_limit: u64,
    video_matrix_limit: u64,
    supported_mime_types: Vec<String>,
    key_lock: bool,
    statuses: Vec<StatusRecord>,
    next_id: u64,
    media: HashSet<String>,
    next_media: u64,
    uploads: Vec<Uploaded>,
    behavior: StatusBehavior,
    status_posts: usize,
    keys: HashMap<String, KeyRecord>,
}

/// A small Mastodon server keeping statuses, media, and idempotency keys, with switches for
/// lost answers, refused posts, and the server's limits.
pub struct Mastodon {
    state: Mutex<State>,
    clock: Mutex<Option<Arc<dyn Clock>>>,
}

impl Mastodon {
    pub fn new(key_lock: bool) -> Self {
        Self {
            state: Mutex::new(State {
                max_characters: 500,
                max_media_attachments: 4,
                image_size_limit: 16_777_216,
                image_matrix_limit: 33_177_600,
                video_size_limit: 103_809_024,
                video_matrix_limit: 8_294_400,
                supported_mime_types: vec![
                    "image/jpeg",
                    "image/png",
                    "image/webp",
                    "image/gif",
                    "video/mp4",
                    "video/quicktime",
                    "audio/mpeg",
                ]
                .into_iter()
                .map(str::to_owned)
                .collect(),
                key_lock,
                statuses: Vec::new(),
                next_id: 0,
                media: HashSet::new(),
                next_media: 0,
                uploads: Vec::new(),
                behavior: StatusBehavior::Ok,
                status_posts: 0,
                keys: HashMap::new(),
            }),
            clock: Mutex::new(None),
        }
    }

    pub fn set_clock(&self, clock: Arc<dyn Clock>) {
        *self.clock.lock().unwrap_or_else(PoisonError::into_inner) = Some(clock);
    }

    fn now(&self) -> DateTime<Utc> {
        self.clock
            .lock()
            .unwrap_or_else(PoisonError::into_inner)
            .as_ref()
            .map_or_else(Utc::now, |clock| clock.now())
    }

    #[allow(dead_code)]
    pub fn set_text_limit(&self, max_characters: u32) {
        self.state
            .lock()
            .unwrap_or_else(PoisonError::into_inner)
            .max_characters = max_characters;
    }

    #[allow(dead_code)]
    pub fn set_image_size_limit(&self, bytes: u64) {
        self.state
            .lock()
            .unwrap_or_else(PoisonError::into_inner)
            .image_size_limit = bytes;
    }

    #[allow(dead_code)]
    pub fn set_status_behavior(&self, behavior: StatusBehavior) {
        self.state
            .lock()
            .unwrap_or_else(PoisonError::into_inner)
            .behavior = behavior;
    }

    /// Adds a status the tests place directly, as one that appeared on the server.
    #[allow(dead_code)]
    pub fn add_status(&self, text: &str, attachments: usize, created_at: DateTime<Utc>) -> String {
        let mut state = self.state.lock().unwrap_or_else(PoisonError::into_inner);
        state.next_id += 1;
        let id = state.next_id.to_string();
        let url = format!("https://{SERVER_DOMAIN}/@ann/{id}");
        state.statuses.push(StatusRecord {
            id: id.clone(),
            text: text.to_owned(),
            spoiler_text: String::new(),
            media_count: attachments,
            url,
            created_at,
            visible: true,
        });
        id
    }

    #[allow(dead_code)]
    pub fn set_visible(&self, id: &str, visible: bool) {
        if let Some(status) = self
            .state
            .lock()
            .unwrap_or_else(PoisonError::into_inner)
            .statuses
            .iter_mut()
            .find(|status| status.id == id)
        {
            status.visible = visible;
        }
    }

    #[allow(dead_code)]
    pub fn statuses(&self) -> Vec<StatusView> {
        self.state
            .lock()
            .unwrap_or_else(PoisonError::into_inner)
            .statuses
            .iter()
            .map(|status| StatusView {
                id: status.id.clone(),
                text: status.text.clone(),
                spoiler_text: status.spoiler_text.clone(),
                url: status.url.clone(),
                media_count: status.media_count,
                created_at: status.created_at,
                visible: status.visible,
            })
            .collect()
    }

    #[allow(dead_code)]
    pub fn uploads(&self) -> Vec<Uploaded> {
        self.state
            .lock()
            .unwrap_or_else(PoisonError::into_inner)
            .uploads
            .clone()
    }

    #[allow(dead_code)]
    pub fn status_post_count(&self) -> usize {
        self.state
            .lock()
            .unwrap_or_else(PoisonError::into_inner)
            .status_posts
    }

    fn authorized(request: &Request) -> bool {
        let expected = format!("Bearer {ACCESS_TOKEN}");
        request
            .headers
            .get("authorization")
            .and_then(|value| value.to_str().ok())
            == Some(expected.as_str())
    }

    fn unauthorized() -> ResponseTemplate {
        ResponseTemplate::new(401).set_body_json(json!({"error": "The access token is invalid"}))
    }

    fn handle_instance(&self) -> ResponseTemplate {
        let state = self.state.lock().unwrap_or_else(PoisonError::into_inner);
        ResponseTemplate::new(200).set_body_json(json!({
            "domain": SERVER_DOMAIN,
            "version": "4.2.1",
            "configuration": {
                "statuses": {
                    "max_characters": state.max_characters,
                    "max_media_attachments": state.max_media_attachments,
                    "characters_reserved_per_url": 23,
                },
                "media_attachments": {
                    "description_limit": 1_500,
                    "image_size_limit": state.image_size_limit,
                    "image_matrix_limit": state.image_matrix_limit,
                    "video_size_limit": state.video_size_limit,
                    "video_matrix_limit": state.video_matrix_limit,
                    "supported_mime_types": state.supported_mime_types,
                },
            },
        }))
    }

    fn handle_verify(request: &Request) -> ResponseTemplate {
        if !Self::authorized(request) {
            return Self::unauthorized();
        }
        ResponseTemplate::new(200).set_body_json(json!({
            "id": ACCOUNT_ID,
            "username": USERNAME,
            "acct": ACCT,
            "display_name": DISPLAY_NAME,
            "avatar": AVATAR,
        }))
    }

    fn status_json(status: &StatusRecord) -> Value {
        json!({
            "id": status.id,
            "created_at": status.created_at.to_rfc3339_opts(SecondsFormat::Millis, true),
            "url": status.url,
            "spoiler_text": status.spoiler_text,
            "media_attachments": (0..status.media_count)
                .map(|i| json!({"id": format!("a{i}")}))
                .collect::<Vec<_>>(),
            "content": format!("<p>{}</p>", status.text),
            "reblog": Value::Null,
        })
    }

    fn handle_list(&self, request: &Request) -> ResponseTemplate {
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
            .filter(|status| status.visible)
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
        if !Self::authorized(request) {
            return Self::unauthorized();
        }
        let Some((bytes, mime)) = multipart_file(&request.body) else {
            return ResponseTemplate::new(422)
                .set_body_json(json!({"error": "Validation failed: File can't be blank"}));
        };
        let mut state = self.state.lock().unwrap_or_else(PoisonError::into_inner);
        state.next_media += 1;
        let id = format!("m{}", state.next_media);
        state.media.insert(id.clone());
        state.uploads.push(Uploaded { bytes, mime });
        drop(state);
        ResponseTemplate::new(202).set_body_json(json!({"id": id, "url": Value::Null}))
    }

    fn handle_media_item(&self, request: &Request) -> ResponseTemplate {
        if !Self::authorized(request) {
            return Self::unauthorized();
        }
        let segments: Vec<&str> = request.url.path().split('/').collect();
        let id = segments.last().copied().unwrap_or_default();
        let state = self.state.lock().unwrap_or_else(PoisonError::into_inner);
        if state.media.contains(id) {
            ResponseTemplate::new(200).set_body_json(json!({"id": id, "url": Value::Null}))
        } else {
            ResponseTemplate::new(404).set_body_json(json!({"error": "Record not found"}))
        }
    }

    fn store_status(
        &self,
        pairs: &[(String, String)],
        now: DateTime<Utc>,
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
        let media_count = pairs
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
            media_count,
            url: url.clone(),
            created_at: now,
            visible: true,
        });
        if let Some(key) = key {
            // Kept for one hour from the first request's finish.
            state.keys.insert(
                key.to_owned(),
                KeyRecord {
                    status_id: id.clone(),
                    url: url.clone(),
                    expires_at: now + chrono::Duration::hours(1),
                    finished,
                },
            );
        }
        (id, url)
    }

    fn handle_post_status(&self, request: &Request) -> ResponseTemplate {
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
        let behavior = {
            let mut state = self.state.lock().unwrap_or_else(PoisonError::into_inner);
            state.status_posts += 1;
            state.behavior
        };
        if behavior == StatusBehavior::Refused {
            return ResponseTemplate::new(422)
                .set_body_json(json!({"error": "Validation failed: Status is too long"}));
        }
        if let Some(key) = &key {
            let found = {
                let state = self.state.lock().unwrap_or_else(PoisonError::into_inner);
                state.keys.get(key).and_then(|record| {
                    let usable = now <= record.expires_at && (state.key_lock || record.finished);
                    usable.then(|| (record.status_id.clone(), record.url.clone()))
                })
            };
            if let Some((id, url)) = found {
                return ResponseTemplate::new(200).set_body_json(json!({"id": id, "url": url}));
            }
        }
        match behavior {
            StatusBehavior::LostBeforeStore => responders::dropped(),
            StatusBehavior::LostAfterStore => {
                let _ = self.store_status(&pairs, now, key.as_deref(), false);
                responders::dropped()
            }
            StatusBehavior::Ok => {
                let (id, url) = self.store_status(&pairs, now, key.as_deref(), true);
                ResponseTemplate::new(200).set_body_json(json!({"id": id, "url": url}))
            }
            StatusBehavior::Refused => unreachable!(),
        }
    }

    async fn mount(self: &Arc<Self>, server: &MockServer) {
        let mastodon = Arc::clone(self);
        Mock::given(method("GET"))
            .and(path("/api/v2/instance"))
            .respond_with(move |_: &Request| mastodon.handle_instance())
            .mount(server)
            .await;
        Mock::given(method("GET"))
            .and(path("/api/v1/accounts/verify_credentials"))
            .respond_with(|request: &Request| Mastodon::handle_verify(request))
            .mount(server)
            .await;
        let mastodon = Arc::clone(self);
        Mock::given(method("GET"))
            .and(path(format!("/api/v1/accounts/{ACCOUNT_ID}/statuses")))
            .respond_with(move |request: &Request| mastodon.handle_list(request))
            .mount(server)
            .await;
        let mastodon = Arc::clone(self);
        Mock::given(method("GET"))
            .and(path_regex(SOURCE_PATH))
            .respond_with(move |request: &Request| mastodon.handle_source(request))
            .mount(server)
            .await;
        let mastodon = Arc::clone(self);
        Mock::given(method("GET"))
            .and(path_regex(MEDIA_ITEM_PATH))
            .respond_with(move |request: &Request| mastodon.handle_media_item(request))
            .mount(server)
            .await;
        let mastodon = Arc::clone(self);
        Mock::given(method("POST"))
            .and(path("/api/v2/media"))
            .respond_with(move |request: &Request| mastodon.handle_upload(request))
            .mount(server)
            .await;
        let mastodon = Arc::clone(self);
        Mock::given(method("POST"))
            .and(path("/api/v1/statuses"))
            .respond_with(move |request: &Request| mastodon.handle_post_status(request))
            .mount(server)
            .await;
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

/// The bytes and MIME type of the multipart form's `file` part.
fn multipart_file(body: &[u8]) -> Option<(usize, String)> {
    let marker = b"name=\"file\"";
    let at = find_bytes(body, marker)?;
    let after = &body[at..];
    let headers_end = find_bytes(after, b"\r\n\r\n")?;
    let headers = String::from_utf8_lossy(&after[..headers_end]).to_ascii_lowercase();
    let mime = headers
        .lines()
        .find_map(|line| {
            line.trim()
                .strip_prefix("content-type:")
                .map(|value| value.trim().to_owned())
        })
        .unwrap_or_else(|| "application/octet-stream".to_owned());
    let content_start = at + headers_end + 4;
    let rest = &body[content_start..];
    let content_len = find_bytes(rest, b"\r\n--").unwrap_or(rest.len());
    Some((content_len, mime))
}

/// Everything a Mastodon test needs to keep alive: the TLS proxy, the server, and its CA file.
pub struct World {
    pub tls: TlsMock,
    pub mastodon: Arc<Mastodon>,
    pub ca: NamedTempFile,
}

pub async fn world() -> World {
    let tls = TlsMock::start().await;
    let mastodon = Arc::new(Mastodon::new(false));
    mastodon.mount(&tls.mock).await;
    let mut ca = NamedTempFile::new().unwrap();
    ca.write_all(CA_PEM.as_bytes()).unwrap();
    ca.flush().unwrap();
    World { tls, mastodon, ca }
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

    #[allow(dead_code)]
    pub fn set(&self, now: DateTime<Utc>) {
        *self.now.lock().unwrap_or_else(PoisonError::into_inner) = now;
    }
}

impl Clock for ManualClock {
    fn now(&self) -> DateTime<Utc> {
        *self.now.lock().unwrap_or_else(PoisonError::into_inner)
    }
}

fn mastodon() -> PlatformId {
    PlatformId::new("mastodon").unwrap()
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

/// A real JPEG over 2,000,000 bytes, so the agent has to send a smaller copy when the server
/// lowers its limit.
#[allow(dead_code)]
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

pub struct Fx {
    pub pool: PgPool,
    pub mastodon: Arc<Mastodon>,
    pub clock: Arc<ManualClock>,
    pub accounts: AccountService,
    pub publishing: PublishingService,
    #[allow(dead_code)]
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
    settings.http.extra_ca_files = vec![world.ca.path().to_path_buf()];
    settings.http.request_timeout = Duration::from_secs(2);
    settings.http.connect_timeout = Duration::from_secs(1);
    settings.accounts.allow_private_hosts = allow_private;

    let clock = Arc::new(ManualClock::new(now));
    let clock_trait: Arc<dyn Clock> = clock.clone();
    world.mastodon.set_clock(Arc::clone(&clock_trait));
    let agent = MastodonAgent::new(Arc::clone(&clock_trait))
        .with_post_timeout(Duration::from_secs(1))
        .with_poll_interval(Duration::from_millis(5));
    let mut agents = AgentRegistry::new();
    agents.register(Arc::new(agent)).unwrap();
    let registered = vec![(mastodon(), "Mastodon".to_owned())];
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
        compiled_platforms: vec![mastodon()],
    });
    Fx {
        pool: pool.clone(),
        mastodon: Arc::clone(&world.mastodon),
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
    pub fn values(&self) -> Map<String, Value> {
        let Value::Object(values) = json!({
            "server": self.server_field,
            "access_token": ACCESS_TOKEN,
        }) else {
            unreachable!()
        };
        values
    }

    pub async fn start_credentials(&self) -> Result<CredentialCheck, AccountError> {
        self.accounts
            .start_credentials(&self.scope, &mastodon(), self.values())
            .await
    }

    pub async fn connect(&self) -> AccountId {
        let check = self.start_credentials().await.unwrap();
        let confirmed = self
            .accounts
            .confirm(
                &self.scope,
                check.pending.unwrap().0.as_str(),
                None,
                AuditContext::default(),
            )
            .await
            .unwrap();
        confirmed.connected[0].0.id
    }

    #[allow(dead_code)]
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

    #[allow(dead_code)]
    pub async fn create_post(
        &self,
        text: &str,
        media: &[MediaAssetId],
        accounts: &[AccountId],
    ) -> (PostId, PostVersion) {
        let draft = PostDraft {
            kind: PostKind::Post,
            reply_to: None,
            campaign_id: None,
            text: text.to_owned(),
            link: None,
            tags: Vec::new(),
            disclose_ai_generated: false,
            media: media
                .iter()
                .map(|&media_id| PostMediaInput {
                    media_id,
                    alt_text: None,
                })
                .collect(),
            targets: accounts.to_vec(),
        };
        let view = self
            .publishing
            .posts()
            .create(&self.scope, draft, None)
            .await
            .unwrap();
        (view.post.id, PostVersion(view.post.version))
    }

    #[allow(dead_code)]
    pub async fn publish_post(
        &self,
        post: PostId,
        version: PostVersion,
        accounts: &[AccountId],
        at: Option<DateTime<Utc>>,
        smaller_copies: &[(AccountId, MediaAssetId)],
    ) -> Vec<Dispatch> {
        self.publishing
            .create_job(
                &self.scope,
                post,
                PublishInput {
                    targets: accounts.to_vec(),
                    at,
                    native_schedule: false,
                    dry_run: false,
                    confirm: true,
                    if_match: version,
                    smaller_copies: smaller_copies.to_vec(),
                },
                AuditContext::default(),
            )
            .await
            .unwrap()
            .deliveries
    }

    pub async fn publish_job(
        &self,
        text: &str,
        media: &[MediaAssetId],
        accounts: &[AccountId],
        smaller_copies: &[(AccountId, MediaAssetId)],
    ) -> Vec<Dispatch> {
        let (post, version) = self.create_post(text, media, accounts).await;
        self.publish_post(post, version, accounts, None, smaller_copies)
            .await
    }

    #[allow(dead_code)]
    pub async fn publish_job_at(
        &self,
        text: &str,
        media: &[MediaAssetId],
        accounts: &[AccountId],
        at: DateTime<Utc>,
        smaller_copies: &[(AccountId, MediaAssetId)],
    ) -> Vec<Dispatch> {
        let (post, version) = self.create_post(text, media, accounts).await;
        self.publish_post(post, version, accounts, Some(at), smaller_copies)
            .await
    }

    pub async fn run(&self, dispatch: Dispatch) {
        run_publish(&self.publishing, PublishDelivery::from(dispatch))
            .await
            .unwrap();
    }

    #[allow(dead_code)]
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

    #[allow(dead_code)]
    pub async fn run_current(&self, delivery: DeliveryId) {
        let job = self.current(delivery).await;
        run_publish(&self.publishing, job).await.unwrap();
    }

    #[allow(dead_code)]
    pub async fn reconcile(&self, delivery: DeliveryId) {
        let (dispatch_gen, check_seq): (i32, i32) =
            sqlx::query_as("SELECT dispatch_gen, check_seq FROM deliveries WHERE id = $1")
                .bind(delivery.as_uuid())
                .fetch_one(&self.pool)
                .await
                .unwrap();
        run_reconcile(
            &self.publishing,
            ReconcileDelivery {
                delivery: delivery.as_uuid(),
                dispatch_gen,
                attempt: check_seq,
            },
        )
        .await
        .unwrap();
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

    #[allow(dead_code)]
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

    #[allow(dead_code)]
    pub async fn notices(&self) -> Vec<postit_core::Notice> {
        let mut conn = self.pool.acquire().await.unwrap();
        postit_notify::notifications_for(&mut conn, self.owner)
            .await
            .into_iter()
            .map(|row| row.notice)
            .collect()
    }
}
