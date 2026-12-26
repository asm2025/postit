#![allow(clippy::unwrap_used, clippy::panic)]

mod common;

use common::{SECRET, mock_agent, platform, platforms};
use postit_agent_mock::VerifyScript;
use postit_core::{AgentError, Capability, DiscoveredAccount, Message, Violation, ViolationCode};
use postit_data::OwnerScope;
use postit_data::audit::AuditContext;
use postit_data::testkit::seed_user;
use postit_http::testkit::leak::{LogCapture, assert_no_leak};
use postit_oauth::AccountImportJob;
use postit_oauth::testkit::{account_service, test_accounts_settings};
use serde_json::{Map, Value, json};
use sqlx::PgPool;

const PLANTED: &str = "PLANTED-7f3a";

/// Every agent error with `PLANTED` in each field that can hold the platform's words.
fn planted_errors() -> Vec<AgentError> {
    let reason = Some(Message::new_static("fake.reason", "A fixed reason."));
    vec![
        AgentError::Authentication {
            message: PLANTED.to_owned(),
            reason: None,
        },
        AgentError::Authentication {
            message: PLANTED.to_owned(),
            reason,
        },
        AgentError::AccountUnreachable {
            message: PLANTED.to_owned(),
            reason: None,
        },
        AgentError::AccountUnreachable {
            message: PLANTED.to_owned(),
            reason: Some(Message::new_static("fake.reason", "A fixed reason.")),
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
            reason: Some(Message::new_static("fake.reason", "A fixed reason.")),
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

fn values() -> Map<String, Value> {
    let Value::Object(map) = json!({"account_name": "test-account", "token": SECRET}) else {
        unreachable!()
    };
    map
}

/// The secret must not appear in logs, returned values, or the audit trail, on the success
/// path or on any failure path.
#[sqlx::test(migrations = "../data/migrations")]
async fn secrets_never_leak(pool: PgPool) {
    let (logs, _guard) = LogCapture::install();
    platforms(&pool, &["fake"]).await;
    let (agent, script) = mock_agent("fake");
    script.set_verify(VerifyScript::Accounts(vec![DiscoveredAccount {
        remote_id: "a".to_owned(),
        display_name: "A".to_owned(),
        handle: None,
        avatar_url: None,
        formats: None,
    }]));
    let service = account_service(pool.clone(), vec![agent], test_accounts_settings());
    let owner = seed_user(&pool, "active").await;
    let scope = OwnerScope::own(owner);

    let check = service
        .start_credentials(&scope, &platform("fake"), values())
        .await
        .unwrap();
    let (connect_id, _, _) = check.pending.as_ref().unwrap();
    let connect_text = connect_id.as_str().to_owned();
    let confirmed = service
        .confirm(&scope, &connect_text, None, AuditContext::default())
        .await
        .unwrap();

    script.set_verify(VerifyScript::Invalid(Some("token".to_owned())));
    let refused = service
        .start_credentials(&scope, &platform("fake"), values())
        .await
        .unwrap_err();
    script.set_verify(VerifyScript::Fail);
    let failed = service
        .start_credentials(&scope, &platform("fake"), values())
        .await
        .unwrap_err();

    let audit: Vec<Value> = sqlx::query_scalar("SELECT details FROM audit_events")
        .fetch_all(&pool)
        .await
        .unwrap();
    let logs = logs.text();
    assert_no_leak(
        &[SECRET],
        &[
            ("logs", &logs),
            ("check", &format!("{check:?}")),
            ("confirmed", &format!("{confirmed:?}")),
            ("refused", &format!("{refused} {refused:?}")),
            ("failed", &format!("{failed} {failed:?}")),
            ("audit", &format!("{audit:?}")),
        ],
    );
    // The connect ID is a secret too: it is shown once and never logged or audited.
    assert_no_leak(
        &[connect_text.as_str()],
        &[
            ("logs", &logs),
            ("confirmed", &format!("{confirmed:?}")),
            ("audit", &format!("{audit:?}")),
        ],
    );
    assert!(!format!("{:?}", check.pending.as_ref().unwrap().0).contains(&connect_text));
}

/// Platform text in any field of any agent error never reaches a connect or account answer;
/// only the agent's own fixed reason may.
#[sqlx::test(migrations = "../data/migrations")]
async fn platform_text_reaches_nobody(pool: PgPool) {
    platforms(&pool, &["fake"]).await;
    let (agent, script) = mock_agent("fake");
    let service = account_service(pool.clone(), vec![agent], test_accounts_settings());
    let owner = seed_user(&pool, "active").await;
    let scope = OwnerScope::own(owner);

    for error in planted_errors() {
        let mapped = postit_oauth::AccountError::from_agent(error.clone());
        let shown = format!("{mapped} {mapped:?}");
        assert!(!shown.contains(PLANTED), "{error:?} -> {shown}");

        script.set_verify(VerifyScript::Error(error));
        let answer = service
            .start_credentials(&scope, &platform("fake"), values())
            .await;
        let shown = format!("{answer:?}");
        assert!(!shown.contains(PLANTED), "connect answer: {shown}");
    }
}

/// A secret pasted into a column that does not look secret (`display_name`) must not reach the
/// report, the logs, or the audit trail.
#[sqlx::test(migrations = "../data/migrations")]
async fn import_report_never_contains_secret(pool: PgPool) {
    let (logs, _guard) = LogCapture::install();
    platforms(&pool, &["fake"]).await;
    let (agent, script) = mock_agent("fake");
    script.set_verify(VerifyScript::Accounts(vec![DiscoveredAccount {
        remote_id: "a".to_owned(),
        display_name: "A".to_owned(),
        handle: None,
        avatar_url: None,
        formats: None,
    }]));
    let service = account_service(pool.clone(), vec![agent], test_accounts_settings());
    let owner = seed_user(&pool, "active").await;
    let scope = OwnerScope::own(owner);
    let csv = format!("account_name,token,display_name\na,{SECRET},{SECRET}\na,,{SECRET}\n");

    let started = service
        .start_import(
            &scope,
            &platform("fake"),
            csv.as_bytes(),
            true,
            AuditContext::default(),
        )
        .await
        .unwrap();
    // Staged, the cells are sealed: the bytes at rest hold no secret.
    let staged: Vec<Vec<u8>> = sqlx::query_scalar("SELECT data FROM account_import_rows")
        .fetch_all(&pool)
        .await
        .unwrap();
    assert_eq!(staged.len(), 2);
    let staged_text: Vec<String> = staged
        .iter()
        .map(|bytes| String::from_utf8_lossy(bytes).into_owned())
        .collect();
    service
        .run_import(AccountImportJob {
            import: started.id.as_uuid(),
            owner: owner.as_uuid(),
        })
        .await
        .unwrap();
    let report = service.get_import(&scope, started.id).await.unwrap();

    let audit: Vec<Value> = sqlx::query_scalar("SELECT details FROM audit_events")
        .fetch_all(&pool)
        .await
        .unwrap();
    let payloads: Vec<Value> = sqlx::query_scalar("SELECT payload FROM jobs")
        .fetch_all(&pool)
        .await
        .unwrap();
    let names: Vec<String> = sqlx::query_scalar("SELECT display_name FROM connected_accounts")
        .fetch_all(&pool)
        .await
        .unwrap();
    assert_eq!(report.report.as_array().map(Vec::len), Some(2));
    assert_no_leak(
        &[SECRET],
        &[
            ("started", &format!("{started:?}")),
            ("report", &report.report.to_string()),
            ("report debug", &format!("{report:?}")),
            ("logs", &logs.text()),
            ("audit", &format!("{audit:?}")),
            ("ledger payload", &format!("{payloads:?}")),
            ("staged bytes", &staged_text.join(" ")),
        ],
    );
    // The secret in `display_name` is the user's own name for the account; it is stored there
    // (the user typed it), but nowhere else.
    assert_eq!(names, vec![SECRET.to_owned()]);
}
