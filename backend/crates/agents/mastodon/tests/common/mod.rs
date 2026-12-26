//! A TLS wiremock server and contexts to run the Mastodon agent against it.
//!
//! Mastodon requires `https` for the server the user types, so every wiremock server here sits
//! behind a small TLS proxy with a throwaway certificate for `127.0.0.1` and `localhost`. The
//! test clients trust it as an extra CA.
#![allow(dead_code, clippy::unwrap_used, clippy::expect_used, clippy::panic)]

use std::collections::BTreeMap;
use std::io::Write as _;
use std::net::SocketAddr;
use std::path::Path;
use std::sync::{Arc, OnceLock};
use std::time::Duration;

use base64::Engine as _;
use base64::engine::general_purpose::STANDARD;
use postit_agent_kit::testkit::TestContext;
use postit_agent_mastodon::MastodonAgent;
use postit_config::HttpSettings;
use postit_core::{
    AccountId, AccountRef, Agent as _, AgentClient, AgentError, CredentialFields, Credentials,
    Discovered, HttpHandles, PlatformId,
};
use postit_http::testkit::leak::LogCapture;
use postit_http::{AddressPolicy, agent_handles, build_client, build_public_client};
use rustls::pki_types::{CertificateDer, PrivateKeyDer, PrivatePkcs8KeyDer};
use secrecy::SecretString;
use serde_json::{Map, Value, json};
use tempfile::NamedTempFile;
use tokio::net::{TcpListener, TcpStream};
use tokio::task::JoinHandle;
use tokio_rustls::TlsAcceptor;
use uuid::Uuid;
use wiremock::matchers::{method, path};
use wiremock::{Mock, MockServer, Request, Respond, ResponseTemplate};

pub const SERVER_DOMAIN: &str = "social.example";
pub const ACCOUNT_ID: &str = "42";
pub const USERNAME: &str = "ann";
pub const ACCT: &str = "ann@social.example";
pub const DISPLAY_NAME: &str = "Ann Example";
pub const ACCESS_TOKEN: &str = "mastodon-access-token-abc123";
pub const AVATAR: &str = "https://cdn.example/ann.png";

pub const INSTANCE_PATH: &str = "/api/v2/instance";
pub const VERIFY_PATH: &str = "/api/v1/accounts/verify_credentials";
pub const STATUSES_PATH: &str = "/api/v1/statuses";
pub const MEDIA_PATH: &str = "/api/v2/media";

/// Mastodon's refusal for a token that lacks the required scope.
pub const SCOPE_DENIED: &str = "This action is outside the authorized scopes";

pub fn statuses_list_path() -> String {
    format!("/api/v1/accounts/{ACCOUNT_ID}/statuses")
}

pub mod mock_server;

include!("../../../../../test-support/test_tls.rs");
include!("images.rs");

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
    pub addr: SocketAddr,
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
            addr,
            task,
        }
    }

    pub fn host_port(&self) -> String {
        format!("127.0.0.1:{}", self.port)
    }
}

/// A standard Mastodon 4.2 instance answer with the descriptor's standard limits.
pub fn instance_json() -> Value {
    json!({
        "domain": SERVER_DOMAIN,
        "version": "4.2.1",
        "configuration": {
            "statuses": {
                "max_characters": 500,
                "max_media_attachments": 4,
                "characters_reserved_per_url": 23,
            },
            "media_attachments": {
                "description_limit": 1_500,
                "image_size_limit": 16_777_216_u64,
                "image_matrix_limit": 33_177_600_u64,
                "video_size_limit": 103_809_024_u64,
                "video_matrix_limit": 8_294_400_u64,
                "supported_mime_types": [
                    "image/jpeg",
                    "image/png",
                    "image/webp",
                    "image/gif",
                    "video/mp4",
                    "video/quicktime",
                    "audio/mpeg",
                ],
            },
        },
    })
}

pub fn account_json() -> Value {
    json!({
        "id": ACCOUNT_ID,
        "username": USERNAME,
        "acct": ACCT,
        "display_name": DISPLAY_NAME,
        "avatar": AVATAR,
    })
}

pub fn scope_denied_json() -> Value {
    json!({"error": SCOPE_DENIED})
}

pub fn fields(server: Option<&str>) -> CredentialFields {
    let mut plain = Map::new();
    if let Some(server) = server {
        plain.insert("server".to_owned(), json!(server));
    }
    let secret = BTreeMap::from([(
        "access_token".to_owned(),
        SecretString::from(ACCESS_TOKEN.to_owned()),
    )]);
    CredentialFields::from_parts(plain, secret)
}

pub fn account(remote_id: &str) -> AccountRef {
    AccountRef {
        platform: PlatformId::new("mastodon").unwrap(),
        account: AccountId::from_uuid(Uuid::now_v7()),
        remote_id: remote_id.to_owned(),
    }
}

pub fn default_account() -> AccountRef {
    account(&format!("{SERVER_DOMAIN}/{ACCOUNT_ID}"))
}

pub fn body_json(request: &Request) -> Value {
    serde_json::from_slice(&request.body).unwrap_or(Value::Null)
}

fn settings(ca: &Path) -> HttpSettings {
    HttpSettings {
        connect_timeout: Duration::from_secs(2),
        request_timeout: Duration::from_secs(5),
        user_agent: "postit-agent-mastodon-test/0".to_owned(),
        extra_ca_files: vec![ca.to_path_buf()],
    }
}

fn permissive_handles(ca: &Path) -> HttpHandles {
    let settings = settings(ca);
    let standard = build_client(&settings).unwrap();
    let user_hosts = build_public_client(
        &settings,
        AddressPolicy {
            allow_private: true,
        },
    )
    .unwrap();
    let web_pages = postit_http::testkit::build_test_page_client(
        &settings,
        AddressPolicy {
            allow_private: true,
        },
        &[],
        false,
    )
    .unwrap();
    agent_handles(standard, user_hosts, web_pages)
}

pub struct Fx {
    pub tls: TlsMock,
    pub ctx: TestContext,
    pub agent: MastodonAgent,
    ca: NamedTempFile,
}

impl Fx {
    pub async fn start() -> Self {
        Self::on(TlsMock::start().await)
    }

    /// A fixture whose post request gives up after `timeout`.
    pub async fn start_with_post_timeout(timeout: Duration) -> Self {
        Self::on_with_timeouts(TlsMock::start().await, timeout, Duration::from_mins(10))
    }

    /// A fixture whose media upload gives up after `timeout`.
    pub async fn start_with_upload_timeout(timeout: Duration) -> Self {
        Self::on_with_timeouts(TlsMock::start().await, Duration::from_mins(2), timeout)
    }

    pub fn on(tls: TlsMock) -> Self {
        Self::on_with_timeouts(tls, Duration::from_mins(2), Duration::from_mins(10))
    }

    pub fn on_with_timeouts(
        tls: TlsMock,
        post_timeout: Duration,
        upload_timeout: Duration,
    ) -> Self {
        let mut ca = NamedTempFile::new().unwrap();
        ca.write_all(CA_PEM.as_bytes()).unwrap();
        ca.flush().unwrap();
        let mut ctx = TestContext::new();
        ctx.http = permissive_handles(ca.path());
        let clock = Arc::clone(&ctx.clock);
        let clock: Arc<dyn postit_core::Clock> = clock;
        let agent = MastodonAgent::new(clock)
            .with_poll_interval(Duration::from_millis(5))
            .with_post_timeout(post_timeout)
            .with_upload_timeout(upload_timeout);
        Self {
            tls,
            ctx,
            agent,
            ca,
        }
    }

    pub fn ca_path(&self) -> &Path {
        self.ca.path()
    }

    pub fn server_field(&self) -> String {
        self.tls.host_port()
    }

    pub fn fields(&self) -> CredentialFields {
        fields(Some(&self.server_field()))
    }

    pub fn context_with(&self, fields: CredentialFields) -> TestContext {
        TestContext {
            clock: Arc::clone(&self.ctx.clock),
            media_store: Arc::clone(&self.ctx.media_store),
            media_host: Arc::clone(&self.ctx.media_host),
            credentials: Arc::new(postit_agent_kit::testkit::MemoryCredentialStore::new(
                Credentials::Fields(fields),
            )),
            shrinker: Arc::clone(&self.ctx.shrinker),
            http: self.ctx.http.clone(),
        }
    }

    pub fn client_with(&self, fields: CredentialFields) -> Box<dyn AgentClient> {
        let ctx = self.context_with(fields);
        self.agent
            .create_client(ctx.agent_context(Value::Null))
            .unwrap()
    }

    pub fn client(&self) -> Box<dyn AgentClient> {
        self.client_with(self.fields())
    }

    /// A client that gives up polling media processing after `timeout`.
    pub fn client_with_media_poll_timeout(&self, timeout: Duration) -> Box<dyn AgentClient> {
        let clock = Arc::clone(&self.ctx.clock);
        let clock: Arc<dyn postit_core::Clock> = clock;
        let agent = MastodonAgent::new(clock)
            .with_poll_interval(Duration::from_millis(5))
            .with_media_poll_timeout(timeout);
        let ctx = self.context_with(self.fields());
        agent.create_client(ctx.agent_context(Value::Null)).unwrap()
    }

    pub async fn verify(&self, fields: &CredentialFields) -> Result<Discovered, AgentError> {
        self.agent
            .verify_credentials(&self.ctx.check_context(Value::Null), fields)
            .await
    }

    pub async fn mount_instance_fn(&self, respond: impl Respond + 'static) {
        mount_json(&self.tls.mock, "GET", INSTANCE_PATH, respond).await;
    }

    pub async fn mount_instance(&self, body: Value) {
        self.mount_instance_fn(move |_: &Request| {
            ResponseTemplate::new(200).set_body_json(body.clone())
        })
        .await;
    }

    pub async fn mount_instance_status(&self, status: u16, body: Value) {
        mount_json(
            &self.tls.mock,
            "GET",
            INSTANCE_PATH,
            status_json(status, body),
        )
        .await;
    }

    pub async fn mount_account_fn(&self, respond: impl Respond + 'static) {
        mount_json(&self.tls.mock, "GET", VERIFY_PATH, respond).await;
    }

    pub async fn mount_account(&self, body: Value) {
        self.mount_account_fn(move |_: &Request| {
            ResponseTemplate::new(200).set_body_json(body.clone())
        })
        .await;
    }

    pub async fn mount_account_status(&self, status: u16, body: Value) {
        mount_json(
            &self.tls.mock,
            "GET",
            VERIFY_PATH,
            status_json(status, body),
        )
        .await;
    }

    pub async fn mount_statuses_list_fn(&self, respond: impl Respond + 'static) {
        mount_json(&self.tls.mock, "GET", &statuses_list_path(), respond).await;
    }

    pub async fn mount_statuses_list_ok(&self) {
        self.mount_statuses_list_fn(|_: &Request| {
            ResponseTemplate::new(200).set_body_json(json!([]))
        })
        .await;
    }

    pub async fn mount_statuses_list_status(&self, status: u16, body: Value) {
        mount_json(
            &self.tls.mock,
            "GET",
            &statuses_list_path(),
            status_json(status, body),
        )
        .await;
    }

    pub async fn mount_status_write_fn(&self, respond: impl Respond + 'static) {
        mount_json(&self.tls.mock, "POST", STATUSES_PATH, respond).await;
    }

    pub async fn mount_status_write_status(&self, status: u16, body: Value) {
        mount_json(
            &self.tls.mock,
            "POST",
            STATUSES_PATH,
            status_json(status, body),
        )
        .await;
    }

    pub async fn mount_media_fn(&self, respond: impl Respond + 'static) {
        mount_json(&self.tls.mock, "POST", MEDIA_PATH, respond).await;
    }

    pub async fn mount_media_status(&self, status: u16, body: Value) {
        mount_json(
            &self.tls.mock,
            "POST",
            MEDIA_PATH,
            status_json(status, body),
        )
        .await;
    }

    /// The normal answers to every request connecting an account makes.
    pub async fn mount_connect_ok(&self) {
        self.mount_instance(instance_json()).await;
        self.mount_account(account_json()).await;
        self.mount_statuses_list_ok().await;
        self.mount_status_write_status(
            422,
            json!({"error": "Validation failed: Status can't be blank"}),
        )
        .await;
        self.mount_media_status(
            422,
            json!({"error": "Validation failed: File can't be blank"}),
        )
        .await;
    }

    pub async fn instance_requests(&self) -> Vec<Request> {
        requests_to(&self.tls.mock, INSTANCE_PATH).await
    }

    pub async fn account_requests(&self) -> Vec<Request> {
        requests_to(&self.tls.mock, VERIFY_PATH).await
    }

    pub async fn statuses_list_requests(&self) -> Vec<Request> {
        requests_to(&self.tls.mock, &statuses_list_path()).await
    }

    /// Mounts `GET /api/v1/statuses/{id}/source` with the text as written.
    pub async fn mount_status_source(&self, id: &str, text: &str, spoiler_text: &str) {
        let body = json!({"id": id, "text": text, "spoiler_text": spoiler_text});
        mount_json(
            &self.tls.mock,
            "GET",
            &format!("/api/v1/statuses/{id}/source"),
            move |_: &Request| ResponseTemplate::new(200).set_body_json(body.clone()),
        )
        .await;
    }

    pub async fn status_write_requests(&self) -> Vec<Request> {
        requests_to(&self.tls.mock, STATUSES_PATH).await
    }

    pub async fn media_requests(&self) -> Vec<Request> {
        requests_to(&self.tls.mock, MEDIA_PATH).await
    }

    pub async fn all_requests(&self) -> Vec<Request> {
        self.tls.mock.received_requests().await.unwrap_or_default()
    }
}

fn status_json(status: u16, body: Value) -> impl Respond + 'static {
    move |_: &Request| ResponseTemplate::new(status).set_body_json(body.clone())
}

async fn mount_json(
    server: &MockServer,
    verb: &str,
    endpoint: &str,
    respond: impl Respond + 'static,
) {
    Mock::given(method(verb))
        .and(path(endpoint.to_owned()))
        .respond_with(respond)
        .mount(server)
        .await;
}

pub async fn requests_to(server: &MockServer, endpoint: &str) -> Vec<Request> {
    server
        .received_requests()
        .await
        .unwrap_or_default()
        .into_iter()
        .filter(|request| request.url.path() == endpoint)
        .collect()
}

/// A process-wide log capture: a thread-local capture can miss events once another test
/// warmed the callsite cache first.
pub fn logs() -> LogCapture {
    static CAPTURE: OnceLock<LogCapture> = OnceLock::new();
    CAPTURE
        .get_or_init(|| {
            let capture = LogCapture::default();
            let subscriber = tracing_subscriber::fmt()
                .with_max_level(tracing::Level::TRACE)
                .with_ansi(false)
                .with_writer(capture.clone())
                .finish();
            let _ = tracing::subscriber::set_global_default(subscriber);
            capture
        })
        .clone()
}
