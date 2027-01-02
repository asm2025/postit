//! Public legal pages: rendered Markdown, headers, caching, security, and startup loading.

use axum::body::Body;
use axum::http::{HeaderName, Method, Request, StatusCode, header};
use postit_api::legal::{LegalKind, LegalPages, MAX_LEGAL_MARKDOWN_BYTES};
use postit_api::testkit::{TestApp, TestResponse};
use postit_config::LegalSettings;
use sqlx::PgPool;
use uuid::Uuid;

const CSP: &str = "default-src 'none'; style-src 'unsafe-inline'; frame-ancestors 'none'; base-uri 'none'; form-action 'none'";

const PRIVACY_MARKDOWN: &str = r#"## Data we collect

We collect account details and content.

| Item | Alignment |
| :--- | ---: |
| Name | Right |

<table>
<tr><td style="text-align: center; position: fixed">raw cell</td></tr>
</table>

<script>alert(1)</script>

<style>body { display: none }</style>

<form><input name="x"></form>

<iframe src="https://evil.example"></iframe>

<img src=x onerror="alert(2)">

<a href="javascript:alert(3)">bad</a>

<a href="data:text/html,<b>x</b>">data link</a>

<a href="https://example.com">good</a>

<!-- comment-note -->
"#;

const TERMS_MARKDOWN: &str = "## Use of the service\n\nUse your own accounts.\n";

fn header_value(res: &TestResponse, name: HeaderName) -> String {
    res.headers
        .get(name)
        .and_then(|value| value.to_str().ok())
        .unwrap_or_default()
        .to_owned()
}

fn body_text(res: &TestResponse) -> String {
    String::from_utf8_lossy(&res.bytes).into_owned()
}

fn squash_whitespace(text: &str) -> String {
    text.chars().filter(|c| !c.is_whitespace()).collect()
}

fn assert_page_security_headers(res: &TestResponse) {
    assert_eq!(
        header_value(res, header::CONTENT_TYPE),
        "text/html; charset=utf-8"
    );
    assert_eq!(header_value(res, header::CONTENT_SECURITY_POLICY), CSP);
    assert_eq!(header_value(res, header::X_FRAME_OPTIONS), "DENY");
    assert_eq!(header_value(res, header::REFERRER_POLICY), "no-referrer");
    assert_eq!(header_value(res, header::VARY), "Accept-Language");
}

fn legal_with(privacy: Option<&str>, terms: Option<&str>, deletion: Option<&str>) -> LegalPages {
    LegalPages::from_markdown(privacy, terms, deletion)
        .unwrap_or_else(|err| unreachable!("legal pages should load: {err}"))
}

#[sqlx::test(migrations = "../data/migrations")]
async fn unconfigured_legal_pages_return_404_and_false_in_auth_config(pool: PgPool) {
    let app = TestApp::start(pool).await;
    for path in ["/legal/privacy", "/legal/terms", "/legal/data-deletion"] {
        let res = app.call(Method::GET, path, None, None).await;
        assert_eq!(res.status, StatusCode::NOT_FOUND, "{path}");
        assert_page_security_headers(&res);
        assert_eq!(header_value(&res, header::CACHE_CONTROL), "no-store");
        assert!(
            body_text(&res).contains("Page not available"),
            "{path}: {}",
            body_text(&res)
        );
    }
    let config = app
        .call(Method::GET, "/api/v1/auth/config", None, None)
        .await;
    assert_eq!(config.status, StatusCode::OK);
    assert_eq!(
        config.body["legal"],
        serde_json::json!({ "privacy": false, "terms": false, "data_deletion": false })
    );
}

#[sqlx::test(migrations = "../data/migrations")]
async fn configured_pages_render_markdown_strip_xss_and_expose_nav(pool: PgPool) {
    let legal = legal_with(Some(PRIVACY_MARKDOWN), Some(TERMS_MARKDOWN), None);
    let app = TestApp::start_with_legal(pool, legal).await;

    let res = app.call(Method::GET, "/legal/privacy", None, None).await;
    assert_eq!(res.status, StatusCode::OK);
    assert_page_security_headers(&res);
    assert_eq!(
        header_value(&res, header::CACHE_CONTROL),
        "public, max-age=300"
    );
    assert_ne!(header_value(&res, header::ETAG), "");

    let html = body_text(&res);
    let lower = html.to_lowercase();
    assert!(!lower.contains("noindex"), "legal pages must be indexable");
    assert_eq!(
        html.matches("<h1").count(),
        1,
        "the localized title is the only h1: {html}"
    );
    assert!(html.contains("Privacy policy"));
    assert!(html.contains("<h2>Data we collect</h2>"));
    assert!(html.contains("We collect account details and content."));

    let compact = squash_whitespace(&html);
    assert!(compact.contains("<table>"), "{html}");
    assert!(compact.contains("text-align:right"), "{html}");
    assert!(compact.contains("text-align:center"), "{html}");
    assert!(!compact.contains("position"), "{html}");
    assert!(!compact.contains("fixed"), "{html}");

    for forbidden in [
        "<script",
        "<form",
        "<input",
        "<iframe",
        "<img",
        "onerror",
        "javascript:",
        "data:",
        "display: none",
        "comment-note",
    ] {
        assert!(
            !lower.contains(forbidden),
            "{forbidden} survived sanitization: {html}"
        );
    }
    assert!(html.contains("rel=\"noopener noreferrer\""), "{html}");
    assert!(html.contains("href=\"https://example.com\""), "{html}");

    assert!(
        html.contains("href=\"privacy\" aria-current=\"page\""),
        "{html}"
    );
    assert!(html.contains("href=\"terms\""), "{html}");
    assert!(!html.contains("href=\"data-deletion\""), "{html}");
    assert!(
        !html.contains("href=\"/"),
        "nav links must stay relative, so a server under a base path keeps it: {html}"
    );

    let missing = app
        .call(Method::GET, "/legal/data-deletion", None, None)
        .await;
    assert_eq!(missing.status, StatusCode::NOT_FOUND);
    assert_eq!(header_value(&missing, header::CACHE_CONTROL), "no-store");

    let config = app
        .call(Method::GET, "/api/v1/auth/config", None, None)
        .await;
    assert_eq!(config.status, StatusCode::OK);
    assert_eq!(
        config.body["legal"],
        serde_json::json!({ "privacy": true, "terms": true, "data_deletion": false })
    );
}

#[sqlx::test(migrations = "../data/migrations")]
async fn if_none_match_returns_304_with_etag_and_cache_headers(pool: PgPool) {
    let legal = legal_with(Some(PRIVACY_MARKDOWN), None, None);
    let app = TestApp::start_with_legal(pool, legal).await;
    let first = app.call(Method::GET, "/legal/privacy", None, None).await;
    assert_eq!(first.status, StatusCode::OK);
    let etag = header_value(&first, header::ETAG);
    assert_ne!(etag, "");

    for candidate in [etag.clone(), format!("W/{etag}")] {
        let req = Request::builder()
            .method(Method::GET)
            .uri("/legal/privacy")
            .header(header::IF_NONE_MATCH, &candidate)
            .body(Body::empty())
            .unwrap_or_else(|err| unreachable!("request: {err}"));
        let res = app.send(req).await;
        assert_eq!(res.status, StatusCode::NOT_MODIFIED, "{candidate}");
        assert!(res.bytes.is_empty(), "304 must have an empty body");
        assert_eq!(header_value(&res, header::ETAG), etag);
        assert_eq!(
            header_value(&res, header::CACHE_CONTROL),
            "public, max-age=300"
        );
        assert_eq!(header_value(&res, header::VARY), "Accept-Language");
        assert_eq!(header_value(&res, header::CONTENT_SECURITY_POLICY), CSP);
    }
}

#[sqlx::test(migrations = "../data/migrations")]
async fn act_as_header_is_rejected_on_legal_routes(pool: PgPool) {
    let app = TestApp::start(pool).await;
    let req = Request::builder()
        .method(Method::GET)
        .uri("/legal/privacy")
        .header("x-postit-act-as", Uuid::now_v7().to_string())
        .body(Body::empty())
        .unwrap_or_else(|err| unreachable!("request: {err}"));
    let res = app.send(req).await;
    assert_eq!(res.status, StatusCode::FORBIDDEN);
    assert_eq!(res.body["code"], "owner_only");
    assert_eq!(header_value(&res, header::CACHE_CONTROL), "no-store");
}

#[test]
fn load_rejects_missing_oversized_and_invalid_utf8_files() {
    let dir = tempfile::tempdir().unwrap_or_else(|err| unreachable!("temp dir: {err}"));

    let missing = LegalSettings {
        privacy_path: Some(dir.path().join("missing.md")),
        terms_path: None,
        data_deletion_path: None,
    };
    let err = match LegalPages::load(&missing) {
        Ok(_) => unreachable!("a missing legal file must fail"),
        Err(err) => err.to_string(),
    };
    assert!(err.contains("legal.privacy_path"), "{err}");

    let oversized_path = dir.path().join("oversized.md");
    std::fs::write(&oversized_path, vec![b'a'; MAX_LEGAL_MARKDOWN_BYTES + 1])
        .unwrap_or_else(|err| unreachable!("write oversized: {err}"));
    let oversized = LegalSettings {
        privacy_path: Some(oversized_path),
        terms_path: None,
        data_deletion_path: None,
    };
    let err = match LegalPages::load(&oversized) {
        Ok(_) => unreachable!("an oversized legal file must fail"),
        Err(err) => err.to_string(),
    };
    assert!(err.contains("legal.privacy_path"), "{err}");
    assert!(err.contains(&MAX_LEGAL_MARKDOWN_BYTES.to_string()), "{err}");

    let invalid_path = dir.path().join("invalid.md");
    std::fs::write(&invalid_path, [0xff_u8, 0xfe, 0xfd])
        .unwrap_or_else(|err| unreachable!("write invalid: {err}"));
    let invalid = LegalSettings {
        privacy_path: Some(invalid_path),
        terms_path: None,
        data_deletion_path: None,
    };
    let err = match LegalPages::load(&invalid) {
        Ok(_) => unreachable!("an invalid UTF-8 legal file must fail"),
        Err(err) => err.to_string(),
    };
    assert!(err.contains("legal.privacy_path"), "{err}");

    let exact_path = dir.path().join("exact.md");
    std::fs::write(&exact_path, vec![b'a'; MAX_LEGAL_MARKDOWN_BYTES])
        .unwrap_or_else(|err| unreachable!("write exact: {err}"));
    let exact = LegalSettings {
        privacy_path: Some(exact_path),
        terms_path: None,
        data_deletion_path: None,
    };
    let pages = match LegalPages::load(&exact) {
        Ok(pages) => pages,
        Err(err) => unreachable!("a file at the exact limit must load: {err}"),
    };
    assert!(pages.html(LegalKind::Privacy).is_some());
    assert!(pages.html(LegalKind::Terms).is_none());
}

#[test]
fn load_ignores_a_leading_byte_order_mark() {
    let dir = tempfile::tempdir().unwrap_or_else(|err| unreachable!("temp dir: {err}"));
    let path = dir.path().join("bom.md");
    std::fs::write(&path, "\u{feff}## First heading\n\nText.\n")
        .unwrap_or_else(|err| unreachable!("write bom: {err}"));
    let settings = LegalSettings {
        privacy_path: Some(path),
        terms_path: None,
        data_deletion_path: None,
    };
    let pages = LegalPages::load(&settings)
        .unwrap_or_else(|err| unreachable!("a file with a BOM must load: {err}"));
    let html = pages.html(LegalKind::Privacy).unwrap_or_default();
    assert!(html.starts_with("<h2>First heading</h2>"), "{html}");
}

#[test]
fn auth_config_schema_keeps_legal_optional() {
    let spec = serde_json::to_value(postit_api::openapi::openapi()).unwrap_or_default();
    let schemas = &spec["components"]["schemas"];
    let auth = &schemas["AuthConfigDto"];
    assert!(auth["properties"].get("legal").is_some());
    let required_contains_legal = auth["required"]
        .as_array()
        .is_some_and(|required| required.iter().any(|item| item == "legal"));
    assert!(!required_contains_legal, "legal must stay optional");
    assert!(schemas.get("LegalPagesDto").is_some());
}
