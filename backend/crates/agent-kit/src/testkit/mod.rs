//! Fakes, test contexts, and a mock OAuth provider for agent crates' tests. Gated behind the
//! `testkit` feature so none of it reaches a production build.
//!
//! - [`fakes`]: in-memory media, credential, and link implementations of the `postit-core`
//!   traits an agent context carries.
//! - [`context`]: [`TestContext`] builds the three agent contexts over those fakes and real
//!   `postit-http` clients.
//! - [`oauth_provider`]: [`MockOAuthProvider`] is a scriptable OAuth server on loopback, a wiremock wrapper over
//!   [`crate::mock_oauth::MockOAuthCore`].
//! - [`conformance`]: [`conformance::run_conformance`], the suite every agent passes.
//! - [`responders`]: wiremock response templates for the failure shapes agents classify.
//! - [`planted`]: agent errors carrying a planted marker, for redaction tests.
#![allow(clippy::unwrap_used, clippy::expect_used, clippy::missing_panics_doc)]

pub mod conformance;
pub mod context;
pub mod fakes;
pub mod oauth_provider;
pub mod planted;
pub mod responders;

pub use context::TestContext;
pub use fakes::{
    FakeLinkSigner, FakeLinkSignerSource, FakeShrinker, MemoryCredentialStore, MemoryMediaHost,
    MemoryMediaStore,
};
pub use oauth_provider::{MockOAuthProvider, OAuthFailure};
pub use planted::{PLANTED, planted_errors};
