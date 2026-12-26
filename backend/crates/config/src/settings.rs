use std::collections::{BTreeMap, HashMap};
use std::path::PathBuf;
use std::time::Duration;

use serde::{Deserialize, Serialize};
use url::Url;

use crate::environment::Environment;
use crate::error::ConfigError;
use crate::platforms::PlatformTable;
use crate::secret::RedactedSecret;
use crate::settings_publishing::{
    AiSettings, InboxSettings, LegalSettings, LimitsSettings, OAuthSettings, PublishingSettings,
    RecurrenceSettings,
};

/// TLS termination for the API listener.
#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct TlsSettings {
    /// Whether the API terminates TLS itself.
    pub enabled: bool,
    /// PEM certificate chain; required when `enabled`.
    pub cert_path: Option<PathBuf>,
    /// PEM private key; required when `enabled`.
    pub key_path: Option<PathBuf>,
}

/// The built-in static server for the web client bundle.
#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct WebSettings {
    /// Whether the server also serves the web client.
    pub enabled: bool,
    /// Directory holding the built web client; required when `enabled`.
    pub root: Option<PathBuf>,
    /// Socket address of a dedicated web listener (for example `0.0.0.0:44315`); unset serves the
    /// web app on the API listener.
    pub bind: Option<String>,
    /// Base URL the web client calls for the API, when it differs from the page origin.
    pub api_base_url: Option<Url>,
    /// Full `Content-Security-Policy` for the web app, replacing the one derived from
    /// `api_base_url` and the OIDC issuer. Unset uses the derived policy.
    #[serde(default, deserialize_with = "blank_as_none")]
    pub content_security_policy: Option<String>,
}

/// Listener, proxy, and request-handling settings for the API process.
#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct ServerSettings {
    /// Interface address both listeners bind.
    pub host: String,
    /// Port of the API listener.
    pub api_port: u16,
    /// Port of the worker's health and metrics listener.
    pub worker_port: u16,
    /// TLS settings for the API listener.
    pub tls: TlsSettings,
    /// Reverse-proxy addresses or CIDRs whose forwarded headers are trusted for the client IP.
    #[serde(default)]
    pub trusted_proxies: Vec<String>,
    /// Externally visible base URL of the API.
    pub public_url: Url,
    /// How long shutdown waits for in-flight work before exiting.
    #[serde(with = "crate::duration")]
    pub shutdown_timeout: Duration,
    /// Per-request timeout applied to API routes.
    #[serde(with = "crate::duration", default = "default_request_timeout")]
    pub request_timeout: Duration,
    /// Maximum request body size in bytes.
    #[serde(default = "default_body_limit")]
    pub body_limit: usize,
    /// Static web client serving.
    pub web: WebSettings,
}

fn default_request_timeout() -> Duration {
    Duration::from_secs(30)
}

fn default_body_limit() -> usize {
    1_048_576
}

const MAX_DURATION: Duration = Duration::from_hours(100 * 365 * 24);

pub(crate) fn check_duration(
    key: &str,
    value: Duration,
    allow_zero: bool,
) -> Result<(), ConfigError> {
    if (!allow_zero && value.is_zero()) || value > MAX_DURATION {
        let lower = if allow_zero {
            "at least 0"
        } else {
            "greater than 0"
        };
        return Err(ConfigError::Validation(format!(
            "{key} must be {lower} and at most 100 years"
        )));
    }
    Ok(())
}

fn check_bucket(key: &str, bucket: &RateBucket) -> Result<(), ConfigError> {
    if bucket.rate_per_minute == 0 || bucket.burst == 0 {
        return Err(ConfigError::Validation(format!(
            "{key}.rate_per_minute and {key}.burst must both be at least 1"
        )));
    }
    Ok(())
}

/// Postgres connection settings; credentials are kept apart from the URL.
#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct DatabaseSettings {
    /// Where the database is — `postgres://host:port/name`, never credentials, which
    /// are secrets and come from `username` / `password`.
    pub url: Url,
    /// Database user, a secret supplied by the vault.
    pub username: String,
    /// Database password, a secret supplied by the vault.
    pub password: RedactedSecret,
    /// Upper bound on pooled connections.
    pub max_connections: u32,
}

/// When the OIDC `userinfo` endpoint is consulted for profile claims.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum UserinfoMode {
    /// Only when the token lacks the claims postit needs.
    Fallback,
    /// On every sign-in.
    Always,
    /// Never; token claims alone are used.
    Never,
}

/// Names of the ID-token claims postit reads, for providers that rename them.
#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct OidcClaimNames {
    /// Claim carrying the email address.
    pub email: String,
    /// Claim carrying whether the email address is verified.
    pub email_verified: String,
    /// Claim carrying the display name.
    pub name: String,
    /// Claim carrying the preferred username.
    pub preferred_username: String,
    /// Claim carrying the OAuth client the token was issued to; `azp` is read when it is absent.
    pub client_id: String,
}

/// OIDC provider and token-verification settings.
#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct OidcSettings {
    /// Issuer URL; the `iss` claim must match it and discovery starts here.
    pub issuer: Url,
    /// Accepted `aud` values; a token must carry at least one.
    pub audiences: Vec<String>,
    /// OAuth client ID of the web client.
    pub client_id: String,
    /// OAuth client ID of the Android app, a native application in the identity provider.
    #[serde(default, deserialize_with = "blank_as_none")]
    pub android_client_id: Option<String>,
    /// OAuth client ID of the iOS app, a native application in the identity provider.
    #[serde(default, deserialize_with = "blank_as_none")]
    pub ios_client_id: Option<String>,
    /// Clients whose tokens are accepted. Empty means every configured client ID.
    #[serde(default)]
    pub allowed_clients: Vec<String>,
    /// Scopes the clients request at sign-in.
    pub scopes: Vec<String>,
    /// JWT signature algorithms the verifier accepts.
    pub accepted_algorithms: Vec<String>,
    /// Clock-skew tolerance when checking `exp` and `nbf`.
    #[serde(with = "crate::duration")]
    pub leeway: Duration,
    /// How often the signing keys are refreshed.
    #[serde(with = "crate::duration")]
    pub jwks_refresh_interval: Duration,
    /// Claim names to read from tokens.
    pub claim_names: OidcClaimNames,
    /// Whether and when to call the `userinfo` endpoint.
    pub userinfo: UserinfoMode,
    /// Link to the provider's account-management page, shown to users when set.
    pub account_url: Option<Url>,
}

impl OidcSettings {
    /// The configured client IDs: the web one, then Android and iOS when set.
    pub fn client_ids(&self) -> impl Iterator<Item = &str> {
        std::iter::once(self.client_id.as_str())
            .chain(self.android_client_id.as_deref())
            .chain(self.ios_client_id.as_deref())
    }

    /// `allowed_clients`, or every configured client ID when it is empty.
    #[must_use]
    pub fn effective_allowed_clients(&self) -> Vec<String> {
        if self.allowed_clients.is_empty() {
            self.client_ids().map(str::to_owned).collect()
        } else {
            self.allowed_clients.clone()
        }
    }

    /// Configured client IDs an explicit `allowed_clients` leaves out: their tokens are
    /// refused, which is easy to do by accident when a mobile client is added later.
    pub fn unlisted_clients(&self) -> impl Iterator<Item = &str> {
        self.client_ids().filter(|id| {
            !self.allowed_clients.is_empty() && !self.allowed_clients.iter().any(|a| a == id)
        })
    }
}

/// First-admin bootstrap; at most one of the two fields may be set. A blank value counts
/// as unset, so a deployment can pass an empty variable (compose `${VAR:-}`) once its
/// first admin exists.
#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct BootstrapSettings {
    /// Email address whose first sign-in becomes the initial admin.
    #[serde(default, deserialize_with = "blank_as_none")]
    pub admin_email: Option<String>,
    /// Subject (`sub`) whose first sign-in becomes the initial admin.
    #[serde(default, deserialize_with = "blank_as_none")]
    pub admin_subject: Option<String>,
}

/// Deserializes an optional string, mapping a blank value to `None`.
fn blank_as_none<'de, D>(deserializer: D) -> Result<Option<String>, D::Error>
where
    D: serde::Deserializer<'de>,
{
    let value = Option::<String>::deserialize(deserializer)?;
    Ok(value.filter(|s| !s.trim().is_empty()))
}

/// Authentication and account-lifecycle settings.
#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct AuthSettings {
    /// OIDC provider settings.
    pub oidc: OidcSettings,
    /// First-admin bootstrap.
    pub bootstrap: BootstrapSettings,
    /// How long a user may stay `pending` before being purged.
    #[serde(with = "crate::duration")]
    pub pending_ttl: Duration,
    /// How long a resolved principal is cached.
    #[serde(with = "crate::duration")]
    pub principal_cache_ttl: Duration,
    /// Minimum interval between approval-request emails to admins.
    #[serde(with = "crate::duration")]
    pub approval_email_interval: Duration,
}

/// Audit-log retention and pseudonymization settings.
#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct AuditSettings {
    /// How long audit events are kept.
    #[serde(with = "crate::duration")]
    pub retention: Duration,
    /// How long the IP address on an audit event is kept before it is cleared.
    #[serde(with = "crate::duration")]
    pub ip_retention: Duration,
    /// HMAC key used to pseudonymize audit subjects when a user is deleted.
    pub pseudonym_key: RedactedSecret,
}

/// Retention windows for operational data other than the audit log, applied by the daily
/// `data_retention` job.
#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct RetentionSettings {
    /// How long after being read a notification is kept.
    #[serde(with = "crate::duration")]
    pub notifications_read_after: Duration,
    /// How long delivery attempt rows are kept.
    #[serde(with = "crate::duration")]
    pub delivery_attempts_after: Duration,
    /// How long an AI generation's prompt text is kept.
    #[serde(with = "crate::duration")]
    pub ai_generation_prompt_after: Duration,
    /// How long an AI generation row is kept.
    #[serde(with = "crate::duration")]
    pub ai_generation_row_after: Duration,
    /// How long an inbox item is kept.
    #[serde(with = "crate::duration")]
    pub inbox_items: Duration,
    /// How long a direct send record is kept.
    #[serde(with = "crate::duration")]
    pub direct_sends: Duration,
    /// How long an email event (open, click, bounce) is kept.
    #[serde(with = "crate::duration")]
    pub email_events: Duration,
    /// How long a contact import's report is kept.
    #[serde(with = "crate::duration")]
    pub contact_imports: Duration,
    /// How long an account import's report is kept.
    #[serde(with = "crate::duration")]
    pub account_imports: Duration,
}

/// Settings for the periodic operational health check. Reserved: validated at
/// load, not yet read by any job.
#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct OpsSettings {
    /// Reserved: how often the check runs.
    #[serde(with = "crate::duration")]
    pub check_interval: Duration,
    /// Reserved: how late a due delivery may be before it is flagged as overdue.
    #[serde(with = "crate::duration")]
    pub due_delivery_overdue_after: Duration,
}

/// A token-bucket rate limit.
#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct RateBucket {
    /// Sustained refill rate, requests per minute.
    pub rate_per_minute: u32,
    /// Bucket capacity, the largest burst allowed.
    pub burst: u32,
}

/// Per-class rate limits applied by the API.
#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct RateLimitSettings {
    /// Limit applied per client IP.
    pub unauthenticated: RateBucket,
    /// Limit for first-sign-in provisioning requests, keyed by client IP.
    pub provisioning: RateBucket,
    /// Limit applied per authenticated user.
    pub authenticated: RateBucket,
    /// Limit per user for requests that check a pasted credential against a platform
    /// (`POST /accounts/credentials/{platform}` and the CSV import, one charge per request).
    pub credential_checks: RateBucket,
    /// Limit per user for the delegate-by-email lookup (`GET /users/lookup`).
    pub lookup: RateBucket,
    /// Limit per user for contact CSV imports and exports (`POST /contacts/import`,
    /// `GET /contacts/export`, one charge per request).
    pub contact_transfers: RateBucket,
    /// Limit per user for requests that reach an email account's server or the sending
    /// domain's DNS (`POST /accounts/{id}/test-email`, `GET /accounts/{id}/dns-check`, one
    /// charge per request).
    pub email_checks: RateBucket,
    /// Limit per user for AI calls (`POST /ai/generate`, `POST /ai/providers/{id}/test`, and
    /// `GET /ai/providers/{id}/models`, one charge per request).
    pub ai_requests: RateBucket,
    /// Limit per user for starting an upload (`POST /media` and `POST /media/uploads`; the
    /// chunk `PUT`s of a resumable upload are not charged, so one upload is one charge).
    pub uploads: RateBucket,
    /// Limit per user for publishing actions: publish, both validate routes, reschedule,
    /// cancel, retry, and resolve.
    pub publish_actions: RateBucket,
    /// Limit per user for email previews (`POST /accounts/{id}/email-preview`, one charge per
    /// request). Apart from `publish_actions` so a few minutes of typing in the editor do not
    /// spend what the Publish, Retry, and Cancel clicks need.
    pub email_previews: RateBucket,
}

/// How outbound email is delivered.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum MailTransport {
    /// Deliver through an SMTP server.
    Smtp,
}

/// TLS mode of the SMTP connection.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum SmtpTls {
    /// Plain SMTP, no TLS. Development only (a local SMTP tool such as Papercut).
    None,
    /// Upgrade a plain connection with `STARTTLS`.
    Starttls,
    /// Implicit TLS (usually port 465).
    Tls,
}

/// SMTP server connection settings.
#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct SmtpSettings {
    /// SMTP server host.
    pub host: String,
    /// SMTP server port.
    pub port: u16,
    /// SMTP username, when the server requires authentication.
    pub username: Option<String>,
    /// SMTP password, when the server requires authentication.
    pub password: Option<RedactedSecret>,
    /// TLS mode of the connection.
    pub tls: SmtpTls,
}

/// Outbound email settings.
#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct MailSettings {
    /// Delivery transport.
    pub transport: MailTransport,
    /// Address (or `Name <address>`) mails are sent from.
    pub from_address: String,
    /// Attempts made to send one email before the job fails for good.
    pub send_email_max_attempts: u32,
    /// SMTP connection settings.
    pub smtp: SmtpSettings,
}

/// How long finished job rows are kept, by outcome.
#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct JobHistoryRetention {
    /// Retention for succeeded jobs.
    #[serde(with = "crate::duration")]
    pub succeeded: Duration,
    /// Retention for failed jobs.
    #[serde(with = "crate::duration")]
    pub failed: Duration,
}

/// Cron expressions of the recurring maintenance jobs.
#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct JobSchedules {
    /// Schedule of the job-history purge.
    pub job_history_purge: String,
    /// Schedule of the pending-user purge.
    pub purge_pending_users: String,
    /// Schedule of the audit-log retention sweep.
    pub audit_retention: String,
    /// Schedule of the operational data retention sweep.
    pub data_retention: String,
    /// Schedule of the media garbage collection.
    pub media_gc: String,
    /// Schedule of the expired-delegation sweep.
    pub delegation_expiry: String,
    /// Schedule of the sweep that renews expiring account credentials.
    pub refresh_credentials: String,
    /// Schedule of the purge of expired OAuth connection states.
    pub oauth_state_purge: String,
    /// Schedule of the sweep that resumes and flags due deliveries.
    pub delivery_due_sweep: String,
    /// Schedule of the account preflight check.
    pub account_preflight: String,
    /// Schedule of the notification digest.
    pub notification_digest: String,
}

/// Background-job runtime settings.
#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct JobsSettings {
    /// Worker concurrency per queue, keyed by queue name.
    #[serde(default)]
    pub concurrency: HashMap<String, u32>,
    /// How often the worker polls the job outbox.
    #[serde(with = "crate::duration")]
    pub outbox_poll_interval: Duration,
    /// How long finished jobs are kept.
    pub history_retention: JobHistoryRetention,
    /// How long a job of a type no running worker knows is re-queued before it is killed.
    #[serde(with = "crate::duration")]
    pub unknown_type_max_age: Duration,
    /// Recurring job schedules.
    pub schedules: JobSchedules,
}

/// Settings for the shared outbound HTTP client.
#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct HttpSettings {
    /// TCP connect timeout.
    #[serde(with = "crate::duration")]
    pub connect_timeout: Duration,
    /// Whole-request timeout.
    #[serde(with = "crate::duration")]
    pub request_timeout: Duration,
    /// `User-Agent` header sent on outbound requests.
    pub user_agent: String,
    /// Extra PEM CA bundles trusted in addition to the system roots.
    #[serde(default)]
    pub extra_ca_files: Vec<PathBuf>,
}

/// Settings describing the user-facing web and mobile app.
#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct AppSettings {
    /// Externally visible base URL of the app, used in emails and redirects.
    pub public_url: Url,
}

/// Cross-origin settings for the API.
#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct CorsSettings {
    /// Origins allowed to call the API from a browser.
    pub allowed_origins: Vec<String>,
}

/// Secret values shipped in `development.toml` so a fresh checkout runs without a vault.
/// They are public, so every other environment refuses them.
pub const DEVELOPMENT_KEYS: &[&str] = &[
    "insecure-dev-only-vault-key-00001",
    "insecure-dev-only-media-signing-key",
    "insecure-dev-only-email-signing-key",
    "insecure-dev-only-email-hash-key-01",
];

/// Shortest vault master key accepted, in bytes.
const VAULT_KEY_MIN_BYTES: usize = 32;

/// Master keys of the secret vault, by version. The highest version seals new secrets;
/// older ones stay so existing secrets can still be opened during a rotation.
#[derive(Debug, Clone, Default, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct VaultSettings {
    /// Key material by version (`POSTIT__VAULT__KEYS__<N>`); versions are positive integers
    /// without leading zeros. Required outside development.
    #[serde(default)]
    pub keys: BTreeMap<String, RedactedSecret>,
}

impl VaultSettings {
    /// The keys as `(version, key)` pairs, lowest version first.
    ///
    /// # Errors
    ///
    /// Returns [`ConfigError::Validation`] when a version is not a canonical positive integer
    /// (`1`, `2`, ... with no sign, leading zero or letters).
    pub fn versions(&self) -> Result<Vec<(u32, &RedactedSecret)>, ConfigError> {
        let mut out = Vec::with_capacity(self.keys.len());
        for (name, key) in &self.keys {
            let canonical = name
                .strip_prefix(|c: char| ('1'..='9').contains(&c))
                .is_some_and(|rest| rest.bytes().all(|b| b.is_ascii_digit()));
            // Versions are stored as `i32` downstream, so cap them there.
            let version = canonical
                .then(|| name.parse::<u32>().ok())
                .flatten()
                .filter(|v| i32::try_from(*v).is_ok());
            let Some(version) = version else {
                return Err(ConfigError::Validation(format!(
                    "vault.keys.{name} (POSTIT__VAULT__KEYS__{}) is not a valid key version; \
                     use a positive integer up to {} without leading zeros, such as 1",
                    name.to_uppercase(),
                    i32::MAX
                )));
            };
            out.push((version, key));
        }
        out.sort_by_key(|(version, _)| *version);
        Ok(out)
    }
}

/// Account connection settings.
#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct AccountsSettings {
    /// Largest CSV body accepted by the credential import, in bytes.
    pub csv_max_bytes: u64,
    /// Most data rows one credential import reads; later rows are left unread and the report
    /// says so. Every row calls the platform.
    pub csv_max_rows: u32,
    /// How many import rows are checked at once.
    pub csv_concurrency: u16,
    /// Longest the import request may run. It bounds the upload and its staging only; the
    /// platform checks run afterward in the `account_import` job and are not bound by it.
    #[serde(with = "crate::duration")]
    pub csv_timeout: Duration,
    /// Whether hosts an account supplies (a Mastodon instance, a Bluesky PDS host) may resolve
    /// to private or loopback addresses. Link cards never use this setting: their client
    /// always applies the strict address policy. `https` is still required for account hosts.
    pub allow_private_hosts: bool,
}

/// Contact import and export settings.
#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct ContactsSettings {
    /// Largest CSV file the contact import reads, in bytes.
    pub csv_max_bytes: u64,
    /// Most data rows one contact import reads.
    pub csv_max_rows: u32,
}

/// Media storage, upload, signed-URL, quota and fitting settings.
#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct MediaSettings {
    /// Directory holding stored media.
    pub storage_root: PathBuf,
    /// HMAC key signing media view and public URLs. Required outside development.
    #[serde(default)]
    pub signing_key: Option<RedactedSecret>,
    /// Externally visible base URL media links are built on; unset uses `server.public_url`.
    #[serde(default)]
    pub public_base_url: Option<Url>,
    /// Largest body accepted by a single-request upload, in bytes.
    pub single_request_max: u64,
    /// Largest chunk accepted by a chunked upload, in bytes.
    pub chunk_max: u64,
    /// How long an unfinished upload session lives.
    #[serde(with = "crate::duration")]
    pub upload_session_ttl: Duration,
    /// How long a signed view URL stays valid.
    #[serde(with = "crate::duration")]
    pub view_url_ttl: Duration,
    /// How long a signed public URL handed to a platform stays valid.
    #[serde(with = "crate::duration")]
    pub public_url_ttl: Duration,
    /// Per-user storage quota in bytes; 0 means unlimited.
    pub user_quota_bytes: u64,
    /// How many media fitting jobs run at once.
    pub fit_concurrency: u32,
    /// Longest a single fitting job may run.
    #[serde(with = "crate::duration")]
    pub fit_max_duration: Duration,
    /// The `ffmpeg` executable used to fit media and clean uploaded videos.
    pub ffmpeg_path: PathBuf,
    /// Largest image accepted, in bytes.
    pub image_max_bytes: u64,
    /// Largest video accepted, in bytes.
    pub video_max_bytes: u64,
    /// Images with more pixels than this get no thumbnail.
    pub thumbnail_max_pixels: u64,
    /// Images with more pixels than this cannot be shrunk for a platform whose limit they
    /// exceed; the user is asked to upload a smaller version.
    pub shrink_max_pixels: u64,
    /// The `ffprobe` executable used to probe videos.
    pub ffprobe_path: PathBuf,
    /// How long an upload or download may sit idle before it is cut off.
    #[serde(with = "crate::duration")]
    pub idle_timeout: Duration,
    /// Longest the upload-completion request may run, and the deadline for cleaning, probing,
    /// and making the thumbnail of any upload.
    #[serde(with = "crate::duration")]
    pub complete_timeout: Duration,
}

/// Email campaign settings.
#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct EmailSettings {
    /// HMAC key signing unsubscribe, tracking and image links. Required outside development.
    /// It may be rotated, at the cost of links in mail already sent.
    #[serde(default)]
    pub signing_key: Option<RedactedSecret>,
    /// HMAC key keying every stored address hash. Required outside development, and it never
    /// changes for the life of a database.
    #[serde(default)]
    pub hash_key: Option<RedactedSecret>,
    /// Recipients per send batch.
    pub batch_size: u32,
    /// How long a signed email image URL stays valid.
    #[serde(with = "crate::duration")]
    pub image_url_ttl: Duration,
    /// Externally visible base URL for tracking and unsubscribe links; unset uses
    /// `server.public_url`.
    #[serde(default)]
    pub tracking_base_url: Option<Url>,
    /// Whether campaign links and images, and the SMTP hosts accounts send through, may point
    /// at private or loopback hosts. It also allows an SMTP connection with `tls = none`,
    /// which is refused otherwise so a password never crosses a public network in clear.
    pub allow_private_hosts: bool,
    /// The limit on the SMTP connect and on each SMTP command. A stalled relay would
    /// otherwise hold a batch's lease forever.
    #[serde(with = "crate::duration")]
    pub command_timeout: Duration,
}

/// Web push notification settings.
#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct PushSettings {
    /// Whether web push is on. Requires `vapid_private_key` and `vapid_subject`.
    pub enabled: bool,
    /// VAPID private key.
    #[serde(default)]
    pub vapid_private_key: Option<RedactedSecret>,
    /// VAPID subject, a `mailto:` or `https:` contact for the push services.
    #[serde(default, deserialize_with = "blank_as_none")]
    pub vapid_subject: Option<String>,
    /// Whether push endpoints may be private or loopback hosts.
    pub allow_private_endpoints: bool,
}

/// Zitadel's HTTP email provider webhook (plan 03 D0c): an internal listener that receives the
/// identity provider's mail payloads and sends them through the branded mail pipeline.
#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct IdentityMailSettings {
    /// Whether the webhook listener runs. Requires `bind` and `signing_key`.
    pub enabled: bool,
    /// Socket address of the internal listener, such as `0.0.0.0:44312`.
    #[serde(default, deserialize_with = "blank_as_none")]
    pub bind: Option<String>,
    /// Key Zitadel signs each webhook call with (`Zitadel-Signature`). Generated by
    /// `cargo xtask zitadel-bootstrap`.
    #[serde(default)]
    pub signing_key: Option<RedactedSecret>,
    /// How far a signature timestamp may differ from now.
    #[serde(with = "crate::duration")]
    pub signature_tolerance: Duration,
    /// Largest webhook body accepted, in bytes.
    pub max_body_bytes: usize,
}

impl IdentityMailSettings {
    /// The bind address, when enabled; validation guarantees it parses.
    #[must_use]
    pub fn bind_addr(&self) -> Option<std::net::SocketAddr> {
        if !self.enabled {
            return None;
        }
        self.bind.as_deref()?.parse().ok()
    }
}

/// The complete, validated configuration tree.
#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct Settings {
    /// Listener and request handling.
    pub server: ServerSettings,
    /// Postgres connection.
    pub database: DatabaseSettings,
    /// Authentication and account lifecycle.
    pub auth: AuthSettings,
    /// Audit log.
    pub audit: AuditSettings,
    /// Data retention windows.
    pub retention: RetentionSettings,
    /// Operational health checks.
    pub ops: OpsSettings,
    /// Rate limits.
    pub rate_limit: RateLimitSettings,
    /// Outbound email.
    pub mail: MailSettings,
    /// Background jobs.
    pub jobs: JobsSettings,
    /// Outbound HTTP client.
    pub http: HttpSettings,
    /// User-facing app.
    pub app: AppSettings,
    /// Cross-origin policy.
    pub cors: CorsSettings,
    /// Secret vault master keys.
    pub vault: VaultSettings,
    /// Account connection.
    pub accounts: AccountsSettings,
    /// Contact import and export.
    pub contacts: ContactsSettings,
    /// Media storage and fitting.
    pub media: MediaSettings,
    /// Email campaigns.
    pub email: EmailSettings,
    /// Web push.
    pub push: PushSettings,
    /// Publishing engine.
    pub publishing: PublishingSettings,
    /// OAuth redirects.
    pub oauth: OAuthSettings,
    /// AI drafter.
    pub ai: AiSettings,
    /// Per-deployment caps.
    pub limits: LimitsSettings,
    /// Recurring posts.
    pub recurrence: RecurrenceSettings,
    /// Inbox polling.
    pub inbox: InboxSettings,
    /// Legal pages.
    pub legal: LegalSettings,
    /// Zitadel email webhook.
    pub identity_mail: IdentityMailSettings,
    /// Opaque per-platform developer-app settings, keyed by platform ID; each platform's agent
    /// validates its own table.
    #[serde(default)]
    pub platforms: BTreeMap<String, PlatformTable>,
}

/// Checks the raw vault key bytes. The vault derives its KEK from these exact bytes, so nothing
/// is trimmed: whitespace that a `_FILE` value would lose must not slip in through a plain
/// variable and change the key.
fn check_vault_keys(vault: &[(u32, &RedactedSecret)]) -> Result<(), ConfigError> {
    for (version, key) in vault {
        let raw = key.expose();
        if raw.trim() != raw {
            return Err(ConfigError::Validation(format!(
                "vault.keys.{version} (POSTIT__VAULT__KEYS__{version}) must not have                  leading or trailing whitespace"
            )));
        }
        if raw.len() < VAULT_KEY_MIN_BYTES {
            return Err(ConfigError::Validation(format!(
                "vault.keys.{version} (POSTIT__VAULT__KEYS__{version}) must be at least                  {VAULT_KEY_MIN_BYTES} bytes"
            )));
        }
    }
    Ok(())
}

impl Settings {
    /// Validation rules that layering and serde alone can't express.
    ///
    /// # Errors
    ///
    /// Returns [`ConfigError::Validation`] when the OIDC issuer isn't `https` outside
    /// development, `auth.oidc.audiences` is empty, two of `auth.oidc.client_id`,
    /// `android_client_id` and `ios_client_id` are equal, both bootstrap fields are set,
    /// `database.url` carries a username or password, `audit.pseudonym_key` is blank,
    /// `database.password`, `mail.smtp.host` or `mail.from_address` is blank outside
    /// development, `mail.smtp.tls` is `none` outside development, a duration is zero (except `auth.oidc.leeway`) or over 100 years, a
    /// rate-limit bucket has a zero rate or burst, `server.body_limit` is zero,
    /// `server.web.enabled` has no `server.web.root`, `server.web.bind` is not a socket address,
    /// `server.web.content_security_policy` spans more than one line, a `vault.keys` version is
    /// not a canonical positive integer (at most `i32::MAX`), or its key is under 32 bytes or has
    /// leading or trailing whitespace, `media.signing_key`, `email.signing_key` or
    /// `email.hash_key` is under 32 bytes, `push.enabled` lacks
    /// `push.vapid_private_key` or `push.vapid_subject`, `media.signing_key`,
    /// `email.signing_key`, `email.hash_key` and `audit.pseudonym_key` are not four different
    /// values, `media.single_request_max`, `media.chunk_max`, `media.shrink_max_pixels`,
    /// `media.fit_concurrency` or `email.batch_size` is zero, or outside development there is no
    /// `vault.keys` entry, no
    /// `media.signing_key`, no `email.signing_key` or no `email.hash_key`, or a vault key or
    /// signing key equals one of
    /// [`DEVELOPMENT_KEYS`]; or `identity_mail.enabled` lacks a socket-address
    /// `identity_mail.bind` or an `identity_mail.signing_key`, `identity_mail.signature_tolerance`
    /// is outside 1 s to 1 h, or `identity_mail.max_body_bytes` is outside 1024 to 1 048 576.
    pub fn validate(&self, env: Environment) -> Result<(), ConfigError> {
        let db_url = &self.database.url;
        if !db_url.username().is_empty() || db_url.password().is_some() {
            return Err(ConfigError::Validation(
                "database.url must not carry credentials; set database.username and \
                 database.password (secrets) instead"
                    .into(),
            ));
        }

        if env != Environment::Development && self.auth.oidc.issuer.scheme() != "https" {
            return Err(ConfigError::Validation(
                "auth.oidc.issuer must be https outside development".into(),
            ));
        }

        if self.auth.oidc.audiences.is_empty() {
            return Err(ConfigError::Validation(
                "auth.oidc.audiences must not be empty".into(),
            ));
        }

        let oidc = &self.auth.oidc;
        let clients = [
            ("auth.oidc.client_id", Some(oidc.client_id.as_str())),
            (
                "auth.oidc.android_client_id",
                oidc.android_client_id.as_deref(),
            ),
            ("auth.oidc.ios_client_id", oidc.ios_client_id.as_deref()),
        ];
        for (i, (key_a, a)) in clients.iter().enumerate() {
            for (key_b, b) in &clients[i + 1..] {
                if a.is_some() && a == b {
                    return Err(ConfigError::Validation(format!(
                        "{key_a} and {key_b} must be different clients"
                    )));
                }
            }
        }

        if self.auth.bootstrap.admin_email.is_some() && self.auth.bootstrap.admin_subject.is_some()
        {
            return Err(ConfigError::Validation(
                "auth.bootstrap.admin_email and admin_subject are mutually exclusive".into(),
            ));
        }

        if self.audit.pseudonym_key.expose().trim().is_empty() {
            return Err(ConfigError::Validation(
                "audit.pseudonym_key must not be empty".into(),
            ));
        }

        if env != Environment::Development {
            for (key, value) in [
                ("database.password", self.database.password.expose()),
                ("mail.smtp.host", self.mail.smtp.host.as_str()),
                ("mail.from_address", self.mail.from_address.as_str()),
            ] {
                if value.trim().is_empty() {
                    return Err(ConfigError::Validation(format!(
                        "{key} must not be empty outside development"
                    )));
                }
            }
        }

        if env != Environment::Development && self.mail.smtp.tls == SmtpTls::None {
            return Err(ConfigError::Validation(
                "mail.smtp.tls = \"none\" is only allowed in development".into(),
            ));
        }

        let web = &self.server.web;
        if web.enabled && web.root.is_none() {
            return Err(ConfigError::Validation(
                "server.web.enabled requires server.web.root".into(),
            ));
        }
        if let Some(bind) = &web.bind
            && bind.parse::<std::net::SocketAddr>().is_err()
        {
            return Err(ConfigError::Validation(
                "server.web.bind must be an IP socket address such as 0.0.0.0:44315".into(),
            ));
        }
        // What an HTTP header value accepts (visible ASCII, space and tab): anything else would
        // make the server fall back to a deny-all policy and serve a blank app.
        if web
            .content_security_policy
            .as_deref()
            .is_some_and(|csp| !csp.chars().all(|c| c == '\t' || (' '..='~').contains(&c)))
        {
            return Err(ConfigError::Validation(
                "server.web.content_security_policy must be one line of printable ASCII".into(),
            ));
        }

        self.validate_publishing(env)?;
        self.validate_identity_mail()?;

        self.validate_bounds()
    }

    /// The Zitadel email webhook: required fields when enabled, and sane limits always.
    fn validate_identity_mail(&self) -> Result<(), ConfigError> {
        let m = &self.identity_mail;
        if m.enabled {
            match m.bind.as_deref() {
                None => {
                    return Err(ConfigError::Validation(
                        "identity_mail.bind (POSTIT__IDENTITY_MAIL__BIND) is required when \
                         identity_mail.enabled is true"
                            .into(),
                    ));
                }
                Some(bind) if bind.parse::<std::net::SocketAddr>().is_err() => {
                    return Err(ConfigError::Validation(
                        "identity_mail.bind must be an IP socket address such as 0.0.0.0:44312"
                            .into(),
                    ));
                }
                Some(_) => {}
            }
            if m.signing_key
                .as_ref()
                .is_none_or(|k| k.expose().trim().is_empty())
            {
                return Err(ConfigError::Validation(
                    "identity_mail.signing_key (POSTIT__IDENTITY_MAIL__SIGNING_KEY) is required \
                     when identity_mail.enabled is true; run `cargo xtask zitadel-bootstrap` to \
                     generate it"
                        .into(),
                ));
            }
        }
        if !(Duration::from_secs(1)..=Duration::from_hours(1)).contains(&m.signature_tolerance) {
            return Err(ConfigError::Validation(
                "identity_mail.signature_tolerance must be between 1s and 1h".into(),
            ));
        }
        if !(1024..=1_048_576).contains(&m.max_body_bytes) {
            return Err(ConfigError::Validation(
                "identity_mail.max_body_bytes must be between 1024 and 1048576".into(),
            ));
        }
        Ok(())
    }

    fn validate_publishing(&self, env: Environment) -> Result<(), ConfigError> {
        let vault = self.vault.versions()?;
        check_vault_keys(&vault)?;

        let push = &self.push;
        if push.enabled && push.vapid_private_key.is_none() {
            return Err(ConfigError::Validation(
                "push.vapid_private_key (POSTIT__PUSH__VAPID_PRIVATE_KEY) is required when \
                 push.enabled is true"
                    .into(),
            ));
        }
        if push.enabled && push.vapid_subject.is_none() {
            return Err(ConfigError::Validation(
                "push.vapid_subject (POSTIT__PUSH__VAPID_SUBJECT) is required when \
                 push.enabled is true"
                    .into(),
            ));
        }
        if let Some(subject) = &push.vapid_subject
            && !is_vapid_contact(subject)
        {
            return Err(ConfigError::Validation(
                "push.vapid_subject must be a mailto: or https: contact".into(),
            ));
        }

        self.validate_publishing_keys(env, &vault)
    }

    /// The length, difference, requirement, and development-key rules for the media signing,
    /// email signing, email hash, and audit pseudonym keys.
    fn validate_publishing_keys(
        &self,
        env: Environment,
        vault: &[(u32, &RedactedSecret)],
    ) -> Result<(), ConfigError> {
        let media_key = self.media.signing_key.as_ref().map(RedactedSecret::expose);
        let email_key = self.email.signing_key.as_ref().map(RedactedSecret::expose);
        let hash_key = self.email.hash_key.as_ref().map(RedactedSecret::expose);
        for (name, var, key) in [
            ("media.signing_key", "POSTIT__MEDIA__SIGNING_KEY", media_key),
            ("email.signing_key", "POSTIT__EMAIL__SIGNING_KEY", email_key),
            ("email.hash_key", "POSTIT__EMAIL__HASH_KEY", hash_key),
        ] {
            if key.is_some_and(|k| k.len() < VAULT_KEY_MIN_BYTES) {
                return Err(ConfigError::Validation(format!(
                    "{name} ({var}) must be at least {VAULT_KEY_MIN_BYTES} bytes"
                )));
            }
        }
        let pseudonym_key = Some(self.audit.pseudonym_key.expose());
        for (a_name, a, b_name, b) in [
            (
                "media.signing_key",
                media_key,
                "email.signing_key",
                email_key,
            ),
            (
                "media.signing_key",
                media_key,
                "audit.pseudonym_key",
                pseudonym_key,
            ),
            (
                "email.signing_key",
                email_key,
                "audit.pseudonym_key",
                pseudonym_key,
            ),
            ("media.signing_key", media_key, "email.hash_key", hash_key),
            ("email.signing_key", email_key, "email.hash_key", hash_key),
            (
                "audit.pseudonym_key",
                pseudonym_key,
                "email.hash_key",
                hash_key,
            ),
        ] {
            if a.is_some() && a == b {
                return Err(ConfigError::Validation(format!(
                    "{a_name} and {b_name} must be different keys"
                )));
            }
        }

        if env != Environment::Development {
            if vault.is_empty() {
                return Err(ConfigError::Validation(
                    "vault.keys.1 (POSTIT__VAULT__KEYS__1) is required outside development".into(),
                ));
            }
            for (name, var, key) in [
                ("media.signing_key", "POSTIT__MEDIA__SIGNING_KEY", media_key),
                ("email.signing_key", "POSTIT__EMAIL__SIGNING_KEY", email_key),
                ("email.hash_key", "POSTIT__EMAIL__HASH_KEY", hash_key),
            ] {
                if key.is_none_or(|k| k.trim().is_empty()) {
                    return Err(ConfigError::Validation(format!(
                        "{name} ({var}) is required outside development"
                    )));
                }
            }
            let vault_keys = vault
                .iter()
                .map(|(version, key)| (format!("vault.keys.{version}"), key.expose()));
            let signing_keys = [
                ("media.signing_key", media_key),
                ("email.signing_key", email_key),
                ("email.hash_key", hash_key),
            ]
            .into_iter()
            .filter_map(|(name, key)| Some((name.to_owned(), key?)));
            for (name, key) in vault_keys.chain(signing_keys) {
                if DEVELOPMENT_KEYS.contains(&key.trim()) {
                    return Err(ConfigError::Validation(format!(
                        "{name} is a development key; set a real secret outside development"
                    )));
                }
            }
        }
        Ok(())
    }

    /// The `accounts` limits and the `credential_checks` bucket.
    fn validate_accounts(&self) -> Result<(), ConfigError> {
        let a = &self.accounts;
        check_duration("accounts.csv_timeout", a.csv_timeout, false)?;
        check_bucket(
            "rate_limit.credential_checks",
            &self.rate_limit.credential_checks,
        )?;
        for (key, value) in [
            ("accounts.csv_max_bytes", a.csv_max_bytes),
            ("accounts.csv_max_rows", u64::from(a.csv_max_rows)),
            ("accounts.csv_concurrency", u64::from(a.csv_concurrency)),
        ] {
            if value == 0 {
                return Err(ConfigError::Validation(format!("{key} must be at least 1")));
            }
        }
        for (key, value) in [
            ("contacts.csv_max_bytes", self.contacts.csv_max_bytes),
            (
                "contacts.csv_max_rows",
                u64::from(self.contacts.csv_max_rows),
            ),
        ] {
            if value == 0 {
                return Err(ConfigError::Validation(format!("{key} must be at least 1")));
            }
        }
        Ok(())
    }

    /// Each `oauth.return_to_allowlist` entry is an absolute URL without query or fragment.
    fn validate_oauth(&self) -> Result<(), ConfigError> {
        for (i, entry) in self.oauth.return_to_allowlist.iter().enumerate() {
            let key = format!("oauth.return_to_allowlist[{i}]");
            let url = Url::parse(entry)
                .map_err(|_| ConfigError::Validation(format!("{key} must be an absolute URL")))?;
            if url.query().is_some() || url.fragment().is_some() {
                return Err(ConfigError::Validation(format!(
                    "{key} must not have a query or a fragment"
                )));
            }
        }
        Ok(())
    }

    fn validate_bounds(&self) -> Result<(), ConfigError> {
        self.validate_accounts()?;
        self.validate_oauth()?;
        let s = self;
        for (key, value) in [
            ("server.shutdown_timeout", s.server.shutdown_timeout),
            ("server.request_timeout", s.server.request_timeout),
            (
                "auth.oidc.jwks_refresh_interval",
                s.auth.oidc.jwks_refresh_interval,
            ),
            ("auth.pending_ttl", s.auth.pending_ttl),
            ("auth.principal_cache_ttl", s.auth.principal_cache_ttl),
            (
                "auth.approval_email_interval",
                s.auth.approval_email_interval,
            ),
            ("audit.retention", s.audit.retention),
            ("audit.ip_retention", s.audit.ip_retention),
            (
                "retention.notifications_read_after",
                s.retention.notifications_read_after,
            ),
            (
                "retention.delivery_attempts_after",
                s.retention.delivery_attempts_after,
            ),
            (
                "retention.ai_generation_prompt_after",
                s.retention.ai_generation_prompt_after,
            ),
            (
                "retention.ai_generation_row_after",
                s.retention.ai_generation_row_after,
            ),
            ("ops.check_interval", s.ops.check_interval),
            (
                "ops.due_delivery_overdue_after",
                s.ops.due_delivery_overdue_after,
            ),
            ("jobs.outbox_poll_interval", s.jobs.outbox_poll_interval),
            ("jobs.unknown_type_max_age", s.jobs.unknown_type_max_age),
            (
                "jobs.history_retention.succeeded",
                s.jobs.history_retention.succeeded,
            ),
            (
                "jobs.history_retention.failed",
                s.jobs.history_retention.failed,
            ),
            ("http.connect_timeout", s.http.connect_timeout),
            ("http.request_timeout", s.http.request_timeout),
            ("media.upload_session_ttl", s.media.upload_session_ttl),
            ("media.view_url_ttl", s.media.view_url_ttl),
            ("media.public_url_ttl", s.media.public_url_ttl),
            ("media.fit_max_duration", s.media.fit_max_duration),
            ("email.image_url_ttl", s.email.image_url_ttl),
            ("email.command_timeout", s.email.command_timeout),
            ("retention.inbox_items", s.retention.inbox_items),
            ("retention.direct_sends", s.retention.direct_sends),
            ("retention.email_events", s.retention.email_events),
            ("retention.contact_imports", s.retention.contact_imports),
            ("retention.account_imports", s.retention.account_imports),
            ("publishing.lease", s.publishing.lease),
            ("publishing.sweep_grace", s.publishing.sweep_grace),
            ("publishing.park_grace", s.publishing.park_grace),
            ("publishing.quota_grace", s.publishing.quota_grace),
            (
                "publishing.processing_timeout",
                s.publishing.processing_timeout,
            ),
            ("ai.request_timeout", s.ai.request_timeout),
            ("recurrence.lead", s.recurrence.lead),
            ("inbox.active_interval", s.inbox.active_interval),
            ("inbox.idle_interval", s.inbox.idle_interval),
        ] {
            check_duration(key, value, false)?;
        }
        check_duration("auth.oidc.leeway", s.auth.oidc.leeway, true)?;
        self.validate_limits()?;
        self.validate_media_bounds()
    }

    /// Rate-limit buckets, the body limit, and counts must be usable.
    fn validate_limits(&self) -> Result<(), ConfigError> {
        let s = self;
        check_bucket("rate_limit.unauthenticated", &s.rate_limit.unauthenticated)?;
        check_bucket("rate_limit.provisioning", &s.rate_limit.provisioning)?;
        check_bucket("rate_limit.authenticated", &s.rate_limit.authenticated)?;
        check_bucket("rate_limit.lookup", &s.rate_limit.lookup)?;
        check_bucket(
            "rate_limit.contact_transfers",
            &s.rate_limit.contact_transfers,
        )?;
        check_bucket("rate_limit.email_checks", &s.rate_limit.email_checks)?;
        check_bucket("rate_limit.ai_requests", &s.rate_limit.ai_requests)?;
        check_bucket("rate_limit.uploads", &s.rate_limit.uploads)?;
        check_bucket("rate_limit.publish_actions", &s.rate_limit.publish_actions)?;
        check_bucket("rate_limit.email_previews", &s.rate_limit.email_previews)?;
        if s.server.body_limit == 0 {
            return Err(ConfigError::Validation(
                "server.body_limit must be at least 1".into(),
            ));
        }
        for (key, value) in [
            ("email.batch_size", u64::from(s.email.batch_size)),
            (
                "publishing.max_attempts",
                u64::from(s.publishing.max_attempts),
            ),
        ] {
            if value == 0 {
                return Err(ConfigError::Validation(format!("{key} must be at least 1")));
            }
        }
        Ok(())
    }

    /// Media limits and timeouts must be at least 1.
    fn validate_media_bounds(&self) -> Result<(), ConfigError> {
        let m = &self.media;
        for (key, value) in [
            ("media.single_request_max", m.single_request_max),
            ("media.chunk_max", m.chunk_max),
            ("media.image_max_bytes", m.image_max_bytes),
            ("media.video_max_bytes", m.video_max_bytes),
            ("media.thumbnail_max_pixels", m.thumbnail_max_pixels),
            ("media.shrink_max_pixels", m.shrink_max_pixels),
            ("media.fit_concurrency", u64::from(m.fit_concurrency)),
        ] {
            if value == 0 {
                return Err(ConfigError::Validation(format!("{key} must be at least 1")));
            }
        }
        for (key, value) in [
            ("media.idle_timeout", m.idle_timeout),
            ("media.complete_timeout", m.complete_timeout),
        ] {
            check_duration(key, value, false)?;
        }
        Ok(())
    }

    /// A `serde_json::Value` safe to log or return from an admin endpoint: every
    /// `RedactedSecret` field serializes as `"[redacted]"`.
    ///
    /// # Errors
    ///
    /// Returns [`ConfigError::Load`] if serialization itself fails, which does not happen
    /// for a `Settings` value obtained through [`crate::load`].
    pub fn redacted_dump(&self) -> Result<serde_json::Value, ConfigError> {
        serde_json::to_value(self).map_err(|err| ConfigError::Load(err.to_string()))
    }
}

/// Whether `subject` is a `mailto:` or `https://` contact with something after the scheme.
fn is_vapid_contact(subject: &str) -> bool {
    ["mailto:", "https://"].iter().any(|scheme| {
        subject
            .strip_prefix(scheme)
            .is_some_and(|contact| !contact.trim().is_empty())
    })
}
