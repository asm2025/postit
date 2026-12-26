//! A TLS wiremock server and contexts to run the Bluesky agent against it.
//!
//! Bluesky requires `https` for the typed server and for the server named by the DID document,
//! so every wiremock server here sits behind a small TLS proxy with a throwaway certificate
//! for `127.0.0.1`, `localhost`, and `pds.test`. The test clients trust it as an extra CA.
#![allow(dead_code, clippy::unwrap_used, clippy::expect_used, clippy::panic)]

use std::collections::{BTreeMap, HashSet};
use std::io::Write as _;
use std::net::SocketAddr;
use std::path::Path;
use std::sync::atomic::{AtomicBool, AtomicUsize, Ordering};
use std::sync::{Arc, Mutex, OnceLock};
use std::time::Duration;

use base64::Engine as _;
use base64::engine::general_purpose::STANDARD;
use postit_agent_bluesky::BlueskyAgent;
use postit_agent_kit::testkit::TestContext;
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

pub const HANDLE: &str = "ann.bsky.social";
pub const PASSWORD: &str = "abcd-efgh-ijkl-mnop";
pub const DID: &str = "did:plc:annannannannannannannann";
pub const ACCESS: &str = "access-token-1";
pub const REFRESH: &str = "refresh-token-1";

pub const CREATE: &str = "com.atproto.server.createSession";
pub const REFRESH_PATH: &str = "com.atproto.server.refreshSession";
pub const PROFILE: &str = "app.bsky.actor.getProfile";

/// A throwaway test CA and a server certificate it signed, for `localhost`, `pds.test`, and
/// `127.0.0.1`, valid for ten years. Test material only, never used outside these tests.
const CA_PEM: &str = "\
-----BEGIN CERTIFICATE-----
MIIBmDCCAT2gAwIBAgIUEn9tHRt6s6YITInoobBcUhp4DBUwCgYIKoZIzj0EAwIw
GTEXMBUGA1UEAwwOcG9zdGl0LXRlc3QtY2EwHhcNMjYxMjI2MDgzOTA3WhcNMzYx
MjIzMDgzOTA3WjAZMRcwFQYDVQQDDA5wb3N0aXQtdGVzdC1jYTBZMBMGByqGSM49
AgEGCCqGSM49AwEHA0IABAzrNvsaAEeNEdic4ZEZ4lUzPVo9S44oklkcwIcYtVSO
ai91pnduKRw0vAYmRge7JekEt2ccpMHfDzPB+gi1CgejYzBhMB0GA1UdDgQWBBS9
z3WehbdPq6WAOKcGt9Oxev0gVTAfBgNVHSMEGDAWgBS9z3WehbdPq6WAOKcGt9Ox
ev0gVTAPBgNVHRMBAf8EBTADAQH/MA4GA1UdDwEB/wQEAwIBBjAKBggqhkjOPQQD
AgNJADBGAiEAiDduvcjLJWiT+p+f+iYT//C1JVSp6qO9kR8/hUmDakYCIQCGJs7O
lSLsnw1YE5efyg/4e8YNP2qJ4yoyS1k9dSNN7g==
-----END CERTIFICATE-----
";

const LEAF_PEM: &str = "\
-----BEGIN CERTIFICATE-----
MIIBzjCCAXSgAwIBAgIUG5M59jbaHowzyyAZVf5GDabC/HQwCgYIKoZIzj0EAwIw
GTEXMBUGA1UEAwwOcG9zdGl0LXRlc3QtY2EwHhcNMjYxMjI2MDgzOTA4WhcNMzYx
MjIzMDgzOTA4WjAWMRQwEgYDVQQDDAtwb3N0aXQtdGVzdDBZMBMGByqGSM49AgEG
CCqGSM49AwEHA0IABKA+owY+Jibu6G4FGb/UTNKvtZrQ0xxRUNz29JgHhzqZSU3l
UXDamsp0D5T4tybJ95SuHmsRGuVba7mkr3C4D76jgZwwgZkwJAYDVR0RBB0wG4IJ
bG9jYWxob3N0gghwZHMudGVzdIcEfwAAATAMBgNVHRMBAf8EAjAAMA4GA1UdDwEB
/wQEAwIHgDATBgNVHSUEDDAKBggrBgEFBQcDATAdBgNVHQ4EFgQU4XIr/1YGvcE0
tc3cbKsur0D0UFUwHwYDVR0jBBgwFoAUvc91noW3T6ulgDinBrfTsXr9IFUwCgYI
KoZIzj0EAwIDSAAwRQIhAI5QDWK4QgqBjE9lHGtD7F9z+KZkCl+ZSpreb44kVAc/
AiBKIzPRj/KTjyalG2XdYsk0rQ8JvW674uIiRPktDk5x2g==
-----END CERTIFICATE-----
";

const KEY_PEM: &str = "\
-----BEGIN PRIVATE KEY-----
MIGHAgEAMBMGByqGSM49AgEGCCqGSM49AwEHBG0wawIBAQQgIKO3atr363Ru+n5J
S/UIGi8gpT0EYhG2gHdD/KezIkehRANCAASgPqMGPiYm7uhuBRm/1EzSr7Wa0NMc
UVDc9vSYB4c6mUlN5VFw2prKdA+U+LcmyfeUrh5rERrlW2u5pK9wuA++
-----END PRIVATE KEY-----
";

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

pub fn session_json(access: &str, refresh: &str) -> Value {
    json!({
        "did": DID,
        "handle": HANDLE,
        "accessJwt": access,
        "refreshJwt": refresh,
    })
}

pub fn session_json_with_did_doc(access: &str, refresh: &str, did_doc: &Value) -> Value {
    json!({
        "did": DID,
        "handle": HANDLE,
        "accessJwt": access,
        "refreshJwt": refresh,
        "didDoc": did_doc,
    })
}

pub fn profile(display_name: Option<&str>, handle: &str, avatar: Option<&str>) -> Value {
    let mut value = json!({"did": DID, "handle": handle});
    if let Some(name) = display_name {
        value["displayName"] = json!(name);
    }
    if let Some(url) = avatar {
        value["avatar"] = json!(url);
    }
    value
}

pub fn fields(handle: &str, password: &str, server: Option<&str>) -> CredentialFields {
    let mut plain = Map::new();
    plain.insert("handle".to_owned(), json!(handle));
    if let Some(server) = server {
        plain.insert("server".to_owned(), json!(server));
    }
    let secret = BTreeMap::from([(
        "app_password".to_owned(),
        SecretString::from(password.to_owned()),
    )]);
    CredentialFields::from_parts(plain, secret)
}

pub fn account(remote_id: &str) -> AccountRef {
    AccountRef {
        platform: PlatformId::new("bluesky").unwrap(),
        account: AccountId::from_uuid(Uuid::now_v7()),
        remote_id: remote_id.to_owned(),
    }
}

pub fn body_json(request: &Request) -> Value {
    serde_json::from_slice(&request.body).unwrap_or(Value::Null)
}

fn settings(ca: &Path, request_timeout: Duration) -> HttpSettings {
    HttpSettings {
        connect_timeout: Duration::from_secs(2),
        request_timeout,
        user_agent: "postit-agent-bluesky-test/0".to_owned(),
        extra_ca_files: vec![ca.to_path_buf()],
    }
}

fn permissive_handles(ca: &Path, request_timeout: Duration) -> HttpHandles {
    let settings = settings(ca, request_timeout);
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

pub fn strict_handles_with(ca: &Path, resolved: &[(&str, SocketAddr)]) -> HttpHandles {
    let settings = settings(ca, Duration::from_secs(5));
    let standard = build_client(&settings).unwrap();
    let user_hosts = postit_http::testkit::build_test_page_client(
        &settings,
        AddressPolicy::strict(),
        resolved,
        false,
    )
    .unwrap();
    let web_pages = postit_http::testkit::build_test_page_client(
        &settings,
        AddressPolicy::strict(),
        &[],
        false,
    )
    .unwrap();
    agent_handles(standard, user_hosts, web_pages)
}

pub struct Fx {
    pub tls: TlsMock,
    pub ctx: TestContext,
    pub agent: BlueskyAgent,
    ca: NamedTempFile,
}

impl Fx {
    pub async fn start() -> Self {
        Self::on(TlsMock::start().await)
    }

    /// A fixture whose HTTP clients give up after `request_timeout`, for timeout tests.
    pub async fn start_with_timeout(request_timeout: Duration) -> Self {
        Self::on_with_timeout(TlsMock::start().await, request_timeout)
    }

    pub fn on(tls: TlsMock) -> Self {
        Self::on_with_timeout(tls, Duration::from_secs(5))
    }

    pub fn on_with_timeout(tls: TlsMock, request_timeout: Duration) -> Self {
        let mut ca = NamedTempFile::new().unwrap();
        ca.write_all(CA_PEM.as_bytes()).unwrap();
        ca.flush().unwrap();
        let mut ctx = TestContext::new();
        ctx.http = permissive_handles(ca.path(), request_timeout);
        let clock = Arc::clone(&ctx.clock);
        let clock: Arc<dyn postit_core::Clock> = clock;
        let agent = BlueskyAgent::new(clock);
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
        fields(HANDLE, PASSWORD, Some(&self.server_field()))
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

    pub async fn verify(&self, fields: &CredentialFields) -> Result<Discovered, AgentError> {
        self.agent
            .verify_credentials(&self.ctx.check_context(Value::Null), fields)
            .await
    }

    pub async fn mount_create(&self, response: Value) {
        self.mount_create_fn(move |_: &Request| {
            ResponseTemplate::new(200).set_body_json(response.clone())
        })
        .await;
    }

    pub async fn mount_create_fn(&self, respond: impl Respond + 'static) {
        mount_post(&self.tls.mock, CREATE, respond).await;
    }

    pub async fn mount_refresh_fn(&self, respond: impl Respond + 'static) {
        mount_post(&self.tls.mock, REFRESH_PATH, respond).await;
    }

    pub async fn mount_profile(&self, response: Value) {
        self.mount_profile_fn(move |_: &Request| {
            ResponseTemplate::new(200).set_body_json(response.clone())
        })
        .await;
    }

    pub async fn mount_profile_fn(&self, respond: impl Respond + 'static) {
        mount_get(&self.tls.mock, PROFILE, respond).await;
    }

    pub async fn create_requests(&self) -> Vec<Request> {
        requests_to(&self.tls.mock, CREATE).await
    }

    pub async fn refresh_requests(&self) -> Vec<Request> {
        requests_to(&self.tls.mock, REFRESH_PATH).await
    }

    pub async fn profile_requests(&self) -> Vec<Request> {
        requests_to(&self.tls.mock, PROFILE).await
    }
}

pub async fn mount_post(server: &MockServer, xrpc: &str, respond: impl Respond + 'static) {
    Mock::given(method("POST"))
        .and(path(format!("/xrpc/{xrpc}")))
        .respond_with(respond)
        .mount(server)
        .await;
}

pub async fn mount_get(server: &MockServer, xrpc: &str, respond: impl Respond + 'static) {
    Mock::given(method("GET"))
        .and(path(format!("/xrpc/{xrpc}")))
        .respond_with(respond)
        .mount(server)
        .await;
}

pub async fn mount_profile_stub(server: &MockServer, body: Value) {
    mount_get(
        server,
        PROFILE,
        ResponseTemplate::new(200).set_body_json(body),
    )
    .await;
}

pub async fn requests_to(server: &MockServer, xrpc: &str) -> Vec<Request> {
    let want = format!("/xrpc/{xrpc}");
    server
        .received_requests()
        .await
        .unwrap_or_default()
        .into_iter()
        .filter(|request| request.url.path() == want)
        .collect()
}

/// The script behind the session-expiry test: tokens are accepted and refreshed by request
/// header, and the test flips the accepted sets between phases.
#[derive(Clone, Default)]
pub struct AuthScript {
    pub accepted_access: Arc<Mutex<HashSet<String>>>,
    pub valid_refresh: Arc<Mutex<Option<String>>>,
    pub create_calls: Arc<AtomicUsize>,
    pub refresh_calls: Arc<AtomicUsize>,
    pub create_fails: Arc<AtomicBool>,
    pub create_identifiers: Arc<Mutex<Vec<String>>>,
    next_refresh: Arc<AtomicUsize>,
}

/// Mounts the session-expiry script's three responders on `fx`'s server.
pub async fn mount_auth_script(fx: &Fx, script: &AuthScript) {
    let create = script.clone();
    fx.mount_create_fn(move |request: &Request| {
        let number = create.create_calls.fetch_add(1, Ordering::SeqCst) + 1;
        let body = body_json(request);
        create
            .create_identifiers
            .lock()
            .unwrap()
            .push(body["identifier"].as_str().unwrap_or_default().to_owned());
        if create.create_fails.load(Ordering::SeqCst) {
            return ResponseTemplate::new(401).set_body_json(json!({
                "error": "AuthenticationRequired",
                "message": "the app password was not accepted",
            }));
        }
        let access = format!("access-{number}");
        let refresh = format!("refresh-{number}");
        create
            .accepted_access
            .lock()
            .unwrap()
            .insert(access.clone());
        *create.valid_refresh.lock().unwrap() = Some(refresh.clone());
        ResponseTemplate::new(200).set_body_json(session_json(&access, &refresh))
    })
    .await;

    let refresh = script.clone();
    fx.mount_refresh_fn(move |request: &Request| {
        refresh.refresh_calls.fetch_add(1, Ordering::SeqCst);
        let auth = request
            .headers
            .get("authorization")
            .and_then(|value| value.to_str().ok())
            .unwrap_or_default();
        let token = auth.strip_prefix("Bearer ").unwrap_or_default();
        let expected = refresh.valid_refresh.lock().unwrap().clone();
        if token.is_empty() || expected.as_deref() != Some(token) {
            return ResponseTemplate::new(401).set_body_json(json!({
                "error": "ExpiredToken",
                "message": "the refresh token has expired",
            }));
        }
        let number = refresh.next_refresh.fetch_add(1, Ordering::SeqCst) + 1;
        let access = format!("access-r{number}");
        let refresh_token = format!("refresh-r{number}");
        refresh
            .accepted_access
            .lock()
            .unwrap()
            .insert(access.clone());
        *refresh.valid_refresh.lock().unwrap() = Some(refresh_token.clone());
        ResponseTemplate::new(200).set_body_json(session_json(&access, &refresh_token))
    })
    .await;

    let profile_script = script.clone();
    fx.mount_profile_fn(move |request: &Request| {
        let auth = request
            .headers
            .get("authorization")
            .and_then(|value| value.to_str().ok())
            .unwrap_or_default();
        let token = auth.strip_prefix("Bearer ").unwrap_or_default();
        if profile_script
            .accepted_access
            .lock()
            .unwrap()
            .contains(token)
        {
            ResponseTemplate::new(200).set_body_json(profile(Some("Ann"), HANDLE, None))
        } else {
            ResponseTemplate::new(401).set_body_json(json!({
                "error": "ExpiredToken",
                "message": "the access token has expired",
            }))
        }
    })
    .await;
}

/// A process-wide log capture, like the link-card test: a thread-local capture can miss
/// events once another test warmed the callsite cache first.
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

/// A closed loopback port: connections to it fail at once.
pub async fn closed_port() -> u16 {
    let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
    let port = listener.local_addr().unwrap().port();
    drop(listener);
    port
}
