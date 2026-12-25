//! A wiremock Discord API and the contexts to run the agent against it.
#![allow(dead_code, clippy::unwrap_used, clippy::expect_used)]

use std::collections::BTreeMap;
use std::time::Duration;

use postit_agent_discord::{DiscordAgent, DiscordConfig};
use postit_agent_kit::testkit::TestContext;
use postit_core::{AccountId, AccountRef, Agent as _, CredentialFields, Credentials, PlatformId};
use secrecy::SecretString;
use serde_json::{Map, Value, json};
use url::Url;
use uuid::Uuid;
use wiremock::matchers::{method, path};
use wiremock::{Mock, MockServer, ResponseTemplate};

pub const ID: &str = "123456789012345678";
pub const TOKEN: &str = "abcdefABCDEF_-1234567890abcdef";
pub const WEBHOOK_URL: &str =
    "https://discord.com/api/webhooks/123456789012345678/abcdefABCDEF_-1234567890abcdef";
pub const CHANNEL: &str = "987654321098765432";
pub const GUILD: &str = "111111111111111111";
pub const PUBLIC_URL: &str = "https://api.example.com/";

pub fn fields(url: &str) -> CredentialFields {
    let secret = BTreeMap::from([("webhook_url".to_owned(), SecretString::from(url.to_owned()))]);
    CredentialFields::from_parts(Map::new(), secret)
}

pub fn account(remote_id: &str) -> AccountRef {
    AccountRef {
        platform: PlatformId::new("discord").unwrap(),
        account: AccountId::from_uuid(Uuid::now_v7()),
        remote_id: remote_id.to_owned(),
    }
}

pub fn webhook_path() -> String {
    format!("/webhooks/{ID}/{TOKEN}")
}

pub fn info(name: Option<&str>, channel_id: &str) -> Value {
    json!({
        "type": 1,
        "name": name,
        "channel_id": channel_id,
        "guild_id": GUILD,
    })
}

pub struct Fx {
    pub server: MockServer,
    pub ctx: TestContext,
    pub agent: DiscordAgent,
}

impl Fx {
    pub async fn start() -> Self {
        Self::with_info(info(Some("General"), CHANNEL)).await
    }

    pub async fn with_info(info: Value) -> Self {
        Self::with_response(ResponseTemplate::new(200).set_body_json(info)).await
    }

    pub async fn with_response(template: ResponseTemplate) -> Self {
        let server = MockServer::start().await;
        Mock::given(method("GET"))
            .and(path(webhook_path()))
            .respond_with(template)
            .mount(&server)
            .await;
        Self::over(server, WEBHOOK_URL)
    }

    pub fn over(server: MockServer, url: &str) -> Self {
        let ctx = TestContext::new().with_credentials(Credentials::Fields(fields(url)));
        let agent = DiscordAgent::new(DiscordConfig {
            api_base: Url::parse(&server.uri()).unwrap(),
            public_url: Url::parse(PUBLIC_URL).unwrap(),
            upload_timeout: Duration::from_secs(30),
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
