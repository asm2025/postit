//! The mock OAuth provider's rules without a server: what the token and revoke endpoints accept.
#![cfg(feature = "mock-oauth")]
#![allow(clippy::unwrap_used, clippy::expect_used)]

use base64::Engine as _;
use base64::engine::general_purpose::{STANDARD, URL_SAFE_NO_PAD};
use emixcrypto::HashAlgorithm as _;
use postit_agent_kit::mock_oauth::{MockOAuthCore, OAuthFailure};
use serde_json::Value;
use url::Url;

const CALLBACK: &str = "https://postit.local/api/v1/platforms/mock_oauth/oauth/callback";

fn form(pairs: &[(&str, &str)]) -> Vec<(String, String)> {
    pairs
        .iter()
        .map(|(k, v)| ((*k).to_owned(), (*v).to_owned()))
        .collect()
}

fn challenge_of(verifier: &str) -> String {
    let digest = emixcrypto::Sha256Hash::new()
        .compute_hash_bytes(verifier.as_bytes())
        .unwrap();
    URL_SAFE_NO_PAD.encode(digest)
}

fn authorize_url(verifier: &str) -> Url {
    let mut url = Url::parse("https://postit.local/dev/mock-oauth/authorize").unwrap();
    url.query_pairs_mut()
        .append_pair("client_id", "postit-dev")
        .append_pair("redirect_uri", CALLBACK)
        .append_pair("code_challenge", &challenge_of(verifier))
        .append_pair("code_challenge_method", "S256")
        .append_pair("state", "s1");
    url
}

fn exchange(code: &str, verifier: &str, redirect: &str) -> Vec<(String, String)> {
    form(&[
        ("grant_type", "authorization_code"),
        ("code", code),
        ("code_verifier", verifier),
        ("redirect_uri", redirect),
    ])
}

fn basic(id: &str, secret: &str) -> String {
    format!("Basic {}", STANDARD.encode(format!("{id}:{secret}")))
}

fn error_of(result: Result<Value, (u16, Value)>) -> (u16, String) {
    let (status, body) = result.unwrap_err();
    (status, body["error"].as_str().unwrap().to_owned())
}

#[test]
fn an_approved_code_is_accepted_once() {
    let provider = MockOAuthCore::new();
    let code = provider.approve(&authorize_url("verifier-1"));
    let body = exchange(&code, "verifier-1", CALLBACK);
    let tokens = provider.token(&body, None).unwrap();
    assert_eq!(tokens["token_type"], "Bearer");
    assert!(
        tokens["access_token"]
            .as_str()
            .unwrap()
            .starts_with("access-")
    );
    assert!(tokens["refresh_token"].is_string());
    assert_eq!(
        error_of(provider.token(&body, None)),
        (400, "invalid_grant".to_owned())
    );
}

#[test]
fn a_code_is_bound_to_its_pkce_verifier_and_redirect_uri() {
    let provider = MockOAuthCore::new();
    let wrong_verifier = provider.approve(&authorize_url("verifier-1"));
    assert_eq!(
        error_of(provider.token(&exchange(&wrong_verifier, "other", CALLBACK), None)),
        (400, "invalid_grant".to_owned())
    );
    let wrong_redirect = provider.approve(&authorize_url("verifier-1"));
    assert_eq!(
        error_of(provider.token(
            &exchange(&wrong_redirect, "verifier-1", "https://evil.example/cb"),
            None
        )),
        (400, "invalid_grant".to_owned())
    );
}

#[test]
fn a_client_that_is_not_the_configured_one_gets_invalid_client() {
    let provider = MockOAuthCore::new();
    provider.set_client("postit-dev", "s3cret");
    let code = provider.approve(&authorize_url("v"));
    let body = exchange(&code, "v", CALLBACK);
    assert_eq!(
        error_of(provider.token(&body, None)),
        (401, "invalid_client".to_owned())
    );
    assert_eq!(
        error_of(provider.token(&body, Some(&basic("postit-dev", "wrong")))),
        (401, "invalid_client".to_owned())
    );
    // The refused tries did not use the code up.
    assert!(
        provider
            .token(&body, Some(&basic("postit-dev", "s3cret")))
            .is_ok()
    );
}

#[test]
fn the_client_may_come_in_the_body_instead_of_basic() {
    let provider = MockOAuthCore::new();
    provider.set_client("postit-dev", "s3cret");
    let code = provider.approve(&authorize_url("v"));
    let mut body = exchange(&code, "v", CALLBACK);
    body.push(("client_id".to_owned(), "postit-dev".to_owned()));
    body.push(("client_secret".to_owned(), "s3cret".to_owned()));
    assert!(provider.token(&body, None).is_ok());
}

#[test]
fn lenient_by_default_it_accepts_a_code_it_never_issued_and_a_missing_one() {
    let provider = MockOAuthCore::new();
    assert!(
        provider
            .token(
                &form(&[("grant_type", "authorization_code"), ("code", "made-up")]),
                None
            )
            .is_ok()
    );
    assert!(
        provider
            .token(&form(&[("grant_type", "authorization_code")]), None)
            .is_ok()
    );
}

#[test]
fn an_approval_never_reuses_the_name_of_an_unissued_code_already_exchanged() {
    let provider = MockOAuthCore::new();
    let unissued = form(&[("grant_type", "authorization_code"), ("code", "code-1")]);
    assert!(provider.token(&unissued, None).is_ok());
    let code = provider.approve(&authorize_url("v"));
    assert_ne!(code, "code-1");
    assert!(
        provider
            .token(&exchange(&code, "v", CALLBACK), None)
            .is_ok()
    );
}

#[test]
fn strict_codes_refuse_a_code_it_never_issued_and_a_missing_one() {
    let provider = MockOAuthCore::new();
    provider.set_strict_codes(true);
    assert_eq!(
        error_of(provider.token(
            &form(&[("grant_type", "authorization_code"), ("code", "made-up")]),
            None
        )),
        (400, "invalid_grant".to_owned())
    );
    assert_eq!(
        error_of(provider.token(&form(&[("grant_type", "authorization_code")]), None)),
        (400, "invalid_grant".to_owned())
    );
    // An issued code still works.
    let code = provider.approve(&authorize_url("v"));
    assert!(
        provider
            .token(&exchange(&code, "v", CALLBACK), None)
            .is_ok()
    );
}

#[test]
fn strict_codes_still_accept_a_refresh_token_from_before_a_restart() {
    let provider = MockOAuthCore::new();
    provider.set_strict_codes(true);
    let refreshed = provider
        .token(
            &form(&[
                ("grant_type", "refresh_token"),
                ("refresh_token", "refresh-from-the-last-run"),
            ]),
            None,
        )
        .unwrap();
    assert!(refreshed["access_token"].is_string());
    // No rotation: the presented token stays.
    assert_eq!(refreshed["refresh_token"], "refresh-from-the-last-run");
}

#[test]
fn a_queued_failure_answers_the_next_token_request_only() {
    let provider = MockOAuthCore::new();
    provider.fail_next(OAuthFailure::ServerError);
    let refresh = form(&[("grant_type", "refresh_token"), ("refresh_token", "r")]);
    assert_eq!(
        error_of(provider.token(&refresh, None)),
        (500, "server_error".to_owned())
    );
    assert!(provider.token(&refresh, None).is_ok());
    assert_eq!(provider.token_requests(), 2);
}

#[test]
fn revoke_records_a_hash_never_the_token_and_checks_the_client() {
    let provider = MockOAuthCore::new();
    provider.set_client("postit-dev", "s3cret");
    let body = form(&[("token", "refresh-7")]);
    assert_eq!(
        provider.revoke(&body, None).unwrap_err().0,
        401,
        "a client that does not present itself is refused"
    );
    provider
        .revoke(&body, Some(&basic("postit-dev", "s3cret")))
        .unwrap();
    let revoked = provider.revoked();
    assert_eq!(revoked.len(), 1);
    assert_eq!(revoked[0].len(), 64);
    assert!(!revoked[0].contains("refresh-7"));
}

#[test]
fn an_unsupported_grant_type_is_refused() {
    let provider = MockOAuthCore::new();
    assert_eq!(
        error_of(provider.token(&form(&[("grant_type", "password")]), None)),
        (400, "unsupported_grant_type".to_owned())
    );
}

#[test]
fn a_long_running_provider_forgets_its_oldest_codes_and_revoked_hashes() {
    let core = MockOAuthCore::new();
    core.set_strict_codes(true);
    let first = core.approve(&authorize_url("v-first"));
    let mut last = String::new();
    for _ in 0..MockOAuthCore::REMEMBERED {
        last = core.approve(&authorize_url("v-last"));
    }
    // Every code is new, however many came before.
    assert_ne!(first, last);
    // The oldest was forgotten: under strict codes it is unknown now.
    assert_eq!(
        error_of(core.token(&exchange(&first, "v-first", CALLBACK), None)),
        (400, "invalid_grant".to_owned())
    );
    assert!(
        core.token(&exchange(&last, "v-last", CALLBACK), None)
            .is_ok()
    );

    for n in 0..=MockOAuthCore::REMEMBERED {
        core.revoke(&form(&[("token", &format!("t-{n}"))]), None)
            .unwrap();
    }
    assert_eq!(core.revoked().len(), MockOAuthCore::REMEMBERED);
}
