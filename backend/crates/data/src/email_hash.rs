//! The one place an email address becomes a hash.
//!
//! Contacts and suppressions both store `email_hash`, so a suppression matches a contact, and
//! survives the contact being deleted, without keeping the address.

use hmac::{Hmac, Mac};
use sha2::Sha256;
use sqlx::PgPool;

use crate::advisory_lock::{EMAIL_HASH_STATE_LOCK_KEY, xact_lock};
use crate::error::DataError;

/// Fixed text whose HMAC-SHA256 under `email.hash_key` is stored in `email_hash_state` at first
/// start. It has no `@`, so address parsing (`postit_contacts::parse_address`) refuses it and
/// the check value can never equal the hash of any accepted address.
pub const KEY_CHECK_LABEL: &str = "postit-email-hash-check-v1";

/// The address as it is compared and hashed: trimmed and lowercased.
///
/// Lowercasing covers every script, because `contacts.email` is `citext`: if only ASCII were
/// folded, two spellings the table treats as one address would hash apart, and an opt-out on one
/// would not match the other. Rust's Unicode tables do the folding, not a database locale.
#[must_use]
pub fn normalize_email(raw: &str) -> String {
    raw.trim().to_lowercase()
}

/// `HMAC-SHA256(key, normalize_email(raw))`.
#[must_use]
pub fn email_hash(key: &[u8], raw: &str) -> [u8; 32] {
    // HMAC accepts keys of any length; `new_from_slice` only fails for fixed-size MACs.
    let Ok(mut mac) = <Hmac<Sha256> as Mac>::new_from_slice(key) else {
        unreachable!("HMAC-SHA256 accepts keys of any length")
    };
    mac.update(normalize_email(raw).as_bytes());
    mac.finalize().into_bytes().into()
}

fn key_check(key: &[u8]) -> [u8; 32] {
    // HMAC accepts keys of any length; `new_from_slice` only fails for fixed-size MACs.
    let Ok(mut mac) = <Hmac<Sha256> as Mac>::new_from_slice(key) else {
        unreachable!("HMAC-SHA256 accepts keys of any length")
    };
    mac.update(KEY_CHECK_LABEL.as_bytes());
    mac.finalize().into_bytes().into()
}

/// Refuses to start when `email.hash_key` differs from the key this database was created with.
/// On the first start it records the check value; every later start compares it under an
/// advisory lock, so two servers starting together agree.
///
/// # Errors
///
/// [`DataError::EmailHashKeyChanged`] when the key changed, or [`DataError::Sql`] on a database
/// failure.
pub async fn check_startup(pool: &PgPool, key: &[u8]) -> Result<(), DataError> {
    let check = key_check(key);
    let mut tx = pool.begin().await?;
    xact_lock(&mut tx, EMAIL_HASH_STATE_LOCK_KEY).await?;
    let stored: Option<Vec<u8>> =
        sqlx::query_scalar("SELECT key_check FROM email_hash_state WHERE id = TRUE")
            .fetch_optional(&mut *tx)
            .await?;
    match stored {
        Some(stored) if stored.as_slice() != check => {
            return Err(DataError::EmailHashKeyChanged);
        }
        Some(_) => {}
        None => {
            sqlx::query("INSERT INTO email_hash_state (id, key_check) VALUES (TRUE, $1)")
                .bind(check.as_slice())
                .execute(&mut *tx)
                .await?;
        }
    }
    tx.commit().await?;
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::{email_hash, normalize_email};

    #[test]
    fn normalize_trims_and_lowercases() {
        assert_eq!(normalize_email(" Bob@Example.COM "), "bob@example.com");
        assert_eq!(normalize_email("\tbob@example.com\n"), "bob@example.com");
    }

    #[test]
    fn normalize_folds_every_script() {
        assert_eq!(normalize_email("JOSÉ@Example.com"), "josé@example.com");
    }

    #[test]
    fn hash_ignores_case_and_whitespace_but_not_the_key() {
        let key = b"suppression-key";
        assert_eq!(
            email_hash(key, " Bob@Example.COM "),
            email_hash(key, "bob@example.com")
        );
        assert_ne!(
            email_hash(key, "bob@example.com"),
            email_hash(b"another-key", "bob@example.com")
        );
        assert_ne!(
            email_hash(key, "bob@example.com"),
            email_hash(key, "rob@example.com")
        );
    }
}
