//! A scriptable OAuth provider on loopback for testing token exchange, refresh, and revocation.
//!
//! The rules (which codes are accepted, what they are bound to, which client may call) live in
//! [`crate::mock_oauth::MockOAuthCore`]; this wraps them in a wiremock server. The two things that
//! are wiremock's stay here: the request log and the response delay.

use std::sync::{Arc, Mutex};
use std::time::Duration;

use postit_core::OAuthProviderSpec;
use url::Url;
use wiremock::matchers::{method, path};
use wiremock::{Mock, MockServer, Request, Respond, ResponseTemplate};

use crate::mock_oauth::MockOAuthCore;
pub use crate::mock_oauth::OAuthFailure;

/// What the wiremock side keeps: every request, and how long a token answer waits.
#[derive(Default)]
struct Transport {
    delay: Option<Duration>,
    requests: Vec<Request>,
}

#[derive(Clone)]
struct Shared {
    core: Arc<MockOAuthCore>,
    transport: Arc<Mutex<Transport>>,
}

impl Shared {
    fn transport(&self) -> std::sync::MutexGuard<'_, Transport> {
        self.transport.lock().unwrap()
    }
}

fn form(request: &Request) -> Vec<(String, String)> {
    url::form_urlencoded::parse(&request.body)
        .into_owned()
        .collect()
}

fn authorization(request: &Request) -> Option<&str> {
    request
        .headers
        .get("authorization")
        .and_then(|v| v.to_str().ok())
}

fn error_response(status: u16, body: serde_json::Value) -> ResponseTemplate {
    ResponseTemplate::new(status).set_body_json(body)
}

struct TokenEndpoint(Shared);

impl Respond for TokenEndpoint {
    fn respond(&self, request: &Request) -> ResponseTemplate {
        self.0.transport().requests.push(request.clone());
        match self.0.core.token(&form(request), authorization(request)) {
            Err((status, body)) => error_response(status, body),
            Ok(body) => {
                let template = ResponseTemplate::new(200).set_body_json(body);
                match self.0.transport().delay {
                    Some(delay) => template.set_delay(delay),
                    None => template,
                }
            }
        }
    }
}

struct RevokeEndpoint(Shared);

impl Respond for RevokeEndpoint {
    fn respond(&self, request: &Request) -> ResponseTemplate {
        self.0.transport().requests.push(request.clone());
        match self.0.core.revoke(&form(request), authorization(request)) {
            Err((status, body)) => error_response(status, body),
            Ok(()) => ResponseTemplate::new(200),
        }
    }
}

/// An OAuth server with `/authorize`, `/token`, and `/revoke`. Only the token and revoke
/// endpoints answer; `/authorize` exists as a URL for building the user's redirect. The revoke
/// endpoint always succeeds: queued [`OAuthFailure`]s apply to the token endpoint only. Codes it
/// did not issue are accepted, as [`MockOAuthCore`] does by default.
pub struct MockOAuthProvider {
    server: MockServer,
    shared: Shared,
}

impl MockOAuthProvider {
    /// Starts the provider with refresh-token rotation off.
    pub async fn start() -> Self {
        let server = MockServer::start().await;
        let shared = Shared {
            core: Arc::new(MockOAuthCore::new()),
            transport: Arc::new(Mutex::new(Transport::default())),
        };
        Mock::given(method("POST"))
            .and(path("/token"))
            .respond_with(TokenEndpoint(shared.clone()))
            .mount(&server)
            .await;
        Mock::given(method("POST"))
            .and(path("/revoke"))
            .respond_with(RevokeEndpoint(shared.clone()))
            .mount(&server)
            .await;
        Self { server, shared }
    }

    /// The server's root URL, ending in a slash.
    #[must_use]
    pub fn base_url(&self) -> Url {
        Url::parse(&format!("{}/", self.server.uri())).expect("wiremock serves a valid URL")
    }

    /// The provider spec pointing at this server, with scopes `read` and `write`. The spec is a
    /// snapshot: its `refresh.rotates` reflects the rotation setting at the time of the call, so
    /// call [`MockOAuthProvider::set_rotation`] first and take the spec afterward.
    #[must_use]
    pub fn spec(&self) -> OAuthProviderSpec {
        let base = self.base_url();
        let join = |p: &str| base.join(p).expect("a fixed relative path");
        let mut spec = OAuthProviderSpec::new(join("authorize"), join("token"))
            .with_revoke_url(join("revoke"))
            .with_scopes(vec!["read".to_owned(), "write".to_owned()]);
        spec.refresh.rotates = self.shared.core.rotates();
        spec
    }

    /// Whether a refresh issues a new refresh token (otherwise the presented one stays).
    pub fn set_rotation(&self, rotates: bool) {
        self.shared.core.set_rotation(rotates);
    }

    /// Requires this client at the token and revoke endpoints (HTTP Basic or the body's
    /// `client_id` and `client_secret`); anything else gets 401 `invalid_client`. Unset, any
    /// client is accepted. A spec whose `client_id_param` is not `client_id` is tested against
    /// its own server, not through this.
    pub fn set_client(&self, client_id: &str, client_secret: &str) {
        self.shared.core.set_client(client_id, client_secret);
    }

    /// Records the user's approval of `authorize_url` and returns the one-time code, bound to
    /// the URL's `code_challenge`, `code_challenge_method`, and `redirect_uri`. The token
    /// endpoint then requires the matching `code_verifier` and `redirect_uri` and accepts the
    /// code once; a mismatch is 400 `invalid_grant`. Codes not issued here are accepted as
    /// before. The `state` is the caller's to echo back to its callback.
    #[must_use]
    pub fn approve(&self, authorize_url: &Url) -> String {
        self.shared.core.approve(authorize_url)
    }

    /// The scopes token responses report as `scope`; `None` (the default) omits the field.
    pub fn set_granted_scopes(&self, scopes: Option<Vec<String>>) {
        self.shared.core.set_granted_scopes(scopes);
    }

    /// Whether responses carry a `refresh_token` (default true).
    pub fn set_refresh_issued(&self, issued: bool) {
        self.shared.core.set_refresh_issued(issued);
    }

    /// How many `/token` requests arrived, failures included.
    #[must_use]
    pub fn token_requests(&self) -> usize {
        self.shared.core.token_requests()
    }

    /// Makes the token endpoint answer successfully only after `delay`.
    pub fn set_delay(&self, delay: Option<Duration>) {
        self.shared.transport().delay = delay;
    }

    /// Queues a failure for the next token request; later requests succeed.
    pub fn fail_next(&self, failure: OAuthFailure) {
        self.shared.core.fail_next(failure);
    }

    /// Every token and revoke request received, in order.
    #[must_use]
    pub fn requests(&self) -> Vec<Request> {
        self.shared.transport().requests.clone()
    }

    /// The lowercase hex SHA-256 of each revoked token, never the token itself.
    #[must_use]
    pub fn revoked(&self) -> Vec<String> {
        self.shared.core.revoked()
    }
}
