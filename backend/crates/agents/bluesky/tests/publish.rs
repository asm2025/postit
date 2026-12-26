//! Facets, composition, validation, and the publishing pipeline against an HTTPS mock PDS.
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

use std::collections::HashSet;
use std::sync::atomic::{AtomicBool, AtomicUsize, Ordering};
use std::sync::{Arc, Mutex};
use std::time::Duration;

use async_trait::async_trait;
use bytes::Bytes;
use common::{
    ACCESS, DID, Fx, REFRESH, body_json, mount_get, mount_post, requests_to, session_json,
};
use postit_agent_bluesky::descriptor::descriptor;
use postit_agent_bluesky::{FacetKind, RawFacet, find_facets, record_key};
use postit_agent_kit::testkit::responders;
use postit_core::{
    Agent as _, AgentError, Clock as _, DeliveryId, ImageLimits, MediaAsset, MediaAssetId,
    MediaAssetState, MediaError, MediaItem, MediaKind, PostKind, PreparedImage, PublishMode,
    PublishOutcome, PublishProgress, PublishRequest, ReconcileOutcome, ReconcileRequest,
    RetryClass, ShrinkError, TextMeasure, UserId, Variant, ViolationCode, measure,
};
use serde_json::{Value, json};
use url::Url;
use uuid::Uuid;
use wiremock::matchers::{method, path};
use wiremock::{Mock, MockServer, Request, ResponseTemplate};

const GET_RECORD: &str = "com.atproto.repo.getRecord";
const CREATE_RECORD: &str = "com.atproto.repo.createRecord";
const UPLOAD_BLOB: &str = "com.atproto.repo.uploadBlob";
const RESOLVE_HANDLE: &str = "com.atproto.identity.resolveHandle";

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

    fn canceled() -> Self {
        let progress = Self::new();
        progress.cancel.store(true, Ordering::SeqCst);
        progress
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

fn uuid_v7(ms: u64, random: u128) -> Uuid {
    let mut bytes = random.to_be_bytes();
    let millis = (ms & 0x0000_ffff_ffff_ffff).to_be_bytes();
    bytes[0..6].copy_from_slice(&millis[2..]);
    bytes[6] = (bytes[6] & 0x0f) | 0x70;
    bytes[8] = (bytes[8] & 0x3f) | 0x80;
    Uuid::from_bytes(bytes)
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

fn variant(
    text: &str,
    items: &[(MediaAsset, Option<&str>)],
    link: Option<Url>,
    options: Value,
) -> Variant {
    Variant {
        target: common::account(DID),
        kind: PostKind::Post,
        text: text.to_owned(),
        media: items
            .iter()
            .map(|(asset, alt)| MediaItem {
                asset: asset.id,
                alt_text: alt.map(str::to_owned),
            })
            .collect(),
        link,
        tags: Vec::new(),
        disclose_ai_generated: false,
        reply_to: None,
        email: None,
        options: options.as_object().cloned().unwrap_or_default(),
    }
}

fn text_variant(text: &str) -> Variant {
    variant(text, &[], None, json!({}))
}

fn request<'a>(
    variant: &'a Variant,
    assets: &'a [MediaAsset],
    key: DeliveryId,
    mode: PublishMode,
) -> PublishRequest<'a> {
    PublishRequest {
        variant,
        assets,
        mode,
        native_publish_at: None,
        container_ref: None,
        idempotency_key: key,
        formats: &[],
        earlier_attempt: None,
        known_posts: &[],
    }
}

fn blob_ref(link: &str, mime: &str, size: u64) -> Value {
    json!({
        "$type": "blob",
        "ref": {"$link": link},
        "mimeType": mime,
        "size": size,
    })
}

fn record_not_found() -> ResponseTemplate {
    ResponseTemplate::new(400).set_body_json(json!({
        "error": "RecordNotFound",
        "message": "Record not found",
    }))
}

fn record_found_for(request: &Request) -> ResponseTemplate {
    let rkey = request
        .url
        .query_pairs()
        .find(|(key, _)| key == "rkey")
        .map(|(_, value)| value.into_owned())
        .unwrap_or_default();
    ResponseTemplate::new(200).set_body_json(json!({
        "uri": format!("at://{DID}/app.bsky.feed.post/{rkey}"),
        "cid": "cid-record",
        "value": {
            "$type": "app.bsky.feed.post",
            "text": "earlier",
            "createdAt": "2026-01-01T00:00:00Z",
        },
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

async fn mount_session(fx: &Fx) {
    fx.mount_create(session_json(ACCESS, REFRESH)).await;
}

async fn mount_get_record(fx: &Fx, respond: impl wiremock::Respond + 'static) {
    mount_get(&fx.tls.mock, GET_RECORD, respond).await;
}

async fn mount_create_record(fx: &Fx, respond: impl wiremock::Respond + 'static) {
    mount_post(&fx.tls.mock, CREATE_RECORD, respond).await;
}

async fn mount_upload_blob(fx: &Fx, respond: impl wiremock::Respond + 'static) {
    mount_post(&fx.tls.mock, UPLOAD_BLOB, respond).await;
}

async fn mount_resolve(fx: &Fx, respond: impl wiremock::Respond + 'static) {
    mount_get(&fx.tls.mock, RESOLVE_HANDLE, respond).await;
}

async fn mount_create_ok(fx: &Fx) {
    mount_create_record(fx, |request: &Request| create_ok_for(request)).await;
}

async fn mount_absent(fx: &Fx) {
    mount_get_record(fx, |_: &Request| record_not_found()).await;
}

async fn mount_blobs(fx: &Fx) {
    let next = AtomicUsize::new(0);
    mount_upload_blob(fx, move |_: &Request| {
        let n = next.fetch_add(1, Ordering::SeqCst) + 1;
        ResponseTemplate::new(200).set_body_json(json!({
            "blob": blob_ref(&format!("blob-{n}"), "image/jpeg", 100),
        }))
    })
    .await;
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

fn query_param(request: &Request, name: &str) -> Option<String> {
    request
        .url
        .query_pairs()
        .find(|(key, _)| key == name)
        .map(|(_, value)| value.into_owned())
}

#[test]
fn record_key_is_a_tid() {
    const ALPHABET: &[u8] = b"234567abcdefghijklmnopqrstuvwxyz";
    fn check(key: &str) -> u64 {
        assert_eq!(key.len(), 13, "{key}");
        let bytes = key.as_bytes();
        assert!(
            b"234567abcdefghij".contains(&bytes[0]),
            "first char of {key}"
        );
        assert!(
            bytes[1..].iter().all(|b| ALPHABET.contains(b)),
            "letters of {key}"
        );
        bytes.iter().fold(0_u64, |value, &byte| {
            let digit = u64::try_from(
                ALPHABET
                    .iter()
                    .position(|candidate| *candidate == byte)
                    .unwrap(),
            )
            .unwrap();
            (value << 5) | digit
        })
    }
    fn uuid_millis(uuid: Uuid) -> u64 {
        uuid.as_bytes()[0..6]
            .iter()
            .fold(0_u64, |value, &byte| (value << 8) | u64::from(byte))
    }

    // Same delivery, same key.
    let delivery = id(0x0192_3456_789a_bcde_f012_3456_789a_bcde);
    let key = record_key(delivery);
    assert_eq!(key, record_key(delivery));
    let _ = check(&key);

    // The key carries the UUIDv7's own millisecond, to within a millisecond.
    for (ms, random) in [
        (1_700_000_000_000_u64, 1_u128),
        (1_700_000_000_123, 0xdead_beef_cafe_babe),
        (1_792_000_000_000, 0x1234_5678_9abc_def0),
    ] {
        let uuid = uuid_v7(ms, random);
        let key = record_key(DeliveryId::from_uuid(uuid));
        let tid = check(&key);
        let micros = tid >> 10;
        let millis = micros / 1_000;
        assert!(
            millis.abs_diff(uuid_millis(uuid)) <= 1,
            "{ms}: {millis} vs {}",
            uuid_millis(uuid)
        );
    }

    // 10,000 fixed IDs one millisecond apart all give different keys.
    let base = 1_700_000_000_000_u64;
    let mut seen = HashSet::new();
    for i in 0..10_000_u64 {
        let uuid = uuid_v7(base + i, u128::from(i) * 0x9e37_79b9_7f4a_7c15);
        let key = record_key(DeliveryId::from_uuid(uuid));
        let _ = check(&key);
        seen.insert(key);
    }
    assert_eq!(seen.len(), 10_000);

    // Two fixed IDs of one millisecond with different random bits differ.
    let one = uuid_v7(1_700_000_000_500, 0x1111_2222_3333_4444_5555_6666_7777_8888);
    let two = uuid_v7(1_700_000_000_500, 0x9999_aaaa_bbbb_cccc_dddd_eeee_ffff_0000);
    assert_ne!(
        record_key(DeliveryId::from_uuid(one)),
        record_key(DeliveryId::from_uuid(two))
    );
}

#[tokio::test]
async fn facet_ranges_are_bytes() {
    fn links(text: &str) -> Vec<RawFacet> {
        find_facets(text)
            .into_iter()
            .filter(|facet| matches!(facet.kind, FacetKind::Link))
            .collect()
    }
    fn one_link(text: &str) -> &str {
        let found = links(text);
        assert_eq!(found.len(), 1, "{text:?}: {found:?}");
        &text[found[0].start..found[0].end]
    }

    assert!(find_facets("").is_empty());

    // An emoji before the link moves the byte range by four bytes.
    let text = "😀 https://example.com/x, done";
    let found = links(text);
    assert_eq!(found.len(), 1);
    let start = text.find("https://").unwrap();
    assert_eq!(found[0].start, start);
    assert_eq!(found[0].end, start + "https://example.com/x".len());
    assert_eq!(&text[found[0].start..found[0].end], "https://example.com/x");

    // Ends before trailing punctuation and keeps balanced parentheses.
    for (text, want) in [
        ("https://example.com/x.", "https://example.com/x"),
        ("https://example.com/x, next", "https://example.com/x"),
        ("(https://example.com/x)", "https://example.com/x"),
        ("https://example.com/x。あと", "https://example.com/x"),
        (
            "https://en.wikipedia.org/wiki/Foo_(bar))",
            "https://en.wikipedia.org/wiki/Foo_(bar)",
        ),
        (
            "See https://en.wikipedia.org/wiki/Foo_(bar), next",
            "https://en.wikipedia.org/wiki/Foo_(bar)",
        ),
        ("https://example.com/x日本語", "https://example.com/x"),
        ("https://example.com/x，あと", "https://example.com/x"),
        ("https://example.com/x）", "https://example.com/x"),
        ("https://example.com/x'", "https://example.com/x"),
    ] {
        assert_eq!(one_link(text), want, "{text:?}");
    }

    // Tags: no trailing punctuation, and `#1` is not a tag.
    let tags: Vec<String> = find_facets("a #tag, #1 #two.")
        .into_iter()
        .filter_map(|facet| match facet.kind {
            FacetKind::Tag { tag } => Some(tag),
            _ => None,
        })
        .collect();
    assert_eq!(tags, ["tag", "two"]);

    // An email address is no mention; a real handle is.
    let mention_text = "ann@example.com and @ann.bsky.social";
    let mentions: Vec<RawFacet> = find_facets(mention_text)
        .into_iter()
        .filter(|facet| matches!(facet.kind, FacetKind::Mention { .. }))
        .collect();
    assert_eq!(mentions.len(), 1);
    assert_eq!(
        &mention_text[mentions[0].start..mentions[0].end],
        "@ann.bsky.social"
    );
    assert_eq!(
        mentions[0].kind,
        FacetKind::Mention {
            handle: "ann.bsky.social".to_owned()
        }
    );

    // Published facets carry UTF-8 byte ranges and the resolved mention DID.
    let fx = Fx::start().await;
    mount_session(&fx).await;
    mount_absent(&fx).await;
    mount_resolve(&fx, |request: &Request| {
        assert_eq!(
            query_param(request, "handle").as_deref(),
            Some("ann.bsky.social")
        );
        ResponseTemplate::new(200).set_body_json(json!({"did": "did:plc:friend"}))
    })
    .await;
    mount_create_ok(&fx).await;
    let text = "😀 hi @ann.bsky.social #tag https://example.com/x";
    let v = text_variant(text);
    let outcome = fx
        .client()
        .publish(
            request(&v, &[], id(11), PublishMode::Live),
            &Progress::new(),
        )
        .await
        .unwrap();
    assert!(matches!(outcome, PublishOutcome::Published(_)));
    let creates = requests_to(&fx.tls.mock, CREATE_RECORD).await;
    assert_eq!(creates.len(), 1);
    let record = &body_json(&creates[0])["record"];
    assert_eq!(record["text"], text);
    let facets = record["facets"].as_array().unwrap();
    let link_start = text.find("https://").unwrap();
    let mention_start = text.find("@ann").unwrap();
    let tag_start = text.find("#tag").unwrap();
    let by_type = |kind: &str| {
        facets
            .iter()
            .find(|facet| {
                facet["features"][0]["$type"]
                    .as_str()
                    .unwrap()
                    .ends_with(kind)
            })
            .unwrap_or_else(|| panic!("no {kind} facet in {facets:?}"))
    };
    let link = by_type("#link");
    assert_eq!(link["index"]["byteStart"], json!(link_start));
    assert_eq!(
        link["index"]["byteEnd"],
        json!(link_start + "https://example.com/x".len())
    );
    assert_eq!(link["features"][0]["uri"], "https://example.com/x");
    let mention = by_type("#mention");
    assert_eq!(mention["index"]["byteStart"], json!(mention_start));
    assert_eq!(
        mention["index"]["byteEnd"],
        json!(mention_start + "@ann.bsky.social".len())
    );
    assert_eq!(mention["features"][0]["did"], "did:plc:friend");
    let tag = by_type("#tag");
    assert_eq!(tag["index"]["byteStart"], json!(tag_start));
    assert_eq!(tag["index"]["byteEnd"], json!(tag_start + "#tag".len()));
    assert_eq!(tag["features"][0]["tag"], "tag");
}

#[tokio::test]
async fn unknown_handle_stays_text() {
    let text = "hi @nobody.example";
    // `InvalidRequest` is what bsky.social and its PDS hosts answer for a handle on any domain
    // that is not their own.
    for code in [
        "HandleNotFound",
        "InvalidRequest",
        "UnableToResolveHandle",
        "InvalidHandle",
    ] {
        let fx = Fx::start().await;
        mount_session(&fx).await;
        mount_absent(&fx).await;
        let error = code.to_owned();
        mount_resolve(&fx, move |_: &Request| {
            ResponseTemplate::new(400).set_body_json(json!({
                "error": error,
                "message": "unable to resolve handle",
            }))
        })
        .await;
        mount_create_ok(&fx).await;
        let v = text_variant(text);
        let outcome = fx
            .client()
            .publish(request(&v, &[], id(2), PublishMode::Live), &Progress::new())
            .await
            .unwrap_or_else(|err| panic!("{code}: {err:?}"));
        assert!(matches!(outcome, PublishOutcome::Published(_)), "{code}");
        let creates = requests_to(&fx.tls.mock, CREATE_RECORD).await;
        assert_eq!(creates.len(), 1, "{code}");
        let record = &body_json(&creates[0])["record"];
        assert_eq!(record["text"], text, "{code}");
        assert!(
            record.get("facets").is_none(),
            "{code}: unexpected facets: {}",
            record["facets"]
        );
    }
}

#[tokio::test]
async fn a_time_after_an_at_sign_is_not_looked_up() {
    let fx = Fx::start().await;
    mount_session(&fx).await;
    mount_absent(&fx).await;
    mount_create_ok(&fx).await;
    let v = text_variant("doors open @7.30pm");
    let outcome = fx
        .client()
        .publish(request(&v, &[], id(2), PublishMode::Live), &Progress::new())
        .await
        .unwrap();
    assert!(matches!(outcome, PublishOutcome::Published(_)));
    assert!(requests_to(&fx.tls.mock, RESOLVE_HANDLE).await.is_empty());
}

/// The user changed their handle, so only the DID still signs in.
#[tokio::test]
async fn publish_and_reconcile_sign_in_with_the_did() {
    let mut v = text_variant("hi");
    v.target.remote_id = DID.to_owned();

    let fx = Fx::start().await;
    mount_session(&fx).await;
    mount_absent(&fx).await;
    mount_create_ok(&fx).await;
    fx.client()
        .publish(request(&v, &[], id(2), PublishMode::Live), &Progress::new())
        .await
        .unwrap();
    let sign_ins = requests_to(&fx.tls.mock, common::CREATE).await;
    assert_eq!(sign_ins.len(), 1);
    assert_eq!(body_json(&sign_ins[0])["identifier"], DID);

    let fx = Fx::start().await;
    mount_session(&fx).await;
    mount_absent(&fx).await;
    let now = fx.ctx.clock.now();
    fx.client()
        .reconcile(ReconcileRequest {
            variant: &v,
            container_ref: None,
            attempted_at: now,
            unknown_since: now,
            idempotency_key: id(2),
            known_posts: &[],
        })
        .await
        .unwrap();
    let sign_ins = requests_to(&fx.tls.mock, common::CREATE).await;
    assert_eq!(sign_ins.len(), 1);
    assert_eq!(body_json(&sign_ins[0])["identifier"], DID);
}

#[tokio::test]
async fn failure_to_resolve_posts_nothing() {
    for (status, error) in [(500, "InternalServerError"), (400, "SomethingElse")] {
        let fx = Fx::start().await;
        mount_session(&fx).await;
        mount_absent(&fx).await;
        mount_resolve(&fx, move |_: &Request| {
            ResponseTemplate::new(status).set_body_json(json!({"error": error}))
        })
        .await;
        mount_create_ok(&fx).await;
        let v = text_variant("hi @ann.bsky.social");
        let err = fx
            .client()
            .publish(request(&v, &[], id(3), PublishMode::Live), &Progress::new())
            .await
            .unwrap_err();
        assert_eq!(
            err.retry_class(),
            RetryClass::Retryable,
            "{status} {error}: {err:?}"
        );
        assert!(
            matches!(err, AgentError::Transport { .. }),
            "{status} {error}: {err:?}"
        );
        assert!(requests_to(&fx.tls.mock, UPLOAD_BLOB).await.is_empty());
        assert!(requests_to(&fx.tls.mock, CREATE_RECORD).await.is_empty());
    }
}

#[tokio::test]
async fn limits() {
    let fx = Fx::start().await;
    let client = fx.client();
    let formats = descriptor().formats;

    // 301 graphemes is a violation.
    let over_graphemes = text_variant(&"a".repeat(301));
    let found = client
        .validate(&over_graphemes, &[], &formats)
        .await
        .unwrap();
    assert!(
        found.iter().any(|violation| {
            violation.code == ViolationCode::TextTooLong
                && violation.path.as_deref() == Some("text")
                && violation.params["measure"] == json!("graphemes")
                && violation.params["max"] == json!(300)
        }),
        "{found:?}"
    );

    // 3,001 bytes under 300 graphemes is a violation.
    let cluster = format!("e{}", "\u{0301}".repeat(12));
    let long_bytes = cluster.repeat(130);
    assert_eq!(measure(&long_bytes, TextMeasure::Graphemes), 130);
    assert!(long_bytes.len() > 3_000);
    let over_bytes = text_variant(&long_bytes);
    let found = client.validate(&over_bytes, &[], &formats).await.unwrap();
    assert!(
        found.iter().any(|violation| {
            violation.code == ViolationCode::TextTooLong
                && violation.path.as_deref() == Some("text")
                && violation.params["measure"] == json!("bytes")
                && violation.params["max"] == json!(3_000)
                && violation.params["actual"] == json!(long_bytes.len())
        }),
        "{found:?}"
    );

    // Alt text of 2,001 characters is a violation.
    let image_asset = image(10, 1_000, Some((100, 100)));
    let alt = "x".repeat(2_001);
    let with_alt = variant(
        "hello",
        &[(image_asset.clone(), Some(&alt))],
        None,
        json!({}),
    );
    let found = client
        .validate(&with_alt, std::slice::from_ref(&image_asset), &formats)
        .await
        .unwrap();
    assert!(
        found.iter().any(|violation| {
            violation.code == ViolationCode::AgentRule
                && violation.path.as_deref() == Some("media[0]")
        }),
        "{found:?}"
    );

    // An image over the shrinker's source pixel limit is a violation.
    fx.ctx.shrinker.set_max_source_pixels(100);
    let too_many_pixels = image(11, 2_000_001, Some((100, 100)));
    let huge = variant("hello", &[(too_many_pixels.clone(), None)], None, json!({}));
    let found = client
        .validate(&huge, std::slice::from_ref(&too_many_pixels), &formats)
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

    // Within the limits there is nothing to report.
    let fits = text_variant(&"a".repeat(300));
    assert!(
        client
            .validate(&fits, &[], &formats)
            .await
            .unwrap()
            .is_empty()
    );
    let alt_ok = "x".repeat(2_000);
    let with_alt = variant(
        "hello",
        &[(image_asset.clone(), Some(&alt_ok))],
        None,
        json!({}),
    );
    assert!(
        client
            .validate(&with_alt, std::slice::from_ref(&image_asset), &formats)
            .await
            .unwrap()
            .is_empty()
    );
}

#[tokio::test]
async fn shrink_failure_maps_via_the_kit() {
    let fx = Fx::start().await;
    mount_session(&fx).await;
    mount_absent(&fx).await;
    fx.ctx.shrinker.set_error(ShrinkError::Unreadable);
    let asset = image(12, 2_000_001, Some((10, 10)));
    let v = variant("hello", &[(asset.clone(), None)], None, json!({}));
    let err = fx
        .client()
        .publish(
            request(&v, std::slice::from_ref(&asset), id(99), PublishMode::Live),
            &Progress::new(),
        )
        .await
        .unwrap_err();
    assert_eq!(err.retry_class(), RetryClass::Permanent, "{err:?}");
    assert_eq!(
        reason(&err),
        "This image could not be read. Upload a different file."
    );
    assert!(requests_to(&fx.tls.mock, UPLOAD_BLOB).await.is_empty());

    let fx = Fx::start().await;
    mount_session(&fx).await;
    mount_absent(&fx).await;
    fx.ctx
        .shrinker
        .set_error(ShrinkError::Storage(MediaError::Io("disk".into())));
    let asset = image(13, 2_000_001, Some((10, 10)));
    let v = variant("hello", &[(asset.clone(), None)], None, json!({}));
    let err = fx
        .client()
        .publish(
            request(&v, std::slice::from_ref(&asset), id(98), PublishMode::Live),
            &Progress::new(),
        )
        .await
        .unwrap_err();
    assert!(matches!(err, AgentError::Transport { .. }), "{err:?}");
    assert_eq!(err.retry_class(), RetryClass::Retryable);
}

#[tokio::test]
async fn image_post() {
    // One image with alt text and an aspect ratio.
    let fx = Fx::start().await;
    mount_session(&fx).await;
    mount_absent(&fx).await;
    mount_blobs(&fx).await;
    mount_create_ok(&fx).await;
    let first = image(20, 1_000, Some((800, 600)));
    fx.ctx
        .media_store
        .insert(first.id, Bytes::from_static(b"first-image"));
    let v = variant("hello", &[(first.clone(), Some("A cat"))], None, json!({}));
    let outcome = fx
        .client()
        .publish(
            request(&v, std::slice::from_ref(&first), id(4), PublishMode::Live),
            &Progress::new(),
        )
        .await
        .unwrap();
    assert!(matches!(outcome, PublishOutcome::Published(_)));
    let uploads = requests_to(&fx.tls.mock, UPLOAD_BLOB).await;
    assert_eq!(uploads.len(), 1);
    assert_eq!(uploads[0].body.as_slice(), b"first-image");
    assert_eq!(header(&uploads[0], "content-type"), Some("image/jpeg"));
    assert_eq!(
        header(&uploads[0], "authorization"),
        Some("Bearer access-token-1")
    );
    let creates = requests_to(&fx.tls.mock, CREATE_RECORD).await;
    assert_eq!(creates.len(), 1);
    let body = body_json(&creates[0]);
    assert_eq!(body["repo"], DID);
    assert_eq!(body["collection"], "app.bsky.feed.post");
    assert_eq!(body["rkey"], record_key(id(4)));
    let record = &body["record"];
    assert_eq!(record["$type"], "app.bsky.feed.post");
    assert_eq!(record["text"], "hello");
    assert_eq!(record["createdAt"], "2026-01-01T00:00:00Z");
    assert_eq!(record["embed"]["$type"], "app.bsky.embed.images");
    let embedded = &record["embed"]["images"][0];
    assert_eq!(embedded["alt"], "A cat");
    assert_eq!(embedded["image"], blob_ref("blob-1", "image/jpeg", 100));
    assert_eq!(
        embedded["aspectRatio"],
        json!({"width": 800, "height": 600})
    );

    // Four images keep their order and omit unknown dimensions.
    let fx = Fx::start().await;
    mount_session(&fx).await;
    mount_absent(&fx).await;
    mount_blobs(&fx).await;
    mount_create_ok(&fx).await;
    let a1 = image(21, 10, Some((100, 200)));
    let a2 = image(22, 11, None);
    let a3 = image(23, 12, Some((300, 400)));
    let a4 = image(24, 13, Some((500, 600)));
    for (n, asset) in [(1, &a1), (2, &a2), (3, &a3), (4, &a4)] {
        fx.ctx
            .media_store
            .insert(asset.id, Bytes::from(format!("image-{n}")));
    }
    let assets = [a1.clone(), a2.clone(), a3.clone(), a4.clone()];
    let v = variant(
        "four",
        &[
            (a1, Some("one")),
            (a2, None),
            (a3, Some("three")),
            (a4.clone(), Some("four")),
        ],
        None,
        json!({}),
    );
    fx.client()
        .publish(
            request(&v, &assets, id(5), PublishMode::Live),
            &Progress::new(),
        )
        .await
        .unwrap();
    let uploads = requests_to(&fx.tls.mock, UPLOAD_BLOB).await;
    assert_eq!(uploads.len(), 4);
    for (n, upload) in uploads.iter().enumerate() {
        assert_eq!(upload.body, format!("image-{}", n + 1).into_bytes());
    }
    let creates = requests_to(&fx.tls.mock, CREATE_RECORD).await;
    let images = body_json(&creates[0])["record"]["embed"]["images"]
        .as_array()
        .unwrap()
        .clone();
    assert_eq!(images.len(), 4);
    assert_eq!(images[0]["alt"], "one");
    assert_eq!(
        images[0]["aspectRatio"],
        json!({"width": 100, "height": 200})
    );
    assert_eq!(images[1]["alt"], "");
    assert!(images[1].get("aspectRatio").is_none(), "{}", images[1]);
    assert_eq!(images[2]["alt"], "three");
    assert_eq!(
        images[2]["aspectRatio"],
        json!({"width": 300, "height": 400})
    );
    assert_eq!(images[3]["alt"], "four");
    assert_eq!(
        images[3]["aspectRatio"],
        json!({"width": 500, "height": 600})
    );
    for (n, image) in images.iter().enumerate() {
        assert_eq!(
            image["image"],
            blob_ref(&format!("blob-{}", n + 1), "image/jpeg", 100)
        );
    }

    // A rotated photo over 2,000,000 bytes goes out smaller, with the upright ratio of
    // what was sent.
    let fx = Fx::start().await;
    mount_session(&fx).await;
    mount_absent(&fx).await;
    mount_blobs(&fx).await;
    mount_create_ok(&fx).await;
    fx.ctx.shrinker.set_result(PreparedImage {
        bytes: Bytes::from_static(b"small-image"),
        mime: "image/jpeg".to_owned(),
        width: Some(1080),
        height: Some(1920),
    });
    let rotated = image(25, 2_500_000, Some((4032, 3024)));
    let v = variant("rotated", &[(rotated.clone(), None)], None, json!({}));
    fx.client()
        .publish(
            request(&v, std::slice::from_ref(&rotated), id(6), PublishMode::Live),
            &Progress::new(),
        )
        .await
        .unwrap();
    assert_eq!(
        fx.ctx.shrinker.calls(),
        vec![ImageLimits {
            max_bytes: 2_000_000,
            max_pixels: None,
        }]
    );
    let uploads = requests_to(&fx.tls.mock, UPLOAD_BLOB).await;
    assert_eq!(uploads.len(), 1);
    assert_eq!(uploads[0].body.as_slice(), b"small-image");
    let creates = requests_to(&fx.tls.mock, CREATE_RECORD).await;
    let embedded = &body_json(&creates[0])["record"]["embed"]["images"][0];
    assert_eq!(
        embedded["aspectRatio"],
        json!({"width": 1080, "height": 1920})
    );
}

async fn start_page_server() -> (MockServer, String) {
    let server = MockServer::start().await;
    let url = format!("{}/page", server.uri());
    (server, url)
}

async fn mount_page(server: &MockServer, page_path: &str, html: &str) {
    let page_path = page_path.to_owned();
    let html = html.to_owned();
    Mock::given(method("GET"))
        .and(path(page_path))
        .respond_with(move |_: &Request| {
            ResponseTemplate::new(200).set_body_raw(html.clone(), "text/html; charset=utf-8")
        })
        .mount(server)
        .await;
}

fn requests_to_path(requests: &[Request], want: &str) -> usize {
    requests
        .iter()
        .filter(|request| request.url.path() == want)
        .count()
}

#[tokio::test]
async fn link_card_is_made_once() {
    // The link field wins over an earlier URL in the text, and the card is fetched once.
    let fx = Fx::start().await;
    let (pages, page_url) = start_page_server().await;
    let html = r#"<html><head><title>Page title</title>
        <meta property="og:description" content="Description">
        <meta property="og:image" content="/pic.jpg"></head><body></body></html>"#;
    mount_page(&pages, "/page", html).await;
    mount_page(&pages, "/other", html).await;
    Mock::given(method("GET"))
        .and(path("/pic.jpg"))
        .respond_with(|_: &Request| {
            ResponseTemplate::new(200).set_body_raw(b"picture-bytes".to_vec(), "image/jpeg")
        })
        .mount(&pages)
        .await;
    mount_session(&fx).await;
    mount_absent(&fx).await;
    mount_blobs(&fx).await;
    mount_create_ok(&fx).await;
    let other = format!("{}/other", pages.uri());
    let v = variant(
        &format!("Read {other}"),
        &[],
        Some(Url::parse(&page_url).unwrap()),
        json!({}),
    );
    let outcome = fx
        .client()
        .publish(request(&v, &[], id(7), PublishMode::Live), &Progress::new())
        .await
        .unwrap();
    assert!(matches!(outcome, PublishOutcome::Published(_)));
    let page_requests = pages.received_requests().await.unwrap();
    assert_eq!(requests_to_path(&page_requests, "/page"), 1);
    assert_eq!(requests_to_path(&page_requests, "/pic.jpg"), 1);
    assert_eq!(requests_to_path(&page_requests, "/other"), 0);
    let creates = requests_to(&fx.tls.mock, CREATE_RECORD).await;
    assert_eq!(creates.len(), 1);
    let record = &body_json(&creates[0])["record"];
    let external = &record["embed"]["external"];
    assert_eq!(record["embed"]["$type"], "app.bsky.embed.external");
    assert_eq!(external["uri"], page_url);
    assert_eq!(external["title"], "Page title");
    assert_eq!(external["description"], "Description");
    assert_eq!(external["thumb"], blob_ref("blob-1", "image/jpeg", 100));
    assert!(record["text"].as_str().unwrap().contains(&page_url));
    assert_eq!(
        record["facets"]
            .as_array()
            .unwrap()
            .iter()
            .filter(|facet| facet["features"][0]["$type"] == "app.bsky.richtext.facet#link")
            .count(),
        2
    );
    let uploads = requests_to(&fx.tls.mock, UPLOAD_BLOB).await;
    assert_eq!(uploads.len(), 1);
    assert_eq!(uploads[0].body.as_slice(), b"picture-bytes");

    // Without the link field, the first URL in the text is used.
    let fx = Fx::start().await;
    let (pages, first_url) = start_page_server().await;
    mount_page(&pages, "/page", html).await;
    mount_page(&pages, "/second", html).await;
    mount_session(&fx).await;
    mount_absent(&fx).await;
    mount_blobs(&fx).await;
    mount_create_ok(&fx).await;
    let second = format!("{}/second", pages.uri());
    let v = text_variant(&format!("See {first_url} and {second}"));
    fx.client()
        .publish(request(&v, &[], id(8), PublishMode::Live), &Progress::new())
        .await
        .unwrap();
    let page_requests = pages.received_requests().await.unwrap();
    assert_eq!(requests_to_path(&page_requests, "/page"), 1);
    assert_eq!(requests_to_path(&page_requests, "/second"), 0);
    let creates = requests_to(&fx.tls.mock, CREATE_RECORD).await;
    assert_eq!(
        body_json(&creates[0])["record"]["embed"]["external"]["uri"],
        first_url
    );

    // No card with media.
    let fx = Fx::start().await;
    let (pages, page_url) = start_page_server().await;
    mount_page(&pages, "/page", html).await;
    mount_session(&fx).await;
    mount_absent(&fx).await;
    mount_blobs(&fx).await;
    mount_create_ok(&fx).await;
    let image_asset = image(30, 100, Some((10, 10)));
    fx.ctx
        .media_store
        .insert(image_asset.id, Bytes::from_static(b"img"));
    let v = variant(
        "look",
        &[(image_asset.clone(), None)],
        Some(Url::parse(&page_url).unwrap()),
        json!({}),
    );
    fx.client()
        .publish(
            request(
                &v,
                std::slice::from_ref(&image_asset),
                id(9),
                PublishMode::Live,
            ),
            &Progress::new(),
        )
        .await
        .unwrap();
    assert!(
        pages.received_requests().await.unwrap().is_empty(),
        "a link card was fetched for an image post"
    );
    let creates = requests_to(&fx.tls.mock, CREATE_RECORD).await;
    assert_eq!(
        body_json(&creates[0])["record"]["embed"]["$type"],
        "app.bsky.embed.images"
    );

    // No card with no_link_preview.
    let fx = Fx::start().await;
    let (pages, page_url) = start_page_server().await;
    mount_page(&pages, "/page", html).await;
    mount_session(&fx).await;
    mount_absent(&fx).await;
    mount_create_ok(&fx).await;
    let v = variant(
        "look",
        &[],
        Some(Url::parse(&page_url).unwrap()),
        json!({"no_link_preview": true}),
    );
    fx.client()
        .publish(
            request(&v, &[], id(10), PublishMode::Live),
            &Progress::new(),
        )
        .await
        .unwrap();
    assert!(pages.received_requests().await.unwrap().is_empty());
    let creates = requests_to(&fx.tls.mock, CREATE_RECORD).await;
    let record = &body_json(&creates[0])["record"];
    assert!(record.get("embed").is_none(), "{record}");
    assert!(record["text"].as_str().unwrap().contains(&page_url));

    // A card picture over 1,000,000 bytes is shrunk to at most 1,000,000 bytes.
    let fx = Fx::start().await;
    let (pages, page_url) = start_page_server().await;
    mount_page(&pages, "/page", html).await;
    Mock::given(method("GET"))
        .and(path("/pic.jpg"))
        .respond_with(|_: &Request| {
            ResponseTemplate::new(200).set_body_raw(vec![b'x'; 1_000_001], "image/jpeg")
        })
        .mount(&pages)
        .await;
    mount_session(&fx).await;
    mount_absent(&fx).await;
    mount_blobs(&fx).await;
    mount_create_ok(&fx).await;
    fx.ctx.shrinker.set_result(PreparedImage {
        bytes: Bytes::from(vec![b'p'; 500]),
        mime: "image/jpeg".to_owned(),
        width: None,
        height: None,
    });
    let v = variant("look", &[], Some(Url::parse(&page_url).unwrap()), json!({}));
    fx.client()
        .publish(
            request(&v, &[], id(11), PublishMode::Live),
            &Progress::new(),
        )
        .await
        .unwrap();
    assert_eq!(
        fx.ctx.shrinker.calls(),
        vec![ImageLimits {
            max_bytes: 1_000_000,
            max_pixels: None,
        }]
    );
    let uploads = requests_to(&fx.tls.mock, UPLOAD_BLOB).await;
    assert_eq!(uploads.len(), 1);
    assert!(uploads[0].body.len() <= 1_000_000);
    assert_eq!(uploads[0].body.len(), 500);
    let creates = requests_to(&fx.tls.mock, CREATE_RECORD).await;
    assert_eq!(
        body_json(&creates[0])["record"]["embed"]["external"]["thumb"],
        blob_ref("blob-1", "image/jpeg", 100)
    );

    // A failed card still posts, without an embed.
    let fx = Fx::start().await;
    let pages = MockServer::start().await;
    Mock::given(method("GET"))
        .and(path("/page"))
        .respond_with(|_: &Request| ResponseTemplate::new(500))
        .mount(&pages)
        .await;
    let page_url = format!("{}/page", pages.uri());
    mount_session(&fx).await;
    mount_absent(&fx).await;
    mount_create_ok(&fx).await;
    let v = variant("look", &[], Some(Url::parse(&page_url).unwrap()), json!({}));
    let outcome = fx
        .client()
        .publish(
            request(&v, &[], id(12), PublishMode::Live),
            &Progress::new(),
        )
        .await
        .unwrap();
    assert!(matches!(outcome, PublishOutcome::Published(_)));
    assert_eq!(
        requests_to_path(&pages.received_requests().await.unwrap(), "/page"),
        1
    );
    let creates = requests_to(&fx.tls.mock, CREATE_RECORD).await;
    assert_eq!(creates.len(), 1);
    let record = &body_json(&creates[0])["record"];
    assert!(record.get("embed").is_none(), "{record}");
    assert!(record["text"].as_str().unwrap().contains(&page_url));

    // A card whose picture upload fails still posts, without the picture.
    let fx = Fx::start().await;
    let (pages, page_url) = start_page_server().await;
    mount_page(&pages, "/page", html).await;
    Mock::given(method("GET"))
        .and(path("/pic.jpg"))
        .respond_with(|_: &Request| {
            ResponseTemplate::new(200).set_body_raw(b"picture-bytes".to_vec(), "image/jpeg")
        })
        .mount(&pages)
        .await;
    mount_session(&fx).await;
    mount_absent(&fx).await;
    mount_upload_blob(&fx, |_: &Request| {
        ResponseTemplate::new(500).set_body_json(json!({"error": "InternalServerError"}))
    })
    .await;
    mount_create_ok(&fx).await;
    let v = variant("look", &[], Some(Url::parse(&page_url).unwrap()), json!({}));
    let outcome = fx
        .client()
        .publish(
            request(&v, &[], id(96), PublishMode::Live),
            &Progress::new(),
        )
        .await
        .unwrap();
    assert!(matches!(outcome, PublishOutcome::Published(_)));
    let creates = requests_to(&fx.tls.mock, CREATE_RECORD).await;
    assert_eq!(creates.len(), 1);
    let external = &body_json(&creates[0])["record"]["embed"]["external"];
    assert_eq!(external["title"], "Page title");
    assert!(external.get("thumb").is_none(), "{external}");

    // The web_pages handle is the one that fetches the card: a strict handle refuses a
    // private address, and the link is only sent to Bluesky in the record.
    let fx = Fx::start().await;
    let pages = MockServer::start().await;
    mount_page(&pages, "/page", html).await;
    let page_url = format!("{}/page", pages.uri());
    mount_session(&fx).await;
    mount_absent(&fx).await;
    mount_create_ok(&fx).await;
    let strict = common::strict_handles_with(fx.ca_path(), &[]);
    let mut handles = fx.ctx.http.clone();
    handles.web_pages = strict.web_pages;
    let mut ctx = fx.context_with(fx.fields());
    ctx.http = handles;
    let client = fx
        .agent
        .create_client(ctx.agent_context(Value::Null))
        .unwrap();
    let v = variant("look", &[], Some(Url::parse(&page_url).unwrap()), json!({}));
    let outcome = client
        .publish(
            request(&v, &[], id(95), PublishMode::Live),
            &Progress::new(),
        )
        .await
        .unwrap();
    assert!(matches!(outcome, PublishOutcome::Published(_)));
    assert!(pages.received_requests().await.unwrap().is_empty());
    let creates = requests_to(&fx.tls.mock, CREATE_RECORD).await;
    let record = &body_json(&creates[0])["record"];
    assert!(record.get("embed").is_none(), "{record}");
    assert_eq!(record["text"], format!("look\n\n{page_url}"));
}

#[tokio::test]
async fn earlier_success_is_found_first() {
    let fx = Fx::start().await;
    mount_session(&fx).await;
    mount_get_record(&fx, |request: &Request| record_found_for(request)).await;
    mount_blobs(&fx).await;
    mount_create_ok(&fx).await;
    let key = id(13);
    let v = text_variant("hello");
    let outcome = fx
        .client()
        .publish(request(&v, &[], key, PublishMode::Live), &Progress::new())
        .await
        .unwrap();
    let PublishOutcome::Published(receipt) = outcome else {
        panic!("{outcome:?}");
    };
    let rkey = record_key(key);
    assert_eq!(
        receipt.remote_id.as_deref(),
        Some(format!("at://{DID}/app.bsky.feed.post/{rkey}").as_str())
    );
    assert_eq!(
        receipt.remote_url.as_ref().map(Url::as_str),
        Some(format!("https://bsky.app/profile/{DID}/post/{rkey}").as_str())
    );
    assert!(requests_to(&fx.tls.mock, UPLOAD_BLOB).await.is_empty());
    assert!(requests_to(&fx.tls.mock, CREATE_RECORD).await.is_empty());
    let gets = requests_to(&fx.tls.mock, GET_RECORD).await;
    assert_eq!(gets.len(), 1);
    assert_eq!(
        query_param(&gets[0], "rkey").as_deref(),
        Some(rkey.as_str())
    );
    assert_eq!(query_param(&gets[0], "repo").as_deref(), Some(DID));
    assert_eq!(
        query_param(&gets[0], "collection").as_deref(),
        Some("app.bsky.feed.post")
    );
}

#[tokio::test]
async fn lost_answer() {
    // createRecord times out, and getRecord finds the post: published.
    let fx = Fx::start_with_timeout(Duration::from_millis(400)).await;
    mount_session(&fx).await;
    let gets = Arc::new(AtomicUsize::new(0));
    let counter = Arc::clone(&gets);
    mount_get_record(&fx, move |request: &Request| {
        if counter.fetch_add(1, Ordering::SeqCst) == 0 {
            record_not_found()
        } else {
            record_found_for(request)
        }
    })
    .await;
    mount_create_record(&fx, |_: &Request| responders::dropped()).await;
    let key = id(14);
    let v = text_variant("hello");
    let outcome = fx
        .client()
        .publish(request(&v, &[], key, PublishMode::Live), &Progress::new())
        .await
        .unwrap();
    let PublishOutcome::Published(receipt) = outcome else {
        panic!("{outcome:?}");
    };
    let rkey = record_key(key);
    assert_eq!(
        receipt.remote_id.as_deref(),
        Some(format!("at://{DID}/app.bsky.feed.post/{rkey}").as_str())
    );
    assert_eq!(gets.load(Ordering::SeqCst), 2);

    // It answers RecordNotFound: a retry.
    let fx = Fx::start_with_timeout(Duration::from_millis(400)).await;
    mount_session(&fx).await;
    mount_absent(&fx).await;
    mount_create_record(&fx, |_: &Request| responders::dropped()).await;
    let err = fx
        .client()
        .publish(
            request(&v, &[], id(15), PublishMode::Live),
            &Progress::new(),
        )
        .await
        .unwrap_err();
    assert_eq!(err.retry_class(), RetryClass::Retryable, "{err:?}");
    assert!(matches!(err, AgentError::Transport { .. }), "{err:?}");

    // It does not answer: OutcomeUnknown.
    let fx = Fx::start_with_timeout(Duration::from_millis(400)).await;
    mount_session(&fx).await;
    let calls = Arc::new(AtomicUsize::new(0));
    let counter = Arc::clone(&calls);
    mount_get_record(&fx, move |_: &Request| {
        if counter.fetch_add(1, Ordering::SeqCst) == 0 {
            record_not_found()
        } else {
            ResponseTemplate::new(500).set_body_json(json!({"error": "InternalServerError"}))
        }
    })
    .await;
    mount_create_record(&fx, |_: &Request| responders::dropped()).await;
    let err = fx
        .client()
        .publish(
            request(&v, &[], id(16), PublishMode::Live),
            &Progress::new(),
        )
        .await
        .unwrap_err();
    assert!(matches!(err, AgentError::OutcomeUnknown { .. }), "{err:?}");
    assert_eq!(err.retry_class(), RetryClass::Ambiguous, "{err:?}");
}

#[tokio::test]
async fn refusal_for_a_taken_key_is_a_success() {
    let v = text_variant("hello");

    // 400 after a missing record, then getRecord finds it: published.
    let fx = Fx::start().await;
    mount_session(&fx).await;
    let gets = Arc::new(AtomicUsize::new(0));
    let counter = Arc::clone(&gets);
    mount_get_record(&fx, move |request: &Request| {
        if counter.fetch_add(1, Ordering::SeqCst) == 0 {
            record_not_found()
        } else {
            record_found_for(request)
        }
    })
    .await;
    mount_create_record(&fx, |_: &Request| {
        ResponseTemplate::new(400).set_body_json(json!({
            "error": "InvalidRequest",
            "message": "record already exists",
        }))
    })
    .await;
    let key = id(17);
    let outcome = fx
        .client()
        .publish(request(&v, &[], key, PublishMode::Live), &Progress::new())
        .await
        .unwrap();
    let PublishOutcome::Published(receipt) = outcome else {
        panic!("{outcome:?}");
    };
    let rkey = record_key(key);
    assert_eq!(
        receipt.remote_id.as_deref(),
        Some(format!("at://{DID}/app.bsky.feed.post/{rkey}").as_str())
    );
    assert_eq!(gets.load(Ordering::SeqCst), 2);

    // When getRecord finds nothing, the refusal stands.
    let fx = Fx::start().await;
    mount_session(&fx).await;
    mount_absent(&fx).await;
    mount_create_record(&fx, |_: &Request| {
        ResponseTemplate::new(400).set_body_json(json!({
            "error": "InvalidRequest",
            "message": "planted platform words",
        }))
    })
    .await;
    let err = fx
        .client()
        .publish(
            request(&v, &[], id(18), PublishMode::Live),
            &Progress::new(),
        )
        .await
        .unwrap_err();
    assert_eq!(err.retry_class(), RetryClass::Permanent, "{err:?}");
    assert_eq!(reason(&err), "Bluesky refused this post.");
    assert!(!format!("{err:?}").contains("planted"));

    // A 500 for a taken key is published too.
    let fx = Fx::start().await;
    mount_session(&fx).await;
    let gets = Arc::new(AtomicUsize::new(0));
    let counter = Arc::clone(&gets);
    mount_get_record(&fx, move |request: &Request| {
        if counter.fetch_add(1, Ordering::SeqCst) == 0 {
            record_not_found()
        } else {
            record_found_for(request)
        }
    })
    .await;
    mount_create_record(&fx, |_: &Request| {
        ResponseTemplate::new(500).set_body_json(json!({"error": "InternalServerError"}))
    })
    .await;
    let outcome = fx
        .client()
        .publish(
            request(&v, &[], id(19), PublishMode::Live),
            &Progress::new(),
        )
        .await
        .unwrap();
    assert!(matches!(outcome, PublishOutcome::Published(_)));
    assert_eq!(gets.load(Ordering::SeqCst), 2);

    // A 500 with getRecord finding nothing is a retry.
    let fx = Fx::start().await;
    mount_session(&fx).await;
    mount_absent(&fx).await;
    mount_create_record(&fx, |_: &Request| {
        ResponseTemplate::new(500).set_body_json(json!({"error": "InternalServerError"}))
    })
    .await;
    let err = fx
        .client()
        .publish(
            request(&v, &[], id(20), PublishMode::Live),
            &Progress::new(),
        )
        .await
        .unwrap_err();
    assert_eq!(err.retry_class(), RetryClass::Retryable, "{err:?}");

    // A 503 with Retry-After is still decided by getRecord.
    let fx = Fx::start().await;
    mount_session(&fx).await;
    let gets = Arc::new(AtomicUsize::new(0));
    let counter = Arc::clone(&gets);
    mount_get_record(&fx, move |request: &Request| {
        if counter.fetch_add(1, Ordering::SeqCst) == 0 {
            record_not_found()
        } else {
            record_found_for(request)
        }
    })
    .await;
    mount_create_record(&fx, |_: &Request| {
        ResponseTemplate::new(503)
            .insert_header("retry-after", "5")
            .set_body_json(json!({"error": "ServiceUnavailable"}))
    })
    .await;
    let outcome = fx
        .client()
        .publish(
            request(&v, &[], id(97), PublishMode::Live),
            &Progress::new(),
        )
        .await
        .unwrap();
    assert!(matches!(outcome, PublishOutcome::Published(_)));
    assert_eq!(gets.load(Ordering::SeqCst), 2);

    // A 429 stays RateLimited and does not look the record up again.
    let fx = Fx::start().await;
    mount_session(&fx).await;
    mount_absent(&fx).await;
    let reset = (fx.ctx.clock.now().timestamp() + 120).to_string();
    mount_create_record(&fx, move |_: &Request| {
        ResponseTemplate::new(429).insert_header("ratelimit-reset", reset.as_str())
    })
    .await;
    let err = fx
        .client()
        .publish(
            request(&v, &[], id(21), PublishMode::Live),
            &Progress::new(),
        )
        .await
        .unwrap_err();
    assert_eq!(
        err,
        AgentError::RateLimited {
            retry_after: Some(Duration::from_secs(120)),
        }
    );
    assert_eq!(requests_to(&fx.tls.mock, GET_RECORD).await.len(), 1);
}

#[tokio::test]
async fn reconcile_is_found_or_absent() {
    let fx = Fx::start().await;
    mount_session(&fx).await;
    let calls = Arc::new(AtomicUsize::new(0));
    let counter = Arc::clone(&calls);
    mount_get_record(&fx, move |request: &Request| {
        if counter.fetch_add(1, Ordering::SeqCst) == 0 {
            record_found_for(request)
        } else {
            record_not_found()
        }
    })
    .await;
    let key = id(22);
    let v = text_variant("hello");
    let now = fx.ctx.clock.now();
    let request = ReconcileRequest {
        variant: &v,
        container_ref: None,
        attempted_at: now,
        unknown_since: now,
        idempotency_key: key,
        known_posts: &[],
    };
    let client = fx.client();
    let outcome = client.reconcile(request).await.unwrap();
    let rkey = record_key(key);
    let ReconcileOutcome::Found(receipt) = outcome else {
        panic!("{outcome:?}");
    };
    assert_eq!(
        receipt.remote_id.as_deref(),
        Some(format!("at://{DID}/app.bsky.feed.post/{rkey}").as_str())
    );
    assert_eq!(
        receipt.remote_url.as_ref().map(Url::as_str),
        Some(format!("https://bsky.app/profile/{DID}/post/{rkey}").as_str())
    );
    assert_eq!(
        client.reconcile(request).await.unwrap(),
        ReconcileOutcome::Absent
    );
    let gets = requests_to(&fx.tls.mock, GET_RECORD).await;
    assert_eq!(gets.len(), 2);
    assert_eq!(
        query_param(&gets[0], "rkey").as_deref(),
        Some(rkey.as_str())
    );
}

#[tokio::test]
async fn dry_run_makes_no_call() {
    let fx = Fx::start().await;
    let pages = MockServer::start().await;
    let page_url = format!("{}/page", pages.uri());
    let link_asset = image(40, 100, Some((10, 10)));
    let v = variant(
        "hello",
        &[(link_asset.clone(), Some("alt"))],
        Some(Url::parse(&page_url).unwrap()),
        json!({}),
    );
    let progress = Progress::new();
    let outcome = fx
        .client()
        .publish(
            request(
                &v,
                std::slice::from_ref(&link_asset),
                id(23),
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
    assert!(
        fx.tls
            .mock
            .received_requests()
            .await
            .unwrap_or_default()
            .is_empty()
    );
    assert!(pages.received_requests().await.unwrap().is_empty());
}

#[tokio::test]
async fn cancel_before_send_posts_nothing() {
    let fx = Fx::start().await;
    let progress = Progress::canceled();
    let v = text_variant("hello");
    let err = fx
        .client()
        .publish(request(&v, &[], id(24), PublishMode::Live), &progress)
        .await
        .unwrap_err();
    assert!(matches!(err, AgentError::Canceled), "{err:?}");
    assert!(progress.saved().is_empty());
    assert!(
        fx.tls
            .mock
            .received_requests()
            .await
            .unwrap_or_default()
            .is_empty()
    );
}

#[tokio::test]
async fn error_table() {
    // Sign-in refused: Authentication.
    let fx = Fx::start().await;
    fx.mount_create_fn(|_: &Request| {
        ResponseTemplate::new(401).set_body_json(json!({
            "error": "AuthenticationRequired",
            "message": "bad password",
        }))
    })
    .await;
    let v = text_variant("hello");
    let err = fx
        .client()
        .publish(
            request(&v, &[], id(25), PublishMode::Live),
            &Progress::new(),
        )
        .await
        .unwrap_err();
    assert!(matches!(err, AgentError::Authentication { .. }), "{err:?}");
    assert_eq!(err.retry_class(), RetryClass::NeedsReconnect);
    assert_eq!(reason(&err), "Bluesky did not accept this app password.");

    // Taken down, suspended, or deactivated: AccountUnreachable with a message each.
    for (code, word) in [
        ("AccountTakedown", "taken down"),
        ("AccountSuspended", "suspended"),
        ("AccountDeactivated", "deactivated"),
    ] {
        let fx = Fx::start().await;
        let code = code.to_owned();
        fx.mount_create_fn(move |_: &Request| {
            ResponseTemplate::new(400).set_body_json(json!({
                "error": code,
                "message": "planted platform words",
            }))
        })
        .await;
        let err = fx
            .client()
            .publish(
                request(&v, &[], id(26), PublishMode::Live),
                &Progress::new(),
            )
            .await
            .unwrap_err();
        assert!(
            matches!(err, AgentError::AccountUnreachable { .. }),
            "{err:?}"
        );
        assert_eq!(err.retry_class(), RetryClass::NeedsReconnect);
        assert!(reason(&err).contains(word), "{err:?}");
    }

    // 429 on an upload: RateLimited from the ratelimit-reset header.
    let fx = Fx::start().await;
    mount_session(&fx).await;
    mount_absent(&fx).await;
    let reset = (fx.ctx.clock.now().timestamp() + 300).to_string();
    mount_upload_blob(&fx, move |_: &Request| {
        ResponseTemplate::new(429).insert_header("ratelimit-reset", reset.as_str())
    })
    .await;
    let image_asset = image(41, 100, Some((10, 10)));
    fx.ctx
        .media_store
        .insert(image_asset.id, Bytes::from_static(b"img"));
    let image_variant = variant("hello", &[(image_asset.clone(), None)], None, json!({}));
    let err = fx
        .client()
        .publish(
            request(
                &image_variant,
                std::slice::from_ref(&image_asset),
                id(27),
                PublishMode::Live,
            ),
            &Progress::new(),
        )
        .await
        .unwrap_err();
    assert_eq!(
        err,
        AgentError::RateLimited {
            retry_after: Some(Duration::from_secs(300)),
        }
    );

    // Other 4xx on an upload: permanent refusal with the agent's message.
    let fx = Fx::start().await;
    mount_session(&fx).await;
    mount_absent(&fx).await;
    mount_upload_blob(&fx, |_: &Request| {
        ResponseTemplate::new(400).set_body_json(json!({
            "error": "InvalidRequest",
            "message": "planted platform words",
        }))
    })
    .await;
    let image_asset = image(42, 100, Some((10, 10)));
    fx.ctx
        .media_store
        .insert(image_asset.id, Bytes::from_static(b"img"));
    let image_variant = variant("hello", &[(image_asset.clone(), None)], None, json!({}));
    let err = fx
        .client()
        .publish(
            request(
                &image_variant,
                std::slice::from_ref(&image_asset),
                id(28),
                PublishMode::Live,
            ),
            &Progress::new(),
        )
        .await
        .unwrap_err();
    assert_eq!(err.retry_class(), RetryClass::Permanent, "{err:?}");
    assert_eq!(reason(&err), "Bluesky refused this post.");
    assert!(!format!("{err:?}").contains("planted"));

    // A takedown code on an upload stays AccountUnreachable.
    let fx = Fx::start().await;
    mount_session(&fx).await;
    mount_absent(&fx).await;
    mount_upload_blob(&fx, |_: &Request| {
        ResponseTemplate::new(400).set_body_json(json!({
            "error": "AccountTakedown",
            "message": "taken down",
        }))
    })
    .await;
    let image_asset = image(43, 100, Some((10, 10)));
    fx.ctx
        .media_store
        .insert(image_asset.id, Bytes::from_static(b"img"));
    let image_variant = variant("hello", &[(image_asset.clone(), None)], None, json!({}));
    let err = fx
        .client()
        .publish(
            request(
                &image_variant,
                std::slice::from_ref(&image_asset),
                id(29),
                PublishMode::Live,
            ),
            &Progress::new(),
        )
        .await
        .unwrap_err();
    assert!(
        matches!(err, AgentError::AccountUnreachable { .. }),
        "{err:?}"
    );
    assert!(reason(&err).contains("taken down"));

    // 5xx before createRecord: Transport, retryable.
    let fx = Fx::start().await;
    mount_session(&fx).await;
    mount_absent(&fx).await;
    mount_upload_blob(&fx, |_: &Request| {
        ResponseTemplate::new(500).set_body_json(json!({"error": "InternalServerError"}))
    })
    .await;
    let image_asset = image(44, 100, Some((10, 10)));
    fx.ctx
        .media_store
        .insert(image_asset.id, Bytes::from_static(b"img"));
    let image_variant = variant("hello", &[(image_asset.clone(), None)], None, json!({}));
    let err = fx
        .client()
        .publish(
            request(
                &image_variant,
                std::slice::from_ref(&image_asset),
                id(30),
                PublishMode::Live,
            ),
            &Progress::new(),
        )
        .await
        .unwrap_err();
    assert_eq!(err.retry_class(), RetryClass::Retryable, "{err:?}");
    assert!(matches!(err, AgentError::Transport { .. }), "{err:?}");
    assert!(requests_to(&fx.tls.mock, CREATE_RECORD).await.is_empty());

    // A timeout before createRecord: Transport, retryable, and nothing posted.
    let fx = Fx::start_with_timeout(Duration::from_millis(400)).await;
    mount_session(&fx).await;
    mount_absent(&fx).await;
    mount_resolve(&fx, |_: &Request| responders::dropped()).await;
    let mention = text_variant("hi @ann.bsky.social");
    let err = fx
        .client()
        .publish(
            request(&mention, &[], id(31), PublishMode::Live),
            &Progress::new(),
        )
        .await
        .unwrap_err();
    assert_eq!(err.retry_class(), RetryClass::Retryable, "{err:?}");
    assert!(matches!(err, AgentError::Transport { .. }), "{err:?}");
    assert!(requests_to(&fx.tls.mock, UPLOAD_BLOB).await.is_empty());
    assert!(requests_to(&fx.tls.mock, CREATE_RECORD).await.is_empty());
}
