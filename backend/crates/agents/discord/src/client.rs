//! The per-grant client.

use std::sync::Arc;

use async_trait::async_trait;
use postit_agent_kit::{files, standard};
use postit_core::{
    AccountInfo, AccountRef, AccountStatus, AgentClient, AgentContext, AgentError, Capability,
    Credentials, Discovered, DiscoveredAccount, FormatSpec, MediaAsset, OptionsSchema, PublishMode,
    PublishOutcome, PublishProgress, PublishReceipt, PublishRequest, ReconcileOutcome,
    ReconcileRequest, Variant, Violation,
};
use url::Url;

use crate::Shared;
use crate::api::{Api, WebhookInfo};
use crate::compose;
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
        formats: None,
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
                reason: None,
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
                reason: None,
            });
        }
        let found = discovered_account(&info);
        Ok(AccountInfo {
            remote_id: account.remote_id.clone(),
            display_name: found.display_name,
            handle: None,
            avatar_url: None,
            status: AccountStatus::Active,
            formats: None,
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
        variant: &Variant,
        media: &[MediaAsset],
        _formats: &[FormatSpec],
    ) -> Result<Vec<Violation>, AgentError> {
        Ok(compose::violations(variant, media))
    }

    async fn publish(
        &self,
        request: PublishRequest<'_>,
        progress: &dyn PublishProgress,
    ) -> Result<PublishOutcome, AgentError> {
        let variant = request.variant;
        let assets = files::resolve(variant, request.assets)?;
        if request.mode == PublishMode::DryRun {
            return Ok(PublishOutcome::Simulated {
                planned: compose::plan(variant, &assets),
            });
        }
        if progress.cancel_requested() {
            return Err(AgentError::Canceled);
        }
        let webhook = self.parsed().await?;
        let http = standard(&self.ctx.http)?;
        let api = self.api(http, &webhook);
        let info = api.get_webhook().await?;
        if info.kind != 1 || info.channel_id != variant.target.remote_id {
            return Err(AgentError::AccountUnreachable {
                message: "the webhook posts to another channel".to_owned(),
                reason: None,
            });
        }
        if progress.cancel_requested() {
            return Err(AgentError::Canceled);
        }
        let payload = compose::payload(variant, &assets);
        let mut parts = Vec::with_capacity(assets.len());
        for (i, asset) in assets.iter().enumerate() {
            parts.push(files::part(self.ctx.media_store.as_ref(), asset, i).await?);
        }
        let sent = api.execute(payload, parts).await?;
        let remote_url = info.guild_id.as_ref().and_then(|guild| {
            Url::parse(&format!(
                "https://discord.com/channels/{guild}/{}/{id}",
                info.channel_id,
                id = sent.id
            ))
            .ok()
        });
        Ok(PublishOutcome::Published(PublishReceipt {
            remote_id: Some(sent.id),
            remote_url,
            container_ref: None,
            remote_publish_at: None,
        }))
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
