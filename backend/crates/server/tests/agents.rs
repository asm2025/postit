//! The compiled-in agents and the production guard for the mock agent.
#![allow(clippy::unwrap_used, clippy::expect_used, clippy::panic)]
use std::collections::BTreeSet;
use std::path::{Path, PathBuf};
use std::sync::{Arc, Mutex};

use async_trait::async_trait;
use postit_config::{Environment, Settings, load_with};
use postit_core::{
    Agent, AgentClient, AgentContext, AgentDescriptor, AgentError, AgentKind, Capability,
    ConnectMethod, CredentialCheckContext, CredentialFields, Discovered, FormatId, FormatSpec,
    MediaRules, OptionsSchema, PlatformId, TextMeasure, TextRules,
};
use postit_jobs::JobQueue;
use postit_mail::MailOutbox;
use postit_server::compose::{agent_registry, refuse_mock_in_production};
use sqlx::PgPool;

fn config_dir() -> PathBuf {
    Path::new(env!("CARGO_MANIFEST_DIR")).join("../../config")
}

fn development() -> Settings {
    let vars = [
        ("POSTIT__DATABASE__USERNAME", "unused"),
        ("POSTIT__DATABASE__PASSWORD", "unused"),
        ("POSTIT__AUDIT__PSEUDONYM_KEY", "agents-test-key"),
        (
            "POSTIT__IDENTITY_MAIL__SIGNING_KEY",
            "identity-mail-test-key-0123456789",
        ),
        (
            "POSTIT__PUSH__VAPID_PRIVATE_KEY",
            "yfWPiYE-n46HLnH0KqZOF1fJJU3MYrct3AELtAQ-oRw",
        ),
    ];
    load_with(
        Environment::Development,
        &config_dir(),
        vars.into_iter().map(|(k, v)| (k.to_owned(), v.to_owned())),
    )
    .unwrap()
}

/// The shipped production config with every value a deployment must supply.
fn production() -> Settings {
    let vars = [
        ("POSTIT__DATABASE__USERNAME", "postgres"),
        ("POSTIT__DATABASE__PASSWORD", "db-password"),
        (
            "POSTIT__AUDIT__PSEUDONYM_KEY",
            "0123456789abcdef0123456789abcdef",
        ),
        (
            "POSTIT__VAULT__KEYS__1",
            "vault-key-0123456789abcdef0123456789abcdef",
        ),
        (
            "POSTIT__MEDIA__SIGNING_KEY",
            "media-key-0123456789abcdef0123456789abcdef",
        ),
        (
            "POSTIT__EMAIL__SIGNING_KEY",
            "email-key-0123456789abcdef0123456789abcdef",
        ),
        (
            "POSTIT__EMAIL__HASH_KEY",
            "email-hash-key-0123456789abcdef0123456789",
        ),
        ("POSTIT__AUTH__OIDC__ISSUER", "https://auth.example.com"),
        ("POSTIT__AUTH__OIDC__AUDIENCES", "[\"postit\"]"),
        ("POSTIT__MAIL__FROM_ADDRESS", "postit <noreply@example.com>"),
        ("POSTIT__MAIL__SMTP__HOST", "smtp.example.com"),
        ("POSTIT__SERVER__PUBLIC_URL", "https://api.example.com"),
        ("POSTIT__SERVER__WEB__ROOT", "/srv/web"),
        ("POSTIT__APP__PUBLIC_URL", "https://app.example.com"),
        (
            "POSTIT__CORS__ALLOWED_ORIGINS",
            "[\"https://app.example.com\"]",
        ),
    ];
    load_with(
        Environment::Production,
        &config_dir(),
        vars.into_iter().map(|(k, v)| (k.to_owned(), v.to_owned())),
    )
    .unwrap()
}

#[test]
fn bluesky_is_registered() {
    let registry = agent_registry(&development()).unwrap();
    let bluesky = registry
        .get(&PlatformId::new("bluesky").unwrap())
        .expect("the Bluesky agent is registered");
    assert_eq!(bluesky.descriptor().kind, AgentKind::Broadcast);
}

#[test]
fn mastodon_is_registered() {
    let registry = agent_registry(&development()).unwrap();
    let mastodon = registry
        .get(&PlatformId::new("mastodon").unwrap())
        .expect("the Mastodon agent is registered");
    assert_eq!(mastodon.descriptor().kind, AgentKind::Broadcast);
}

#[test]
fn slack_is_registered() {
    let registry = agent_registry(&development()).unwrap();
    let slack = registry
        .get(&PlatformId::new("slack").unwrap())
        .expect("the Slack agent is registered");
    assert_eq!(slack.descriptor().kind, AgentKind::Broadcast);
}

#[test]
fn discord_is_registered() {
    let registry = agent_registry(&development()).unwrap();
    let discord = registry
        .get(&PlatformId::new("discord").unwrap())
        .expect("the Discord agent is registered");
    assert_eq!(discord.descriptor().kind, AgentKind::Broadcast);
}

#[test]
fn telegram_is_registered() {
    let registry = agent_registry(&development()).unwrap();
    let telegram = registry
        .get(&PlatformId::new("telegram").unwrap())
        .expect("the Telegram agent is registered");
    assert_eq!(telegram.descriptor().kind, AgentKind::Broadcast);
}

#[test]
fn registry_has_the_three_mocks() {
    let registry = agent_registry(&development()).unwrap();
    for id in ["mock", "mock_direct", "mock_oauth"] {
        let id = PlatformId::new(id).unwrap();
        assert!(registry.get(&id).is_some(), "{id} is registered");
    }
}

/// `mock_oauth` connects through the provider this same server serves under `/dev/mock-oauth/`.
#[test]
fn mock_oauth_connects_through_the_development_provider() {
    let settings = development();
    let registry = agent_registry(&settings).unwrap();
    let agent = registry
        .get(&PlatformId::new("mock_oauth").unwrap())
        .expect("registered");
    let ConnectMethod::OAuth(spec) = &agent.descriptor().connect else {
        panic!("mock_oauth connects through OAuth");
    };
    let public = settings.server.public_url.as_str().trim_end_matches('/');
    assert_eq!(
        spec.token_url.as_str(),
        format!("{public}/dev/mock-oauth/token")
    );
    assert_eq!(
        spec.authorize_url.as_str(),
        format!("{public}/dev/mock-oauth/authorize")
    );
}

/// Only the registry: the self dev-dependency compiles the mock into every server test, so
/// `refuse_mock_in_production` would refuse a real production start here.
#[test]
fn registry_for_production_settings_holds_email() {
    let settings = production();
    assert!(!settings.email.allow_private_hosts);
    let registry = agent_registry(&settings).unwrap();
    let email = registry
        .get(&PlatformId::new("email").unwrap())
        .expect("the email agent is registered");
    assert_eq!(email.descriptor().kind, AgentKind::Direct);
}

#[test]
fn production_refuses_mock() {
    let err = refuse_mock_in_production(Environment::Production).unwrap_err();
    assert_eq!(
        err.to_string(),
        "the mock agent is compiled in; production builds must not enable the mock-agent feature"
    );
    assert!(refuse_mock_in_production(Environment::Development).is_ok());
    assert!(refuse_mock_in_production(Environment::Qa).is_ok());
}

fn probe_descriptor(platform: PlatformId) -> AgentDescriptor {
    AgentDescriptor {
        platform,
        display_name: "Probe".to_owned(),
        icon_png: &[0x89, b'P', b'N', b'G'],
        brand_color: "#112233".to_owned(),
        kind: AgentKind::Broadcast,
        connect: ConnectMethod::Credentials(OptionsSchema::empty()),
        formats: vec![FormatSpec {
            id: FormatId::Text,
            text: TextRules {
                measure: TextMeasure::Graphemes,
                max: 500,
                required: true,
                includes_link_and_tags: false,
            },
            media: MediaRules::none(),
            selected_by: None,
        }],
        capabilities: BTreeSet::new(),
        config_schema_version: 1,
        native_schedule: None,
        quota_buckets: Vec::new(),
        options_schema: OptionsSchema::empty(),
        guide: postit_core::ConnectGuide::default(),
    }
}

/// A credentials agent whose only job is to report the policies of the two user-facing HTTP
/// handles it receives from the composed account service.
struct ProbeAgent {
    descriptor: AgentDescriptor,
    observed: Arc<Mutex<Option<(bool, bool)>>>,
}

#[async_trait]
impl Agent for ProbeAgent {
    fn descriptor(&self) -> &AgentDescriptor {
        &self.descriptor
    }

    fn create_client(&self, _ctx: AgentContext) -> Result<Box<dyn AgentClient>, AgentError> {
        Err(AgentError::Unsupported {
            capability: Capability::Commenter,
        })
    }

    async fn verify_credentials(
        &self,
        ctx: &CredentialCheckContext,
        _fields: &CredentialFields,
    ) -> Result<Discovered, AgentError> {
        let user_hosts = postit_agent_kit::public(&ctx.http)?;
        let web_pages = postit_agent_kit::web_pages(&ctx.http)?;
        *self.observed.lock().unwrap() = Some((
            user_hosts.policy().allow_private,
            web_pages.policy().allow_private,
        ));
        Ok(Discovered {
            accounts: Vec::new(),
        })
    }
}

/// `accounts.allow_private_hosts` opens `user_hosts` only; the link-card `web_pages` client
/// stays strict in the real account service composition.
#[sqlx::test(migrations = "../data/migrations")]
async fn setting_opens_user_hosts_only(pool: PgPool) {
    let platform = PlatformId::new("probe").unwrap();
    postit_data::platforms::PlatformRepo::upsert_registered(
        &pool,
        &[(platform.clone(), "Probe".to_owned())],
    )
    .await
    .unwrap();
    let owner = postit_data::testkit::seed_user(&pool, "active").await;
    let scope = postit_data::OwnerScope::own(owner);

    let dir = tempfile::tempdir().unwrap();
    let mut base = development();
    base.media.storage_root = dir.path().join("media");

    for allow_private_hosts in [false, true] {
        let mut settings = base.clone();
        settings.accounts.allow_private_hosts = allow_private_hosts;
        let observed = Arc::new(Mutex::new(None));
        let mut agents = postit_core::AgentRegistry::new();
        agents
            .register(Arc::new(ProbeAgent {
                descriptor: probe_descriptor(platform.clone()),
                observed: Arc::clone(&observed),
            }))
            .unwrap();
        let configs =
            postit_server::platforms::resolve_platform_configs(&settings, &agents).unwrap();
        let catalog = Arc::new(postit_oauth::PlatformCatalog::new(agents, configs));
        let ids = postit_server::compose::system_ids();
        let clock = postit_server::compose::system_clock();
        let media = postit_server::compose::media_service(&settings, &pool, &ids, &clock).unwrap();
        let http = postit_http::build_client(&settings.http).unwrap();
        let vault = postit_vault::Vault::from_settings(&settings.vault).unwrap();
        let jobs = JobQueue::new(pool.clone(), Arc::clone(&ids), Arc::clone(&clock));
        let outbox = MailOutbox::new(jobs.clone());
        let notifier = postit_server::compose::notifier(&settings, &ids, &clock, &jobs, &outbox);
        let links = postit_server::compose::email_links(&settings).unwrap();
        let accounts = postit_server::compose::account_service(
            &settings,
            Environment::Development,
            &pool,
            &http,
            &vault,
            catalog,
            &media,
            &links,
            &notifier,
            &jobs,
            &ids,
            &clock,
        )
        .unwrap();
        accounts
            .start_credentials(&scope, &platform, serde_json::Map::new())
            .await
            .unwrap();
        let (user_private, pages_private) = observed.lock().unwrap().expect("verify ran");
        assert_eq!(
            user_private, allow_private_hosts,
            "user_hosts policy follows accounts.allow_private_hosts"
        );
        assert!(!pages_private, "web_pages stays strict");
    }
}
