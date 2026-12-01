//! The development OAuth provider behind the `mock_oauth` platform.
//!
//! Compiled only with the `mock-agent` feature, which the server refuses to start with in
//! production. It gives a browser something real to connect through: an approval page, then the
//! token and revoke routes the engine calls. The rules (codes accepted once, PKCE and
//! `redirect_uri` bound, the client's secret) are the agent kit's `MockOAuthCore`, the same ones the
//! test provider uses, with `strict_codes` on so a code the server did not issue is refused.
//!
//! The routes sit under `/dev/mock-oauth/`, outside bearer authentication (the browser opens
//! `authorize` by navigation and carries no token) and outside `openapi.json` (scaffolding, not
//! contract). They add what the API router's own layers would have given them: the act-as refusal,
//! a small body limit, `nosniff`, and for the one HTML page the public email pages' lock-down, with
//! `form-action` opened to where the decision's redirects end.

use std::sync::Arc;

use anyhow::Context as _;
use axum::Router;
use axum::body::Bytes;
use axum::extract::{Form, Query, State};
use axum::http::header::{
    CACHE_CONTROL, CONTENT_SECURITY_POLICY, CONTENT_TYPE, LOCATION, REFERRER_POLICY,
    X_CONTENT_TYPE_OPTIONS,
};
use axum::http::{HeaderMap, HeaderValue, StatusCode};
use axum::middleware::from_fn;
use axum::response::{IntoResponse, Response};
use axum::routing::{get, post};
use postit_agent_kit::mock_oauth::MockOAuthCore;
use postit_agent_mock::descriptor::MOCK_OAUTH;
use postit_api::middleware::reject_act_as;
use postit_config::{Environment, Settings};
use postit_core::PlatformId;
use serde::Deserialize;
use tower_http::limit::RequestBodyLimitLayer;
use tower_http::set_header::SetResponseHeaderLayer;
use url::Url;

/// The path the provider is served under, ending in `/` so `authorize`, `token`, and `revoke` join onto it.
const PROVIDER_PATH: &str = "dev/mock-oauth/";

/// The forms here are a few fields long.
const BODY_LIMIT: usize = 8 * 1024;

/// The provider's base URL under `public_url`, keeping any base path the public URL has
/// (`https://host/postit` gives `https://host/postit/dev/mock-oauth/`). The trailing slash matters:
/// the `mock_oauth` descriptor joins `authorize`, `token`, and `revoke` onto it with `Url::join`.
#[must_use]
pub fn provider_url(public_url: &Url) -> Url {
    postit_oauth::join_under(public_url, PROVIDER_PATH)
}

/// What the routes share.
struct Provider {
    core: MockOAuthCore,
    client_id: String,
    /// The one `redirect_uri` the provider sends the user back to: the engine's callback for `mock_oauth`.
    callback: Url,
    base: Url,
    /// The approval page's `Content-Security-Policy`.
    page_csp: HeaderValue,
}

/// The approval page's policy: the public email pages' lock-down (`PAGE_CSP`), with `form-action` widened to
/// where the decision ends up. Browsers check `form-action` against every redirect a form
/// submission follows, and this one goes on from the callback to a `return_to` (the web app's
/// `/oauth-done` on another port, or the mobile app's scheme), so `'self'` alone blocks the last step.
fn page_csp(return_to: &postit_oauth::ReturnToAllowlist) -> anyhow::Result<HeaderValue> {
    let mut sources = vec!["'self'".to_owned()];
    for entry in return_to.entries() {
        let Ok(url) = Url::parse(entry) else { continue };
        let origin = url.origin();
        let source = if origin.is_tuple() {
            origin.ascii_serialization()
        } else {
            format!("{}:", url.scheme())
        };
        if !sources.contains(&source) {
            sources.push(source);
        }
    }
    let policy = format!(
        "default-src 'none'; style-src 'unsafe-inline'; form-action {}; frame-ancestors 'none'",
        sources.join(" ")
    );
    HeaderValue::from_str(&policy).context("the approval page's Content-Security-Policy")
}

type Shared = State<Arc<Provider>>;

/// The provider's routes, or `None` when `[platforms.mock_oauth]` has no `client_id` and
/// `client_secret` (the platform is then unavailable, and nothing is served).
///
/// # Errors
///
/// Fails only if the platform ID is invalid, which it is not.
pub fn router(settings: &Settings, environment: Environment) -> anyhow::Result<Option<Router>> {
    let Some(table) = settings.platforms.get(MOCK_OAUTH) else {
        return Ok(None);
    };
    let text = |key: &str| {
        table
            .values()
            .get(key)
            .and_then(|v| v.as_str())
            .filter(|v| !v.is_empty())
            .map(str::to_owned)
    };
    let (Some(client_id), Some(client_secret)) = (text("client_id"), text("client_secret")) else {
        return Ok(None);
    };
    let platform = PlatformId::new(MOCK_OAUTH).context("the mock_oauth platform ID")?;
    let core = MockOAuthCore::new();
    core.set_client(&client_id, &client_secret);
    core.set_strict_codes(true);
    let return_to = postit_oauth::ReturnToAllowlist::new(
        &settings.app.public_url,
        environment,
        &settings.oauth.return_to_allowlist,
    );
    let provider = Arc::new(Provider {
        core,
        client_id,
        callback: postit_oauth::redirect_uri(&settings.server.public_url, &platform),
        base: provider_url(&settings.server.public_url),
        page_csp: page_csp(&return_to)?,
    });
    let routes = Router::new()
        .route("/dev/mock-oauth/authorize", get(page).post(decide))
        .route("/dev/mock-oauth/token", post(token))
        .route("/dev/mock-oauth/revoke", post(revoke))
        .with_state(provider)
        .route_layer(from_fn(reject_act_as))
        .layer(RequestBodyLimitLayer::new(BODY_LIMIT))
        .layer(SetResponseHeaderLayer::overriding(
            X_CONTENT_TYPE_OPTIONS,
            HeaderValue::from_static("nosniff"),
        ));
    Ok(Some(routes))
}

/// The query of the authorize request, and the same fields posted back by the decision form.
#[derive(Deserialize, Default)]
struct Authorize {
    response_type: Option<String>,
    client_id: Option<String>,
    redirect_uri: Option<String>,
    scope: Option<String>,
    state: Option<String>,
    code_challenge: Option<String>,
    code_challenge_method: Option<String>,
    decision: Option<String>,
}

/// `&`, `<`, `>`, `"`, and `'` as entities, for text and attribute values.
fn escape(text: &str) -> String {
    let mut out = String::with_capacity(text.len());
    for c in text.chars() {
        match c {
            '&' => out.push_str("&amp;"),
            '<' => out.push_str("&lt;"),
            '>' => out.push_str("&gt;"),
            '"' => out.push_str("&quot;"),
            '\'' => out.push_str("&#39;"),
            other => out.push(other),
        }
    }
    out
}

fn bad_request(why: &str) -> Response {
    (StatusCode::BAD_REQUEST, why.to_owned()).into_response()
}

impl Provider {
    /// A request from this app, back to this app's callback: anything else is refused, so even in
    /// development the page never redirects to an address it was not configured for.
    fn check(&self, request: &Authorize) -> Result<(), &'static str> {
        if request.client_id.as_deref() != Some(self.client_id.as_str()) {
            return Err("Unknown client_id.");
        }
        if request.redirect_uri.as_deref() != Some(self.callback.as_str()) {
            return Err("redirect_uri is not this server's OAuth callback.");
        }
        Ok(())
    }

    /// The callback with `pairs` added to its query.
    fn back(&self, pairs: &[(&str, &str)]) -> Response {
        let mut to = self.callback.clone();
        to.query_pairs_mut().extend_pairs(pairs);
        (StatusCode::SEE_OTHER, [(LOCATION, to.to_string())]).into_response()
    }

    /// The callback with `error` and the request's `state`, as RFC 6749 §4.1.2.1 answers a request
    /// whose client and redirect are valid.
    fn back_with_error(&self, error: &str, request: &Authorize) -> Response {
        let mut pairs = vec![("error", error)];
        if let Some(state) = request.state.as_deref() {
            pairs.push(("state", state));
        }
        self.back(&pairs)
    }
}

/// Only the authorization code flow is served: anything else is refused, as a real platform does.
fn is_code_flow(request: &Authorize) -> bool {
    request.response_type.as_deref() == Some("code")
}

/// One hidden field of the decision form, when the request had the value.
fn hidden(name: &str, value: Option<&str>) -> String {
    value.map_or_else(String::new, |v| {
        format!(
            "<input type=\"hidden\" name=\"{name}\" value=\"{}\">",
            escape(v)
        )
    })
}

/// `GET authorize`: the approval page.
async fn page(State(provider): Shared, Query(request): Query<Authorize>) -> Response {
    if let Err(why) = provider.check(&request) {
        return bad_request(why);
    }
    if !is_code_flow(&request) {
        return provider.back_with_error("unsupported_response_type", &request);
    }
    let scope = request
        .scope
        .as_deref()
        .map(|s| format!(" It asks for: <strong>{}</strong>.", escape(s)))
        .unwrap_or_default();
    let fields = [
        hidden("response_type", request.response_type.as_deref()),
        hidden("client_id", request.client_id.as_deref()),
        hidden("redirect_uri", request.redirect_uri.as_deref()),
        hidden("scope", request.scope.as_deref()),
        hidden("state", request.state.as_deref()),
        hidden("code_challenge", request.code_challenge.as_deref()),
        hidden(
            "code_challenge_method",
            request.code_challenge_method.as_deref(),
        ),
    ]
    .concat();
    let client = escape(&provider.client_id);
    let html = format!(
        "<!doctype html><html lang=\"en\"><head><meta charset=\"utf-8\">\
         <meta name=\"viewport\" content=\"width=device-width, initial-scale=1\">\
         <title>Mock OAuth</title>\
         <style>body{{font:16px system-ui,sans-serif;margin:3rem auto;max-width:28rem;padding:0 1rem}}\
         button{{font:inherit;padding:.6rem 1.2rem;margin-inline-end:.5rem;cursor:pointer}}\
         small{{color:#666}}</style></head><body><main>\
         <h1>Mock OAuth</h1>\
         <p>The app <strong>{client}</strong> asks to connect a mock account.{scope}</p>\
         <form method=\"post\" action=\"authorize\">{fields}\
         <button type=\"submit\" name=\"decision\" value=\"approve\">Approve</button>\
         <button type=\"submit\" name=\"decision\" value=\"deny\">Deny</button>\
         </form><p><small>Development only: this page stands in for a platform's sign-in.</small></p>\
         </main></body></html>"
    );
    let mut headers = HeaderMap::new();
    headers.insert(
        CONTENT_TYPE,
        HeaderValue::from_static("text/html; charset=utf-8"),
    );
    headers.insert(CONTENT_SECURITY_POLICY, provider.page_csp.clone());
    headers.insert(CACHE_CONTROL, HeaderValue::from_static("no-store"));
    headers.insert(REFERRER_POLICY, HeaderValue::from_static("no-referrer"));
    (headers, html).into_response()
}

/// `POST authorize`: the user's decision. The form's fields are checked again, so a tampered form
/// cannot send the code elsewhere.
async fn decide(State(provider): Shared, Form(request): Form<Authorize>) -> Response {
    if let Err(why) = provider.check(&request) {
        return bad_request(why);
    }
    if !is_code_flow(&request) {
        return provider.back_with_error("unsupported_response_type", &request);
    }
    if request.decision.as_deref() != Some("approve") {
        return provider.back_with_error("access_denied", &request);
    }
    let code = {
        let mut authorize = provider
            .base
            .join("authorize")
            .unwrap_or_else(|_| provider.base.clone());
        {
            let mut query = authorize.query_pairs_mut();
            query.append_pair("redirect_uri", provider.callback.as_str());
            if let Some(challenge) = &request.code_challenge {
                query.append_pair("code_challenge", challenge);
            }
            if let Some(method) = &request.code_challenge_method {
                query.append_pair("code_challenge_method", method);
            }
        }
        provider.core.approve(&authorize)
    };
    let mut pairs = vec![("code", code.as_str())];
    if let Some(state) = request.state.as_deref() {
        pairs.push(("state", state));
    }
    provider.back(&pairs)
}

fn form_of(body: &Bytes) -> Vec<(String, String)> {
    url::form_urlencoded::parse(body).into_owned().collect()
}

fn authorization(headers: &HeaderMap) -> Option<&str> {
    headers
        .get(axum::http::header::AUTHORIZATION)
        .and_then(|v| v.to_str().ok())
}

fn oauth_error((status, body): (u16, serde_json::Value)) -> Response {
    let status = StatusCode::from_u16(status).unwrap_or(StatusCode::INTERNAL_SERVER_ERROR);
    (status, [(CACHE_CONTROL, "no-store")], axum::Json(body)).into_response()
}

/// `POST token`: the code and refresh grants.
async fn token(State(provider): Shared, headers: HeaderMap, body: Bytes) -> Response {
    match provider
        .core
        .token(&form_of(&body), authorization(&headers))
    {
        Ok(tokens) => (
            StatusCode::OK,
            [(CACHE_CONTROL, "no-store")],
            axum::Json(tokens),
        )
            .into_response(),
        Err(error) => oauth_error(error),
    }
}

/// `POST revoke`.
async fn revoke(State(provider): Shared, headers: HeaderMap, body: Bytes) -> Response {
    match provider
        .core
        .revoke(&form_of(&body), authorization(&headers))
    {
        Ok(()) => StatusCode::OK.into_response(),
        Err(error) => oauth_error(error),
    }
}
