//! The Discord webhook URL and token never reach a log line, `deliveries.last_error`, or
//! `delivery_attempts`. The log capture is thread-local and a callsite's interest is cached
//! process-wide, so this test lives in its own binary, on `sqlx::test`'s current-thread runtime.
#![allow(clippy::unwrap_used, clippy::expect_used, clippy::panic)]

mod campaign;

use std::sync::Arc;
use std::time::Duration;

use postit_agent_discord::{DiscordAgent, DiscordConfig};
use postit_config::{Environment, Settings};
use postit_core::{AgentRegistry, PlatformId, PostId, PostKind, PostVersion, UserId};
use postit_data::OwnerScope;
use postit_data::app_settings::AppSettingsRepo;
use postit_data::audit::AuditContext;
use postit_data::platforms::PlatformRepo;
use postit_data::posts::{NewPost, PostRepo};
use postit_data::publishing::Dispatch;
use postit_data::testkit::seed_user;
use postit_http::testkit::leak::{LogCapture, assert_no_leak};
use postit_jobs::JobQueue;
use postit_mail::MailOutbox;
use postit_oauth::AccountService;
use postit_publishing::{PublishDelivery, PublishInput, PublishingService, run_publish};
use postit_server::compose;
use serde_json::{Value, json};
use sqlx::PgPool;
use url::Url;
use uuid::Uuid;
use wiremock::matchers::{method, path};
use wiremock::{Mock, MockServer, ResponseTemplate};

const ID: &str = "123456789012345678";
const TOKEN: &str = "secret_token_0123456789";
const CHANNEL: &str = "987654321098765432";
const GUILD: &str = "111111111111111111";

fn url() -> String {
    format!("https://discord.com/api/webhooks/{ID}/{TOKEN}")
}

fn webhook_path() -> String {
    format!("/webhooks/{ID}/{TOKEN}")
}

async fn mount(server: &MockServer, post_template: ResponseTemplate) {
    Mock::given(method("GET"))
        .and(path(webhook_path()))
        .respond_with(ResponseTemplate::new(200).set_body_json(json!({
            "type": 1, "name": "General", "channel_id": CHANNEL, "guild_id": GUILD
        })))
        .mount(server)
        .await;
    Mock::given(method("POST"))
        .and(path(webhook_path()))
        .respond_with(post_template)
        .mount(server)
        .await;
}

struct Fx {
    pool: PgPool,
    accounts: AccountService,
    publishing: PublishingService,
    scope: OwnerScope,
    owner: UserId,
    _dir: tempfile::TempDir,
    _media: tempfile::TempDir,
}

async fn fixture(pool: &PgPool, api_base: &str) -> Fx {
    let media_dir = tempfile::tempdir().unwrap();
    let dir = campaign::config_dir(media_dir.path());
    let settings: Settings = campaign::settings(&dir);
    let mut agents = AgentRegistry::new();
    agents
        .register(Arc::new(DiscordAgent::new(DiscordConfig {
            api_base: Url::parse(api_base).unwrap(),
            public_url: Url::parse("https://api.example.com/").unwrap(),
            upload_timeout: Duration::from_secs(30),
        })))
        .unwrap();
    PlatformRepo::upsert_registered(
        pool,
        &[(PlatformId::new("discord").unwrap(), "Discord".to_owned())],
    )
    .await
    .unwrap();
    let configs = postit_server::platforms::resolve_platform_configs(&settings, &agents).unwrap();
    let ids = compose::system_ids();
    let clock = compose::system_clock();
    let media = compose::media_service(&settings, pool, &ids, &clock).unwrap();
    let http = postit_http::build_client(&settings.http).unwrap();
    let vault = postit_vault::Vault::from_settings(&settings.vault).unwrap();
    let jobs = JobQueue::new(pool.clone(), Arc::clone(&ids), Arc::clone(&clock));
    let outbox = MailOutbox::new(jobs.clone());
    let notifier = compose::notifier(&settings, &ids, &clock, &jobs, &outbox);
    let accounts = compose::account_service(
        &settings,
        Environment::Development,
        pool,
        &http,
        &vault,
        Arc::new(postit_oauth::PlatformCatalog::new(agents, configs)),
        (
            Arc::clone(&media.store) as Arc<dyn postit_core::MediaStore>,
            Arc::clone(&media.host) as Arc<dyn postit_core::MediaHost>,
        ),
        &compose::email_links(&settings).unwrap(),
        &notifier,
        &jobs,
        &ids,
        &clock,
    )
    .unwrap();
    {
        let mut conn = pool.acquire().await.unwrap();
        AppSettingsRepo::seed_defaults(&mut conn, true)
            .await
            .unwrap();
    }
    let owner = seed_user(pool, "active").await;
    let publishing = compose::publishing(compose::PublishingParts {
        settings: &settings,
        pool,
        accounts: &accounts,
        media: &media,
        notifier: &notifier,
        jobs: &jobs,
        ids: &ids,
        clock: &clock,
        shutdown: tokio_util::sync::CancellationToken::new(),
        compiled_platforms: vec![PlatformId::new("discord").unwrap()],
    });
    Fx {
        pool: pool.clone(),
        accounts,
        publishing,
        scope: OwnerScope::own(owner),
        owner,
        _dir: dir,
        _media: media_dir,
    }
}

async fn connect(fx: &Fx) -> postit_core::AccountId {
    let Value::Object(values) = json!({"webhook_url": url()}) else {
        unreachable!()
    };
    let check = fx
        .accounts
        .start_credentials(&fx.scope, &PlatformId::new("discord").unwrap(), values)
        .await
        .unwrap();
    let confirmed = fx
        .accounts
        .confirm(
            &fx.scope,
            check.pending.unwrap().0.as_str(),
            None,
            AuditContext::default(),
        )
        .await
        .unwrap();
    confirmed.connected[0].0.id
}

async fn publish(fx: &Fx, text: &str, account: postit_core::AccountId) -> Dispatch {
    let post = PostId::from_uuid(Uuid::now_v7());
    let mut tx = fx.pool.begin().await.unwrap();
    PostRepo::create(
        &mut tx,
        &fx.scope,
        NewPost {
            id: post,
            kind: PostKind::Post,
            reply_to: None,
            campaign_id: None,
            text: text.to_owned(),
            link: None,
            tags: vec![],
            disclose_ai_generated: false,
        },
    )
    .await
    .unwrap();
    let locked = PostRepo::lock(&mut tx, &fx.scope, post, None)
        .await
        .unwrap();
    let version = locked.post().version;
    tx.commit().await.unwrap();
    fx.publishing
        .create_job(
            &fx.scope,
            post,
            PublishInput {
                targets: vec![account],
                at: None,
                native_schedule: false,
                dry_run: false,
                confirm: true,
                if_match: PostVersion(version),
            },
            AuditContext::default(),
        )
        .await
        .unwrap()
        .deliveries[0]
}

#[sqlx::test(migrations = "../data/migrations")]
async fn webhook_url_stays_secret(pool: PgPool) {
    let (logs, guard) = LogCapture::install();
    let server = MockServer::start().await;
    mount(
        &server,
        ResponseTemplate::new(200).set_body_json(json!({"id": "555", "channel_id": CHANNEL})),
    )
    .await;
    let fx = fixture(&pool, &server.uri()).await;
    let account = connect(&fx).await;
    let first = publish(&fx, "hello", account).await;
    run_publish(&fx.publishing, PublishDelivery::from(first))
        .await
        .unwrap();

    // A failing publish too: Discord's refusal and the stored error must stay clean.
    server.reset().await;
    mount(
        &server,
        ResponseTemplate::new(401)
            .set_body_json(json!({"code": 0, "message": "401: Unauthorized"})),
    )
    .await;
    let second = publish(&fx, "again", account).await;
    run_publish(&fx.publishing, PublishDelivery::from(second))
        .await
        .unwrap();
    drop(guard);

    let log = logs.text();
    let mut errors = Vec::new();
    for id in [first.delivery, second.delivery] {
        let err: Option<String> =
            sqlx::query_scalar("SELECT last_error::text FROM deliveries WHERE id = $1")
                .bind(id.as_uuid())
                .fetch_one(&pool)
                .await
                .unwrap();
        errors.push(err.unwrap_or_default());
    }
    let attempts: Vec<String> = sqlx::query_scalar(
        "SELECT row_to_json(a)::text FROM delivery_attempts a \
         JOIN deliveries d ON d.id = a.delivery_id WHERE d.owner_id = $1",
    )
    .bind(fx.owner.as_uuid())
    .fetch_all(&pool)
    .await
    .unwrap();
    assert!(!log.is_empty(), "tracing capture recorded nothing");
    assert!(!attempts.is_empty(), "expected delivery attempt rows");
    let mut outputs: Vec<(&str, &str)> = vec![("the captured log", log.as_str())];
    for err in &errors {
        outputs.push(("a delivery's last_error", err.as_str()));
    }
    for attempt in &attempts {
        outputs.push(("a delivery attempt", attempt.as_str()));
    }
    assert_no_leak(&[TOKEN, &url()], &outputs);
}
