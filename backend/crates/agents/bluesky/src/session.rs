//! In-memory Bluesky sessions: the DID, the two tokens, and the real server they belong to.
//!
//! A session is keyed by the typed server, the account, and a SHA-256 of the app password, and
//! sits behind one lock per key so two calls for one account share one sign-in. Sessions are
//! never stored in the database or logged.

use std::collections::HashMap;
use std::fmt;
use std::sync::{Arc, Mutex, PoisonError};

use base64::Engine as _;
use base64::engine::general_purpose::URL_SAFE_NO_PAD;
use chrono::{DateTime, Utc};
use secrecy::{ExposeSecret, SecretString};
use sha2::{Digest as _, Sha256};
use tokio::sync::{Mutex as AsyncMutex, OwnedMutexGuard};
use url::Url;

/// One signed-in session.
#[derive(Clone)]
pub struct Session {
    /// The account's decentralized identifier.
    pub did: String,
    /// The access token, sent as the bearer of each call.
    pub access: SecretString,
    /// The refresh token, sent to refresh the session.
    pub refresh: SecretString,
    /// The server every later call goes to: the DID document's PDS, or the typed host.
    pub host: Url,
}

impl fmt::Debug for Session {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.debug_struct("Session")
            .field("did", &self.did)
            .field("access", &"[redacted]")
            .field("refresh", &"[redacted]")
            .field("host", &self.host)
            .finish()
    }
}

/// The key of one session: typed server, account, and a hash of the app password.
#[derive(Clone, PartialEq, Eq, Hash)]
pub(crate) struct SessionKey {
    server: String,
    account: String,
    password: [u8; 32],
}

impl SessionKey {
    pub(crate) fn new(server: &Url, account: &str, password: &SecretString) -> Self {
        let digest = Sha256::digest(password.expose_secret().as_bytes());
        let mut password_hash = [0_u8; 32];
        password_hash.copy_from_slice(&digest);
        Self {
            server: server.as_str().to_owned(),
            account: account.to_owned(),
            password: password_hash,
        }
    }
}

/// The async lock and current session of one key.
type Slot = Arc<AsyncMutex<Option<Session>>>;

/// The most sessions one cache keeps; older idle entries are evicted first.
const MAX_SLOTS: usize = 256;

#[derive(Default)]
struct Cache {
    /// Live slots and the tick at which each was last locked.
    slots: HashMap<SessionKey, (Slot, u64)>,
    /// Account aliases (such as the typed handle) pointing at the DID-keyed slot.
    aliases: HashMap<SessionKey, SessionKey>,
    tick: u64,
}

/// Sessions shared by every client of one agent, one async lock per key. A session is keyed by
/// the typed server, the account, and a hash of the app password; after first sign-in the key
/// is normalized to the account's DID and the handle aliases it, so discovery and later calls
/// share one session. Bounded: idle slots beyond [`MAX_SLOTS`] are evicted, and the next call
/// signs in again.
#[derive(Clone, Default)]
pub(crate) struct SessionCache {
    inner: Arc<Mutex<Cache>>,
}

impl SessionCache {
    /// Resolves an alias chain to its canonical key.
    fn resolve(cache: &Cache, mut key: SessionKey) -> SessionKey {
        while let Some(next) = cache.aliases.get(&key) {
            key = next.clone();
        }
        key
    }

    /// Locks the slot for `key`, creating it when it does not exist yet. The returned guard
    /// holds the account's session while the call runs, so a sign-in or refresh happens once.
    pub(crate) async fn lock(&self, key: SessionKey) -> OwnedMutexGuard<Option<Session>> {
        let slot = {
            let mut cache = self.inner.lock().unwrap_or_else(PoisonError::into_inner);
            let key = Self::resolve(&cache, key);
            cache.tick += 1;
            let tick = cache.tick;
            let slot = if let Some((slot, used)) = cache.slots.get_mut(&key) {
                *used = tick;
                Arc::clone(slot)
            } else {
                let slot = Arc::new(AsyncMutex::new(None));
                cache.slots.insert(key.clone(), (Arc::clone(&slot), tick));
                slot
            };
            if cache.slots.len() > MAX_SLOTS {
                let mut idle: Vec<(SessionKey, u64)> = cache
                    .slots
                    .iter()
                    .filter(|(candidate, (slot, _))| {
                        **candidate != key && Arc::strong_count(slot) == 1
                    })
                    .map(|(candidate, (_, used))| (candidate.clone(), *used))
                    .collect();
                idle.sort_by_key(|(_, used)| *used);
                let excess = cache.slots.len() - MAX_SLOTS;
                for (evicted, _) in idle.into_iter().take(excess) {
                    cache.slots.remove(&evicted);
                    cache.aliases.retain(|_, target| *target != evicted);
                }
            }
            slot
        };
        slot.lock_owned().await
    }

    /// After signing in under `key`, moves the slot to the DID-keyed canonical entry when the
    /// account was keyed by a handle, leaving the old key as an alias.
    pub(crate) fn canonicalize(&self, key: &SessionKey, did: &str) {
        if key.account == did {
            return;
        }
        let canonical = SessionKey {
            account: did.to_owned(),
            ..key.clone()
        };
        let mut cache = self.inner.lock().unwrap_or_else(PoisonError::into_inner);
        if cache.aliases.contains_key(key) {
            return;
        }
        if let Some((slot, used)) = cache.slots.remove(key) {
            match cache.slots.get_mut(&canonical) {
                Some((_, existing_used)) => *existing_used = (*existing_used).max(used),
                None => {
                    cache.slots.insert(canonical.clone(), (slot, used));
                }
            }
        }
        cache.aliases.insert(key.clone(), canonical);
    }
}

/// The `exp` claim of a JWT, when the token is a readable JWT with one.
fn jwt_expiry(token: &SecretString) -> Option<i64> {
    let payload = token.expose_secret().split('.').nth(1)?;
    let decoded = URL_SAFE_NO_PAD.decode(payload.trim_end_matches('=')).ok()?;
    let value: serde_json::Value = serde_json::from_slice(&decoded).ok()?;
    value.get("exp")?.as_i64()
}

/// Whether the session's access token has reached its `exp` claim. A token without a readable
/// claim is tried as it is; the server's 401 starts the refresh then.
pub(crate) fn access_expired(session: &Session, now: DateTime<Utc>) -> bool {
    jwt_expiry(&session.access).is_some_and(|exp| now.timestamp() >= exp)
}

#[cfg(test)]
#[allow(clippy::unwrap_used)]
mod tests {
    use chrono::TimeZone as _;

    use super::*;

    fn token(exp: i64) -> SecretString {
        let payload = URL_SAFE_NO_PAD.encode(serde_json::json!({"exp": exp}).to_string());
        SecretString::from(format!("header.{payload}.signature"))
    }

    fn session(access: SecretString, refresh: &str) -> Session {
        Session {
            did: "did:plc:test".to_owned(),
            access,
            refresh: SecretString::from(refresh.to_owned()),
            host: Url::parse("https://pds.example.com/").unwrap(),
        }
    }

    #[test]
    fn debug_hides_the_tokens() {
        let shown = format!("{:?}", session(token(1), "refresh-secret"));
        assert!(!shown.contains("refresh-secret"), "{shown}");
        assert!(!shown.contains("header."), "{shown}");
        assert!(shown.contains("[redacted]"), "{shown}");
    }

    #[test]
    fn expiry_reads_the_jwt_claim() {
        let now = Utc.with_ymd_and_hms(2026, 1, 1, 0, 0, 0).unwrap();
        let future = session(token(now.timestamp() + 60), "r");
        assert!(!access_expired(&future, now));
        let past = session(token(now.timestamp() - 1), "r");
        assert!(access_expired(&past, now));
        let opaque = session(SecretString::from("opaque-token"), "r");
        assert!(!access_expired(&opaque, now));
    }
}
