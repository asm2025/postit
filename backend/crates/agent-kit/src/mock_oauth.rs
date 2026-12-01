//! The mock OAuth provider's rules as plain code, with no server.
//!
//! [`MockOAuthCore`] decides what the token and revoke endpoints answer: which codes it issued and
//! accepts once, what a code is bound to (PKCE and `redirect_uri`), which client may call, and what
//! failures are queued. It speaks in plain values (the parsed form body and the `Authorization`
//! header in, a JSON body and a status out), so the wiremock `MockOAuthProvider` of the `testkit`
//! and the development server's `/dev/mock-oauth` routes serve the same rules.
//!
//! The core keeps its state in memory. It never sees a request: transport details (the request log,
//! a response delay) belong to whatever serves it.

use std::collections::{HashMap, HashSet, VecDeque};
use std::fmt::Write as _;
use std::sync::{Mutex, MutexGuard, PoisonError};

use base64::Engine as _;
use base64::engine::general_purpose::{STANDARD, URL_SAFE_NO_PAD};
use emixcrypto::HashAlgorithm as _;
use serde_json::{Value, json};
use url::Url;

/// A failure to serve once from the token endpoint.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum OAuthFailure {
    /// 400 `invalid_grant`: the code or refresh token is no longer valid.
    InvalidGrant,
    /// 400 `invalid_grant` with a description saying the refresh token has expired. The status
    /// and error code match [`OAuthFailure::InvalidGrant`]; only `error_description` differs,
    /// which lets a test tell an expired token from a revoked one.
    ExpiredRefreshToken,
    /// 500 `server_error`.
    ServerError,
}

/// An error answer: the HTTP status and the OAuth error body.
pub type OAuthError = (u16, Value);

/// What an approved code is bound to.
struct Approval {
    challenge: Option<String>,
    method: String,
    redirect_uri: Option<String>,
}

#[derive(Default)]
struct State {
    rotates: bool,
    refresh_unissued: bool,
    strict_codes: bool,
    client: Option<(String, String)>,
    scopes: Option<Vec<String>>,
    codes: HashMap<String, Approval>,
    used_codes: HashSet<String>,
    /// Every code in `codes` or `used_codes`, oldest first, for forgetting the oldest.
    remembered: VecDeque<String>,
    /// How many codes `approve` has issued: names stay unique after old ones are forgotten.
    codes_issued: u64,
    token_requests: usize,
    issued: u32,
    failures: VecDeque<OAuthFailure>,
    revoked: VecDeque<String>,
}

impl State {
    /// Remembers `code`, forgetting the oldest past [`MockOAuthCore::REMEMBERED`].
    fn remember(&mut self, code: &str) {
        self.remembered.push_back(code.to_owned());
        while self.remembered.len() > MockOAuthCore::REMEMBERED {
            if let Some(old) = self.remembered.pop_front() {
                self.codes.remove(&old);
                self.used_codes.remove(&old);
            }
        }
    }
}

fn oauth_error(status: u16, error: &str, description: Option<&str>) -> OAuthError {
    let body = description.map_or_else(
        || json!({ "error": error }),
        |d| json!({ "error": error, "error_description": d }),
    );
    (status, body)
}

/// SHA-256 of `input`. SHA-256 hashes any input, so the empty fallback is unreachable; it would
/// match no challenge and no recorded hash.
fn sha256(input: &str) -> Vec<u8> {
    emixcrypto::Sha256Hash::new()
        .compute_hash_bytes(input.as_bytes())
        .unwrap_or_default()
}

fn hash(token: &str) -> String {
    sha256(token).iter().fold(String::new(), |mut out, byte| {
        let _ = write!(out, "{byte:02x}");
        out
    })
}

/// One form-urlencoded component, decoded. An encoded component holds no raw `&` or `=`, so
/// it parses as a single key with no value.
fn form_decode(component: &str) -> String {
    url::form_urlencoded::parse(component.as_bytes())
        .next()
        .map(|(key, _)| key.into_owned())
        .unwrap_or_default()
}

fn field<'a>(form: &'a [(String, String)], name: &str) -> Option<&'a str> {
    form.iter()
        .find(|(k, _)| k == name)
        .map(|(_, v)| v.as_str())
}

/// The client ID and secret a request presents, from HTTP Basic (each part form-urlencoded
/// first, RFC 6749 section 2.3.1) or the form body.
fn presented_client(
    form: &[(String, String)],
    authorization: Option<&str>,
) -> (Option<String>, Option<String>) {
    let basic = authorization
        .and_then(|v| v.strip_prefix("Basic "))
        .and_then(|v| STANDARD.decode(v.trim()).ok())
        .and_then(|raw| String::from_utf8(raw).ok())
        .and_then(|text| {
            text.split_once(':')
                .map(|(id, secret)| (form_decode(id), form_decode(secret)))
        });
    if let Some((id, secret)) = basic {
        return (Some(id), Some(secret));
    }
    (
        field(form, "client_id").map(str::to_owned),
        field(form, "client_secret").map(str::to_owned),
    )
}

fn pkce_matches(approval: &Approval, verifier: Option<&str>) -> bool {
    let Some(challenge) = &approval.challenge else {
        return true;
    };
    let Some(verifier) = verifier else {
        return false;
    };
    if approval.method == "plain" {
        return verifier == challenge;
    }
    URL_SAFE_NO_PAD.encode(sha256(verifier)) == *challenge
}

/// A scriptable OAuth provider's decisions, without a transport.
#[derive(Default)]
pub struct MockOAuthCore {
    state: Mutex<State>,
}

impl MockOAuthCore {
    /// How many codes, and how many revoked-token hashes, the provider remembers. The development
    /// server keeps one provider for as long as it runs; past this the oldest are forgotten, and a
    /// forgotten code is unknown (refused under [`MockOAuthCore::set_strict_codes`]).
    pub const REMEMBERED: usize = 1024;

    /// A provider with refresh-token rotation off, any client accepted, and lenient codes.
    #[must_use]
    pub fn new() -> Self {
        Self::default()
    }

    fn lock(&self) -> MutexGuard<'_, State> {
        self.state.lock().unwrap_or_else(PoisonError::into_inner)
    }

    /// Whether a refresh issues a new refresh token (otherwise the presented one stays).
    pub fn set_rotation(&self, rotates: bool) {
        self.lock().rotates = rotates;
    }

    /// Whether a refresh issues a new refresh token.
    #[must_use]
    pub fn rotates(&self) -> bool {
        self.lock().rotates
    }

    /// Requires this client at the token and revoke endpoints (HTTP Basic or the body's
    /// `client_id` and `client_secret`); anything else gets 401 `invalid_client`. Unset, any
    /// client is accepted.
    pub fn set_client(&self, client_id: &str, client_secret: &str) {
        self.lock().client = Some((client_id.to_owned(), client_secret.to_owned()));
    }

    /// Whether an `authorization_code` grant must present a code this provider issued. Off (the
    /// default), a code it never issued, or none at all, still gets tokens: tests rely on that.
    /// On, either is 400 `invalid_grant`. Refresh grants stay lenient either way, because the
    /// provider keeps its state in memory: after a restart a strict refresh check would make every
    /// connected account reconnect.
    pub fn set_strict_codes(&self, strict: bool) {
        self.lock().strict_codes = strict;
    }

    /// Records the user's approval of `authorize_url` and returns the one-time code, bound to
    /// the URL's `code_challenge`, `code_challenge_method`, and `redirect_uri`. The token
    /// endpoint then requires the matching `code_verifier` and `redirect_uri` and accepts the
    /// code once; a mismatch is 400 `invalid_grant`. The `state` is the caller's to echo back to
    /// its callback.
    #[must_use]
    pub fn approve(&self, authorize_url: &Url) -> String {
        let query = |name: &str| {
            authorize_url
                .query_pairs()
                .find(|(k, _)| k == name)
                .map(|(_, v)| v.into_owned())
        };
        let approval = Approval {
            challenge: query("code_challenge"),
            method: query("code_challenge_method").unwrap_or_else(|| "plain".to_owned()),
            redirect_uri: query("redirect_uri"),
        };
        let mut state = self.lock();
        // A lenient exchange of a code never issued marks its name used; skip any such name, or
        // its first real exchange would be refused as a reuse.
        let code = loop {
            state.codes_issued += 1;
            let code = format!("code-{}", state.codes_issued);
            if !state.used_codes.contains(&code) {
                break code;
            }
        };
        state.codes.insert(code.clone(), approval);
        state.remember(&code);
        code
    }

    /// The scopes token responses report as `scope`; `None` (the default) omits the field.
    pub fn set_granted_scopes(&self, scopes: Option<Vec<String>>) {
        self.lock().scopes = scopes;
    }

    /// Whether responses carry a `refresh_token` (default true).
    pub fn set_refresh_issued(&self, issued: bool) {
        self.lock().refresh_unissued = !issued;
    }

    /// How many token requests arrived, failures included.
    #[must_use]
    pub fn token_requests(&self) -> usize {
        self.lock().token_requests
    }

    /// Queues a failure for the next token request; later requests succeed.
    pub fn fail_next(&self, failure: OAuthFailure) {
        self.lock().failures.push_back(failure);
    }

    /// The lowercase hex SHA-256 of each revoked token, never the token itself: the last
    /// [`MockOAuthCore::REMEMBERED`], oldest first.
    #[must_use]
    pub fn revoked(&self) -> Vec<String> {
        self.lock().revoked.iter().cloned().collect()
    }

    /// A 401 `invalid_client` when a client is set and the request does not present it.
    fn check_client(
        state: &State,
        form: &[(String, String)],
        authorization: Option<&str>,
    ) -> Option<OAuthError> {
        let (id, secret) = state.client.as_ref()?;
        let (got_id, got_secret) = presented_client(form, authorization);
        (got_id.as_deref() != Some(id) || got_secret.as_deref() != Some(secret))
            .then(|| oauth_error(401, "invalid_client", None))
    }

    /// What the token endpoint answers: the token response, or the OAuth error and its status.
    ///
    /// `form` is the parsed form body and `authorization` the `Authorization` header's value.
    ///
    /// # Errors
    ///
    /// 401 `invalid_client` for a client that is not the configured one, a queued failure, 400
    /// `unsupported_grant_type`, and 400 `invalid_grant` for a code that is used, unissued under
    /// [`MockOAuthCore::set_strict_codes`], or bound to a different verifier or `redirect_uri`.
    pub fn token(
        &self,
        form: &[(String, String)],
        authorization: Option<&str>,
    ) -> Result<Value, OAuthError> {
        let mut state = self.lock();
        state.token_requests += 1;
        if let Some(rejection) = Self::check_client(&state, form, authorization) {
            return Err(rejection);
        }
        if let Some(failure) = state.failures.pop_front() {
            return Err(match failure {
                OAuthFailure::InvalidGrant => oauth_error(400, "invalid_grant", None),
                OAuthFailure::ExpiredRefreshToken => {
                    oauth_error(400, "invalid_grant", Some("The refresh token has expired."))
                }
                OAuthFailure::ServerError => oauth_error(500, "server_error", None),
            });
        }
        let grant = field(form, "grant_type");
        if !matches!(grant, Some("authorization_code" | "refresh_token")) {
            return Err(oauth_error(400, "unsupported_grant_type", None));
        }
        if grant == Some("authorization_code") {
            let code = field(form, "code");
            if state.strict_codes && code.is_none_or(|c| !state.codes.contains_key(c)) {
                return Err(oauth_error(400, "invalid_grant", None));
            }
            if let Some(code) = code {
                let first_use = state.used_codes.insert(code.to_owned());
                // An issued code is remembered already; an unissued one (lenient) from now on.
                if first_use && !state.codes.contains_key(code) {
                    state.remember(code);
                }
                if let Some(approval) = state.codes.get(code) {
                    let valid = first_use
                        && pkce_matches(approval, field(form, "code_verifier"))
                        && approval
                            .redirect_uri
                            .as_deref()
                            .is_none_or(|bound| field(form, "redirect_uri") == Some(bound));
                    if !valid {
                        return Err(oauth_error(400, "invalid_grant", None));
                    }
                }
            }
        }
        state.issued += 1;
        let n = state.issued;
        let mut body = json!({
            "access_token": format!("access-{n}"),
            "token_type": "Bearer",
            "expires_in": 3600,
        });
        let refresh = if grant == Some("authorization_code") || state.rotates {
            Some(format!("refresh-{n}"))
        } else {
            field(form, "refresh_token").map(str::to_owned)
        };
        if let Some(refresh) = refresh.filter(|_| !state.refresh_unissued) {
            body["refresh_token"] = json!(refresh);
        }
        if let Some(scopes) = &state.scopes {
            body["scope"] = json!(scopes.join(" "));
        }
        Ok(body)
    }

    /// What the revoke endpoint does: records the token's hash. It always succeeds for the
    /// configured client; queued [`OAuthFailure`]s apply to the token endpoint only.
    ///
    /// # Errors
    ///
    /// 401 `invalid_client` for a client that is not the configured one.
    pub fn revoke(
        &self,
        form: &[(String, String)],
        authorization: Option<&str>,
    ) -> Result<(), OAuthError> {
        let mut state = self.lock();
        if let Some(rejection) = Self::check_client(&state, form, authorization) {
            return Err(rejection);
        }
        if let Some(token) = field(form, "token") {
            state.revoked.push_back(hash(token));
            if state.revoked.len() > Self::REMEMBERED {
                state.revoked.pop_front();
            }
        }
        Ok(())
    }
}
