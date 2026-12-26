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
    #[serde(default)]
    message: Value,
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

/// The error's code. Bluesky answers a profile that does not exist with the general
/// `InvalidRequest` and says which in the message, so that one answer gets its own code.
fn error_code(body: &XrpcError) -> Option<&str> {
    let code = body.error.as_deref()?;
    let no_profile = code == "InvalidRequest"
        && body
            .message
            .as_str()
            .is_some_and(|message| message.eq_ignore_ascii_case("Profile not found"));
    Some(if no_profile { "ProfileNotFound" } else { code })
}

/// The one error hook every call uses, from the HTTP status and the XRPC error code.
pub(crate) fn hook(status: u16, excerpt: Option<&str>) -> Option<AgentError> {
    let body = excerpt.and_then(|text| serde_json::from_str::<XrpcError>(text).ok());
    let code = body.as_ref().and_then(error_code);
    if let Some(code) = code {
        if let Some(reason) = account_state_reason(code) {
            return Some(AgentError::AccountUnreachable {
                message: "the Bluesky account is unavailable".to_owned(),
                reason: Some(reason),
            });
        }
        if code.eq_ignore_ascii_case("ExpiredToken") || code.eq_ignore_ascii_case("InvalidToken") {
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

/// The XRPC codes `com.atproto.server.createSession` uses to refuse a handle or app password.
fn credential_code(code: &str) -> bool {
    matches!(
        code.to_ascii_lowercase().as_str(),
        "invalididentifier" | "invalidpassword" | "authenticationrequired" | "invalidtoken"
    )
}

/// Whether a sign-in call was refused for the handle or app password, rather than failing in
/// transport, account state, or an unexpected server answer.
pub(crate) fn sign_in_refused(err: &AgentError) -> bool {
    match err {
        AgentError::Authentication { .. } => true,
        AgentError::Remote {
            status: Some(400 | 403),
            code: Some(code),
            ..
        } => credential_code(code),
        _ => false,
    }
}

/// Whether the typed server could not be reached or answered as not a Bluesky server.
pub(crate) fn server_unreachable(err: &AgentError) -> bool {
    match err {
        AgentError::Transport { .. } | AgentError::Validation(_) => true,
        AgentError::Remote { status, code, .. } => match status {
            None | Some(404) => true,
            Some(400 | 403) => !code.as_deref().is_some_and(credential_code),
            _ => false,
        },
        _ => false,
    }
}

/// Whether a profile call says the account has no profile (see [`error_code`] for the form of
/// Bluesky's own answer).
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

pub(crate) const POST_COLLECTION: &str = "app.bsky.feed.post";

/// One request body an XRPC call can send.
enum SendBody<'a> {
    None,
    Json(&'a Value),
    Bytes { bytes: &'a [u8], mime: &'a str },
}

/// What an unreadable successful answer becomes.
#[derive(Clone, Copy)]
enum Unreadable {
    Remote,
    OutcomeUnknown,
}

/// A created record's address.
#[derive(Debug, Deserialize)]
pub(crate) struct CreateRecordResponse {
    #[serde(default)]
    pub(crate) uri: Option<String>,
}

/// A record as `getRecord` returns it.
#[derive(Debug, Deserialize)]
pub(crate) struct RecordResponse {
    #[serde(default)]
    pub(crate) uri: Option<String>,
}

#[derive(Deserialize)]
struct ResolveResponse {
    #[serde(default)]
    did: Option<String>,
}

#[derive(Deserialize)]
struct UploadBlobResponse {
    #[serde(default)]
    blob: Option<Value>,
}

#[derive(Deserialize)]
struct ServiceAuthResponse {
    token: String,
}

/// Whether `err` says the record does not exist.
pub(crate) fn record_missing(err: &AgentError) -> bool {
    match err {
        AgentError::Remote {
            status: Some(404), ..
        } => true,
        AgentError::Remote {
            status: Some(400),
            code: Some(code),
            ..
        } => code.eq_ignore_ascii_case("RecordNotFound"),
        _ => false,
    }
}

/// Whether `err` says the handle cannot be resolved. A Bluesky server answers a missing handle
/// on its own domains with `400 HandleNotFound`, and any other handle it cannot resolve or
/// parse with `400 InvalidRequest`; other servers may use `UnableToResolveHandle` or
/// `InvalidHandle`. A `404`, or one of those codes, leaves the mention as text. Another `400`
/// is an error.
fn handle_unknown(err: &AgentError) -> bool {
    match err {
        AgentError::Remote {
            status: Some(404), ..
        } => true,
        AgentError::Remote {
            status: Some(400),
            code: Some(code),
            ..
        } => matches!(
            code.to_ascii_lowercase().as_str(),
            "handlenotfound" | "invalidrequest" | "unabletoresolvehandle" | "invalidhandle"
        ),
        _ => false,
    }
}

impl<'a> Api<'a> {
    pub(crate) fn new(client: &'a PublicClient, clock: Arc<dyn Clock>) -> Self {
        Self { client, clock }
    }

    #[allow(clippy::too_many_arguments)]
    async fn request_with<T: DeserializeOwned>(
        &self,
        method: Method,
        base: &Url,
        xrpc: &str,
        bearer: Option<&SecretString>,
        query: &[(&str, &str)],
        body: SendBody<'_>,
        idempotency: Idempotency,
        max_attempts: u32,
        unreadable: Unreadable,
    ) -> Result<T, AgentError> {
        let base_url = Url::parse(&format!(
            "{}/xrpc/{xrpc}",
            base.as_str().trim_end_matches('/')
        ))
        .map_err(|_| invalid_request())?;
        let (body_bytes, content_type): (Option<Vec<u8>>, Option<&str>) = match body {
            SendBody::None => (None, None),
            SendBody::Json(value) => (
                Some(serde_json::to_vec(value).map_err(|_| invalid_request())?),
                Some("application/json"),
            ),
            SendBody::Bytes { bytes, mime } => (Some(bytes.to_vec()), Some(mime)),
        };
        let authorization = bearer
            .map(|token| {
                let raw = format!("Bearer {}", token.expose_secret());
                let mut value = HeaderValue::from_str(&raw).map_err(|_| invalid_request())?;
                value.set_sensitive(true);
                Ok::<_, AgentError>(value)
            })
            .transpose()?;
        let content_type_header = content_type
            .map(|mime| HeaderValue::from_str(mime).map_err(|_| invalid_request()))
            .transpose()?;

        let policy = RetryPolicy {
            max_attempts,
            base_delay: Duration::from_millis(250),
            max_delay: Duration::from_secs(2),
            max_retry_after: Duration::ZERO,
            budget: Duration::from_secs(10),
        };
        // For a non-idempotent send, only a `429` may be read as a wait; a `5xx` with
        // `Retry-After` stays an unknown outcome so `createRecord` runs `getRecord`.
        let mut reset_headers = vec![ResetHeader::EpochSeconds(HeaderName::from_static(
            "ratelimit-reset",
        ))];
        if idempotency == Idempotency::Idempotent {
            reset_headers.push(ResetHeader::RetryAfter);
        }
        let headers = RateLimitHeaders(reset_headers);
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
            if let (Some(bytes), Some(content_type)) = (&body_bytes, &content_type_header) {
                request
                    .headers_mut()
                    .insert(CONTENT_TYPE, content_type.clone());
                *request.body_mut() = Some(reqwest::Body::from(bytes.clone()));
            }
            Ok(request)
        };
        let clock = Arc::clone(&self.clock);
        let result = send_with_retry(
            RetryRequest {
                client: ClientRef::Public(self.client),
                policy: &policy,
                idempotency,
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
        match response.json::<T>().await {
            Ok(value) => Ok(value),
            Err(_) => match unreadable {
                Unreadable::Remote => Err(AgentError::Remote {
                    status: None,
                    code: None,
                    message: "the Bluesky answer could not be read".to_owned(),
                }),
                Unreadable::OutcomeUnknown => Err(AgentError::OutcomeUnknown {
                    message: "the Bluesky answer could not be read".to_owned(),
                }),
            },
        }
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
        self.request_with(
            Method::GET,
            base,
            method,
            bearer,
            query,
            SendBody::None,
            Idempotency::Idempotent,
            3,
            Unreadable::Remote,
        )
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
        self.request_with(
            Method::POST,
            base,
            method,
            bearer,
            &[],
            SendBody::Json(body),
            Idempotency::Idempotent,
            3,
            Unreadable::Remote,
        )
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

    /// Resolves a handle to a DID, or `None` when the handle does not exist.
    pub(crate) async fn resolve_handle(
        &self,
        session: &Session,
        handle: &str,
    ) -> Result<Option<String>, AgentError> {
        match self
            .get::<ResolveResponse>(
                &session.host,
                "com.atproto.identity.resolveHandle",
                None,
                &[("handle", handle)],
            )
            .await
        {
            Ok(response) => Ok(response.did.filter(|did| !did.is_empty())),
            Err(err) if handle_unknown(&err) => Ok(None),
            Err(err) => Err(err),
        }
    }

    /// Reads the record at `repo`/`collection`/`rkey`, or `None` when it does not exist.
    pub(crate) async fn get_record(
        &self,
        session: &Session,
        repo: &str,
        collection: &str,
        rkey: &str,
    ) -> Result<Option<RecordResponse>, AgentError> {
        match self
            .get::<RecordResponse>(
                &session.host,
                "com.atproto.repo.getRecord",
                None,
                &[("repo", repo), ("collection", collection), ("rkey", rkey)],
            )
            .await
        {
            Ok(record) => Ok(Some(record)),
            Err(err) if record_missing(&err) => Ok(None),
            Err(err) => Err(err),
        }
    }

    /// Uploads bytes as a blob to the account's server.
    pub(crate) async fn upload_blob(
        &self,
        session: &Session,
        bytes: &[u8],
        mime: &str,
    ) -> Result<Value, AgentError> {
        let response: UploadBlobResponse = self
            .request_with(
                Method::POST,
                &session.host,
                "com.atproto.repo.uploadBlob",
                Some(&session.access),
                &[],
                SendBody::Bytes { bytes, mime },
                Idempotency::Idempotent,
                3,
                Unreadable::Remote,
            )
            .await?;
        response.blob.ok_or_else(|| AgentError::Remote {
            status: None,
            code: None,
            message: "Bluesky returned no file for the upload".to_owned(),
        })
    }

    /// Creates a post record under a key the caller chose.
    pub(crate) async fn create_record(
        &self,
        session: &Session,
        key: &str,
        record: &Value,
    ) -> Result<CreateRecordResponse, AgentError> {
        let body = json!({
            "repo": session.did,
            "collection": POST_COLLECTION,
            "rkey": key,
            "record": record,
        });
        self.request_with(
            Method::POST,
            &session.host,
            "com.atproto.repo.createRecord",
            Some(&session.access),
            &[],
            SendBody::Json(&body),
            Idempotency::NonIdempotent,
            1,
            Unreadable::OutcomeUnknown,
        )
        .await
    }

    /// Gets a service token for `aud` and `lxm`, valid until `exp` (Unix seconds).
    pub(crate) async fn get_service_auth(
        &self,
        session: &Session,
        aud: &str,
        lxm: &str,
        exp: i64,
    ) -> Result<SecretString, AgentError> {
        let exp = exp.to_string();
        let response: ServiceAuthResponse = self
            .get(
                &session.host,
                "com.atproto.server.getServiceAuth",
                Some(&session.access),
                &[("aud", aud), ("lxm", lxm), ("exp", &exp)],
            )
            .await?;
        Ok(SecretString::from(response.token))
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
        for code in ["InvalidRequest", "ProfileNotFound", "ActorNotFound"] {
            let body = json!({"error": code, "message": "Profile not found"}).to_string();
            assert!(profile_missing(&hook(400, Some(&body)).unwrap()), "{code}");
        }
        for body in [
            r#"{"error":"SomethingElse","message":"Profile not found"}"#,
            r#"{"error":"InvalidRequest","message":"Invalid cursor"}"#,
            r#"{"error":"InvalidRequest"}"#,
        ] {
            assert!(!profile_missing(&hook(400, Some(body)).unwrap()), "{body}");
        }
    }

    #[test]
    fn sign_in_and_server_errors_are_recognized() {
        for code in [
            "InvalidPassword",
            "InvalidIdentifier",
            "AuthenticationRequired",
        ] {
            let body = json!({"error": code}).to_string();
            let refused = hook(400, Some(&body)).unwrap();
            assert!(sign_in_refused(&refused), "{code}");
            assert!(!server_unreachable(&refused), "{code}");
        }
        let auth = hook(401, None).unwrap();
        assert!(sign_in_refused(&auth));
        let account = hook(400, Some(r#"{"error":"AccountTakedown"}"#)).unwrap();
        assert!(!sign_in_refused(&account));

        // An unexpected 400 or 403 is a server problem, not a wrong app password.
        let odd = hook(400, Some(r#"{"error":"InvalidRequest"}"#)).unwrap();
        assert!(!sign_in_refused(&odd));
        assert!(server_unreachable(&odd));
        let no_code = hook(403, None).unwrap();
        assert!(!sign_in_refused(&no_code));
        assert!(server_unreachable(&no_code));

        let transport = hook(500, None).unwrap();
        assert!(server_unreachable(&transport));
        let missing = hook(404, None).unwrap();
        assert!(server_unreachable(&missing));
    }

    #[test]
    fn expired_and_invalid_tokens_need_a_new_session() {
        for code in ["ExpiredToken", "InvalidToken"] {
            let body = json!({"error": code}).to_string();
            let err = hook(400, Some(&body)).unwrap();
            assert!(
                matches!(err, AgentError::Authentication { .. }),
                "{code}: {err:?}"
            );
        }
    }

    #[test]
    fn unknown_handle_codes_only() {
        for code in [
            "HandleNotFound",
            "InvalidRequest",
            "UnableToResolveHandle",
            "InvalidHandle",
        ] {
            let body = json!({"error": code}).to_string();
            let err = hook(400, Some(&body)).unwrap();
            assert!(handle_unknown(&err), "{code}");
        }
        let odd = hook(400, Some(r#"{"error":"SomethingElse"}"#)).unwrap();
        assert!(!handle_unknown(&odd));
        let bare = hook(400, None).unwrap();
        assert!(!handle_unknown(&bare));
        let missing = hook(404, Some(r#"{"error":"NotFound"}"#)).unwrap();
        assert!(handle_unknown(&missing));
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
