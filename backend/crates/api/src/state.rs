//! Shared handler state.

use std::net::IpAddr;
use std::sync::Arc;

use async_trait::async_trait;
use postit_config::RateLimitSettings;
use postit_core::{Clock, UserId};
use postit_identity::admin::UserAdminService;
use postit_identity::auth::Authenticate;
use sqlx::PgPool;

use crate::limit::KeyedLimiter;
use crate::settings::ApiSettings;

/// What `/ready` asks. `postit-server` composes one per role.
#[async_trait]
pub trait Readiness: Send + Sync {
    /// # Errors
    ///
    /// Returns the name of the first failing check (`database`, `jwks`, `worker`).
    async fn check(&self) -> Result<(), &'static str>;
}

/// The rate limiters, one per request class.
pub struct Limits {
    /// Per client IP, for requests that do not authenticate.
    pub ip: KeyedLimiter<IpAddr>,
    /// Per user, for authenticated requests.
    pub user: KeyedLimiter<UserId>,
    /// Per client IP, for first sign-in provisioning.
    pub provisioning: KeyedLimiter<IpAddr>,
    /// Per user, for requests that check a pasted credential against a platform.
    pub credential_checks: KeyedLimiter<UserId>,
    /// Per user, for user lookups by email.
    pub lookup: KeyedLimiter<UserId>,
    /// Per user, for contact CSV imports and exports.
    pub contact_transfers: KeyedLimiter<UserId>,
    /// Per user, for test emails and sender-domain checks.
    pub email_checks: KeyedLimiter<UserId>,
    /// Per user, for AI calls: generate, the connection test, and the model list.
    pub ai: KeyedLimiter<UserId>,
    /// Per user, for starting uploads.
    pub uploads: KeyedLimiter<UserId>,
    /// Per user, for publishing actions: publish, validate, reschedule, cancel, retry, resolve.
    pub publish: KeyedLimiter<UserId>,
    /// Per user, for email previews.
    pub email_previews: KeyedLimiter<UserId>,
}

impl Limits {
    /// Limiters sized by `settings`.
    #[must_use]
    pub fn new(settings: &RateLimitSettings) -> Self {
        Self {
            ip: KeyedLimiter::new(&settings.unauthenticated),
            user: KeyedLimiter::new(&settings.authenticated),
            provisioning: KeyedLimiter::new(&settings.provisioning),
            credential_checks: KeyedLimiter::new(&settings.credential_checks),
            lookup: KeyedLimiter::new(&settings.lookup),
            contact_transfers: KeyedLimiter::new(&settings.contact_transfers),
            email_checks: KeyedLimiter::new(&settings.email_checks),
            ai: KeyedLimiter::new(&settings.ai_requests),
            uploads: KeyedLimiter::new(&settings.uploads),
            publish: KeyedLimiter::new(&settings.publish_actions),
            email_previews: KeyedLimiter::new(&settings.email_previews),
        }
    }

    /// Forgets keys that have recovered, bounding memory.
    pub fn retain_recent(&self) {
        self.ip.retain_recent();
        self.user.retain_recent();
        self.provisioning.retain_recent();
        self.credential_checks.retain_recent();
        self.lookup.retain_recent();
        self.contact_transfers.retain_recent();
        self.email_checks.retain_recent();
        self.ai.retain_recent();
        self.uploads.retain_recent();
        self.publish.retain_recent();
        self.email_previews.retain_recent();
    }
}

/// Shared state of every handler.
#[derive(Clone)]
pub struct AppState {
    /// Authenticates bearer tokens.
    pub auth: Arc<dyn Authenticate>,
    /// User administration.
    pub admin: UserAdminService,
    /// Database pool.
    pub pool: PgPool,
    /// HTTP-layer settings.
    pub settings: Arc<ApiSettings>,
    /// Rate limiters.
    pub limits: Arc<Limits>,
    /// Readiness checks behind `/ready`.
    pub readiness: Arc<dyn Readiness>,
    /// The admin job console.
    pub console: postit_jobs::JobConsole,
    /// Enqueues background jobs (a vault rotation).
    pub jobs: postit_jobs::JobQueue,
    /// Source of time.
    pub clock: Arc<dyn Clock>,
    /// Connecting, listing, checking, and disconnecting accounts.
    pub accounts: postit_oauth::AccountService,
    /// Uploads, serves, signs, and deletes media.
    pub media: postit_media::MediaService,
    /// Grants, changes, revokes, leaves, and lists delegations; lists workspaces; looks up
    /// users by email.
    pub delegations: postit_identity::delegation::DelegationService,
    /// The VAPID public key and the caller's push devices.
    pub push: postit_notify::PushEndpoints,
    /// Contacts, lists, suppressions, and CSV imports and exports.
    pub contacts: Arc<postit_contacts::ContactService>,
    /// Creates, reschedules, cancels, retries, and resolves publish jobs. The API process never
    /// claims a delivery; the worker does.
    pub publishing: postit_publishing::PublishingService,
    /// Verifies the signed unsubscribe, click, and open links of sent email.
    pub email_links: crate::email_links::EmailLinks,
    /// AI providers and generation (feature `ai`).
    #[cfg(feature = "ai")]
    pub drafter: postit_drafter::DrafterService,
    /// Configured legal pages, compiled at startup.
    pub legal: Arc<crate::legal::LegalPages>,
}
