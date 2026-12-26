//! `postit-agent-mastodon`: the Mastodon agent (platform ID `mastodon`). It posts text, images,
//! carousels, and video to an account connected with a server address and an access token.
//!
//! Each server sets its own limits, so the account's formats are built from its
//! `/api/v2/instance` answer. The access token never reaches a log, span, error, or `Debug`
//! output. Every call goes to the server the user typed through the outbound-policy
//! `user_hosts` client. Of the postit crates, the agent may depend on `postit-core`,
//! `postit-http`, and `postit-agent-kit` only.

mod api;
mod client;
mod compose;
pub mod credentials;
pub mod descriptor;
pub mod instance;
mod lookup;

use std::sync::Arc;
use std::time::Duration;

use async_trait::async_trait;
use postit_agent_kit::public;
use postit_core::{
    Agent, AgentClient, AgentContext, AgentDescriptor, AgentError, Clock, CredentialCheckContext,
    CredentialFields, Discovered, Message, Violation,
};

pub use client::MastodonClient;
pub use descriptor::MASTODON;
pub use instance::{Instance, formats_from};

use crate::api::Api;

/// How long between polls while Mastodon processes an upload.
pub(crate) const POLL_INTERVAL: Duration = Duration::from_secs(2);
/// How long the status post request may wait for its answer.
pub(crate) const POST_TIMEOUT: Duration = Duration::from_mins(2);
/// How long a media upload may take.
pub(crate) const UPLOAD_TIMEOUT: Duration = Duration::from_mins(10);
/// How long Mastodon may process an upload before the attempt ends as retryable.
pub(crate) const MEDIA_POLL_TIMEOUT: Duration = Duration::from_mins(10);
/// How long an unknown outcome waits before absence is certain.
pub(crate) const UNKNOWN_WAIT_MINUTES: i64 = 10;

/// What the agent and its clients share.
#[derive(Clone)]
pub(crate) struct Shared {
    pub(crate) descriptor: AgentDescriptor,
    pub(crate) clock: Arc<dyn Clock>,
    pub(crate) poll_interval: Duration,
    pub(crate) post_timeout: Duration,
    pub(crate) upload_timeout: Duration,
    pub(crate) media_poll_timeout: Duration,
}

/// The Mastodon agent.
pub struct MastodonAgent {
    shared: Arc<Shared>,
}

fn with_shared(agent: &MastodonAgent, update: impl FnOnce(&mut Shared)) -> MastodonAgent {
    let mut shared = (*agent.shared).clone();
    update(&mut shared);
    MastodonAgent {
        shared: Arc::new(shared),
    }
}

impl MastodonAgent {
    /// The agent with `clock`, used for rate-limit reset dates.
    #[must_use]
    pub fn new(clock: Arc<dyn Clock>) -> Self {
        Self {
            shared: Arc::new(Shared {
                descriptor: descriptor::descriptor(),
                clock,
                poll_interval: POLL_INTERVAL,
                post_timeout: POST_TIMEOUT,
                upload_timeout: UPLOAD_TIMEOUT,
                media_poll_timeout: MEDIA_POLL_TIMEOUT,
            }),
        }
    }

    /// How long between polls while Mastodon processes an upload.
    #[must_use]
    pub fn with_poll_interval(self, interval: Duration) -> Self {
        with_shared(&self, |shared| shared.poll_interval = interval)
    }

    /// How long the status post request may wait for its answer.
    #[must_use]
    pub fn with_post_timeout(self, timeout: Duration) -> Self {
        with_shared(&self, |shared| shared.post_timeout = timeout)
    }

    /// How long a media upload may take.
    #[must_use]
    pub fn with_upload_timeout(self, timeout: Duration) -> Self {
        with_shared(&self, |shared| shared.upload_timeout = timeout)
    }

    /// How long Mastodon may process an upload before the attempt ends as retryable.
    #[must_use]
    pub fn with_media_poll_timeout(self, timeout: Duration) -> Self {
        with_shared(&self, |shared| shared.media_poll_timeout = timeout)
    }
}

/// A message keyed `mastodon.<key>`.
pub(crate) fn message(key: &str, en: &'static str) -> Message {
    postit_agent_kit::message(&descriptor::platform_id(), key, en)
}

/// The message for a token that lacks a scope the agent needs.
pub(crate) fn scope_missing_message() -> Message {
    message(
        "scope_missing",
        "This token lacks a permission. Create it again with read:accounts, read:statuses, write:statuses, and write:media.",
    )
}

/// The publishing-side refusal for a missing scope: the post waits for a new token.
pub(crate) fn missing_scope_error() -> AgentError {
    AgentError::Authentication {
        message: "the Mastodon token lacks a required scope".to_owned(),
        reason: Some(scope_missing_message()),
    }
}

/// The message for a `403` that is not a missing scope.
pub(crate) fn account_cannot_post_message() -> Message {
    message(
        "account_cannot_post",
        "This Mastodon server does not let the account post.",
    )
}

/// The message for a server that redirected a call.
pub(crate) fn server_moved_message() -> Message {
    message(
        "server_moved",
        "this server has moved; connect the account again with its new address",
    )
}

/// The permanent refusal for a redirect: the server moved.
pub(crate) fn server_moved_error() -> AgentError {
    AgentError::Validation(vec![Violation::agent_rule(server_moved_message())])
}

/// The permanent refusal for a `422` from the server.
pub(crate) fn refused_post_error() -> AgentError {
    AgentError::Validation(vec![Violation::agent_rule(message(
        "post_refused",
        "The server refused this post. Check the account in postit to read the server's current limits, then try again.",
    ))])
}

/// The message for a server older than Mastodon 4.0, or one without the v2 instance API.
pub(crate) fn old_server_message() -> Message {
    message("old_server", "postit needs Mastodon 4.0 or later.")
}

fn old_server_error() -> AgentError {
    credentials::invalid_with_reason("server", old_server_message())
}

/// Turns an instance call's "not a Mastodon 4 server" answer into the server field's
/// explanation.
pub(crate) fn instance_error(error: AgentError) -> AgentError {
    if api::instance_unsupported(&error) {
        old_server_error()
    } else {
        error
    }
}

/// Refuses an instance answer older than Mastodon 4.0.
pub(crate) fn require_supported_instance(instance: &Instance) -> Result<(), AgentError> {
    if instance.supports_v4() {
        Ok(())
    } else {
        Err(old_server_error())
    }
}

/// Maps a connect-time failure to the connect form's field and message.
fn connect_error(error: AgentError) -> AgentError {
    let moved = error
        .reason()
        .is_some_and(|message| message.key == "mastodon.server_moved");
    let address_rejected = error
        .reason()
        .is_some_and(|message| message.key == "agent_kit.address_rejected");
    match error {
        AgentError::Authentication { reason, .. } => AgentError::InvalidCredentials {
            field: Some("access_token".to_owned()),
            reason,
        },
        AgentError::Validation(_) if moved => {
            credentials::invalid_with_reason("server", server_moved_message())
        }
        AgentError::Validation(_) if address_rejected => credentials::invalid_with_reason(
            "server",
            message(
                "server_unreachable",
                "postit could not reach this server. Check the server name and try again.",
            ),
        ),
        other => other,
    }
}

#[async_trait]
impl Agent for MastodonAgent {
    fn descriptor(&self) -> &AgentDescriptor {
        &self.shared.descriptor
    }

    fn create_client(&self, ctx: AgentContext) -> Result<Box<dyn AgentClient>, AgentError> {
        Ok(Box::new(MastodonClient {
            shared: Arc::clone(&self.shared),
            ctx,
        }))
    }

    /// Reads the instance and the account, then proves each of the four scopes. Nothing is
    /// posted or uploaded: the two write proofs send empty requests the server refuses.
    async fn verify_credentials(
        &self,
        ctx: &CredentialCheckContext,
        fields: &CredentialFields,
    ) -> Result<Discovered, AgentError> {
        let parsed = credentials::parse(fields)?;
        let user_hosts = public(&ctx.http)?;
        let api = Api::new(user_hosts, Arc::clone(&ctx.clock));
        let instance = api
            .instance(&parsed.server)
            .await
            .map_err(|err| connect_error(instance_error(err)))?;
        require_supported_instance(&instance)?;
        let account = api
            .verify_account(&parsed.server, &parsed.access_token)
            .await
            .map_err(connect_error)?;
        api.list_own_statuses(&parsed.server, &parsed.access_token, &account.id)
            .await
            .map_err(connect_error)?;
        api.probe_status_write(&parsed.server, &parsed.access_token)
            .await
            .map_err(connect_error)?;
        api.probe_media_write(&parsed.server, &parsed.access_token)
            .await
            .map_err(connect_error)?;
        let domain = client::instance_domain(&instance, &parsed.server);
        Ok(Discovered {
            accounts: vec![client::discovered_account(&instance, &account, &domain)],
        })
    }
}
