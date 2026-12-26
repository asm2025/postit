//! `postit-agent-bluesky`: the Bluesky agent (platform ID `bluesky`). It posts text, images,
//! carousels, video, and link cards to an account connected with an app password.
//!
//! The app password never reaches a log, error, or `Debug` output. Sign-in goes to the server
//! the user typed; every later call, refreshes included, goes to the PDS named by the session's
//! DID document through the outbound-policy `user_hosts` client. Of the postit crates, the agent
//! may depend on `postit-core`, `postit-http`, and `postit-agent-kit` only.

mod api;
mod client;
pub mod compose;
pub mod credentials;
pub mod descriptor;
pub mod facets;
pub mod session;
mod video;

use std::sync::Arc;
use std::time::Duration;

use async_trait::async_trait;
use postit_core::{
    Agent, AgentClient, AgentContext, AgentDescriptor, AgentError, Clock, CredentialCheckContext,
    CredentialFields, Discovered,
};
use url::Url;

use crate::api::Api;
use crate::session::SessionCache;

pub use client::BlueskyClient;
pub use compose::record_key;
pub use descriptor::BLUESKY;
pub use facets::{FacetKind, RawFacet, find_facets};
pub use session::Session;

/// The video service's address until [`BlueskyAgent::with_video_host`] overrides it in tests.
const VIDEO_HOST: &str = "https://video.bsky.app";

/// What the agent and its clients share.
#[derive(Clone)]
pub(crate) struct Shared {
    pub(crate) descriptor: AgentDescriptor,
    pub(crate) clock: Arc<dyn Clock>,
    pub(crate) sessions: SessionCache,
    /// Used by the video upload; overridden by [`BlueskyAgent::with_video_host`] in tests.
    pub(crate) video_host: Url,
    /// How long to wait between video job status polls; overridden in tests.
    pub(crate) video_poll_interval: Duration,
    /// How long to poll a video job before ending the attempt as retryable; overridden in
    /// tests.
    pub(crate) video_poll_timeout: Duration,
}

/// The Bluesky agent.
pub struct BlueskyAgent {
    shared: Arc<Shared>,
}

impl BlueskyAgent {
    /// The agent with `clock`, used for session expiry and rate-limit headers.
    #[must_use]
    pub fn new(clock: Arc<dyn Clock>) -> Self {
        Self {
            shared: Arc::new(Shared {
                descriptor: descriptor::descriptor(),
                clock,
                sessions: SessionCache::default(),
                video_host: Url::parse(VIDEO_HOST)
                    .unwrap_or_else(|e| unreachable!("the video host URL parses: {e}")),
                video_poll_interval: video::POLL_INTERVAL,
                video_poll_timeout: video::POLL_TIMEOUT,
            }),
        }
    }

    /// The same agent with `video_host` as the Bluesky video service, for tests.
    #[must_use]
    pub fn with_video_host(self, video_host: Url) -> Self {
        let mut shared = (*self.shared).clone();
        shared.video_host = video_host;
        Self {
            shared: Arc::new(shared),
        }
    }

    /// The same agent with a shorter video job poll interval and timeout, for tests.
    #[must_use]
    pub fn with_video_poll_timing(self, interval: Duration, timeout: Duration) -> Self {
        let mut shared = (*self.shared).clone();
        shared.video_poll_interval = interval;
        shared.video_poll_timeout = timeout;
        Self {
            shared: Arc::new(shared),
        }
    }
}

/// A message keyed `bluesky.<key>`.
pub(crate) fn message(key: &str, en: &'static str) -> postit_core::Message {
    postit_agent_kit::message(&descriptor::platform_id(), key, en)
}

/// The permanent refusal for a post Bluesky will not accept.
pub(crate) fn refused_post() -> AgentError {
    AgentError::Validation(vec![postit_core::Violation::agent_rule(message(
        "refused_post",
        "Bluesky refused this post.",
    ))])
}

/// Maps another 4xx to the fixed refusal, leaving authentication, account state, and rate
/// limiting as they are.
pub(crate) fn refusal_or(err: AgentError) -> AgentError {
    match err {
        AgentError::Remote {
            status: Some(400..=499),
            ..
        } => refused_post(),
        other => other,
    }
}

fn connect_error(api_error: AgentError) -> AgentError {
    if api::sign_in_refused(&api_error) {
        return credentials::invalid_with_reason(
            "app_password",
            message(
                "app_password_rejected",
                "Bluesky did not accept this app password.",
            ),
        );
    }
    if api::server_unreachable(&api_error) {
        return credentials::invalid_with_reason(
            "server",
            message(
                "server_unreachable",
                "postit could not reach this server. Check the server name and try again.",
            ),
        );
    }
    api_error
}

#[async_trait]
impl Agent for BlueskyAgent {
    fn descriptor(&self) -> &AgentDescriptor {
        &self.shared.descriptor
    }

    fn create_client(&self, ctx: AgentContext) -> Result<Box<dyn AgentClient>, AgentError> {
        Ok(Box::new(BlueskyClient {
            shared: Arc::clone(&self.shared),
            ctx,
        }))
    }

    /// Signs in to the typed server, then reads the account's profile at the server its DID
    /// document names. Nothing is posted.
    async fn verify_credentials(
        &self,
        ctx: &CredentialCheckContext,
        fields: &CredentialFields,
    ) -> Result<Discovered, AgentError> {
        let parsed = credentials::parse(fields)?;
        let user_hosts = postit_agent_kit::public(&ctx.http)?;
        let api = Api::new(user_hosts, Arc::clone(&self.shared.clock));
        let session = api
            .create_session(&parsed.server, &parsed.handle, &parsed.app_password)
            .await
            .map_err(connect_error)?;
        let profile = match api.get_profile(&session).await {
            Ok(profile) => Some(profile),
            Err(err) if api::profile_missing(&err) => None,
            Err(err) => return Err(err),
        };
        let account = client::discovered_account(&session.did, &parsed.handle, profile.as_ref());
        Ok(Discovered {
            accounts: vec![account],
        })
    }
}
