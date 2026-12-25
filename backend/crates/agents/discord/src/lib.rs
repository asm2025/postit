//! `postit-agent-discord`: the Discord agent (platform ID `discord`). It posts text, images,
//! video, and carousels to a channel through one incoming webhook URL.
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
use std::time::Duration;

use async_trait::async_trait;
use postit_agent_kit::standard;
use postit_core::{
    Agent, AgentClient, AgentContext, AgentDescriptor, AgentError, CredentialCheckContext,
    CredentialFields, Discovered,
};
use url::Url;

use crate::api::Api;
use crate::client::discovered_account;

pub use client::DiscordClient;
pub use descriptor::DISCORD;

/// The agent's settings. A credentials agent has no deployment configuration, so the server
/// builds this from the settings with [`DiscordConfig::new`] and tests override the base URL.
#[derive(Debug, Clone)]
pub struct DiscordConfig {
    /// The Discord API's address.
    pub api_base: Url,
    /// The server's public URL, named in the `DiscordBot` user agent.
    pub public_url: Url,
    /// How long one upload may take.
    pub upload_timeout: Duration,
}

impl DiscordConfig {
    /// The configuration for a deployment whose public URL is `public_url`.
    #[must_use]
    pub fn new(public_url: Url) -> Self {
        Self {
            api_base: Url::parse("https://discord.com/api/v10/")
                .unwrap_or_else(|e| unreachable!("a fixed URL parses: {e}")),
            public_url,
            upload_timeout: Duration::from_mins(10),
        }
    }
}

/// What the agent and its clients share.
pub(crate) struct Shared {
    pub(crate) descriptor: AgentDescriptor,
    pub(crate) config: DiscordConfig,
}

/// The Discord agent.
pub struct DiscordAgent {
    shared: Arc<Shared>,
}

impl DiscordAgent {
    /// The agent with `config`.
    #[must_use]
    pub fn new(config: DiscordConfig) -> Self {
        Self {
            shared: Arc::new(Shared {
                descriptor: descriptor::descriptor(),
                config,
            }),
        }
    }
}

#[async_trait]
impl Agent for DiscordAgent {
    fn descriptor(&self) -> &AgentDescriptor {
        &self.shared.descriptor
    }

    fn create_client(&self, ctx: AgentContext) -> Result<Box<dyn AgentClient>, AgentError> {
        Ok(Box::new(DiscordClient {
            shared: Arc::clone(&self.shared),
            ctx,
        }))
    }

    /// Reads the webhook and its channel. Nothing is posted.
    async fn verify_credentials(
        &self,
        ctx: &CredentialCheckContext,
        fields: &CredentialFields,
    ) -> Result<Discovered, AgentError> {
        let webhook = credentials::parse(fields)?;
        let http = standard(&ctx.http)?;
        let api = Api::new(http, &self.shared.config, &webhook, Arc::clone(&ctx.clock));
        let info = api.get_webhook().await.map_err(|err| match err {
            AgentError::Authentication { .. } => credentials::invalid("webhook_url"),
            other => other,
        })?;
        if info.kind != 1 {
            return Err(credentials::invalid("webhook_url"));
        }
        Ok(Discovered {
            accounts: vec![discovered_account(&info)],
        })
    }
}
