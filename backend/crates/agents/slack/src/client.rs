//! The per-grant client.

use std::sync::Arc;

use async_trait::async_trait;
use postit_agent_kit::{files, standard};
use postit_core::{
    AccountInfo, AccountRef, AccountStatus, AgentClient, AgentContext, AgentError, Capability,
    Credentials, Discovered, DiscoveredAccount, FormatSpec, MediaAsset, MediaAssetId, MediaError,
    OptionsSchema, PublishMode, PublishOutcome, PublishProgress, PublishReceipt, PublishRequest,
    ReconcileOutcome, ReconcileRequest, Variant, Violation, ViolationCode,
};

use crate::Shared;
use crate::api::Api;
use crate::compose;
use crate::credentials::{self, Webhook};

/// A Slack client bound to one grant.
pub struct SlackClient {
    pub(crate) shared: Arc<Shared>,
    pub(crate) ctx: AgentContext,
}

/// A message keyed `slack.<key>`.
pub(crate) fn message(key: &str, en: &'static str) -> postit_core::Message {
    postit_agent_kit::message(&crate::descriptor::platform_id(), key, en)
}

/// The account a webhook reaches: `{workspace}/{channel}`, named `#channel`.
pub(crate) fn discovered_account(webhook: &Webhook) -> DiscoveredAccount {
    DiscoveredAccount {
        remote_id: webhook.remote_id(),
        display_name: format!("#{}", webhook.channel),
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

fn media_error(index: usize, code: ViolationCode, id: MediaAssetId) -> AgentError {
    AgentError::Validation(vec![
        Violation::new(code)
            .at(format!("media[{index}]"))
            .param("id", id.to_string()),
    ])
}

impl SlackClient {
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
impl AgentClient for SlackClient {
    async fn account_info(&self, account: &AccountRef) -> Result<AccountInfo, AgentError> {
        let webhook = self.parsed().await?;
        let http = standard(&self.ctx.http)?;
        self.api(http, &webhook).check().await?;
        let found = discovered_account(&webhook);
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
        self.api(http, &webhook)
            .check()
            .await
            .map_err(|err| match err {
                AgentError::Authentication { .. } => credentials::invalid("webhook_url"),
                other => other,
            })?;
        Ok(Discovered {
            accounts: vec![discovered_account(&webhook)],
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
        Ok(compose::violations(
            variant,
            media,
            self.ctx.media_host.as_ref(),
        ))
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
                planned: compose::plan(variant, assets.len()),
            });
        }
        if progress.cancel_requested() {
            return Err(AgentError::Canceled);
        }
        let webhook = self.parsed().await?;
        let http = standard(&self.ctx.http)?;
        let api = self.api(http, &webhook);
        let mut images = Vec::with_capacity(assets.len());
        for (i, asset) in assets.iter().enumerate() {
            let url = self
                .ctx
                .media_host
                .public_url(asset, compose::IMAGE_URL_TTL)
                .map_err(|err| match err {
                    MediaError::NotFound => media_error(i, ViolationCode::MediaMissing, asset.id),
                    MediaError::NotReady => media_error(i, ViolationCode::MediaNotReady, asset.id),
                    _ => AgentError::Transport {
                        message: "a media link could not be signed".to_owned(),
                    },
                })?;
            images.push(url);
        }
        let payload = compose::payload(variant, &images);
        api.send(&payload).await?;
        Ok(PublishOutcome::Published(PublishReceipt {
            remote_id: None,
            remote_url: None,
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
