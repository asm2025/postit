#![allow(clippy::unwrap_used)]

use postit_data::DataError;
use postit_data::email_hash::check_startup;
use sqlx::PgPool;

const KEY_A: &str = "hash-key-0123456789abcdef0123456789";
const KEY_B: &str = "other-hash-key-0123456789abcdef0123";

async fn stored(pool: &PgPool) -> Vec<Vec<u8>> {
    sqlx::query_scalar("SELECT key_check FROM email_hash_state")
        .fetch_all(pool)
        .await
        .unwrap_or_else(|e| unreachable!("stored: {e}"))
}

#[sqlx::test]
async fn first_start_records_the_key(pool: PgPool) {
    check_startup(&pool, KEY_A.as_bytes())
        .await
        .unwrap_or_else(|e| unreachable!("first start: {e}"));
    let rows = stored(&pool).await;
    assert_eq!(rows.len(), 1);
    assert_eq!(rows[0].len(), 32);

    check_startup(&pool, KEY_A.as_bytes())
        .await
        .unwrap_or_else(|e| unreachable!("second start: {e}"));
    assert_eq!(stored(&pool).await, rows, "the row is unchanged");
}

#[sqlx::test]
async fn changed_key_is_refused(pool: PgPool) {
    check_startup(&pool, KEY_A.as_bytes())
        .await
        .unwrap_or_else(|e| unreachable!("first start: {e}"));
    let before = stored(&pool).await;

    let err = match check_startup(&pool, KEY_B.as_bytes()).await {
        Ok(()) => unreachable!("a changed key was accepted"),
        Err(err) => err,
    };
    assert!(matches!(err, DataError::EmailHashKeyChanged));
    let message = err.to_string();
    assert_eq!(
        message,
        "email.hash_key is not the key this database was created with; restore the original key"
    );
    assert!(!message.contains(KEY_A), "{message}");
    assert!(!message.contains(KEY_B), "{message}");
    assert_eq!(stored(&pool).await, before, "the row is unchanged");

    check_startup(&pool, KEY_A.as_bytes())
        .await
        .unwrap_or_else(|e| unreachable!("old key again: {e}"));
}

#[sqlx::test]
async fn two_servers_starting_together_agree(pool: PgPool) {
    let (a, b) = tokio::join!(
        check_startup(&pool, KEY_A.as_bytes()),
        check_startup(&pool, KEY_A.as_bytes())
    );
    assert!(a.is_ok(), "first server: {a:?}");
    assert!(b.is_ok(), "second server: {b:?}");

    sqlx::query("DELETE FROM email_hash_state")
        .execute(&pool)
        .await
        .unwrap();
    let (a, b) = tokio::join!(
        check_startup(&pool, KEY_A.as_bytes()),
        check_startup(&pool, KEY_B.as_bytes())
    );
    let passed = usize::from(a.is_ok()) + usize::from(b.is_ok());
    assert_eq!(passed, 1, "exactly one key may start: {a:?}, {b:?}");
}
