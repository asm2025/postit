//! Shared wiremock setup for crates that stub HTTP APIs in tests (plan 03 platform plugins,
//! `postit-oauth`, and this crate's own tests). Gated behind the `testkit` feature so
//! `wiremock` never reaches a non-test build.

use std::io;
use std::net::SocketAddr;
use std::sync::Arc;

use chrono::{DateTime, Utc};

use wiremock::MockServer;

use crate::client::PublicClient;
use crate::error::HttpError;
use crate::policy::{AddressPolicy, Lookup, resolve_checked_with};
use crate::retry::{Jitter, Now};

pub mod leak;

/// Starts a fresh wiremock server for one test. A thin wrapper today; it exists so every
/// caller starts a server the same way and picks up any shared defaults added later
/// (request logging, default responders) in one place.
pub async fn test_server() -> MockServer {
    MockServer::start().await
}

/// A public client whose `resolved` host names connect to fixed addresses without passing
/// through the address policy. Test-only: it lets a redirect or embedded-URL test serve its
/// first page from a local wiremock server under a name the policy treats as public, while
/// embedded private addresses still go through the policy.
///
/// # Errors
///
/// Returns [`HttpError::Permanent`] when an extra CA file can't be read or parsed, or when
/// the underlying `reqwest` client fails to build.
pub fn build_test_public_client(
    settings: &postit_config::HttpSettings,
    policy: AddressPolicy,
    resolved: &[(&str, SocketAddr)],
) -> Result<PublicClient, HttpError> {
    crate::client::build_public_client_resolving(settings, policy, resolved)
}

/// A stub resolver that answers every lookup with fixed addresses, for testing the address
/// policy's resolve-and-filter logic without DNS.
#[derive(Clone, Debug)]
pub struct StubLookup {
    addrs: Vec<SocketAddr>,
}

impl StubLookup {
    /// A stub that answers every lookup with `addrs`.
    #[must_use]
    pub fn new(addrs: Vec<SocketAddr>) -> Self {
        Self { addrs }
    }

    /// [`crate::resolve_checked`], resolving through this stub instead of the system.
    ///
    /// # Errors
    ///
    /// Returns [`HttpError::AddressRejected`] when no allowed address remains.
    pub async fn resolve_checked(
        &self,
        host: &str,
        port: u16,
        policy: AddressPolicy,
    ) -> Result<Vec<SocketAddr>, HttpError> {
        resolve_checked_with(self, host, port, policy).await
    }
}

#[async_trait::async_trait]
impl Lookup for StubLookup {
    async fn lookup(&self, _host: &str, _port: u16) -> io::Result<Vec<SocketAddr>> {
        Ok(self.addrs.clone())
    }
}

/// A jitter source with the fixed seed `0x5eed`, so retry delays reproduce across runs.
#[must_use]
pub fn seeded_jitter() -> Jitter {
    Jitter::seeded(0x5eed)
}

/// A "now" that always returns `at`, for date-based reset headers in tests.
#[must_use]
pub fn fixed_now(at: DateTime<Utc>) -> Now {
    Arc::new(move || at)
}
