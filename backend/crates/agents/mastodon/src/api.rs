//! The Mastodon API client: every call, and the platform's errors mapped by the design's
//! table.
//!
//! Calls go to the server the user typed through the outbound-policy `user_hosts` client.
//! Tokens travel only in the `Authorization` header, marked sensitive, so no URL, span, log,
//! or error carries one. Platform text never enters an error; only fixed messages written by
//! the agent do.

use std::sync::Arc;
use std::time::Duration;

use postit_agent_kit::{ErrorHook, Phase, classify};
use postit_core::{AgentError, Clock};
use postit_http::{
    ClientRef, HttpError, Idempotency, Jitter, PublicClient, RateLimitHeaders, ResetHeader,
    RetryPolicy, RetryRequest, Sensitivity, send_with_retry,
};
use reqwest::Method;
use reqwest::header::{AUTHORIZATION, CONTENT_TYPE, HeaderName, HeaderValue};
use reqwest::multipart::Form;
use secrecy::{ExposeSecret, SecretString};
use serde::Deserialize;
use serde::de::DeserializeOwned;
use serde_json::Value;
use url::Url;

use crate::instance::Instance;

/// A Mastodon account as `GET /api/v1/accounts/verify_credentials` describes it.
#[derive(Debug, Clone, Deserialize)]
pub(crate) struct Account {
    /// The account's ID on its server.
    pub(crate) id: String,
    /// The account's short username.
    #[serde(default)]
    pub(crate) username: Option<String>,
    /// The account's `user@domain` address.
    #[serde(default)]
    pub(crate) acct: Option<String>,
    /// The name shown on the profile.
    #[serde(default)]
    pub(crate) display_name: Option<String>,
    /// The profile picture's URL.
    #[serde(default)]
    pub(crate) avatar: Option<String>,
}

/// A request body a Mastodon call can send.
pub(crate) enum Body {
    /// No body.
    None,
    /// An `application/x-www-form-urlencoded` body. Safe to rebuild for each attempt.
    Form(Vec<(String, String)>),
    /// A multipart form, which is sent on one attempt. Building a second attempt fails
    /// rather than sending an empty body.
    Multipart(Form),
}

impl Body {
    /// An `application/x-www-form-urlencoded` body from borrowed pairs.
    #[must_use]
    pub(crate) fn form(pairs: &[(&str, &str)]) -> Self {
        Self::Form(
            pairs
                .iter()
                .map(|(name, value)| ((*name).to_owned(), (*value).to_owned()))
                .collect(),
        )
    }
}

/// How a call may be repeated and how its failures are classified.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub(crate) enum Call {
    /// A read: safe to repeat inside the call, and a failure never changed the account.
    Read,
    /// A mutating call: one attempt, and an uncertain failure is [`AgentError::OutcomeUnknown`].
    Send,
    /// A connection scope proof: one attempt, and a `403` means the token lacks the scope.
    Probe,
    /// A media upload: one attempt, and an uncertain failure before the post is sent is a
    /// retryable transport error, since uploading again only leaves an unused file.
    Upload,
}

/// Everything one Mastodon call needs besides the client and clock.
pub(crate) struct RequestConfig<'a> {
    /// The HTTP method.
    pub(crate) method: Method,
    /// The server's `https` origin.
    pub(crate) server: &'a Url,
    /// The API path, starting with `/`.
    pub(crate) path: &'a str,
    /// The bearer token, when the call needs one.
    pub(crate) token: Option<&'a SecretString>,
    /// Query parameters.
    pub(crate) query: &'a [(&'a str, &'a str)],
    /// Extra request headers, such as `Idempotency-Key`.
    pub(crate) headers: &'a [(&'a str, &'a str)],
    /// The body.
    pub(crate) body: Body,
    /// How the call may be retried and classified.
    pub(crate) call: Call,
    /// A timeout for the whole request, when the default is too short.
    pub(crate) timeout: Option<Duration>,
}

fn error_text(excerpt: Option<&str>) -> Option<String> {
    let value: Value = serde_json::from_str(excerpt?).ok()?;
    value
        .get("error")
        .and_then(Value::as_str)
        .map(str::to_owned)
}

/// Whether a `403` says the token lacks a required scope. Mastodon answers such a refusal
/// with `{"error":"This action is outside the authorized scopes"}`.
pub(crate) fn missing_scope_refusal(excerpt: Option<&str>) -> bool {
    error_text(excerpt).is_some_and(|text| {
        text.to_ascii_lowercase()
            .contains("outside the authorized scopes")
    })
}

/// The one error hook every call uses, from the HTTP status and Mastodon's error body.
pub(crate) fn hook(status: u16, excerpt: Option<&str>) -> Option<AgentError> {
    match status {
        429 => None,
        401 => Some(AgentError::Authentication {
            message: "the Mastodon access token is not accepted".to_owned(),
            reason: None,
        }),
        403 if missing_scope_refusal(excerpt) => Some(crate::missing_scope_error()),
        403 => Some(AgentError::AccountUnreachable {
            message: "the Mastodon account cannot post".to_owned(),
            reason: Some(crate::account_cannot_post_message()),
        }),
        422 => Some(crate::refused_post_error()),
        500..=599 => Some(AgentError::Transport {
            message: format!("Mastodon answered with status {status}"),
        }),
        400..=499 => Some(AgentError::Remote {
            status: Some(status),
            code: None,
            message: "Mastodon refused the request".to_owned(),
        }),
        _ => None,
    }
}

/// Whether an instance answer means the server is older than 4.0 or is not a Mastodon server:
/// a `404` for `/api/v2/instance`, or an answer that could not be read as one.
pub(crate) fn instance_unsupported(error: &AgentError) -> bool {
    matches!(
        error,
        AgentError::Remote {
            status: Some(404) | None,
            ..
        }
    )
}

fn build_url(server: &Url, path: &str, query: &[(&str, &str)]) -> Result<Url, HttpError> {
    let joined = format!("{}{}", server.as_str().trim_end_matches('/'), path);
    let mut url = Url::parse(&joined)
        .map_err(|_| HttpError::Permanent("invalid Mastodon API address".to_owned()))?;
    if !query.is_empty() {
        let mut pairs = url.query_pairs_mut();
        for (name, value) in query {
            pairs.append_pair(name, value);
        }
    }
    Ok(url)
}

fn encode_form(pairs: &[(String, String)]) -> Vec<u8> {
    let mut encoded = url::form_urlencoded::Serializer::new(String::new());
    for (name, value) in pairs {
        encoded.append_pair(name, value);
    }
    encoded.finish().into_bytes()
}

fn extra_headers(headers: &[(&str, &str)]) -> Result<Vec<(HeaderName, HeaderValue)>, HttpError> {
    headers
        .iter()
        .map(|(name, value)| {
            let name = HeaderName::from_bytes(name.as_bytes())
                .map_err(|_| HttpError::Permanent("invalid Mastodon request header".to_owned()))?;
            let value = HeaderValue::from_str(value)
                .map_err(|_| HttpError::Permanent("invalid Mastodon request header".to_owned()))?;
            Ok((name, value))
        })
        .collect()
}

fn rate_limit_headers(call: Call) -> RateLimitHeaders {
    // Mastodon's window header is read only on a 429 (postit-http enforces this), so it goes
    // first for a 429's wait. `Retry-After` is a real request to wait and is read on every
    // status; a send leaves it out so a 5xx that carries one stays `OutcomeUnknown` instead of
    // becoming a wait. A 429 on a send still reads `Retry-After` through `status_error`.
    let mut headers = vec![ResetHeader::DateTime(HeaderName::from_static(
        "x-ratelimit-reset",
    ))];
    if !matches!(call, Call::Send) {
        headers.push(ResetHeader::RetryAfter);
    }
    RateLimitHeaders(headers)
}

pub(crate) fn encode_segment(segment: &str) -> String {
    url::form_urlencoded::byte_serialize(segment.as_bytes())
        .collect::<String>()
        .replace('+', "%20")
}

fn is_scope_refusal(err: &HttpError) -> bool {
    matches!(
        err,
        HttpError::Status {
            status: 403,
            body_excerpt,
            ..
        } if missing_scope_refusal(body_excerpt.as_deref())
    )
}

fn policy(call: Call) -> (RetryPolicy, Idempotency) {
    let (max_attempts, idempotency) = match call {
        Call::Read => (3, Idempotency::Idempotent),
        Call::Send => (1, Idempotency::NonIdempotent),
        Call::Probe | Call::Upload => (1, Idempotency::Idempotent),
    };
    (
        RetryPolicy {
            max_attempts,
            base_delay: Duration::from_millis(250),
            max_delay: Duration::from_secs(2),
            max_retry_after: Duration::ZERO,
            budget: Duration::from_secs(10),
        },
        idempotency,
    )
}

/// The Mastodon API for one HTTP client and clock.
pub(crate) struct Api<'a> {
    client: &'a PublicClient,
    clock: Arc<dyn Clock>,
}

impl<'a> Api<'a> {
    pub(crate) fn new(client: &'a PublicClient, clock: Arc<dyn Clock>) -> Self {
        Self { client, clock }
    }

    fn fail(err: HttpError, call: Call) -> AgentError {
        if let HttpError::Status { status, .. } = &err {
            tracing::warn!(status, "Mastodon request failed");
        } else {
            tracing::warn!("Mastodon request failed");
        }
        let phase = if matches!(call, Call::Send) {
            Phase::AfterSend
        } else {
            Phase::BeforeSend
        };
        let hook: &ErrorHook = &hook;
        classify(err, phase, Some(hook))
    }

    async fn send(&self, config: RequestConfig<'_>) -> Result<reqwest::Response, HttpError> {
        let url = build_url(config.server, config.path, config.query)?;
        let authorization = config
            .token
            .map(|token| {
                let raw = format!("Bearer {}", token.expose_secret());
                let mut value = HeaderValue::from_str(&raw).map_err(|_| {
                    HttpError::Permanent("invalid Mastodon access token".to_owned())
                })?;
                value.set_sensitive(true);
                Ok::<_, HttpError>(value)
            })
            .transpose()?;
        let headers = extra_headers(config.headers)?;
        let method = config.method;
        let timeout = config.timeout;
        let mut encoded = None;
        let mut form = None;
        let mut has_multipart = false;
        match config.body {
            Body::None => {}
            Body::Form(pairs) => {
                encoded = Some((
                    encode_form(&pairs),
                    HeaderValue::from_static("application/x-www-form-urlencoded"),
                ));
            }
            Body::Multipart(value) => {
                has_multipart = true;
                form = Some(value);
            }
        }
        let (policy, idempotency) = policy(config.call);
        let rate_limits = rate_limit_headers(config.call);
        let make = move || {
            let mut request = reqwest::Request::new(method.clone(), url.clone());
            *request.timeout_mut() = timeout;
            if let Some(value) = &authorization {
                request.headers_mut().insert(AUTHORIZATION, value.clone());
            }
            for (name, value) in &headers {
                request.headers_mut().insert(name.clone(), value.clone());
            }
            if let Some((bytes, content_type)) = &encoded {
                request
                    .headers_mut()
                    .insert(CONTENT_TYPE, content_type.clone());
                *request.body_mut() = Some(reqwest::Body::from(bytes.clone()));
            } else if has_multipart {
                let Some(form) = form.take() else {
                    return Err(HttpError::Permanent(
                        "the Mastodon upload body cannot be sent twice".to_owned(),
                    ));
                };
                let content_type = HeaderValue::from_str(&format!(
                    "multipart/form-data; boundary={}",
                    form.boundary()
                ))
                .map_err(|_| {
                    HttpError::Permanent("invalid Mastodon multipart header".to_owned())
                })?;
                request.headers_mut().insert(CONTENT_TYPE, content_type);
                *request.body_mut() = Some(reqwest::Body::wrap_stream(form.into_stream()));
            }
            Ok(request)
        };
        let clock = Arc::clone(&self.clock);
        send_with_retry(
            RetryRequest {
                client: ClientRef::Public(self.client),
                policy: &policy,
                idempotency,
                headers: &rate_limits,
                now: Arc::new(move || clock.now()),
                limiter: None,
                sensitivity: Sensitivity::Normal,
            },
            &mut Jitter::from_entropy(),
            make,
        )
        .await
    }

    /// Sends one API call and reads a JSON answer.
    pub(crate) async fn request<T: DeserializeOwned>(
        &self,
        config: RequestConfig<'_>,
    ) -> Result<T, AgentError> {
        self.request_with_status(config)
            .await
            .map(|(_, value)| value)
    }

    /// Sends one API call and returns its success status with the JSON answer.
    pub(crate) async fn request_with_status<T: DeserializeOwned>(
        &self,
        config: RequestConfig<'_>,
    ) -> Result<(u16, T), AgentError> {
        let call = config.call;
        let response = match self.send(config).await {
            Ok(response) => response,
            Err(err) => return Err(Self::fail(err, call)),
        };
        if response.status().is_redirection() {
            return Err(crate::server_moved_error());
        }
        let status = response.status().as_u16();
        let value = response.json::<T>().await.map_err(|_| match call {
            Call::Send => AgentError::OutcomeUnknown {
                message: "the Mastodon answer could not be read".to_owned(),
            },
            Call::Read | Call::Probe | Call::Upload => AgentError::Remote {
                status: None,
                code: None,
                message: "the Mastodon answer could not be read".to_owned(),
            },
        })?;
        Ok((status, value))
    }

    /// A connection scope proof: a scope-carrying `403` means the token lacks the scope; a
    /// `400` or `422` means the empty request reached the action and was refused for its
    /// missing input. An accepted empty request is a server fault, never a clean proof.
    async fn probe(
        &self,
        method: Method,
        server: &Url,
        path: &str,
        token: &SecretString,
        body: Body,
    ) -> Result<(), AgentError> {
        let result = self
            .send(RequestConfig {
                method,
                server,
                path,
                token: Some(token),
                query: &[],
                headers: &[],
                body,
                call: Call::Probe,
                timeout: None,
            })
            .await;
        match result {
            Ok(response) => {
                let status = response.status();
                if status.is_redirection() {
                    Err(crate::server_moved_error())
                } else {
                    tracing::warn!(
                        status = status.as_u16(),
                        "the Mastodon server accepted an empty scope check"
                    );
                    Err(AgentError::Remote {
                        status: Some(status.as_u16()),
                        code: None,
                        message: "the Mastodon server accepted an empty scope check".to_owned(),
                    })
                }
            }
            Err(err) if is_scope_refusal(&err) => Err(crate::missing_scope_error()),
            Err(HttpError::Status {
                status: 400 | 422, ..
            }) => Ok(()),
            Err(err) => Err(Self::fail(err, Call::Probe)),
        }
    }

    /// Reads `/api/v2/instance`: the server's domain, version, and limits.
    pub(crate) async fn instance(&self, server: &Url) -> Result<Instance, AgentError> {
        self.request(RequestConfig {
            method: Method::GET,
            server,
            path: "/api/v2/instance",
            token: None,
            query: &[],
            headers: &[],
            body: Body::None,
            call: Call::Read,
            timeout: None,
        })
        .await
    }

    /// Reads the account the token belongs to.
    pub(crate) async fn verify_account(
        &self,
        server: &Url,
        token: &SecretString,
    ) -> Result<Account, AgentError> {
        let account: Account = self
            .request(RequestConfig {
                method: Method::GET,
                server,
                path: "/api/v1/accounts/verify_credentials",
                token: Some(token),
                query: &[],
                headers: &[],
                body: Body::None,
                call: Call::Read,
                timeout: None,
            })
            .await?;
        if account.id.trim().is_empty() {
            return Err(AgentError::Remote {
                status: None,
                code: None,
                message: "the Mastodon account had no ID".to_owned(),
            });
        }
        Ok(account)
    }

    /// Lists one of the account's own posts, proving the token carries `read:statuses`.
    pub(crate) async fn list_own_statuses(
        &self,
        server: &Url,
        token: &SecretString,
        account_id: &str,
    ) -> Result<(), AgentError> {
        let path = format!(
            "/api/v1/accounts/{}/statuses",
            encode_segment(account_id.trim())
        );
        let _: Value = self
            .request(RequestConfig {
                method: Method::GET,
                server,
                path: &path,
                token: Some(token),
                query: &[("limit", "1")],
                headers: &[],
                body: Body::None,
                call: Call::Read,
                timeout: None,
            })
            .await?;
        Ok(())
    }

    /// Sends an empty post, proving the token carries `write:statuses`. A server with the
    /// scope refuses it with `422`; nothing is posted.
    pub(crate) async fn probe_status_write(
        &self,
        server: &Url,
        token: &SecretString,
    ) -> Result<(), AgentError> {
        self.probe(
            Method::POST,
            server,
            "/api/v1/statuses",
            token,
            Body::form(&[]),
        )
        .await
    }

    /// Sends an empty upload, proving the token carries `write:media`. A server with the
    /// scope refuses it with `422`; nothing is uploaded.
    pub(crate) async fn probe_media_write(
        &self,
        server: &Url,
        token: &SecretString,
    ) -> Result<(), AgentError> {
        self.probe(
            Method::POST,
            server,
            "/api/v2/media",
            token,
            Body::Multipart(Form::new()),
        )
        .await
    }
}

#[cfg(test)]
#[allow(clippy::unwrap_used)]
mod tests {
    use postit_core::RetryClass;
    use serde_json::json;

    use super::*;

    fn body(error: &str) -> String {
        json!({"error": error}).to_string()
    }

    #[test]
    fn error_table() {
        let auth = hook(401, None).unwrap();
        assert!(matches!(auth, AgentError::Authentication { .. }));
        assert_eq!(auth.retry_class(), RetryClass::NeedsReconnect);

        let scope = hook(
            403,
            Some(&body("This action is outside the authorized scopes")),
        )
        .unwrap();
        assert!(matches!(scope, AgentError::Authentication { .. }));
        assert_eq!(scope.retry_class(), RetryClass::NeedsReconnect);
        assert_eq!(
            scope.reason().unwrap().en,
            "This token lacks a permission. Create it again with read:accounts, read:statuses, write:statuses, and write:media."
        );

        let other = hook(403, Some(&body("Your login is currently disabled"))).unwrap();
        assert!(matches!(other, AgentError::AccountUnreachable { .. }));
        assert_eq!(other.retry_class(), RetryClass::NeedsReconnect);
        assert_eq!(
            other.reason().unwrap().en,
            "This Mastodon server does not let the account post."
        );

        let refused = hook(422, Some(&body("Validation failed"))).unwrap();
        assert!(matches!(refused, AgentError::Validation(_)));
        assert_eq!(refused.retry_class(), RetryClass::Permanent);
        assert_eq!(
            refused.reason().unwrap().en,
            "The server refused this post. Check the account in postit to read the server's current limits, then try again."
        );

        assert!(hook(429, Some("busy")).is_none());

        let server = hook(503, Some("oops")).unwrap();
        assert!(matches!(server, AgentError::Transport { .. }));
        assert_eq!(server.retry_class(), RetryClass::Retryable);

        let missing = hook(404, Some("planted text")).unwrap();
        assert!(matches!(
            missing,
            AgentError::Remote {
                status: Some(404),
                ..
            }
        ));
        assert!(!missing.to_string().contains("planted"));
    }

    #[test]
    fn scope_refusal_body_is_recognized() {
        assert!(missing_scope_refusal(Some(&body(
            "This action is outside the authorized scopes"
        ))));
        assert!(!missing_scope_refusal(Some(&body(
            "Your login is currently disabled"
        ))));
        assert!(!missing_scope_refusal(None));
        assert!(!missing_scope_refusal(Some("not json")));
    }

    #[test]
    fn unsupported_instance_answers_are_recognized() {
        assert!(instance_unsupported(&hook(404, None).unwrap()));
        assert!(instance_unsupported(&AgentError::Remote {
            status: None,
            code: None,
            message: "unreadable".to_owned(),
        }));
        assert!(!instance_unsupported(&hook(403, None).unwrap()));
        assert!(!instance_unsupported(&AgentError::Transport {
            message: "down".to_owned(),
        }));
    }

    #[test]
    fn server_moved_is_permanent_with_the_message() {
        let err = crate::server_moved_error();
        assert_eq!(err.retry_class(), RetryClass::Permanent);
        assert_eq!(
            err.reason().unwrap().en,
            "this server has moved; connect the account again with its new address"
        );
    }

    #[test]
    fn account_ids_are_encoded_as_a_path_segment() {
        assert_eq!(encode_segment("42"), "42");
        assert_eq!(encode_segment("a/b c"), "a%2Fb%20c");
        assert_eq!(encode_segment("a+b"), "a%2Bb");
    }

    #[test]
    fn retry_after_is_read_on_reads_not_sends() {
        let shows = |call| format!("{:?}", rate_limit_headers(call));
        for call in [Call::Read, Call::Probe, Call::Upload] {
            let headers = shows(call);
            assert!(headers.contains("DateTime"), "{call:?}: {headers}");
            assert!(headers.contains("RetryAfter"), "{call:?}: {headers}");
        }
        let send = shows(Call::Send);
        assert!(send.contains("DateTime"), "{send}");
        assert!(!send.contains("RetryAfter"), "{send}");
    }
}
