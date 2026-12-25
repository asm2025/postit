//! Discord through the engine: an account connected through `AccountService`, posts created
//! and published through `PublishingService`, real files in the real media store, against a
//! fake Discord webhook API.
#![allow(
    clippy::unwrap_used,
    clippy::expect_used,
    clippy::panic,
    clippy::needless_pass_by_value
)]

mod campaign;

use std::sync::Arc;
use std::time::Duration;

use bytes::Bytes;
use chrono::{DateTime, Utc};
use futures::StreamExt;
use postit_agent_discord::{DiscordAgent, DiscordConfig};
use postit_config::{Environment, Settings};
use postit_core::{
    AccountId, AgentRegistry, MediaAssetId, PlatformId, PostId, PostKind, PostVersion, UserId,
};
use postit_data::OwnerScope;
use postit_data::app_settings::AppSettingsRepo;
use postit_data::audit::AuditContext;
use postit_data::platforms::PlatformRepo;
use postit_data::posts::{NewPost, PostMediaItem, PostRepo};
use postit_data::publishing::Dispatch;
use postit_data::testkit::seed_user;
use postit_jobs::JobQueue;
use postit_mail::MailOutbox;
use postit_oauth::AccountService;
use postit_publishing::sweep::run_sweep;
use postit_publishing::{PublishDelivery, PublishInput, PublishingService, run_publish};
use postit_server::compose;
use serde_json::{Value, json};
use sqlx::PgPool;
use url::Url;
use uuid::Uuid;
use wiremock::matchers::{method, path};
use wiremock::{Mock, MockServer, Request, ResponseTemplate};

const ID: &str = "123456789012345678";
const OLD_TOKEN: &str = "oldtoken_0123456789";
const NEW_TOKEN: &str = "newtoken_0123456789";
const CHANNEL: &str = "987654321098765432";
const GUILD: &str = "111111111111111111";

fn discord() -> PlatformId {
    PlatformId::new("discord").unwrap()
}

fn webhook_url(token: &str) -> String {
    format!("https://discord.com/api/webhooks/{ID}/{token}")
}

fn webhook_path(token: &str) -> String {
    format!("/webhooks/{ID}/{token}")
}

fn info(channel: &str) -> Value {
    json!({"type": 1, "name": "General", "channel_id": channel, "guild_id": GUILD})
}

fn message(id: &str) -> Value {
    json!({"id": id, "channel_id": CHANNEL})
}

fn png(shade: u8) -> Vec<u8> {
    let img = image::RgbaImage::from_pixel(40, 20, image::Rgba([shade, 200, 30, 255]));
    let mut out = std::io::Cursor::new(Vec::new());
    img.write_to(&mut out, image::ImageFormat::Png).unwrap();
    out.into_inner()
}

fn position(body: &[u8], file: &[u8]) -> usize {
    body.windows(file.len())
        .position(|window| window == file)
        .expect("the whole file is in the request")
}

async fn mount_get(server: &MockServer, token: &str, template: ResponseTemplate) {
    Mock::given(method("GET"))
        .and(path(webhook_path(token)))
        .respond_with(template)
        .mount(server)
        .await;
}

async fn mount_post(server: &MockServer, token: &str, template: ResponseTemplate) {
    Mock::given(method("POST"))
        .and(path(webhook_path(token)))
        .respond_with(template)
        .mount(server)
        .await;
}

async fn api(server: &MockServer) {
    mount_get(
        server,
        OLD_TOKEN,
        ResponseTemplate::new(200).set_body_json(info(CHANNEL)),
    )
    .await;
}

async fn requests(server: &MockServer, token: &str, method_name: &str) -> Vec<Request> {
    let want = webhook_path(token);
    server
        .received_requests()
        .await
        .unwrap()
        .into_iter()
        .filter(|r| r.method.as_str() == method_name && r.url.path() == want)
        .collect()
}

struct Fx {
    pool: PgPool,
    accounts: AccountService,
    publishing: PublishingService,
    media: compose::Media,
    scope: OwnerScope,
    _dir: tempfile::TempDir,
    _media: tempfile::TempDir,
}

async fn fixture(pool: &PgPool, api_base: &str, owner: Option<UserId>) -> Fx {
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
    let registered = vec![(discord(), "Discord".to_owned())];
    PlatformRepo::upsert_registered(pool, &registered)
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
    let owner = match owner {
        Some(owner) => owner,
        None => seed_user(pool, "active").await,
    };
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
        compiled_platforms: vec![discord()],
    });
    Fx {
        pool: pool.clone(),
        accounts,
        publishing,
        media,
        scope: OwnerScope::own(owner),
        _dir: dir,
        _media: media_dir,
    }
}

impl Fx {
    /// Connects one Discord webhook through check then confirm, returning its account.
    async fn connect(&self, url: &str) -> AccountId {
        let Value::Object(values) = json!({"webhook_url": url}) else {
            unreachable!()
        };
        let check = self
            .accounts
            .start_credentials(&self.scope, &discord(), values)
            .await
            .unwrap();
        let confirmed = self
            .accounts
            .confirm(
                &self.scope,
                check.pending.unwrap().0.as_str(),
                None,
                AuditContext::default(),
            )
            .await
            .unwrap();
        confirmed.connected[0].0.id
    }

    async fn upload(&self, name: &str, shade: u8) -> MediaAssetId {
        let bytes = png(shade);
        let stream =
            futures::stream::iter(vec![Ok::<_, std::io::Error>(Bytes::from(bytes.clone()))])
                .boxed();
        self.media
            .service
            .upload(&self.scope, name, bytes.len() as u64, stream)
            .await
            .unwrap()
            .id
    }

    async fn publish_job(
        &self,
        text: &str,
        media: &[MediaAssetId],
        accounts: &[AccountId],
    ) -> Vec<Dispatch> {
        let post = PostId::from_uuid(Uuid::now_v7());
        let mut tx = self.pool.begin().await.unwrap();
        PostRepo::create(
            &mut tx,
            &self.scope,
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
        let locked = PostRepo::lock(&mut tx, &self.scope, post, None)
            .await
            .unwrap();
        let mut version = locked.post().version;
        if !media.is_empty() {
            let items: Vec<PostMediaItem> = media
                .iter()
                .enumerate()
                .map(|(i, id)| PostMediaItem {
                    media_id: *id,
                    position: i32::try_from(i).unwrap(),
                    alt_text: None,
                })
                .collect();
            PostRepo::set_media(&mut tx, &locked, &items).await.unwrap();
            version += 1;
        }
        tx.commit().await.unwrap();
        self.publishing
            .create_job(
                &self.scope,
                post,
                PublishInput {
                    targets: accounts.to_vec(),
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
            .deliveries
    }

    async fn run(&self, dispatch: Dispatch) {
        run_publish(&self.publishing, PublishDelivery::from(dispatch))
            .await
            .unwrap();
    }

    async fn delivery(&self, dispatch: Dispatch) -> (String, Option<String>, Option<String>) {
        sqlx::query_as("SELECT state, parked_reason, remote_url FROM deliveries WHERE id = $1")
            .bind(dispatch.delivery.as_uuid())
            .fetch_one(&self.pool)
            .await
            .unwrap()
    }

    async fn account_status(&self, account: AccountId) -> (String, String) {
        sqlx::query_as(
            "SELECT a.status, g.status FROM connected_accounts a \
             JOIN account_grants g ON g.id = a.grant_id WHERE a.id = $1",
        )
        .bind(account.as_uuid())
        .fetch_one(&self.pool)
        .await
        .unwrap()
    }
}

#[sqlx::test(migrations = "../data/migrations")]
async fn text_post_reaches_the_channel(pool: PgPool) {
    let server = MockServer::start().await;
    api(&server).await;
    mount_post(
        &server,
        OLD_TOKEN,
        ResponseTemplate::new(200).set_body_json(message("555")),
    )
    .await;
    let fx = fixture(&pool, &server.uri(), None).await;
    let accounts = vec![fx.connect(&webhook_url(OLD_TOKEN)).await];

    let dispatch = fx.publish_job("Fresh bread today", &[], &accounts).await[0];
    fx.run(dispatch).await;

    let (state, _, url) = fx.delivery(dispatch).await;
    assert_eq!(state, "published");
    assert_eq!(
        url.as_deref(),
        Some(format!("https://discord.com/channels/{GUILD}/{CHANNEL}/555").as_str())
    );
    assert_eq!(requests(&server, OLD_TOKEN, "GET").await.len(), 2);
    let posts = requests(&server, OLD_TOKEN, "POST").await;
    assert_eq!(posts.len(), 1);
    assert_eq!(posts[0].url.query(), Some("wait=true"));
    let body: Value = serde_json::from_slice(&posts[0].body).unwrap();
    assert_eq!(body["content"], "Fresh bread today");
    assert_eq!(body["allowed_mentions"], json!({"parse": []}));
}

#[sqlx::test(migrations = "../data/migrations")]
async fn two_images_are_read_from_the_real_store(pool: PgPool) {
    let server = MockServer::start().await;
    api(&server).await;
    mount_post(
        &server,
        OLD_TOKEN,
        ResponseTemplate::new(200).set_body_json(message("556")),
    )
    .await;
    let fx = fixture(&pool, &server.uri(), None).await;
    let accounts = vec![fx.connect(&webhook_url(OLD_TOKEN)).await];
    let first = fx.upload("one.png", 10).await;
    let second = fx.upload("two.png", 120).await;

    let dispatch = fx
        .publish_job("Two pictures", &[first, second], &accounts)
        .await[0];
    fx.run(dispatch).await;

    assert_eq!(fx.delivery(dispatch).await.0, "published");
    let posts = requests(&server, OLD_TOKEN, "POST").await;
    assert_eq!(posts.len(), 1);
    let body = &posts[0].body;
    let text = String::from_utf8_lossy(body).into_owned();
    for part in [
        "payload_json",
        "files[0]",
        "files[1]",
        "file0.png",
        "file1.png",
    ] {
        assert!(text.contains(part), "{part}");
    }
    assert!(position(body, &png(10)) < position(body, &png(120)));
}

#[sqlx::test(migrations = "../data/migrations")]
async fn rate_limit_waits(pool: PgPool) {
    let server = MockServer::start().await;
    api(&server).await;
    mount_post(
        &server,
        OLD_TOKEN,
        ResponseTemplate::new(429).insert_header("Retry-After", "30"),
    )
    .await;
    let fx = fixture(&pool, &server.uri(), None).await;
    let accounts = vec![fx.connect(&webhook_url(OLD_TOKEN)).await];
    let before = Utc::now();
    let dispatch = fx.publish_job("Wait a while", &[], &accounts).await[0];
    fx.run(dispatch).await;

    let (state, reason, _) = fx.delivery(dispatch).await;
    assert_eq!(state, "pending");
    assert!(reason.is_none());
    let next: Option<DateTime<Utc>> =
        sqlx::query_scalar("SELECT next_attempt_at FROM deliveries WHERE id = $1")
            .bind(dispatch.delivery.as_uuid())
            .fetch_one(&pool)
            .await
            .unwrap();
    let next = next.expect("a retry time");
    assert!(
        next >= before + chrono::Duration::seconds(29),
        "next attempt at {next}, before {before}"
    );
}

#[sqlx::test(migrations = "../data/migrations")]
async fn lost_answer_parks_unresolvable(pool: PgPool) {
    let server = MockServer::start().await;
    api(&server).await;
    mount_post(
        &server,
        OLD_TOKEN,
        postit_agent_kit::testkit::responders::dropped(),
    )
    .await;
    let fx = fixture(&pool, &server.uri(), None).await;
    let accounts = vec![fx.connect(&webhook_url(OLD_TOKEN)).await];

    let dispatch = fx.publish_job("Maybe posted", &[], &accounts).await[0];
    fx.run(dispatch).await;
    assert_eq!(fx.delivery(dispatch).await.0, "outcome_unknown");
    postit_publishing::reconcile::run_reconcile(&fx.publishing, dispatch.into())
        .await
        .unwrap();
    let (state, reason, _) = fx.delivery(dispatch).await;
    assert_eq!(
        (state.as_str(), reason.as_deref()),
        ("parked", Some("outcome_unresolvable"))
    );
    assert_eq!(requests(&server, OLD_TOKEN, "POST").await.len(), 1);

    run_sweep(&fx.publishing).await.unwrap();
    assert_eq!(requests(&server, OLD_TOKEN, "POST").await.len(), 1);
}

#[sqlx::test(migrations = "../data/migrations")]
async fn replaced_webhook_resumes_the_post(pool: PgPool) {
    let server = MockServer::start().await;
    api(&server).await;
    mount_post(
        &server,
        OLD_TOKEN,
        ResponseTemplate::new(404)
            .set_body_json(json!({"code": 10015, "message": "Unknown Webhook"})),
    )
    .await;
    let fx = fixture(&pool, &server.uri(), None).await;
    let account = fx.connect(&webhook_url(OLD_TOKEN)).await;

    let dispatch = fx.publish_job("Fresh bread today", &[], &[account]).await[0];
    fx.run(dispatch).await;
    let (state, reason, _) = fx.delivery(dispatch).await;
    assert_eq!(
        (state.as_str(), reason.as_deref()),
        ("parked", Some("account_needs_reconnect"))
    );

    // A new webhook for the same channel returns the same account.
    mount_get(
        &server,
        NEW_TOKEN,
        ResponseTemplate::new(200).set_body_json(info(CHANNEL)),
    )
    .await;
    mount_post(
        &server,
        NEW_TOKEN,
        ResponseTemplate::new(200).set_body_json(message("777")),
    )
    .await;
    let same = fx.connect(&webhook_url(NEW_TOKEN)).await;
    assert_eq!(same, account, "same channel ID, same account");
    assert_eq!(fx.account_status(account).await.0, "active");

    let report = run_sweep(&fx.publishing).await.unwrap();
    assert_eq!(report.unparked, 1);
    assert_eq!(fx.delivery(dispatch).await.0, "pending");
    let generation: i32 = sqlx::query_scalar("SELECT dispatch_gen FROM deliveries WHERE id = $1")
        .bind(dispatch.delivery.as_uuid())
        .fetch_one(&pool)
        .await
        .unwrap();
    run_publish(
        &fx.publishing,
        PublishDelivery {
            delivery: dispatch.delivery.as_uuid(),
            dispatch_gen: generation,
        },
    )
    .await
    .unwrap();

    let (state, _, url) = fx.delivery(dispatch).await;
    assert_eq!(state, "published");
    assert_eq!(
        url.as_deref(),
        Some(format!("https://discord.com/channels/{GUILD}/{CHANNEL}/777").as_str())
    );
    assert_eq!(requests(&server, OLD_TOKEN, "POST").await.len(), 1);
    assert_eq!(requests(&server, NEW_TOKEN, "POST").await.len(), 1);
}
