//! A wiremock Slack webhook and the contexts to run the agent against it.
#![allow(dead_code, clippy::unwrap_used, clippy::expect_used)]

use std::collections::BTreeMap;

use postit_agent_kit::testkit::TestContext;
use postit_agent_slack::{SlackAgent, SlackConfig};
use postit_core::{AccountId, AccountRef, Agent as _, CredentialFields, Credentials, PlatformId};
use secrecy::SecretString;
use serde_json::{Map, Value};
use url::Url;
use uuid::Uuid;
use wiremock::matchers::{method, path};
use wiremock::{Mock, MockServer, ResponseTemplate};

pub const WORKSPACE: &str = "T12345678";
pub const HOOK: &str = "B12345678";
pub const TOKEN: &str = "abcdefghijklmnopqrstuvwx";
pub const WEBHOOK_URL: &str =
    "https://hooks.slack.com/services/T12345678/B12345678/abcdefghijklmnopqrstuvwx";

pub fn fields(url: &str, channel: &str) -> CredentialFields {
    let mut plain = Map::new();
    plain.insert("channel".to_owned(), serde_json::json!(channel));
    let secret = BTreeMap::from([("webhook_url".to_owned(), SecretString::from(url.to_owned()))]);
    CredentialFields::from_parts(plain, secret)
}

pub fn account(remote_id: &str) -> AccountRef {
    AccountRef {
        platform: PlatformId::new("slack").unwrap(),
        account: AccountId::from_uuid(Uuid::now_v7()),
        remote_id: remote_id.to_owned(),
    }
}

pub fn webhook_path() -> String {
    format!("/services/{WORKSPACE}/{HOOK}/{TOKEN}")
}

pub struct Fx {
    pub server: MockServer,
    pub ctx: TestContext,
    pub agent: SlackAgent,
}

impl Fx {
    pub async fn start(template: ResponseTemplate) -> Self {
        let server = MockServer::start().await;
        Mock::given(method("POST"))
            .and(path(webhook_path()))
            .respond_with(template)
            .mount(&server)
            .await;
        Self::over(server, WEBHOOK_URL, "general")
    }

    pub fn over(server: MockServer, url: &str, channel: &str) -> Self {
        let ctx = TestContext::new().with_credentials(Credentials::Fields(fields(url, channel)));
        let agent = SlackAgent::new(SlackConfig {
            api_base: Url::parse(&format!("{}/services/", server.uri())).unwrap(),
        });
        Self { server, ctx, agent }
    }

    pub async fn verify(
        &self,
        fields: &CredentialFields,
    ) -> Result<postit_core::Discovered, postit_core::AgentError> {
        self.agent
            .verify_credentials(&self.ctx.check_context(Value::Null), fields)
            .await
    }

    pub fn client(&self) -> Box<dyn postit_core::AgentClient> {
        self.agent
            .create_client(self.ctx.agent_context(Value::Null))
            .unwrap()
    }
}

pub fn rejected() -> ResponseTemplate {
    ResponseTemplate::new(400).set_body_string("no_text")
}
