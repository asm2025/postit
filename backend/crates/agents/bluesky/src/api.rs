//! The Bluesky XRPC client: every call, and the platform's errors mapped by the design's
//! table.
//!
//! Calls to the typed server and to the server named by the DID document both go through the
//! `user_hosts` client, which applies the outbound address policy. Tokens travel only in the
//! `Authorization` header, marked sensitive, so no URL, span, log, or error carries one.

use std::sync::Arc;
use std::time::Duration;

use postit_agent_kit::{ErrorHook, Phase, classify};
use postit_core::{AgentError, Clock, Message};
use postit_http::{
    ClientRef, HttpError, Idempotency, Jitter, PublicClient, RateLimitHeaders, ResetHeader,
    RetryPolicy, RetryRequest, Sensitivity, send_with_retry,
};
use reqwest::Method;
use reqwest::header::{AUTHORIZATION, CONTENT_TYPE, HeaderName, HeaderValue};
use secrecy::{ExposeSecret, SecretString};
use serde::Deserialize;
use serde::de::DeserializeOwned;
use serde_json::{Value, json};
use url::Url;

use crate::credentials::https_origin;
use crate::session::Session;

/// The PDS service type in a DID document.
const PDS_SERVICE_TYPE: &str = "AtprotoPersonalDataServer";

/// A profile as `app.bsky.actor.getProfile` describes it.
#[derive(Debug, Clone, Deserialize)]
pub(crate) struct Profile {
    #[serde(default)]
    pub(crate) did: Option<String>,
    #[serde(default)]
    pub(crate) handle: Option<String>,
    #[serde(rename = "displayName", default)]
    pub(crate) display_name: Option<String>,
    #[serde(default)]
    pub(crate) avatar: Option<String>,
}

#[derive(Deserialize)]
struct SessionResponse {
    #[serde(default)]
    did: Option<String>,
    #[serde(rename = "accessJwt")]
    access_jwt: String,
    #[serde(rename = "refreshJwt")]
    refresh_jwt: String,
    #[serde(rename = "didDoc", default)]
    did_doc: Option<Value>,
}

impl SessionResponse {
    fn into_session(
        self,
        typed_host: &Url,
        previous: Option<&Session>,
    ) -> Result<Session, AgentError> {
        let did = self
            .did
            .filter(|did| !did.is_empty())
            .or_else(|| previous.map(|session| session.did.clone()))
            .ok_or_else(|| AgentError::Remote {
                status: None,
                code: None,
                message: "the Bluesky session named no account".to_owned(),
            })?;
        let host = match previous {
            Some(previous) => previous.host.clone(),
            None => did_doc_host(self.did_doc.as_ref()).unwrap_or_else(|| typed_host.clone()),
        };
        Ok(Session {
            did,
            access: SecretString::from(self.access_jwt),
            refresh: SecretString::from(self.refresh_jwt),
            host,
        })
    }
}

#[derive(Deserialize)]
struct XrpcError {
    #[serde(default)]
    error: Option<String>,
}

fn is_pds_type(value: Option<&Value>) -> bool {
    match value {
        Some(Value::String(kind)) => kind == PDS_SERVICE_TYPE,
        Some(Value::Array(kinds)) => kinds
            .iter()
            .any(|kind| kind.as_str() == Some(PDS_SERVICE_TYPE)),
        _ => false,
    }
}

/// The PDS endpoint a DID document names, as an `https` origin, when it has a usable one.
fn did_doc_host(doc: Option<&Value>) -> Option<Url> {
    let owned;
    let doc: &Value = match doc? {
        Value::String(text) => {
            owned = serde_json::from_str::<Value>(text).ok()?;
            &owned
        }
        other => other,
    };
    let services = doc.get("service")?;
    let candidates: Vec<&Value> = match services {
        Value::Array(items) => items.iter().collect(),
        Value::Object(_) => vec![services],
        _ => return None,
    };
    for service in candidates {
        if !is_pds_type(service.get("type")) {
            continue;
        }
        let Some(Value::String(endpoint)) = service.get("serviceEndpoint") else {
            continue;
        };
        if let Ok(url) = Url::parse(endpoint.trim())
            && let Some(origin) = https_origin(&url)
        {
            return Some(origin);
        }
    }
    None
}

fn account_state_reason(code: &str) -> Option<Message> {
    match code.to_ascii_lowercase().as_str() {
        "accounttakedown" | "accounttakendown" => Some(crate::message(
            "account_takedown",
            "Bluesky has taken down this account.",
        )),
        "accountsuspended" => Some(crate::message(
            "account_suspended",
            "Bluesky has suspended this account.",
        )),
        "accountdeactivated" => Some(crate::message(
            "account_deactivated",
            "This Bluesky account is deactivated.",
        )),
        _ => None,
    }
}

/// The one error hook every call uses, from the HTTP status and the XRPC error code.
pub(crate) fn hook(status: u16, excerpt: Option<&str>) -> Option<AgentError> {
    let body = excerpt.and_then(|text| serde_json::from_str::<XrpcError>(text).ok());
    let code = body.as_ref().and_then(|body| body.error.as_deref());
    if let Some(code) = code {
        if let Some(reason) = account_state_reason(code) {
            return Some(AgentError::AccountUnreachable {
                message: "the Bluesky account is unavailable".to_owned(),
                reason: Some(reason),
            });
        }
        if code.eq_ignore_ascii_case("ExpiredToken") {
            return Some(AgentError::Authentication {
                message: "the Bluesky session has expired".to_owned(),
                reason: None,
            });
        }
    }
    match status {
        429 => None,
        401 => Some(AgentError::Authentication {
            message: "the Bluesky session is not accepted".to_owned(),
            reason: None,
        }),
        400..=499 => Some(AgentError::Remote {
            status: Some(status),
            code: code.map(str::to_owned),
            message: "Bluesky refused the request".to_owned(),
        }),
        500..=599 => Some(AgentError::Transport {
            message: format!("Bluesky answered with status {status}"),
        }),
        _ => None,
    }
}

/// Whether a sign-in call was refused, rather than failing in transport or account state.
pub(crate) fn sign_in_refused(err: &AgentError) -> bool {
    matches!(
        err,
        AgentError::Authentication { .. }
            | AgentError::Remote {
                status: Some(400 | 403),
                ..
            }
    )
}

/// Whether the typed server could not be reached or is not a Bluesky server.
pub(crate) fn server_unreachable(err: &AgentError) -> bool {
    match err {
        AgentError::Transport { .. } | AgentError::Validation(_) => true,
        AgentError::Remote { status, .. } => matches!(status, None | Some(404)),
        _ => false,
    }
}

/// Whether a profile call says the account has no profile.
pub(crate) fn profile_missing(err: &AgentError) -> bool {
    match err {
        AgentError::Remote {
            status: Some(404), ..
        } => true,
        AgentError::Remote {
            status: Some(400),
            code: Some(code),
            ..
        } => matches!(code.as_str(), "ProfileNotFound" | "ActorNotFound"),
        _ => false,
    }
}

fn invalid_request() -> AgentError {
    AgentError::Validation(vec![postit_core::Violation::agent_rule(
        Message::new_static(
            "bluesky.invalid_request",
            "The Bluesky request could not be built.",
        ),
    )])
}

/// The XRPC API for one HTTP client and clock.
pub(crate) struct Api<'a> {
    client: &'a PublicClient,
    clock: Arc<dyn Clock>,
}

impl<'a> Api<'a> {
    pub(crate) fn new(client: &'a PublicClient, clock: Arc<dyn Clock>) -> Self {
        Self { client, clock }
    }

    async fn request<T: DeserializeOwned>(
        &self,
        method: Method,
        base: &Url,
        xrpc: &str,
        bearer: Option<&SecretString>,
        query: &[(&str, &str)],
        body: Option<&Value>,
    ) -> Result<T, AgentError> {
        let base_url = Url::parse(&format!(
            "{}/xrpc/{xrpc}",
            base.as_str().trim_end_matches('/')
        ))
        .map_err(|_| invalid_request())?;
        let body_bytes = body
            .map(serde_json::to_vec)
            .transpose()
            .map_err(|_| invalid_request())?;
        let authorization = bearer
            .map(|token| {
                let raw = format!("Bearer {}", token.expose_secret());
                let mut value = HeaderValue::from_str(&raw).map_err(|_| invalid_request())?;
                value.set_sensitive(true);
                Ok::<_, AgentError>(value)
            })
            .transpose()?;

        let policy = RetryPolicy {
            max_attempts: 3,
            base_delay: Duration::from_millis(250),
            max_delay: Duration::from_secs(2),
            max_retry_after: Duration::ZERO,
            budget: Duration::from_secs(10),
        };
        let headers = RateLimitHeaders(vec![
            ResetHeader::EpochSeconds(HeaderName::from_static("ratelimit-reset")),
            ResetHeader::RetryAfter,
        ]);
        let make = || {
            let mut url = base_url.clone();
            if !query.is_empty() {
                let mut pairs = url.query_pairs_mut();
                for (key, value) in query {
                    pairs.append_pair(key, value);
                }
            }
            let mut request = reqwest::Request::new(method.clone(), url);
            if let Some(value) = &authorization {
                request.headers_mut().insert(AUTHORIZATION, value.clone());
            }
            if let Some(bytes) = &body_bytes {
                request
                    .headers_mut()
                    .insert(CONTENT_TYPE, HeaderValue::from_static("application/json"));
                *request.body_mut() = Some(reqwest::Body::from(bytes.clone()));
            }
            Ok(request)
        };
        let clock = Arc::clone(&self.clock);
        let result = send_with_retry(
            RetryRequest {
                client: ClientRef::Public(self.client),
                policy: &policy,
                idempotency: Idempotency::Idempotent,
                headers: &headers,
                now: Arc::new(move || clock.now()),
                limiter: None,
                sensitivity: Sensitivity::Normal,
            },
            &mut Jitter::from_entropy(),
            make,
        )
        .await;
        let response = result.map_err(Self::fail)?;
        if !response.status().is_success() {
            return Err(AgentError::Remote {
                status: Some(response.status().as_u16()),
                code: None,
                message: "Bluesky redirected the request".to_owned(),
            });
        }
        response.json::<T>().await.map_err(|_| AgentError::Remote {
            status: None,
            code: None,
            message: "the Bluesky answer could not be read".to_owned(),
        })
    }

    fn fail(err: HttpError) -> AgentError {
        if let HttpError::Status { status, .. } = &err {
            tracing::warn!(status, "Bluesky request failed");
        } else {
            tracing::warn!("Bluesky request failed");
        }
        let hook: &ErrorHook = &hook;
        classify(err, Phase::BeforeSend, Some(hook))
    }

    /// A `GET` returning JSON.
    pub(crate) async fn get<T: DeserializeOwned>(
        &self,
        base: &Url,
        method: &str,
        bearer: Option<&SecretString>,
        query: &[(&str, &str)],
    ) -> Result<T, AgentError> {
        self.request(Method::GET, base, method, bearer, query, None)
            .await
    }

    /// A `POST` sending JSON and returning JSON.
    pub(crate) async fn post<T: DeserializeOwned>(
        &self,
        base: &Url,
        method: &str,
        bearer: Option<&SecretString>,
        body: &Value,
    ) -> Result<T, AgentError> {
        self.request(Method::POST, base, method, bearer, &[], Some(body))
            .await
    }

    /// Signs in to the typed host with `identifier` and the app password.
    pub(crate) async fn create_session(
        &self,
        typed_host: &Url,
        identifier: &str,
        password: &SecretString,
    ) -> Result<Session, AgentError> {
        let body = json!({
            "identifier": identifier,
            "password": password.expose_secret(),
        });
        let response: SessionResponse = self
            .post(typed_host, "com.atproto.server.createSession", None, &body)
            .await?;
        response.into_session(typed_host, None)
    }

    /// Refreshes the session at its real server.
    pub(crate) async fn refresh_session(&self, session: &Session) -> Result<Session, AgentError> {
        let response: SessionResponse = self
            .post(
                &session.host,
                "com.atproto.server.refreshSession",
                Some(&session.refresh),
                &json!({}),
            )
            .await?;
        response.into_session(&session.host, Some(session))
    }

    /// Reads the profile of `actor` at the session's real server.
    pub(crate) async fn get_profile_for(
        &self,
        session: &Session,
        actor: &str,
    ) -> Result<Profile, AgentError> {
        self.get(
            &session.host,
            "app.bsky.actor.getProfile",
            Some(&session.access),
            &[("actor", actor)],
        )
        .await
    }

    /// Reads the signed-in account's own profile.
    pub(crate) async fn get_profile(&self, session: &Session) -> Result<Profile, AgentError> {
        self.get_profile_for(session, &session.did).await
    }
}

#[cfg(test)]
#[allow(clippy::unwrap_used)]
mod tests {
    use postit_core::RetryClass;

    use super::*;

    #[test]
    fn error_table() {
        let unreachable = hook(401, Some(r#"{"error":"AuthenticationRequired"}"#)).unwrap();
        assert!(matches!(unreachable, AgentError::Authentication { .. }));
        assert_eq!(unreachable.retry_class(), RetryClass::NeedsReconnect);

        let expired = hook(400, Some(r#"{"error":"ExpiredToken"}"#)).unwrap();
        assert!(matches!(expired, AgentError::Authentication { .. }));

        for (code, word) in [
            ("AccountTakedown", "taken down"),
            ("AccountSuspended", "suspended"),
            ("AccountDeactivated", "deactivated"),
        ] {
            let body = json!({"error": code, "message": "planted"}).to_string();
            let err = hook(400, Some(&body)).unwrap();
            assert!(
                matches!(err, AgentError::AccountUnreachable { .. }),
                "{code}: {err:?}"
            );
            assert_eq!(err.retry_class(), RetryClass::NeedsReconnect);
            let reason = err.reason().unwrap();
            assert!(reason.en.contains(word), "{code}: {}", reason.en);
        }

        assert!(hook(429, Some("busy")).is_none());

        let refused = hook(422, Some("not json")).unwrap();
        assert!(matches!(
            refused,
            AgentError::Remote {
                status: Some(422),
                ..
            }
        ));
        assert_eq!(refused.retry_class(), RetryClass::Permanent);

        let server = hook(500, Some("oops")).unwrap();
        assert!(matches!(server, AgentError::Transport { .. }));
        assert_eq!(server.retry_class(), RetryClass::Retryable);

        let gone = hook(404, Some("not found")).unwrap();
        assert!(profile_missing(&gone));
        let not_profile = hook(400, Some(r#"{"error":"ProfileNotFound"}"#)).unwrap();
        assert!(profile_missing(&not_profile));
    }

    #[test]
    fn sign_in_and_server_errors_are_recognized() {
        let refused = hook(400, Some(r#"{"error":"InvalidPassword"}"#)).unwrap();
        assert!(sign_in_refused(&refused));
        let auth = hook(401, None).unwrap();
        assert!(sign_in_refused(&auth));
        let account = hook(400, Some(r#"{"error":"AccountTakedown"}"#)).unwrap();
        assert!(!sign_in_refused(&account));

        let transport = hook(500, None).unwrap();
        assert!(server_unreachable(&transport));
        let missing = hook(404, None).unwrap();
        assert!(server_unreachable(&missing));
        assert!(!server_unreachable(&refused));
    }

    #[test]
    fn did_doc_pds_endpoint() {
        let doc = json!({
            "id": "did:plc:x",
            "service": [{
                "id": "#atproto_pds",
                "type": "AtprotoPersonalDataServer",
                "serviceEndpoint": "https://PDS.example.com:8443/xrpc/",
            }],
        });
        assert_eq!(
            did_doc_host(Some(&doc)).unwrap().as_str(),
            "https://pds.example.com:8443/"
        );
        let http = json!({
            "service": [{
                "type": "AtprotoPersonalDataServer",
                "serviceEndpoint": "http://pds.example.com",
            }],
        });
        assert!(did_doc_host(Some(&http)).is_none());
        assert!(did_doc_host(Some(&json!({"id": "did:plc:x"}))).is_none());
        assert!(
            did_doc_host(Some(&json!({
                "service": [{"type": "Other", "serviceEndpoint": "https://pds.example.com"}],
            })))
            .is_none()
        );
    }
}
