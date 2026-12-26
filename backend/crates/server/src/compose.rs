use std::process::{Command, Stdio};
use std::sync::Arc;

use anyhow::Context;
use async_trait::async_trait;
use postit_api::state::Readiness;
use postit_config::{Environment, Settings};
use postit_core::{AgentRegistry, Clock, HttpHandles, IdGenerator, SystemClock, SystemIdGenerator};
use postit_data::limits::UserLimitDefaults;
use postit_identity::auth::{Authenticate, Authenticator, AuthenticatorParts};
use postit_identity::cache::PrincipalCache;
use postit_identity::claims::{ClaimsConfig, ClaimsOutputs, ClaimsTransformer};
use postit_identity::discovery::{HttpJwksSource, OidcDiscovery};
use postit_identity::verifier::Verifier;
use postit_jobs::{ConsoleCatalog, JobQueue, JobRegistry, WorkerHealth};
use postit_mail::{MailLoaders, MailOutbox, Mailer, SendEmailDeps, SendEmailHandler, SmtpMailer};
use postit_notify::vapid::VapidKeys;
use postit_notify::{
    Notifier, NotifierDeps, PushEndpoints, PushEndpointsDeps, PushSender, PushSenderDeps,
};
use postit_vault::Vault;
use sqlx::PgPool;

/// The platform agents this build includes, configured from `settings`. Each agent crate is
/// registered here behind its Cargo feature, one line per platform.
///
/// # Errors
///
/// Fails on an agent whose descriptor is invalid or whose platform is already registered.
pub fn agent_registry(
    // Only agents with deployment settings read it; a build without them leaves it unused.
    #[cfg_attr(
        not(any(feature = "email", feature = "mock-agent")),
        allow(unused_variables)
    )]
    settings: &Settings,
) -> anyhow::Result<AgentRegistry> {
    // Without an agent feature nothing registers, so the binding is not mutated.
    #[cfg_attr(
        not(any(
            feature = "mock-agent",
            feature = "email",
            feature = "telegram",
            feature = "discord",
            feature = "slack",
            feature = "bluesky",
            feature = "mastodon"
        )),
        allow(unused_mut)
    )]
    let mut registry = AgentRegistry::new();
    #[cfg(feature = "mock-agent")]
    registry.register(Arc::new(postit_agent_mock::MockAgent::broadcast()))?;
    #[cfg(feature = "mock-agent")]
    registry.register(Arc::new(postit_agent_mock::MockAgent::direct()))?;
    // Connects through the development provider the server itself serves (`dev_oauth`).
    #[cfg(feature = "mock-agent")]
    registry.register(Arc::new(postit_agent_mock::MockAgent::oauth(
        &crate::dev_oauth::provider_url(&settings.server.public_url),
    )))?;
    #[cfg(feature = "email")]
    registry.register(Arc::new(postit_agent_email::EmailAgent::new(
        email_agent_config(settings),
    )))?;
    #[cfg(feature = "telegram")]
    registry.register(Arc::new(postit_agent_telegram::TelegramAgent::new(
        postit_agent_telegram::TelegramConfig::default(),
    )))?;
    #[cfg(feature = "discord")]
    registry.register(Arc::new(postit_agent_discord::DiscordAgent::new(
        postit_agent_discord::DiscordConfig::new(settings.server.public_url.clone()),
    )))?;
    #[cfg(feature = "slack")]
    registry.register(Arc::new(postit_agent_slack::SlackAgent::new(
        postit_agent_slack::SlackConfig::default(),
    )))?;
    #[cfg(feature = "bluesky")]
    registry.register(Arc::new(postit_agent_bluesky::BlueskyAgent::new(Arc::new(
        postit_core::SystemClock,
    ))))?;
    #[cfg(feature = "mastodon")]
    registry.register(Arc::new(postit_agent_mastodon::MastodonAgent::new(
        Arc::new(postit_core::SystemClock),
    )))?;
    Ok(registry)
}

/// The email agent's settings: `email.allow_private_hosts`, `email.image_url_ttl`, and
/// `email.command_timeout`, with the host of `server.public_url` as the SMTP `EHLO` name.
#[cfg(feature = "email")]
#[must_use]
pub fn email_agent_config(settings: &Settings) -> postit_agent_email::EmailAgentConfig {
    postit_agent_email::EmailAgentConfig {
        allow_private: settings.email.allow_private_hosts,
        image_url_ttl: settings.email.image_url_ttl,
        command_timeout: settings.email.command_timeout,
        hello_name: settings.server.public_url.host_str().map(str::to_owned),
    }
}

/// Refuses to start a production deployment whose binary carries the mock agent.
///
/// # Errors
///
/// Fails when the `mock-agent` feature is compiled in and `environment` is production.
pub fn refuse_mock_in_production(environment: Environment) -> anyhow::Result<()> {
    if cfg!(feature = "mock-agent") && environment == Environment::Production {
        anyhow::bail!(
            "the mock agent is compiled in; production builds must not enable the mock-agent feature"
        );
    }
    Ok(())
}

/// The signer of unsubscribe and tracking links, signed by `email.signing_key`, hashing
/// addresses under `email.hash_key`, and rooted at `email.tracking_base_url` (or
/// `server.public_url`).
///
/// # Errors
///
/// Fails naming `email.signing_key` or `email.hash_key` when unset, and naming the base URL
/// when it is not `http` or `https`.
pub fn email_links(settings: &Settings) -> anyhow::Result<postit_api::email_links::EmailLinks> {
    let signing_key = settings
        .email
        .signing_key
        .as_ref()
        .context("email.signing_key is required (set POSTIT__EMAIL__SIGNING_KEY)")?;
    let hash_key = settings
        .email
        .hash_key
        .as_ref()
        .context("email.hash_key is required (set POSTIT__EMAIL__HASH_KEY)")?;
    let base = settings
        .email
        .tracking_base_url
        .clone()
        .unwrap_or_else(|| settings.server.public_url.clone());
    postit_api::email_links::EmailLinks::new(
        signing_key.expose().as_bytes(),
        hash_key.expose().as_bytes(),
        base,
    )
    .context(
        "email.tracking_base_url (or server.public_url when it is unset) must be an http or \
         https URL",
    )
}

/// The HTTP handles agents receive: the trusted `standard` client, the `user_hosts` public
/// client whose policy follows `accounts.allow_private_hosts`, and the `web_pages` public
/// client, which always uses the strict address policy and the link-card URL rules.
///
/// # Errors
///
/// Fails when either public HTTP client cannot be built.
pub fn agent_http_handles(
    settings: &Settings,
    standard: reqwest::Client,
) -> anyhow::Result<HttpHandles> {
    let user_hosts = postit_http::build_public_client(
        &settings.http,
        postit_http::AddressPolicy {
            allow_private: settings.accounts.allow_private_hosts,
        },
    )
    .context("building the public HTTP client")?;
    let web_pages = postit_http::build_web_pages_client(&settings.http)
        .context("building the web-pages HTTP client")?;
    Ok(postit_http::agent_handles(standard, user_hosts, web_pages))
}

/// The account service over the compiled-in agents, with the OAuth `return_to` allowlist of
/// `environment`.
///
/// # Errors
///
/// Fails when the public HTTP clients cannot be built.
#[allow(clippy::too_many_arguments)] // the composition root names every dependency
pub fn account_service(
    settings: &Settings,
    environment: Environment,
    pool: &PgPool,
    http: &reqwest::Client,
    vault: &Vault,
    catalog: Arc<postit_oauth::PlatformCatalog>,
    media: &Media,
    email_links: &postit_api::email_links::EmailLinks,
    notifier: &Notifier,
    jobs: &JobQueue,
    ids: &Arc<dyn IdGenerator>,
    clock: &Arc<dyn Clock>,
) -> anyhow::Result<postit_oauth::AccountService> {
    Ok(postit_oauth::AccountService::new(
        postit_oauth::AccountServiceDeps {
            pool: pool.clone(),
            vault: vault.clone(),
            catalog,
            http: agent_http_handles(settings, http.clone())?,
            public_url: settings.server.public_url.clone(),
            return_to: postit_oauth::ReturnToAllowlist::new(
                &settings.app.public_url,
                environment,
                &settings.oauth.return_to_allowlist,
            ),
            callback_deadline: postit_oauth::CALLBACK_DEADLINE,
            media_store: Arc::clone(&media.store) as Arc<dyn postit_core::MediaStore>,
            media_host: Arc::clone(&media.host) as Arc<dyn postit_core::MediaHost>,
            shrinker: Arc::clone(&media.shrinker),
            link_signer: Arc::new(email_links.clone()),
            clock: Arc::clone(clock),
            ids: Arc::clone(ids),
            settings: settings.accounts.clone(),
            disconnect_hook: None,
            notifier: notifier.clone(),
            queue: jobs.clone(),
        },
    ))
}

/// The process-wide redactor for this deployment: the built-in patterns (Slack and Discord
/// webhooks, Telegram bot token paths), plus the signed media route
/// (`{media.public_base_url}/public/media/`) and the email tracking and unsubscribe routes
/// (`{email.tracking_base_url}/public/`), each base falling back to `server.public_url`.
/// Their path segments are signed tokens, so logs show only the host. Any other host that
/// carries a secret in its path is added here: the redactor is installed once at startup,
/// before any agent exists.
#[must_use]
pub fn redactor(settings: &Settings) -> postit_http::Redactor {
    let mut redactor = postit_http::Redactor::with_defaults();
    let server = &settings.server.public_url;
    let routes = [
        (settings.media.public_base_url.as_ref(), "public/media/"),
        (settings.email.tracking_base_url.as_ref(), "public/"),
    ];
    for (base, route) in routes {
        let base = base.unwrap_or(server);
        if let Some(host) = base.host_str() {
            redactor.add(postit_http::SensitiveUrl {
                host: host.to_string(),
                host_suffix: false,
                path_prefix: Some(format!("{}/{route}", base.path().trim_end_matches('/'))),
            });
        }
    }
    redactor
}

/// # Errors
///
/// Fails on a name `jsonwebtoken` does not know, naming the config key.
pub fn algorithms(names: &[String]) -> anyhow::Result<Vec<jsonwebtoken::Algorithm>> {
    names
        .iter()
        .map(|n| {
            n.parse::<jsonwebtoken::Algorithm>()
                .with_context(|| format!("auth.oidc.accepted_algorithms: {n}"))
        })
        .collect()
}

/// The token pipeline's pieces that other parts of the process share.
pub struct Identity {
    /// Authenticates bearer tokens.
    pub auth: Arc<Authenticator<HttpJwksSource>>,
    /// Principal cache, invalidated by admin changes.
    pub cache: PrincipalCache,
}

/// The token pipeline for API roles: discovery, claims transformation, principal cache.
///
/// # Errors
///
/// Fails on an unknown `auth.oidc.accepted_algorithms` entry.
pub fn identity(
    settings: &Settings,
    pool: &PgPool,
    http: &reqwest::Client,
    ids: &Arc<dyn IdGenerator>,
    clock: &Arc<dyn Clock>,
    outbox: &MailOutbox,
    notifier: &Notifier,
) -> anyhow::Result<Identity> {
    let oidc = &settings.auth.oidc;
    let discovery = Arc::new(OidcDiscovery::new(
        HttpJwksSource::new(http.clone(), oidc.issuer.clone()),
        oidc.jwks_refresh_interval,
    ));
    let transformer = ClaimsTransformer::new(
        pool.clone(),
        Arc::clone(ids),
        Arc::clone(clock),
        http.clone(),
        Arc::clone(&discovery),
        ClaimsOutputs {
            outbox: outbox.clone(),
            notifier: notifier.clone(),
        },
        ClaimsConfig {
            claim_names: oidc.claim_names.clone(),
            userinfo_mode: oidc.userinfo,
            bootstrap: settings.auth.bootstrap.clone(),
            approval_email_interval: settings.auth.approval_email_interval,
            limits: UserLimitDefaults::from_settings(settings),
        },
    );
    for client in oidc.unlisted_clients() {
        tracing::warn!(
            client,
            "auth.oidc.allowed_clients leaves out a configured client; its tokens are refused"
        );
    }
    let cache = PrincipalCache::new(settings.auth.principal_cache_ttl);
    let auth = Authenticator::new(AuthenticatorParts {
        verifier: Verifier::new(
            oidc.issuer.as_str().trim_end_matches('/'),
            oidc.audiences.clone(),
            algorithms(&oidc.accepted_algorithms)?,
            oidc.leeway,
        )
        .require_client(
            oidc.claim_names.client_id.clone(),
            oidc.effective_allowed_clients(),
        ),
        discovery,
        cache: cache.clone(),
        transformer,
        pool: pool.clone(),
    });
    Ok(Identity {
        auth: Arc::new(auth),
        cache,
    })
}

/// Every job the worker runs: identity maintenance, the identity and notification mail
/// loaders, retention, job-history purge, and `send_email`.
///
/// # Errors
///
/// Fails on a duplicate registration or a bad schedule.
pub(crate) fn registry(s: &crate::Services<'_>) -> anyhow::Result<JobRegistry> {
    let crate::Services {
        settings,
        pool,
        ids,
        clock,
        jobs,
        outbox,
        vault,
        mailer,
        accounts,
        publishing,
        notifier,
        push_keys,
        contacts,
        ..
    } = *s;
    let mailer = mailer.context("the worker role needs the SMTP mailer")?;
    let mut registry = JobRegistry::default();
    let mut loaders = MailLoaders::default();
    postit_identity::jobs::register(
        &mut registry,
        &mut loaders,
        postit_identity::jobs::IdentityJobs {
            pool: pool.clone(),
            ids: Arc::clone(ids),
            clock: Arc::clone(clock),
            jobs: jobs.clone(),
            notifier: notifier.clone(),
            pending_ttl: settings.auth.pending_ttl,
            approval_email_interval: settings.auth.approval_email_interval,
            audit: settings.audit.clone(),
            schedules: settings.jobs.schedules.clone(),
            deletion_steps: deletion_steps(publishing, accounts, s.media),
        },
    )?;
    postit_notify::register_loaders(&mut loaders)?;
    postit_notify::register(
        &mut registry,
        pool.clone(),
        outbox.clone(),
        Arc::clone(clock),
        &settings.jobs.schedules,
        push_sender(settings, pool, vault, push_keys, clock)?,
    )?;
    postit_jobs::maintenance::register_data_retention(
        &mut registry,
        pool.clone(),
        &settings.jobs,
        settings.retention.clone(),
        Arc::clone(clock),
    )?;
    postit_jobs::maintenance::register_job_history_purge(
        &mut registry,
        pool.clone(),
        &settings.jobs,
        Arc::clone(clock),
    )?;
    postit_mail::register(
        &mut registry,
        SendEmailHandler::new(SendEmailDeps {
            pool: pool.clone(),
            ids: Arc::clone(ids),
            mailer: Arc::clone(mailer),
            loaders,
            outbox: outbox.clone(),
            app_url: settings.app.public_url.clone(),
            max_attempts: settings.mail.send_email_max_attempts,
        }),
    )?;
    crate::vault_rotate::register(&mut registry, pool.clone(), vault.clone(), Arc::clone(ids))?;
    postit_media::gc::register(
        &mut registry,
        pool.clone(),
        Arc::clone(&s.media.store),
        &settings.jobs.schedules,
        settings.media.upload_session_ttl,
        Arc::clone(clock),
    )?;
    postit_oauth::jobs::register(&mut registry, accounts.clone(), &settings.jobs.schedules)?;
    postit_publishing::register(&mut registry, publishing.clone(), &settings.jobs.schedules)?;
    postit_contacts::jobs::register(&mut registry, Arc::clone(contacts))?;
    Ok(registry.with_console(console_catalog(settings)))
}

/// The SMTP mailer for `[mail]`, shared by the `send_email` job and the identity-mail webhook.
///
/// # Errors
///
/// Fails on an SMTP config the mailer rejects.
pub fn mailer(settings: &Settings) -> anyhow::Result<Arc<dyn Mailer>> {
    let mailer = SmtpMailer::new(&settings.mail).context("building the SMTP mailer")?;
    Ok(Arc::new(mailer))
}

/// The admin console's metadata for every job type this deployment registers.
#[must_use]
pub fn console_catalog(settings: &Settings) -> ConsoleCatalog {
    let mut catalog = ConsoleCatalog::default();
    postit_jobs::maintenance::console(&mut catalog, &settings.jobs);
    postit_identity::jobs::console(&mut catalog, &settings.jobs.schedules);
    postit_mail::console(&mut catalog);
    crate::vault_rotate::console(&mut catalog);
    postit_media::gc::console(&mut catalog, &settings.jobs.schedules);
    postit_oauth::jobs::console(&mut catalog, &settings.jobs.schedules);
    postit_publishing::console(&mut catalog, &settings.jobs.schedules);
    postit_notify::console(&mut catalog, &settings.jobs.schedules);
    postit_contacts::jobs::console(&mut catalog);
    catalog
}

/// `/ready` for the role: the database always, the JWKS for API roles, the worker for
/// worker roles. Role `all` serves this same check on both ports.
pub struct RoleReadiness {
    /// Database pool probed by the check.
    pub pool: PgPool,
    /// Authenticator whose signing keys must be loaded, for API roles.
    pub auth: Option<Arc<dyn Authenticate>>,
    /// Worker liveness, for worker roles.
    pub worker: Option<WorkerHealth>,
}

#[async_trait]
impl Readiness for RoleReadiness {
    async fn check(&self) -> Result<(), &'static str> {
        sqlx::query("SELECT 1")
            .execute(&self.pool)
            .await
            .map_err(|_| "database")?;
        if self.auth.as_ref().is_some_and(|a| !a.jwks_ready()) {
            return Err("jwks");
        }
        if self.worker.as_ref().is_some_and(|w| !w.is_ready()) {
            return Err("worker");
        }
        Ok(())
    }
}

/// The production id generator.
#[must_use]
pub fn system_ids() -> Arc<dyn IdGenerator> {
    Arc::new(SystemIdGenerator)
}

/// The wall clock, built once by the composition root and handed to every service.
#[must_use]
pub fn system_clock() -> Arc<dyn Clock> {
    Arc::new(SystemClock)
}

/// What the media service is built from, and the views of it other services take.
pub struct Media {
    /// Uploads, serves, signs, and deletes media.
    pub service: postit_media::MediaService,
    /// Reads stored files; agents stream media through it.
    pub store: Arc<postit_media::FsMediaStore>,
    /// Signs public URLs for platforms that fetch media themselves.
    pub host: Arc<postit_media::SignedUrlMediaHost>,
    /// Makes smaller copies of large still images for agents that send them.
    pub shrinker: Arc<dyn postit_core::ImageShrinker>,
}

/// Builds the media service: the storage directory, the probe, the thumbnailer, and the URL
/// signer.
///
/// # Errors
///
/// Fails naming `media.signing_key` when it is unset, and naming `media.storage_root` when the
/// directory cannot be created or written.
pub fn media_service(
    settings: &Settings,
    pool: &PgPool,
    ids: &Arc<dyn IdGenerator>,
    clock: &Arc<dyn Clock>,
) -> anyhow::Result<Media> {
    let m = &settings.media;
    let key = m
        .signing_key
        .as_ref()
        .context("media.signing_key is required (set POSTIT__MEDIA__SIGNING_KEY)")?;
    let store = Arc::new(
        postit_media::FsMediaStore::open_root(&m.storage_root, pool.clone()).with_context(
            || {
                format!(
                    "media.storage_root {} is not usable",
                    m.storage_root.display()
                )
            },
        )?,
    );
    // A writable directory is part of the contract: fail at startup, not on the first upload.
    let check = store.root().join(".write-check");
    std::fs::write(&check, b"ok")
        .and_then(|()| std::fs::remove_file(&check))
        .with_context(|| {
            format!(
                "media.storage_root {} is not writable",
                m.storage_root.display()
            )
        })?;
    // Video cleaning needs `ffmpeg`; without it images still upload and videos are refused.
    let ffmpeg_usable = Command::new(&m.ffmpeg_path)
        .arg("-version")
        .stdin(Stdio::null())
        .stdout(Stdio::null())
        .stderr(Stdio::null())
        .status()
        .is_ok_and(|status| status.success());
    if !ffmpeg_usable {
        tracing::warn!(
            path = %m.ffmpeg_path.display(),
            "media.ffmpeg_path cannot be run; video uploads are refused"
        );
    }
    let base = m
        .public_base_url
        .clone()
        .unwrap_or_else(|| settings.server.public_url.clone());
    let signer = Arc::new(postit_media::UrlSigner::new(key.expose().as_bytes(), base));
    #[cfg(feature = "ffprobe")]
    let probe: Arc<dyn postit_core::MediaProbe> =
        Arc::new(postit_media::FfprobeProbe::new(m.ffprobe_path.clone()));
    #[cfg(not(feature = "ffprobe"))]
    let probe: Arc<dyn postit_core::MediaProbe> = Arc::new(postit_media::NativeProbe);
    let host = Arc::new(postit_media::SignedUrlMediaHost::new(
        Arc::clone(&signer),
        Arc::clone(clock),
    ));
    let service = postit_media::MediaService::new(postit_media::MediaServiceDeps {
        pool: pool.clone(),
        store: Arc::clone(&store),
        probe,
        thumbnailer: postit_media::Thumbnailer::new(m.thumbnail_max_pixels, m.ffmpeg_path.clone()),
        signer,
        clock: Arc::clone(clock),
        ids: Arc::clone(ids),
        settings: m.clone(),
    });
    let shrinker: Arc<dyn postit_core::ImageShrinker> = Arc::new(postit_media::Shrinker::new(
        Arc::clone(&store),
        m.shrink_max_pixels,
    ));
    Ok(Media {
        service,
        store,
        host,
        shrinker,
    })
}

/// The AI drafter. Providers are called through the public client, whose address policy
/// refuses private endpoints unless `ai.allow_private_endpoints`. Media reaches the model as
/// stills downscaled under the thumbnailer's pixel limit and, with the `ffprobe` feature, video
/// frames cut by the configured `ffmpeg`.
///
/// # Errors
///
/// Fails when the public HTTP client cannot be built.
#[cfg(feature = "ai")]
pub fn drafter(
    settings: &Settings,
    pool: &PgPool,
    vault: &Vault,
    agents: Arc<AgentRegistry>,
    media: &Media,
    ids: &Arc<dyn IdGenerator>,
    clock: &Arc<dyn Clock>,
) -> anyhow::Result<postit_drafter::DrafterService> {
    let client = postit_http::build_public_client(
        &settings.http,
        postit_http::AddressPolicy {
            allow_private: settings.ai.allow_private_endpoints,
        },
    )
    .context("building the AI HTTP client")?;
    #[cfg(feature = "ffprobe")]
    let ffmpeg = Some(settings.media.ffmpeg_path.clone());
    #[cfg(not(feature = "ffprobe"))]
    let ffmpeg = None;
    let frames = postit_media::MediaFrames::new(
        Arc::clone(&media.store),
        settings.media.thumbnail_max_pixels,
        ffmpeg,
    );
    postit_drafter::DrafterService::new(postit_drafter::DrafterDeps {
        pool: pool.clone(),
        vault: Arc::new(vault.clone()),
        clock: Arc::clone(clock),
        ids: Arc::clone(ids),
        registry: agents,
        frames: Arc::new(frames),
        factory: Arc::new(postit_drafter::HttpProviderFactory::new(client)),
        settings: settings.ai.clone(),
    })
    .context("deriving the AI prompt hash key")
}

/// The deployment's VAPID keys; `None` with push off.
///
/// # Errors
///
/// Fails naming `push.vapid_private_key` when push is on and the key is not a P-256 private
/// key; the message never holds the key.
pub fn vapid_keys(settings: &Settings) -> anyhow::Result<Option<Arc<VapidKeys>>> {
    Ok(VapidKeys::from_settings(&settings.push)?.map(Arc::new))
}

/// The `push_send` handler. It sends through the public client, so the outbound address
/// policy refuses private endpoints unless `push.allow_private_endpoints`.
///
/// # Errors
///
/// Fails when the public HTTP client cannot be built.
pub fn push_sender(
    settings: &Settings,
    pool: &PgPool,
    vault: &Vault,
    keys: &Option<Arc<VapidKeys>>,
    clock: &Arc<dyn Clock>,
) -> anyhow::Result<PushSender> {
    let client = postit_http::build_public_client(
        &settings.http,
        postit_http::AddressPolicy {
            allow_private: settings.push.allow_private_endpoints,
        },
    )
    .context("building the push HTTP client")?;
    Ok(PushSender::new(PushSenderDeps {
        pool: pool.clone(),
        vault: vault.clone(),
        keys: keys.clone(),
        client,
        clock: Arc::clone(clock),
    }))
}

/// The VAPID key and push device routes' service.
#[must_use]
pub fn push_endpoints(
    settings: &Settings,
    pool: &PgPool,
    vault: &Vault,
    keys: &Option<Arc<VapidKeys>>,
    ids: &Arc<dyn IdGenerator>,
) -> PushEndpoints {
    PushEndpoints::new(PushEndpointsDeps {
        pool: pool.clone(),
        vault: vault.clone(),
        ids: Arc::clone(ids),
        keys: keys.clone(),
        allow_private: settings.push.allow_private_endpoints,
    })
}

/// The one `Notifier` every service shares; it records in the caller's transaction.
#[must_use]
pub fn notifier(
    settings: &Settings,
    ids: &Arc<dyn postit_core::IdGenerator>,
    clock: &Arc<dyn postit_core::Clock>,
    jobs: &JobQueue,
    outbox: &MailOutbox,
) -> Notifier {
    Notifier::new(NotifierDeps {
        ids: Arc::clone(ids),
        clock: Arc::clone(clock),
        queue: jobs.clone(),
        outbox: outbox.clone(),
        push_enabled: settings.push.enabled,
    })
}

/// The inputs of [`publishing`].
pub struct PublishingParts<'a> {
    /// The deployment's settings.
    pub settings: &'a Settings,
    /// The database.
    pub pool: &'a PgPool,
    /// Binds platform clients to accounts.
    pub accounts: &'a postit_oauth::AccountService,
    /// Resolves media for requests.
    pub media: &'a Media,
    /// Records notifications.
    pub notifier: &'a Notifier,
    /// Enqueues the engine's jobs.
    pub jobs: &'a JobQueue,
    /// New row IDs.
    pub ids: &'a Arc<dyn IdGenerator>,
    /// The time source.
    pub clock: &'a Arc<dyn Clock>,
    /// Canceled at shutdown so a running delivery stops at its next safe point.
    pub shutdown: tokio_util::sync::CancellationToken,
    /// The platforms whose agents this build includes.
    pub compiled_platforms: Vec<postit_core::PlatformId>,
}

/// The contact service, built once and shared by the API and worker roles. Address hashes use
/// `email.hash_key`.
///
/// # Errors
///
/// Fails naming `email.hash_key` when it is unset.
pub fn contacts(
    settings: &Settings,
    pool: &PgPool,
    ids: &Arc<dyn IdGenerator>,
    clock: &Arc<dyn Clock>,
    jobs: &JobQueue,
) -> anyhow::Result<postit_contacts::ContactService> {
    let key = settings
        .email
        .hash_key
        .as_ref()
        .context("email.hash_key is required (set POSTIT__EMAIL__HASH_KEY)")?;
    Ok(postit_contacts::ContactService::new(
        postit_contacts::ContactsDeps {
            pool: pool.clone(),
            clock: Arc::clone(clock),
            ids: Arc::clone(ids),
            queue: jobs.clone(),
            hash_key: secrecy::SecretSlice::from(key.expose().as_bytes().to_vec()),
            settings: settings.contacts.clone(),
        },
    ))
}

/// The publishing engine, built once and shared by the API and worker roles.
#[must_use]
pub fn publishing(parts: PublishingParts<'_>) -> postit_publishing::PublishingService {
    postit_publishing::PublishingService::new(postit_publishing::PublishingDeps {
        pool: parts.pool.clone(),
        accounts: parts.accounts.clone(),
        media: parts.media.service.clone(),
        notifier: parts.notifier.clone(),
        queue: parts.jobs.clone(),
        ids: Arc::clone(parts.ids),
        clock: Arc::clone(parts.clock),
        settings: parts.settings.publishing.clone(),
        shutdown: parts.shutdown,
        compiled_platforms: parts.compiled_platforms,
        email_batch_size: parts.settings.email.batch_size,
        email_image_ttl: parts.settings.email.image_url_ttl,
    })
}

/// The user deletion steps, in the order the `delete_user` job runs them: publishing first,
/// which stops the user's deliveries, deletes their natively scheduled uploads while the
/// credentials still work, and asks for a retry while a worker still holds one; then oauth,
/// which revokes the grants; then media, which removes the files no delivery reads any more.
#[must_use]
pub fn deletion_steps(
    publishing: &postit_publishing::PublishingService,
    accounts: &postit_oauth::AccountService,
    media: &Media,
) -> Vec<Arc<dyn postit_identity::deletion::UserDeletionStep>> {
    vec![
        Arc::new(postit_publishing::PublishingDeletionStep::new(
            publishing.clone(),
        )),
        Arc::new(postit_oauth::OAuthDeletionStep::new(accounts.clone())),
        Arc::new(postit_media::MediaDeletionStep::new(Arc::clone(
            &media.store,
        ))),
    ]
}

/// `accounts` with the publishing engine's disconnect hook, which deletes an account's
/// natively scheduled uploads before it is disconnected. The engine itself holds the service
/// without the hook: it never disconnects.
#[must_use]
pub fn with_disconnect_hook(
    accounts: &postit_oauth::AccountService,
    publishing: &postit_publishing::PublishingService,
) -> postit_oauth::AccountService {
    accounts.with_disconnect_hook(Arc::new(postit_publishing::PublishingDisconnect::new(
        publishing.clone(),
    )))
}
