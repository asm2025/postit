#![allow(clippy::unwrap_used)]

use std::sync::Arc;

use axum::body::Body;
use axum::http::{Method, Request, StatusCode, header};
use postit_agent_email::testkit::{Script, Sink};
use postit_agent_email::{EmailAgent, EmailAgentConfig, LookupError, TxtLookup};
use postit_agent_mock::{MockAgent, MockScript, VerifyScript};
use postit_api::testkit::{ADMIN_SUB, TestApp, TestResponse};
use postit_config::RateBucket;
use postit_core::{
    AccountId, Agent, AgentError, Capability, DiscoveredAccount, FormatId, FormatSpec,
    MediaAssetId, MediaRules, Message, PlatformId, TEST_SEND_ID, TextMeasure, TextRules, UserId,
    Violation, ViolationCode,
};
use postit_data::app_settings::AppSettingsRepo;
use postit_data::platforms::PlatformRepo;
use postit_data::testkit::grant;
use postit_data::{AccountLimit, Level};
use postit_http::testkit::leak::assert_no_leak;
use secrecy::ExposeSecret as _;
use serde_json::{Value, json};
use sqlx::PgPool;
use url::Url;

const SECRET: &str = "s3cret-token-value";

fn found(id: &str) -> DiscoveredAccount {
    DiscoveredAccount {
        remote_id: id.to_owned(),
        display_name: format!("Account {id}"),
        handle: None,
        avatar_url: None,
        formats: None,
    }
}

struct Fixture {
    app: TestApp,
    script: MockScript,
    token: String,
}

async fn fixture(pool: PgPool, accounts: &[&str]) -> Fixture {
    fixture_with(pool, accounts, |_| {}).await
}

async fn fixture_with(
    pool: PgPool,
    accounts: &[&str],
    configure: impl FnOnce(&mut postit_api::ApiSettings),
) -> Fixture {
    let agent = MockAgent::broadcast().with_platform(PlatformId::new("fake").unwrap());
    let script = agent.script();
    script.set_verify(VerifyScript::Accounts(
        accounts.iter().map(|id| found(id)).collect(),
    ));
    let app = TestApp::start_with_agents(
        pool.clone(),
        vec![Arc::new(agent) as Arc<dyn Agent>],
        configure,
    )
    .await;
    PlatformRepo::upsert_registered(
        &pool,
        &[(PlatformId::new("fake").unwrap(), "Fake".to_owned())],
    )
    .await
    .unwrap();
    let token = app.token(ADMIN_SUB);
    Fixture { app, script, token }
}

fn creds(token: &str) -> Value {
    json!({"account_name": "test-account", "token": token})
}

async fn start(f: &Fixture) -> String {
    let res = f
        .app
        .call(
            Method::POST,
            "/api/v1/accounts/credentials/fake",
            Some(&f.token),
            Some(creds(SECRET)),
        )
        .await;
    assert_eq!(res.status, StatusCode::OK, "{}", res.body);
    res.body["connect_id"].as_str().unwrap().to_owned()
}

async fn confirm(f: &Fixture, connect_id: &str) -> TestResponse {
    f.app
        .call(
            Method::POST,
            &format!("/api/v1/accounts/connect/{connect_id}/confirm"),
            Some(&f.token),
            Some(json!({})),
        )
        .await
}

/// A second signed-in, approved user.
async fn member(app: &TestApp, sub: &str) -> String {
    let admin = app.token(ADMIN_SUB);
    let me = app
        .call(Method::GET, "/api/v1/me", Some(&app.token(sub)), None)
        .await;
    let id = me.body["id"].as_str().unwrap().to_owned();
    app.call(
        Method::PATCH,
        &format!("/api/v1/users/{id}"),
        Some(&admin),
        Some(json!({"status": "active"})),
    )
    .await;
    app.token(sub)
}

#[sqlx::test(migrations = "../data/migrations")]
async fn full_flow_connect_list_get_patch_check_delete(pool: PgPool) {
    let f = fixture(pool, &["a"]).await;
    let connect_id = start(&f).await;

    let confirmed = confirm(&f, &connect_id).await;
    assert_eq!(confirmed.status, StatusCode::OK, "{}", confirmed.body);
    assert_eq!(confirmed.body["connected"][0]["change"], "created");
    let id = confirmed.body["connected"][0]["account"]["id"]
        .as_str()
        .unwrap()
        .to_owned();

    let listed = f
        .app
        .call(Method::GET, "/api/v1/accounts", Some(&f.token), None)
        .await;
    assert_eq!(listed.status, StatusCode::OK);
    assert_eq!(listed.body["total"], 1);
    assert_eq!(listed.body["data"][0]["platform"], "fake");

    let path = format!("/api/v1/accounts/{id}");
    let got = f.app.call(Method::GET, &path, Some(&f.token), None).await;
    assert_eq!(got.status, StatusCode::OK);
    assert_eq!(got.body["connect"], "credentials");

    let patched = f
        .app
        .call(
            Method::PATCH,
            &path,
            Some(&f.token),
            Some(json!({"test_account": true, "display_name": "Mine"})),
        )
        .await;
    assert_eq!(patched.status, StatusCode::OK, "{}", patched.body);
    assert_eq!(patched.body["display_name"], "Mine");
    assert_eq!(patched.body["test_account"], true);

    let checked = f
        .app
        .call(Method::POST, &format!("{path}/check"), Some(&f.token), None)
        .await;
    assert_eq!(checked.status, StatusCode::OK, "{}", checked.body);
    assert!(checked.body["last_checked_at"].is_string());

    let deleted = f
        .app
        .call(Method::DELETE, &path, Some(&f.token), None)
        .await;
    assert_eq!(deleted.status, StatusCode::OK, "{}", deleted.body);
    assert_eq!(deleted.body["canceled_deliveries"], 0);

    let hidden = f
        .app
        .call(Method::GET, "/api/v1/accounts", Some(&f.token), None)
        .await;
    assert_eq!(hidden.body["total"], 0);
    let shown = f
        .app
        .call(
            Method::GET,
            "/api/v1/accounts?include_disconnected=true",
            Some(&f.token),
            None,
        )
        .await;
    assert_eq!(shown.body["total"], 1);
    assert_eq!(shown.body["data"][0]["status"], "disconnected");
}

#[sqlx::test(migrations = "../data/migrations")]
async fn account_answer_carries_formats(pool: PgPool) {
    let f = fixture(pool.clone(), &["a"]).await;
    let connect_id = start(&f).await;
    let confirmed = confirm(&f, &connect_id).await;
    let id = confirmed.body["connected"][0]["account"]["id"]
        .as_str()
        .unwrap()
        .to_owned();
    // The platform reported no limits of its own: the descriptor's apply.
    assert!(confirmed.body["connected"][0]["account"]["formats"].is_null());

    let formats = vec![FormatSpec {
        id: FormatId::Text,
        text: TextRules {
            measure: TextMeasure::Graphemes,
            max: 500,
            required: true,
            includes_link_and_tags: false,
        },
        media: MediaRules::none(),
        selected_by: None,
    }];
    let value = serde_json::to_value(&formats).unwrap();
    sqlx::query("UPDATE connected_accounts SET formats = $2 WHERE id = $1")
        .bind(id.parse::<uuid::Uuid>().unwrap())
        .bind(&value)
        .execute(&pool)
        .await
        .unwrap();

    let got = f
        .app
        .call(
            Method::GET,
            &format!("/api/v1/accounts/{id}"),
            Some(&f.token),
            None,
        )
        .await;
    assert_eq!(got.status, StatusCode::OK, "{}", got.body);
    assert_eq!(got.body["formats"], value);

    let listed = f
        .app
        .call(Method::GET, "/api/v1/accounts", Some(&f.token), None)
        .await;
    assert_eq!(listed.status, StatusCode::OK, "{}", listed.body);
    assert_eq!(listed.body["data"][0]["formats"], value);
}

#[sqlx::test(migrations = "../data/migrations")]
async fn invalid_values_list_every_violation(pool: PgPool) {
    let f = fixture(pool, &["a"]).await;

    let res = f
        .app
        .call(
            Method::POST,
            "/api/v1/accounts/credentials/fake",
            Some(&f.token),
            Some(json!({"extra": SECRET})),
        )
        .await;

    assert_eq!(res.status, StatusCode::UNPROCESSABLE_ENTITY);
    assert_eq!(res.body["code"], "validation_failed");
    let violations = res.body["violations"].as_array().unwrap();
    assert!(violations.len() >= 3, "{violations:?}");
    assert_no_leak(&[SECRET], &[("body", &res.body.to_string())]);
}

#[sqlx::test(migrations = "../data/migrations")]
async fn rejected_credentials_name_the_field(pool: PgPool) {
    let f = fixture(pool, &["a"]).await;
    f.script
        .set_verify(VerifyScript::Invalid(Some("token".to_owned())));

    let res = f
        .app
        .call(
            Method::POST,
            "/api/v1/accounts/credentials/fake",
            Some(&f.token),
            Some(creds(SECRET)),
        )
        .await;

    assert_eq!(res.status, StatusCode::UNPROCESSABLE_ENTITY);
    assert_eq!(res.body["code"], "credentials_invalid");
    assert_eq!(res.body["field"], "token");
    assert!(
        res.body.get("message").is_none(),
        "no message without a reason"
    );
}

#[sqlx::test(migrations = "../data/migrations")]
async fn rejected_credentials_carry_the_agents_reason(pool: PgPool) {
    let f = fixture(pool, &["a"]).await;
    f.script
        .set_verify(VerifyScript::Error(AgentError::InvalidCredentials {
            field: Some("token".to_owned()),
            reason: Some(Message::new_static(
                "fake.token_scope",
                "This token lacks a permission.",
            )),
        }));

    let res = f
        .app
        .call(
            Method::POST,
            "/api/v1/accounts/credentials/fake",
            Some(&f.token),
            Some(creds(SECRET)),
        )
        .await;

    assert_eq!(res.status, StatusCode::UNPROCESSABLE_ENTITY);
    assert_eq!(res.body["code"], "credentials_invalid");
    assert_eq!(res.body["field"], "token");
    assert_eq!(
        res.body["message"],
        json!({"key": "fake.token_scope", "en": "This token lacks a permission."})
    );
}

const PLANTED: &str = "PLANTED-7f3a";

/// Every agent error with `PLANTED` in each field that can hold the platform's words.
fn planted_errors() -> Vec<AgentError> {
    let reason = || Some(Message::new_static("fake.reason", "A fixed reason."));
    vec![
        AgentError::Authentication {
            message: PLANTED.to_owned(),
            reason: None,
        },
        AgentError::Authentication {
            message: PLANTED.to_owned(),
            reason: reason(),
        },
        AgentError::AccountUnreachable {
            message: PLANTED.to_owned(),
            reason: None,
        },
        AgentError::AccountUnreachable {
            message: PLANTED.to_owned(),
            reason: reason(),
        },
        AgentError::Authorization {
            missing_scopes: vec!["read".to_owned()],
        },
        AgentError::InvalidCredentials {
            field: Some("token".to_owned()),
            reason: None,
        },
        AgentError::InvalidCredentials {
            field: Some("token".to_owned()),
            reason: reason(),
        },
        AgentError::Validation(vec![Violation::new(ViolationCode::TextRequired)]),
        AgentError::RateLimited { retry_after: None },
        AgentError::Quota {
            bucket: "posts".to_owned(),
            resets_at: None,
        },
        AgentError::Transport {
            message: PLANTED.to_owned(),
        },
        AgentError::Unsupported {
            capability: Capability::Commenter,
        },
        AgentError::Remote {
            status: Some(400),
            code: Some(PLANTED.to_owned()),
            message: PLANTED.to_owned(),
        },
        AgentError::OutcomeUnknown {
            message: PLANTED.to_owned(),
        },
        AgentError::Canceled,
    ]
}

#[sqlx::test(migrations = "../data/migrations")]
async fn platform_text_reaches_nobody(pool: PgPool) {
    let f = fixture(pool, &["a"]).await;
    let connect_id = start(&f).await;
    let confirmed = confirm(&f, &connect_id).await;
    assert_eq!(confirmed.status, StatusCode::OK, "{}", confirmed.body);
    let id = confirmed.body["connected"][0]["account"]["id"]
        .as_str()
        .unwrap()
        .to_owned();
    let check_path = format!("/api/v1/accounts/{id}/check");

    for error in planted_errors() {
        f.script.set_verify(VerifyScript::Error(error.clone()));
        let connect = f
            .app
            .call(
                Method::POST,
                "/api/v1/accounts/credentials/fake",
                Some(&f.token),
                Some(creds(SECRET)),
            )
            .await;
        let text = format!(
            "{:?} {}",
            connect.headers,
            String::from_utf8_lossy(&connect.bytes)
        );
        assert!(
            !text.contains(PLANTED),
            "connect answer: {error:?} -> {text}"
        );

        f.script.set_error(Some(error.clone()));
        let answer = f
            .app
            .call(Method::POST, &check_path, Some(&f.token), None)
            .await;
        let text = format!(
            "{:?} {}",
            answer.headers,
            String::from_utf8_lossy(&answer.bytes)
        );
        assert!(
            !text.contains(PLANTED),
            "account answer: {error:?} -> {text}"
        );
    }
    f.script.set_error(None);
}

#[sqlx::test(migrations = "../data/migrations")]
async fn unknown_platform_is_404(pool: PgPool) {
    let f = fixture(pool, &["a"]).await;

    let res = f
        .app
        .call(
            Method::POST,
            "/api/v1/accounts/credentials/nothere",
            Some(&f.token),
            Some(creds(SECRET)),
        )
        .await;

    assert_eq!(res.status, StatusCode::NOT_FOUND);
}

#[sqlx::test(migrations = "../data/migrations")]
async fn oauth_platform_is_capability_unsupported(pool: PgPool) {
    let app = TestApp::start_with_agents(
        pool.clone(),
        vec![Arc::new(
            MockAgent::oauth(&Url::parse("https://example.test/").unwrap())
                .with_platform(PlatformId::new("fake").unwrap()),
        ) as Arc<dyn Agent>],
        |_| {},
    )
    .await;
    PlatformRepo::upsert_registered(
        &pool,
        &[(PlatformId::new("fake").unwrap(), "Fake".to_owned())],
    )
    .await
    .unwrap();

    let res = app
        .call(
            Method::POST,
            "/api/v1/accounts/credentials/fake",
            Some(&app.token(ADMIN_SUB)),
            Some(creds(SECRET)),
        )
        .await;

    assert_eq!(res.status, StatusCode::CONFLICT);
    assert_eq!(res.body["code"], "capability_unsupported");
}

#[sqlx::test(migrations = "../data/migrations")]
async fn disabled_platform_is_409(pool: PgPool) {
    let f = fixture(pool.clone(), &["a"]).await;
    PlatformRepo::set_enabled(&pool, &PlatformId::new("fake").unwrap(), false)
        .await
        .unwrap();

    let res = f
        .app
        .call(
            Method::POST,
            "/api/v1/accounts/credentials/fake",
            Some(&f.token),
            Some(creds(SECRET)),
        )
        .await;

    assert_eq!(res.status, StatusCode::CONFLICT);
    assert_eq!(res.body["code"], "platform_disabled");
}

#[sqlx::test(migrations = "../data/migrations")]
async fn confirm_by_another_user_is_404(pool: PgPool) {
    let f = fixture(pool, &["a"]).await;
    let connect_id = start(&f).await;
    let bob = member(&f.app, "bob").await;

    let theirs = f
        .app
        .call(
            Method::POST,
            &format!("/api/v1/accounts/connect/{connect_id}/confirm"),
            Some(&bob),
            Some(json!({})),
        )
        .await;
    let mine = confirm(&f, &connect_id).await;

    assert_eq!(theirs.status, StatusCode::NOT_FOUND);
    assert_eq!(mine.status, StatusCode::NOT_FOUND);
}

#[sqlx::test(migrations = "../data/migrations")]
async fn another_user_cannot_see_my_account(pool: PgPool) {
    let f = fixture(pool, &["a"]).await;
    let connect_id = start(&f).await;
    let id = confirm(&f, &connect_id).await.body["connected"][0]["account"]["id"]
        .as_str()
        .unwrap()
        .to_owned();
    let bob = member(&f.app, "bob").await;

    let got = f
        .app
        .call(
            Method::GET,
            &format!("/api/v1/accounts/{id}"),
            Some(&bob),
            None,
        )
        .await;
    let listed = f
        .app
        .call(Method::GET, "/api/v1/accounts", Some(&bob), None)
        .await;
    let deleted = f
        .app
        .call(
            Method::DELETE,
            &format!("/api/v1/accounts/{id}"),
            Some(&bob),
            None,
        )
        .await;

    assert_eq!(got.status, StatusCode::NOT_FOUND);
    assert_eq!(listed.body["total"], 0);
    assert_eq!(deleted.status, StatusCode::NOT_FOUND);
}

#[sqlx::test(migrations = "../data/migrations")]
async fn delete_while_publishing_is_409_job_active(pool: PgPool) {
    let f = fixture(pool.clone(), &["a"]).await;
    let connect_id = start(&f).await;
    let id = confirm(&f, &connect_id).await.body["connected"][0]["account"]["id"]
        .as_str()
        .unwrap()
        .to_owned();
    // A delivery claimed by a worker: seeded with SQL, the way the data tests force states.
    let owner: uuid::Uuid = sqlx::query_scalar("SELECT owner_id FROM connected_accounts")
        .fetch_one(&pool)
        .await
        .unwrap();
    let post = uuid::Uuid::now_v7();
    sqlx::query("INSERT INTO posts (id, owner_id, kind, text) VALUES ($1, $2, 'post', 'hi')")
        .bind(post)
        .bind(owner)
        .execute(&pool)
        .await
        .unwrap();
    let job = uuid::Uuid::now_v7();
    sqlx::query(
        "INSERT INTO publish_jobs (id, owner_id, post_id, post_version, content_snapshot, scheduled_at) \
         VALUES ($1, $2, $3, 1, '{}'::jsonb, now())",
    )
    .bind(job)
    .bind(owner)
    .bind(post)
    .execute(&pool)
    .await
    .unwrap();
    sqlx::query(
        "INSERT INTO deliveries (id, owner_id, job_id, post_id, account_id, operation, state, \
         idempotency_key, lease_expires_at) \
         VALUES ($1, $2, $3, $4, $5, 'publish', 'claimed', 'k'::bytea, now() + interval '1 minute')",
    )
    .bind(uuid::Uuid::now_v7())
    .bind(owner)
    .bind(job)
    .bind(post)
    .bind(uuid::Uuid::parse_str(&id).unwrap())
    .execute(&pool)
    .await
    .unwrap();

    let res = f
        .app
        .call(
            Method::DELETE,
            &format!("/api/v1/accounts/{id}"),
            Some(&f.token),
            None,
        )
        .await;

    assert_eq!(res.status, StatusCode::CONFLICT, "{}", res.body);
    assert_eq!(res.body["code"], "job_active");
}

#[sqlx::test(migrations = "../data/migrations")]
async fn credential_checks_are_rate_limited(pool: PgPool) {
    let f = fixture_with(pool, &["a"], |s| {
        s.rate_limit.credential_checks = RateBucket {
            rate_per_minute: 1,
            burst: 1,
        };
    })
    .await;
    let call = || {
        f.app.call(
            Method::POST,
            "/api/v1/accounts/credentials/fake",
            Some(&f.token),
            Some(creds(SECRET)),
        )
    };

    let first = call().await;
    let second = call().await;

    assert_eq!(first.status, StatusCode::OK);
    assert_eq!(second.status, StatusCode::TOO_MANY_REQUESTS);
    assert_eq!(second.body["code"], "rate_limited");
    assert!(second.headers.get(header::RETRY_AFTER).is_some());
}

#[sqlx::test(migrations = "../data/migrations")]
async fn no_secret_in_any_response(pool: PgPool) {
    let f = fixture(pool, &["a", "b"]).await;
    let mut bodies = Vec::new();
    let started = f
        .app
        .call(
            Method::POST,
            "/api/v1/accounts/credentials/fake",
            Some(&f.token),
            Some(creds(SECRET)),
        )
        .await;
    let connect_id = started.body["connect_id"].as_str().unwrap().to_owned();
    bodies.push(("credentials", started.body.to_string()));
    let confirmed = confirm(&f, &connect_id).await;
    let id = confirmed.body["connected"][0]["account"]["id"]
        .as_str()
        .unwrap()
        .to_owned();
    bodies.push(("confirm", confirmed.body.to_string()));
    for (label, method, path) in [
        ("list", Method::GET, "/api/v1/accounts".to_owned()),
        ("get", Method::GET, format!("/api/v1/accounts/{id}")),
        (
            "check",
            Method::POST,
            format!("/api/v1/accounts/{id}/check"),
        ),
        ("delete", Method::DELETE, format!("/api/v1/accounts/{id}")),
    ] {
        let res = f.app.call(method, &path, Some(&f.token), None).await;
        bodies.push((label, res.body.to_string()));
    }
    let outputs: Vec<(&str, &str)> = bodies.iter().map(|(l, b)| (*l, b.as_str())).collect();

    assert_no_leak(&[SECRET], &outputs);
    // The connect ID is shown once, in the first response only.
    let later: Vec<(&str, &str)> = outputs.iter().skip(1).copied().collect();
    assert_no_leak(&[connect_id.as_str()], &later);
}

fn csv_request(path: &str, token: &str, content_type: &str, csv: &str) -> Request<Body> {
    Request::builder()
        .method(Method::POST)
        .uri(path)
        .header(header::AUTHORIZATION, format!("Bearer {token}"))
        .header(header::CONTENT_TYPE, content_type)
        .body(Body::from(csv.to_owned()))
        .unwrap()
}

/// A bodiless request to an import route, optionally through a delegation.
async fn import_call(
    f: &Fixture,
    method: Method,
    path: &str,
    token: &str,
    act_as: Option<UserId>,
) -> TestResponse {
    let mut b = Request::builder()
        .method(method)
        .uri(path)
        .header(header::AUTHORIZATION, format!("Bearer {token}"));
    if let Some(owner) = act_as {
        b = b.header(ACT_AS, owner.to_string());
    }
    f.app.send(b.body(Body::empty()).unwrap()).await
}

async fn owner_id(f: &Fixture) -> UserId {
    let me = f
        .app
        .call(Method::GET, "/api/v1/me", Some(&f.token), None)
        .await;
    UserId::from(uuid::Uuid::parse_str(me.body["id"].as_str().unwrap()).unwrap())
}

/// Each row reaches the account named by its token, so rows do not collapse into one account.
fn one_account_per_token(f: &Fixture) {
    f.script
        .set_verify(VerifyScript::ByFields(Arc::new(|fields| {
            let token = fields
                .get_secret("token")
                .unwrap()
                .expose_secret()
                .to_owned();
            (
                std::time::Duration::ZERO,
                VerifyScript::Accounts(vec![found(&token)]),
            )
        })));
}

async fn account_count(pool: &PgPool) -> i64 {
    sqlx::query_scalar("SELECT count(*) FROM connected_accounts")
        .fetch_one(pool)
        .await
        .unwrap()
}

async fn staged_rows(pool: &PgPool) -> i64 {
    sqlx::query_scalar("SELECT count(*) FROM account_import_rows")
        .fetch_one(pool)
        .await
        .unwrap()
}

/// A body of unknown size, as a chunked upload sends it: the body-limit layer cannot refuse it
/// up front, so the importer's own reader meets the limit. With `csv_max_bytes = 30` the reader
/// stops inside the second chunk and the first row is the only one read whole.
fn streamed_csv_request(path: &str, token: &str, chunks: &[&str]) -> Request<Body> {
    let parts: Vec<Result<axum::body::Bytes, std::convert::Infallible>> = chunks
        .iter()
        .map(|c| Ok(axum::body::Bytes::from((*c).to_owned())))
        .collect();
    Request::builder()
        .method(Method::POST)
        .uri(path)
        .header(header::AUTHORIZATION, format!("Bearer {token}"))
        .header(header::CONTENT_TYPE, "text/csv")
        .body(Body::from_stream(futures::stream::iter(parts)))
        .unwrap()
}

/// A file cut by a 30-byte limit: the header and one row (27 bytes) arrive, then more.
const CUT: [&str; 2] = ["account_name,token\na,tok-1\n", "a,tok-2\na,tok-3\n"];

#[sqlx::test(migrations = "../data/migrations")]
async fn import_answers_202_with_location(pool: PgPool) {
    let f = fixture(pool.clone(), &["a"]).await;
    let csv = format!("account_name,token\na,{SECRET}\na,\n");

    let res = f
        .app
        .send(csv_request(
            "/api/v1/accounts/import/fake",
            &f.token,
            "text/csv",
            &csv,
        ))
        .await;

    assert_eq!(res.status, StatusCode::ACCEPTED, "{}", res.body);
    let id = res.body["id"].as_str().unwrap();
    assert_eq!(
        res.headers.get(header::LOCATION).unwrap(),
        format!("/api/v1/accounts/imports/{id}").as_str()
    );
    assert_eq!(res.body["status"], "processing");
    assert_eq!(res.body["commit"], false);
    assert_eq!(res.body["platform"], "fake");
    assert_eq!(res.body["rows_total"], 2);
    assert_eq!(res.body["rows_done"], 0);
    assert_eq!(res.body["stopped"], Value::Null);
    assert_eq!(account_count(&pool).await, 0);
    assert_no_leak(&[SECRET], &[("body", &res.body.to_string())]);
}

#[sqlx::test(migrations = "../data/migrations")]
async fn get_import_shows_progress_then_completion(pool: PgPool) {
    let f = fixture(pool.clone(), &["a"]).await;
    let csv = format!("account_name,token\na,{SECRET}\na,\n");
    let started = f
        .app
        .send(csv_request(
            "/api/v1/accounts/import/fake?commit=true",
            &f.token,
            "text/csv; charset=utf-8",
            &csv,
        ))
        .await;
    let path = format!(
        "/api/v1/accounts/imports/{}",
        started.body["id"].as_str().unwrap()
    );

    let before = f.app.call(Method::GET, &path, Some(&f.token), None).await;
    assert_eq!(before.status, StatusCode::OK, "{}", before.body);
    assert_eq!(before.body["status"], "processing");
    assert_eq!(before.body["rows_done"], 0);
    assert_eq!(before.body["rows"].as_array().unwrap().len(), 0);

    assert_eq!(f.app.run_account_imports().await, 1);

    let after = f.app.call(Method::GET, &path, Some(&f.token), None).await;
    assert_eq!(after.body["status"], "completed", "{}", after.body);
    assert_eq!(after.body["commit"], true);
    assert_eq!(after.body["rows_done"], 2);
    assert_eq!(after.body["rows"][0]["status"], "ok");
    assert_eq!(after.body["rows"][0]["line"], 2);
    assert_eq!(
        after.body["rows"][0]["account_ids"]
            .as_array()
            .unwrap()
            .len(),
        1
    );
    assert_eq!(after.body["rows"][1]["status"], "invalid_fields");
    assert_eq!(after.body["counts"]["ok"], 1);
    assert_eq!(after.body["counts"]["invalid_fields"], 1);
    assert_eq!(account_count(&pool).await, 1);
    assert_no_leak(&[SECRET], &[("body", &after.body.to_string())]);
}

#[sqlx::test(migrations = "../data/migrations")]
async fn get_import_never_shows_cells(pool: PgPool) {
    let f = fixture(pool, &["a"]).await;
    let csv = format!("account_name,token,display_name\nsecret-name,{SECRET},{SECRET}\n");
    let started = f
        .app
        .send(csv_request(
            "/api/v1/accounts/import/fake?commit=true",
            &f.token,
            "text/csv",
            &csv,
        ))
        .await;
    let path = format!(
        "/api/v1/accounts/imports/{}",
        started.body["id"].as_str().unwrap()
    );
    f.app.run_account_imports().await;

    let done = f.app.call(Method::GET, &path, Some(&f.token), None).await;

    assert_eq!(done.body["status"], "completed", "{}", done.body);
    assert_no_leak(
        &[SECRET, "secret-name"],
        &[
            ("started", &started.body.to_string()),
            ("done", &done.body.to_string()),
        ],
    );
}

#[sqlx::test(migrations = "../data/migrations")]
async fn oversized_dry_run_answers_202_stopped_max_bytes(pool: PgPool) {
    let f = fixture_with(pool.clone(), &["a"], |s| s.csv_max_bytes = 30).await;
    one_account_per_token(&f);

    let res = f
        .app
        .send(streamed_csv_request(
            "/api/v1/accounts/import/fake",
            &f.token,
            &CUT,
        ))
        .await;

    assert_eq!(res.status, StatusCode::ACCEPTED, "{}", res.body);
    assert_eq!(res.body["stopped"], "max_bytes");
    assert_eq!(res.body["status"], "processing");
    assert_eq!(res.body["rows_total"], 1);
    assert_eq!(res.body["last_row"], 1);
    assert_eq!(res.body["last_line"], 2);
    f.app.run_account_imports().await;
    let path = format!(
        "/api/v1/accounts/imports/{}",
        res.body["id"].as_str().unwrap()
    );
    let done = f.app.call(Method::GET, &path, Some(&f.token), None).await;
    assert_eq!(done.body["status"], "completed", "{}", done.body);
    assert_eq!(done.body["stopped"], "max_bytes");
    assert_eq!(done.body["rows"].as_array().unwrap().len(), 1);
    assert_eq!(account_count(&pool).await, 0);
}

/// A body one byte over the limit that ends right after that byte: the cut is still a stop, not
/// a clean end with a truncated last row.
#[sqlx::test(migrations = "../data/migrations")]
async fn a_body_one_byte_over_the_limit_stops_max_bytes(pool: PgPool) {
    let f = fixture_with(pool.clone(), &["a"], |s| s.csv_max_bytes = 30).await;
    one_account_per_token(&f);
    // 31 bytes, no trailing newline: the reader is handed 30 and the last row would read `a,t`.
    let body = "account_name,token\na,tok-1\na,tk";
    assert_eq!(body.len(), 31);

    let res = f
        .app
        .send(streamed_csv_request(
            "/api/v1/accounts/import/fake?commit=true",
            &f.token,
            &[body],
        ))
        .await;

    assert_eq!(res.status, StatusCode::ACCEPTED, "{}", res.body);
    assert_eq!(res.body["stopped"], "max_bytes");
    assert_eq!(res.body["status"], "awaiting_decision");
    assert_eq!(res.body["rows_total"], 1);
    assert_eq!(staged_rows(&pool).await, 1);
}

#[sqlx::test(migrations = "../data/migrations")]
async fn oversized_commit_waits_then_continue_connects(pool: PgPool) {
    let f = fixture_with(pool.clone(), &["a"], |s| s.csv_max_bytes = 30).await;
    one_account_per_token(&f);
    let started = f
        .app
        .send(streamed_csv_request(
            "/api/v1/accounts/import/fake?commit=true",
            &f.token,
            &CUT,
        ))
        .await;
    assert_eq!(started.status, StatusCode::ACCEPTED, "{}", started.body);
    assert_eq!(started.body["status"], "awaiting_decision");
    assert_eq!(started.body["stopped"], "max_bytes");
    let id = started.body["id"].as_str().unwrap().to_owned();
    assert_eq!(f.app.run_account_imports().await, 0);
    assert_eq!(account_count(&pool).await, 0);

    let resumed = import_call(
        &f,
        Method::POST,
        &format!("/api/v1/accounts/imports/{id}/continue"),
        &f.token,
        None,
    )
    .await;

    assert_eq!(resumed.status, StatusCode::ACCEPTED, "{}", resumed.body);
    assert_eq!(resumed.body["status"], "processing");
    assert_eq!(f.app.run_account_imports().await, 1);
    let done = f
        .app
        .call(
            Method::GET,
            &format!("/api/v1/accounts/imports/{id}"),
            Some(&f.token),
            None,
        )
        .await;
    assert_eq!(done.body["status"], "completed", "{}", done.body);
    assert_eq!(done.body["rows"].as_array().unwrap().len(), 1);
    assert_eq!(account_count(&pool).await, 1);
}

#[sqlx::test(migrations = "../data/migrations")]
async fn cancel_deletes_staged_rows(pool: PgPool) {
    let f = fixture_with(pool.clone(), &["a"], |s| s.csv_max_bytes = 30).await;
    one_account_per_token(&f);
    let started = f
        .app
        .send(streamed_csv_request(
            "/api/v1/accounts/import/fake?commit=true",
            &f.token,
            &CUT,
        ))
        .await;
    let id = started.body["id"].as_str().unwrap().to_owned();
    assert_eq!(staged_rows(&pool).await, 1);

    let canceled = import_call(
        &f,
        Method::DELETE,
        &format!("/api/v1/accounts/imports/{id}"),
        &f.token,
        None,
    )
    .await;

    assert_eq!(canceled.status, StatusCode::OK, "{}", canceled.body);
    assert_eq!(canceled.body["status"], "canceled");
    assert_eq!(staged_rows(&pool).await, 0);
    assert_eq!(account_count(&pool).await, 0);
}

#[sqlx::test(migrations = "../data/migrations")]
async fn continue_and_cancel_refuse_unless_waiting(pool: PgPool) {
    let f = fixture_with(pool, &["a"], |s| s.csv_max_bytes = 30).await;
    one_account_per_token(&f);
    let processing = f
        .app
        .send(csv_request(
            "/api/v1/accounts/import/fake",
            &f.token,
            "text/csv",
            "account_name,token\na,tok-1\n",
        ))
        .await;
    let mut ids = vec![processing.body["id"].as_str().unwrap().to_owned()];
    f.app.run_account_imports().await;
    let waiting = f
        .app
        .send(streamed_csv_request(
            "/api/v1/accounts/import/fake?commit=true",
            &f.token,
            &CUT,
        ))
        .await;
    let waiting_id = waiting.body["id"].as_str().unwrap().to_owned();
    let canceled = import_call(
        &f,
        Method::DELETE,
        &format!("/api/v1/accounts/imports/{waiting_id}"),
        &f.token,
        None,
    )
    .await;
    assert_eq!(canceled.status, StatusCode::OK);
    ids.push(waiting_id);
    // Once more on a fresh `processing` one that has not run.
    let queued = f
        .app
        .send(csv_request(
            "/api/v1/accounts/import/fake",
            &f.token,
            "text/csv",
            "account_name,token\na,tok-9\n",
        ))
        .await;
    ids.push(queued.body["id"].as_str().unwrap().to_owned());

    for id in ids {
        for (method, path) in [
            (
                Method::POST,
                format!("/api/v1/accounts/imports/{id}/continue"),
            ),
            (Method::DELETE, format!("/api/v1/accounts/imports/{id}")),
        ] {
            let res = import_call(&f, method, &path, &f.token, None).await;
            assert_problem(&res, StatusCode::CONFLICT, "import_not_waiting");
        }
    }
}

#[sqlx::test(migrations = "../data/migrations")]
async fn continue_and_cancel_isolation(pool: PgPool) {
    let f = fixture_with(pool.clone(), &["a"], |s| s.csv_max_bytes = 30).await;
    one_account_per_token(&f);
    let owner = owner_id(&f).await;
    let started = f
        .app
        .send(streamed_csv_request(
            "/api/v1/accounts/import/fake?commit=true",
            &f.token,
            &CUT,
        ))
        .await;
    let id = started.body["id"].as_str().unwrap().to_owned();
    let (stranger, _) = user_with(&f.app, "stranger", Some("stranger@postit.test")).await;

    for (sub, level) in [
        ("viewer", Level::View),
        ("editor", Level::Edit),
        ("publisher", Level::Publish),
    ] {
        let (token, delegate) = user_with(&f.app, sub, Some(&format!("{sub}@postit.test"))).await;
        grant(&pool, owner, delegate, level, AccountLimit::All).await;
        for (method, path) in [
            (
                Method::POST,
                format!("/api/v1/accounts/imports/{id}/continue"),
            ),
            (Method::DELETE, format!("/api/v1/accounts/imports/{id}")),
        ] {
            let res = import_call(&f, method, &path, &token, Some(owner)).await;
            assert_problem(&res, StatusCode::FORBIDDEN, "owner_only");
        }
    }
    for (method, path) in [
        (
            Method::POST,
            format!("/api/v1/accounts/imports/{id}/continue"),
        ),
        (Method::DELETE, format!("/api/v1/accounts/imports/{id}")),
    ] {
        let res = import_call(&f, method, &path, &stranger, None).await;
        assert_problem(&res, StatusCode::NOT_FOUND, "not_found");
    }
    // None of it touched the import.
    let still = f
        .app
        .call(
            Method::GET,
            &format!("/api/v1/accounts/imports/{id}"),
            Some(&f.token),
            None,
        )
        .await;
    assert_eq!(still.body["status"], "awaiting_decision");
}

#[sqlx::test(migrations = "../data/migrations")]
async fn import_isolation_matrix(pool: PgPool) {
    let f = fixture(pool.clone(), &["a"]).await;
    let owner = owner_id(&f).await;
    let csv = "account_name,token\na,tok-1\n";
    let started = f
        .app
        .send(csv_request(
            "/api/v1/accounts/import/fake",
            &f.token,
            "text/csv",
            csv,
        ))
        .await;
    assert_eq!(started.status, StatusCode::ACCEPTED, "{}", started.body);
    let path = format!(
        "/api/v1/accounts/imports/{}",
        started.body["id"].as_str().unwrap()
    );
    let (stranger, _) = user_with(&f.app, "stranger", Some("stranger@postit.test")).await;

    for (sub, level) in [
        ("viewer", Level::View),
        ("editor", Level::Edit),
        ("publisher", Level::Publish),
    ] {
        let (token, delegate) = user_with(&f.app, sub, Some(&format!("{sub}@postit.test"))).await;
        grant(&pool, owner, delegate, level, AccountLimit::All).await;
        let post = Request::builder()
            .method(Method::POST)
            .uri("/api/v1/accounts/import/fake")
            .header(header::AUTHORIZATION, format!("Bearer {token}"))
            .header(header::CONTENT_TYPE, "text/csv")
            .header(ACT_AS, owner.to_string())
            .body(Body::from(csv))
            .unwrap();
        assert_problem(&f.app.send(post).await, StatusCode::FORBIDDEN, "owner_only");
        let get = import_call(&f, Method::GET, &path, &token, Some(owner)).await;
        assert_problem(&get, StatusCode::FORBIDDEN, "owner_only");
    }
    let foreign = import_call(&f, Method::GET, &path, &stranger, None).await;
    assert_problem(&foreign, StatusCode::NOT_FOUND, "not_found");
    let anonymous = f.app.call(Method::GET, &path, None, None).await;
    assert_problem(&anonymous, StatusCode::UNAUTHORIZED, "unauthenticated");
}

#[sqlx::test(migrations = "../data/migrations")]
async fn oversized_content_length_answers_413(pool: PgPool) {
    let f = fixture_with(pool.clone(), &["a"], |s| s.csv_max_bytes = 64).await;
    // Past five times the limit (`IMPORT_READ_FACTOR`): refused before a byte is read.
    let csv = format!("account_name,token\n{}", "a,x\n".repeat(100));
    assert!(csv.len() > 5 * 64);
    let request = Request::builder()
        .method(Method::POST)
        .uri("/api/v1/accounts/import/fake")
        .header(header::AUTHORIZATION, format!("Bearer {}", f.token))
        .header(header::CONTENT_TYPE, "text/csv")
        .header(header::CONTENT_LENGTH, csv.len().to_string())
        .body(Body::from(csv))
        .unwrap();

    let res = f.app.send(request).await;

    assert_eq!(res.status, StatusCode::PAYLOAD_TOO_LARGE);
    assert_eq!(res.body["code"], "payload_too_large");
    let imports: i64 = sqlx::query_scalar("SELECT count(*) FROM account_imports")
        .fetch_one(&pool)
        .await
        .unwrap();
    assert_eq!(imports, 0);
}

/// A browser declares `Content-Length`: a file over the limit but within five times it is read
/// to the limit and answered with the stopped report, not a bare `413`.
#[sqlx::test(migrations = "../data/migrations")]
async fn declared_length_over_the_limit_answers_202_stopped(pool: PgPool) {
    let f = fixture_with(pool.clone(), &["a"], |s| s.csv_max_bytes = 64).await;
    one_account_per_token(&f);
    let csv = format!("account_name,token\n{}", "a,x\n".repeat(40));
    assert!(csv.len() > 64 && csv.len() <= 5 * 64);
    let request = Request::builder()
        .method(Method::POST)
        .uri("/api/v1/accounts/import/fake")
        .header(header::AUTHORIZATION, format!("Bearer {}", f.token))
        .header(header::CONTENT_TYPE, "text/csv")
        .header(header::CONTENT_LENGTH, csv.len().to_string())
        .body(Body::from(csv))
        .unwrap();

    let res = f.app.send(request).await;

    assert_eq!(res.status, StatusCode::ACCEPTED, "{}", res.body);
    assert_eq!(res.body["stopped"], "max_bytes");
}

#[sqlx::test(migrations = "../data/migrations")]
async fn bad_header_answers_422_csv_invalid(pool: PgPool) {
    let f = fixture(pool.clone(), &["a"]).await;

    for csv in [
        "account_name,token,color\na,x,red\n",
        "account_name\na\n",
        "",
    ] {
        let res = f
            .app
            .send(csv_request(
                "/api/v1/accounts/import/fake",
                &f.token,
                "text/csv",
                csv,
            ))
            .await;
        assert_problem(&res, StatusCode::UNPROCESSABLE_ENTITY, "csv_invalid");
    }
    let imports: i64 = sqlx::query_scalar("SELECT count(*) FROM account_imports")
        .fetch_one(&pool)
        .await
        .unwrap();
    assert_eq!(imports, 0);
}

#[sqlx::test(migrations = "../data/migrations")]
async fn a_header_that_does_not_fit_the_limit_is_413(pool: PgPool) {
    let f = fixture_with(pool.clone(), &["a"], |s| s.csv_max_bytes = 10).await;

    let res = f
        .app
        .send(streamed_csv_request(
            "/api/v1/accounts/import/fake",
            &f.token,
            &["account_name,token\na,x\n"],
        ))
        .await;

    assert_eq!(res.status, StatusCode::PAYLOAD_TOO_LARGE, "{}", res.body);
    assert_eq!(res.body["code"], "payload_too_large");
    assert_eq!(account_count(&pool).await, 0);
}

#[sqlx::test(migrations = "../data/migrations")]
async fn import_needs_a_csv_content_type(pool: PgPool) {
    let f = fixture(pool, &["a"]).await;

    let res = f
        .app
        .send(csv_request(
            "/api/v1/accounts/import/fake",
            &f.token,
            "application/json",
            "{}",
        ))
        .await;

    assert_eq!(res.status, StatusCode::UNPROCESSABLE_ENTITY);
    assert_eq!(res.body["code"], "validation_failed");
}

// --- POST /accounts/{id}/test-email ---

const DIRECT: &str = "mock_direct";
const ACT_AS: &str = "x-postit-act-as";

/// An app with the direct mock (`mock_direct`) and the broadcast mock (`fake`), both
/// registered, and live publishing switched on.
struct Mail {
    app: TestApp,
    script: MockScript,
    admin: String,
    admin_id: UserId,
}

async fn mail_fixture(pool: PgPool) -> Mail {
    mail_fixture_with(pool, |_| {}).await
}

async fn mail_fixture_with(
    pool: PgPool,
    configure: impl FnOnce(&mut postit_api::ApiSettings),
) -> Mail {
    let direct = MockAgent::direct();
    let script = direct.script();
    script.set_verify(VerifyScript::Accounts(vec![found("a")]));
    let broadcast = MockAgent::broadcast().with_platform(PlatformId::new("fake").unwrap());
    broadcast
        .script()
        .set_verify(VerifyScript::Accounts(vec![found("b")]));
    let app = TestApp::start_with_agents(
        pool.clone(),
        vec![
            Arc::new(direct) as Arc<dyn Agent>,
            Arc::new(broadcast) as Arc<dyn Agent>,
        ],
        configure,
    )
    .await;
    PlatformRepo::upsert_registered(
        &pool,
        &[
            (PlatformId::new(DIRECT).unwrap(), "Mock direct".to_owned()),
            (PlatformId::new("fake").unwrap(), "Fake".to_owned()),
        ],
    )
    .await
    .unwrap();
    let admin = app.token(ADMIN_SUB);
    let me = app
        .call(Method::GET, "/api/v1/me", Some(&admin), None)
        .await;
    let admin_id = UserId::from(uuid::Uuid::parse_str(me.body["id"].as_str().unwrap()).unwrap());
    set_live(&pool, true, admin_id).await;
    Mail {
        app,
        script,
        admin,
        admin_id,
    }
}

async fn set_live(pool: &PgPool, live: bool, admin: UserId) {
    let mut conn = pool.acquire().await.unwrap();
    AppSettingsRepo::set_live_publishing(&mut conn, live, admin)
        .await
        .unwrap();
}

/// Connects `platform` for the holder of `token` with `secret` as the pasted token, and
/// returns the account's ID.
async fn connect(app: &TestApp, token: &str, platform: &str, secret: &str) -> String {
    let started = app
        .call(
            Method::POST,
            &format!("/api/v1/accounts/credentials/{platform}"),
            Some(token),
            Some(creds(secret)),
        )
        .await;
    assert_eq!(started.status, StatusCode::OK, "{}", started.body);
    let connect_id = started.body["connect_id"].as_str().unwrap();
    let confirmed = app
        .call(
            Method::POST,
            &format!("/api/v1/accounts/connect/{connect_id}/confirm"),
            Some(token),
            Some(json!({})),
        )
        .await;
    assert_eq!(confirmed.status, StatusCode::OK, "{}", confirmed.body);
    confirmed.body["connected"][0]["account"]["id"]
        .as_str()
        .unwrap_or_else(|| unreachable!("{}", confirmed.body))
        .to_owned()
}

/// Another approved user, signing in with `email` (verified) or none, and their ID.
async fn user_with(app: &TestApp, sub: &str, email: Option<&str>) -> (String, UserId) {
    let token = app
        .issuer
        .token_and_claims(sub, email, email.map(|_| true), Some(sub))
        .0;
    let me = app
        .call(Method::GET, "/api/v1/me", Some(&token), None)
        .await;
    let id = me.body["id"].as_str().unwrap().to_owned();
    let approved = app
        .call(
            Method::PATCH,
            &format!("/api/v1/users/{id}"),
            Some(&app.token(ADMIN_SUB)),
            Some(json!({"status": "active"})),
        )
        .await;
    assert_eq!(approved.status, StatusCode::OK, "{}", approved.body);
    (token, UserId::from(uuid::Uuid::parse_str(&id).unwrap()))
}

fn document() -> Value {
    json!({"email": {
        "subject": "Hello",
        "language": "en-US",
        "blocks": [{"type": "text", "text": "Hi {{first_name}}"}]
    }})
}

async fn test_email(
    app: &TestApp,
    token: Option<&str>,
    act_as: Option<UserId>,
    account: &str,
    body: &Value,
) -> TestResponse {
    let mut b = Request::builder()
        .method(Method::POST)
        .uri(format!("/api/v1/accounts/{account}/test-email"))
        .header(header::CONTENT_TYPE, "application/json");
    if let Some(token) = token {
        b = b.header(header::AUTHORIZATION, format!("Bearer {token}"));
    }
    if let Some(owner) = act_as {
        b = b.header(ACT_AS, owner.to_string());
    }
    app.send(b.body(Body::from(body.to_string())).unwrap())
        .await
}

fn assert_problem(res: &TestResponse, status: StatusCode, code: &str) {
    assert_eq!(res.status, status, "{}", res.body);
    assert_eq!(res.body["code"], code, "{}", res.body);
}

/// A small PNG for an image block.
fn png() -> Vec<u8> {
    let img = image::RgbaImage::from_pixel(8, 8, image::Rgba([10, 20, 30, 255]));
    let mut out = std::io::Cursor::new(Vec::new());
    img.write_to(&mut out, image::ImageFormat::Png).unwrap();
    out.into_inner()
}

async fn upload_png(app: &TestApp, token: &str) -> String {
    let body = png();
    let res = app
        .send(
            Request::post("/api/v1/media?filename=photo.png")
                .header(header::AUTHORIZATION, format!("Bearer {token}"))
                .header(header::CONTENT_TYPE, "image/png")
                .header(header::CONTENT_LENGTH, body.len())
                .body(Body::from(body))
                .unwrap(),
        )
        .await;
    assert_eq!(res.status, StatusCode::CREATED, "{}", res.body);
    res.body["id"].as_str().unwrap().to_owned()
}

#[sqlx::test(migrations = "../data/migrations")]
async fn sends_to_the_acting_users_address(pool: PgPool) {
    let m = mail_fixture(pool).await;
    let (bob, _) = user_with(&m.app, "bob", Some("bob@example.test")).await;
    let account = connect(&m.app, &bob, DIRECT, SECRET).await;
    let image = upload_png(&m.app, &bob).await;
    let body = json!({"email": {
        "subject": "Hello",
        "language": "en-US",
        "blocks": [
            {"type": "heading", "text": "Hi", "level": "h1"},
            {"type": "image", "asset": image, "alt": "A photo"}
        ]
    }});

    let res = test_email(&m.app, Some(&bob), None, &account, &body).await;

    assert_eq!(res.status, StatusCode::NO_CONTENT, "{}", res.body);
    assert!(res.bytes.is_empty());
    let sends = m.script.sends();
    assert_eq!(sends.len(), 1, "{sends:?}");
    assert_eq!(sends[0].send_id, TEST_SEND_ID);
    assert_eq!(sends[0].address, "bob@example.test");
    assert_eq!(
        m.script.batch_assets(),
        vec![vec![MediaAssetId::from(
            uuid::Uuid::parse_str(&image).unwrap()
        )]],
        "the image block's asset reaches the agent"
    );
}

#[sqlx::test(migrations = "../data/migrations")]
async fn no_row_and_no_cap_used(pool: PgPool) {
    let m = mail_fixture(pool.clone()).await;
    let account = connect(&m.app, &m.admin, DIRECT, SECRET).await;

    let res = test_email(&m.app, Some(&m.admin), None, &account, &document()).await;

    assert_eq!(res.status, StatusCode::NO_CONTENT, "{}", res.body);
    for count in [
        "SELECT count(*) FROM direct_sends",
        "SELECT count(*) FROM platform_quota_usage",
        "SELECT count(*) FROM platform_app_quota_usage",
        "SELECT count(*) FROM email_events",
        "SELECT count(*) FROM suppressions",
    ] {
        let rows: i64 = sqlx::query_scalar(count).fetch_one(&pool).await.unwrap();
        assert_eq!(rows, 0, "{count}");
    }
}

#[sqlx::test(migrations = "../data/migrations")]
async fn delegate_refused(pool: PgPool) {
    let m = mail_fixture(pool.clone()).await;
    let account = connect(&m.app, &m.admin, DIRECT, SECRET).await;
    for (sub, level) in [
        ("viewer", Level::View),
        ("editor", Level::Edit),
        ("publisher", Level::Publish),
    ] {
        let (token, id) = user_with(&m.app, sub, Some(&format!("{sub}@postit.test"))).await;
        grant(&pool, m.admin_id, id, level, AccountLimit::All).await;
        let res = test_email(
            &m.app,
            Some(&token),
            Some(m.admin_id),
            &account,
            &document(),
        )
        .await;
        assert_problem(&res, StatusCode::FORBIDDEN, "owner_only");
    }

    // The other callers: a stranger in their own workspace, a stranger naming the owner's,
    // and no token at all.
    let (stranger, _) = user_with(&m.app, "stranger", Some("stranger@postit.test")).await;
    let own = test_email(&m.app, Some(&stranger), None, &account, &document()).await;
    let named = test_email(
        &m.app,
        Some(&stranger),
        Some(m.admin_id),
        &account,
        &document(),
    )
    .await;
    let anonymous = test_email(&m.app, None, None, &account, &document()).await;

    assert_problem(&own, StatusCode::NOT_FOUND, "not_found");
    assert_problem(&named, StatusCode::FORBIDDEN, "delegation_invalid");
    assert_problem(&anonymous, StatusCode::UNAUTHORIZED, "unauthenticated");
    assert_eq!(m.script.sends(), [] as [postit_agent_mock::MockSend; 0]);
}

#[sqlx::test(migrations = "../data/migrations")]
async fn non_direct_account_409(pool: PgPool) {
    let m = mail_fixture(pool).await;
    let account = connect(&m.app, &m.admin, "fake", SECRET).await;

    let res = test_email(&m.app, Some(&m.admin), None, &account, &document()).await;

    assert_problem(&res, StatusCode::CONFLICT, "capability_unsupported");
}

#[sqlx::test(migrations = "../data/migrations")]
async fn user_without_address_409(pool: PgPool) {
    let m = mail_fixture(pool).await;
    let (token, _) = user_with(&m.app, "noaddr", None).await;
    let account = connect(&m.app, &token, DIRECT, SECRET).await;

    let res = test_email(&m.app, Some(&token), None, &account, &document()).await;

    assert_problem(&res, StatusCode::CONFLICT, "email_address_missing");
    assert_eq!(m.script.sends(), [] as [postit_agent_mock::MockSend; 0]);
}

#[sqlx::test(migrations = "../data/migrations")]
async fn kill_switch_409(pool: PgPool) {
    let m = mail_fixture(pool.clone()).await;
    let account = connect(&m.app, &m.admin, DIRECT, SECRET).await;
    set_live(&pool, false, m.admin_id).await;

    let off = test_email(&m.app, Some(&m.admin), None, &account, &document()).await;
    sqlx::query("DELETE FROM app_settings")
        .execute(&pool)
        .await
        .unwrap();
    let unseeded = test_email(&m.app, Some(&m.admin), None, &account, &document()).await;

    assert_problem(&off, StatusCode::CONFLICT, "live_publish_disabled");
    assert_problem(&unseeded, StatusCode::CONFLICT, "live_publish_disabled");
    assert_eq!(m.script.sends(), [] as [postit_agent_mock::MockSend; 0]);
}

#[sqlx::test(migrations = "../data/migrations")]
async fn disabled_platform_409(pool: PgPool) {
    let m = mail_fixture(pool.clone()).await;
    let account = connect(&m.app, &m.admin, DIRECT, SECRET).await;
    PlatformRepo::set_enabled(&pool, &PlatformId::new(DIRECT).unwrap(), false)
        .await
        .unwrap();

    let res = test_email(&m.app, Some(&m.admin), None, &account, &document()).await;

    assert_problem(&res, StatusCode::CONFLICT, "platform_disabled");
    assert_eq!(m.script.sends(), [] as [postit_agent_mock::MockSend; 0]);
}

#[sqlx::test(migrations = "../data/migrations")]
async fn invalid_document_422(pool: PgPool) {
    let m = mail_fixture(pool).await;
    let account = connect(&m.app, &m.admin, DIRECT, SECRET).await;
    let mut blank = document();
    blank["email"]["subject"] = json!(" ");

    let refused = test_email(&m.app, Some(&m.admin), None, &account, &blank).await;
    let malformed = test_email(
        &m.app,
        Some(&m.admin),
        None,
        &account,
        &json!({"email": {"subject": "Hi", "blocks": []}}),
    )
    .await;

    assert_problem(
        &refused,
        StatusCode::UNPROCESSABLE_ENTITY,
        "validation_failed",
    );
    let violations = refused.body["violations"].as_array().unwrap();
    assert!(
        violations.iter().any(|v| v["path"] == "email.subject"),
        "{violations:?}"
    );
    assert_problem(
        &malformed,
        StatusCode::UNPROCESSABLE_ENTITY,
        "validation_failed",
    );
    assert_eq!(m.script.sends(), [] as [postit_agent_mock::MockSend; 0]);
}

#[sqlx::test(migrations = "../data/migrations")]
async fn agent_error_code_surfaces(pool: PgPool) {
    let m = mail_fixture(pool).await;
    // The mock connects an `expired` token, then rejects every later call made with it.
    let expired = connect(&m.app, &m.admin, DIRECT, "expired").await;
    let res = test_email(&m.app, Some(&m.admin), None, &expired, &document()).await;
    assert_problem(
        &res,
        StatusCode::UNPROCESSABLE_ENTITY,
        "credentials_invalid",
    );
    assert_eq!(res.body["detail"], "authentication");

    // A remote account belongs to one owner, so Bob's credential reaches another one.
    m.script
        .set_verify(VerifyScript::Accounts(vec![found("c")]));
    let (bob, _) = user_with(&m.app, "bob", Some("bob@postit.test")).await;
    let busy = connect(&m.app, &bob, DIRECT, SECRET).await;
    m.script
        .set_retry_after(Some(std::time::Duration::from_secs(30)));
    let res = test_email(&m.app, Some(&bob), None, &busy, &document()).await;
    assert_problem(&res, StatusCode::TOO_MANY_REQUESTS, "rate_limited");
    assert_eq!(res.body["detail"], "rate_limited");
    assert_eq!(
        res.headers
            .get(header::RETRY_AFTER)
            .and_then(|v| v.to_str().ok()),
        Some("30")
    );
}

#[sqlx::test(migrations = "../data/migrations")]
async fn refused_recipient_409(pool: PgPool) {
    let m = mail_fixture(pool.clone()).await;
    // The mock bounces any address containing `bounce`.
    let address = "bounce@example.test";
    let (token, _) = user_with(&m.app, "bouncer", Some(address)).await;
    let account = connect(&m.app, &token, DIRECT, SECRET).await;

    let res = test_email(&m.app, Some(&token), None, &account, &document()).await;

    assert_problem(&res, StatusCode::CONFLICT, "test_send_refused");
    assert_eq!(res.body["detail"], "mock_bounce");
    assert_no_leak(&[address], &[("body", &res.body.to_string())]);
    let suppressed: i64 = sqlx::query_scalar("SELECT count(*) FROM suppressions")
        .fetch_one(&pool)
        .await
        .unwrap();
    assert_eq!(suppressed, 0, "a test send suppresses nobody");
}

fn image_document(asset: &str) -> Value {
    json!({"email": {
        "subject": "Hello",
        "language": "en-US",
        "blocks": [{"type": "image", "asset": asset, "alt": "A photo"}]
    }})
}

#[sqlx::test(migrations = "../data/migrations")]
async fn unknown_media_asset_404(pool: PgPool) {
    let m = mail_fixture(pool.clone()).await;
    let account = connect(&m.app, &m.admin, DIRECT, SECRET).await;
    // The same account and an image of the caller's own send: the 404s below are the images'.
    let own = upload_png(&m.app, &m.admin).await;
    let control = test_email(
        &m.app,
        Some(&m.admin),
        None,
        &account,
        &image_document(&own),
    )
    .await;
    assert_eq!(control.status, StatusCode::NO_CONTENT, "{}", control.body);

    let (bob, _) = user_with(&m.app, "bob", Some("bob@example.test")).await;
    let theirs = upload_png(&m.app, &bob).await;
    let not_ready = upload_png(&m.app, &m.admin).await;
    sqlx::query("UPDATE media_assets SET status = 'processing' WHERE id = $1")
        .bind(uuid::Uuid::parse_str(&not_ready).unwrap())
        .execute(&pool)
        .await
        .unwrap();
    for (what, asset) in [
        ("unknown", uuid::Uuid::now_v7().to_string()),
        ("another owner's", theirs),
        ("not ready", not_ready),
    ] {
        let res = test_email(
            &m.app,
            Some(&m.admin),
            None,
            &account,
            &image_document(&asset),
        )
        .await;
        assert_eq!(res.status, StatusCode::NOT_FOUND, "{what}: {}", res.body);
        assert_eq!(res.body["code"], "not_found", "{what}");
    }
    assert_eq!(m.script.sends().len(), 1, "only the control was sent");
}

#[sqlx::test(migrations = "../data/migrations")]
async fn unverified_address_409(pool: PgPool) {
    let m = mail_fixture(pool).await;
    let token = m
        .app
        .issuer
        .token_and_claims(
            "unverified",
            Some("unverified@example.test"),
            Some(false),
            Some("unverified"),
        )
        .0;
    let me = m
        .app
        .call(Method::GET, "/api/v1/me", Some(&token), None)
        .await;
    let id = me.body["id"].as_str().unwrap().to_owned();
    let approved = m
        .app
        .call(
            Method::PATCH,
            &format!("/api/v1/users/{id}"),
            Some(&m.admin),
            Some(json!({"status": "active"})),
        )
        .await;
    assert_eq!(approved.status, StatusCode::OK, "{}", approved.body);
    let account = connect(&m.app, &token, DIRECT, SECRET).await;

    let res = test_email(&m.app, Some(&token), None, &account, &document()).await;

    assert_problem(&res, StatusCode::CONFLICT, "email_address_missing");
    assert_eq!(m.script.sends(), [] as [postit_agent_mock::MockSend; 0]);
}

/// The route's own timeout replaces `server.request_timeout`, so a send slower than that
/// still answers.
#[sqlx::test(migrations = "../data/migrations")]
async fn send_may_outlast_the_request_timeout(pool: PgPool) {
    let m = mail_fixture_with(pool, |s| {
        s.request_timeout = std::time::Duration::from_secs(1);
    })
    .await;
    let account = connect(&m.app, &m.admin, DIRECT, SECRET).await;
    let gate = m.script.hold_publishes();

    let body = document();
    let sending = test_email(&m.app, Some(&m.admin), None, &account, &body);
    let releasing = async {
        assert!(
            gate.wait_for_held(1, std::time::Duration::from_secs(10))
                .await
        );
        tokio::time::sleep(std::time::Duration::from_millis(1500)).await;
        gate.release();
    };
    let (res, ()) = tokio::join!(sending, releasing);

    assert_eq!(res.status, StatusCode::NO_CONTENT, "{}", res.body);
    assert_eq!(m.script.sends().len(), 1);
}

#[sqlx::test(migrations = "../data/migrations")]
async fn every_test_send_is_its_own_message(pool: PgPool) {
    let m = mail_fixture(pool).await;
    let (bob, _) = user_with(&m.app, "bob", Some("bob@example.test")).await;
    let admins = connect(&m.app, &m.admin, DIRECT, SECRET).await;
    m.script
        .set_verify(VerifyScript::Accounts(vec![found("c")]));
    let bobs = connect(&m.app, &bob, DIRECT, SECRET).await;

    for (token, account) in [(&m.admin, &admins), (&bob, &bobs), (&m.admin, &admins)] {
        let res = test_email(&m.app, Some(token), None, account, &document()).await;
        assert_eq!(res.status, StatusCode::NO_CONTENT, "{}", res.body);
    }

    let sends = m.script.sends();
    assert_eq!(sends.len(), 3, "{sends:?}");
    assert!(sends.iter().all(|s| s.send_id == TEST_SEND_ID));
    assert_eq!(sends[1].address, "bob@example.test");
    assert_eq!(sends[0].address, sends[2].address);
    assert_ne!(sends[0].address, sends[1].address);
}

#[sqlx::test(migrations = "../data/migrations")]
async fn rate_limited(pool: PgPool) {
    let m = mail_fixture_with(pool, |s| {
        s.rate_limit.email_checks = RateBucket {
            rate_per_minute: 1,
            burst: 1,
        };
    })
    .await;
    let account = connect(&m.app, &m.admin, DIRECT, SECRET).await;

    let first = test_email(&m.app, Some(&m.admin), None, &account, &document()).await;
    let second = test_email(&m.app, Some(&m.admin), None, &account, &document()).await;

    assert_eq!(first.status, StatusCode::NO_CONTENT, "{}", first.body);
    assert_problem(&second, StatusCode::TOO_MANY_REQUESTS, "rate_limited");
    assert!(second.headers.get(header::RETRY_AFTER).is_some());
}

// --- GET /accounts/{id}/dns-check ---

const EMAIL: &str = "email";
const EMAIL_FROM: &str = "news@bakery.example";
const EMAIL_DOMAIN: &str = "bakery.example";

/// `TXT` records for `bakery.example`: SPF that fails strangers, a DKIM key under `s1`, and a
/// DMARC policy of `none`. Records every name asked.
#[derive(Default)]
struct Records {
    asked: std::sync::Mutex<Vec<String>>,
}

impl Records {
    fn asked(&self) -> Vec<String> {
        self.asked.lock().unwrap().clone()
    }
}

#[async_trait::async_trait]
impl TxtLookup for Records {
    async fn txt(&self, name: &str) -> Result<Vec<String>, LookupError> {
        self.asked.lock().unwrap().push(name.to_owned());
        Ok(match name {
            "bakery.example" => vec!["v=spf1 mx -all".to_owned()],
            "s1._domainkey.bakery.example" => vec!["v=DKIM1; k=rsa; p=MIIBIjANBgkq".to_owned()],
            "_dmarc.bakery.example" => vec!["v=DMARC1; p=none".to_owned()],
            _ => Vec::new(),
        })
    }
}

/// An app with the direct mock (`mock_direct`) and the email agent over [`Records`], and an
/// SMTP sink the email agent connects to.
struct Dns {
    app: TestApp,
    admin: String,
    admin_id: UserId,
    sink: Sink,
    records: Arc<Records>,
}

async fn dns_fixture(pool: PgPool) -> Dns {
    dns_fixture_with(pool, |_| {}).await
}

async fn dns_fixture_with(
    pool: PgPool,
    configure: impl FnOnce(&mut postit_api::ApiSettings),
) -> Dns {
    let sink = Sink::start(Script::default()).await;
    let records = Arc::new(Records::default());
    let email = EmailAgent::new(EmailAgentConfig {
        allow_private: true,
        image_url_ttl: std::time::Duration::from_secs(3600),
        command_timeout: std::time::Duration::from_secs(5),
        hello_name: None,
    })
    .with_txt_lookup(Arc::clone(&records) as Arc<dyn TxtLookup>);
    let direct = MockAgent::direct();
    direct
        .script()
        .set_verify(VerifyScript::Accounts(vec![found("a")]));
    let app = TestApp::start_with_agents(
        pool.clone(),
        vec![
            Arc::new(direct) as Arc<dyn Agent>,
            Arc::new(email) as Arc<dyn Agent>,
        ],
        configure,
    )
    .await;
    PlatformRepo::upsert_registered(
        &pool,
        &[
            (PlatformId::new(DIRECT).unwrap(), "Mock direct".to_owned()),
            (PlatformId::new(EMAIL).unwrap(), "Email".to_owned()),
        ],
    )
    .await
    .unwrap();
    let admin = app.token(ADMIN_SUB);
    let me = app
        .call(Method::GET, "/api/v1/me", Some(&admin), None)
        .await;
    let admin_id = UserId::from(uuid::Uuid::parse_str(me.body["id"].as_str().unwrap()).unwrap());
    Dns {
        app,
        admin,
        admin_id,
        sink,
        records,
    }
}

/// Connects an email account sending from [`EMAIL_FROM`] through the sink.
async fn connect_email(d: &Dns, token: &str) -> String {
    connect_email_from(d, token, EMAIL_FROM).await
}

/// Connects an email account sending from `from` through the sink.
async fn connect_email_from(d: &Dns, token: &str, from: &str) -> String {
    let started = d
        .app
        .call(
            Method::POST,
            "/api/v1/accounts/credentials/email",
            Some(token),
            Some(json!({
                "transport": "smtp",
                "from_address": from,
                "postal_address": "12 Main St",
                "host": "127.0.0.1",
                "port": d.sink.port(),
                "tls": "none",
            })),
        )
        .await;
    assert_eq!(started.status, StatusCode::OK, "{}", started.body);
    let connect_id = started.body["connect_id"].as_str().unwrap();
    let confirmed = d
        .app
        .call(
            Method::POST,
            &format!("/api/v1/accounts/connect/{connect_id}/confirm"),
            Some(token),
            Some(json!({})),
        )
        .await;
    assert_eq!(confirmed.status, StatusCode::OK, "{}", confirmed.body);
    confirmed.body["connected"][0]["account"]["id"]
        .as_str()
        .unwrap_or_else(|| unreachable!("{}", confirmed.body))
        .to_owned()
}

async fn dns_check(
    app: &TestApp,
    token: Option<&str>,
    act_as: Option<UserId>,
    account: &str,
    query: &str,
) -> TestResponse {
    let mut b = Request::builder()
        .method(Method::GET)
        .uri(format!("/api/v1/accounts/{account}/dns-check{query}"));
    if let Some(token) = token {
        b = b.header(header::AUTHORIZATION, format!("Bearer {token}"));
    }
    if let Some(owner) = act_as {
        b = b.header(ACT_AS, owner.to_string());
    }
    app.send(b.body(Body::empty()).unwrap()).await
}

#[sqlx::test(migrations = "../data/migrations")]
async fn dns_check_reports_findings(pool: PgPool) {
    let d = dns_fixture(pool).await;
    let account = connect_email(&d, &d.admin).await;

    let with = dns_check(&d.app, Some(&d.admin), None, &account, "?dkim_selector=s1").await;
    let without = dns_check(&d.app, Some(&d.admin), None, &account, "").await;

    assert_eq!(with.status, StatusCode::OK, "{}", with.body);
    assert_eq!(
        with.body,
        json!({"findings": [
            {"record": "spf", "status": "ok", "code": "spf_ok"},
            {"record": "dkim", "status": "ok", "code": "dkim_ok"},
            {"record": "dmarc", "status": "weak", "code": "dmarc_weak"},
        ]})
    );
    assert_eq!(without.status, StatusCode::OK, "{}", without.body);
    assert_eq!(
        without.body["findings"][1],
        json!({"record": "dkim", "status": "unknown", "code": "dkim_unknown"})
    );
    assert!(
        d.records
            .asked()
            .contains(&format!("s1._domainkey.{EMAIL_DOMAIN}"))
    );
    for res in [&with, &without] {
        assert_no_leak(
            &[EMAIL_FROM, EMAIL_DOMAIN, "spf1", "DMARC1"],
            &[("body", &res.body.to_string())],
        );
    }
}

#[sqlx::test(migrations = "../data/migrations")]
async fn mock_account_409_capability_unsupported(pool: PgPool) {
    let d = dns_fixture(pool).await;
    let account = connect(&d.app, &d.admin, DIRECT, SECRET).await;

    let res = dns_check(&d.app, Some(&d.admin), None, &account, "").await;

    assert_problem(&res, StatusCode::CONFLICT, "capability_unsupported");
    assert_eq!(d.records.asked(), [] as [std::string::String; 0]);
}

#[sqlx::test(migrations = "../data/migrations")]
async fn dns_check_delegate_refused(pool: PgPool) {
    let d = dns_fixture(pool.clone()).await;
    let account = connect_email(&d, &d.admin).await;
    for (sub, level) in [
        ("viewer", Level::View),
        ("editor", Level::Edit),
        ("publisher", Level::Publish),
    ] {
        let (token, id) = user_with(&d.app, sub, Some(&format!("{sub}@postit.test"))).await;
        grant(&pool, d.admin_id, id, level, AccountLimit::All).await;
        let res = dns_check(&d.app, Some(&token), Some(d.admin_id), &account, "").await;
        assert_problem(&res, StatusCode::FORBIDDEN, "owner_only");
    }

    let (stranger, _) = user_with(&d.app, "stranger", Some("stranger@postit.test")).await;
    let own = dns_check(&d.app, Some(&stranger), None, &account, "").await;
    let named = dns_check(&d.app, Some(&stranger), Some(d.admin_id), &account, "").await;
    let anonymous = dns_check(&d.app, None, None, &account, "").await;

    assert_problem(&own, StatusCode::NOT_FOUND, "not_found");
    assert_problem(&named, StatusCode::FORBIDDEN, "delegation_invalid");
    assert_problem(&anonymous, StatusCode::UNAUTHORIZED, "unauthenticated");
    assert_eq!(d.records.asked(), [] as [std::string::String; 0]);
}

#[sqlx::test(migrations = "../data/migrations")]
async fn bad_selector_422(pool: PgPool) {
    let d = dns_fixture(pool).await;
    let account = connect_email(&d, &d.admin).await;
    let long = format!("?dkim_selector={}", "s".repeat(64));
    for query in [
        "?dkim_selector=",
        "?dkim_selector=a.b",
        "?dkim_selector=-s1",
        "?dkim_selector=s_1",
        "?dkim_selector=s%201",
        "?dkim_selector=%2E%2E",
        long.as_str(),
    ] {
        let res = dns_check(&d.app, Some(&d.admin), None, &account, query).await;
        assert_problem(&res, StatusCode::UNPROCESSABLE_ENTITY, "validation_failed");
        assert_eq!(res.body["field"], "dkim_selector", "{query}: {}", res.body);
    }
    let unknown = dns_check(&d.app, Some(&d.admin), None, &account, "?selector=s1").await;
    assert_problem(
        &unknown,
        StatusCode::UNPROCESSABLE_ENTITY,
        "validation_failed",
    );
    assert_eq!(d.records.asked(), [] as [std::string::String; 0]);
}

/// A bad selector and a delegate's refusal come before the charge: with a bucket of one,
/// a valid check still answers after them.
#[sqlx::test(migrations = "../data/migrations")]
async fn refusals_before_the_charge_cost_nothing(pool: PgPool) {
    let d = dns_fixture_with(pool.clone(), |s| {
        s.rate_limit.email_checks = RateBucket {
            rate_per_minute: 1,
            burst: 1,
        };
    })
    .await;
    let account = connect_email(&d, &d.admin).await;
    for _ in 0..3 {
        let bad = dns_check(&d.app, Some(&d.admin), None, &account, "?dkim_selector=a.b").await;
        assert_problem(&bad, StatusCode::UNPROCESSABLE_ENTITY, "validation_failed");
    }
    let valid = dns_check(&d.app, Some(&d.admin), None, &account, "").await;
    assert_eq!(valid.status, StatusCode::OK, "{}", valid.body);

    let (token, id) = user_with(&d.app, "publisher", Some("publisher@postit.test")).await;
    grant(&pool, d.admin_id, id, Level::Publish, AccountLimit::All).await;
    let theirs = connect_email_from(&d, &token, "news@other.example").await;
    for _ in 0..3 {
        let refused = dns_check(&d.app, Some(&token), Some(d.admin_id), &account, "").await;
        assert_problem(&refused, StatusCode::FORBIDDEN, "owner_only");
    }
    let own = dns_check(&d.app, Some(&token), None, &theirs, "").await;
    assert_eq!(own.status, StatusCode::OK, "{}", own.body);
}

#[sqlx::test(migrations = "../data/migrations")]
async fn dns_check_rate_limited(pool: PgPool) {
    let d = dns_fixture_with(pool, |s| {
        s.rate_limit.email_checks = RateBucket {
            rate_per_minute: 1,
            burst: 1,
        };
    })
    .await;
    let account = connect_email(&d, &d.admin).await;

    let first = dns_check(&d.app, Some(&d.admin), None, &account, "").await;
    let second = dns_check(&d.app, Some(&d.admin), None, &account, "").await;
    // The test email shares the bucket.
    let test = test_email(&d.app, Some(&d.admin), None, &account, &document()).await;

    assert_eq!(first.status, StatusCode::OK, "{}", first.body);
    assert_problem(&second, StatusCode::TOO_MANY_REQUESTS, "rate_limited");
    assert!(second.headers.get(header::RETRY_AFTER).is_some());
    assert_problem(&test, StatusCode::TOO_MANY_REQUESTS, "rate_limited");
}

// --- POST /accounts/{id}/email-preview ---

async fn preview(
    app: &TestApp,
    token: Option<&str>,
    act_as: Option<UserId>,
    account: &str,
    body: &Value,
) -> TestResponse {
    let mut b = Request::builder()
        .method(Method::POST)
        .uri(format!("/api/v1/accounts/{account}/email-preview"))
        .header(header::CONTENT_TYPE, "application/json");
    if let Some(token) = token {
        b = b.header(header::AUTHORIZATION, format!("Bearer {token}"));
    }
    if let Some(owner) = act_as {
        b = b.header(ACT_AS, owner.to_string());
    }
    app.send(b.body(Body::from(body.to_string())).unwrap())
        .await
}

/// A document and the audience a campaign needs, so nothing but the rule under test breaks.
fn campaign() -> Value {
    let mut body = document();
    body["options"] = json!({"lists": [uuid::Uuid::now_v7().to_string()]});
    body
}

fn violation_at<'a>(res: &'a TestResponse, path: &str) -> Option<&'a Value> {
    res.body["violations"]
        .as_array()
        .unwrap()
        .iter()
        .find(|v| v["path"] == path)
}

#[sqlx::test(migrations = "../data/migrations")]
async fn preview_answers_html_and_text(pool: PgPool) {
    let m = mail_fixture(pool).await;
    let account = connect(&m.app, &m.admin, DIRECT, SECRET).await;

    let res = preview(&m.app, Some(&m.admin), None, &account, &campaign()).await;

    assert_eq!(res.status, StatusCode::OK, "{}", res.body);
    assert_eq!(res.body["subject"], "Hello");
    assert!(
        res.body["html"]
            .as_str()
            .unwrap()
            .contains("Hi {{first_name}}")
    );
    assert!(
        res.body["text"]
            .as_str()
            .unwrap()
            .contains("Hi {{first_name}}")
    );
    assert_eq!(res.body["violations"], json!([]));
    // A preview sends nothing.
    assert_eq!(m.script.sends(), [] as [postit_agent_mock::MockSend; 0]);
    assert_eq!(m.script.previews(), 1);
}

#[sqlx::test(migrations = "../data/migrations")]
async fn preview_needs_edit_and_account_in_limit(pool: PgPool) {
    let m = mail_fixture(pool.clone()).await;
    let direct = connect(&m.app, &m.admin, DIRECT, SECRET).await;
    let other = connect(&m.app, &m.admin, "fake", SECRET).await;

    let (viewer, view_id) = user_with(&m.app, "viewer", Some("viewer@postit.test")).await;
    grant(&pool, m.admin_id, view_id, Level::View, AccountLimit::All).await;
    let res = preview(
        &m.app,
        Some(&viewer),
        Some(m.admin_id),
        &direct,
        &campaign(),
    )
    .await;
    assert_problem(&res, StatusCode::FORBIDDEN, "capability_required");

    let (editor, edit_id) = user_with(&m.app, "editor", Some("editor@postit.test")).await;
    grant(&pool, m.admin_id, edit_id, Level::Edit, AccountLimit::All).await;
    let res = preview(
        &m.app,
        Some(&editor),
        Some(m.admin_id),
        &direct,
        &campaign(),
    )
    .await;
    assert_eq!(res.status, StatusCode::OK, "{}", res.body);
    assert_eq!(m.script.previews(), 1);

    // A delegate limited to the other account does not find this one, and the agent is never
    // called for it.
    let (limited, limited_id) = user_with(&m.app, "limited", Some("limited@postit.test")).await;
    let other_id = AccountId::from_uuid(uuid::Uuid::parse_str(&other).unwrap());
    grant(
        &pool,
        m.admin_id,
        limited_id,
        Level::Edit,
        AccountLimit::only([other_id]),
    )
    .await;
    let res = preview(
        &m.app,
        Some(&limited),
        Some(m.admin_id),
        &direct,
        &campaign(),
    )
    .await;
    assert_problem(&res, StatusCode::NOT_FOUND, "not_found");
    assert_eq!(m.script.previews(), 1);

    let anonymous = preview(&m.app, None, None, &direct, &campaign()).await;
    assert_problem(&anonymous, StatusCode::UNAUTHORIZED, "unauthenticated");
}

#[sqlx::test(migrations = "../data/migrations")]
async fn preview_without_subject_renders_and_lists_the_violation(pool: PgPool) {
    let m = mail_fixture(pool).await;
    let account = connect(&m.app, &m.admin, DIRECT, SECRET).await;
    let mut body = campaign();
    body["email"]["subject"] = json!("");

    let res = preview(&m.app, Some(&m.admin), None, &account, &body).await;

    assert_eq!(res.status, StatusCode::OK, "{}", res.body);
    assert!(
        res.body["html"]
            .as_str()
            .unwrap()
            .contains("Hi {{first_name}}")
    );
    assert!(
        violation_at(&res, "email.subject").is_some(),
        "{}",
        res.body
    );
}

#[sqlx::test(migrations = "../data/migrations")]
async fn preview_without_lists_reports_option_required_at_options_lists(pool: PgPool) {
    let m = mail_fixture(pool).await;
    let account = connect(&m.app, &m.admin, DIRECT, SECRET).await;
    // With tags but no lists, and with no options at all.
    let mut tags_only = document();
    tags_only["options"] = json!({"tags": ["vip"]});

    for body in [tags_only, document()] {
        let res = preview(&m.app, Some(&m.admin), None, &account, &body).await;

        assert_eq!(res.status, StatusCode::OK, "{}", res.body);
        let found =
            violation_at(&res, "options.lists").unwrap_or_else(|| unreachable!("{}", res.body));
        assert_eq!(found["code"], "option_required", "{}", res.body);
        // The audience is not an unknown option of the agent.
        assert!(
            !res.body["violations"]
                .as_array()
                .unwrap()
                .iter()
                .any(|v| v["code"] == "option_unknown"),
            "{}",
            res.body
        );
    }
}

#[sqlx::test(migrations = "../data/migrations")]
async fn preview_the_renderer_refuses_is_422_with_violations(pool: PgPool) {
    let d = dns_fixture(pool).await;
    let account = connect_email(&d, &d.admin).await;
    let mut body = campaign();
    body["email"]["blocks"] = json!([{"type": "text", "text": "Hi {{first name"}]);

    let res = preview(&d.app, Some(&d.admin), None, &account, &body).await;

    assert_problem(&res, StatusCode::UNPROCESSABLE_ENTITY, "validation_failed");
    let found =
        violation_at(&res, "email.blocks[0].text").unwrap_or_else(|| unreachable!("{}", res.body));
    assert_eq!(found["code"], "email_merge_tag_invalid", "{}", res.body);
}

#[sqlx::test(migrations = "../data/migrations")]
async fn preview_lists_a_bad_option_once(pool: PgPool) {
    let d = dns_fixture(pool).await;
    let account = connect_email(&d, &d.admin).await;
    let mut body = campaign();
    // The contract's checks and the email agent both check the options.
    body["options"]["open_tracking"] = json!("yes");

    let res = preview(&d.app, Some(&d.admin), None, &account, &body).await;

    assert_eq!(res.status, StatusCode::OK, "{}", res.body);
    let found = res.body["violations"].as_array().unwrap();
    assert_eq!(found.len(), 1, "{}", res.body);
    assert_eq!(found[0]["code"], "option_type", "{}", res.body);
    assert_eq!(found[0]["path"], "options.open_tracking", "{}", res.body);
}

#[sqlx::test(migrations = "../data/migrations")]
async fn preview_through_the_email_agent_fills_sample_values(pool: PgPool) {
    let d = dns_fixture(pool).await;
    let account = connect_email(&d, &d.admin).await;
    let mut body = campaign();
    body["email"]["blocks"] = json!([{"type": "text", "text": "Hi {{first_name|there}}"}]);
    body["email"]["preheader"] = json!("This week, {{first_name}}");
    let connections = d.sink.connections();

    let res = preview(&d.app, Some(&d.admin), None, &account, &body).await;

    assert_eq!(res.status, StatusCode::OK, "{}", res.body);
    // The preheader is filled as the inbox shows it, not returned as written.
    assert_eq!(res.body["preheader"], "This week, Alex", "{}", res.body);
    assert!(
        res.body["html"].as_str().unwrap().contains("Hi Alex"),
        "{}",
        res.body
    );
    assert!(
        res.body["text"].as_str().unwrap().contains("Hi Alex"),
        "{}",
        res.body
    );
    assert_eq!(res.body["violations"], json!([]), "{}", res.body);
    // A preview opens no SMTP session.
    assert_eq!(d.sink.connections(), connections);
}

#[sqlx::test(migrations = "../data/migrations")]
async fn preview_on_broadcast_account_is_409(pool: PgPool) {
    let m = mail_fixture(pool).await;
    let account = connect(&m.app, &m.admin, "fake", SECRET).await;

    let res = preview(&m.app, Some(&m.admin), None, &account, &campaign()).await;

    assert_problem(&res, StatusCode::CONFLICT, "capability_unsupported");
}

#[sqlx::test(migrations = "../data/migrations")]
async fn preview_on_disconnected_account_is_422(pool: PgPool) {
    let m = mail_fixture(pool).await;
    let account = connect(&m.app, &m.admin, DIRECT, SECRET).await;
    let gone = m
        .app
        .call(
            Method::DELETE,
            &format!("/api/v1/accounts/{account}"),
            Some(&m.admin),
            None,
        )
        .await;
    assert_eq!(gone.status, StatusCode::OK, "{}", gone.body);

    let res = preview(&m.app, Some(&m.admin), None, &account, &campaign()).await;

    assert_problem(&res, StatusCode::UNPROCESSABLE_ENTITY, "validation_failed");
    assert_eq!(res.body["reason"], "account_disconnected", "{}", res.body);
}

#[sqlx::test(migrations = "../data/migrations")]
async fn preview_without_a_preheader_answers_null(pool: PgPool) {
    let m = mail_fixture(pool).await;
    let account = connect(&m.app, &m.admin, DIRECT, SECRET).await;

    let res = preview(&m.app, Some(&m.admin), None, &account, &campaign()).await;

    assert_eq!(res.status, StatusCode::OK, "{}", res.body);
    assert_eq!(res.body["preheader"], Value::Null, "{}", res.body);
}

#[sqlx::test(migrations = "../data/migrations")]
async fn preview_on_a_disabled_platform_is_409(pool: PgPool) {
    let m = mail_fixture(pool.clone()).await;
    let account = connect(&m.app, &m.admin, DIRECT, SECRET).await;
    PlatformRepo::set_enabled(&pool, &PlatformId::new(DIRECT).unwrap(), false)
        .await
        .unwrap();

    let res = preview(&m.app, Some(&m.admin), None, &account, &campaign()).await;

    assert_problem(&res, StatusCode::CONFLICT, "platform_disabled");
    assert_eq!(m.script.previews(), 0);
}

#[sqlx::test(migrations = "../data/migrations")]
async fn preview_with_a_missing_image_is_404(pool: PgPool) {
    let m = mail_fixture(pool.clone()).await;
    let account = connect(&m.app, &m.admin, DIRECT, SECRET).await;
    let own = upload_png(&m.app, &m.admin).await;
    let with_image = |asset: &str| {
        let mut body = image_document(asset);
        body["options"] = campaign()["options"].clone();
        body
    };
    // The same account and a ready image of the caller's own: the 404s below are the images'.
    let control = preview(&m.app, Some(&m.admin), None, &account, &with_image(&own)).await;
    assert_eq!(control.status, StatusCode::OK, "{}", control.body);

    let (bob, _) = user_with(&m.app, "bob", Some("bob@example.test")).await;
    let theirs = upload_png(&m.app, &bob).await;
    let not_ready = upload_png(&m.app, &m.admin).await;
    sqlx::query("UPDATE media_assets SET status = 'processing' WHERE id = $1")
        .bind(uuid::Uuid::parse_str(&not_ready).unwrap())
        .execute(&pool)
        .await
        .unwrap();
    for asset in [uuid::Uuid::now_v7().to_string(), theirs, not_ready] {
        let res = preview(&m.app, Some(&m.admin), None, &account, &with_image(&asset)).await;
        assert_problem(&res, StatusCode::NOT_FOUND, "not_found");
    }
    assert_eq!(m.script.previews(), 1);
}

#[sqlx::test(migrations = "../data/migrations")]
async fn preview_works_with_live_publishing_off(pool: PgPool) {
    let m = mail_fixture(pool.clone()).await;
    let account = connect(&m.app, &m.admin, DIRECT, SECRET).await;
    set_live(&pool, false, m.admin_id).await;

    let res = preview(&m.app, Some(&m.admin), None, &account, &campaign()).await;

    assert_eq!(res.status, StatusCode::OK, "{}", res.body);
}

/// A mail fixture whose preview and publishing buckets each hold one request, and its direct
/// account.
async fn one_request_buckets(pool: PgPool) -> (Mail, String) {
    let one = RateBucket {
        rate_per_minute: 1,
        burst: 1,
    };
    let m = mail_fixture_with(pool, |s| {
        s.rate_limit.email_previews = one.clone();
        s.rate_limit.publish_actions = one.clone();
    })
    .await;
    let account = connect(&m.app, &m.admin, DIRECT, SECRET).await;
    (m, account)
}

async fn validate_draft(m: &Mail, account: &str) -> TestResponse {
    m.app
        .call(
            Method::POST,
            "/api/v1/posts/validate",
            Some(&m.admin),
            Some(json!({"text": "hi", "targets": [account]})),
        )
        .await
}

#[sqlx::test(migrations = "../data/migrations")]
async fn preview_charges_its_own_bucket(pool: PgPool) {
    let (m, account) = one_request_buckets(pool).await;

    let first = preview(&m.app, Some(&m.admin), None, &account, &campaign()).await;
    let second = preview(&m.app, Some(&m.admin), None, &account, &campaign()).await;
    assert_eq!(first.status, StatusCode::OK, "{}", first.body);
    assert_problem(&second, StatusCode::TOO_MANY_REQUESTS, "rate_limited");
    assert!(second.headers.get(header::RETRY_AFTER).is_some());

    // The spent preview bucket leaves the publishing actions alone.
    let publishing = validate_draft(&m, &account).await;
    assert_eq!(publishing.status, StatusCode::OK, "{}", publishing.body);
}

#[sqlx::test(migrations = "../data/migrations")]
async fn a_spent_publish_bucket_leaves_previews_alone(pool: PgPool) {
    let (m, account) = one_request_buckets(pool).await;

    let first = validate_draft(&m, &account).await;
    let second = validate_draft(&m, &account).await;
    assert_eq!(first.status, StatusCode::OK, "{}", first.body);
    assert_problem(&second, StatusCode::TOO_MANY_REQUESTS, "rate_limited");

    let res = preview(&m.app, Some(&m.admin), None, &account, &campaign()).await;
    assert_eq!(res.status, StatusCode::OK, "{}", res.body);
}
