//! Slack through the engine: an account connected through `AccountService`, posts created
//! and published through `PublishingService`, real files in the real media store, against a
//! fake Slack webhook.
#![allow(
    clippy::unwrap_used,
    clippy::expect_used,
    clippy::panic,
    clippy::needless_pass_by_value
)]

mod campaign;

use std::sync::Arc;

use bytes::Bytes;
use chrono::{DateTime, Utc};
use futures::StreamExt;
use postit_agent_slack::{SlackAgent, SlackConfig};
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
use postit_publishing::{
    PublishDelivery, PublishInput, PublishingError, PublishingService, run_publish,
};
use postit_server::compose;
use serde_json::{Value, json};
use sqlx::PgPool;
use url::Url;
use uuid::Uuid;
use wiremock::matchers::{method, path};
use wiremock::{Mock, MockServer, Request, Respond, ResponseTemplate};

const WORKSPACE: &str = "T12345678";
const HOOK: &str = "B12345678";
const OLD_TOKEN: &str = "oldtokenabcdefghijklmnopq";
const NEW_TOKEN: &str = "newtokenabcdefghijklmnopq";
const CHANNEL: &str = "general";

fn slack() -> PlatformId {
    PlatformId::new("slack").unwrap()
}

fn webhook_url(token: &str) -> String {
    format!("https://hooks.slack.com/services/{WORKSPACE}/{HOOK}/{token}")
}

fn webhook_path(token: &str) -> String {
    format!("/services/{WORKSPACE}/{HOOK}/{token}")
}

fn png(shade: u8) -> Vec<u8> {
    let img = image::RgbaImage::from_pixel(40, 20, image::Rgba([shade, 200, 30, 255]));
    let mut out = std::io::Cursor::new(Vec::new());
    img.write_to(&mut out, image::ImageFormat::Png).unwrap();
    out.into_inner()
}

enum Publish {
    Ok,
    Dropped,
    Dead,
    RateLimited,
}

struct Webhook(Publish);

impl Respond for Webhook {
    fn respond(&self, request: &Request) -> ResponseTemplate {
        if request.body == b"{}" {
            return ResponseTemplate::new(400).set_body_string("no_text");
        }
        match self.0 {
            Publish::Ok => ResponseTemplate::new(200).set_body_string("ok"),
            Publish::Dropped => postit_agent_kit::testkit::responders::dropped(),
            Publish::Dead => ResponseTemplate::new(404).set_body_string("no_service"),
            Publish::RateLimited => ResponseTemplate::new(429).insert_header("Retry-After", "30"),
        }
    }
}

async fn mount(server: &MockServer, token: &str, publish: Publish) {
    Mock::given(method("POST"))
        .and(path(webhook_path(token)))
        .respond_with(Webhook(publish))
        .mount(server)
        .await;
}

async fn publish_requests(server: &MockServer, token: &str) -> Vec<Request> {
    let want = webhook_path(token);
    server
        .received_requests()
        .await
        .unwrap()
        .into_iter()
        .filter(|r| r.method.as_str() == "POST" && r.url.path() == want && r.body != b"{}")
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

async fn fixture(
    pool: &PgPool,
    api_base: &str,
    media_base: Option<&str>,
    owner: Option<UserId>,
) -> Fx {
    let media_dir = tempfile::tempdir().unwrap();
    let dir = campaign::config_dir(media_dir.path());
    let mut settings: Settings = campaign::settings(&dir);
    if let Some(base) = media_base {
        settings.media.public_base_url = Some(Url::parse(base).unwrap());
    }

    let mut agents = AgentRegistry::new();
    agents
        .register(Arc::new(SlackAgent::new(SlackConfig {
            api_base: Url::parse(api_base).unwrap(),
        })))
        .unwrap();
    let registered = vec![(slack(), "Slack".to_owned())];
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
        compiled_platforms: vec![slack()],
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
    async fn connect(&self, url: &str, channel: &str) -> AccountId {
        let Value::Object(values) = json!({"webhook_url": url, "channel": channel}) else {
            unreachable!()
        };
        let check = self
            .accounts
            .start_credentials(&self.scope, &slack(), values)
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

    async fn try_publish_job(
        &self,
        text: &str,
        media: &[MediaAssetId],
        accounts: &[AccountId],
    ) -> Result<Vec<Dispatch>, PublishingError> {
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
            .map(|created| created.deliveries)
    }

    async fn publish_job(
        &self,
        text: &str,
        media: &[MediaAssetId],
        accounts: &[AccountId],
    ) -> Vec<Dispatch> {
        self.try_publish_job(text, media, accounts).await.unwrap()
    }

    async fn run(&self, dispatch: Dispatch) {
        run_publish(&self.publishing, PublishDelivery::from(dispatch))
            .await
            .unwrap();
    }

    async fn delivery(
        &self,
        dispatch: Dispatch,
    ) -> (String, Option<String>, Option<String>, Option<String>) {
        sqlx::query_as(
            "SELECT state, parked_reason, remote_id, remote_url FROM deliveries WHERE id = $1",
        )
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
async fn text_post_is_published_without_id_or_link(pool: PgPool) {
    let server = MockServer::start().await;
    mount(&server, OLD_TOKEN, Publish::Ok).await;
    let fx = fixture(
        &pool,
        &format!("{}/services/", server.uri()),
        Some("https://media.example.com"),
        None,
    )
    .await;
    let accounts = vec![fx.connect(&webhook_url(OLD_TOKEN), CHANNEL).await];

    let dispatch = fx.publish_job("Fresh bread today", &[], &accounts).await[0];
    fx.run(dispatch).await;

    let (state, _, remote_id, remote_url) = fx.delivery(dispatch).await;
    assert_eq!(state, "published");
    assert_eq!(remote_id, None);
    assert_eq!(remote_url, None);
    let posts = publish_requests(&server, OLD_TOKEN).await;
    assert_eq!(posts.len(), 1);
    let body: Value = serde_json::from_slice(&posts[0].body).unwrap();
    assert_eq!(body["text"], "Fresh bread today");
    assert_eq!(body["unfurl_links"], true);
    assert_eq!(body["unfurl_media"], true);
}

#[sqlx::test(migrations = "../data/migrations")]
async fn image_post_has_signed_block_url(pool: PgPool) {
    let server = MockServer::start().await;
    mount(&server, OLD_TOKEN, Publish::Ok).await;
    let fx = fixture(
        &pool,
        &format!("{}/services/", server.uri()),
        Some("https://media.example.com"),
        None,
    )
    .await;
    let accounts = vec![fx.connect(&webhook_url(OLD_TOKEN), CHANNEL).await];
    let picture = fx.upload("one.png", 10).await;

    let dispatch = fx.publish_job("One picture", &[picture], &accounts).await[0];
    fx.run(dispatch).await;

    assert_eq!(fx.delivery(dispatch).await.0, "published");
    let posts = publish_requests(&server, OLD_TOKEN).await;
    assert_eq!(posts.len(), 1);
    let body: Value = serde_json::from_slice(&posts[0].body).unwrap();
    let blocks = body["blocks"].as_array().unwrap();
    let image = blocks.iter().find(|b| b["type"] == "image").unwrap();
    let url = image["image_url"].as_str().unwrap();
    assert!(url.starts_with("https://media.example.com"), "{url}");
    let section = blocks.iter().find(|b| b["type"] == "section").unwrap();
    assert_eq!(section["text"]["verbatim"], true);
    assert_eq!(section["text"]["text"], "One picture");
}

#[sqlx::test(migrations = "../data/migrations")]
async fn rate_limit_waits(pool: PgPool) {
    let server = MockServer::start().await;
    mount(&server, OLD_TOKEN, Publish::RateLimited).await;
    let fx = fixture(
        &pool,
        &format!("{}/services/", server.uri()),
        Some("https://media.example.com"),
        None,
    )
    .await;
    let accounts = vec![fx.connect(&webhook_url(OLD_TOKEN), CHANNEL).await];
    let before = Utc::now();
    let dispatch = fx.publish_job("Wait a while", &[], &accounts).await[0];
    fx.run(dispatch).await;

    let (state, reason, _, _) = fx.delivery(dispatch).await;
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
    mount(&server, OLD_TOKEN, Publish::Dropped).await;
    let fx = fixture(
        &pool,
        &format!("{}/services/", server.uri()),
        Some("https://media.example.com"),
        None,
    )
    .await;
    let accounts = vec![fx.connect(&webhook_url(OLD_TOKEN), CHANNEL).await];

    let dispatch = fx.publish_job("Maybe posted", &[], &accounts).await[0];
    fx.run(dispatch).await;
    assert_eq!(fx.delivery(dispatch).await.0, "outcome_unknown");
    postit_publishing::reconcile::run_reconcile(&fx.publishing, dispatch.into())
        .await
        .unwrap();
    let (state, reason, _, _) = fx.delivery(dispatch).await;
    assert_eq!(
        (state.as_str(), reason.as_deref()),
        ("parked", Some("outcome_unresolvable"))
    );
    assert_eq!(publish_requests(&server, OLD_TOKEN).await.len(), 1);

    run_sweep(&fx.publishing).await.unwrap();
    assert_eq!(publish_requests(&server, OLD_TOKEN).await.len(), 1);
}

#[sqlx::test(migrations = "../data/migrations")]
async fn replaced_webhook_resumes_the_post(pool: PgPool) {
    let server = MockServer::start().await;
    mount(&server, OLD_TOKEN, Publish::Dead).await;
    let fx = fixture(
        &pool,
        &format!("{}/services/", server.uri()),
        Some("https://media.example.com"),
        None,
    )
    .await;
    let account = fx.connect(&webhook_url(OLD_TOKEN), CHANNEL).await;

    let dispatch = fx.publish_job("Fresh bread today", &[], &[account]).await[0];
    fx.run(dispatch).await;
    let (state, reason, _, _) = fx.delivery(dispatch).await;
    assert_eq!(
        (state.as_str(), reason.as_deref()),
        ("parked", Some("account_needs_reconnect"))
    );

    // A new webhook for the same workspace and channel returns the same account.
    mount(&server, NEW_TOKEN, Publish::Ok).await;
    let same = fx.connect(&webhook_url(NEW_TOKEN), "#General").await;
    assert_eq!(same, account, "same workspace and channel, same account");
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

    let (state, _, remote_id, remote_url) = fx.delivery(dispatch).await;
    assert_eq!(state, "published");
    assert_eq!(remote_id, None);
    assert_eq!(remote_url, None);
    assert_eq!(publish_requests(&server, OLD_TOKEN).await.len(), 1);
    assert_eq!(publish_requests(&server, NEW_TOKEN).await.len(), 1);
}

#[sqlx::test(migrations = "../data/migrations")]
async fn images_are_refused_on_a_private_host(pool: PgPool) {
    let server = MockServer::start().await;
    mount(&server, OLD_TOKEN, Publish::Ok).await;
    let fx = fixture(
        &pool,
        &format!("{}/services/", server.uri()),
        Some("https://postit.local"),
        None,
    )
    .await;
    let accounts = vec![fx.connect(&webhook_url(OLD_TOKEN), CHANNEL).await];
    let picture = fx.upload("one.png", 10).await;

    let Err(PublishingError::ValidationFailed(violations)) = fx
        .try_publish_job("One picture", &[picture], &accounts)
        .await
    else {
        panic!("a private media host must be refused");
    };
    assert!(
        violations
            .iter()
            .any(|v| v.code == postit_core::ViolationCode::AgentRule
                && v.path.as_deref() == Some("media")),
        "{violations:?}"
    );
    let text = fx
        .try_publish_job("No images", &[], &accounts)
        .await
        .unwrap_or_else(|e| panic!("a text post must be accepted: {e}"));
    assert_eq!(text.len(), 1);
}

#[sqlx::test(migrations = "../data/migrations")]
async fn overlong_text_reports_one_violation_and_retry_runs_agent_validation(pool: PgPool) {
    let server = MockServer::start().await;
    mount(&server, OLD_TOKEN, Publish::Ok).await;
    let fx = fixture(
        &pool,
        &format!("{}/services/", server.uri()),
        Some("https://media.example.com"),
        None,
    )
    .await;
    let account = fx.connect(&webhook_url(OLD_TOKEN), CHANNEL).await;

    // Raw text is 4,001 UTF-16 units and contains `&`, expanding to 4,005: one violation, not two.
    let over = format!("{}&", "a".repeat(4_000));
    let Err(PublishingError::ValidationFailed(violations)) =
        fx.try_publish_job(&over, &[], &[account]).await
    else {
        panic!("overlong text must be refused");
    };
    let text_errors: Vec<_> = violations
        .iter()
        .filter(|v| v.code == postit_core::ViolationCode::TextTooLong)
        .collect();
    assert_eq!(text_errors.len(), 1, "{violations:?}");
    assert_eq!(text_errors[0].params["actual"], 4_005);
    assert_eq!(
        text_errors[0].fix,
        Some(postit_core::SuggestedFix::ShortenText { max: 3_996 })
    );

    // Create an image post on a public host, mark it failed, then retry under a private host:
    // `retry_delivery` must run the agent's validation synchronously.
    let picture = fx.upload("retry.png", 40).await;
    let dispatch = fx.publish_job("With picture", &[picture], &[account]).await[0];
    sqlx::query("UPDATE deliveries SET state = 'failed' WHERE id = $1")
        .bind(dispatch.delivery.as_uuid())
        .execute(&pool)
        .await
        .unwrap();
    let private_fx = fixture(
        &pool,
        &format!("{}/services/", server.uri()),
        Some("https://postit.local"),
        Some(fx.scope.owner),
    )
    .await;
    let Err(PublishingError::ValidationFailed(violations)) = private_fx
        .publishing
        .retry(
            &private_fx.scope,
            dispatch.delivery,
            true,
            false,
            AuditContext::default(),
        )
        .await
    else {
        panic!("retrying an image post on a private media host must fail validation");
    };
    assert!(
        violations
            .iter()
            .any(|v| v.code == postit_core::ViolationCode::AgentRule
                && v.path.as_deref() == Some("media")),
        "{violations:?}"
    );
}
