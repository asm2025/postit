//! The development server's mock OAuth provider: the approval page, the token and revoke routes, and one
//! connect through the real account service. Served over loopback HTTP, as a browser and the engine reach it.

#![allow(clippy::unwrap_used, clippy::expect_used, clippy::panic)]

use std::net::SocketAddr;
use std::sync::Arc;

use base64::Engine as _;
use base64::engine::general_purpose::URL_SAFE_NO_PAD;
use postit_agent_mock::MockAgent;
use postit_config::{Environment, Settings};
use postit_core::{Agent, AgentRegistry, PlatformId};
use postit_data::OwnerScope;
use postit_data::audit::AuditContext;
use postit_data::testkit::seed_user;
use postit_jobs::JobQueue;
use postit_mail::MailOutbox;
use postit_oauth::CallbackParams;
use postit_server::{compose, dev_oauth};
use reqwest::StatusCode;
use secrecy::SecretString;
use sha2::{Digest as _, Sha256};
use sqlx::PgPool;
use url::Url;

const OAUTH: &str = "mock_oauth";
const CLIENT_ID: &str = "postit-dev";
const CLIENT_SECRET: &str = "postit-dev-secret-value";
const DONE: &str = "http://127.0.0.1:44315/oauth-done";

/// A development configuration whose public URL is `public_url`, with or without `[platforms.mock_oauth]`.
fn config_dir(public_url: &str, with_platform: bool) -> tempfile::TempDir {
    let dir = tempfile::tempdir().unwrap();
    let base = std::fs::read_to_string(concat!(
        env!("CARGO_MANIFEST_DIR"),
        "/../../config/default.toml"
    ))
    .unwrap();
    std::fs::write(dir.path().join("default.toml"), base).unwrap();
    let platform = if with_platform {
        format!(
            "[platforms.{OAUTH}]\nclient_id = \"{CLIENT_ID}\"\nclient_secret = \"{CLIENT_SECRET}\"\n"
        )
    } else {
        String::new()
    };
    let dev = format!(
        r#"[server]
public_url = "{public_url}"
[database]
url = "postgres://localhost:5432/unused"
[auth.oidc]
issuer = "http://127.0.0.1:1/"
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
signing_key = "dev-oauth-media-signing-key-01234"
[email]
signing_key = "dev-oauth-email-signing-key-01234"
hash_key = "dev-oauth-email-hash-key-0123456789"
{platform}"#,
        media = dir.path().display()
    );
    std::fs::write(dir.path().join("development.toml"), dev).unwrap();
    dir
}

fn settings(dir: &tempfile::TempDir) -> Settings {
    let vars = [
        ("POSTIT__DATABASE__USERNAME", "unused"),
        ("POSTIT__DATABASE__PASSWORD", "unused"),
        ("POSTIT__AUDIT__PSEUDONYM_KEY", "dev-oauth-key"),
    ];
    postit_config::load_with(
        Environment::Development,
        dir.path(),
        vars.into_iter().map(|(k, v)| (k.to_owned(), v.to_owned())),
    )
    .unwrap()
}

/// The development router served on loopback, with the settings it was built from.
struct Dev {
    addr: SocketAddr,
    settings: Settings,
    http: reqwest::Client,
    _dir: tempfile::TempDir,
}

async fn serve() -> Dev {
    let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
    let addr = listener.local_addr().unwrap();
    let dir = config_dir(&format!("http://{addr}"), true);
    let settings = settings(&dir);
    let router = dev_oauth::router(&settings, Environment::Development)
        .unwrap()
        .expect("configured");
    tokio::spawn(async move {
        axum::serve(listener, router).await.unwrap();
    });
    Dev {
        addr,
        settings,
        // A browser follows the redirect to the app; the tests read it instead.
        #[allow(clippy::disallowed_methods)] // a test client against a local listener
        http: reqwest::Client::builder()
            .redirect(reqwest::redirect::Policy::none())
            .build()
            .unwrap(),
        _dir: dir,
    }
}

impl Dev {
    fn url(&self, path: &str) -> String {
        format!("http://{}/dev/mock-oauth/{path}", self.addr)
    }

    /// The callback the engine registers for `mock_oauth`: the one `redirect_uri` the provider accepts.
    fn callback(&self) -> String {
        postit_oauth::redirect_uri(
            &self.settings.server.public_url,
            &PlatformId::new(OAUTH).unwrap(),
        )
        .to_string()
    }

    fn authorize_query(&self, state: &str, challenge: &str) -> Vec<(String, String)> {
        vec![
            ("response_type".to_owned(), "code".to_owned()),
            ("client_id".to_owned(), CLIENT_ID.to_owned()),
            ("redirect_uri".to_owned(), self.callback()),
            ("scope".to_owned(), "read write".to_owned()),
            ("state".to_owned(), state.to_owned()),
            ("code_challenge".to_owned(), challenge.to_owned()),
            ("code_challenge_method".to_owned(), "S256".to_owned()),
        ]
    }

    async fn page(&self, query: &[(String, String)]) -> reqwest::Response {
        self.http
            .get(self.url("authorize"))
            .query(query)
            .send()
            .await
            .unwrap()
    }

    /// The decision form's fields as the page posts them: its query, plus the button pressed.
    async fn decide(&self, query: &[(String, String)], decision: &str) -> reqwest::Response {
        let mut fields = query.to_vec();
        fields.push(("decision".to_owned(), decision.to_owned()));
        self.http
            .post(self.url("authorize"))
            .form(&fields)
            .send()
            .await
            .unwrap()
    }

    async fn token(&self, form: &[(&str, &str)], secret: &str) -> reqwest::Response {
        self.http
            .post(self.url("token"))
            .basic_auth(CLIENT_ID, Some(secret))
            .form(form)
            .send()
            .await
            .unwrap()
    }
}

fn challenge_of(verifier: &str) -> String {
    URL_SAFE_NO_PAD.encode(Sha256::digest(verifier.as_bytes()))
}

fn location(response: &reqwest::Response) -> Url {
    assert_eq!(response.status(), StatusCode::SEE_OTHER);
    Url::parse(response.headers()["location"].to_str().unwrap()).unwrap()
}

fn param(url: &Url, name: &str) -> Option<String> {
    url.query_pairs()
        .find(|(k, _)| k == name)
        .map(|(_, v)| v.into_owned())
}

#[tokio::test]
async fn a_server_without_the_platform_configured_serves_nothing() {
    let dir = config_dir("http://127.0.0.1:1", false);
    assert!(
        dev_oauth::router(&settings(&dir), Environment::Development)
            .unwrap()
            .is_none()
    );
}

#[tokio::test]
async fn authorize_refuses_an_unknown_client_and_a_foreign_redirect() {
    let dev = serve().await;
    let mut query = dev.authorize_query("s1", "c");
    query[1].1 = "someone-else".to_owned();
    assert_eq!(dev.page(&query).await.status(), StatusCode::BAD_REQUEST);

    let mut query = dev.authorize_query("s1", "c");
    query[2].1 = "https://evil.example/callback".to_owned();
    let response = dev.page(&query).await;
    assert_eq!(response.status(), StatusCode::BAD_REQUEST);
    assert!(response.headers().get("location").is_none());

    // The decision is checked again: a tampered form never redirects off the callback.
    let mut tampered = dev.authorize_query("s1", "c");
    tampered[2].1 = "https://evil.example/callback".to_owned();
    let response = dev.decide(&tampered, "approve").await;
    assert_eq!(response.status(), StatusCode::BAD_REQUEST);
    assert!(response.headers().get("location").is_none());
}

#[tokio::test]
async fn the_approval_page_is_locked_down_and_escapes_what_it_echoes() {
    let dev = serve().await;
    let hostile = r#""><script>alert(1)</script>"#;
    let response = dev.page(&dev.authorize_query(hostile, "c")).await;
    assert_eq!(response.status(), StatusCode::OK);
    let headers = response.headers().clone();
    // `form-action` is checked on every redirect of the decision: the callback (`'self'`), then the
    // web app's `/oauth-done` on its own port, or the mobile app's scheme.
    assert_eq!(
        headers["content-security-policy"],
        "default-src 'none'; style-src 'unsafe-inline'; \
         form-action 'self' http://127.0.0.1:44315 postit-dev:; frame-ancestors 'none'"
    );
    assert_eq!(headers["cache-control"], "no-store");
    assert_eq!(headers["referrer-policy"], "no-referrer");
    assert_eq!(headers["x-content-type-options"], "nosniff");
    assert!(
        headers["content-type"]
            .to_str()
            .unwrap()
            .starts_with("text/html")
    );
    let body = response.text().await.unwrap();
    assert!(!body.contains("<script>"), "{body}");
    assert!(body.contains("&lt;script&gt;"), "{body}");
    assert!(body.contains("Approve") && body.contains("Deny"));
}

#[tokio::test]
async fn approve_redirects_with_a_code_and_the_same_state() {
    let dev = serve().await;
    let query = dev.authorize_query("state-123", "c");
    let to = location(&dev.decide(&query, "approve").await);
    assert_eq!(
        format!("{}://{}{}", to.scheme(), to.authority(), to.path()),
        dev.callback()
    );
    assert_eq!(param(&to, "state").as_deref(), Some("state-123"));
    assert!(param(&to, "code").is_some_and(|c| !c.is_empty()));
    assert!(param(&to, "error").is_none());
}

#[tokio::test]
async fn deny_redirects_with_access_denied_and_the_same_state() {
    let dev = serve().await;
    let query = dev.authorize_query("state-9", "c");
    let to = location(&dev.decide(&query, "deny").await);
    assert_eq!(param(&to, "error").as_deref(), Some("access_denied"));
    assert_eq!(param(&to, "state").as_deref(), Some("state-9"));
    assert!(param(&to, "code").is_none());
}

#[tokio::test]
async fn only_the_code_flow_is_served() {
    let dev = serve().await;
    for response_type in [Some("token"), Some("garbage"), None] {
        let mut query = dev.authorize_query("state-7", "c");
        match response_type {
            Some(value) => query[0].1 = value.to_owned(),
            None => {
                query.remove(0);
            }
        }
        for response in [dev.page(&query).await, dev.decide(&query, "approve").await] {
            let to = location(&response);
            assert_eq!(
                param(&to, "error").as_deref(),
                Some("unsupported_response_type"),
                "{response_type:?}"
            );
            assert_eq!(param(&to, "state").as_deref(), Some("state-7"));
            assert!(param(&to, "code").is_none());
        }
    }
}

#[tokio::test]
async fn the_code_is_accepted_once_at_the_token_route() {
    let dev = serve().await;
    let query = dev.authorize_query("s", &challenge_of("verifier-1"));
    let code = param(&location(&dev.decide(&query, "approve").await), "code").unwrap();
    let callback = dev.callback();
    let exchange = [
        ("grant_type", "authorization_code"),
        ("code", code.as_str()),
        ("code_verifier", "verifier-1"),
        ("redirect_uri", callback.as_str()),
    ];
    let first = dev.token(&exchange, CLIENT_SECRET).await;
    assert_eq!(first.status(), StatusCode::OK);
    assert_eq!(first.headers()["cache-control"], "no-store");
    let tokens: serde_json::Value = first.json().await.unwrap();
    assert_eq!(tokens["token_type"], "Bearer");
    assert!(tokens["refresh_token"].is_string());

    let second = dev.token(&exchange, CLIENT_SECRET).await;
    assert_eq!(second.status(), StatusCode::BAD_REQUEST);
    let error: serde_json::Value = second.json().await.unwrap();
    assert_eq!(error["error"], "invalid_grant");
}

#[tokio::test]
async fn a_code_the_server_never_issued_is_refused() {
    let dev = serve().await;
    let made_up = dev
        .token(
            &[("grant_type", "authorization_code"), ("code", "made-up")],
            CLIENT_SECRET,
        )
        .await;
    assert_eq!(made_up.status(), StatusCode::BAD_REQUEST);
    let none = dev
        .token(&[("grant_type", "authorization_code")], CLIENT_SECRET)
        .await;
    assert_eq!(none.status(), StatusCode::BAD_REQUEST);
}

#[tokio::test]
async fn a_wrong_secret_is_unauthorized() {
    let dev = serve().await;
    let response = dev
        .token(
            &[("grant_type", "refresh_token"), ("refresh_token", "r")],
            "not-the-secret",
        )
        .await;
    assert_eq!(response.status(), StatusCode::UNAUTHORIZED);
    let error: serde_json::Value = response.json().await.unwrap();
    assert_eq!(error["error"], "invalid_client");
}

#[tokio::test]
async fn revoke_answers_ok_and_refuses_a_wrong_secret() {
    let dev = serve().await;
    let ok = dev
        .http
        .post(dev.url("revoke"))
        .basic_auth(CLIENT_ID, Some(CLIENT_SECRET))
        .form(&[("token", "refresh-1")])
        .send()
        .await
        .unwrap();
    assert_eq!(ok.status(), StatusCode::OK);
    let wrong = dev
        .http
        .post(dev.url("revoke"))
        .basic_auth(CLIENT_ID, Some("nope"))
        .form(&[("token", "refresh-1")])
        .send()
        .await
        .unwrap();
    assert_eq!(wrong.status(), StatusCode::UNAUTHORIZED);
}

#[tokio::test]
async fn the_routes_need_no_bearer_token_and_refuse_act_as() {
    let dev = serve().await;
    // The page opened by plain navigation: no Authorization header at all.
    assert_eq!(
        dev.page(&dev.authorize_query("s", "c")).await.status(),
        StatusCode::OK
    );
    let refused = dev
        .http
        .get(dev.url("authorize"))
        .query(&dev.authorize_query("s", "c"))
        .header("X-Postit-Act-As", "00000000-0000-7000-8000-000000000001")
        .send()
        .await
        .unwrap();
    assert_eq!(refused.status(), StatusCode::FORBIDDEN);
}

#[tokio::test]
async fn an_oversized_body_is_refused() {
    let dev = serve().await;
    let huge = "x".repeat(64 * 1024);
    let response = dev
        .http
        .post(dev.url("token"))
        .basic_auth(CLIENT_ID, Some(CLIENT_SECRET))
        .form(&[("grant_type", "refresh_token"), ("refresh_token", &huge)])
        .send()
        .await
        .unwrap();
    assert_eq!(response.status(), StatusCode::PAYLOAD_TOO_LARGE);
}

#[test]
fn the_provider_url_keeps_a_base_path() {
    let with = Url::parse("https://host/postit").unwrap();
    assert_eq!(
        dev_oauth::provider_url(&with).as_str(),
        "https://host/postit/dev/mock-oauth/"
    );
    let root = Url::parse("https://host").unwrap();
    assert_eq!(
        dev_oauth::provider_url(&root).as_str(),
        "https://host/dev/mock-oauth/"
    );
    // The agent joins `authorize`, `token`, and `revoke` onto it with `Url::join`.
    assert_eq!(
        dev_oauth::provider_url(&with)
            .join("token")
            .unwrap()
            .as_str(),
        "https://host/postit/dev/mock-oauth/token"
    );
}

/// One connect through the real account service: start, approve on the page, callback, confirmed.
#[sqlx::test(migrations = "../data/migrations")]
async fn a_connect_goes_through_the_approval_page(pool: PgPool) {
    let dev = serve().await;
    let platform = PlatformId::new(OAUTH).unwrap();
    let agent: Arc<dyn Agent> = Arc::new(MockAgent::oauth(&dev_oauth::provider_url(
        &dev.settings.server.public_url,
    )));
    let mut agents = AgentRegistry::new();
    agents.register(Arc::clone(&agent)).unwrap();
    postit_data::platforms::PlatformRepo::upsert_registered(
        &pool,
        &[(platform.clone(), OAUTH.to_owned())],
    )
    .await
    .unwrap();
    let configs =
        postit_server::platforms::resolve_platform_configs(&dev.settings, &agents).unwrap();
    let ids = compose::system_ids();
    let clock = compose::system_clock();
    let media = compose::media_service(&dev.settings, &pool, &ids, &clock).unwrap();
    let http = postit_http::build_client(&dev.settings.http).unwrap();
    let vault = postit_vault::Vault::from_settings(&dev.settings.vault).unwrap();
    let jobs = JobQueue::new(pool.clone(), Arc::clone(&ids), Arc::clone(&clock));
    let outbox = MailOutbox::new(jobs.clone());
    let notifier = compose::notifier(&dev.settings, &ids, &clock, &jobs, &outbox);
    let accounts = compose::account_service(
        &dev.settings,
        Environment::Development,
        &pool,
        &http,
        &vault,
        Arc::new(postit_oauth::PlatformCatalog::new(agents, configs)),
        (
            Arc::clone(&media.store) as Arc<dyn postit_core::MediaStore>,
            Arc::clone(&media.host) as Arc<dyn postit_core::MediaHost>,
        ),
        &compose::email_links(&dev.settings).unwrap(),
        &notifier,
        &jobs,
        &ids,
        &clock,
    )
    .unwrap();

    let owner = seed_user(&pool, "active").await;
    let scope = OwnerScope::own(owner);
    let start = accounts.start_oauth(&scope, &platform, DONE).await.unwrap();
    // The URL the browser is sent to is the provider's own page.
    assert!(
        start
            .authorize_url
            .as_str()
            .starts_with(&dev.url("authorize")),
        "{}",
        start.authorize_url
    );
    let query: Vec<(String, String)> = start
        .authorize_url
        .query_pairs()
        .map(|(k, v)| (k.into_owned(), v.into_owned()))
        .collect();
    let page = dev.page(&query).await;
    assert_eq!(
        page.status(),
        StatusCode::OK,
        "{}",
        page.text().await.unwrap()
    );

    let to = location(&dev.decide(&query, "approve").await);
    let outcome = accounts
        .oauth_callback(
            OAUTH,
            CallbackParams {
                code: param(&to, "code").map(SecretString::from),
                state: param(&to, "state"),
                error: param(&to, "error"),
            },
        )
        .await;
    let connect_id = param(&outcome, "connect_id")
        .unwrap_or_else(|| panic!("the callback did not connect: {outcome}"));
    let confirmed = accounts
        .confirm(&scope, &connect_id, None, AuditContext::default())
        .await
        .unwrap();
    assert_eq!(confirmed.connected.len(), 1);
}
