#![allow(clippy::unwrap_used, clippy::panic)]

mod common;

use std::sync::Arc;

use common::{connect_all, found, mock_agent, platforms, text_format};
use postit_agent_kit::testkit::FakeLinkSignerSource;
use postit_agent_mock::{MockAgent, MockScript, VerifyScript};
use postit_core::{AccountId, Agent, LinkSignerSource, UserId};
use postit_data::OwnerScope;
use postit_data::accounts::GrantStatus;
use postit_data::audit::AuditContext;
use postit_data::testkit::seed_user;
use postit_http::testkit::leak::LogCapture;
use postit_oauth::testkit::{account_service, test_accounts_settings};
use postit_oauth::{AccountError, AccountService};
use sqlx::{Connection, PgPool};

struct Fixture {
    service: AccountService,
    script: MockScript,
    owner: UserId,
    scope: OwnerScope,
}

async fn fixture(pool: &PgPool) -> Fixture {
    platforms(pool, &["fake"]).await;
    let (agent, script) = mock_agent("fake");
    script.set_verify(VerifyScript::Accounts(vec![found("a")]));
    let service = account_service(pool.clone(), vec![agent], test_accounts_settings());
    let owner = seed_user(pool, "active").await;
    Fixture {
        service,
        script,
        owner,
        scope: OwnerScope::own(owner),
    }
}

async fn grant_status(pool: &PgPool) -> String {
    sqlx::query_scalar("SELECT status FROM account_grants")
        .fetch_one(pool)
        .await
        .unwrap()
}

#[sqlx::test(migrations = "../data/migrations")]
async fn bound_client_for_disconnected_account_is_refused(pool: PgPool) {
    let f = fixture(&pool).await;
    let accounts = connect_all(&f.service, &f.scope, "fake").await;
    f.service
        .disconnect(&f.scope, accounts[0].id, AuditContext::default())
        .await
        .unwrap();

    let result = f.service.bound_client(f.owner, accounts[0].id).await;

    assert!(matches!(result, Err(AccountError::AccountDisconnected)));
}

#[sqlx::test(migrations = "../data/migrations")]
async fn bound_client_for_unknown_account_is_not_found(pool: PgPool) {
    let f = fixture(&pool).await;

    let result = f
        .service
        .bound_client(f.owner, AccountId::from_uuid(uuid::Uuid::now_v7()))
        .await;

    assert!(matches!(result, Err(AccountError::NotFound)));
}

#[sqlx::test(migrations = "../data/migrations")]
async fn bound_client_carries_descriptor_and_account_ref(pool: PgPool) {
    let f = fixture(&pool).await;
    let accounts = connect_all(&f.service, &f.scope, "fake").await;
    let account = &accounts[0];

    let bound = f.service.bound_client(f.owner, account.id).await.unwrap();

    assert_eq!(bound.owner, f.owner);
    assert_eq!(bound.grant, account.grant_id.unwrap());
    assert_eq!(bound.account.account, account.id);
    assert_eq!(bound.account.platform, account.platform);
    assert_eq!(bound.account.remote_id, account.remote_account_id);
    assert_eq!(bound.descriptor.platform, account.platform);
    // The client answers for the account it is bound to.
    let info = bound.client.account_info(&bound.account).await.unwrap();
    assert_eq!(info.status, postit_core::AccountStatus::Active);
}

#[sqlx::test(migrations = "../data/migrations")]
async fn signer_is_bound_per_owner(pool: PgPool) {
    platforms(&pool, &["fake"]).await;
    let (agent, script) = mock_agent("fake");
    script.set_verify(VerifyScript::Accounts(vec![found("a")]));
    let source = Arc::new(FakeLinkSignerSource::new());
    let service = postit_oauth::testkit::account_service_with(
        pool.clone(),
        vec![agent],
        test_accounts_settings(),
        postit_oauth::testkit::TestOptions {
            link_signer: Arc::clone(&source) as Arc<dyn LinkSignerSource>,
            ..postit_oauth::testkit::TestOptions::default()
        },
    );
    let first = seed_user(&pool, "active").await;
    let second = seed_user(&pool, "active").await;
    let first_account = connect_all(&service, &OwnerScope::own(first), "fake").await[0].id;
    script.set_verify(VerifyScript::Accounts(vec![found("b")]));
    let second_account = connect_all(&service, &OwnerScope::own(second), "fake").await[0].id;
    let before = source.owners().len();

    service.bound_client(first, first_account).await.unwrap();
    service.bound_client(second, second_account).await.unwrap();

    assert_eq!(source.owners()[before..], [first, second]);
}

#[sqlx::test(migrations = "../data/migrations")]
async fn mark_needs_reconnect_in_rolls_back_with_the_callers_transaction(pool: PgPool) {
    let f = fixture(&pool).await;
    let accounts = connect_all(&f.service, &f.scope, "fake").await;
    let grant = accounts[0].grant_id.unwrap();

    let mut conn = pool.acquire().await.unwrap();
    let mut tx = conn.begin().await.unwrap();
    f.service
        .mark_needs_reconnect_in(&mut tx, &f.scope, grant, AuditContext::default())
        .await
        .unwrap();
    tx.rollback().await.unwrap();

    assert_eq!(grant_status(&pool).await, GrantStatus::Active.as_str());
    let events: i64 = sqlx::query_scalar(
        "SELECT count(*) FROM audit_events WHERE kind = 'account_needs_reconnect'",
    )
    .fetch_one(&pool)
    .await
    .unwrap();
    assert_eq!(events, 0);

    // Committed, the same call marks the grant and writes the event.
    let mut conn = pool.acquire().await.unwrap();
    let mut tx = conn.begin().await.unwrap();
    f.service
        .mark_needs_reconnect_in(&mut tx, &f.scope, grant, AuditContext::default())
        .await
        .unwrap();
    tx.commit().await.unwrap();
    assert_eq!(
        grant_status(&pool).await,
        GrantStatus::NeedsReconnect.as_str()
    );
}

#[sqlx::test(migrations = "../data/migrations")]
async fn bound_client_for_a_switched_off_platform_is_disabled(pool: PgPool) {
    let f = fixture(&pool).await;
    let accounts = connect_all(&f.service, &f.scope, "fake").await;
    sqlx::query("UPDATE platforms SET enabled = FALSE WHERE id = 'fake'")
        .execute(&pool)
        .await
        .unwrap();

    let result = f.service.bound_client(f.owner, accounts[0].id).await;

    assert!(matches!(result, Err(AccountError::PlatformDisabled)));
}

#[sqlx::test(migrations = "../data/migrations")]
async fn bound_client_for_an_unconfigured_platform_is_unavailable(pool: PgPool) {
    let f = fixture(&pool).await;
    let accounts = connect_all(&f.service, &f.scope, "fake").await;
    // The same platform ID now served by an OAuth agent whose app config is missing.
    let unconfigured = postit_oauth::testkit::account_service_with(
        pool.clone(),
        vec![common::mock_oauth_agent("fake")],
        test_accounts_settings(),
        postit_oauth::testkit::TestOptions {
            configs: [(common::platform("fake"), None)].into_iter().collect(),
            ..postit_oauth::testkit::TestOptions::default()
        },
    );

    let result = unconfigured.bound_client(f.owner, accounts[0].id).await;

    assert!(matches!(result, Err(AccountError::PlatformUnavailable)));
}

#[sqlx::test(migrations = "../data/migrations")]
async fn bound_client_for_a_platform_not_compiled_in_is_not_found(pool: PgPool) {
    let f = fixture(&pool).await;
    let accounts = connect_all(&f.service, &f.scope, "fake").await;
    let without_agent = account_service(pool.clone(), Vec::new(), test_accounts_settings());

    let result = without_agent.bound_client(f.owner, accounts[0].id).await;

    assert!(matches!(result, Err(AccountError::PlatformNotFound)));
}

#[sqlx::test(migrations = "../data/migrations")]
async fn marking_an_already_marked_grant_tells_nobody_again(pool: PgPool) {
    let f = fixture(&pool).await;
    let accounts = connect_all(&f.service, &f.scope, "fake").await;
    let grant = accounts[0].grant_id.unwrap();
    let counts = || async {
        let events: i64 = sqlx::query_scalar(
            "SELECT count(*) FROM audit_events WHERE kind = 'account_needs_reconnect'",
        )
        .fetch_one(&pool)
        .await
        .unwrap();
        let notices: i64 = sqlx::query_scalar(
            "SELECT count(*) FROM notifications WHERE kind = 'account_needs_reconnect'",
        )
        .fetch_one(&pool)
        .await
        .unwrap();
        (events, notices)
    };

    f.service
        .mark_needs_reconnect(&f.scope, grant, AuditContext::default())
        .await
        .unwrap();
    let first = counts().await;
    f.service
        .mark_needs_reconnect(&f.scope, grant, AuditContext::default())
        .await
        .unwrap();

    assert_eq!(first, (1, 1));
    assert_eq!(counts().await, first);
}

#[sqlx::test(migrations = "../data/migrations")]
async fn bound_descriptor_carries_the_account_formats(pool: PgPool) {
    let f = fixture(&pool).await;
    let limits = vec![text_format(1_100)];
    f.script.set_formats(Some(limits.clone()));
    let accounts = connect_all(&f.service, &f.scope, "fake").await;

    let bound = f
        .service
        .bound_client(f.owner, accounts[0].id)
        .await
        .unwrap();

    assert_eq!(bound.descriptor.formats, limits);
}

#[sqlx::test(migrations = "../data/migrations")]
async fn unreadable_stored_formats_count_as_none(pool: PgPool) {
    let f = fixture(&pool).await;
    let accounts = connect_all(&f.service, &f.scope, "fake").await;
    sqlx::query("UPDATE connected_accounts SET formats = '{\"v\": 0}'::jsonb WHERE id = $1")
        .bind(accounts[0].id.as_uuid())
        .execute(&pool)
        .await
        .unwrap();
    let own = MockAgent::broadcast()
        .with_platform(common::platform("fake"))
        .descriptor()
        .formats
        .clone();
    let (logs, _guard) = LogCapture::install();

    let bound = f
        .service
        .bound_client(f.owner, accounts[0].id)
        .await
        .unwrap();

    assert_eq!(bound.descriptor.formats, own);
    let info = bound.client.account_info(&bound.account).await.unwrap();
    assert_eq!(info.status, postit_core::AccountStatus::Active);
    let text = logs.text();
    assert!(text.contains("WARN"), "expected a warning log: {text}");
    assert!(text.contains("unreadable"), "{text}");
}
