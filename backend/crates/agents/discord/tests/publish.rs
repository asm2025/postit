//! Validating and publishing Discord posts.
#![allow(
    clippy::unwrap_used,
    clippy::expect_used,
    clippy::needless_pass_by_value,
    clippy::cloned_ref_to_slice_refs,
    clippy::assigning_clones,
    clippy::panic,
    clippy::too_many_lines
)]

mod common;

use std::sync::Arc;
use std::sync::atomic::{AtomicBool, AtomicUsize, Ordering};
use std::time::Duration;

use async_trait::async_trait;
use bytes::Bytes;
use chrono::Utc;
use common::{CHANNEL, Fx, GUILD, WEBHOOK_URL, account, fields, info, webhook_path};
use futures::StreamExt;
use postit_agent_discord::{DiscordAgent, DiscordConfig};
use postit_agent_kit::testkit::{TestContext, responders};
use postit_core::{
    Agent, AgentError, ByteStream, Credentials, DeliveryId, MediaAsset, MediaAssetId,
    MediaAssetState, MediaError, MediaItem, MediaKind, MediaStore, PostKind, PublishMode,
    PublishOutcome, PublishProgress, PublishReceipt, PublishRequest, ReconcileRequest, RetryClass,
    UserId, Variant, ViolationCode,
};
use serde_json::{Value, json};
use url::Url;
use uuid::Uuid;
use wiremock::matchers::{method, path};
use wiremock::{Mock, Request, ResponseTemplate};

struct Progress(AtomicBool);

#[async_trait]
impl PublishProgress for Progress {
    async fn save_container_ref(&self, _container_ref: &str) -> Result<(), AgentError> {
        Ok(())
    }

    fn cancel_requested(&self) -> bool {
        self.0.load(Ordering::SeqCst)
    }
}

fn progress() -> Progress {
    Progress(AtomicBool::new(false))
}

fn asset(kind: MediaKind, mime: &str, bytes: u64) -> MediaAsset {
    MediaAsset {
        id: MediaAssetId::from_uuid(Uuid::now_v7()),
        owner_id: UserId::from_uuid(Uuid::now_v7()),
        kind,
        mime: mime.to_owned(),
        bytes,
        width: Some(64),
        height: Some(64),
        duration_ms: None,
        sha256: None,
        state: MediaAssetState::Ready,
        derived_from: None,
        animated: false,
    }
}

fn variant(text: &str, items: &[(MediaAsset, Option<&str>)], options: Value) -> Variant {
    Variant {
        target: account(CHANNEL),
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

fn request<'a>(
    variant: &'a Variant,
    assets: &'a [MediaAsset],
    mode: PublishMode,
) -> PublishRequest<'a> {
    PublishRequest {
        variant,
        assets,
        mode,
        native_publish_at: None,
        container_ref: None,
        idempotency_key: DeliveryId::from_uuid(Uuid::nil()),
        formats: &[],
        earlier_attempt: None,
        known_posts: &[],
    }
}

fn message(id: &str) -> Value {
    json!({"id": id, "channel_id": CHANNEL})
}

async fn on_post(fx: &Fx, template: ResponseTemplate) {
    Mock::given(method("POST"))
        .and(path(webhook_path()))
        .respond_with(template)
        .mount(&fx.server)
        .await;
}

async fn publish(
    fx: &Fx,
    variant: &Variant,
    assets: &[MediaAsset],
) -> Result<PublishOutcome, AgentError> {
    fx.client()
        .publish(request(variant, assets, PublishMode::Live), &progress())
        .await
}

fn published(outcome: PublishOutcome) -> PublishReceipt {
    match outcome {
        PublishOutcome::Published(receipt) => receipt,
        other => panic!("{other:?}"),
    }
}

async fn posts(fx: &Fx) -> Vec<Request> {
    fx.server
        .received_requests()
        .await
        .unwrap()
        .into_iter()
        .filter(|r| r.method.as_str() == "POST")
        .collect()
}

fn body_json(request: &Request) -> Value {
    serde_json::from_slice(&request.body).unwrap_or(Value::Null)
}

#[tokio::test]
async fn text_post() {
    let fx = Fx::start().await;
    on_post(
        &fx,
        ResponseTemplate::new(200).set_body_json(message("555")),
    )
    .await;
    let receipt = published(
        publish(&fx, &variant("hello", &[], json!({})), &[])
            .await
            .unwrap(),
    );
    assert_eq!(receipt.remote_id.as_deref(), Some("555"));
    assert_eq!(
        receipt.remote_url.as_ref().map(Url::as_str),
        Some(format!("https://discord.com/channels/{GUILD}/{CHANNEL}/555").as_str())
    );

    let all = fx.server.received_requests().await.unwrap();
    assert_eq!(all.len(), 2);
    assert_eq!(all[0].method.as_str(), "GET");
    assert_eq!(all[1].method.as_str(), "POST");
    assert_eq!(all[1].url.query(), Some("wait=true"));
    let body = body_json(&all[1]);
    assert_eq!(body["content"], "hello");
    assert_eq!(body["allowed_mentions"], json!({"parse": []}));
    assert_eq!(body["flags"], 0);
    assert!(body.get("attachments").is_none());

    let no_guild = Fx::with_info(json!({
        "type": 1, "name": "General", "channel_id": CHANNEL, "guild_id": null
    }))
    .await;
    on_post(
        &no_guild,
        ResponseTemplate::new(200).set_body_json(message("556")),
    )
    .await;
    let receipt = published(
        publish(&no_guild, &variant("hello", &[], json!({})), &[])
            .await
            .unwrap(),
    );
    assert_eq!(receipt.remote_url, None);
}

fn position(body: &[u8], needle: &[u8]) -> usize {
    body.windows(needle.len())
        .position(|window| window == needle)
        .unwrap_or_else(|| panic!("missing {:?}", String::from_utf8_lossy(needle)))
}

#[tokio::test]
async fn files_are_streamed_in_order() {
    let fx = Fx::start().await;
    on_post(
        &fx,
        ResponseTemplate::new(200).set_body_json(message("777")),
    )
    .await;
    let first = asset(MediaKind::Image, "image/jpeg", 4);
    let second = asset(MediaKind::Image, "image/png", 3);
    let one = vec![1_u8; 4];
    let two = vec![2_u8; 3];
    fx.ctx
        .media_store
        .insert_owned(first.owner_id, first.id, Bytes::from(one.clone()));
    fx.ctx
        .media_store
        .insert_owned(second.owner_id, second.id, Bytes::from(two.clone()));
    let v = variant(
        "two pictures",
        &[(first.clone(), Some("one")), (second.clone(), None)],
        json!({}),
    );

    let receipt = published(
        publish(&fx, &v, &[first.clone(), second.clone()])
            .await
            .unwrap(),
    );
    assert_eq!(receipt.remote_id.as_deref(), Some("777"));

    let posted = posts(&fx).await;
    assert_eq!(posted.len(), 1);
    let content_type = posted[0]
        .headers
        .get("content-type")
        .unwrap()
        .to_str()
        .unwrap();
    assert!(
        content_type.starts_with("multipart/form-data; boundary="),
        "{content_type}"
    );
    let body = &posted[0].body;
    let p_payload = position(body, b"name=\"payload_json\"");
    let p_first = position(body, b"name=\"files[0]\"");
    let p_second = position(body, b"name=\"files[1]\"");
    assert!(
        p_payload < p_first && p_first < p_second,
        "fields out of order"
    );
    let p_one = position(body, &one);
    let p_two = position(body, &two);
    assert!(p_first < p_one && p_one < p_second && p_second < p_two);
    assert!(position(body, b"filename=\"file0.jpg\"") > p_first);
    assert!(position(body, b"filename=\"file1.png\"") > p_second);
    let text = String::from_utf8_lossy(body);
    assert!(text.contains("\"description\":\"one\""), "{text}");
    assert!(text.contains("\"filename\":\"file0.jpg\""), "{text}");
}

#[tokio::test]
async fn moved_webhook_posts_nothing() {
    let fx = Fx::with_info(info(Some("General"), "111")).await;
    on_post(&fx, ResponseTemplate::new(200).set_body_json(message("1"))).await;
    let err = publish(&fx, &variant("hello", &[], json!({})), &[])
        .await
        .unwrap_err();
    assert!(
        matches!(err, AgentError::AccountUnreachable { .. }),
        "{err:?}"
    );
    assert!(posts(&fx).await.is_empty());
}

#[tokio::test]
async fn webhook_of_another_type_posts_nothing() {
    let mut other = info(Some("General"), CHANNEL);
    other["type"] = json!(2);
    let fx = Fx::with_info(other).await;
    on_post(&fx, ResponseTemplate::new(200).set_body_json(message("1"))).await;
    let err = publish(&fx, &variant("hello", &[], json!({})), &[])
        .await
        .unwrap_err();
    assert!(
        matches!(err, AgentError::AccountUnreachable { .. }),
        "{err:?}"
    );
    assert!(posts(&fx).await.is_empty());
}

#[tokio::test]
async fn missing_file_posts_nothing() {
    let fx = Fx::start().await;
    on_post(&fx, ResponseTemplate::new(200).set_body_json(message("1"))).await;
    let missing = asset(MediaKind::Image, "image/png", 3);
    let v = variant("x", &[(missing.clone(), None)], json!({}));
    let err = publish(&fx, &v, &[missing]).await.unwrap_err();
    let AgentError::Validation(violations) = &err else {
        panic!("{err:?}")
    };
    assert_eq!(violations[0].code, ViolationCode::MediaMissing);
    assert_eq!(violations[0].path.as_deref(), Some("media[0]"));
    assert!(posts(&fx).await.is_empty());
}

#[tokio::test]
async fn dry_run_makes_no_call() {
    let fx = Fx::start().await;
    let v = variant("hello", &[], json!({}));
    let outcome = fx
        .client()
        .publish(request(&v, &[], PublishMode::DryRun), &progress())
        .await
        .unwrap();
    assert!(
        matches!(outcome, PublishOutcome::Simulated { .. }),
        "{outcome:?}"
    );
    assert!(fx.server.received_requests().await.unwrap().is_empty());
}

#[tokio::test]
async fn cancel_before_send_posts_nothing() {
    let fx = Fx::start().await;
    let v = variant("hello", &[], json!({}));
    let err = fx
        .client()
        .publish(
            request(&v, &[], PublishMode::Live),
            &Progress(AtomicBool::new(true)),
        )
        .await
        .unwrap_err();
    assert_eq!(err, AgentError::Canceled);
    assert!(fx.server.received_requests().await.unwrap().is_empty());
}

#[tokio::test]
async fn lost_answer_is_outcome_unknown() {
    let cases = [
        ("dropped", responders::dropped()),
        ("500", ResponseTemplate::new(500)),
        (
            "unparseable",
            ResponseTemplate::new(200).set_body_string("<html>"),
        ),
    ];
    for (label, template) in cases {
        let fx = Fx::start().await;
        on_post(&fx, template).await;
        let err = publish(&fx, &variant("hello", &[], json!({})), &[])
            .await
            .unwrap_err();
        assert_eq!(err.retry_class(), RetryClass::Ambiguous, "{label}: {err:?}");
        assert_eq!(posts(&fx).await.len(), 1, "{label}");
    }
}

#[tokio::test]
async fn refused_connection_stays_retryable() {
    let closed = {
        let listener = std::net::TcpListener::bind("127.0.0.1:0").unwrap();
        listener.local_addr().unwrap().port()
    };
    let agent = DiscordAgent::new(DiscordConfig {
        api_base: Url::parse(&format!("http://127.0.0.1:{closed}")).unwrap(),
        public_url: Url::parse("https://api.example.com/").unwrap(),
        upload_timeout: Duration::from_secs(5),
    });
    let ctx = TestContext::new().with_credentials(Credentials::Fields(fields(WEBHOOK_URL)));
    let client = agent.create_client(ctx.agent_context(Value::Null)).unwrap();
    let v = variant("hello", &[], json!({}));
    let err = client
        .publish(request(&v, &[], PublishMode::Live), &progress())
        .await
        .unwrap_err();
    assert_eq!(err.retry_class(), RetryClass::Retryable, "{err:?}");
}

#[tokio::test]
async fn reconcile_is_unsupported() {
    let fx = Fx::start().await;
    let v = variant("hello", &[], json!({}));
    let err = fx
        .client()
        .reconcile(ReconcileRequest {
            variant: &v,
            container_ref: None,
            attempted_at: Utc::now(),
            unknown_since: Utc::now(),
            idempotency_key: DeliveryId::from_uuid(Uuid::nil()),
            known_posts: &[],
        })
        .await
        .unwrap_err();
    assert!(matches!(err, AgentError::Unsupported { .. }), "{err:?}");
}

const SIZE: u64 = 20 * 1024 * 1024;
const PIECE: u64 = 64 * 1024;

struct Generated {
    size: u64,
    pulled: Arc<AtomicUsize>,
}

#[async_trait]
impl MediaStore for Generated {
    async fn open(&self, _asset: &MediaAsset) -> Result<ByteStream, MediaError> {
        let (size, pulled) = (self.size, Arc::clone(&self.pulled));
        Ok(futures::stream::unfold(0_u64, move |sent| {
            let pulled = Arc::clone(&pulled);
            async move {
                if sent >= size {
                    return None;
                }
                let n = PIECE.min(size - sent);
                pulled.fetch_add(1, Ordering::SeqCst);
                let piece = Bytes::from(vec![7_u8; usize::try_from(n).unwrap()]);
                Some((Ok(piece), sent + n))
            }
        })
        .boxed())
    }
}

struct Upload {
    ahead: u64,
    declared: u64,
    received: u64,
}

struct RawServer {
    pulled: Arc<AtomicUsize>,
}

impl RawServer {
    const FIRST_READ: u64 = 1024 * 1024;

    async fn settle(&self) -> u64 {
        let mut last = self.pulled.load(Ordering::SeqCst);
        let mut steady = 0;
        for _ in 0..200 {
            tokio::time::sleep(Duration::from_millis(50)).await;
            let now = self.pulled.load(Ordering::SeqCst);
            steady = if now == last { steady + 1 } else { 0 };
            last = now;
            if steady == 10 {
                break;
            }
        }
        last as u64 * PIECE
    }

    async fn serve(self, listener: tokio::net::TcpListener) -> Upload {
        use tokio::io::{AsyncReadExt, AsyncWriteExt};
        // The GET of the webhook comes first.
        let (mut get, _) = listener.accept().await.unwrap();
        let mut buf = vec![0_u8; 4096];
        let mut head = Vec::new();
        loop {
            let n = get.read(&mut buf).await.unwrap();
            assert!(n > 0, "GET closed early");
            head.extend_from_slice(&buf[..n]);
            if head.windows(4).any(|w| w == b"\r\n\r\n") {
                break;
            }
        }
        let body = info(Some("General"), CHANNEL).to_string();
        let response = format!(
            "HTTP/1.1 200 OK\r\ncontent-type: application/json\r\ncontent-length: {}\r\nconnection: close\r\n\r\n{body}",
            body.len()
        );
        get.write_all(response.as_bytes()).await.unwrap();
        get.shutdown().await.unwrap();

        // Then the multipart POST, read reluctantly.
        let (mut socket, _) = listener.accept().await.unwrap();
        let mut buffer = vec![0_u8; 64 * 1024];
        let mut head = Vec::new();
        let (body_start, declared) = loop {
            let n = socket.read(&mut buffer).await.unwrap();
            assert!(n > 0, "the connection closed in the headers");
            head.extend_from_slice(&buffer[..n]);
            if let Some(end) = head.windows(4).position(|w| w == b"\r\n\r\n") {
                let text = String::from_utf8_lossy(&head[..end]).to_lowercase();
                let declared = text
                    .lines()
                    .find_map(|line| line.strip_prefix("content-length:"))
                    .expect("a declared length")
                    .trim()
                    .parse::<u64>()
                    .unwrap();
                break ((head.len() - end - 4) as u64, declared);
            }
        };
        let mut received = body_start;
        while received < Self::FIRST_READ {
            received += socket.read(&mut buffer).await.unwrap() as u64;
        }
        let ahead = self.settle().await.saturating_sub(received);
        while received < declared {
            let n = socket.read(&mut buffer).await.unwrap();
            assert!(n > 0, "the upload stopped at {received} of {declared}");
            received += n as u64;
        }
        let body = message("999").to_string();
        let response = format!(
            "HTTP/1.1 200 OK\r\ncontent-type: application/json\r\ncontent-length: {}\r\nconnection: close\r\n\r\n{body}",
            body.len()
        );
        socket.write_all(response.as_bytes()).await.unwrap();
        socket.shutdown().await.unwrap();
        Upload {
            ahead,
            declared,
            received,
        }
    }
}

#[tokio::test]
async fn upload_stays_streamed() {
    let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
    let address = listener.local_addr().unwrap();
    let pulled = Arc::new(AtomicUsize::new(0));
    let server = tokio::spawn(
        RawServer {
            pulled: Arc::clone(&pulled),
        }
        .serve(listener),
    );
    let test = TestContext::new().with_credentials(Credentials::Fields(fields(WEBHOOK_URL)));
    let mut ctx = test.agent_context(Value::Null);
    ctx.media_store = Arc::new(Generated {
        size: SIZE,
        pulled: Arc::clone(&pulled),
    });
    let agent = DiscordAgent::new(DiscordConfig {
        api_base: Url::parse(&format!("http://{address}")).unwrap(),
        public_url: Url::parse("https://api.example.com/").unwrap(),
        upload_timeout: Duration::from_secs(30),
    });
    let client = agent.create_client(ctx).unwrap();
    let a = asset(MediaKind::Image, "image/png", SIZE);
    let v = variant("", &[(a.clone(), None)], json!({}));
    let receipt = match client
        .publish(request(&v, &[a], PublishMode::Live), &progress())
        .await
        .unwrap()
    {
        PublishOutcome::Published(receipt) => receipt,
        other => panic!("{other:?}"),
    };
    assert_eq!(receipt.remote_id.as_deref(), Some("999"));
    let upload = server.await.unwrap();
    assert!(
        upload.ahead < SIZE / 2,
        "{} bytes pulled past what the server read",
        upload.ahead
    );
    assert_eq!(upload.received, upload.declared);
    assert!(upload.declared > SIZE);
    assert_eq!(pulled.load(Ordering::SeqCst) as u64, SIZE / PIECE);
}
