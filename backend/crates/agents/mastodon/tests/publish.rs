//! Publishing to Mastodon: text, media, shrinking, validation, repeats, and the error table,
//! against an HTTPS mock server.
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
use chrono::{SecondsFormat, TimeZone as _, Utc};
use common::{
    ACCESS_TOKEN, Fx, SERVER_DOMAIN, STATUSES_PATH, default_account, instance_json,
    scope_denied_json,
};
use postit_agent_kit::testkit::responders;
use postit_agent_mastodon::descriptor::descriptor;
use postit_agent_mastodon::{Instance, formats_from};
use postit_core::{
    AgentError, DeliveryId, EarlierAttempt, FormatSpec, ImageLimits, MediaAsset, MediaAssetId,
    MediaAssetState, MediaError, MediaItem, MediaKind, PostKind, PublishMode, PublishOutcome,
    PublishProgress, PublishRequest, RetryClass, ShrinkError, UserId, Variant, ViolationCode,
};
use serde_json::{Value, json};
use url::Url;
use uuid::Uuid;
use wiremock::matchers::{method, path};
use wiremock::{Mock, Request, ResponseTemplate};

const SCOPE_MESSAGE: &str = "This token lacks a permission. Create it again with read:accounts, \
                             read:statuses, write:statuses, and write:media.";
const REFUSED_MESSAGE: &str = "The server refused this post. Check the account in postit to read \
                               the server's current limits, then try again.";
const MOVED_MESSAGE: &str = "this server has moved; connect the account again with its new address";
const CANNOT_POST_MESSAGE: &str = "This Mastodon server does not let the account post.";

struct Progress {
    saved: Mutex<Vec<String>>,
    cancel: Arc<AtomicBool>,
}

impl Progress {
    fn new() -> Self {
        Self {
            saved: Mutex::new(Vec::new()),
            cancel: Arc::new(AtomicBool::new(false)),
        }
    }

    fn canceled() -> Self {
        let progress = Self::new();
        progress.cancel.store(true, Ordering::SeqCst);
        progress
    }

    fn cancel_flag(&self) -> Arc<AtomicBool> {
        Arc::clone(&self.cancel)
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

fn id(n: u128) -> DeliveryId {
    DeliveryId::from_uuid(Uuid::from_u128(n))
}

fn asset(n: u128, kind: MediaKind, mime: &str, bytes: u64, dims: Option<(u32, u32)>) -> MediaAsset {
    MediaAsset {
        id: MediaAssetId::from_uuid(Uuid::from_u128(n)),
        owner_id: UserId::from_uuid(Uuid::from_u128(1)),
        kind,
        mime: mime.to_owned(),
        bytes,
        width: dims.map(|d| d.0),
        height: dims.map(|d| d.1),
        duration_ms: None,
        sha256: None,
        state: MediaAssetState::Ready,
        animated: false,
        derived_from: None,
    }
}

fn image(n: u128, bytes: u64, dims: Option<(u32, u32)>) -> MediaAsset {
    asset(n, MediaKind::Image, "image/jpeg", bytes, dims)
}

fn video(n: u128, bytes: u64, dims: Option<(u32, u32)>) -> MediaAsset {
    asset(n, MediaKind::Video, "video/mp4", bytes, dims)
}

fn variant(text: &str, items: &[(MediaAsset, Option<&str>)], options: Value) -> Variant {
    Variant {
        target: default_account(),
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

fn text_variant(text: &str) -> Variant {
    variant(text, &[], json!({}))
}

fn request<'a>(
    variant: &'a Variant,
    assets: &'a [MediaAsset],
    key: DeliveryId,
    mode: PublishMode,
) -> PublishRequest<'a> {
    request_with_formats(variant, assets, key, mode, &[])
}

fn request_with_formats<'a>(
    variant: &'a Variant,
    assets: &'a [MediaAsset],
    key: DeliveryId,
    mode: PublishMode,
    formats: &'a [FormatSpec],
) -> PublishRequest<'a> {
    PublishRequest {
        variant,
        assets,
        mode,
        native_publish_at: None,
        container_ref: None,
        idempotency_key: key,
        formats,
        earlier_attempt: None,
        known_posts: &[],
    }
}

fn status_answer(id: &str) -> ResponseTemplate {
    ResponseTemplate::new(200).set_body_json(json!({
        "id": id,
        "url": format!("https://{SERVER_DOMAIN}/@ann/{id}"),
    }))
}

fn status_url(id: &str) -> Url {
    Url::parse(&format!("https://{SERVER_DOMAIN}/@ann/{id}")).unwrap()
}

fn reason(err: &AgentError) -> String {
    err.reason()
        .map(|message| message.en.to_string())
        .unwrap_or_default()
}

fn header<'a>(request: &'a Request, name: &str) -> Option<&'a str> {
    request
        .headers
        .get(name)
        .and_then(|value| value.to_str().ok())
}

fn form_pairs(request: &Request) -> Vec<(String, String)> {
    url::form_urlencoded::parse(&request.body)
        .into_owned()
        .collect()
}

fn form_one<'a>(pairs: &'a [(String, String)], name: &str) -> Option<&'a str> {
    pairs
        .iter()
        .find(|(key, _)| key == name)
        .map(|(_, value)| value.as_str())
}

fn form_values(pairs: &[(String, String)], name: &str) -> Vec<String> {
    pairs
        .iter()
        .filter(|(key, _)| key == name)
        .map(|(_, value)| value.clone())
        .collect()
}

/// Whether a multipart body has a text part named `name` whose value is exactly `value`.
fn multipart_text_part(body: &[u8], name: &str, value: &str) -> bool {
    let text = String::from_utf8_lossy(body);
    let marker = format!("name=\"{name}\"");
    let mut rest = text.as_ref();
    while let Some(at) = rest.find(&marker) {
        let after = &rest[at + marker.len()..];
        if let Some(headers_end) = after.find("\r\n\r\n") {
            let content_start = &after[headers_end + 4..];
            let content_end = content_start.find("\r\n--").unwrap_or(content_start.len());
            if &content_start[..content_end] == value {
                return true;
            }
        }
        rest = &rest[at + marker.len()..];
    }
    false
}

fn account_formats(status_max: u32, image_max_bytes: u64) -> Vec<FormatSpec> {
    let mut value = instance_json();
    value["configuration"]["statuses"]["max_characters"] = json!(status_max);
    value["configuration"]["media_attachments"]["image_size_limit"] = json!(image_max_bytes);
    let instance: Instance = serde_json::from_value(value).unwrap();
    formats_from(&instance)
}

async fn publish_text(fx: &Fx, text: &str, key: u128) -> Result<PublishOutcome, AgentError> {
    let v = text_variant(text);
    fx.client()
        .publish(
            request(&v, &[], id(key), PublishMode::Live),
            &Progress::new(),
        )
        .await
}

#[tokio::test]
async fn text_post() {
    let fx = Fx::start().await;
    fx.mount_status_write_fn(|_: &Request| status_answer("500"))
        .await;
    let key = id(41);
    let v = text_variant("hello");
    let outcome = fx
        .client()
        .publish(request(&v, &[], key, PublishMode::Live), &Progress::new())
        .await
        .unwrap();
    let PublishOutcome::Published(receipt) = outcome else {
        panic!("{outcome:?}");
    };
    assert_eq!(receipt.remote_id.as_deref(), Some("500"));
    assert_eq!(receipt.remote_url, Some(status_url("500")));

    let posts = fx.status_write_requests().await;
    assert_eq!(posts.len(), 1);
    let post = &posts[0];
    assert_eq!(
        header(post, "idempotency-key"),
        Some(key.to_string().as_str())
    );
    assert_eq!(
        header(post, "authorization"),
        Some(format!("Bearer {ACCESS_TOKEN}").as_str())
    );
    assert_eq!(
        header(post, "content-type"),
        Some("application/x-www-form-urlencoded")
    );
    let pairs = form_pairs(post);
    assert_eq!(form_one(&pairs, "status"), Some("hello"));
    assert_eq!(form_one(&pairs, "visibility"), Some("public"));
    assert_eq!(form_one(&pairs, "sensitive"), Some("false"));
    assert_eq!(form_values(&pairs, "media_ids[]"), Vec::<String>::new());
    assert_eq!(fx.all_requests().await.len(), 1);
}

#[tokio::test]
async fn media_post() {
    let fx = Fx::start().await;
    let uploads = Arc::new(AtomicUsize::new(0));
    let counter = Arc::clone(&uploads);
    fx.mount_media_fn(move |_: &Request| {
        let n = counter.fetch_add(1, Ordering::SeqCst) + 1;
        ResponseTemplate::new(202).set_body_json(json!({"id": format!("m{n}"), "url": null}))
    })
    .await;
    for name in ["m1", "m2"] {
        let gets = Arc::new(AtomicUsize::new(0));
        let counter = Arc::clone(&gets);
        Mock::given(method("GET"))
            .and(path(format!("/api/v1/media/{name}")))
            .respond_with(move |_: &Request| {
                let n = counter.fetch_add(1, Ordering::SeqCst) + 1;
                if n == 1 {
                    ResponseTemplate::new(202).set_body_json(json!({"id": name, "url": null}))
                } else {
                    ResponseTemplate::new(200)
                        .set_body_json(json!({"id": name, "url": "https://cdn.example/file"}))
                }
            })
            .mount(&fx.tls.mock)
            .await;
    }
    fx.mount_status_write_fn(|_: &Request| status_answer("501"))
        .await;

    let first = image(101, 10, Some((100, 100)));
    let second = asset(102, MediaKind::Image, "image/png", 12, Some((200, 200)));
    fx.ctx
        .media_store
        .insert(first.id, Bytes::from_static(b"first-image"));
    fx.ctx
        .media_store
        .insert(second.id, Bytes::from_static(b"second-image"));
    let v = variant(
        "pics",
        &[
            (first.clone(), Some("First alt")),
            (second.clone(), Some("Second alt")),
        ],
        json!({"sensitive": true, "visibility": "unlisted"}),
    );
    let progress = Progress::new();
    let outcome = fx
        .client()
        .publish(
            request(&v, &[first, second], id(42), PublishMode::Live),
            &progress,
        )
        .await
        .unwrap();
    assert!(matches!(outcome, PublishOutcome::Published(_)));
    assert!(progress.saved().is_empty(), "images are uploaded again");

    let uploads = fx.media_requests().await;
    assert_eq!(uploads.len(), 2);
    let first_body = &uploads[0].body;
    assert!(
        multipart_text_part(first_body, "description", "First alt"),
        "{}",
        String::from_utf8_lossy(first_body)
    );
    assert!(!multipart_text_part(
        first_body,
        "description",
        "Second alt"
    ));
    assert!(String::from_utf8_lossy(first_body).contains("first-image"));
    let second_body = &uploads[1].body;
    assert!(
        multipart_text_part(second_body, "description", "Second alt"),
        "{}",
        String::from_utf8_lossy(second_body)
    );
    assert!(!multipart_text_part(
        second_body,
        "description",
        "First alt"
    ));
    assert!(String::from_utf8_lossy(second_body).contains("second-image"));

    let all = fx.all_requests().await;
    let media_gets = all
        .iter()
        .filter(|request| {
            request.method.as_str() == "GET" && request.url.path().starts_with("/api/v1/media/")
        })
        .count();
    assert_eq!(media_gets, 4);
    let last = all.last().unwrap();
    assert_eq!(last.url.path(), STATUSES_PATH);
    assert_eq!(last.method.as_str(), "POST");

    let posts = fx.status_write_requests().await;
    assert_eq!(posts.len(), 1);
    let pairs = form_pairs(&posts[0]);
    assert_eq!(form_one(&pairs, "status"), Some("pics"));
    assert_eq!(form_values(&pairs, "media_ids[]"), ["m1", "m2"]);
    assert_eq!(form_one(&pairs, "sensitive"), Some("true"));
    assert_eq!(form_one(&pairs, "visibility"), Some("unlisted"));
}

#[tokio::test]
async fn video_upload_is_continued() {
    // Ready at the saved container ref: nothing is uploaded again.
    let fx = Fx::start().await;
    Mock::given(method("GET"))
        .and(path("/api/v1/media/v-saved"))
        .respond_with(ResponseTemplate::new(200).set_body_json(json!({"id": "v-saved"})))
        .mount(&fx.tls.mock)
        .await;
    fx.mount_status_write_fn(|_: &Request| status_answer("510"))
        .await;
    let clip = video(110, 20, Some((640, 360)));
    fx.ctx
        .media_store
        .insert(clip.id, Bytes::from_static(b"video-bytes"));
    let v = variant("clip", &[(clip.clone(), None)], json!({}));
    let mut req = request(&v, std::slice::from_ref(&clip), id(43), PublishMode::Live);
    req.container_ref = Some("v-saved");
    let progress = Progress::new();
    let outcome = fx.client().publish(req, &progress).await.unwrap();
    assert!(matches!(outcome, PublishOutcome::Published(_)));
    assert!(fx.media_requests().await.is_empty());
    assert!(progress.saved().is_empty());
    let posts = fx.status_write_requests().await;
    assert_eq!(posts.len(), 1);
    let pairs = form_pairs(&posts[0]);
    assert_eq!(form_values(&pairs, "media_ids[]"), ["v-saved"]);

    // The server no longer has it: uploaded again and the new ID is saved.
    let fx = Fx::start().await;
    Mock::given(method("GET"))
        .and(path("/api/v1/media/v-saved"))
        .respond_with(
            ResponseTemplate::new(404).set_body_json(json!({"error": "Record not found"})),
        )
        .mount(&fx.tls.mock)
        .await;
    fx.mount_media_fn(|_: &Request| {
        ResponseTemplate::new(200).set_body_json(json!({"id": "v-new"}))
    })
    .await;
    fx.mount_status_write_fn(|_: &Request| status_answer("511"))
        .await;
    let clip = video(111, 20, Some((640, 360)));
    fx.ctx
        .media_store
        .insert(clip.id, Bytes::from_static(b"video-bytes"));
    let v = variant("clip", &[(clip.clone(), None)], json!({}));
    let mut req = request(&v, std::slice::from_ref(&clip), id(44), PublishMode::Live);
    req.container_ref = Some("v-saved");
    let progress = Progress::new();
    let outcome = fx.client().publish(req, &progress).await.unwrap();
    assert!(matches!(outcome, PublishOutcome::Published(_)));
    assert_eq!(progress.saved(), ["v-new"]);
    let uploads = fx.media_requests().await;
    assert_eq!(uploads.len(), 1);
    assert!(String::from_utf8_lossy(&uploads[0].body).contains("video-bytes"));
    let posts = fx.status_write_requests().await;
    assert_eq!(
        form_values(&form_pairs(&posts[0]), "media_ids[]"),
        ["v-new"]
    );

    // A fresh video that answers 202 saves its ID before it is done processing.
    let fx = Fx::start().await;
    fx.mount_media_fn(|_: &Request| {
        ResponseTemplate::new(202).set_body_json(json!({"id": "v-fresh"}))
    })
    .await;
    let gets = Arc::new(AtomicUsize::new(0));
    let counter = Arc::clone(&gets);
    Mock::given(method("GET"))
        .and(path("/api/v1/media/v-fresh"))
        .respond_with(move |_: &Request| {
            let n = counter.fetch_add(1, Ordering::SeqCst) + 1;
            if n == 1 {
                ResponseTemplate::new(202).set_body_json(json!({"id": "v-fresh"}))
            } else {
                ResponseTemplate::new(200).set_body_json(json!({"id": "v-fresh"}))
            }
        })
        .mount(&fx.tls.mock)
        .await;
    fx.mount_status_write_fn(|_: &Request| status_answer("512"))
        .await;
    let clip = video(112, 20, Some((640, 360)));
    fx.ctx
        .media_store
        .insert(clip.id, Bytes::from_static(b"video-bytes"));
    let v = variant("clip", &[(clip.clone(), None)], json!({}));
    let progress = Progress::new();
    fx.client()
        .publish(
            request(&v, std::slice::from_ref(&clip), id(45), PublishMode::Live),
            &progress,
        )
        .await
        .unwrap();
    assert_eq!(progress.saved(), ["v-fresh"]);

    // A file that disappears while polling is a retryable error, not a permanent one.
    let fx = Fx::start().await;
    fx.mount_media_fn(|_: &Request| {
        ResponseTemplate::new(202).set_body_json(json!({"id": "v-gone"}))
    })
    .await;
    let gets = Arc::new(AtomicUsize::new(0));
    let counter = Arc::clone(&gets);
    Mock::given(method("GET"))
        .and(path("/api/v1/media/v-gone"))
        .respond_with(move |_: &Request| {
            let n = counter.fetch_add(1, Ordering::SeqCst) + 1;
            if n == 1 {
                ResponseTemplate::new(202).set_body_json(json!({"id": "v-gone"}))
            } else {
                ResponseTemplate::new(404).set_body_json(json!({"error": "Record not found"}))
            }
        })
        .mount(&fx.tls.mock)
        .await;
    fx.mount_status_write_fn(|_: &Request| status_answer("unused"))
        .await;
    let clip = video(113, 20, Some((640, 360)));
    fx.ctx
        .media_store
        .insert(clip.id, Bytes::from_static(b"video-bytes"));
    let v = variant("clip", &[(clip.clone(), None)], json!({}));
    let progress = Progress::new();
    let err = fx
        .client()
        .publish(
            request(&v, std::slice::from_ref(&clip), id(46), PublishMode::Live),
            &progress,
        )
        .await
        .unwrap_err();
    assert!(matches!(err, AgentError::Transport { .. }), "{err:?}");
    assert_eq!(err.retry_class(), RetryClass::Retryable);
    assert_eq!(progress.saved(), ["v-gone"]);
    assert!(fx.status_write_requests().await.is_empty());
}

/// Mastodon answers `422` for a file it could not process, and keeps answering it: the saved
/// upload is dropped for a new one, and a fresh upload ends as retryable.
#[tokio::test]
async fn video_the_server_could_not_process_is_uploaded_again() {
    let failed = || {
        ResponseTemplate::new(422)
            .set_body_json(json!({"error": "Error processing thumbnail for uploaded media"}))
    };

    let fx = Fx::start().await;
    Mock::given(method("GET"))
        .and(path("/api/v1/media/v-failed"))
        .respond_with(failed())
        .mount(&fx.tls.mock)
        .await;
    fx.mount_media_fn(|_: &Request| {
        ResponseTemplate::new(200).set_body_json(json!({"id": "v-new"}))
    })
    .await;
    fx.mount_status_write_fn(|_: &Request| status_answer("513"))
        .await;
    let clip = video(115, 20, Some((640, 360)));
    fx.ctx
        .media_store
        .insert(clip.id, Bytes::from_static(b"video-bytes"));
    let v = variant("clip", &[(clip.clone(), None)], json!({}));
    let mut req = request(&v, std::slice::from_ref(&clip), id(47), PublishMode::Live);
    req.container_ref = Some("v-failed");
    let progress = Progress::new();
    let outcome = fx.client().publish(req, &progress).await.unwrap();
    assert!(matches!(outcome, PublishOutcome::Published(_)));
    assert_eq!(progress.saved(), ["v-new"]);
    let posts = fx.status_write_requests().await;
    assert_eq!(
        form_values(&form_pairs(&posts[0]), "media_ids[]"),
        ["v-new"]
    );

    let fx = Fx::start().await;
    fx.mount_media_fn(|_: &Request| {
        ResponseTemplate::new(202).set_body_json(json!({"id": "v-failed"}))
    })
    .await;
    Mock::given(method("GET"))
        .and(path("/api/v1/media/v-failed"))
        .respond_with(failed())
        .mount(&fx.tls.mock)
        .await;
    fx.ctx
        .media_store
        .insert(clip.id, Bytes::from_static(b"video-bytes"));
    let err = fx
        .client()
        .publish(
            request(&v, std::slice::from_ref(&clip), id(48), PublishMode::Live),
            &Progress::new(),
        )
        .await
        .unwrap_err();
    assert_eq!(err.retry_class(), RetryClass::Retryable, "{err:?}");
    assert!(fx.status_write_requests().await.is_empty());
}

#[tokio::test]
async fn media_poll_timeout_is_retryable() {
    let fx = Fx::start().await;
    fx.mount_media_fn(|_: &Request| {
        ResponseTemplate::new(202).set_body_json(json!({"id": "v-slow"}))
    })
    .await;
    // Hold the first poll past the timeout so the test does not depend on how fast a loaded
    // machine answers: the step returns "still processing" after the deadline has passed.
    Mock::given(method("GET"))
        .and(path("/api/v1/media/v-slow"))
        .respond_with(|_: &Request| {
            ResponseTemplate::new(202)
                .set_delay(Duration::from_millis(60))
                .set_body_json(json!({"id": "v-slow"}))
        })
        .mount(&fx.tls.mock)
        .await;
    fx.mount_status_write_fn(|_: &Request| status_answer("unused"))
        .await;
    let clip = video(114, 20, Some((640, 360)));
    fx.ctx
        .media_store
        .insert(clip.id, Bytes::from_static(b"video-bytes"));
    let v = variant("clip", &[(clip.clone(), None)], json!({}));
    let progress = Progress::new();
    let client = fx.client_with_media_poll_timeout(Duration::from_millis(30));
    let err = client
        .publish(
            request(&v, std::slice::from_ref(&clip), id(460), PublishMode::Live),
            &progress,
        )
        .await
        .unwrap_err();
    assert!(matches!(err, AgentError::Transport { .. }), "{err:?}");
    assert_eq!(err.retry_class(), RetryClass::Retryable);
    assert_eq!(progress.saved(), ["v-slow"]);
    assert_eq!(fx.media_requests().await.len(), 1);
    assert!(fx.status_write_requests().await.is_empty());
    let gets = fx
        .all_requests()
        .await
        .into_iter()
        .filter(|request| {
            request.method.as_str() == "GET" && request.url.path() == "/api/v1/media/v-slow"
        })
        .count();
    assert_eq!(
        gets, 1,
        "the held poll answered after the timeout: {gets} poll(s)"
    );
}

#[tokio::test]
async fn content_warning_counts() {
    let fx = Fx::start().await;
    let standard = descriptor().formats;
    let account = account_formats(1_000, 16_777_216);
    let text = "a".repeat(450);
    let warning = "b".repeat(100);
    let v = variant(&text, &[], json!({"content_warning": warning.clone()}));
    let found = fx.client().validate(&v, &[], &standard).await.unwrap();
    let violation = found
        .iter()
        .find(|violation| violation.path.as_deref() == Some("options.content_warning"))
        .unwrap_or_else(|| panic!("no content warning violation in {found:?}"));
    assert_eq!(violation.code, ViolationCode::TextTooLong);
    assert_eq!(violation.params["max"], json!(500));
    assert_eq!(violation.params["actual"], json!(550));
    assert_eq!(violation.params["measure"], json!("mastodon_weighted"));

    let passes = fx.client().validate(&v, &[], &account).await.unwrap();
    assert!(passes.is_empty(), "{passes:?}");

    // The publish pre-check refuses it too, before any call.
    let err = fx
        .client()
        .publish(
            request_with_formats(&v, &[], id(461), PublishMode::Live, &standard),
            &Progress::new(),
        )
        .await
        .unwrap_err();
    assert!(matches!(err, AgentError::Validation(_)), "{err:?}");
    assert_eq!(err.retry_class(), RetryClass::Permanent);
    assert!(fx.all_requests().await.is_empty());

    // With the account's larger limit it publishes, with the warning as spoiler_text.
    fx.mount_status_write_fn(|_: &Request| status_answer("462"))
        .await;
    let outcome = fx
        .client()
        .publish(
            request_with_formats(&v, &[], id(463), PublishMode::Live, &account),
            &Progress::new(),
        )
        .await
        .unwrap();
    assert!(matches!(outcome, PublishOutcome::Published(_)));
    let posts = fx.status_write_requests().await;
    assert_eq!(posts.len(), 1);
    let pairs = form_pairs(&posts[0]);
    assert_eq!(form_one(&pairs, "status"), Some(text.as_str()));
    assert_eq!(form_one(&pairs, "spoiler_text"), Some(warning.as_str()));
}

#[tokio::test]
async fn warning_only_on_optional_text_format_publishes() {
    let fx = Fx::start().await;
    fx.mount_media_fn(|_: &Request| ResponseTemplate::new(200).set_body_json(json!({"id": "m1"})))
        .await;
    fx.mount_status_write_fn(|_: &Request| status_answer("471"))
        .await;
    let photo = image(160, 1_000, Some((100, 100)));
    fx.ctx
        .media_store
        .insert(photo.id, Bytes::from_static(b"photo"));
    let v = variant(
        "",
        &[(photo.clone(), None)],
        json!({"content_warning": "spoiler"}),
    );
    let found = fx
        .client()
        .validate(&v, std::slice::from_ref(&photo), &descriptor().formats)
        .await
        .unwrap();
    assert!(found.is_empty(), "{found:?}");
    let outcome = fx
        .client()
        .publish(
            request(&v, std::slice::from_ref(&photo), id(470), PublishMode::Live),
            &Progress::new(),
        )
        .await
        .unwrap();
    assert!(matches!(outcome, PublishOutcome::Published(_)));
    let posts = fx.status_write_requests().await;
    assert_eq!(posts.len(), 1);
    let pairs = form_pairs(&posts[0]);
    assert_eq!(form_one(&pairs, "status"), Some(""));
    assert_eq!(form_one(&pairs, "spoiler_text"), Some("spoiler"));
}

#[tokio::test]
async fn visibility_values() {
    let fx = Fx::start().await;
    fx.mount_status_write_fn(|_: &Request| status_answer("480"))
        .await;
    let client = fx.client();
    let formats = descriptor().formats;
    let cases = [
        (None, "public"),
        (Some("public"), "public"),
        (Some("unlisted"), "unlisted"),
        (Some("private"), "private"),
    ];
    for (index, (option, _)) in cases.iter().enumerate() {
        let options = match option {
            Some(value) => json!({"visibility": *value}),
            None => json!({}),
        };
        let v = variant("hello", &[], options);
        let found = client.validate(&v, &[], &formats).await.unwrap();
        assert!(found.is_empty(), "{option:?}: {found:?}");
        let outcome = client
            .publish(
                request(
                    &v,
                    &[],
                    id(1_100 + u128::try_from(index).unwrap()),
                    PublishMode::Live,
                ),
                &Progress::new(),
            )
            .await
            .unwrap();
        assert!(matches!(outcome, PublishOutcome::Published(_)));
    }
    let posts = fx.status_write_requests().await;
    let visibilities: Vec<String> = posts
        .iter()
        .map(|post| {
            form_one(&form_pairs(post), "visibility")
                .unwrap_or_default()
                .to_owned()
        })
        .collect();
    let expected: Vec<&str> = cases.iter().map(|(_, value)| *value).collect();
    assert_eq!(visibilities, expected);

    for bad in ["direct", "weird"] {
        let v = variant("hello", &[], json!({"visibility": bad}));
        let found = client.validate(&v, &[], &formats).await.unwrap();
        let violation = found
            .iter()
            .find(|violation| violation.path.as_deref() == Some("options.visibility"))
            .unwrap_or_else(|| panic!("{bad}: no visibility violation in {found:?}"));
        assert_eq!(violation.code, ViolationCode::OptionNotAllowed);
        assert_eq!(violation.params["name"], json!("visibility"));
        let err = client
            .publish(
                request(&v, &[], id(1_150), PublishMode::Live),
                &Progress::new(),
            )
            .await
            .unwrap_err();
        assert!(matches!(err, AgentError::Validation(_)), "{bad}: {err:?}");
    }
    assert_eq!(fx.status_write_requests().await.len(), 4);
}

#[tokio::test]
async fn gif_over_921600_pixels() {
    let fx = Fx::start().await;
    let formats = descriptor().formats;
    let mut gif = asset(120, MediaKind::Image, "image/gif", 1_000, Some((1281, 720)));
    gif.animated = true;
    let v = variant("gif", &[(gif.clone(), None)], json!({}));
    let found = fx
        .client()
        .validate(&v, std::slice::from_ref(&gif), &formats)
        .await
        .unwrap();
    assert!(
        found.iter().any(|violation| {
            violation.code == ViolationCode::AgentRule
                && violation.path.as_deref() == Some("media[0]")
                && violation.params["message"]["en"]
                    .as_str()
                    .is_some_and(|text| text.contains("GIF"))
        }),
        "{found:?}"
    );

    let mut fits = asset(121, MediaKind::Image, "image/gif", 1_000, Some((1280, 720)));
    fits.animated = true;
    let v = variant("gif", &[(fits.clone(), None)], json!({}));
    let none = fx
        .client()
        .validate(&v, std::slice::from_ref(&fits), &formats)
        .await
        .unwrap();
    assert!(none.is_empty(), "{none:?}");
}

#[tokio::test]
async fn alt_text_over_1500_chars() {
    let fx = Fx::start().await;
    let formats = descriptor().formats;
    let photo = image(122, 1_000, Some((100, 100)));
    let over = "x".repeat(1_501);
    let v = variant("hello", &[(photo.clone(), Some(&over))], json!({}));
    let found = fx
        .client()
        .validate(&v, std::slice::from_ref(&photo), &formats)
        .await
        .unwrap();
    assert!(
        found.iter().any(|violation| {
            violation.code == ViolationCode::AgentRule
                && violation.path.as_deref() == Some("media[0]")
                && violation.params["message"]["en"]
                    .as_str()
                    .is_some_and(|text| text.contains("1,500"))
        }),
        "{found:?}"
    );

    let ok = "x".repeat(1_500);
    let v = variant("hello", &[(photo.clone(), Some(&ok))], json!({}));
    let none = fx
        .client()
        .validate(&v, std::slice::from_ref(&photo), &formats)
        .await
        .unwrap();
    assert!(none.is_empty(), "{none:?}");
}

#[tokio::test]
async fn photo_shrinks_to_the_account_limit() {
    // Within the standard 16 MiB limit: sent as stored, no shrink.
    let fx = Fx::start().await;
    fx.mount_media_fn(|_: &Request| ResponseTemplate::new(200).set_body_json(json!({"id": "m1"})))
        .await;
    fx.mount_status_write_fn(|_: &Request| status_answer("520"))
        .await;
    let photo = image(130, 2_000_000, Some((100, 100)));
    fx.ctx
        .media_store
        .insert(photo.id, Bytes::from_static(b"big-photo"));
    let v = variant("photo", &[(photo.clone(), None)], json!({}));
    let outcome = fx
        .client()
        .publish(
            request(&v, std::slice::from_ref(&photo), id(47), PublishMode::Live),
            &Progress::new(),
        )
        .await
        .unwrap();
    assert!(matches!(outcome, PublishOutcome::Published(_)));
    assert!(fx.ctx.shrinker.calls().is_empty());
    let uploads = fx.media_requests().await;
    assert_eq!(uploads.len(), 1);
    assert!(String::from_utf8_lossy(&uploads[0].body).contains("big-photo"));

    // The account's smaller limit comes from PublishRequest.formats, not the standard ones.
    let fx = Fx::start().await;
    fx.mount_media_fn(|_: &Request| ResponseTemplate::new(200).set_body_json(json!({"id": "m2"})))
        .await;
    fx.mount_status_write_fn(|_: &Request| status_answer("521"))
        .await;
    let account = account_formats(500, 1_000_000);
    let photo = image(131, 2_000_000, Some((100, 100)));
    fx.ctx
        .media_store
        .insert(photo.id, Bytes::from_static(b"big-photo"));
    let v = variant("photo", &[(photo.clone(), None)], json!({}));
    let outcome = fx
        .client()
        .publish(
            request_with_formats(
                &v,
                std::slice::from_ref(&photo),
                id(48),
                PublishMode::Live,
                &account,
            ),
            &Progress::new(),
        )
        .await
        .unwrap();
    assert!(matches!(outcome, PublishOutcome::Published(_)));
    assert_eq!(
        fx.ctx.shrinker.calls(),
        [ImageLimits {
            max_bytes: 1_000_000,
            max_pixels: Some(33_177_600),
        }]
    );
    let posts = fx.status_write_requests().await;
    assert_eq!(form_values(&form_pairs(&posts[0]), "media_ids[]"), ["m2"]);
}

#[tokio::test]
async fn shrink_failure_maps_via_the_kit() {
    let fx = Fx::start().await;
    fx.mount_media_fn(|_: &Request| ResponseTemplate::new(200).set_body_json(json!({"id": "m1"})))
        .await;
    fx.mount_status_write_fn(|_: &Request| status_answer("522"))
        .await;
    fx.ctx.shrinker.set_error(ShrinkError::Unreadable);
    let account = account_formats(500, 1_000_000);
    let photo = image(132, 2_000_000, Some((100, 100)));
    let v = variant("photo", &[(photo.clone(), None)], json!({}));
    let err = fx
        .client()
        .publish(
            request_with_formats(
                &v,
                std::slice::from_ref(&photo),
                id(49),
                PublishMode::Live,
                &account,
            ),
            &Progress::new(),
        )
        .await
        .unwrap_err();
    assert_eq!(err.retry_class(), RetryClass::Permanent, "{err:?}");
    assert_eq!(
        reason(&err),
        "This image could not be read. Upload a different file."
    );
    assert!(fx.media_requests().await.is_empty());

    let fx = Fx::start().await;
    fx.ctx
        .shrinker
        .set_error(ShrinkError::Storage(MediaError::Io("disk".into())));
    let photo = image(133, 2_000_000, Some((100, 100)));
    let v = variant("photo", &[(photo.clone(), None)], json!({}));
    let err = fx
        .client()
        .publish(
            request_with_formats(
                &v,
                std::slice::from_ref(&photo),
                id(50),
                PublishMode::Live,
                &account,
            ),
            &Progress::new(),
        )
        .await
        .unwrap_err();
    assert!(matches!(err, AgentError::Transport { .. }), "{err:?}");
    assert_eq!(err.retry_class(), RetryClass::Retryable);
    assert!(fx.media_requests().await.is_empty());
}

#[tokio::test]
async fn image_too_large_to_shrink() {
    let fx = Fx::start().await;
    fx.ctx.shrinker.set_max_source_pixels(100);
    let account = account_formats(500, 1_000_000);
    let photo = image(134, 2_000_000, Some((100, 100)));
    let v = variant("photo", &[(photo.clone(), None)], json!({}));
    let found = fx
        .client()
        .validate(&v, std::slice::from_ref(&photo), &account)
        .await
        .unwrap();
    let rule = found
        .iter()
        .find(|violation| violation.code == ViolationCode::AgentRule)
        .unwrap_or_else(|| panic!("no agent rule in {found:?}"));
    assert_eq!(rule.path.as_deref(), Some("media[0]"));
    assert_eq!(
        rule.params["message"]["en"],
        "This image is too large to shrink. Upload a smaller version."
    );
}

#[tokio::test]
async fn slow_answer_sends_once() {
    // The answer is slower than the post timeout.
    let fx = Fx::start_with_post_timeout(Duration::from_millis(150)).await;
    fx.mount_status_write_fn(|_: &Request| responders::dropped())
        .await;
    let err = publish_text(&fx, "hello", 60).await.unwrap_err();
    assert!(matches!(err, AgentError::OutcomeUnknown { .. }), "{err:?}");
    assert_eq!(err.retry_class(), RetryClass::Ambiguous);
    assert_eq!(fx.status_write_requests().await.len(), 1);

    // A 500, even with a window header, is OutcomeUnknown too.
    let fx = Fx::start().await;
    let reset = (Utc.with_ymd_and_hms(2026, 1, 1, 0, 5, 0).unwrap())
        .to_rfc3339_opts(SecondsFormat::Secs, true);
    fx.mount_status_write_fn(move |_: &Request| {
        ResponseTemplate::new(500)
            .insert_header("x-ratelimit-reset", reset.as_str())
            .set_body_json(json!({"error": "planted platform words"}))
    })
    .await;
    let err = publish_text(&fx, "hello", 61).await.unwrap_err();
    assert!(matches!(err, AgentError::OutcomeUnknown { .. }), "{err:?}");
    assert_eq!(err.retry_class(), RetryClass::Ambiguous);
    assert_eq!(fx.status_write_requests().await.len(), 1);
    assert!(!format!("{err:?}").contains("planted"));

    // A 503 is OutcomeUnknown too.
    let fx = Fx::start().await;
    fx.mount_status_write_status(503, json!({"error": "planted platform words"}))
        .await;
    let err = publish_text(&fx, "hello", 62).await.unwrap_err();
    assert!(matches!(err, AgentError::OutcomeUnknown { .. }), "{err:?}");
    assert_eq!(err.retry_class(), RetryClass::Ambiguous);
    assert_eq!(fx.status_write_requests().await.len(), 1);

    // An unreadable 200 is OutcomeUnknown too.
    let fx = Fx::start().await;
    fx.mount_status_write_fn(|_: &Request| responders::malformed_json())
        .await;
    let err = publish_text(&fx, "hello", 63).await.unwrap_err();
    assert!(matches!(err, AgentError::OutcomeUnknown { .. }), "{err:?}");
    assert_eq!(err.retry_class(), RetryClass::Ambiguous);
    assert_eq!(fx.status_write_requests().await.len(), 1);
}

#[tokio::test]
async fn repeat_looks_first() {
    let now = Utc.with_ymd_and_hms(2026, 1, 1, 0, 0, 0).unwrap();
    let key = id(70);
    let earlier = EarlierAttempt {
        started_at: now,
        risk_accepted: false,
    };

    // Found: the receipt, with no POST.
    let fx = Fx::start_with_post_timeout(Duration::from_secs(2)).await;
    fx.mount_statuses_list_fn(move |_: &Request| {
        ResponseTemplate::new(200).set_body_json(json!([{
            "id": "700",
            "created_at": now.to_rfc3339_opts(SecondsFormat::Millis, true),
            "url": format!("https://{SERVER_DOMAIN}/@ann/700"),
            "spoiler_text": "",
            "media_attachments": [],
        }]))
    })
    .await;
    fx.mount_status_source("700", "hello", "").await;
    fx.mount_status_write_fn(|_: &Request| status_answer("unused"))
        .await;
    let v = text_variant("hello");
    let mut req = request(&v, &[], key, PublishMode::Live);
    req.earlier_attempt = Some(earlier);
    let outcome = fx.client().publish(req, &Progress::new()).await.unwrap();
    let PublishOutcome::Published(receipt) = outcome else {
        panic!("{outcome:?}");
    };
    assert_eq!(receipt.remote_id.as_deref(), Some("700"));
    assert_eq!(receipt.remote_url, Some(status_url("700")));
    assert!(fx.status_write_requests().await.is_empty());
    assert_eq!(fx.statuses_list_requests().await.len(), 1);

    // Not found: sends with the same key.
    let fx = Fx::start().await;
    fx.mount_statuses_list_ok().await;
    fx.mount_status_write_fn(|_: &Request| status_answer("701"))
        .await;
    let mut req = request(&v, &[], key, PublishMode::Live);
    req.earlier_attempt = Some(earlier);
    let outcome = fx.client().publish(req, &Progress::new()).await.unwrap();
    assert!(matches!(outcome, PublishOutcome::Published(_)));
    let posts = fx.status_write_requests().await;
    assert_eq!(posts.len(), 1);
    assert_eq!(
        header(&posts[0], "idempotency-key"),
        Some(key.to_string().as_str())
    );

    // Cannot tell: OutcomeUnknown and no POST.
    let fx = Fx::start().await;
    let statuses = json!([
        {"id": "710", "created_at": now.to_rfc3339_opts(SecondsFormat::Millis, true),
         "url": format!("https://{SERVER_DOMAIN}/@ann/710"), "spoiler_text": "", "media_attachments": []},
        {"id": "711", "created_at": now.to_rfc3339_opts(SecondsFormat::Millis, true),
         "url": format!("https://{SERVER_DOMAIN}/@ann/711"), "spoiler_text": "", "media_attachments": []},
    ]);
    fx.mount_statuses_list_fn(move |_: &Request| {
        ResponseTemplate::new(200).set_body_json(statuses.clone())
    })
    .await;
    fx.mount_status_source("710", "hello", "").await;
    fx.mount_status_source("711", "hello", "").await;
    fx.mount_status_write_fn(|_: &Request| status_answer("unused"))
        .await;
    let mut req = request(&v, &[], key, PublishMode::Live);
    req.earlier_attempt = Some(earlier);
    let err = fx
        .client()
        .publish(req, &Progress::new())
        .await
        .unwrap_err();
    assert!(matches!(err, AgentError::OutcomeUnknown { .. }), "{err:?}");
    assert!(fx.status_write_requests().await.is_empty());

    // Cannot tell, with the risk accepted: sends.
    let fx = Fx::start().await;
    let statuses = json!([
        {"id": "720", "created_at": now.to_rfc3339_opts(SecondsFormat::Millis, true),
         "url": format!("https://{SERVER_DOMAIN}/@ann/720"), "spoiler_text": "", "media_attachments": []},
        {"id": "721", "created_at": now.to_rfc3339_opts(SecondsFormat::Millis, true),
         "url": format!("https://{SERVER_DOMAIN}/@ann/721"), "spoiler_text": "", "media_attachments": []},
    ]);
    fx.mount_statuses_list_fn(move |_: &Request| {
        ResponseTemplate::new(200).set_body_json(statuses.clone())
    })
    .await;
    fx.mount_status_source("720", "hello", "").await;
    fx.mount_status_source("721", "hello", "").await;
    fx.mount_status_write_fn(|_: &Request| status_answer("722"))
        .await;
    let mut req = request(&v, &[], key, PublishMode::Live);
    req.earlier_attempt = Some(EarlierAttempt {
        started_at: now,
        risk_accepted: true,
    });
    let outcome = fx.client().publish(req, &Progress::new()).await.unwrap();
    let PublishOutcome::Published(receipt) = outcome else {
        panic!("{outcome:?}");
    };
    assert_eq!(receipt.remote_id.as_deref(), Some("722"));
    let posts = fx.status_write_requests().await;
    assert_eq!(posts.len(), 1);
    assert_eq!(
        header(&posts[0], "idempotency-key"),
        Some(key.to_string().as_str())
    );
}

#[tokio::test]
async fn refused_post() {
    let fx = Fx::start().await;
    fx.mount_status_write_status(
        422,
        json!({"error": "Validation failed: planted platform words"}),
    )
    .await;
    let err = publish_text(&fx, "hello", 80).await.unwrap_err();
    assert!(matches!(err, AgentError::Validation(_)), "{err:?}");
    assert_eq!(err.retry_class(), RetryClass::Permanent);
    assert_eq!(reason(&err), REFUSED_MESSAGE);
    let rendered = format!("{err:?} {err}");
    assert!(!rendered.contains("planted"), "{rendered}");
    assert_eq!(fx.status_write_requests().await.len(), 1);
}

#[tokio::test]
async fn dry_run_makes_no_call() {
    let fx = Fx::start().await;
    let photo = image(140, 1_000, Some((100, 100)));
    fx.ctx
        .media_store
        .insert(photo.id, Bytes::from_static(b"photo"));
    let v = variant("hello", &[(photo.clone(), Some("alt"))], json!({}));
    let progress = Progress::new();
    let outcome = fx
        .client()
        .publish(
            request(
                &v,
                std::slice::from_ref(&photo),
                id(81),
                PublishMode::DryRun,
            ),
            &progress,
        )
        .await
        .unwrap();
    match outcome {
        PublishOutcome::Simulated { planned } => {
            assert!(!planned.is_empty());
            assert!(planned.iter().any(|step| step.contains("image")));
        }
        other => panic!("{other:?}"),
    }
    assert!(progress.saved().is_empty());
    assert!(fx.all_requests().await.is_empty());
}

#[tokio::test]
async fn cancel_before_send_posts_nothing() {
    let fx = Fx::start().await;
    let progress = Progress::canceled();
    let v = text_variant("hello");
    let err = fx
        .client()
        .publish(request(&v, &[], id(82), PublishMode::Live), &progress)
        .await
        .unwrap_err();
    assert!(matches!(err, AgentError::Canceled), "{err:?}");
    assert!(progress.saved().is_empty());
    assert!(fx.all_requests().await.is_empty());

    // Cancelled after a media upload, before the status post.
    let fx = Fx::start().await;
    let progress = Progress::new();
    let flag = progress.cancel_flag();
    fx.mount_media_fn(move |_: &Request| {
        flag.store(true, Ordering::SeqCst);
        ResponseTemplate::new(200).set_body_json(json!({"id": "m1"}))
    })
    .await;
    fx.mount_status_write_fn(|_: &Request| status_answer("unused"))
        .await;
    let photo = image(161, 1_000, Some((100, 100)));
    fx.ctx
        .media_store
        .insert(photo.id, Bytes::from_static(b"photo"));
    let v = variant("hello", &[(photo.clone(), None)], json!({}));
    let err = fx
        .client()
        .publish(
            request(&v, std::slice::from_ref(&photo), id(83), PublishMode::Live),
            &progress,
        )
        .await
        .unwrap_err();
    assert!(matches!(err, AgentError::Canceled), "{err:?}");
    assert_eq!(fx.media_requests().await.len(), 1);
    assert!(fx.status_write_requests().await.is_empty());
}

#[tokio::test]
async fn error_table() {
    // 401: Authentication.
    let fx = Fx::start().await;
    fx.mount_status_write_status(401, json!({"error": "planted platform words"}))
        .await;
    let err = publish_text(&fx, "hello", 90).await.unwrap_err();
    assert!(matches!(err, AgentError::Authentication { .. }), "{err:?}");
    assert_eq!(err.retry_class(), RetryClass::NeedsReconnect);
    assert!(!format!("{err:?}").contains("planted"));

    // 403 for a missing scope while publishing: Authentication with the scope message.
    let fx = Fx::start().await;
    let mut denied = scope_denied_json();
    denied["planted"] = json!("planted platform words");
    fx.mount_status_write_status(403, denied).await;
    let err = publish_text(&fx, "hello", 91).await.unwrap_err();
    assert!(matches!(err, AgentError::Authentication { .. }), "{err:?}");
    assert_eq!(err.retry_class(), RetryClass::NeedsReconnect);
    assert_eq!(reason(&err), SCOPE_MESSAGE);
    assert!(!format!("{err:?}").contains("planted"));

    // Other 403: AccountUnreachable.
    let fx = Fx::start().await;
    fx.mount_status_write_status(403, json!({"error": "planted platform words"}))
        .await;
    let err = publish_text(&fx, "hello", 92).await.unwrap_err();
    assert!(
        matches!(err, AgentError::AccountUnreachable { .. }),
        "{err:?}"
    );
    assert_eq!(err.retry_class(), RetryClass::NeedsReconnect);
    assert_eq!(reason(&err), CANNOT_POST_MESSAGE);
    assert!(!format!("{err:?}").contains("planted"));

    // 422: permanent refusal with the spec's message.
    let fx = Fx::start().await;
    fx.mount_status_write_status(422, json!({"error": "planted platform words"}))
        .await;
    let err = publish_text(&fx, "hello", 93).await.unwrap_err();
    assert_eq!(err.retry_class(), RetryClass::Permanent);
    assert_eq!(reason(&err), REFUSED_MESSAGE);

    // 429: RateLimited from X-RateLimit-Reset.
    let fx = Fx::start().await;
    let reset = (Utc.with_ymd_and_hms(2026, 1, 1, 0, 2, 0).unwrap())
        .to_rfc3339_opts(SecondsFormat::Secs, true);
    fx.mount_status_write_fn(move |_: &Request| {
        ResponseTemplate::new(429).insert_header("X-RateLimit-Reset", reset.as_str())
    })
    .await;
    let err = publish_text(&fx, "hello", 94).await.unwrap_err();
    assert_eq!(
        err,
        AgentError::RateLimited {
            retry_after: Some(Duration::from_secs(120)),
        }
    );

    // A redirect: permanent, the server moved.
    let fx = Fx::start().await;
    fx.mount_status_write_fn(|_: &Request| {
        ResponseTemplate::new(301).insert_header("location", "https://new.example")
    })
    .await;
    let err = publish_text(&fx, "hello", 95).await.unwrap_err();
    assert_eq!(err.retry_class(), RetryClass::Permanent, "{err:?}");
    assert_eq!(reason(&err), MOVED_MESSAGE);

    // 5xx before the post is sent (during upload): Transport, retried.
    let fx = Fx::start().await;
    fx.mount_media_status(500, json!({"error": "planted platform words"}))
        .await;
    let photo = image(150, 1_000, Some((100, 100)));
    fx.ctx
        .media_store
        .insert(photo.id, Bytes::from_static(b"photo"));
    let v = variant("hello", &[(photo.clone(), None)], json!({}));
    let err = fx
        .client()
        .publish(
            request(&v, std::slice::from_ref(&photo), id(96), PublishMode::Live),
            &Progress::new(),
        )
        .await
        .unwrap_err();
    assert!(matches!(err, AgentError::Transport { .. }), "{err:?}");
    assert_eq!(err.retry_class(), RetryClass::Retryable);
    assert_eq!(fx.media_requests().await.len(), 1);
    assert!(fx.status_write_requests().await.is_empty());
    assert!(!format!("{err:?}").contains("planted"));

    // A timeout before the post is sent: Transport, retried.
    let fx = Fx::start_with_upload_timeout(Duration::from_millis(150)).await;
    fx.mount_media_fn(|_: &Request| responders::dropped()).await;
    let photo = image(151, 1_000, Some((100, 100)));
    fx.ctx
        .media_store
        .insert(photo.id, Bytes::from_static(b"photo"));
    let v = variant("hello", &[(photo.clone(), None)], json!({}));
    let err = fx
        .client()
        .publish(
            request(&v, std::slice::from_ref(&photo), id(97), PublishMode::Live),
            &Progress::new(),
        )
        .await
        .unwrap_err();
    assert!(matches!(err, AgentError::Transport { .. }), "{err:?}");
    assert_eq!(err.retry_class(), RetryClass::Retryable);
    assert_eq!(fx.media_requests().await.len(), 1);
    assert!(fx.status_write_requests().await.is_empty());

    // 5xx after the post is sent: OutcomeUnknown.
    let fx = Fx::start().await;
    fx.mount_status_write_status(500, json!({"error": "server error"}))
        .await;
    let err = publish_text(&fx, "hello", 98).await.unwrap_err();
    assert!(matches!(err, AgentError::OutcomeUnknown { .. }), "{err:?}");
    assert_eq!(err.retry_class(), RetryClass::Ambiguous);
    assert_eq!(fx.status_write_requests().await.len(), 1);
}
