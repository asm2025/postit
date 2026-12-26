#![allow(clippy::unwrap_used)]

use std::path::PathBuf;
use std::time::Duration;

use postit_config::HttpSettings;
use postit_http::testkit::build_test_page_client;
use postit_http::{
    AddressPolicy, HttpError, PublicClient, StandardClient, agent_handles, build_client,
    build_public_client, build_web_pages_client, execute_public,
};
use reqwest::{Method, Url};

fn settings() -> HttpSettings {
    HttpSettings {
        connect_timeout: Duration::from_secs(1),
        request_timeout: Duration::from_secs(1),
        user_agent: "postit-http-test/0".to_string(),
        extra_ca_files: Vec::<PathBuf>::new(),
    }
}

fn get(url: &str) -> reqwest::Request {
    reqwest::Request::new(Method::GET, Url::parse(url).unwrap())
}

#[test]
fn handles_downcast_to_their_clients() {
    let standard = build_client(&settings()).unwrap();
    let user_hosts = build_public_client(&settings(), AddressPolicy::strict()).unwrap();
    let web_pages = build_web_pages_client(&settings()).unwrap();

    let handles = agent_handles(standard, user_hosts, web_pages);

    assert!(
        handles
            .default
            .as_any()
            .downcast_ref::<StandardClient>()
            .is_some()
    );
    assert!(
        handles
            .user_hosts
            .as_any()
            .downcast_ref::<PublicClient>()
            .is_some()
    );
    assert!(
        handles
            .web_pages
            .as_any()
            .downcast_ref::<PublicClient>()
            .is_some()
    );
}

#[tokio::test]
async fn web_pages_client_is_strict_and_enforces_the_page_url_rules() {
    let client = build_web_pages_client(&settings()).unwrap();
    assert!(!client.policy().allow_private);

    for url in [
        "ftp://example.com/file",
        "http://example.com:8443/page",
        "https://example.com:8080/page",
        "http://user:pass@example.com/page",
        "http://user@example.com/page",
    ] {
        let err = execute_public(&client, get(url)).await.unwrap_err();
        assert!(matches!(err, HttpError::Permanent(_)), "{url}: {err:?}");
    }
}

#[tokio::test]
async fn web_pages_client_refuses_loopback() {
    let client = build_web_pages_client(&settings()).unwrap();
    let err = execute_public(&client, get("http://127.0.0.1/page"))
        .await
        .unwrap_err();
    assert!(matches!(err, HttpError::AddressRejected { .. }), "{err:?}");
}

#[test]
fn only_page_clients_are_accepted_as_web_pages() {
    let plain = build_public_client(&settings(), AddressPolicy::strict()).unwrap();
    assert!(!plain.is_web_pages());
    let page = build_web_pages_client(&settings()).unwrap();
    assert!(page.is_web_pages());
    let test_page =
        build_test_page_client(&settings(), AddressPolicy::strict(), &[], false).unwrap();
    assert!(test_page.is_web_pages());
}

#[tokio::test]
async fn test_page_client_enforces_the_page_url_rules_when_asked() {
    let client = build_test_page_client(
        &settings(),
        AddressPolicy {
            allow_private: true,
        },
        &[],
        true,
    )
    .unwrap();
    let err = execute_public(&client, get("http://127.0.0.1:8443/page"))
        .await
        .unwrap_err();
    assert!(matches!(err, HttpError::Permanent(_)), "{err:?}");
    assert!(err.to_string().contains("default port"), "{err}");
}
