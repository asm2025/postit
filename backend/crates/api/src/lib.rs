//! `postit-api`: the HTTP surface. Thin handlers over `postit-identity` services and the
//! `postit-data` admin repositories; see plan 02 `postit-api`.
#![warn(missing_docs)]

pub mod client_ip;
pub mod dto;
pub mod dto_accounts;
pub mod dto_admin;
#[cfg(feature = "ai")]
pub mod dto_ai;
pub mod dto_contacts;
pub mod dto_delegations;
pub mod dto_jobs;
pub mod dto_media;
pub mod dto_notifications;
pub mod dto_organize;
pub mod dto_posts;
pub mod dto_publishing;
pub mod dto_push;
pub mod dto_workspace;
pub mod email_links;
pub mod error;
pub mod extract;
pub mod idempotency;
pub mod internal;
pub mod json;
pub mod legal;
pub mod limit;
pub mod middleware;
pub mod openapi;
pub mod pagination;
pub mod preconditions;
pub mod responses;
pub mod router;
pub mod routes;
pub mod settings;
pub mod state;
#[cfg(feature = "testkit")]
pub mod testkit;
pub mod zitadel_signature;

pub use internal::{IdentityMailState, internal_router};
pub use legal::{LegalLoadError, LegalPages};
pub use router::{api_router, probe_router};
pub use settings::ApiSettings;
pub use state::{AppState, Limits, Readiness};
