//! The per-grant client.

use std::sync::Arc;

use async_trait::async_trait;
use postit_agent_kit::standard;
use postit_core::{
    AccountInfo, AccountRef, AccountStatus, AgentClient, AgentContext, AgentError, Capability,
    Credentials, Discovered, DiscoveredAccount, MediaAsset, OptionsSchema, PublishOutcome,
    PublishProgress, PublishReceipt, PublishRequest, ReconcileOutcome, ReconcileRequest, Variant,
    Violation,
};

use crate::Shared;
use crate::api::{Api, WebhookInfo};
use crate::credentials::{self, Webhook};

/// A Discord client bound to one grant.
pub struct DiscordClient {
    pub(crate) shared: Arc<Shared>,
    pub(crate) ctx: AgentContext,
}

/// A message keyed `discord.<key>`.
pub(crate) fn message(key: &str, en: &'static str) -> postit_core::Message {
    postit_agent_kit::message(&crate::descriptor::platform_id(), key, en)
}

/// The account a webhook reaches: its channel ID, named after the webhook or "Discord".
pub(crate) fn discovered_account(info: &WebhookInfo) -> DiscoveredAccount {
    DiscoveredAccount {
        remote_id: info.channel_id.clone(),
        display_name: info
            .name
            .clone()
            .filter(|name| !name.trim().is_empty())
            .unwrap_or_else(|| "Discord".to_owned()),
        handle: None,
        avatar_url: None,
    }
}

fn unsupported() -> AgentError {
    AgentError::Unsupported {
        capability: Capability::Commenter,
    }
}

impl DiscordClient {
    /// The grant's stored credentials.
    async fn parsed(&self) -> Result<Webhook, AgentError> {
        match self.ctx.credentials.credentials().await? {
            Credentials::Fields(fields) => credentials::parse(&fields),
            Credentials::OAuth(_) => Err(AgentError::Authentication {
                message: "this grant holds no webhook URL".to_owned(),
            }),
        }
    }

    pub(crate) fn api<'a>(&'a self, http: &'a reqwest::Client, webhook: &'a Webhook) -> Api<'a> {
        Api::new(
            http,
            &self.shared.config,
            webhook,
            Arc::clone(&self.ctx.clock),
        )
    }
}

#[async_trait]
impl AgentClient for DiscordClient {
    async fn account_info(&self, account: &AccountRef) -> Result<AccountInfo, AgentError> {
        let webhook = self.parsed().await?;
        let http = standard(&self.ctx.http)?;
        let api = self.api(http, &webhook);
        let info = api.get_webhook().await?;
        if info.kind != 1 || info.channel_id != account.remote_id {
            return Err(AgentError::AccountUnreachable {
                message: "the webhook posts to another channel".to_owned(),
            });
        }
        let found = discovered_account(&info);
        Ok(AccountInfo {
            remote_id: account.remote_id.clone(),
            display_name: found.display_name,
            handle: None,
            avatar_url: None,
            status: AccountStatus::Active,
        })
    }

    async fn discover_accounts(&self) -> Result<Discovered, AgentError> {
        let webhook = self.parsed().await?;
        let http = standard(&self.ctx.http)?;
        let api = self.api(http, &webhook);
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

    async fn publish_options(&self, _account: &AccountRef) -> Result<OptionsSchema, AgentError> {
        Ok(self.shared.descriptor.options_schema.clone())
    }

    async fn validate(
        &self,
        _variant: &Variant,
        _media: &[MediaAsset],
    ) -> Result<Vec<Violation>, AgentError> {
        Ok(Vec::new())
    }

    async fn publish(
        &self,
        _request: PublishRequest<'_>,
        _progress: &dyn PublishProgress,
    ) -> Result<PublishOutcome, AgentError> {
        Err(unsupported())
    }

    async fn status(
        &self,
        _account: &AccountRef,
        receipt: &PublishReceipt,
    ) -> Result<PublishOutcome, AgentError> {
        Ok(PublishOutcome::Published(receipt.clone()))
    }

    async fn reconcile(
        &self,
        _request: ReconcileRequest<'_>,
    ) -> Result<ReconcileOutcome, AgentError> {
        Err(unsupported())
    }
}
