//! `postit-agent-mock`: an in-memory reference agent with scriptable results, and the template
//! for writing a new agent.
//!
//! Development and CI builds register it (`postit-server` feature `mock-agent`, never in
//! production), so the publishing engine, the REST surface, and the clients have a platform to
//! run against before any real agent exists. Its state is per process and lost on restart.
//!
//! # Three agents from one crate
//!
//! - [`MockAgent::broadcast`] (`mock`): posts to an audience, connected with pasted
//!   credentials.
//! - [`MockAgent::direct`] (`mock_direct`): sends to individual recipients, same credentials.
//! - [`MockAgent::oauth`] (`mock_oauth`): `mock` connected through an OAuth provider. A running
//!   development server registers it against the provider it serves itself (`postit-server`'s
//!   `dev_oauth`); tests point it at the agent kit's `MockOAuthProvider`.
//!
//! # OAuth hooks
//!
//! `mock_oauth` scripts the optional OAuth hooks through [`MockScript`]. An OAuth agent should
//! return `remote_user_id` from `after_exchange`: a grant with no `remote_user_id` cannot be
//! matched to a later `deauthorize` event. The mock reports `mock-user` unless told otherwise
//! with [`MockScript::set_exchange`]. Its `deauthorize` event carries `{"user_id": ...}` signed
//! with the configured `client_secret` in the `X-Mock-Signature` header.
//!
//! # Scripting without code
//!
//! - **Token** (trimmed, ASCII-lowercased): `invalid` fails verification on the `token` field,
//!   `rate_limited` is rate limited for 30 seconds, `expired` connects but later calls need a
//!   reconnect, and anything else works.
//! - **`account_name`**: comma-separated names, each one account `mock-account-{name}`.
//! - **Post option `outcome`**: `published` (default), `processing`, `retryable_failure`,
//!   `permanent_failure`, `outcome_unknown_landed`, `outcome_unknown_lost`, `needs_reconnect`,
//!   `account_unreachable`, `rate_limited`, or `quota_exhausted`. **`comments`** seeds that many comments on the post.
//!
//! In Rust tests, [`MockAgent::script`] returns a [`MockScript`] whose overrides win over the
//! token and the options, and which counts calls.
//!
//! # Writing a new agent from this template
//!
//! A new platform is one crate under `backend/crates/agents/<platform>/` depending on
//! `postit-core`, `postit-http`, and `postit-agent-kit` only (never `postit-oauth` or
//! `postit-media`). Organize it the way this crate is:
//!
//! 1. **Descriptor** ([`descriptor`]): the platform ID, formats (`postit_agent_kit::text_format`
//!    and `media_format`), capabilities, native schedule window, quota buckets, and the
//!    credentials and options schemas (`postit_agent_kit::schema`). Every label is a
//!    `postit_agent_kit::message` keyed `<platform>.…` with English text. Call
//!    `AgentDescriptor::validate` in a test.
//! 2. **Agent** (here [`MockAgent`]): built once at startup. It holds the descriptor and
//!    anything its clients share (a real agent's `postit_http::RateLimiters`, behind an `Arc`),
//!    implements `verify_credentials` for a credentials platform, and creates clients.
//! 3. **Client** ([`client`]): one per grant, holding the `AgentContext`. Reach the network
//!    through `postit_agent_kit::standard` or `public`, map failures with
//!    `postit_agent_kit::classify` (a failure after the request was sent becomes
//!    `OutcomeUnknown`), check `PublishProgress::cancel_requested` before the first mutating
//!    call, pass the idempotency key to the platform when it deduplicates, and make dry runs
//!    call nothing. Long uploads go through `postit_agent_kit::upload_chunks` and processing
//!    waits through `poll_until`.
//! 4. **One module per capability** ([`capabilities`]): `Commenter`, `InboxReader`,
//!    `MetricsReader`, `NativeScheduler`, `DirectSender`, each exposed through the client's
//!    accessor of the same name. Declared capabilities must equal the exposed ones.
//! 5. **Faults for conformance**: implement `postit_agent_kit::testkit::conformance::Faults`
//!    over your wiremock server (the mock implements it on [`MockScript`], behind its `testkit`
//!    feature) and pass `run_conformance` in a test.
//! 6. **Registration**: one optional dependency and one feature named after the platform in
//!    `postit-server`, and one line in `compose::agent_registry(&settings)`:
//!
//!    ```ignore
//!    #[cfg(feature = "mock-agent")]
//!    registry.register(Arc::new(postit_agent_mock::MockAgent::broadcast()))?;
//!    ```
//!
//! Secrets (pasted tokens, OAuth tokens, signed URLs) never reach a log, an error, an outcome,
//! or a receipt; read them through `secrecy` and keep them inside the call that uses them.
#![warn(missing_docs)]

pub mod capabilities;
pub mod client;
pub mod credentials;
pub mod descriptor;
pub mod oauth;
pub mod options;
pub mod platform;
pub mod script;

use async_trait::async_trait;
use postit_core::{
    Agent, AgentClient, AgentContext, AgentDescriptor, AgentError, Capability, ConnectMethod,
    CredentialCheckContext, CredentialFields, Discovered, EventContext, EventOutcome,
    ExchangeContext, GrantExchange, InboundEvent, OptionsSchema, PlatformId, TokenExchange,
};
use url::Url;

pub use client::MockClient;
pub use options::{Outcome, ReconcileAnswer};
pub use platform::{MockComment, MockPost, MockSend};
pub use script::{
    Decide, DiscoveryScript, ExchangeScript, InfoScript, MockScript, PublishGate, SeenPublish,
    SeenReconcile, VerifyScript,
};

use platform::Call;

/// The mock platform's agent. Clients it creates share one in-memory platform.
pub struct MockAgent {
    descriptor: AgentDescriptor,
    script: MockScript,
    config_schema: Option<OptionsSchema>,
}

impl MockAgent {
    fn new(descriptor: AgentDescriptor) -> Self {
        Self {
            descriptor,
            script: MockScript::default(),
            config_schema: None,
        }
    }

    /// `mock`: a broadcast platform connected with pasted credentials.
    #[must_use]
    pub fn broadcast() -> Self {
        Self::new(descriptor::broadcast())
    }

    /// `mock_direct`: sends to individual recipients, connected with pasted credentials.
    #[must_use]
    pub fn direct() -> Self {
        Self::new(descriptor::direct())
    }

    /// `mock_oauth`: the broadcast mock connected through the OAuth provider rooted at
    /// `provider` (its `authorize`, `token`, and `revoke` endpoints). It does not verify pasted
    /// credentials.
    #[must_use]
    pub fn oauth(provider: &Url) -> Self {
        let mut agent = Self::new(descriptor::oauth(provider));
        agent.config_schema = Some(descriptor::oauth_config_schema(&agent.descriptor.platform));
        agent
    }

    /// The same agent under another platform ID, for tests that register several platforms.
    /// Message keys keep their original prefix, so such an agent is not run through
    /// conformance.
    #[must_use]
    pub fn with_platform(mut self, id: PlatformId) -> Self {
        self.descriptor.platform = id;
        self
    }

    /// The same agent with `buckets` as its quota buckets, for tests of quota handling (an
    /// app-wide bucket, another reset time zone, a small limit).
    #[must_use]
    pub fn with_quota_buckets(mut self, buckets: Vec<postit_core::QuotaBucket>) -> Self {
        self.descriptor.quota_buckets = buckets;
        self
    }

    /// The same agent without `capability`, so its client's accessor for it returns `None`,
    /// for tests of an agent that lacks an ability.
    #[must_use]
    pub fn without_capability(mut self, capability: postit_core::Capability) -> Self {
        self.descriptor.capabilities.remove(&capability);
        self
    }

    /// The same agent without native scheduling (neither the `NativeScheduler` capability nor
    /// a schedule window), for tests of a platform that postit schedules itself.
    #[must_use]
    pub fn without_native_schedule(mut self) -> Self {
        self.descriptor
            .capabilities
            .remove(&postit_core::Capability::NativeScheduler);
        self.descriptor.native_schedule = None;
        self
    }

    /// A handle to this agent's platform state and overrides.
    #[must_use]
    pub fn script(&self) -> MockScript {
        self.script.clone()
    }
}

#[async_trait]
impl Agent for MockAgent {
    fn descriptor(&self) -> &AgentDescriptor {
        &self.descriptor
    }

    fn config_schema(&self) -> Option<&OptionsSchema> {
        self.config_schema.as_ref()
    }

    fn create_client(&self, ctx: AgentContext) -> Result<Box<dyn AgentClient>, AgentError> {
        Ok(Box::new(MockClient {
            platform_id: self.descriptor.platform.clone(),
            options: self.descriptor.options_schema.clone(),
            script: self.script.clone(),
            ctx,
            capabilities: self.descriptor.capabilities.clone(),
        }))
    }

    async fn handle_event(
        &self,
        ctx: &EventContext,
        event: InboundEvent,
    ) -> Result<EventOutcome, AgentError> {
        if matches!(self.descriptor.connect, ConnectMethod::OAuth(_))
            && event.kind == oauth::DEAUTHORIZE
        {
            return oauth::deauthorize(ctx, &event);
        }
        Err(AgentError::Unsupported {
            capability: Capability::InboxReader,
        })
    }

    async fn after_exchange(
        &self,
        _ctx: &ExchangeContext,
        exchange: TokenExchange,
    ) -> Result<GrantExchange, AgentError> {
        let script = self.script.record_exchange();
        oauth::exchange(&script, exchange)
    }

    async fn verify_credentials(
        &self,
        _ctx: &CredentialCheckContext,
        fields: &CredentialFields,
    ) -> Result<Discovered, AgentError> {
        if matches!(self.descriptor.connect, ConnectMethod::OAuth(_)) {
            return Err(AgentError::Unsupported {
                capability: Capability::DirectSender,
            });
        }
        self.script.platform().call(Call::Read).await;
        let mut discovered = match self.script.verify() {
            Some(script) => credentials::scripted(script, fields).await?,
            None => credentials::discover(fields)?,
        };
        self.script.apply_formats(&mut discovered.accounts);
        Ok(discovered)
    }
}
