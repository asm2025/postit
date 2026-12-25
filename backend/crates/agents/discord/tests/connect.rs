//! Connecting a Discord webhook: reading it without posting, and what a bad one answers.
#![allow(clippy::unwrap_used, clippy::expect_used, clippy::panic)]

mod common;

use common::{
    CHANNEL, Fx, ID, PUBLIC_URL, TOKEN, WEBHOOK_URL, account, fields, info, webhook_path,
};
use postit_core::{AccountStatus, AgentError};
use serde_json::json;
use wiremock::ResponseTemplate;
use wiremock::matchers::{method, path};
use wiremock::{Mock, MockServer};

#[tokio::test]
async fn connecting_reads_the_webhook_and_posts_nothing() {
    let fx = Fx::start().await;
    let found = fx.verify(&fields(WEBHOOK_URL)).await.unwrap();
    assert_eq!(found.accounts.len(), 1);
    let found = &found.accounts[0];
    assert_eq!(found.remote_id, CHANNEL);
    assert_eq!(found.display_name, "General");
    assert_eq!(found.handle, None);
    assert_eq!(found.avatar_url, None);

    let requests = fx.server.received_requests().await.unwrap();
    assert_eq!(requests.len(), 1);
    assert_eq!(requests[0].method.as_str(), "GET");
    assert_eq!(requests[0].url.path(), webhook_path());

    let fx = Fx::with_info(info(None, CHANNEL)).await;
    let found = fx.verify(&fields(WEBHOOK_URL)).await.unwrap();
    assert_eq!(found.accounts[0].display_name, "Discord");
}

fn field_of(err: AgentError) -> Option<String> {
    match err {
        AgentError::InvalidCredentials { field } => field,
        other => panic!("unexpected error: {other:?}"),
    }
}

#[tokio::test]
async fn other_webhook_types_are_refused() {
    let fx = Fx::with_info(json!({
        "type": 2,
        "name": "Application",
        "channel_id": CHANNEL,
        "guild_id": null,
    }))
    .await;
    let err = fx.verify(&fields(WEBHOOK_URL)).await.err().unwrap();
    assert_eq!(field_of(err).as_deref(), Some("webhook_url"));
}

#[tokio::test]
async fn unknown_webhook_names_the_field() {
    for (status, body) in [
        (401, json!({"message": "401: Unauthorized", "code": 0})),
        (404, json!({"message": "Unknown Webhook", "code": 10015})),
    ] {
        let fx = Fx::with_response(ResponseTemplate::new(status).set_body_json(body)).await;
        let err = fx.verify(&fields(WEBHOOK_URL)).await.err().unwrap();
        assert_eq!(field_of(err).as_deref(), Some("webhook_url"), "{status}");
    }
}

#[tokio::test]
async fn the_pasted_host_is_never_called() {
    for host in ["ptb.discord.com", "canary.discord.com"] {
        let fx = Fx::start().await;
        let url = format!("https://{host}/api/webhooks/{ID}/{TOKEN}");
        let found = fx.verify(&fields(&url)).await.unwrap();
        assert_eq!(found.accounts[0].remote_id, CHANNEL);
        let requests = fx.server.received_requests().await.unwrap();
        assert_eq!(requests.len(), 1, "{host}");
        assert_eq!(requests[0].url.path(), webhook_path(), "{host}");
    }
}

#[tokio::test]
async fn requests_name_the_client() {
    let fx = Fx::start().await;
    fx.verify(&fields(WEBHOOK_URL)).await.unwrap();
    let requests = fx.server.received_requests().await.unwrap();
    let agent = requests[0]
        .headers
        .get("user-agent")
        .unwrap()
        .to_str()
        .unwrap();
    assert_eq!(
        agent,
        format!("DiscordBot ({PUBLIC_URL}, {})", env!("CARGO_PKG_VERSION"))
    );
}

#[tokio::test]
async fn account_info_is_active_and_checks_the_channel() {
    let fx = Fx::start().await;
    let info = fx.client().account_info(&account(CHANNEL)).await.unwrap();
    assert_eq!(info.status, AccountStatus::Active);
    assert_eq!(info.remote_id, CHANNEL);
    assert_eq!(info.display_name, "General");
    assert_eq!(info.avatar_url, None);

    let refused = Fx::with_response(ResponseTemplate::new(401)).await;
    let err = refused
        .client()
        .account_info(&account(CHANNEL))
        .await
        .err()
        .unwrap();
    assert!(matches!(err, AgentError::Authentication { .. }), "{err:?}");

    let moved = Fx::with_info(info_json("999")).await;
    let err = moved
        .client()
        .account_info(&account(CHANNEL))
        .await
        .err()
        .unwrap();
    assert!(
        matches!(err, AgentError::AccountUnreachable { .. }),
        "{err:?}"
    );
}

fn info_json(channel: &str) -> serde_json::Value {
    info(Some("General"), channel)
}

// Keeps these matchers used when only some tests compile in isolation.
#[allow(dead_code)]
async fn _unused(server: &MockServer) {
    Mock::given(method("POST"))
        .and(path(webhook_path()))
        .respond_with(ResponseTemplate::new(200))
        .mount(server)
        .await;
}
