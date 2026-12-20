#![cfg(feature = "testkit")]

use postit_data::audit::AuditContext;
use postit_i18n::Locale;
use std::time::Duration;

use jsonwebtoken::Algorithm;
use postit_config::{BootstrapSettings, HttpSettings, UserinfoMode};
use postit_core::UserId;
use postit_data::users::{UserRole, UserStatus, UsersRepo};
use postit_identity::discovery::{HttpJwksSource, OidcDiscovery};
use postit_identity::testkit::{TestIssuer, claims_transformer as transformer};
use postit_identity::verifier::Verifier;
use serde::Serialize;
use sqlx::PgPool;

#[derive(Serialize)]
struct Claims {
    sub: String,
    iss: String,
    aud: String,
    exp: i64,
    #[serde(skip_serializing_if = "Option::is_none")]
    email: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    email_verified: Option<bool>,
    #[serde(skip_serializing_if = "Option::is_none")]
    name: Option<String>,
}

fn http_client() -> reqwest::Client {
    postit_http::build_client(&HttpSettings {
        connect_timeout: Duration::from_secs(5),
        request_timeout: Duration::from_secs(5),
        user_agent: "postit-identity-test/0".to_string(),
        extra_ca_files: Vec::new(),
    })
    .unwrap_or_else(|err| unreachable!("building test http client: {err}"))
}

fn verifier(issuer: &TestIssuer) -> Verifier {
    Verifier::new(
        issuer
            .issuer_url()
            .to_string()
            .trim_end_matches('/')
            .to_string(),
        vec!["postit".to_string()],
        vec![Algorithm::RS256, Algorithm::ES256],
        Duration::from_secs(0),
    )
}

fn token(
    issuer: &TestIssuer,
    sub: &str,
    email: Option<&str>,
    email_verified: Option<bool>,
    name: Option<&str>,
) -> String {
    issuer.mint(
        &Claims {
            sub: sub.to_string(),
            iss: issuer
                .issuer_url()
                .to_string()
                .trim_end_matches('/')
                .to_string(),
            aud: "postit".to_string(),
            exp: chrono::Utc::now().timestamp() + 3600,
            email: email.map(str::to_string),
            email_verified,
            name: name.map(str::to_string),
        },
        Algorithm::RS256,
    )
}

#[sqlx::test(migrations = "../data/migrations")]
async fn first_sign_in_provisions_a_pending_member(pool: PgPool) {
    let issuer = TestIssuer::start().await;
    let bearer = token(
        &issuer,
        "sub-1",
        Some("ada@example.test"),
        Some(true),
        Some("Ada"),
    );
    let verified = verifier(&issuer)
        .verify(&bearer, &issuer_jwks(&issuer).await)
        .unwrap_or_else(|e| unreachable!("verify: {e}"));
    let transformer = transformer(
        pool,
        &issuer,
        UserinfoMode::Never,
        BootstrapSettings {
            admin_email: None,
            admin_subject: None,
        },
    );

    let user = transformer
        .transform(&verified, &bearer, AuditContext::default(), Locale::EnUs)
        .await
        .unwrap_or_else(|e| unreachable!("transform: {e}"));

    assert_eq!(user.role, UserRole::Member);
    assert_eq!(user.status, UserStatus::Pending);
    assert_eq!(user.display_name, "Ada");
    assert_eq!(user.email.as_deref(), Some("ada@example.test"));
}

#[sqlx::test(migrations = "../data/migrations")]
async fn bootstrap_promotes_a_newly_created_matching_user(pool: PgPool) {
    let issuer = TestIssuer::start().await;
    let bearer = token(
        &issuer,
        "admin-sub",
        Some("admin@example.test"),
        Some(true),
        Some("Admin"),
    );
    let verified = verifier(&issuer)
        .verify(&bearer, &issuer_jwks(&issuer).await)
        .unwrap_or_else(|e| unreachable!("verify: {e}"));
    let bootstrap = BootstrapSettings {
        admin_email: Some("admin@example.test".to_string()),
        admin_subject: None,
    };
    let transformer = transformer(pool, &issuer, UserinfoMode::Never, bootstrap);

    let user = transformer
        .transform(&verified, &bearer, AuditContext::default(), Locale::EnUs)
        .await
        .unwrap_or_else(|e| unreachable!("transform: {e}"));

    assert_eq!(user.role, UserRole::Admin);
    assert_eq!(user.status, UserStatus::Active);
}

#[sqlx::test(migrations = "../data/migrations")]
async fn bootstrap_ignores_admin_email_without_email_verified(pool: PgPool) {
    let issuer = TestIssuer::start().await;
    let bearer = token(
        &issuer,
        "admin-sub",
        Some("admin@example.test"),
        Some(false),
        Some("Admin"),
    );
    let verified = verifier(&issuer)
        .verify(&bearer, &issuer_jwks(&issuer).await)
        .unwrap_or_else(|e| unreachable!("verify: {e}"));
    let bootstrap = BootstrapSettings {
        admin_email: Some("admin@example.test".to_string()),
        admin_subject: None,
    };
    let transformer = transformer(pool, &issuer, UserinfoMode::Never, bootstrap);

    let user = transformer
        .transform(&verified, &bearer, AuditContext::default(), Locale::EnUs)
        .await
        .unwrap_or_else(|e| unreachable!("transform: {e}"));

    assert_eq!(user.role, UserRole::Member);
    assert_eq!(user.status, UserStatus::Pending);
}

#[sqlx::test(migrations = "../data/migrations")]
async fn bootstrap_never_promotes_an_existing_user_who_starts_matching_later(pool: PgPool) {
    // Review Focus: only a newly created user is considered for bootstrap.
    let issuer = TestIssuer::start().await;
    let bearer = token(
        &issuer,
        "later-admin-sub",
        Some("later@example.test"),
        Some(true),
        Some("Later"),
    );

    // First sign-in: no bootstrap rule matches yet, so the user is provisioned as a
    // pending member.
    let verified = verifier(&issuer)
        .verify(&bearer, &issuer_jwks(&issuer).await)
        .unwrap_or_else(|e| unreachable!("verify: {e}"));
    let no_bootstrap = BootstrapSettings {
        admin_email: None,
        admin_subject: None,
    };
    let transformer1 = transformer(pool.clone(), &issuer, UserinfoMode::Never, no_bootstrap);
    let first = transformer1
        .transform(&verified, &bearer, AuditContext::default(), Locale::EnUs)
        .await
        .unwrap_or_else(|e| unreachable!("first transform: {e}"));
    assert_eq!(first.status, UserStatus::Pending);

    // Second sign-in with a config that now matches this already-existing user must not
    // promote them.
    let matching_bootstrap = BootstrapSettings {
        admin_email: Some("later@example.test".to_string()),
        admin_subject: None,
    };
    let transformer2 = transformer(pool, &issuer, UserinfoMode::Never, matching_bootstrap);
    let second = transformer2
        .transform(&verified, &bearer, AuditContext::default(), Locale::EnUs)
        .await
        .unwrap_or_else(|e| unreachable!("second transform: {e}"));

    assert_eq!(second.id, first.id);
    assert_eq!(second.role, UserRole::Member);
    assert_eq!(second.status, UserStatus::Pending);
}

#[sqlx::test(migrations = "../data/migrations")]
async fn userinfo_fills_a_claim_missing_from_the_access_token(pool: PgPool) {
    let issuer = TestIssuer::start().await;
    let bearer = token(&issuer, "sub-1", None, None, None);
    issuer
        .mount_userinfo(&bearer, serde_json::json!({"sub": "sub-1", "email": "from-userinfo@example.test", "email_verified": true, "name": "From Userinfo"}))
        .await;
    let verified = verifier(&issuer)
        .verify(&bearer, &issuer_jwks(&issuer).await)
        .unwrap_or_else(|e| unreachable!("verify: {e}"));
    let transformer = transformer(
        pool,
        &issuer,
        UserinfoMode::Fallback,
        BootstrapSettings {
            admin_email: None,
            admin_subject: None,
        },
    );

    let user = transformer
        .transform(&verified, &bearer, AuditContext::default(), Locale::EnUs)
        .await
        .unwrap_or_else(|e| unreachable!("transform: {e}"));

    assert_eq!(user.email.as_deref(), Some("from-userinfo@example.test"));
    assert_eq!(user.display_name, "From Userinfo");
}

#[sqlx::test(migrations = "../data/migrations")]
async fn a_userinfo_response_with_a_mismatched_sub_is_ignored(pool: PgPool) {
    let issuer = TestIssuer::start().await;
    let bearer = token(&issuer, "sub-1", None, None, None);
    issuer
        .mount_userinfo(&bearer, serde_json::json!({"sub": "someone-else", "email": "attacker@example.test", "email_verified": true}))
        .await;
    let verified = verifier(&issuer)
        .verify(&bearer, &issuer_jwks(&issuer).await)
        .unwrap_or_else(|e| unreachable!("verify: {e}"));
    let transformer = transformer(
        pool,
        &issuer,
        UserinfoMode::Fallback,
        BootstrapSettings {
            admin_email: None,
            admin_subject: None,
        },
    );

    let user = transformer
        .transform(&verified, &bearer, AuditContext::default(), Locale::EnUs)
        .await
        .unwrap_or_else(|e| unreachable!("transform: {e}"));

    assert!(user.email.is_none());
    assert_eq!(user.display_name, "sub-1");
}

/// An existing user with a full stored profile signs in again on a token that carries no
/// profile claims, while `userinfo` answers with `response`. Sign-in must succeed and the
/// stored email, verified flag and display name must survive.
async fn stored_profile_survives_a_degraded_userinfo(
    pool: PgPool,
    response: wiremock::ResponseTemplate,
) {
    let issuer = TestIssuer::start().await;
    let transformer = transformer(
        pool,
        &issuer,
        UserinfoMode::Fallback,
        BootstrapSettings {
            admin_email: None,
            admin_subject: None,
        },
    );
    let full = token(
        &issuer,
        "sub-1",
        Some("ada@example.test"),
        Some(true),
        Some("Ada"),
    );
    let first = transformer
        .transform(
            &verifier(&issuer)
                .verify(&full, &issuer_jwks(&issuer).await)
                .unwrap_or_else(|e| unreachable!("verify: {e}")),
            &full,
            AuditContext::default(),
            Locale::EnUs,
        )
        .await
        .unwrap_or_else(|e| unreachable!("first transform: {e}"));
    assert_eq!(first.email.as_deref(), Some("ada@example.test"));

    issuer.mount_userinfo_response(response).await;
    let bare = token(&issuer, "sub-1", None, None, None);
    let second = transformer
        .transform(
            &verifier(&issuer)
                .verify(&bare, &issuer_jwks(&issuer).await)
                .unwrap_or_else(|e| unreachable!("verify: {e}")),
            &bare,
            AuditContext::default(),
            Locale::EnUs,
        )
        .await
        .unwrap_or_else(|e| unreachable!("a degraded userinfo must not fail sign-in: {e}"));

    assert_eq!(second.id, first.id);
    assert_eq!(second.email.as_deref(), Some("ada@example.test"));
    assert!(second.email_verified);
    assert_eq!(second.display_name, "Ada");
}

#[sqlx::test(migrations = "../data/migrations")]
async fn a_userinfo_5xx_keeps_the_stored_profile(pool: PgPool) {
    stored_profile_survives_a_degraded_userinfo(
        pool,
        wiremock::ResponseTemplate::new(503).set_body_json(serde_json::json!({"error": "down"})),
    )
    .await;
}

#[sqlx::test(migrations = "../data/migrations")]
async fn a_userinfo_401_with_a_json_error_keeps_the_stored_profile(pool: PgPool) {
    stored_profile_survives_a_degraded_userinfo(
        pool,
        wiremock::ResponseTemplate::new(401)
            .set_body_json(serde_json::json!({"error": "invalid_token"})),
    )
    .await;
}

#[sqlx::test(migrations = "../data/migrations")]
async fn a_non_json_userinfo_body_keeps_the_stored_profile(pool: PgPool) {
    stored_profile_survives_a_degraded_userinfo(
        pool,
        wiremock::ResponseTemplate::new(200)
            .insert_header("content-type", "text/html")
            .set_body_string("<html>bad gateway page</html>"),
    )
    .await;
}

#[sqlx::test(migrations = "../data/migrations")]
async fn a_non_json_userinfo_error_does_not_fail_sign_in(pool: PgPool) {
    stored_profile_survives_a_degraded_userinfo(
        pool,
        wiremock::ResponseTemplate::new(502)
            .insert_header("content-type", "text/html")
            .set_body_string("<html>bad gateway</html>"),
    )
    .await;
}

#[sqlx::test(migrations = "../data/migrations")]
async fn a_userinfo_sub_mismatch_keeps_the_stored_profile(pool: PgPool) {
    stored_profile_survives_a_degraded_userinfo(
        pool,
        wiremock::ResponseTemplate::new(200).set_body_json(
            serde_json::json!({"sub": "someone-else", "email": "attacker@example.test"}),
        ),
    )
    .await;
}

/// Signs `sub-1` in once with a full profile, then again on `second_token_claims` (a token
/// carrying only some profile claims) while userinfo answers 503 or is not advertised.
async fn second_sign_in_with(
    pool: PgPool,
    issuer: TestIssuer,
    second: (Option<&str>, Option<bool>, Option<&str>),
) -> (
    postit_data::users::UserRecord,
    postit_data::users::UserRecord,
) {
    let transformer = transformer(
        pool,
        &issuer,
        UserinfoMode::Fallback,
        BootstrapSettings {
            admin_email: None,
            admin_subject: None,
        },
    );
    let jwks = issuer_jwks(&issuer).await;
    let full = token(
        &issuer,
        "sub-1",
        Some("ada@example.test"),
        Some(true),
        Some("Ada"),
    );
    let first = transformer
        .transform(
            &verifier(&issuer)
                .verify(&full, &jwks)
                .unwrap_or_else(|e| unreachable!("verify: {e}")),
            &full,
            AuditContext::default(),
            Locale::EnUs,
        )
        .await
        .unwrap_or_else(|e| unreachable!("first transform: {e}"));
    let partial = token(&issuer, "sub-1", second.0, second.1, second.2);
    let after = transformer
        .transform(
            &verifier(&issuer)
                .verify(&partial, &jwks)
                .unwrap_or_else(|e| unreachable!("verify: {e}")),
            &partial,
            AuditContext::default(),
            Locale::EnUs,
        )
        .await
        .unwrap_or_else(|e| unreachable!("second transform: {e}"));
    (first, after)
}

#[sqlx::test(migrations = "../data/migrations")]
async fn an_idp_without_a_userinfo_endpoint_refreshes_the_profile_from_token_claims(pool: PgPool) {
    let issuer = TestIssuer::start_without_userinfo().await;
    let (first, after) = second_sign_in_with(
        pool,
        issuer,
        (Some("new@example.test"), Some(true), Some("Ada Lovelace")),
    )
    .await;
    assert_eq!(after.id, first.id);
    assert_eq!(after.email.as_deref(), Some("new@example.test"));
    assert_eq!(after.display_name, "Ada Lovelace");
}

#[sqlx::test(migrations = "../data/migrations")]
async fn a_degraded_userinfo_still_applies_the_token_claims_that_are_present(pool: PgPool) {
    let issuer = TestIssuer::start().await;
    issuer
        .mount_userinfo_response(wiremock::ResponseTemplate::new(503))
        .await;
    // The token carries a new verified email but no name claim at all.
    let (first, after) =
        second_sign_in_with(pool, issuer, (Some("new@example.test"), Some(true), None)).await;
    assert_eq!(after.id, first.id);
    assert_eq!(after.email.as_deref(), Some("new@example.test"));
    assert!(after.email_verified);
    // No name claim in the token: the stored display name stays.
    assert_eq!(after.display_name, "Ada");
}

#[sqlx::test(migrations = "../data/migrations")]
async fn a_degraded_userinfo_keeps_stored_fields_the_token_does_not_carry(pool: PgPool) {
    let issuer = TestIssuer::start().await;
    issuer
        .mount_userinfo_response(wiremock::ResponseTemplate::new(503))
        .await;
    let (_, after) = second_sign_in_with(pool, issuer, (None, None, None)).await;
    assert_eq!(after.email.as_deref(), Some("ada@example.test"));
    assert!(after.email_verified);
    assert_eq!(after.display_name, "Ada");
}

#[sqlx::test(migrations = "../data/migrations")]
async fn display_name_falls_back_through_preferred_username_then_email_then_subject(pool: PgPool) {
    let issuer = TestIssuer::start().await;
    let bearer = issuer.mint(
        &serde_json::json!({
            "sub": "sub-1",
            "iss": issuer.issuer_url().to_string().trim_end_matches('/'),
            "aud": "postit",
            "exp": chrono::Utc::now().timestamp() + 3600,
            "preferred_username": "adaverse",
            "email": "ada@example.test",
        }),
        Algorithm::RS256,
    );
    let verified = verifier(&issuer)
        .verify(&bearer, &issuer_jwks(&issuer).await)
        .unwrap_or_else(|e| unreachable!("verify: {e}"));
    let transformer = transformer(
        pool,
        &issuer,
        UserinfoMode::Never,
        BootstrapSettings {
            admin_email: None,
            admin_subject: None,
        },
    );

    let user = transformer
        .transform(&verified, &bearer, AuditContext::default(), Locale::EnUs)
        .await
        .unwrap_or_else(|e| unreachable!("transform: {e}"));

    // No `name` claim, so it falls to `preferred_username`.
    assert_eq!(user.display_name, "adaverse");
}

async fn issuer_jwks(issuer: &TestIssuer) -> jsonwebtoken::jwk::JwkSet {
    let client = http_client();
    let source = HttpJwksSource::new(client, issuer.issuer_url());
    let discovery = OidcDiscovery::new(source, Duration::from_secs(3600));
    discovery
        .jwks()
        .await
        .unwrap_or_else(|e| unreachable!("jwks: {e}"))
}

async fn send_email_rows(pool: &PgPool) -> Vec<serde_json::Value> {
    sqlx::query_scalar(
        "SELECT payload FROM job_outbox WHERE job_type = 'send_email' ORDER BY created_at",
    )
    .fetch_all(pool)
    .await
    .unwrap_or_else(|e| unreachable!("outbox: {e}"))
}

#[sqlx::test(migrations = "../data/migrations")]
async fn a_pending_sign_up_enqueues_one_approval_email_per_active_admin(pool: PgPool) {
    let issuer = TestIssuer::start().await;
    let bootstrap = BootstrapSettings {
        admin_email: None,
        admin_subject: Some("admin-1".into()),
    };
    let t = transformer(pool.clone(), &issuer, UserinfoMode::Never, bootstrap);

    // Bootstrap admin: nobody to notify, and it is not pending.
    let (admin_token, admin_claims) =
        issuer.token_and_claims("admin-1", Some("a@x.test"), Some(true), Some("Admin"));
    t.transform(
        &admin_claims,
        &admin_token,
        AuditContext::default(),
        Locale::EnUs,
    )
    .await
    .unwrap_or_else(|e| unreachable!("admin: {e}"));
    assert_eq!(send_email_rows(&pool).await, [] as [serde_json::Value; 0]);

    // A second active admin.
    let second = UserId::from(uuid::Uuid::now_v7());
    let mut conn = pool
        .acquire()
        .await
        .unwrap_or_else(|e| unreachable!("acquire: {e}"));
    UsersRepo::provision(
        &mut conn,
        second,
        "https://other.test",
        "admin-2",
        "Second",
        postit_data::limits::UserLimitDefaults::default(),
    )
    .await
    .unwrap_or_else(|e| unreachable!("provision: {e}"));
    UsersRepo::grant_admin(&mut conn, second)
        .await
        .unwrap_or_else(|e| unreachable!("grant: {e}"));
    drop(conn);

    let (member_token, claims) =
        issuer.token_and_claims("member-1", Some("m@x.test"), Some(true), Some("Member"));
    let member = t
        .transform(
            &claims,
            &member_token,
            AuditContext::default(),
            Locale::EnUs,
        )
        .await
        .unwrap_or_else(|e| unreachable!("member: {e}"));
    assert_eq!(member.status, UserStatus::Pending);

    let rows = send_email_rows(&pool).await;
    assert_eq!(rows.len(), 2);
    assert!(rows.iter().all(|r| r["kind"] == "user_pending_approval"));

    // Signing in again does not notify again.
    t.transform(
        &claims,
        &member_token,
        AuditContext::default(),
        Locale::EnUs,
    )
    .await
    .unwrap_or_else(|e| unreachable!("again: {e}"));
    assert_eq!(send_email_rows(&pool).await.len(), 2);
}

#[sqlx::test(migrations = "../data/migrations")]
async fn concurrent_bootstrap_eligible_first_sign_ins_produce_exactly_one_admin(pool: PgPool) {
    const SIGN_INS: usize = 32;
    let issuer = TestIssuer::start().await;
    let transformer = std::sync::Arc::new(transformer(
        pool.clone(),
        &issuer,
        UserinfoMode::Never,
        BootstrapSettings {
            admin_email: Some("admin@example.test".to_string()),
            admin_subject: None,
        },
    ));

    // Open every pooled connection up front so the sign-ins start together instead of
    // trickling in behind connection setup.
    let mut warm = Vec::new();
    for _ in 0..pool.options().get_max_connections() {
        warm.push(
            pool.acquire()
                .await
                .unwrap_or_else(|e| unreachable!("acquire: {e}")),
        );
    }
    drop(warm);

    // Distinct subjects, all presenting the verified bootstrap email, all racing through the
    // real transform path on separate pool connections.
    let sign_ins = (0..SIGN_INS)
        .map(|n| {
            let (bearer, claims) = issuer.token_and_claims(
                &format!("racer-{n}"),
                Some("admin@example.test"),
                Some(true),
                Some("Racer"),
            );
            let transformer = std::sync::Arc::clone(&transformer);
            tokio::spawn(async move {
                transformer
                    .transform(&claims, &bearer, AuditContext::default(), Locale::EnUs)
                    .await
            })
        })
        // Spawn them all before awaiting any: a lazy iterator would run them one at a time.
        .collect::<Vec<_>>();
    for sign_in in sign_ins {
        sign_in
            .await
            .unwrap_or_else(|e| unreachable!("join: {e}"))
            .unwrap_or_else(|e| unreachable!("transform: {e}"));
    }

    let admins: i64 =
        sqlx::query_scalar("SELECT count(*) FROM users WHERE role = 'admin' AND status = 'active'")
            .fetch_one(&pool)
            .await
            .unwrap_or_else(|e| unreachable!("count admins: {e}"));
    let users: i64 = sqlx::query_scalar("SELECT count(*) FROM users")
        .fetch_one(&pool)
        .await
        .unwrap_or_else(|e| unreachable!("count users: {e}"));
    let grants: i64 = sqlx::query_scalar(
        "SELECT count(*) FROM audit_events WHERE kind = 'bootstrap_admin_granted'",
    )
    .fetch_one(&pool)
    .await
    .unwrap_or_else(|e| unreachable!("count grants: {e}"));

    assert_eq!(users, i64::try_from(SIGN_INS).unwrap_or_default());
    assert_eq!(admins, 1, "exactly one active admin");
    assert_eq!(grants, 1, "exactly one bootstrap grant");
}

async fn stored_locale(pool: &PgPool, user: UserId) -> String {
    sqlx::query_scalar("SELECT locale FROM user_preferences WHERE user_id = $1")
        .bind(user.as_uuid())
        .fetch_one(pool)
        .await
        .unwrap_or_else(|e| unreachable!("read locale: {e}"))
}

#[sqlx::test(migrations = "../data/migrations")]
async fn first_sign_in_stores_locale(pool: PgPool) {
    let issuer = TestIssuer::start().await;
    let bearer = token(
        &issuer,
        "sub-kept",
        Some("a@example.test"),
        Some(true),
        None,
    );
    let verified = verifier(&issuer)
        .verify(&bearer, &issuer_jwks(&issuer).await)
        .unwrap_or_else(|e| unreachable!("verify: {e}"));
    let transformer = transformer(
        pool.clone(),
        &issuer,
        UserinfoMode::Never,
        BootstrapSettings {
            admin_email: None,
            admin_subject: None,
        },
    );

    let user = transformer
        .transform(&verified, &bearer, AuditContext::default(), Locale::EnUs)
        .await
        .unwrap_or_else(|e| unreachable!("transform: {e}"));

    assert_eq!(stored_locale(&pool, user.id).await, "en-US");
}

#[sqlx::test(migrations = "../data/migrations")]
async fn later_sign_in_keeps_stored_locale(pool: PgPool) {
    let issuer = TestIssuer::start().await;
    let bearer = token(
        &issuer,
        "sub-kept",
        Some("a@example.test"),
        Some(true),
        None,
    );
    let verified = verifier(&issuer)
        .verify(&bearer, &issuer_jwks(&issuer).await)
        .unwrap_or_else(|e| unreachable!("verify: {e}"));
    let transformer = transformer(
        pool.clone(),
        &issuer,
        UserinfoMode::Never,
        BootstrapSettings {
            admin_email: None,
            admin_subject: None,
        },
    );

    let first = transformer
        .transform(&verified, &bearer, AuditContext::default(), Locale::EnUs)
        .await
        .unwrap_or_else(|e| unreachable!("first transform: {e}"));
    // A locale the user saved since then stays.
    sqlx::query("UPDATE user_preferences SET locale = 'fr' WHERE user_id = $1")
        .bind(first.id.as_uuid())
        .execute(&pool)
        .await
        .unwrap_or_else(|e| unreachable!("update: {e}"));
    let second = transformer
        .transform(&verified, &bearer, AuditContext::default(), Locale::EnUs)
        .await
        .unwrap_or_else(|e| unreachable!("second transform: {e}"));

    assert_eq!(second.id, first.id);
    assert_eq!(stored_locale(&pool, first.id).await, "fr");
}
