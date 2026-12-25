//! The Slack webhook URL and token never reach a log line, `deliveries.last_error`, or
//! `delivery_attempts`. Its own test binary: the log capture's callsite cache is process-wide.
#![allow(clippy::unwrap_used, clippy::expect_used, clippy::panic)]

mod campaign;

use std::sync::Arc;

use postit_agent_slack::{SlackAgent, SlackConfig};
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
use wiremock::{Mock, MockServer, Request, Respond, ResponseTemplate};

const WORKSPACE: &str = "T12345678";
const HOOK: &str = "B12345678";
const TOKEN: &str = "secret_token_abcdefghijklmn";
const CHANNEL: &str = "general";

fn url() -> String {
    format!("https://hooks.slack.com/services/{WORKSPACE}/{HOOK}/{TOKEN}")
}

fn webhook_path() -> String {
    format!("/services/{WORKSPACE}/{HOOK}/{TOKEN}")
}

struct Webhook {
    dead: bool,
}

impl Respond for Webhook {
    fn respond(&self, request: &Request) -> ResponseTemplate {
        if request.body == b"{}" {
            return ResponseTemplate::new(400).set_body_string("no_text");
        }
        if self.dead {
            ResponseTemplate::new(404).set_body_string("no_service")
        } else {
            ResponseTemplate::new(200).set_body_string("ok")
        }
    }
}

async fn mount(server: &MockServer, dead: bool) {
    Mock::given(method("POST"))
        .and(path(webhook_path()))
        .respond_with(Webhook { dead })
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
    let mut settings: Settings = campaign::settings(&dir);
    settings.media.public_base_url = Some(Url::parse("https://media.example.com").unwrap());
    let mut agents = AgentRegistry::new();
    agents
        .register(Arc::new(SlackAgent::new(SlackConfig {
            api_base: Url::parse(api_base).unwrap(),
        })))
        .unwrap();
    PlatformRepo::upsert_registered(
        pool,
        &[(PlatformId::new("slack").unwrap(), "Slack".to_owned())],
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
        compiled_platforms: vec![PlatformId::new("slack").unwrap()],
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
    let Value::Object(values) = json!({"webhook_url": url(), "channel": CHANNEL}) else {
        unreachable!()
    };
    let check = fx
        .accounts
        .start_credentials(&fx.scope, &PlatformId::new("slack").unwrap(), values)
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
    mount(&server, false).await;
    let fx = fixture(&pool, &format!("{}/services/", server.uri())).await;
    let account = connect(&fx).await;
    let first = publish(&fx, "hello", account).await;
    run_publish(&fx.publishing, PublishDelivery::from(first))
        .await
        .unwrap();

    server.reset().await;
    mount(&server, true).await;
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
