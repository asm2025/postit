use axum::Router;
use axum::body::Body;
use axum::http::{Request, StatusCode, header};
use axum::routing::get;
use http_body_util::BodyExt;
use postit_server::web::{WebConfig, dispatch, router};
use tower::ServiceExt;

fn site() -> tempfile::TempDir {
    let dir = tempfile::tempdir().unwrap_or_else(|e| unreachable!("tempdir: {e}"));
    std::fs::write(dir.path().join("index.html"), "<html>app</html>").unwrap_or_default();
    std::fs::create_dir(dir.path().join("assets")).unwrap_or_default();
    std::fs::write(dir.path().join("assets/app-abc123.js"), "console.log(1)").unwrap_or_default();
    // Vite copies public/config.json into the build; the server must ignore it.
    std::fs::write(
        dir.path().join("config.json"),
        r#"{"API_BASE_URL":"stale"}"#,
    )
    .unwrap_or_default();
    dir
}

fn cfg() -> WebConfig {
    WebConfig {
        api_base_url: "https://postit.local:44310".to_string(),
        env: "development",
        content_security_policy: "default-src 'self'; frame-ancestors 'none'".to_string(),
    }
}

async fn get_path(app: &Router, path: &str) -> (StatusCode, axum::http::HeaderMap, String) {
    let res = app
        .clone()
        .oneshot(
            Request::get(path)
                .body(Body::empty())
                .unwrap_or_else(|e| unreachable!("{e}")),
        )
        .await
        .unwrap_or_else(|e| unreachable!("{e}"));
    let (parts, body) = res.into_parts();
    let bytes = body
        .collect()
        .await
        .map_or_default(http_body_util::Collected::to_bytes);
    (
        parts.status,
        parts.headers,
        String::from_utf8_lossy(&bytes).into_owned(),
    )
}

#[tokio::test]
async fn deep_links_fall_back_to_index_html_with_no_cache() {
    let dir = site();
    let app = router(dir.path(), cfg());
    for path in ["/", "/users/abc", "/auth/callback?code=x&state=y"] {
        let (status, headers, body) = get_path(&app, path).await;
        assert_eq!(status, StatusCode::OK, "{path}");
        assert_eq!(body, "<html>app</html>", "{path}");
        assert_eq!(headers[header::CACHE_CONTROL], "no-cache", "{path}");
        assert!(headers.contains_key("x-request-id"), "{path}");
    }
}

#[tokio::test]
async fn hashed_assets_are_immutable_and_missing_assets_are_404() {
    let dir = site();
    let app = router(dir.path(), cfg());
    let (status, headers, body) = get_path(&app, "/assets/app-abc123.js").await;
    assert_eq!(status, StatusCode::OK);
    assert_eq!(body, "console.log(1)");
    assert_eq!(
        headers[header::CACHE_CONTROL],
        "public, max-age=31536000, immutable"
    );
    let (status, headers, body) = get_path(&app, "/assets/missing.js").await;
    assert_eq!(status, StatusCode::NOT_FOUND);
    assert!(!body.contains("<html>"));
    assert_eq!(headers[header::CACHE_CONTROL], "no-cache");
}

#[tokio::test]
async fn config_json_is_generated_not_read_from_root() {
    let dir = site();
    let app = router(dir.path(), cfg());
    let (status, headers, body) = get_path(&app, "/config.json").await;
    assert_eq!(status, StatusCode::OK);
    assert_eq!(headers[header::CACHE_CONTROL], "no-cache");
    let v: serde_json::Value = serde_json::from_str(&body).unwrap_or_default();
    assert_eq!(
        v,
        serde_json::json!({"API_BASE_URL": "https://postit.local:44310", "ENV": "development"})
    );
}

#[tokio::test]
async fn reserved_prefixes_never_get_the_spa_fallback() {
    let dir = site();
    let app = router(dir.path(), cfg());
    for path in [
        "/api/v1/nope",
        "/api",
        "/dev/mock-oauth/authorize",
        "/docs/x",
        "/health",
        "/ready",
        "/public/media/x",
        "/legal",
        "/legal/privacy",
    ] {
        let (status, _, body) = get_path(&app, path).await;
        assert_eq!(status, StatusCode::NOT_FOUND, "{path}");
        assert!(!body.contains("<html>"), "{path}");
    }
}

#[tokio::test]
async fn dispatch_sends_reserved_paths_to_the_api_router() {
    let dir = site();
    let api = Router::new()
        .route("/health", get(|| async { "ok" }))
        .route("/legal/privacy", get(|| async { "privacy" }))
        .fallback(|| async {
            (
                StatusCode::NOT_FOUND,
                [(header::CONTENT_TYPE, "application/problem+json")],
                r#"{"code":"not_found"}"#,
            )
        });
    let app = dispatch(api, router(dir.path(), cfg()));
    let (status, _, body) = get_path(&app, "/health").await;
    assert_eq!((status, body.as_str()), (StatusCode::OK, "ok"));
    let (status, _, body) = get_path(&app, "/legal/privacy").await;
    assert_eq!((status, body.as_str()), (StatusCode::OK, "privacy"));
    for path in ["/api/v1/nope", "/dev/mock-oauth/authorize", "/legal"] {
        let (status, headers, _) = get_path(&app, path).await;
        assert_eq!(status, StatusCode::NOT_FOUND, "{path}");
        assert_eq!(
            headers[header::CONTENT_TYPE],
            "application/problem+json",
            "{path}"
        );
    }
    let (status, _, body) = get_path(&app, "/users/1").await;
    assert_eq!(
        (status, body.as_str()),
        (StatusCode::OK, "<html>app</html>")
    );
}

fn header(headers: &axum::http::HeaderMap, name: &str) -> Option<String> {
    headers
        .get(name)
        .and_then(|v| v.to_str().ok())
        .map(str::to_owned)
}

#[tokio::test]
async fn every_web_response_carries_the_security_headers() {
    let dir = site();
    let app = router(dir.path(), cfg());
    for path in [
        "/",
        "/users/abc",
        "/assets/app-abc123.js",
        "/config.json",
        "/assets/missing.js",
    ] {
        let (_, headers, _) = get_path(&app, path).await;
        assert_eq!(
            header(&headers, "content-security-policy").as_deref(),
            Some("default-src 'self'; frame-ancestors 'none'"),
            "{path}"
        );
        assert_eq!(
            header(&headers, "x-content-type-options").as_deref(),
            Some("nosniff"),
            "{path}"
        );
        assert_eq!(
            header(&headers, "x-frame-options").as_deref(),
            Some("DENY"),
            "{path}"
        );
        assert_eq!(
            header(&headers, "referrer-policy").as_deref(),
            Some("strict-origin-when-cross-origin"),
            "{path}"
        );
    }
}

#[tokio::test]
async fn dispatch_keeps_api_and_web_headers_apart() {
    let dir = site();
    let api = Router::new().route("/api/v1/x", get(|| async { "api" }));
    let app = dispatch(api, router(dir.path(), cfg()));
    let (_, web, _) = get_path(&app, "/deep/link").await;
    assert!(header(&web, "content-security-policy").is_some());
    let (_, api, _) = get_path(&app, "/api/v1/x").await;
    assert!(header(&api, "content-security-policy").is_none());
}

#[test]
fn default_csp_allows_only_the_api_and_issuer_origins_and_no_framing() {
    let issuer =
        url::Url::parse("https://auth.postit.com/realms/x").unwrap_or_else(|e| unreachable!("{e}"));
    let csp = postit_server::web::default_csp("https://api.postit.com/", &issuer, None);
    assert!(
        csp.contains("connect-src 'self' https://api.postit.com https://auth.postit.com;"),
        "{csp}"
    );
    assert!(csp.contains("frame-src 'none'"), "{csp}");
    assert!(csp.contains("frame-ancestors 'none'"), "{csp}");
    assert!(csp.contains("script-src 'self';"), "{csp}");
    assert!(!csp.contains("/realms"), "origins only: {csp}");
}

#[test]
fn csp_allows_same_origin_workers() {
    let issuer =
        url::Url::parse("https://auth.postit.com/realms/x").unwrap_or_else(|e| unreachable!("{e}"));
    let csp = postit_server::web::default_csp("https://api.postit.com/", &issuer, None);
    assert!(csp.contains("worker-src 'self';"), "{csp}");
}

#[tokio::test]
async fn service_worker_is_served_as_javascript_with_no_cache() {
    let dir = site();
    std::fs::write(
        dir.path().join("sw.js"),
        "self.addEventListener('push', () => {})",
    )
    .unwrap_or_default();
    let app = router(dir.path(), cfg());
    let (status, headers, body) = get_path(&app, "/sw.js").await;
    assert_eq!(status, StatusCode::OK);
    let content_type = header(&headers, "content-type").unwrap_or_default();
    assert!(
        content_type.contains("javascript"),
        "content type: {content_type}"
    );
    assert_eq!(headers[header::CACHE_CONTROL], "no-cache");
    assert!(
        body.contains("addEventListener"),
        "not the index.html fallback: {body}"
    );
    assert_ne!(body, "<html>app</html>");
}

#[test]
fn web_csp_lists_media_origin() {
    let issuer =
        url::Url::parse("https://auth.postit.com/realms/x").unwrap_or_else(|e| unreachable!("{e}"));
    let media = url::Url::parse("https://media.example/").unwrap_or_else(|e| unreachable!("{e}"));
    let csp = postit_server::web::default_csp("https://api.postit.com/", &issuer, Some(&media));
    assert!(
        csp.contains("img-src 'self' data: https://media.example;"),
        "{csp}"
    );
    assert!(
        csp.contains("media-src 'self' https://media.example;"),
        "{csp}"
    );
    // Without a separate media origin the policy stays as before, plus a same-origin media-src.
    let plain = postit_server::web::default_csp("https://api.postit.com/", &issuer, None);
    assert!(plain.contains("img-src 'self' data:;"), "{plain}");
    assert!(plain.contains("media-src 'self';"), "{plain}");
}

#[test]
fn media_origin_is_listed_only_when_it_differs_from_the_web_origin() {
    let parse = |s: &str| url::Url::parse(s).unwrap_or_else(|e| unreachable!("{e}"));
    let web = parse("https://app.postit.com/");
    assert_eq!(
        postit_server::web::separate_media_origin(&parse("https://app.postit.com/media/"), &web),
        None
    );
    assert_eq!(
        postit_server::web::separate_media_origin(&parse("https://media.example/x"), &web),
        Some(parse("https://media.example/"))
    );
}
