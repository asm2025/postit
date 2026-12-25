//! Connecting a Slack webhook: the empty-message check, bad URLs, and account info.
#![allow(clippy::unwrap_used, clippy::expect_used, clippy::panic)]

mod common;

use common::{Fx, WEBHOOK_URL, account, fields, rejected, webhook_path};
use postit_core::{AccountStatus, AgentError};
use serde_json::json;
use wiremock::ResponseTemplate;

fn field_of(err: AgentError) -> Option<String> {
    match err {
        AgentError::InvalidCredentials { field } => field,
        other => panic!("unexpected error: {other:?}"),
    }
}

#[tokio::test]
async fn connecting_posts_an_empty_message() {
    for body in ["no_text", "invalid_payload", "  no_text\n"] {
        let fx = Fx::start(ResponseTemplate::new(400).set_body_string(body)).await;
        let found = fx.verify(&fields(WEBHOOK_URL, "#General")).await.unwrap();
        assert_eq!(found.accounts.len(), 1);
        let found = &found.accounts[0];
        assert_eq!(found.remote_id, "T12345678/general");
        assert_eq!(found.display_name, "#general");
        assert_eq!(found.handle, None);
        assert_eq!(found.avatar_url, None);

        let requests = fx.server.received_requests().await.unwrap();
        assert_eq!(requests.len(), 1, "{body}");
        assert_eq!(requests[0].method.as_str(), "POST");
        assert_eq!(requests[0].url.path(), webhook_path());
        assert_eq!(String::from_utf8_lossy(&requests[0].body), "{}", "{body}");
    }
}

#[tokio::test]
async fn pasted_url_forms_connect() {
    for url in [
        format!("  {WEBHOOK_URL}  "),
        format!("{WEBHOOK_URL}/"),
        WEBHOOK_URL.replace("hooks.slack.com", "HOOKS.SLACK.COM"),
        format!("{WEBHOOK_URL}?x=1"),
    ] {
        let fx = Fx::start(rejected()).await;
        let found = fx.verify(&fields(&url, " general ")).await.unwrap();
        assert_eq!(found.accounts[0].display_name, "#general", "{url}");
        assert_eq!(
            fx.server.received_requests().await.unwrap().len(),
            1,
            "{url}"
        );
    }
}

#[tokio::test]
async fn dead_webhooks_name_the_field() {
    for body in [
        "no_service",
        "no_active_hooks",
        "invalid_token",
        "no_service_id",
        "no_team",
        "team_disabled",
    ] {
        let fx = Fx::start(ResponseTemplate::new(404).set_body_string(body)).await;
        let err = fx
            .verify(&fields(WEBHOOK_URL, "general"))
            .await
            .err()
            .unwrap_or_else(|| panic!("{body} connected"));
        assert_eq!(field_of(err).as_deref(), Some("webhook_url"), "{body}");
    }
}

#[tokio::test]
async fn an_ok_answer_is_refused() {
    let fx = Fx::start(ResponseTemplate::new(200).set_body_string("ok")).await;
    let err = fx
        .verify(&fields(WEBHOOK_URL, "general"))
        .await
        .err()
        .unwrap();
    assert!(
        matches!(
            err,
            AgentError::Remote {
                status: Some(200),
                ..
            }
        ),
        "{err:?}"
    );
}

#[tokio::test]
async fn account_info_is_active_and_recognizes_dead_or_archived_webhooks() {
    let fx = Fx::start(rejected()).await;
    let info = fx
        .client()
        .account_info(&account("T12345678/general"))
        .await
        .unwrap();
    assert_eq!(info.status, AccountStatus::Active);
    assert_eq!(info.remote_id, "T12345678/general");
    assert_eq!(info.display_name, "#general");
    assert_eq!(info.avatar_url, None);

    let dead = Fx::start(ResponseTemplate::new(404).set_body_string("no_service")).await;
    let err = dead
        .client()
        .account_info(&account("T12345678/general"))
        .await
        .err()
        .unwrap();
    assert!(matches!(err, AgentError::Authentication { .. }), "{err:?}");

    let archived =
        Fx::start(ResponseTemplate::new(404).set_body_string("channel_is_archived")).await;
    let err = archived
        .client()
        .account_info(&account("T12345678/general"))
        .await
        .err()
        .unwrap();
    assert!(
        matches!(err, AgentError::AccountUnreachable { .. }),
        "{err:?}"
    );
}

// Keep unused import lint quiet if helpers change.
#[allow(dead_code)]
fn _sample() -> serde_json::Value {
    json!({})
}
