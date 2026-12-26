//! Publishing, retry, and resolve leak neither a credential nor the post text: not in a response,
//! not in a problem's detail, not in a log line. A mock platform fails the publishes in the
//! ways that carry platform text in a real agent. The one place the text may appear is a job's
//! `text_head`, the post's first line shown to callers who can already read the whole post; it
//! is checked to be exactly that and then left out. Its own test binary: tracing's callsite
//! cache is process-wide, so a log-capturing test cannot share a binary with others.
#![allow(clippy::unwrap_used)]

mod common;

use axum::http::Method;
use common::{Who, etag, world};
use postit_core::{AgentError, Capability, Message, Violation, ViolationCode};
use postit_http::testkit::leak::{LogCapture, assert_no_leak};
use serde_json::{Value, json};
use sqlx::PgPool;
use uuid::Uuid;

const TEXT: &str = "POST-TEXT-MARKER-4471 fresh loaves";
/// The credential `common::connect` stores for every account.
const TOKEN: &str = "s3cret-token-value";

/// `body` without its `text_head` fields, each checked to be the post's first line.
fn without_text_head(body: &[u8]) -> String {
    fn strip(value: &mut Value) {
        match value {
            Value::Object(map) => {
                if let Some(head) = map.remove("text_head") {
                    assert_eq!(head, json!(TEXT), "a job shows the post's first line");
                }
                map.values_mut().for_each(strip);
            }
            Value::Array(items) => items.iter_mut().for_each(strip),
            _ => {}
        }
    }
    match serde_json::from_slice::<Value>(body) {
        Ok(mut value) => {
            strip(&mut value);
            value.to_string()
        }
        Err(_) => String::from_utf8_lossy(body).into(),
    }
}

#[sqlx::test(migrations = "../data/migrations")]
async fn publish_retry_and_resolve_leak_nothing(pool: PgPool) {
    let (logs, _guard) = LogCapture::install();
    let w = world(pool).await;
    let mut outputs: Vec<(String, String)> = Vec::new();

    // A post whose platform refuses it for good, published, read, retried.
    let (failing, tag) = w.post_to(TEXT, &[w.a]).await;
    let put = w
        .call_with(
            Who::Owner,
            Method::PUT,
            &format!("/api/v1/posts/{failing}/overrides/{}", w.a),
            Some(json!({"patch": {}, "options": {"outcome": "permanent_failure"}})),
            &[("if-match", &tag)],
        )
        .await;
    let published = w
        .call_with(
            Who::Owner,
            Method::POST,
            &format!("/api/v1/posts/{failing}/publish"),
            Some(json!({"targets": [w.a.to_string()], "confirm": true})),
            &[("if-match", &etag(&put))],
        )
        .await;
    assert_eq!(published.status, 201, "{:?}", published.body);
    outputs.push(("publish".into(), without_text_head(&published.bytes)));
    w.app.drain_publishing().await;
    let job_id = published.body["id"].as_str().unwrap().to_owned();
    let job = w
        .call(
            Who::Owner,
            Method::GET,
            &format!("/api/v1/publish-jobs/{job_id}"),
            None,
        )
        .await;
    outputs.push(("job".into(), without_text_head(&job.bytes)));
    let delivery = job.body["deliveries"][0]["id"].as_str().unwrap().to_owned();
    assert_eq!(
        job.body["deliveries"][0]["state"], "failed",
        "{:?}",
        job.body
    );
    let read = w
        .call(
            Who::Owner,
            Method::GET,
            &format!("/api/v1/deliveries/{delivery}"),
            None,
        )
        .await;
    outputs.push(("delivery".into(), without_text_head(&read.bytes)));
    let retry = w
        .call(
            Who::Owner,
            Method::POST,
            &format!("/api/v1/deliveries/{delivery}/retry"),
            Some(json!({"confirm": true})),
        )
        .await;
    outputs.push(("retry".into(), without_text_head(&retry.bytes)));
    w.app.drain_publishing().await;
    let refused = w
        .call(
            Who::Owner,
            Method::POST,
            &format!("/api/v1/deliveries/{delivery}/resolve"),
            Some(json!({"outcome": "published"})),
        )
        .await;
    outputs.push(("refused resolve".into(), without_text_head(&refused.bytes)));

    // A post whose outcome nobody can verify, settled by hand.
    let (unknown, tag) = w.post_to(TEXT, &[w.b]).await;
    let put = w
        .call_with(
            Who::Owner,
            Method::PUT,
            &format!("/api/v1/posts/{unknown}/overrides/{}", w.b),
            Some(json!({"patch": {}, "options": {
                "outcome": "outcome_unknown_lost", "reconcile": "unsupported"
            }})),
            &[("if-match", &tag)],
        )
        .await;
    let second = w
        .call_with(
            Who::Owner,
            Method::POST,
            &format!("/api/v1/posts/{unknown}/publish"),
            Some(json!({"targets": [w.b.to_string()], "confirm": true})),
            &[("if-match", &etag(&put))],
        )
        .await;
    w.app.drain_publishing().await;
    let job = w
        .call(
            Who::Owner,
            Method::GET,
            &format!(
                "/api/v1/publish-jobs/{}",
                second.body["id"].as_str().unwrap()
            ),
            None,
        )
        .await;
    let unresolved = job.body["deliveries"][0]["id"].as_str().unwrap().to_owned();
    let no_ack = w
        .call(
            Who::Owner,
            Method::POST,
            &format!("/api/v1/deliveries/{unresolved}/retry"),
            Some(json!({"confirm": true})),
        )
        .await;
    outputs.push((
        "retry without acknowledgment".into(),
        without_text_head(&no_ack.bytes),
    ));
    let resolved = w
        .call(
            Who::Owner,
            Method::POST,
            &format!("/api/v1/deliveries/{unresolved}/resolve"),
            Some(json!({"outcome": "failed"})),
        )
        .await;
    assert_eq!(resolved.status, 200, "{:?}", resolved.body);
    outputs.push(("resolve".into(), without_text_head(&resolved.bytes)));
    let list = w
        .call(Who::Owner, Method::GET, "/api/v1/publish-jobs", None)
        .await;
    outputs.push(("jobs".into(), without_text_head(&list.bytes)));
    assert!(
        list.body["data"]
            .as_array()
            .unwrap()
            .iter()
            .all(|job| job["text_head"] == TEXT),
        "{:?}",
        list.body
    );
    assert!(!logs.text().is_empty(), "the capture saw the run");
    outputs.push(("logs".into(), logs.text()));

    let refs: Vec<(&str, &str)> = outputs
        .iter()
        .map(|(label, text)| (label.as_str(), text.as_str()))
        .collect();
    assert_no_leak(&[TOKEN, "POST-TEXT-MARKER-4471"], &refs);
}

const PLANTED: &str = "PLANTED-7f3a";

/// Every agent error with `PLANTED` in each field that can hold the platform's words.
fn planted_errors() -> Vec<AgentError> {
    let reason = || Some(Message::new_static("mock.reason", "A fixed reason."));
    vec![
        AgentError::Authentication {
            message: PLANTED.to_owned(),
            reason: None,
        },
        AgentError::Authentication {
            message: PLANTED.to_owned(),
            reason: reason(),
        },
        AgentError::AccountUnreachable {
            message: PLANTED.to_owned(),
            reason: None,
        },
        AgentError::AccountUnreachable {
            message: PLANTED.to_owned(),
            reason: reason(),
        },
        AgentError::Authorization {
            missing_scopes: vec!["read".to_owned()],
        },
        AgentError::InvalidCredentials {
            field: Some("token".to_owned()),
            reason: None,
        },
        AgentError::InvalidCredentials {
            field: Some("token".to_owned()),
            reason: reason(),
        },
        AgentError::Validation(vec![Violation::new(ViolationCode::TextRequired)]),
        AgentError::RateLimited { retry_after: None },
        AgentError::Quota {
            bucket: "posts".to_owned(),
            resets_at: None,
        },
        AgentError::Transport {
            message: PLANTED.to_owned(),
        },
        AgentError::Unsupported {
            capability: Capability::Commenter,
        },
        AgentError::Remote {
            status: Some(400),
            code: Some(PLANTED.to_owned()),
            message: PLANTED.to_owned(),
        },
        AgentError::OutcomeUnknown {
            message: PLANTED.to_owned(),
        },
        AgentError::Canceled,
    ]
}

#[sqlx::test(migrations = "../data/migrations")]
async fn platform_text_reaches_nobody(pool: PgPool) {
    let w = world(pool.clone()).await;
    let (failing, tag) = w.post_to("hello", &[w.a]).await;
    let put = w
        .call_with(
            Who::Owner,
            Method::PUT,
            &format!("/api/v1/posts/{failing}/overrides/{}", w.a),
            Some(json!({"patch": {}, "options": {"outcome": "permanent_failure"}})),
            &[("if-match", &tag)],
        )
        .await;
    let published = w
        .call_with(
            Who::Owner,
            Method::POST,
            &format!("/api/v1/posts/{failing}/publish"),
            Some(json!({"targets": [w.a.to_string()], "confirm": true})),
            &[("if-match", &etag(&put))],
        )
        .await;
    assert_eq!(published.status, 201, "{:?}", published.body);
    w.app.drain_publishing().await;
    let job = w
        .call(
            Who::Owner,
            Method::GET,
            &format!(
                "/api/v1/publish-jobs/{}",
                published.body["id"].as_str().unwrap()
            ),
            None,
        )
        .await;
    assert_eq!(
        job.body["deliveries"][0]["state"], "failed",
        "{:?}",
        job.body
    );
    let delivery = job.body["deliveries"][0]["id"].as_str().unwrap().to_owned();

    for error in planted_errors() {
        let stored = postit_publishing::outcome::last_error(&error);
        assert!(!stored.to_string().contains(PLANTED), "{error:?}");
        sqlx::query("UPDATE deliveries SET last_error = $2 WHERE id = $1")
            .bind(Uuid::parse_str(&delivery).unwrap())
            .bind(stored)
            .execute(&pool)
            .await
            .unwrap();

        let read = w
            .call(
                Who::Owner,
                Method::GET,
                &format!("/api/v1/deliveries/{delivery}"),
                None,
            )
            .await;
        let text = format!(
            "{:?} {}",
            read.headers,
            String::from_utf8_lossy(&read.bytes)
        );
        assert!(
            !text.contains(PLANTED),
            "delivery answer: {error:?} -> {text}"
        );
        if let Some(reason) = error.reason() {
            assert_eq!(
                read.body["last_error"]["message"],
                json!({"key": reason.key.as_ref(), "en": reason.en.as_ref()})
            );
        } else {
            assert!(
                read.body["last_error"].get("message").is_none(),
                "no message key without a reason: {}",
                read.body
            );
        }
    }
}
