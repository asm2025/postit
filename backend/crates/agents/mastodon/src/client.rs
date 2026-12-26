//! The per-grant Mastodon client: account checks and discovery. Publishing, validation checks,
//! and reconciliation belong to the publish half.

use std::sync::Arc;

use async_trait::async_trait;
use postit_agent_kit::public;
use postit_core::{
    AccountInfo, AccountRef, AccountStatus, AgentClient, AgentContext, AgentError, Capability,
    Credentials, Discovered, DiscoveredAccount, FormatSpec, MediaAsset, OptionsSchema,
    PublishOutcome, PublishProgress, PublishReceipt, PublishRequest, ReconcileOutcome,
    ReconcileRequest, Variant, Violation,
};
use url::Url;

use crate::Shared;
use crate::api::{Account, Api};
use crate::credentials::{self, Parsed};
use crate::instance::{Instance, formats_from};

/// A Mastodon client bound to one grant.
pub struct MastodonClient {
    pub(crate) shared: Arc<Shared>,
    pub(crate) ctx: AgentContext,
}

/// The account's domain: the instance answer's canonical domain, or the typed host when the
/// answer leaves it out.
pub(crate) fn instance_domain(instance: &Instance, server: &Url) -> String {
    instance.domain().map_or_else(
        || server.host_str().unwrap_or_default().to_ascii_lowercase(),
        str::to_ascii_lowercase,
    )
}

fn account_values(account: &Account, domain: &str) -> (String, Option<String>, Option<Url>) {
    let username = account
        .username
        .as_deref()
        .map(str::trim)
        .filter(|name| !name.is_empty());
    let acct = account
        .acct
        .as_deref()
        .map(str::trim)
        .map(|acct| acct.trim_start_matches('@'))
        .filter(|acct| !acct.is_empty());
    let handle = acct.or(username).map(|name| {
        if name.contains('@') || domain.is_empty() {
            format!("@{name}")
        } else {
            format!("@{name}@{domain}")
        }
    });
    let display_name = account
        .display_name
        .as_deref()
        .map(str::trim)
        .filter(|name| !name.is_empty())
        .or(username)
        .or_else(|| {
            acct.and_then(|name| name.split('@').next())
                .filter(|name| !name.is_empty())
        })
        .unwrap_or("Mastodon")
        .to_owned();
    let avatar_url = account
        .avatar
        .as_deref()
        .and_then(|raw| Url::parse(raw.trim()).ok())
        .filter(|url| matches!(url.scheme(), "https" | "http"));
    (display_name, handle, avatar_url)
}

/// The account an access token reaches, with the server's own formats.
pub(crate) fn discovered_account(
    instance: &Instance,
    account: &Account,
    domain: &str,
) -> DiscoveredAccount {
    let (display_name, handle, avatar_url) = account_values(account, domain);
    DiscoveredAccount {
        remote_id: format!("{domain}/{}", account.id.trim()),
        display_name,
        handle,
        avatar_url,
        formats: Some(formats_from(instance)),
    }
}

fn unsupported() -> AgentError {
    AgentError::Unsupported {
        capability: Capability::Commenter,
    }
}

impl MastodonClient {
    /// The grant's stored credentials.
    async fn parsed(&self) -> Result<Parsed, AgentError> {
        match self.ctx.credentials.credentials().await? {
            Credentials::Fields(fields) => credentials::parse(&fields),
            Credentials::OAuth(_) => Err(AgentError::Authentication {
                message: "this grant holds no Mastodon access token".to_owned(),
                reason: None,
            }),
        }
    }

    fn api<'a>(&'a self, client: &'a postit_http::PublicClient) -> Api<'a> {
        Api::new(client, Arc::clone(&self.shared.clock))
    }
}

#[async_trait]
impl AgentClient for MastodonClient {
    async fn account_info(&self, account: &AccountRef) -> Result<AccountInfo, AgentError> {
        let parsed = self.parsed().await?;
        let user_hosts = public(&self.ctx.http)?;
        let api = self.api(user_hosts);
        let instance = api
            .instance(&parsed.server)
            .await
            .map_err(crate::instance_error)?;
        crate::require_supported_instance(&instance)?;
        let verified = api
            .verify_account(&parsed.server, &parsed.access_token)
            .await?;
        let domain = instance_domain(&instance, &parsed.server);
        let (display_name, handle, avatar_url) = account_values(&verified, &domain);
        let remote_id = if account.remote_id.is_empty() {
            format!("{domain}/{}", verified.id.trim())
        } else {
            account.remote_id.clone()
        };
        Ok(AccountInfo {
            remote_id,
            display_name,
            handle,
            avatar_url,
            status: AccountStatus::Active,
            formats: Some(formats_from(&instance)),
        })
    }

    async fn discover_accounts(&self) -> Result<Discovered, AgentError> {
        let parsed = self.parsed().await?;
        let user_hosts = public(&self.ctx.http)?;
        let api = self.api(user_hosts);
        let instance = api
            .instance(&parsed.server)
            .await
            .map_err(crate::instance_error)?;
        crate::require_supported_instance(&instance)?;
        let verified = api
            .verify_account(&parsed.server, &parsed.access_token)
            .await?;
        let domain = instance_domain(&instance, &parsed.server);
        Ok(Discovered {
            accounts: vec![discovered_account(&instance, &verified, &domain)],
        })
    }

    async fn publish_options(&self, _account: &AccountRef) -> Result<OptionsSchema, AgentError> {
        Ok(self.shared.descriptor.options_schema.clone())
    }

    async fn validate(
        &self,
        _variant: &Variant,
        _media: &[MediaAsset],
        _formats: &[FormatSpec],
    ) -> Result<Vec<Violation>, AgentError> {
        // The publish half adds the GIF pixel check, the alt text check, and the content
        // warning length check here.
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
        _receipt: &PublishReceipt,
    ) -> Result<PublishOutcome, AgentError> {
        Err(unsupported())
    }

    async fn reconcile(
        &self,
        _request: ReconcileRequest<'_>,
    ) -> Result<ReconcileOutcome, AgentError> {
        Err(unsupported())
    }
}
