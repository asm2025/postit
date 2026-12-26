#![allow(clippy::unwrap_used, clippy::panic)]

mod common;

use common::{broken_formats, connect_all, found, mock_agent, platforms, text_format};
use emixdb::dto::Pagination;
use postit_agent_mock::{InfoScript, MockScript, VerifyScript};
use postit_core::{AccountId, UserId, ViolationCode};
use postit_data::accounts::{AccountStatus, GrantStatus};
use postit_data::audit::AuditContext;
use postit_data::testkit::{Callers, callers, seed_user};
use postit_data::{OwnerScope, ScopeError};
use postit_http::testkit::leak::LogCapture;
use postit_oauth::testkit::{account_service, test_accounts_settings};
use postit_oauth::{AccountError, AccountService, ConnectKind};
use sqlx::PgPool;
use uuid::Uuid;

fn page() -> Pagination {
    Pagination {
        page: 1,
        page_size: 50,
    }
}

struct Fixture {
    service: AccountService,
    script: MockScript,
    owner: UserId,
    scope: OwnerScope,
}

async fn fixture(pool: &PgPool, accounts: &[&str]) -> Fixture {
    platforms(pool, &["fake"]).await;
    let (agent, script) = mock_agent("fake");
    script.set_verify(VerifyScript::Accounts(
        accounts.iter().map(|id| found(id)).collect(),
    ));
    let service = account_service(pool.clone(), vec![agent], test_accounts_settings());
    let owner = seed_user(pool, "active").await;
    Fixture {
        service,
        script,
        owner,
        scope: OwnerScope::own(owner),
    }
}

async fn who(pool: &PgPool, f: &Fixture, visible: &[AccountId]) -> Callers {
    callers(pool, f.owner, visible).await
}

#[sqlx::test(migrations = "../data/migrations")]
async fn list_hides_disconnected_by_default(pool: PgPool) {
    let f = fixture(&pool, &["a", "b"]).await;
    let accounts = connect_all(&f.service, &f.scope, "fake").await;
    f.service
        .disconnect(&f.scope, accounts[0].id, AuditContext::default())
        .await
        .unwrap();

    let listed = f.service.list(&f.scope, None, false, page()).await.unwrap();

    assert_eq!(listed.total, 1);
    assert_eq!(listed.data[0].account.id, accounts[1].id);
    assert_eq!(listed.data[0].connect, Some(ConnectKind::Credentials));
}

#[sqlx::test(migrations = "../data/migrations")]
async fn list_include_disconnected(pool: PgPool) {
    let f = fixture(&pool, &["a", "b"]).await;
    let accounts = connect_all(&f.service, &f.scope, "fake").await;
    f.service
        .disconnect(&f.scope, accounts[0].id, AuditContext::default())
        .await
        .unwrap();

    let listed = f.service.list(&f.scope, None, true, page()).await.unwrap();

    assert_eq!(listed.total, 2);
}

#[sqlx::test(migrations = "../data/migrations")]
async fn list_and_get_respect_account_limit(pool: PgPool) {
    let f = fixture(&pool, &["a", "b"]).await;
    let accounts = connect_all(&f.service, &f.scope, "fake").await;
    let who = who(&pool, &f, &[accounts[0].id]).await;

    for (name, scope) in [
        ("view", &who.view),
        ("edit", &who.edit),
        ("publish", &who.publish),
    ] {
        let listed = f.service.list(scope, None, false, page()).await.unwrap();
        assert_eq!(listed.total, 2, "{name}");
    }
    let limited = f
        .service
        .list(&who.limited, None, false, page())
        .await
        .unwrap();
    assert_eq!(limited.total, 1);
    assert_eq!(limited.data[0].account.id, accounts[0].id);
    assert!(matches!(
        f.service.get(&who.limited, accounts[1].id).await,
        Err(AccountError::NotFound)
    ));
    let stranger = f
        .service
        .list(&who.stranger, None, false, page())
        .await
        .unwrap();
    assert_eq!(stranger.total, 0);
    assert!(matches!(
        f.service.get(&who.stranger, accounts[0].id).await,
        Err(AccountError::NotFound)
    ));
}

#[sqlx::test(migrations = "../data/migrations")]
async fn update_owner_only(pool: PgPool) {
    let f = fixture(&pool, &["a"]).await;
    let accounts = connect_all(&f.service, &f.scope, "fake").await;
    let who = who(&pool, &f, &[]).await;

    for scope in [&who.view, &who.edit, &who.publish, &who.limited] {
        let result = f
            .service
            .update(scope, accounts[0].id, Some(true), None)
            .await;
        assert!(matches!(
            result,
            Err(AccountError::Scope(ScopeError::OwnerOnly))
        ));
    }
    let renamed = f
        .service
        .update(
            &f.scope,
            accounts[0].id,
            Some(true),
            Some("  Mine ".to_owned()),
        )
        .await
        .unwrap();
    assert!(renamed.account.test_account);
    assert_eq!(renamed.account.display_name, "Mine");
}

#[sqlx::test(migrations = "../data/migrations")]
async fn update_rejects_blank_name(pool: PgPool) {
    let f = fixture(&pool, &["a"]).await;
    let accounts = connect_all(&f.service, &f.scope, "fake").await;

    let blank = f
        .service
        .update(&f.scope, accounts[0].id, None, Some("   ".to_owned()))
        .await;
    let long = f
        .service
        .update(&f.scope, accounts[0].id, None, Some("x".repeat(101)))
        .await;

    let Err(AccountError::Validation(blank)) = blank else {
        panic!("expected validation");
    };
    assert_eq!(blank[0].code, ViolationCode::OptionTooShort);
    assert_eq!(blank[0].path.as_deref(), Some("display_name"));
    let Err(AccountError::Validation(long)) = long else {
        panic!("expected validation");
    };
    assert_eq!(long[0].code, ViolationCode::OptionTooLong);
}

#[sqlx::test(migrations = "../data/migrations")]
async fn check_marks_checked_and_passes_remote_id(pool: PgPool) {
    let f = fixture(&pool, &["a"]).await;
    let accounts = connect_all(&f.service, &f.scope, "fake").await;
    assert!(accounts[0].last_checked_at.is_none());

    let checked = f
        .service
        .check(&f.scope, accounts[0].id, AuditContext::default())
        .await
        .unwrap();

    assert_eq!(checked.account.status, AccountStatus::Active);
    assert!(checked.account.last_checked_at.is_some());
    assert_eq!(f.script.seen_remote_ids(), vec!["a".to_owned()]);
}

#[sqlx::test(migrations = "../data/migrations")]
async fn check_auth_failure_moves_grant_and_all_its_accounts_to_needs_reconnect(pool: PgPool) {
    let f = fixture(&pool, &["a", "b"]).await;
    let accounts = connect_all(&f.service, &f.scope, "fake").await;
    f.script.set_account_info(InfoScript::AuthFailed);

    let checked = f
        .service
        .check(&f.scope, accounts[0].id, AuditContext::default())
        .await
        .unwrap();

    assert_eq!(checked.account.status, AccountStatus::NeedsReconnect);
    let other = f.service.get(&f.scope, accounts[1].id).await.unwrap();
    assert_eq!(other.account.status, AccountStatus::NeedsReconnect);
    let grant: String = sqlx::query_scalar("SELECT status FROM account_grants")
        .fetch_one(&pool)
        .await
        .unwrap();
    assert_eq!(grant, GrantStatus::NeedsReconnect.as_str());
}

#[sqlx::test(migrations = "../data/migrations")]
async fn check_reported_needs_reconnect_moves_grant_to_needs_reconnect(pool: PgPool) {
    let f = fixture(&pool, &["a", "b"]).await;
    let accounts = connect_all(&f.service, &f.scope, "fake").await;
    // The platform answers, but reports the connection as no longer working.
    f.script.set_account_info(InfoScript::NeedsReconnect);

    let checked = f
        .service
        .check(&f.scope, accounts[0].id, AuditContext::default())
        .await
        .unwrap();

    assert_eq!(checked.account.status, AccountStatus::NeedsReconnect);
    assert!(checked.account.last_checked_at.is_none());
    let other = f.service.get(&f.scope, accounts[1].id).await.unwrap();
    assert_eq!(other.account.status, AccountStatus::NeedsReconnect);
    let grant: String = sqlx::query_scalar("SELECT status FROM account_grants")
        .fetch_one(&pool)
        .await
        .unwrap();
    assert_eq!(grant, GrantStatus::NeedsReconnect.as_str());
}

#[sqlx::test(migrations = "../data/migrations")]
async fn check_disconnected_refused(pool: PgPool) {
    let f = fixture(&pool, &["a"]).await;
    let accounts = connect_all(&f.service, &f.scope, "fake").await;
    f.service
        .disconnect(&f.scope, accounts[0].id, AuditContext::default())
        .await
        .unwrap();

    let result = f
        .service
        .check(&f.scope, accounts[0].id, AuditContext::default())
        .await;

    assert!(matches!(result, Err(AccountError::AccountDisconnected)));
}

#[sqlx::test(migrations = "../data/migrations")]
async fn check_owner_only(pool: PgPool) {
    let f = fixture(&pool, &["a"]).await;
    let accounts = connect_all(&f.service, &f.scope, "fake").await;
    let who = who(&pool, &f, &[]).await;

    for scope in [&who.view, &who.edit, &who.publish, &who.limited] {
        let result = f
            .service
            .check(scope, accounts[0].id, AuditContext::default())
            .await;
        assert!(matches!(
            result,
            Err(AccountError::Scope(ScopeError::OwnerOnly))
        ));
    }
    let stranger = f
        .service
        .check(&who.stranger, accounts[0].id, AuditContext::default())
        .await;
    assert!(matches!(stranger, Err(AccountError::NotFound)));
}

#[sqlx::test(migrations = "../data/migrations")]
async fn mark_needs_reconnect_writes_one_event_per_account(pool: PgPool) {
    let f = fixture(&pool, &["a", "b"]).await;
    let accounts = connect_all(&f.service, &f.scope, "fake").await;
    let grant = accounts[0].grant_id.unwrap();

    f.service
        .mark_needs_reconnect(&f.scope, grant, AuditContext::default())
        .await
        .unwrap();

    let events: i64 = sqlx::query_scalar(
        "SELECT count(*) FROM audit_events WHERE kind = 'account_needs_reconnect'",
    )
    .fetch_one(&pool)
    .await
    .unwrap();
    assert_eq!(events, 2);
    let missing = f
        .service
        .mark_needs_reconnect(
            &f.scope,
            postit_core::GrantId::from(Uuid::now_v7()),
            AuditContext::default(),
        )
        .await;
    assert!(matches!(missing, Err(AccountError::NotFound)));
}

async fn count(pool: &PgPool, sql: &'static str) -> i64 {
    sqlx::query_scalar(sql).fetch_one(pool).await.unwrap()
}

#[sqlx::test(migrations = "../data/migrations")]
async fn check_marks_only_the_unreachable_account(pool: PgPool) {
    let f = fixture(&pool, &["a", "b"]).await;
    let accounts = connect_all(&f.service, &f.scope, "fake").await;
    f.script.set_unreachable("a", true);

    let checked = f
        .service
        .check(&f.scope, accounts[0].id, AuditContext::default())
        .await
        .unwrap();

    assert_eq!(checked.account.status, AccountStatus::NeedsReconnect);
    let other = f.service.get(&f.scope, accounts[1].id).await.unwrap();
    assert_eq!(other.account.status, AccountStatus::Active);
    let grant: String = sqlx::query_scalar("SELECT status FROM account_grants")
        .fetch_one(&pool)
        .await
        .unwrap();
    assert_eq!(grant, GrantStatus::Active.as_str());
    let events = "SELECT count(*) FROM audit_events WHERE kind = 'account_needs_reconnect'";
    assert_eq!(count(&pool, events).await, 1);
    assert_eq!(count(&pool, "SELECT count(*) FROM notifications").await, 1);

    // A second check records nothing again.
    f.service
        .check(&f.scope, accounts[0].id, AuditContext::default())
        .await
        .unwrap();
    assert_eq!(count(&pool, events).await, 1);
    assert_eq!(count(&pool, "SELECT count(*) FROM notifications").await, 1);
}

#[sqlx::test(migrations = "../data/migrations")]
async fn check_recovers_an_unreachable_account(pool: PgPool) {
    let f = fixture(&pool, &["a", "b"]).await;
    let accounts = connect_all(&f.service, &f.scope, "fake").await;
    f.script.set_unreachable("a", true);
    f.service
        .check(&f.scope, accounts[0].id, AuditContext::default())
        .await
        .unwrap();

    f.script.set_unreachable("a", false);
    let checked = f
        .service
        .check(&f.scope, accounts[0].id, AuditContext::default())
        .await
        .unwrap();

    assert_eq!(checked.account.status, AccountStatus::Active);
    assert!(checked.account.last_checked_at.is_some());
}

#[sqlx::test(migrations = "../data/migrations")]
async fn check_leaves_a_failed_grant_alone(pool: PgPool) {
    let f = fixture(&pool, &["a", "b"]).await;
    let accounts = connect_all(&f.service, &f.scope, "fake").await;
    f.script.set_account_info(InfoScript::AuthFailed);
    f.service
        .check(&f.scope, accounts[0].id, AuditContext::default())
        .await
        .unwrap();

    // The platform answers well again, but the grant still needs a real reconnect.
    f.script.set_account_info(InfoScript::Ok);
    let checked = f
        .service
        .check(&f.scope, accounts[0].id, AuditContext::default())
        .await
        .unwrap();

    assert_eq!(checked.account.status, AccountStatus::NeedsReconnect);
}

#[sqlx::test(migrations = "../data/migrations")]
async fn check_refreshes_formats(pool: PgPool) {
    let f = fixture(&pool, &["a"]).await;
    let accounts = connect_all(&f.service, &f.scope, "fake").await;
    assert_eq!(accounts[0].formats, None);
    let refreshed = vec![text_format(1_200)];
    f.script.set_formats(Some(refreshed.clone()));

    let checked = f
        .service
        .check(&f.scope, accounts[0].id, AuditContext::default())
        .await
        .unwrap();

    assert_eq!(checked.account.formats, Some(refreshed));
}

#[sqlx::test(migrations = "../data/migrations")]
async fn check_clears_formats_to_null(pool: PgPool) {
    let f = fixture(&pool, &["a"]).await;
    f.script.set_formats(Some(vec![text_format(1_200)]));
    let accounts = connect_all(&f.service, &f.scope, "fake").await;
    assert!(accounts[0].formats.is_some());
    f.script.set_formats(None);

    let checked = f
        .service
        .check(&f.scope, accounts[0].id, AuditContext::default())
        .await
        .unwrap();

    assert_eq!(checked.account.formats, None);
    let stored: Option<serde_json::Value> =
        sqlx::query_scalar("SELECT formats FROM connected_accounts WHERE id = $1")
            .bind(accounts[0].id.as_uuid())
            .fetch_one(&pool)
            .await
            .unwrap();
    assert!(
        stored.is_none(),
        "stored formats should be NULL: {stored:?}"
    );
}

#[sqlx::test(migrations = "../data/migrations")]
async fn broken_formats_keep_the_old_value(pool: PgPool) {
    let f = fixture(&pool, &["a"]).await;
    let old = vec![text_format(1_200)];
    f.script.set_formats(Some(old.clone()));
    let accounts = connect_all(&f.service, &f.scope, "fake").await;
    f.script.set_formats(Some(broken_formats()));
    let (logs, _guard) = LogCapture::install();

    let checked = f
        .service
        .check(&f.scope, accounts[0].id, AuditContext::default())
        .await
        .unwrap();

    assert_eq!(checked.account.formats, Some(old.clone()));
    let stored: Option<serde_json::Value> =
        sqlx::query_scalar("SELECT formats FROM connected_accounts WHERE id = $1")
            .bind(accounts[0].id.as_uuid())
            .fetch_one(&pool)
            .await
            .unwrap();
    assert_eq!(
        serde_json::from_value::<Vec<postit_core::FormatSpec>>(stored.unwrap()).unwrap(),
        old
    );
    let text = logs.text();
    assert!(text.contains("WARN"), "expected a warning log: {text}");
    assert!(text.contains("keeping the stored ones"), "{text}");
}
