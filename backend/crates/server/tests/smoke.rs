use std::io::{Read, Write};
use std::net::{SocketAddr, TcpListener, TcpStream};
use std::time::Duration;

use postit_config::{Environment, RedactedSecret, Settings};
use postit_identity::testkit::TestIssuer;
use postit_server::{Role, StartOptions, start};
use sqlx::PgPool;

fn get(addr: SocketAddr, path: &str) -> (u16, String) {
    get_as(addr, path, None)
}

fn get_as(addr: SocketAddr, path: &str, bearer: Option<&str>) -> (u16, String) {
    let mut stream = TcpStream::connect(addr).unwrap_or_else(|e| unreachable!("connect: {e}"));
    stream
        .set_read_timeout(Some(Duration::from_secs(5)))
        .unwrap_or_default();
    let auth = bearer.map_or_default(|t| format!("Authorization: Bearer {t}\r\n"));
    write!(
        stream,
        "GET {path} HTTP/1.1\r\nHost: localhost\r\n{auth}Connection: close\r\n\r\n"
    )
    .unwrap_or_default();
    let mut response = String::new();
    stream.read_to_string(&mut response).unwrap_or_default();
    let status = response
        .split_whitespace()
        .nth(1)
        .and_then(|s| s.parse().ok())
        .unwrap_or(0);
    (status, response)
}

/// `/ready` polling must not exhaust the 127.0.0.1 bucket before the assertions.
const QUIET_LIMITS: &str = "[rate_limit.unauthenticated]
rate_per_minute = 100000
burst = 100000";

fn config_dir(issuer: &TestIssuer, extra: &str) -> tempfile::TempDir {
    let dir = tempfile::tempdir().unwrap_or_else(|e| unreachable!("tempdir: {e}"));
    let base = std::fs::read_to_string(concat!(
        env!("CARGO_MANIFEST_DIR"),
        "/../../config/default.toml"
    ))
    .unwrap_or_else(|e| unreachable!("default.toml: {e}"));
    std::fs::write(dir.path().join("default.toml"), base).unwrap_or_default();
    let issuer_url = issuer.issuer_url().to_string();
    let dev = format!(
        r#"[server]
public_url = "http://127.0.0.1"
[database]
url = "postgres://localhost:5432/unused"
[auth.oidc]
issuer = "{issuer}"
audiences = ["postit"]
[auth.bootstrap]
admin_email = "admin@postit.test"
[mail]
from_address = "noreply@postit.test"
[mail.smtp]
host = "127.0.0.1"
port = 2525
tls = "none"
[app]
public_url = "http://127.0.0.1:44315"
[vault.keys]
1 = "insecure-dev-only-vault-key-00001"
[media]
storage_root = '{media}'
signing_key = "smoke-media-signing-key-0123456789"

[email]
signing_key = "smoke-email-signing-key-0123456789"
hash_key = "smoke-email-hash-key-0123456789abcdef"
{extra}
"#,
        issuer = issuer_url.trim_end_matches('/'),
        media = dir.path().join("media").display()
    );
    std::fs::write(dir.path().join("development.toml"), dev).unwrap_or_default();
    dir
}

fn settings(dir: &tempfile::TempDir) -> Settings {
    settings_with(dir, [])
}

fn settings_with<const N: usize>(dir: &tempfile::TempDir, extra: [(&str, &str); N]) -> Settings {
    let base = [
        ("POSTIT__DATABASE__USERNAME", "unused"),
        ("POSTIT__DATABASE__PASSWORD", "unused"),
        ("POSTIT__AUDIT__PSEUDONYM_KEY", "smoke-key"),
    ];
    postit_config::load_with(
        Environment::Development,
        dir.path(),
        base.into_iter()
            .chain(extra)
            .map(|(k, v)| (k.to_string(), v.to_string())),
    )
    .unwrap_or_else(|e| unreachable!("config: {e}"))
}

fn listener() -> TcpListener {
    TcpListener::bind("127.0.0.1:0").unwrap_or_else(|e| unreachable!("bind: {e}"))
}

async fn wait_ready(addr: SocketAddr) -> bool {
    tokio::task::spawn_blocking(move || {
        for _ in 0..100 {
            if get(addr, "/ready").0 == 200 {
                return true;
            }
            std::thread::sleep(Duration::from_millis(100));
        }
        false
    })
    .await
    .unwrap_or(false)
}

#[sqlx::test(migrations = "../data/migrations")]
async fn role_all_serves_health_and_ready_on_both_ports_and_shuts_down(pool: PgPool) {
    let issuer = TestIssuer::start().await;
    let dir = config_dir(&issuer, QUIET_LIMITS);
    let running = start(StartOptions {
        env: Environment::Development,
        role: Role::All,
        settings: settings(&dir),
        db: Some(postit_data::Db::from_pool(pool)),
        api_listener: Some(listener()),
        worker_listener: Some(listener()),
        internal_listener: None,
    })
    .await
    .unwrap_or_else(|e| unreachable!("start: {e:#}"));

    let (Some(api_addr), Some(worker_addr)) = (running.api_addr, running.worker_addr) else {
        unreachable!("role all binds both ports");
    };
    assert!(wait_ready(api_addr).await, "api port must become ready");
    assert!(
        wait_ready(worker_addr).await,
        "worker port must become ready"
    );
    let health = tokio::task::spawn_blocking(move || {
        (get(api_addr, "/health").0, get(worker_addr, "/health").0)
    })
    .await
    .unwrap_or_default();
    assert_eq!(health, (200, 200));

    // A real API request through the real composition root: the client-IP layer needs the
    // peer address from `into_make_service_with_connect_info`, else this is a 500.
    let (status, body) = tokio::task::spawn_blocking(move || get(api_addr, "/api/v1/auth/config"))
        .await
        .unwrap_or_default();
    assert_eq!(
        status, 200,
        "API request must not 500 for missing ConnectInfo: {body}"
    );
    assert!(body.contains("client_id"), "auth config body: {body}");

    let probe = tokio::task::spawn_blocking(move || postit_server::healthcheck::probe(api_addr))
        .await
        .unwrap_or_else(|e| unreachable!("join: {e}"));
    assert!(probe.is_ok(), "healthcheck against the API port: {probe:?}");

    running.shutdown.cancel();
    let finished = tokio::time::timeout(Duration::from_secs(40), running.handle).await;
    assert!(
        matches!(finished, Ok(Ok(Ok(())))),
        "clean shutdown, got {finished:?}"
    );
}

#[sqlx::test(migrations = "../data/migrations")]
async fn role_worker_serves_only_the_worker_port(pool: PgPool) {
    let issuer = TestIssuer::start().await;
    let dir = config_dir(&issuer, QUIET_LIMITS);
    let running = start(StartOptions {
        env: Environment::Development,
        role: Role::Worker,
        settings: settings(&dir),
        db: Some(postit_data::Db::from_pool(pool)),
        api_listener: None,
        worker_listener: Some(listener()),
        internal_listener: None,
    })
    .await
    .unwrap_or_else(|e| unreachable!("start: {e:#}"));
    assert!(running.api_addr.is_none());
    let Some(worker_addr) = running.worker_addr else {
        unreachable!("worker role binds the worker port");
    };
    assert!(
        wait_ready(worker_addr).await,
        "worker readiness comes from WorkerHealth"
    );
    running.shutdown.cancel();
    let finished = tokio::time::timeout(Duration::from_secs(40), running.handle).await;
    assert!(
        matches!(finished, Ok(Ok(Ok(())))),
        "clean shutdown, got {finished:?}"
    );
}

#[sqlx::test(migrations = "../data/migrations")]
async fn changed_hash_key_refuses_to_start(pool: PgPool) {
    let issuer = TestIssuer::start().await;
    let dir = config_dir(&issuer, QUIET_LIMITS);
    let connect = (*pool.connect_options()).clone();
    let first = sqlx::postgres::PgPoolOptions::new()
        .max_connections(4)
        .connect_with(connect.clone())
        .await
        .unwrap_or_else(|e| unreachable!("pool: {e}"));
    let running = start(StartOptions {
        env: Environment::Development,
        role: Role::Api,
        settings: settings(&dir),
        db: Some(postit_data::Db::from_pool(first)),
        api_listener: Some(listener()),
        worker_listener: None,
        internal_listener: None,
    })
    .await
    .unwrap_or_else(|e| unreachable!("first start: {e:#}"));
    shuts_down_cleanly(running).await;

    let mut changed = settings(&dir);
    changed.email.hash_key = Some(RedactedSecret::from(
        "rotated-email-hash-key-0123456789".to_owned(),
    ));
    for (role, api, worker) in [
        (Role::Api, Some(listener()), None),
        (Role::Worker, None, Some(listener())),
    ] {
        let second = sqlx::postgres::PgPoolOptions::new()
            .max_connections(4)
            .connect_with(connect.clone())
            .await
            .unwrap_or_else(|e| unreachable!("pool: {e}"));
        let result = start(StartOptions {
            env: Environment::Development,
            role,
            settings: changed.clone(),
            db: Some(postit_data::Db::from_pool(second)),
            api_listener: api,
            worker_listener: worker,
            internal_listener: None,
        })
        .await;
        let message = result.err().map_or_default(|e| format!("{e:#}"));
        assert!(
            message.contains(
                "email.hash_key is not the key this database was created with; restore the original key"
            ),
            "{role:?}: {message}"
        );
    }
}

#[sqlx::test(migrations = "../data/migrations")]
async fn wildcard_cors_origin_is_a_startup_error(pool: PgPool) {
    let issuer = TestIssuer::start().await;
    let dir = config_dir(&issuer, "[cors]\nallowed_origins = [\"*\"]");
    let result = start(StartOptions {
        env: Environment::Development,
        role: Role::Api,
        settings: settings(&dir),
        db: Some(postit_data::Db::from_pool(pool)),
        api_listener: Some(listener()),
        worker_listener: None,
        internal_listener: None,
    })
    .await;
    let message = result.err().map_or_default(|e| format!("{e:#}"));
    assert!(message.contains("cors.allowed_origins"), "got: {message}");
}

fn site() -> tempfile::TempDir {
    let dir = tempfile::tempdir().unwrap_or_else(|e| unreachable!("tempdir: {e}"));
    std::fs::write(dir.path().join("index.html"), "<html>app</html>").unwrap_or_default();
    dir
}

async fn shuts_down_cleanly(running: postit_server::RunningServer) {
    running.shutdown.cancel();
    let finished = tokio::time::timeout(Duration::from_secs(40), running.handle).await;
    assert!(
        matches!(finished, Ok(Ok(Ok(())))),
        "clean shutdown, got {finished:?}"
    );
}

#[sqlx::test(migrations = "../data/migrations")]
async fn web_root_without_index_html_fails_startup(pool: PgPool) {
    let issuer = TestIssuer::start().await;
    let dir = config_dir(&issuer, QUIET_LIMITS);
    let empty = tempfile::tempdir().unwrap_or_else(|e| unreachable!("tempdir: {e}"));
    let mut s = settings(&dir);
    s.server.web.enabled = true;
    s.server.web.root = Some(empty.path().to_path_buf());
    let result = start(StartOptions {
        env: Environment::Development,
        role: Role::Api,
        settings: s,
        db: Some(postit_data::Db::from_pool(pool)),
        api_listener: Some(listener()),
        worker_listener: None,
        internal_listener: None,
    })
    .await;
    let err = result.err().map_or_default(|e| format!("{e:#}"));
    assert!(err.contains("index.html"), "got {err:?}");
}

#[sqlx::test(migrations = "../data/migrations")]
async fn web_bind_serves_the_app_on_its_own_port(pool: PgPool) {
    let issuer = TestIssuer::start().await;
    let dir = config_dir(&issuer, QUIET_LIMITS);
    let site = site();
    let mut s = settings(&dir);
    s.server.web.enabled = true;
    s.server.web.root = Some(site.path().to_path_buf());
    s.server.web.bind = Some("127.0.0.1:0".to_string());
    s.server.web.api_base_url = "http://127.0.0.1:1".parse().ok();
    let running = start(StartOptions {
        env: Environment::Development,
        role: Role::All,
        settings: s,
        db: Some(postit_data::Db::from_pool(pool)),
        api_listener: Some(listener()),
        worker_listener: Some(listener()),
        internal_listener: None,
    })
    .await
    .unwrap_or_else(|e| unreachable!("start: {e:#}"));
    let Some(web_addr) = running.web_addr else {
        unreachable!("server.web.bind gives the app its own listener");
    };
    let (status, body) = tokio::task::spawn_blocking(move || get(web_addr, "/users/1"))
        .await
        .unwrap_or_default();
    assert_eq!(status, 200);
    assert!(body.contains("<html>app</html>"), "{body}");
    let (_, config) = tokio::task::spawn_blocking(move || get(web_addr, "/config.json"))
        .await
        .unwrap_or_default();
    assert!(config.contains(r#""ENV":"development""#), "{config}");
    assert!(config.contains("http://127.0.0.1:1"), "{config}");
    let (status, body) = tokio::task::spawn_blocking(move || get(web_addr, "/api/v1/me"))
        .await
        .unwrap_or_default();
    assert_eq!(status, 404);
    assert!(!body.contains("<html>"), "{body}");
    shuts_down_cleanly(running).await;
}

#[sqlx::test(migrations = "../data/migrations")]
async fn web_on_the_api_port_keeps_api_404s_and_skips_rate_limits(pool: PgPool) {
    let issuer = TestIssuer::start().await;
    // A tiny bucket, so the rate limiter would trip well inside the loop below.
    let dir = config_dir(
        &issuer,
        "[rate_limit.unauthenticated]
rate_per_minute = 1
burst = 3",
    );
    let site = site();
    let mut s = settings(&dir);
    s.server.web.enabled = true;
    s.server.web.root = Some(site.path().to_path_buf());
    let running = start(StartOptions {
        env: Environment::Development,
        role: Role::Api,
        settings: s,
        db: Some(postit_data::Db::from_pool(pool)),
        api_listener: Some(listener()),
        worker_listener: None,
        internal_listener: None,
    })
    .await
    .unwrap_or_else(|e| unreachable!("start: {e:#}"));
    let Some(api_addr) = running.api_addr else {
        unreachable!("api role binds the api port");
    };
    let (spa, nope, health, statuses) = tokio::task::spawn_blocking(move || {
        let spa = get(api_addr, "/users/1");
        let nope = get(api_addr, "/api/v1/nope");
        let health = get(api_addr, "/health");
        let statuses: Vec<u16> = (0..10).map(|_| get(api_addr, "/").0).collect();
        (spa, nope, health, statuses)
    })
    .await
    .unwrap_or_default();
    assert_eq!(spa.0, 200);
    assert!(spa.1.contains("<html>app</html>"));
    assert_eq!(nope.0, 404);
    assert!(
        nope.1.to_lowercase().contains("application/problem+json"),
        "{}",
        nope.1
    );
    assert_eq!(health.0, 200);
    assert_eq!(statuses, vec![200; 10]);
    shuts_down_cleanly(running).await;
}

#[sqlx::test(migrations = "../data/migrations")]
async fn worker_role_ignores_server_web(pool: PgPool) {
    let issuer = TestIssuer::start().await;
    let dir = config_dir(&issuer, QUIET_LIMITS);
    let empty = tempfile::tempdir().unwrap_or_else(|e| unreachable!("tempdir: {e}"));
    let mut s = settings(&dir);
    s.server.web.enabled = true;
    s.server.web.root = Some(empty.path().to_path_buf());
    let running = start(StartOptions {
        env: Environment::Development,
        role: Role::Worker,
        settings: s,
        db: Some(postit_data::Db::from_pool(pool)),
        api_listener: None,
        worker_listener: Some(listener()),
        internal_listener: None,
    })
    .await
    .unwrap_or_else(|e| unreachable!("start: {e:#}"));
    let Some(worker_addr) = running.worker_addr else {
        unreachable!("worker role binds the worker port");
    };
    assert!(wait_ready(worker_addr).await);
    let (status, _) = tokio::task::spawn_blocking(move || get(worker_addr, "/"))
        .await
        .unwrap_or_default();
    assert_eq!(status, 404);
    shuts_down_cleanly(running).await;
}

#[sqlx::test(migrations = "../data/migrations")]
async fn api_refuses_to_start_when_legal_path_is_missing(pool: PgPool) {
    let issuer = TestIssuer::start().await;
    let dir = config_dir(&issuer, QUIET_LIMITS);
    let mut s = settings(&dir);
    s.legal.privacy_path = Some("/nonexistent/privacy.md".into());
    let result = start(StartOptions {
        env: Environment::Development,
        role: Role::Api,
        settings: s,
        db: Some(postit_data::Db::from_pool(pool)),
        api_listener: Some(listener()),
        worker_listener: None,
        internal_listener: None,
    })
    .await;
    let message = match result {
        Ok(running) => {
            running.shutdown.cancel();
            unreachable!("a missing legal file must fail API startup")
        }
        Err(err) => format!("{err:#}"),
    };
    assert!(message.contains("legal.privacy_path"), "got: {message}");
}

#[sqlx::test(migrations = "../data/migrations")]
async fn worker_starts_when_legal_path_is_missing(pool: PgPool) {
    let issuer = TestIssuer::start().await;
    let dir = config_dir(&issuer, QUIET_LIMITS);
    let mut s = settings(&dir);
    s.legal.privacy_path = Some("/nonexistent/privacy.md".into());
    let running = start(StartOptions {
        env: Environment::Development,
        role: Role::Worker,
        settings: s,
        db: Some(postit_data::Db::from_pool(pool)),
        api_listener: None,
        worker_listener: Some(listener()),
        internal_listener: None,
    })
    .await
    .unwrap_or_else(|e| unreachable!("worker must start without legal files: {e:#}"));
    let Some(worker_addr) = running.worker_addr else {
        unreachable!("worker role binds the worker port");
    };
    assert!(wait_ready(worker_addr).await);
    shuts_down_cleanly(running).await;
}

#[sqlx::test(migrations = "../data/migrations")]
async fn api_serves_configured_legal_page_and_reports_auth_config(pool: PgPool) {
    let issuer = TestIssuer::start().await;
    let dir = config_dir(&issuer, QUIET_LIMITS);
    let legal = tempfile::tempdir().unwrap_or_else(|e| unreachable!("tempdir: {e}"));
    std::fs::write(
        legal.path().join("privacy.md"),
        "## Data we collect\n\nAccount details and content.\n",
    )
    .unwrap_or_default();
    let site = site();
    let mut s = settings(&dir);
    s.legal.privacy_path = Some(legal.path().join("privacy.md"));
    s.server.web.enabled = true;
    s.server.web.root = Some(site.path().to_path_buf());
    let running = start(StartOptions {
        env: Environment::Development,
        role: Role::All,
        settings: s,
        db: Some(postit_data::Db::from_pool(pool)),
        api_listener: Some(listener()),
        worker_listener: Some(listener()),
        internal_listener: None,
    })
    .await
    .unwrap_or_else(|e| unreachable!("start: {e:#}"));
    let Some(api_addr) = running.api_addr else {
        unreachable!("role all binds the api port");
    };
    assert!(wait_ready(api_addr).await);
    let (page, config) = tokio::task::spawn_blocking(move || {
        (
            get(api_addr, "/legal/privacy"),
            get(api_addr, "/api/v1/auth/config"),
        )
    })
    .await
    .unwrap_or_default();
    assert_eq!(page.0, 200, "legal page: {}", page.1);
    assert!(page.1.contains("Data we collect"), "{}", page.1);
    assert!(
        !page.1.contains("<html>app</html>"),
        "the SPA fallback must not answer /legal: {}",
        page.1
    );
    assert_eq!(config.0, 200, "auth config: {}", config.1);
    assert!(config.1.contains("\"legal\""), "{}", config.1);
    assert!(config.1.contains("\"privacy\":true"), "{}", config.1);
    shuts_down_cleanly(running).await;
}

#[test]
fn role_defaults_to_all_in_development_only() {
    assert_eq!(
        Role::resolve(None, Environment::Development).ok(),
        Some(Role::All)
    );
    assert!(Role::resolve(None, Environment::Production).is_err());
    assert_eq!(
        Role::resolve(Some("worker"), Environment::Qa).ok(),
        Some(Role::Worker)
    );
    assert!(Role::resolve(Some("both"), Environment::Development).is_err());
}

/// An access token from `client`, as the identity provider would mint it for that app.
fn token_from(issuer: &TestIssuer, sub: &str, client: &str) -> String {
    let now = std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .unwrap_or_else(|e| unreachable!("clock: {e}"));
    let exp = now.as_secs() + 3600;
    issuer.mint(
        &serde_json::json!({
            "sub": sub,
            "iss": issuer.issuer_url().to_string().trim_end_matches('/'),
            "aud": "postit",
            "exp": exp,
            "email": format!("{sub}@postit.test"),
            "email_verified": true,
            "name": sub,
            "client_id": client,
        }),
        jsonwebtoken::Algorithm::RS256,
    )
}

#[sqlx::test(migrations = "../data/migrations")]
async fn configured_mobile_clients_are_accepted_and_unlisted_clients_get_401(pool: PgPool) {
    let issuer = TestIssuer::start().await;
    let dir = config_dir(&issuer, QUIET_LIMITS);
    let mut s = settings(&dir);
    // allowed_clients stays empty, so the default (every configured client) applies.
    s.auth.oidc.android_client_id = Some("postit-android".into());
    let running = start(StartOptions {
        env: Environment::Development,
        role: Role::Api,
        settings: s,
        db: Some(postit_data::Db::from_pool(pool)),
        api_listener: Some(listener()),
        worker_listener: None,
        internal_listener: None,
    })
    .await
    .unwrap_or_else(|e| unreachable!("start: {e:#}"));
    let Some(api_addr) = running.api_addr else {
        unreachable!("api role binds the api port");
    };
    assert!(wait_ready(api_addr).await);

    let web = token_from(&issuer, "web-user", "postit-app");
    let android = token_from(&issuer, "android-user", "postit-android");
    let ios = token_from(&issuer, "ios-user", "postit-ios");
    let (web, android, ios) = tokio::task::spawn_blocking(move || {
        (
            get_as(api_addr, "/api/v1/me", Some(&web)),
            get_as(api_addr, "/api/v1/me", Some(&android)),
            get_as(api_addr, "/api/v1/me", Some(&ios)),
        )
    })
    .await
    .unwrap_or_default();
    // A first sign-in provisions a pending user, and /me answers 200 for it.
    assert_eq!(web.0, 200, "web client: {}", web.1);
    assert_eq!(android.0, 200, "configured Android client: {}", android.1);
    // iOS is not configured in this deployment, so its client is not allowed.
    assert_eq!(ios.0, 401, "unconfigured iOS client: {}", ios.1);
    assert!(ios.1.contains("unauthenticated"), "{}", ios.1);
    shuts_down_cleanly(running).await;
}

#[sqlx::test(migrations = "../data/migrations")]
async fn the_api_serves_the_account_routes(pool: PgPool) {
    let issuer = TestIssuer::start().await;
    let dir = config_dir(&issuer, QUIET_LIMITS);
    let running = start(StartOptions {
        env: Environment::Development,
        role: Role::Api,
        settings: settings(&dir),
        db: Some(postit_data::Db::from_pool(pool)),
        api_listener: Some(listener()),
        worker_listener: None,
        internal_listener: None,
    })
    .await
    .unwrap_or_else(|e| unreachable!("start: {e:#}"));
    let Some(api_addr) = running.api_addr else {
        unreachable!("api role binds the api port");
    };
    assert!(wait_ready(api_addr).await);

    // `admin` matches `auth.bootstrap.admin_email`, so the first sign-in is an active admin.
    let admin = token_from(&issuer, "admin", "postit-app");
    let (status, body) =
        tokio::task::spawn_blocking(move || get_as(api_addr, "/api/v1/accounts", Some(&admin)))
            .await
            .unwrap_or_default();

    assert_eq!(status, 200, "{body}");
    assert!(body.contains("\"total\":0"), "{body}");
    shuts_down_cleanly(running).await;
}

const IDENTITY_MAIL_KEY: &str = "smoke-identity-mail-signing-key";
const IDENTITY_MAIL_CONFIG: &str = "[identity_mail]
enabled = true
bind = \"127.0.0.1:0\"";
const IDENTITY_MAIL_FIXTURE: &str =
    include_str!("../../mail/tests/fixtures/zitadel/verify_email_code.json");

fn zitadel_signature(body: &str) -> String {
    use hmac::{Hmac, Mac};
    let t = chrono::Utc::now().timestamp();
    let mut mac = Hmac::<sha2::Sha256>::new_from_slice(IDENTITY_MAIL_KEY.as_bytes())
        .unwrap_or_else(|e| unreachable!("hmac key: {e}"));
    mac.update(format!("{t}.").as_bytes());
    mac.update(body.as_bytes());
    format!("t={t},v1={}", hex::encode(mac.finalize().into_bytes()))
}

fn post_identity_mail(addr: SocketAddr) -> u16 {
    let body = IDENTITY_MAIL_FIXTURE;
    let mut stream = TcpStream::connect(addr).unwrap_or_else(|e| unreachable!("connect: {e}"));
    stream
        .set_read_timeout(Some(Duration::from_secs(30)))
        .unwrap_or_default();
    write!(
        stream,
        "POST /internal/identity-mail HTTP/1.1\r\nHost: localhost\r\nContent-Type: application/json\r\nZitadel-Signature: {}\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{body}",
        zitadel_signature(body),
        body.len()
    )
    .unwrap_or_default();
    let mut response = String::new();
    stream.read_to_string(&mut response).unwrap_or_default();
    response
        .split_whitespace()
        .nth(1)
        .and_then(|s| s.parse().ok())
        .unwrap_or(0)
}

#[sqlx::test(migrations = "../data/migrations")]
async fn identity_mail_listener_is_separate_from_the_api(pool: PgPool) {
    let issuer = TestIssuer::start().await;
    let dir = config_dir(
        &issuer,
        &format!(
            "{QUIET_LIMITS}
{IDENTITY_MAIL_CONFIG}"
        ),
    );
    let running = start(StartOptions {
        env: Environment::Development,
        role: Role::Api,
        settings: settings_with(
            &dir,
            [("POSTIT__IDENTITY_MAIL__SIGNING_KEY", IDENTITY_MAIL_KEY)],
        ),
        db: Some(postit_data::Db::from_pool(pool)),
        api_listener: Some(listener()),
        worker_listener: None,
        internal_listener: Some(listener()),
    })
    .await
    .unwrap_or_else(|e| unreachable!("start: {e:#}"));
    let (Some(api_addr), Some(internal_addr)) = (running.api_addr, running.internal_addr) else {
        unreachable!("an enabled webhook binds its own listener");
    };
    assert_ne!(api_addr, internal_addr);

    let (on_internal, on_api) = tokio::task::spawn_blocking(move || {
        (
            post_identity_mail(internal_addr),
            post_identity_mail(api_addr),
        )
    })
    .await
    .unwrap_or_default();

    // No SMTP server runs, so the send fails (503), but the signature was accepted.
    assert_ne!(on_internal, 401, "a correctly signed request must verify");
    assert!(
        matches!(on_internal, 204 | 502 | 503),
        "internal status {on_internal}"
    );
    assert_eq!(on_api, 404, "the API port must not serve the webhook");
    shuts_down_cleanly(running).await;
}

#[sqlx::test(migrations = "../data/migrations")]
async fn identity_mail_disabled_binds_nothing(pool: PgPool) {
    let issuer = TestIssuer::start().await;
    let dir = config_dir(&issuer, QUIET_LIMITS);
    let running = start(StartOptions {
        env: Environment::Development,
        role: Role::Api,
        settings: settings(&dir),
        db: Some(postit_data::Db::from_pool(pool)),
        api_listener: Some(listener()),
        worker_listener: None,
        internal_listener: None,
    })
    .await
    .unwrap_or_else(|e| unreachable!("start: {e:#}"));
    assert!(running.internal_addr.is_none());
    shuts_down_cleanly(running).await;
}
