//! `postit-oauth`: connecting accounts to platforms, and listing, checking, and disconnecting
//! them. It knows no platform: everything comes from the agent contract in `postit-core`.
#![warn(missing_docs)]

pub mod catalog;
mod connect;
mod disconnect;
// The token client is crate-private; the testkit build exposes it to the engine tests.
#[cfg(feature = "testkit")]
pub mod engine;
#[cfg(not(feature = "testkit"))]
mod engine;
mod error;
mod events;
mod flow;
mod import;
pub mod jobs;
mod manage;
mod refresh;
mod return_to;
mod revoke;
mod service;
mod store;
#[cfg(feature = "testkit")]
pub mod testkit;

pub use catalog::{Availability, PlatformCatalog, PlatformConfigs, QUOTA_KEY, ResolvedPlatform};
pub use connect::{AccountChange, Confirmed, ConnectId, CredentialCheck};
pub use disconnect::{DisconnectHook, DisconnectOutcome, NativeCleanup};
// The one function that builds an OAuth callback URL, and the join it and the development provider share.
pub use engine::{join_under, redirect_uri};
pub use error::AccountError;
pub use flow::{CallbackCode, CallbackParams, OAuthStart, PendingSummary, PendingView};
pub use import::{ImportRow, ImportStatus};
pub use jobs::AccountImportJob;
pub use manage::{AccountView, AdminPlatformView, ConnectKind};
pub use refresh::REFRESH_WINDOW;
pub use return_to::ReturnToAllowlist;
pub use revoke::OAuthDeletionStep;
pub use service::{AccountService, AccountServiceDeps, BoundClient, CALLBACK_DEADLINE};
pub use store::PgCredentialStore;
