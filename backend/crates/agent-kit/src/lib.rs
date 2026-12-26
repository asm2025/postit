//! `postit-agent-kit`: the machinery every platform agent shares, so no agent repeats it.
//!
//! - [`http`] turns the opaque [`postit_core::HttpHandles`] an agent receives into the concrete
//!   clients from `postit-http`.
//! - [`error`] maps an [`postit_http::HttpError`] to the [`postit_core::AgentError`] the engine
//!   reacts to, including the rule that a failure after the request was sent may have changed the
//!   platform.
//!
//! Agent crates depend on `postit-core`, `postit-http`, and this crate. They never depend on
//! `postit-oauth` or `postit-media`: credentials and media reach an agent only through the traits
//! in its agent context.
//!
//! # Rate limits
//!
//! `postit-http` limits requests per host. An agent that needs a short-window limit of its own
//! (a platform allowing a few posts per minute) owns one [`postit_http::RateLimiters`], built in
//! its constructor, and shares it with its clients through an `Arc`. The agent context does not
//! change for this.
//!
//! The `testkit` feature adds [`testkit`]: fakes, test contexts, and a mock OAuth provider. The
//! `mock-oauth` feature alone adds [`mock_oauth`], that provider's rules without a server.
#![warn(missing_docs)]

pub mod declare;
pub mod error;
pub mod files;
pub mod http;
pub mod link_card;
#[cfg(feature = "mock-oauth")]
pub mod mock_oauth;
pub mod poll;
pub mod shrink;
#[cfg(feature = "testkit")]
pub mod testkit;
pub mod upload;

pub use declare::{
    DeclareError, media_format, message, schema, shrink_images, text_format, text_rules,
    text_rules_composed,
};
pub use error::{ErrorHook, Phase, classify};
pub use http::{public, standard, web_pages};
pub use link_card::{LinkCard, link_card};
pub use poll::{Poll, poll_until};
pub use postit_core::post_text;
pub use postit_core::{ClientAuth, OAuthProviderSpec, Pkce, RefreshPolicy};
pub use upload::{Chunk, upload_chunks};
