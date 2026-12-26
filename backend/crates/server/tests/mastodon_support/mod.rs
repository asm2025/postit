//! A TLS Mastodon server for engine tests, plus the fixture: real settings, real media
//! service, real account and publishing services over a test Mastodon server.
//!
//! Each Mastodon test binary compiles this module and uses a different subset of its helpers,
//! so a helper used by only one binary carries a targeted `#[allow(dead_code)]`.
#![allow(clippy::unwrap_used, clippy::expect_used, clippy::panic)]

use std::io::Write as _;
use std::sync::{Arc, Mutex, PoisonError};
use std::time::Duration;

use base64::Engine as _;
use base64::engine::general_purpose::STANDARD;
use bytes::Bytes;
use chrono::{DateTime, Utc};
use futures::StreamExt as _;
use postit_agent_mastodon::MastodonAgent;
use postit_api::dto_publishing::DeliveryDto;
use postit_config::{Environment, Settings};
use postit_core::{
    AccountId, AgentRegistry, Clock, DeliveryId, MediaAssetId, PlatformId, PostId, PostKind,
    PostVersion, UserId,
};
use postit_data::OwnerScope;
use postit_data::app_settings::AppSettingsRepo;
use postit_data::audit::AuditContext;
use postit_data::platforms::PlatformRepo;
use postit_data::publishing::{Delivery, DeliveryRepo, Dispatch};
use postit_data::testkit::seed_user;
use postit_jobs::JobQueue;
use postit_mail::MailOutbox;
use postit_oauth::{AccountError, AccountService, CredentialCheck};
use postit_publishing::reconcile::run_reconcile;
use postit_publishing::{
    PostDraft, PostMediaInput, PublishDelivery, PublishInput, PublishingService, ReconcileDelivery,
    run_publish,
};
use postit_server::compose;
use rustls::pki_types::{CertificateDer, PrivateKeyDer, PrivatePkcs8KeyDer};
use serde_json::{Map, Value, json};
use sqlx::PgPool;
use tempfile::NamedTempFile;
use tokio::net::{TcpListener, TcpStream};
use tokio::task::JoinHandle;
use tokio_rustls::TlsAcceptor;
use wiremock::MockServer;

mod mock_server {
    include!("../../../agents/mastodon/tests/common/mock_server.rs");
}

#[allow(unused_imports)]
pub use mock_server::{ACCESS_TOKEN, MockMastodon, StatusBehavior, StatusView, Uploaded};

include!("../../../agents/mastodon/tests/common/test_tls.rs");
include!("../../../agents/mastodon/tests/common/images.rs");

fn pem_der(pem: &str) -> Vec<u8> {
    let body: String = pem
        .lines()
        .filter(|line| !line.starts_with("-----"))
        .collect();
    STANDARD.decode(body).expect("valid test PEM")
}

fn server_config() -> Arc<rustls::ServerConfig> {
    let _ = rustls::crypto::ring::default_provider().install_default();
    let cert = CertificateDer::from(pem_der(LEAF_PEM));
    let key = PrivateKeyDer::Pkcs8(PrivatePkcs8KeyDer::from(pem_der(KEY_PEM)));
    let config = rustls::ServerConfig::builder()
        .with_no_client_auth()
        .with_single_cert(vec![cert], key)
        .expect("test server certificate is valid");
    Arc::new(config)
}

/// A wiremock server reachable over `https` through a local TLS proxy.
pub struct TlsMock {
    pub mock: MockServer,
    pub port: u16,
    task: JoinHandle<()>,
}

impl Drop for TlsMock {
    fn drop(&mut self) {
        self.task.abort();
    }
}

impl TlsMock {
    pub async fn start() -> Self {
        let mock = MockServer::start().await;
        let upstream = *mock.address();
        let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
        let addr = listener.local_addr().unwrap();
        let acceptor = TlsAcceptor::from(server_config());
        let task = tokio::spawn(async move {
            loop {
                let Ok((stream, _)) = listener.accept().await else {
                    break;
                };
                let acceptor = acceptor.clone();
                tokio::spawn(async move {
                    let Ok(mut tls) = acceptor.accept(stream).await else {
                        return;
                    };
                    let Ok(mut upstream) = TcpStream::connect(upstream).await else {
                        return;
                    };
                    let _ = tokio::io::copy_bidirectional(&mut tls, &mut upstream).await;
                });
            }
        });
        Self {
            mock,
            port: addr.port(),
            task,
        }
    }

    pub fn host_port(&self) -> String {
        format!("127.0.0.1:{}", self.port)
    }
}

/// Everything a Mastodon test needs to keep alive: the TLS proxy, the server, and its CA file.
pub struct World {
    pub tls: TlsMock,
    pub mastodon: Arc<MockMastodon>,
    pub ca: NamedTempFile,
}

pub async fn world() -> World {
    let tls = TlsMock::start().await;
    let mastodon = Arc::new(MockMastodon::new(false));
    mastodon.mount(&tls.mock).await;
    let mut ca = NamedTempFile::new().unwrap();
    ca.write_all(CA_PEM.as_bytes()).unwrap();
    ca.flush().unwrap();
    World { tls, mastodon, ca }
}

/// A controllable clock for the delivery engine and the agent.
#[derive(Debug)]
pub struct ManualClock {
    now: Mutex<DateTime<Utc>>,
}

impl ManualClock {
    pub fn new(now: DateTime<Utc>) -> Self {
        Self {
            now: Mutex::new(now),
        }
    }

    #[allow(dead_code)]
    pub fn set(&self, now: DateTime<Utc>) {
        *self.now.lock().unwrap_or_else(PoisonError::into_inner) = now;
    }
}

impl Clock for ManualClock {
    fn now(&self) -> DateTime<Utc> {
        *self.now.lock().unwrap_or_else(PoisonError::into_inner)
    }
}

fn mastodon() -> PlatformId {
    PlatformId::new("mastodon").unwrap()
}

pub struct Fx {
    pub pool: PgPool,
    pub mastodon: Arc<MockMastodon>,
    pub clock: Arc<ManualClock>,
    pub accounts: AccountService,
    pub publishing: PublishingService,
    #[allow(dead_code)]
    pub media: compose::Media,
    pub scope: OwnerScope,
    pub owner: UserId,
    pub server_field: String,
    _dir: tempfile::TempDir,
    _media: tempfile::TempDir,
}

pub async fn fixture(
    pool: &PgPool,
    world: &World,
    allow_private: bool,
    now: DateTime<Utc>,
    owner: Option<UserId>,
) -> Fx {
    let media_dir = tempfile::tempdir().unwrap();
    let dir = crate::campaign::config_dir(media_dir.path());
    let mut settings: Settings = crate::campaign::settings(&dir);
    settings.http.extra_ca_files = vec![world.ca.path().to_path_buf()];
    settings.http.request_timeout = Duration::from_secs(2);
    settings.http.connect_timeout = Duration::from_secs(1);
    settings.accounts.allow_private_hosts = allow_private;

    let clock = Arc::new(ManualClock::new(now));
    let clock_trait: Arc<dyn Clock> = clock.clone();
    world.mastodon.set_clock(Arc::clone(&clock_trait));
    let agent = MastodonAgent::new(Arc::clone(&clock_trait))
        .with_post_timeout(Duration::from_secs(1))
        .with_poll_interval(Duration::from_millis(5));
    let mut agents = AgentRegistry::new();
    agents.register(Arc::new(agent)).unwrap();
    let registered = vec![(mastodon(), "Mastodon".to_owned())];
    PlatformRepo::upsert_registered(pool, &registered)
        .await
        .unwrap();
    let configs = postit_server::platforms::resolve_platform_configs(&settings, &agents).unwrap();
    let ids = compose::system_ids();
    let media = compose::media_service(&settings, pool, &ids, &clock_trait).unwrap();
    let http = postit_http::build_client(&settings.http).unwrap();
    let vault = postit_vault::Vault::from_settings(&settings.vault).unwrap();
    let jobs = JobQueue::new(pool.clone(), Arc::clone(&ids), Arc::clone(&clock_trait));
    let outbox = MailOutbox::new(jobs.clone());
    let notifier = compose::notifier(&settings, &ids, &clock_trait, &jobs, &outbox);
    let accounts = compose::account_service(
        &settings,
        Environment::Development,
        pool,
        &http,
        &vault,
        Arc::new(postit_oauth::PlatformCatalog::new(agents, configs)),
        &media,
        &compose::email_links(&settings).unwrap(),
        &notifier,
        &jobs,
        &ids,
        &clock_trait,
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
        clock: &clock_trait,
        shutdown: tokio_util::sync::CancellationToken::new(),
        compiled_platforms: vec![mastodon()],
    });
    Fx {
        pool: pool.clone(),
        mastodon: Arc::clone(&world.mastodon),
        clock,
        accounts,
        publishing,
        media,
        scope: OwnerScope::own(owner),
        owner,
        server_field: world.tls.host_port(),
        _dir: dir,
        _media: media_dir,
    }
}

impl Fx {
    pub fn values(&self) -> Map<String, Value> {
        let Value::Object(values) = json!({
            "server": self.server_field,
            "access_token": ACCESS_TOKEN,
        }) else {
            unreachable!()
        };
        values
    }

    pub async fn start_credentials(&self) -> Result<CredentialCheck, AccountError> {
        self.accounts
            .start_credentials(&self.scope, &mastodon(), self.values())
            .await
    }

    pub async fn connect(&self) -> AccountId {
        let check = self.start_credentials().await.unwrap();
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

    #[allow(dead_code)]
    pub async fn upload(&self, name: &str, bytes: Vec<u8>) -> MediaAssetId {
        let declared = bytes.len() as u64;
        let stream =
            futures::stream::iter(vec![Ok::<_, std::io::Error>(Bytes::from(bytes))]).boxed();
        self.media
            .service
            .upload(&self.scope, name, declared, stream)
            .await
            .unwrap()
            .id
    }

    #[allow(dead_code)]
    pub async fn create_post(
        &self,
        text: &str,
        media: &[MediaAssetId],
        accounts: &[AccountId],
    ) -> (PostId, PostVersion) {
        let draft = PostDraft {
            kind: PostKind::Post,
            reply_to: None,
            campaign_id: None,
            text: text.to_owned(),
            link: None,
            tags: Vec::new(),
            disclose_ai_generated: false,
            media: media
                .iter()
                .map(|&media_id| PostMediaInput {
                    media_id,
                    alt_text: None,
                })
                .collect(),
            targets: accounts.to_vec(),
        };
        let view = self
            .publishing
            .posts()
            .create(&self.scope, draft, None)
            .await
            .unwrap();
        (view.post.id, PostVersion(view.post.version))
    }

    #[allow(dead_code)]
    pub async fn publish_post(
        &self,
        post: PostId,
        version: PostVersion,
        accounts: &[AccountId],
        at: Option<DateTime<Utc>>,
        smaller_copies: &[(AccountId, MediaAssetId)],
    ) -> Vec<Dispatch> {
        self.publishing
            .create_job(
                &self.scope,
                post,
                PublishInput {
                    targets: accounts.to_vec(),
                    at,
                    native_schedule: false,
                    dry_run: false,
                    confirm: true,
                    if_match: version,
                    smaller_copies: smaller_copies.to_vec(),
                },
                AuditContext::default(),
            )
            .await
            .unwrap()
            .deliveries
    }

    pub async fn publish_job(
        &self,
        text: &str,
        media: &[MediaAssetId],
        accounts: &[AccountId],
        smaller_copies: &[(AccountId, MediaAssetId)],
    ) -> Vec<Dispatch> {
        let (post, version) = self.create_post(text, media, accounts).await;
        self.publish_post(post, version, accounts, None, smaller_copies)
            .await
    }

    #[allow(dead_code)]
    pub async fn publish_job_at(
        &self,
        text: &str,
        media: &[MediaAssetId],
        accounts: &[AccountId],
        at: DateTime<Utc>,
        smaller_copies: &[(AccountId, MediaAssetId)],
    ) -> Vec<Dispatch> {
        let (post, version) = self.create_post(text, media, accounts).await;
        self.publish_post(post, version, accounts, Some(at), smaller_copies)
            .await
    }

    pub async fn run(&self, dispatch: Dispatch) {
        run_publish(&self.publishing, PublishDelivery::from(dispatch))
            .await
            .unwrap();
    }

    #[allow(dead_code)]
    pub async fn current(&self, delivery: DeliveryId) -> PublishDelivery {
        let generation: i32 =
            sqlx::query_scalar("SELECT dispatch_gen FROM deliveries WHERE id = $1")
                .bind(delivery.as_uuid())
                .fetch_one(&self.pool)
                .await
                .unwrap();
        PublishDelivery {
            delivery: delivery.as_uuid(),
            dispatch_gen: generation,
        }
    }

    #[allow(dead_code)]
    pub async fn run_current(&self, delivery: DeliveryId) {
        let job = self.current(delivery).await;
        run_publish(&self.publishing, job).await.unwrap();
    }

    #[allow(dead_code)]
    pub async fn reconcile(&self, delivery: DeliveryId) {
        let (dispatch_gen, check_seq): (i32, i32) =
            sqlx::query_as("SELECT dispatch_gen, check_seq FROM deliveries WHERE id = $1")
                .bind(delivery.as_uuid())
                .fetch_one(&self.pool)
                .await
                .unwrap();
        run_reconcile(
            &self.publishing,
            ReconcileDelivery {
                delivery: delivery.as_uuid(),
                dispatch_gen,
                attempt: check_seq,
            },
        )
        .await
        .unwrap();
    }

    pub async fn delivery(&self, delivery: DeliveryId) -> Delivery {
        let mut conn = self.pool.acquire().await.unwrap();
        DeliveryRepo::get(&mut conn, &self.scope, delivery)
            .await
            .unwrap()
    }

    pub async fn answer(&self, delivery: DeliveryId) -> DeliveryDto {
        let row = self.delivery(delivery).await;
        let resumes_at = self.publishing.resumes_at(&row, self.clock.now());
        DeliveryDto::new(row, None, Vec::new(), resumes_at)
    }

    pub async fn state(&self, delivery: DeliveryId) -> String {
        sqlx::query_scalar("SELECT state FROM deliveries WHERE id = $1")
            .bind(delivery.as_uuid())
            .fetch_one(&self.pool)
            .await
            .unwrap()
    }

    #[allow(dead_code)]
    pub async fn account_status(&self, account: AccountId) -> (String, String) {
        sqlx::query_as(
            "SELECT a.status, g.status FROM connected_accounts a \
             JOIN account_grants g ON g.id = a.grant_id WHERE a.id = $1",
        )
        .bind(account.as_uuid())
        .fetch_one(&self.pool)
        .await
        .unwrap()
    }

    #[allow(dead_code)]
    pub async fn notices(&self) -> Vec<postit_core::Notice> {
        let mut conn = self.pool.acquire().await.unwrap();
        postit_notify::notifications_for(&mut conn, self.owner)
            .await
            .into_iter()
            .map(|row| row.notice)
            .collect()
    }
}

#[cfg(test)]
mod tests {
    use super::mock_server::multipart_part;

    #[test]
    fn multipart_file_content_ends_at_the_named_boundary() {
        let boundary = "postit-boundary";
        let content = b"prefix\r\n--not-the-boundary\r\nsuffix";
        let mut body = Vec::new();
        body.extend_from_slice(
            format!(
                "--{boundary}\r\nContent-Disposition: form-data; name=\"file\"; \
                 filename=\"x.jpg\"\r\nContent-Type: image/jpeg\r\n\r\n"
            )
            .as_bytes(),
        );
        body.extend_from_slice(content);
        body.extend_from_slice(format!("\r\n--{boundary}--\r\n").as_bytes());
        let (len, mime) = multipart_part(&body, boundary, "file").unwrap();
        assert_eq!(len, content.len());
        assert_eq!(mime, "image/jpeg");
    }
}
