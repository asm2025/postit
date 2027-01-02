//! Public legal pages: operator Markdown rendered with localized chrome.

use askama::Template;
use axum::Router;
use axum::body::Body;
use axum::extract::State;
use axum::http::{HeaderMap, HeaderValue, StatusCode, header};
use axum::response::{IntoResponse, Response};
use axum::routing::get;
use postit_i18n::{Args, Locale, t};

use crate::error::ApiError;
use crate::legal::LegalKind;
use crate::middleware::reject_act_as;
use crate::preconditions::{content_etag, if_none_match};
use crate::settings::ApiSettings;
use crate::state::AppState;

/// The policy of every legal page: no script, no image, no frame, no form, no base.
pub const LEGAL_CSP: &str = "default-src 'none'; style-src 'unsafe-inline'; frame-ancestors 'none'; base-uri 'none'; form-action 'none'";

/// How long a rendered legal page may be cached.
const LEGAL_CACHE_CONTROL: &str = "public, max-age=300";

/// A sibling entry in the legal pages navigation.
struct NavItem {
    label: String,
    /// Relative to the current page, so a server under a base path keeps it.
    href: &'static str,
    current: bool,
}

#[derive(Template)]
#[template(path = "legal_page.html")]
struct LegalPageTemplate {
    lang: &'static str,
    dir: &'static str,
    title: String,
    nav_label: String,
    nav: Vec<NavItem>,
    body_html: String,
}

#[derive(Template)]
#[template(path = "legal_not_found.html")]
struct LegalNotFoundTemplate {
    lang: &'static str,
    dir: &'static str,
    title: String,
    body: String,
}

fn msg(locale: Locale, id: &str) -> String {
    t(locale, id, &Args::new())
}

/// The public `/legal/*` routes, outside `/api/v1`, with no auth extractor.
pub fn legal_router(settings: &ApiSettings) -> Router<AppState> {
    crate::router::with_limits(
        Router::new()
            .route("/legal/privacy", get(privacy))
            .route("/legal/terms", get(terms))
            .route("/legal/data-deletion", get(data_deletion))
            // No auth extractor here: the header is refused before anything is rendered.
            .route_layer(axum::middleware::from_fn(reject_act_as)),
        settings.body_limit,
        settings.request_timeout,
    )
}

/// `GET /legal/privacy`.
pub async fn privacy(State(state): State<AppState>, headers: HeaderMap) -> Response {
    serve(&state, &headers, LegalKind::Privacy)
}

/// `GET /legal/terms`.
pub async fn terms(State(state): State<AppState>, headers: HeaderMap) -> Response {
    serve(&state, &headers, LegalKind::Terms)
}

/// `GET /legal/data-deletion`.
pub async fn data_deletion(State(state): State<AppState>, headers: HeaderMap) -> Response {
    serve(&state, &headers, LegalKind::DataDeletion)
}

fn locale(headers: &HeaderMap) -> Locale {
    let accept = headers
        .get(header::ACCEPT_LANGUAGE)
        .and_then(|value| value.to_str().ok());
    postit_i18n::negotiate(accept)
}

fn serve(state: &AppState, headers: &HeaderMap, kind: LegalKind) -> Response {
    let l = locale(headers);
    let Some(body_html) = state.legal.html(kind) else {
        let template = LegalNotFoundTemplate {
            lang: l.tag(),
            dir: l.dir(),
            title: msg(l, "legal-not-found-title"),
            body: msg(l, "legal-not-found-body"),
        };
        let html = match template.render() {
            Ok(html) => html,
            Err(err) => return ApiError::internal(&err).into_response(),
        };
        let mut response = (StatusCode::NOT_FOUND, html).into_response();
        let out = response.headers_mut();
        out.insert(
            header::CONTENT_TYPE,
            HeaderValue::from_static("text/html; charset=utf-8"),
        );
        out.insert(
            header::CONTENT_SECURITY_POLICY,
            HeaderValue::from_static(LEGAL_CSP),
        );
        out.insert(header::X_FRAME_OPTIONS, HeaderValue::from_static("DENY"));
        out.insert(header::VARY, HeaderValue::from_static("Accept-Language"));
        out.insert(header::CACHE_CONTROL, HeaderValue::from_static("no-store"));
        out.insert(
            header::REFERRER_POLICY,
            HeaderValue::from_static("no-referrer"),
        );
        return response;
    };

    let nav = LegalKind::ALL
        .into_iter()
        .filter(|page| state.legal.html(*page).is_some())
        .map(|page| NavItem {
            label: msg(l, page.title_key()),
            href: page.slug(),
            current: page == kind,
        })
        .collect();
    let template = LegalPageTemplate {
        lang: l.tag(),
        dir: l.dir(),
        title: msg(l, kind.title_key()),
        nav_label: msg(l, "legal-nav-label"),
        nav,
        body_html: body_html.to_owned(),
    };
    let html = match template.render() {
        Ok(html) => html,
        Err(err) => return ApiError::internal(&err).into_response(),
    };

    let etag = content_etag(html.as_bytes());
    let not_modified = if_none_match(headers, &etag);
    let mut response = if not_modified {
        let mut response = Response::new(Body::empty());
        *response.status_mut() = StatusCode::NOT_MODIFIED;
        response
    } else {
        (StatusCode::OK, html).into_response()
    };
    let out = response.headers_mut();
    if !not_modified {
        out.insert(
            header::CONTENT_TYPE,
            HeaderValue::from_static("text/html; charset=utf-8"),
        );
    }
    out.insert(header::ETAG, etag);
    out.insert(
        header::CACHE_CONTROL,
        HeaderValue::from_static(LEGAL_CACHE_CONTROL),
    );
    out.insert(header::VARY, HeaderValue::from_static("Accept-Language"));
    out.insert(
        header::CONTENT_SECURITY_POLICY,
        HeaderValue::from_static(LEGAL_CSP),
    );
    out.insert(header::X_FRAME_OPTIONS, HeaderValue::from_static("DENY"));
    out.insert(
        header::REFERRER_POLICY,
        HeaderValue::from_static("no-referrer"),
    );
    response
}
