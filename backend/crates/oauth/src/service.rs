//! The account service: the one entry point for connecting, listing, checking, and
//! disconnecting accounts.

use std::sync::Arc;
use std::time::Duration;

use postit_config::AccountsSettings;
use postit_core::{
    AccountId, AccountRef, AgentClient, AgentContext, AgentDescriptor, Clock,
    CredentialCheckContext, CredentialStore, FormatSpec, GrantId, HttpHandles, IdGenerator,
    ImageShrinker, LinkSignerSource, MediaHost, MediaStore, PlatformId, UserId,
};
use postit_data::OwnerScope;
use postit_data::accounts::{AccountRepo, AccountStatus};
use postit_notify::Notifier;
use postit_vault::Vault;
use serde_json::Value;
use sqlx::{PgConnection, PgPool};
use url::Url;

use crate::{AccountError, DisconnectHook, PgCredentialStore, PlatformCatalog, ReturnToAllowlist};

/// How long the OAuth callback may spend on the code exchange, the agent's post-exchange hook,
/// and discovery together before it gives up and redirects with an error.
pub const CALLBACK_DEADLINE: Duration = Duration::from_secs(60);

/// What the service needs from the rest of the server.
#[derive(Clone)]
pub struct AccountServiceDeps {
    /// The database.
    pub pool: PgPool,
    /// Seals and opens credentials.
    pub vault: Vault,
    /// The compiled-in agents and their deployment config.
    pub catalog: Arc<PlatformCatalog>,
    /// HTTP clients handed to agents; the OAuth engine sends token requests through the
    /// standard client in `default`.
    pub http: HttpHandles,
    /// The API's externally visible base URL (`server.public_url`), which OAuth redirect URIs
    /// are built on.
    pub public_url: Url,
    /// Where an OAuth connection may send the browser back to.
    pub return_to: ReturnToAllowlist,
    /// The OAuth callback's deadline for the exchange, the post-exchange hook, and discovery
    /// ([`CALLBACK_DEADLINE`] in a server).
    pub callback_deadline: Duration,
    /// Streams stored media to agents.
    pub media_store: Arc<dyn MediaStore>,
    /// Makes stored media reachable by URL.
    pub media_host: Arc<dyn MediaHost>,
    /// Makes smaller copies of large still images for agents that send them.
    pub shrinker: Arc<dyn ImageShrinker>,
    /// Hands each agent context a link signer bound to the grant's owner, for direct sends.
    pub link_signer: Arc<dyn LinkSignerSource>,
    /// The time source.
    pub clock: Arc<dyn Clock>,
    /// New row IDs.
    pub ids: Arc<dyn IdGenerator>,
    /// CSV import limits.
    pub settings: AccountsSettings,
    /// The publishing engine's part of a disconnect; `None` where no engine runs (tests, or
    /// a build without publishing), which leaves native uploads on the platform.
    pub disconnect_hook: Option<Arc<dyn DisconnectHook>>,
    /// Records the owner's notifications in the transaction that changes a connection.
    pub notifier: Notifier,
    /// Queues the account import job in the transaction that stages or releases an import.
    pub queue: postit_jobs::JobQueue,
}

/// A platform client bound to one connected account's grant, for the worker. Built without a
/// scope: the caller has already authorized the owner's work.
pub struct BoundClient {
    /// The agent's client, holding the grant's credential store.
    pub client: Box<dyn AgentClient>,
    /// The account the client acts for.
    pub account: AccountRef,
    /// The effective descriptor: what the account's agent declares, with the account's own
    /// formats in place of the agent's when it has any.
    pub descriptor: AgentDescriptor,
    /// The credential grant the client is bound to.
    pub grant: GrantId,
    /// The grant's owner.
    pub owner: UserId,
    /// The platform's resolved `[platforms.<id>]` table, or an empty object; the engine reads
    /// its `quota` overrides. Holds secrets: never log or return it.
    pub config: Value,
}

/// Connects, lists, checks, and disconnects accounts. Cheap to clone.
#[derive(Clone)]
pub struct AccountService {
    pub(crate) deps: Arc<AccountServiceDeps>,
}

impl AccountService {
    /// A service over `deps`.
    #[must_use]
    pub fn new(deps: AccountServiceDeps) -> Self {
        Self {
            deps: Arc::new(deps),
        }
    }

    /// This service with `hook` run on every disconnect. The composition root builds the
    /// publishing engine over a service without one, then hands the API this one.
    #[must_use]
    pub fn with_disconnect_hook(&self, hook: Arc<dyn DisconnectHook>) -> Self {
        let mut deps = (*self.deps).clone();
        deps.disconnect_hook = Some(hook);
        Self::new(deps)
    }

    /// The context `verify_credentials` runs in: no grant exists yet.
    pub(crate) fn check_context(&self, config: Value) -> CredentialCheckContext {
        CredentialCheckContext {
            config,
            http: self.deps.http.clone(),
            clock: Arc::clone(&self.deps.clock),
        }
    }

    /// The context a client bound to `grant` runs in.
    pub(crate) fn agent_context(
        &self,
        owner: UserId,
        grant: GrantId,
        config: Value,
    ) -> AgentContext {
        let credentials = Arc::new(PgCredentialStore::new(self.clone(), owner, grant));
        self.agent_context_with(owner, config, credentials)
    }

    /// The context a client of `owner`'s runs in with `credentials` as its store.
    pub(crate) fn agent_context_with(
        &self,
        owner: UserId,
        config: Value,
        credentials: Arc<dyn CredentialStore>,
    ) -> AgentContext {
        AgentContext {
            config,
            http: self.deps.http.clone(),
            credentials,
            media_store: Arc::clone(&self.deps.media_store),
            media_host: Arc::clone(&self.deps.media_host),
            link_signer: self.deps.link_signer.for_owner(owner),
            shrinker: Arc::clone(&self.deps.shrinker),
            clock: Arc::clone(&self.deps.clock),
        }
    }

    /// A client for `account`, bound to its grant. System-side: no scope, the caller has
    /// already authorized `owner`'s work; the account must be the owner's.
    ///
    /// # Errors
    ///
    /// [`AccountError::NotFound`] for an account the owner does not have,
    /// [`AccountError::AccountDisconnected`], and the catalog's errors
    /// ([`AccountError::PlatformNotFound`], [`AccountError::PlatformUnavailable`],
    /// [`AccountError::PlatformDisabled`]) unchanged.
    pub async fn bound_client(
        &self,
        owner: UserId,
        account: AccountId,
    ) -> Result<BoundClient, AccountError> {
        let row = {
            let mut conn = self.deps.pool.acquire().await?;
            AccountRepo::get(&mut conn, &OwnerScope::own(owner), account).await?
        };
        let grant = match row.grant_id {
            Some(grant) if row.status != AccountStatus::Disconnected => grant,
            _ => return Err(AccountError::AccountDisconnected),
        };
        let resolved = self.resolve(&row.platform).await?;
        let config = resolved.config.clone();
        let client = resolved
            .agent
            .create_client(self.agent_context(owner, grant, resolved.config.clone()))
            .map_err(AccountError::from_agent)?;
        let descriptor = resolved
            .agent
            .descriptor()
            .with_account_formats(row.formats.as_deref());
        Ok(BoundClient {
            client,
            account: AccountRef {
                platform: row.platform,
                account,
                remote_id: row.remote_account_id,
            },
            descriptor,
            grant,
            owner,
            config,
        })
    }

    /// Saves `formats` on `account` when the platform's descriptor accepts them, returning
    /// whether it did. A list that breaks the format rules is not saved: a warning is logged
    /// and the account keeps its old value. `None` clears the account's own formats.
    pub(crate) async fn save_account_formats(
        &self,
        conn: &mut PgConnection,
        scope: &OwnerScope,
        account: AccountId,
        platform: &PlatformId,
        formats: Option<&[FormatSpec]>,
    ) -> Result<bool, AccountError> {
        if let Some(formats) = formats {
            let Some(agent) = self.deps.catalog.registry().get(platform) else {
                tracing::warn!(
                    %account,
                    %platform,
                    "the platform is not in this build's registry; keeping the stored account formats"
                );
                return Ok(false);
            };
            if let Err(error) = agent.descriptor().check_formats(formats) {
                tracing::warn!(
                    %account,
                    %platform,
                    %error,
                    "the platform reported account formats this build cannot use; keeping the stored ones"
                );
                return Ok(false);
            }
        }
        AccountRepo::set_formats(conn, scope, account, formats).await?;
        Ok(true)
    }

    /// Whether accounts on `platform` can be used right now: compiled in, switched on, and
    /// configured. Reads the platform's `enabled` flag on every call. A platform this build
    /// has an agent for but no `platforms` row is treated as switched off, as the due sweep
    /// treats it.
    ///
    /// # Errors
    ///
    /// [`AccountError::Data`] on a database failure.
    pub async fn platform_availability(
        &self,
        platform: &PlatformId,
    ) -> Result<crate::Availability, AccountError> {
        let row = {
            let mut conn = self.deps.pool.acquire().await?;
            postit_data::platforms::PlatformRepo::get(&mut conn, platform).await?
        };
        let registry = self.deps.catalog.registry();
        Ok(match row {
            Some(row) => crate::catalog::availability(&row, registry, self.deps.catalog.configs()),
            None if registry.get(platform).is_some() => crate::Availability::Disabled,
            None => crate::Availability::NotCompiledIn,
        })
    }

    /// The platform's agent and config, read on a short-lived connection that is released
    /// before any platform call.
    pub(crate) async fn resolve(
        &self,
        platform: &PlatformId,
    ) -> Result<crate::ResolvedPlatform<'_>, AccountError> {
        let mut conn = self.deps.pool.acquire().await?;
        self.deps.catalog.resolve(&mut conn, platform).await
    }
}
