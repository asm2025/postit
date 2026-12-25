//! `postit-agent-slack`: the Slack agent (platform ID `slack`). It posts text, images, and
//! carousels to a channel through one incoming webhook URL and a channel name the user types.
//!
//! The webhook URL is the credential: the `api` module owns every call and every error
//! mapping, and sends only through `postit_http::send_with_retry` with
//! `Sensitivity::Opaque`. Of the postit crates, the agent may depend on `postit-core`,
//! `postit-http`, and `postit-agent-kit` only.

mod api;
mod client;
mod compose;
pub mod credentials;
pub mod descriptor;

use std::sync::Arc;

use async_trait::async_trait;
use postit_agent_kit::standard;
use postit_core::{
    Agent, AgentClient, AgentContext, AgentDescriptor, AgentError, CredentialCheckContext,
    CredentialFields, Discovered,
};
use url::Url;

use crate::api::Api;
use crate::client::discovered_account;

pub use client::SlackClient;
pub use descriptor::SLACK;

/// The agent's settings. A credentials agent has no deployment configuration, so the server
/// builds this from [`Default`] and tests override the base URL.
#[derive(Debug, Clone)]
pub struct SlackConfig {
    /// The Slack webhook API's base address.
    pub api_base: Url,
}

impl Default for SlackConfig {
    fn default() -> Self {
        Self {
            api_base: Url::parse("https://hooks.slack.com/services/")
                .unwrap_or_else(|e| unreachable!("a fixed URL parses: {e}")),
        }
    }
}

/// What the agent and its clients share.
pub(crate) struct Shared {
    pub(crate) descriptor: AgentDescriptor,
    pub(crate) config: SlackConfig,
}

/// The Slack agent.
pub struct SlackAgent {
    shared: Arc<Shared>,
}

impl SlackAgent {
    /// The agent with `config`.
    #[must_use]
    pub fn new(config: SlackConfig) -> Self {
        Self {
            shared: Arc::new(Shared {
                descriptor: descriptor::descriptor(),
                config,
            }),
        }
    }
}

#[async_trait]
impl Agent for SlackAgent {
    fn descriptor(&self) -> &AgentDescriptor {
        &self.shared.descriptor
    }

    fn create_client(&self, ctx: AgentContext) -> Result<Box<dyn AgentClient>, AgentError> {
        Ok(Box::new(SlackClient {
            shared: Arc::clone(&self.shared),
            ctx,
        }))
    }

    /// Checks the webhook by posting an empty message. Nothing is posted.
    async fn verify_credentials(
        &self,
        ctx: &CredentialCheckContext,
        fields: &CredentialFields,
    ) -> Result<Discovered, AgentError> {
        let webhook = credentials::parse(fields)?;
        let http = standard(&ctx.http)?;
        let api = Api::new(http, &self.shared.config, &webhook, Arc::clone(&ctx.clock));
        api.check().await.map_err(|err| match err {
            AgentError::Authentication { .. } => credentials::invalid("webhook_url"),
            other => other,
        })?;
        Ok(Discovered {
            accounts: vec![discovered_account(&webhook)],
        })
    }
}
