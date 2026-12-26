// A small stateful Mastodon server shared by the Mastodon agent's conformance tests and the
// server's engine tests: instance limits, credentials, own posts and their source, media
// upload and polling, and status creation with a key lock or without one.

use std::collections::{HashMap, HashSet};
use std::sync::atomic::{AtomicUsize, Ordering};
use std::sync::{Arc, Mutex, PoisonError};
use std::time::{Duration, Instant};

use async_trait::async_trait;
use chrono::{DateTime, SecondsFormat, Utc};
use postit_agent_kit::testkit::conformance::{Fault, Faults};
use postit_agent_kit::testkit::responders;
use postit_core::Clock;
use serde_json::{Value, json};
use wiremock::matchers::{method, path, path_regex};
use wiremock::{Mock, MockServer, Request, ResponseTemplate};

pub const SERVER_DOMAIN: &str = "social.example";
pub const ACCOUNT_ID: &str = "42";
pub const USERNAME: &str = "ann";
pub const ACCT: &str = "ann@social.example";
pub const DISPLAY_NAME: &str = "Ann Example";
pub const ACCESS_TOKEN: &str = "mastodon-access-token-abc123";
pub const AVATAR: &str = "https://cdn.example/ann.png";

const AUTH_HEADER: &str = "Bearer mastodon-access-token-abc123";
const SOURCE_PATH: &str = r"^/api/v1/statuses/[^/]+/source$";
const MEDIA_ITEM_PATH: &str = r"^/api/v1/media/[^/]+$";

#[derive(Default)]
struct Counters {
    remote: AtomicUsize,
    mutating: AtomicUsize,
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
    stored_at: Instant,
    delay: Option<Duration>,
    finished: bool,
    expires_at: DateTime<Utc>,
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
    keys: HashMap<String, KeyRecord>,
    next_id: u64,
    media: HashSet<String>,
    uploads: Vec<Uploaded>,
    next_media: u64,
    behavior: StatusBehavior,
    status_posts: usize,
    armed: Option<Fault>,
    first_post_delay: Option<Duration>,
    first_post_signaled: bool,
}

/// A Mastodon server with a key lock or without one, a switch for lost and refused answers,
/// and a switch for the conformance faults.
pub struct MockMastodon {
    state: Mutex<State>,
    counters: Counters,
    first_started: tokio::sync::Notify,
    clock: Mutex<Option<Arc<dyn Clock>>>,
}

impl MockMastodon {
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
                keys: HashMap::new(),
                next_id: 0,
                media: HashSet::new(),
                uploads: Vec::new(),
                next_media: 0,
                behavior: StatusBehavior::Ok,
                status_posts: 0,
                armed: None,
                first_post_delay: None,
                first_post_signaled: false,
            }),
            counters: Counters::default(),
            first_started: tokio::sync::Notify::new(),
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
    pub fn status_count(&self) -> usize {
        self.state
            .lock()
            .unwrap_or_else(PoisonError::into_inner)
            .statuses
            .len()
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

    #[allow(dead_code)]
    pub fn set_first_post_delay(&self, delay: Duration) {
        let mut state = self.state.lock().unwrap_or_else(PoisonError::into_inner);
        state.first_post_delay = Some(delay);
        state.first_post_signaled = false;
    }

    #[allow(dead_code)]
    pub async fn wait_first_post_started(&self) {
        self.first_started.notified().await;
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

    fn authorized(request: &Request) -> bool {
        request
            .headers
            .get("authorization")
            .and_then(|value| value.to_str().ok())
            == Some(AUTH_HEADER)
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

    fn existing_key(&self, key: &str, now: DateTime<Utc>) -> Option<(String, String)> {
        let state = self.state.lock().unwrap_or_else(PoisonError::into_inner);
        let record = state.keys.get(key)?;
        if now > record.expires_at {
            return None;
        }
        let completed = record.finished
            || record
                .delay
                .is_none_or(|delay| record.stored_at.elapsed() >= delay);
        (state.key_lock || completed).then(|| (record.status_id.clone(), record.url.clone()))
    }

    fn store_status(
        &self,
        pairs: &[(String, String)],
        created_at: DateTime<Utc>,
        key: Option<&str>,
        delay: Option<Duration>,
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
            created_at,
            visible: true,
        });
        if let Some(key) = key {
            let delay = delay.unwrap_or_default();
            let span =
                chrono::Duration::from_std(delay).unwrap_or_else(|_| chrono::Duration::zero());
            state.keys.insert(
                key.to_owned(),
                KeyRecord {
                    status_id: id.clone(),
                    url: url.clone(),
                    stored_at: Instant::now(),
                    delay: (delay > Duration::ZERO).then_some(delay),
                    finished: delay.is_zero(),
                    expires_at: created_at + span + chrono::Duration::hours(1),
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

    fn handle_instance(&self) -> ResponseTemplate {
        self.remote();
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
        let Some((bytes, mime)) = multipart_file(request) else {
            return ResponseTemplate::new(422)
                .set_body_json(json!({"error": "Validation failed: File can't be blank"}));
        };
        let mut state = self.state.lock().unwrap_or_else(PoisonError::into_inner);
        state.next_media += 1;
        let id = format!("m{}", state.next_media);
        state.media.insert(id.clone());
        state.uploads.push(Uploaded { bytes, mime });
        drop(state);
        self.mutated();
        ResponseTemplate::new(202).set_body_json(json!({"id": id, "url": Value::Null}))
    }

    fn handle_media_item(&self, request: &Request) -> ResponseTemplate {
        self.remote();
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
        let behavior = {
            let mut state = self.state.lock().unwrap_or_else(PoisonError::into_inner);
            state.status_posts += 1;
            state.behavior
        };
        if let Some(fault) = self.armed() {
            match fault {
                Fault::AcceptedThenLost => {
                    self.store_status(&pairs, now, key.as_deref(), None);
                    return responders::dropped();
                }
                Fault::Malformed => {
                    self.store_status(&pairs, now, key.as_deref(), None);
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
        // A key that already stored a status answers it even when the scripted behavior now
        // refuses posts: idempotent replay wins over `Refused`.
        if let Some(key) = &key
            && let Some((id, url)) = self.existing_key(key, now)
        {
            return ResponseTemplate::new(200).set_body_json(json!({"id": id, "url": url}));
        }
        if behavior == StatusBehavior::Refused {
            return ResponseTemplate::new(422)
                .set_body_json(json!({"error": "Validation failed: Status is too long"}));
        }
        if behavior == StatusBehavior::LostBeforeStore {
            return responders::dropped();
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
        let (id, url) = self.store_status(&pairs, now, key.as_deref(), delay);
        if behavior == StatusBehavior::LostAfterStore {
            return responders::dropped();
        }
        let mut response = ResponseTemplate::new(200).set_body_json(json!({"id": id, "url": url}));
        if let Some(delay) = delay {
            self.first_started.notify_one();
            response = response.set_delay(delay);
        }
        response
    }

    pub async fn mount(self: &Arc<Self>, server: &MockServer) {
        let mock = Arc::clone(self);
        Mock::given(method("GET"))
            .and(path("/api/v2/instance"))
            .respond_with(move |_: &Request| mock.handle_instance())
            .mount(server)
            .await;
        let mock = Arc::clone(self);
        Mock::given(method("GET"))
            .and(path("/api/v1/accounts/verify_credentials"))
            .respond_with(move |request: &Request| {
                mock.remote();
                MockMastodon::handle_verify(request)
            })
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

fn multipart_boundary(content_type: &str) -> Option<String> {
    content_type.split(';').skip(1).find_map(|part| {
        let part = part.trim();
        let lower = part.to_ascii_lowercase();
        lower
            .starts_with("boundary=")
            .then(|| part[9..].trim().trim_matches('"').to_owned())
            .filter(|boundary| !boundary.is_empty())
    })
}

/// The bytes and MIME type of the multipart form's `file` part, cut at the boundary the
/// request named rather than at the first boundary-like bytes in the file.
fn multipart_file(request: &Request) -> Option<(usize, String)> {
    let content_type = request
        .headers
        .get("content-type")
        .and_then(|value| value.to_str().ok())?;
    let boundary = multipart_boundary(content_type)?;
    multipart_part(&request.body, &boundary, "file")
}

pub(super) fn multipart_part(body: &[u8], boundary: &str, name: &str) -> Option<(usize, String)> {
    let marker = format!("name=\"{name}\"");
    let at = find_bytes(body, marker.as_bytes())?;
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
    let delimiter = format!("\r\n--{boundary}");
    let content_len = find_bytes(rest, delimiter.as_bytes()).unwrap_or(rest.len());
    Some((content_len, mime))
}
