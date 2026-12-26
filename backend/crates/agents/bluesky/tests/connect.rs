//! Connecting a Bluesky account: the descriptor, credential parsing, sign-in, sessions, and
//! error mapping, against an HTTPS wiremock server.
#![allow(
    clippy::unwrap_used,
    clippy::expect_used,
    clippy::panic,
    clippy::too_many_lines
)]

mod common;

use std::collections::BTreeSet;
use std::sync::atomic::{AtomicUsize, Ordering};
use std::sync::{Arc, Mutex};
use std::time::Duration;

use common::{
    ACCESS, AuthScript, CREATE, DID, Fx, HANDLE, PASSWORD, PROFILE, REFRESH, TlsMock, account,
    body_json, closed_port, fields, logs, mount_auth_script, mount_post, mount_profile_stub,
    profile, requests_to, session_json, session_json_with_did_doc,
};
use postit_agent_bluesky::credentials::parse;
use postit_agent_bluesky::descriptor::descriptor;
use postit_core::{
    AccountStatus, Agent as _, AgentError, Clock as _, ConnectMethod, FieldKind, FormatId,
    MediaKind, MediaRules, RetryClass, TextMeasure,
};
use serde_json::{Value, json};
use wiremock::{Request, ResponseTemplate};

fn field_of(err: &AgentError) -> Option<String> {
    match err {
        AgentError::InvalidCredentials { field, .. } => field.clone(),
        other => panic!("unexpected error: {other:?}"),
    }
}

fn mimes(rules: &MediaRules) -> Vec<String> {
    rules.mime_types.clone()
}

#[test]
fn descriptor_matches_the_spec() {
    let d = descriptor();
    d.validate().unwrap();
    assert_eq!(d.platform.as_str(), "bluesky");
    assert_eq!(d.display_name, "Bluesky");
    assert_eq!(d.kind, postit_core::AgentKind::Broadcast);
    assert!(d.capabilities.is_empty());
    assert_eq!(d.quota_buckets.len(), 0);

    let ids: Vec<_> = d.formats.iter().map(|f| f.id).collect();
    assert_eq!(
        ids,
        [
            FormatId::Text,
            FormatId::Image,
            FormatId::Carousel,
            FormatId::Video
        ]
    );
    for format in &d.formats {
        assert_eq!(format.text.measure, TextMeasure::Graphemes);
        assert_eq!(format.text.max, 300);
        assert!(format.text.includes_link_and_tags);
    }
    assert!(d.formats[0].text.required);
    assert_eq!(d.formats[0].media, MediaRules::none());
    assert!(d.formats[1..].iter().all(|f| !f.text.required));

    let image = &d.formats[1];
    assert_eq!((image.media.min_count, image.media.max_count), (1, 1));
    assert_eq!(image.media.kinds, [MediaKind::Image]);
    assert_eq!(
        mimes(&image.media),
        ["image/jpeg", "image/png", "image/webp", "image/gif"]
    );
    assert_eq!(image.media.max_bytes, Some(2_000_000));
    assert!(image.media.shrink_images);
    assert_eq!(image.media.max_pixels, None);

    let carousel = &d.formats[2];
    assert_eq!((carousel.media.min_count, carousel.media.max_count), (2, 4));
    assert_eq!(carousel.media.kinds, [MediaKind::Image]);
    assert_eq!(
        mimes(&carousel.media),
        ["image/jpeg", "image/png", "image/webp", "image/gif"]
    );
    assert_eq!(carousel.media.max_bytes, Some(2_000_000));
    assert!(carousel.media.shrink_images);

    let video = &d.formats[3];
    assert_eq!((video.media.min_count, video.media.max_count), (1, 1));
    assert_eq!(video.media.kinds, [MediaKind::Video]);
    assert_eq!(mimes(&video.media), ["video/mp4"]);
    assert_eq!(video.media.max_bytes, Some(300_000_000));
    assert_eq!(video.media.max_duration_ms, Some(600_000));
    assert!(!video.media.shrink_images);

    let options = d.options_schema.fields();
    assert_eq!(options.len(), 1);
    assert_eq!(options[0].name, "no_link_preview");
    assert_eq!(
        options[0].kind,
        FieldKind::Boolean {
            default: Some(false)
        }
    );

    let ConnectMethod::Credentials(credentials) = &d.connect else {
        panic!("expected credentials");
    };
    let credential_fields = credentials.fields();
    let by_name = |name: &str| {
        credential_fields
            .iter()
            .find(|field| field.name == name)
            .unwrap_or_else(|| panic!("missing credential field {name}"))
    };
    assert_eq!(credential_fields.len(), 3);
    let handle = &by_name("handle");
    assert!(!handle.secret && handle.required);
    let password = &by_name("app_password");
    assert!(password.secret && password.required);
    let server = &by_name("server");
    assert!(!server.secret);
    assert_eq!(
        server.kind,
        FieldKind::String {
            min_length: None,
            max_length: Some(255),
            default: Some("bsky.social".to_owned())
        }
    );

    let guide: String = d
        .guide
        .steps
        .iter()
        .map(|step| step.en.as_ref())
        .collect::<Vec<_>>()
        .join(" ");
    for needle in [
        "Settings",
        "Privacy and security",
        "App passwords",
        "delete",
    ] {
        assert!(guide.contains(needle), "guide misses {needle:?}: {guide}");
    }
    assert!(guide.to_lowercase().contains("app password"));
    assert!(
        d.guide
            .url
            .as_deref()
            .is_some_and(|url| url.starts_with("https://"))
    );
}

#[test]
fn handle_is_tidied() {
    let parsed = |handle: &str| parse(&fields(handle, PASSWORD, Some("bsky.social")));

    assert_eq!(
        parsed("@Ann.bsky.social").unwrap().handle,
        "ann.bsky.social"
    );
    assert_eq!(
        parsed("  ann.bsky.social  ").unwrap().handle,
        "ann.bsky.social"
    );
    assert_eq!(
        parsed("\u{202A}@Ann.bsky.social\u{202C}").unwrap().handle,
        "ann.bsky.social"
    );
    assert_eq!(
        parsed("\u{2066}ann.bsky.social\u{2069}").unwrap().handle,
        "ann.bsky.social"
    );
    assert_eq!(
        parsed("\u{202C}  @ann.bsky.social \u{2066}")
            .unwrap()
            .handle,
        "ann.bsky.social"
    );

    for bad in [
        "ann@example.com",
        "@ann@example.com",
        "ann",
        "ann bsky.social",
        "",
        "@",
        "ann..bsky.social",
        "-ann.bsky.social",
        "ann.bsky-.social",
    ] {
        let err = parsed(bad).err().unwrap_or_else(|| panic!("{bad:?}"));
        assert_eq!(field_of(&err).as_deref(), Some("handle"), "{bad:?}");
    }
}

#[tokio::test]
async fn account_password_is_refused_before_any_call() {
    for bad in [
        "my-account-password",
        "correct-horse-battery-staple",
        "abcd-efgh-ijkl",
        "abcde-fghi-jklm-nopq",
        "abcd_efgh_ijkl_mnop",
        "abcd-efgh-ijkl-mnop-extra",
    ] {
        let err = parse(&fields(HANDLE, bad, Some("bsky.social")))
            .err()
            .unwrap_or_else(|| panic!("{bad:?} was accepted"));
        assert_eq!(field_of(&err).as_deref(), Some("app_password"), "{bad:?}");
        assert_eq!(
            err.reason().map(|m| m.en.as_ref()),
            Some("Use an app password, not your account password."),
            "{bad:?}"
        );
    }
    assert!(parse(&fields(HANDLE, "abcd-efgh-ijkl-mnop", Some("bsky.social"))).is_ok());

    let fx = Fx::start().await;
    let bad = fields(HANDLE, "not-an-app-password", Some(&fx.server_field()));
    let err = fx.verify(&bad).await.unwrap_err();
    assert_eq!(field_of(&err).as_deref(), Some("app_password"));
    assert_eq!(
        err.reason().map(|m| m.en.as_ref()),
        Some("Use an app password, not your account password.")
    );
    assert!(
        fx.tls
            .mock
            .received_requests()
            .await
            .unwrap_or_default()
            .is_empty()
    );
}

#[tokio::test]
async fn server_is_reduced_to_its_host() {
    let server = |value: Option<&str>| parse(&fields(HANDLE, PASSWORD, value)).unwrap().server;

    assert_eq!(
        server(Some("https://pds.example.com/xrpc/")).as_str(),
        "https://pds.example.com/"
    );
    assert_eq!(
        server(Some("PDS.example.com:8443")).as_str(),
        "https://pds.example.com:8443/"
    );
    assert_eq!(
        server(Some("https://PDS.example.com:8443/xrpc")).as_str(),
        "https://pds.example.com:8443/"
    );
    assert_eq!(server(None).as_str(), "https://bsky.social/");
    assert_eq!(server(Some("  ")).as_str(), "https://bsky.social/");

    for bad in [
        "http://pds.example.com",
        "ftp://pds.example.com",
        "pds.example.com/xrpc",
        "https://user@host.example",
        "https://pds.example.com:99999",
    ] {
        let err = parse(&fields(HANDLE, PASSWORD, Some(bad)))
            .err()
            .unwrap_or_else(|| panic!("{bad:?} was accepted"));
        assert_eq!(field_of(&err).as_deref(), Some("server"), "{bad:?}");
    }

    let fx = Fx::start().await;
    fx.mount_create(session_json(ACCESS, REFRESH)).await;
    let pasted = format!("https://{}/xrpc/", fx.server_field());
    let found = fx
        .verify(&fields(HANDLE, PASSWORD, Some(&pasted)))
        .await
        .unwrap();
    assert_eq!(found.accounts.len(), 1);
    let creates = fx.create_requests().await;
    assert_eq!(creates.len(), 1);
    assert_eq!(
        creates[0].url.path(),
        "/xrpc/com.atproto.server.createSession"
    );
}

#[tokio::test]
async fn connect_uses_the_did() {
    let fx = Fx::start().await;
    fx.mount_create(session_json(ACCESS, REFRESH)).await;
    fx.mount_profile(profile(
        Some("Ann Example"),
        HANDLE,
        Some("https://cdn.example/ann.png"),
    ))
    .await;

    let found = fx.verify(&fx.fields()).await.unwrap();
    assert_eq!(found.accounts.len(), 1);
    let account = &found.accounts[0];
    assert_eq!(account.remote_id, DID);
    assert_eq!(account.display_name, "Ann Example");
    assert_eq!(account.handle.as_deref(), Some("@ann.bsky.social"));
    assert_eq!(
        account.avatar_url.as_ref().map(url::Url::as_str),
        Some("https://cdn.example/ann.png")
    );
    assert_eq!(account.formats, None);

    let creates = fx.create_requests().await;
    assert_eq!(creates.len(), 1);
    assert_eq!(body_json(&creates[0])["identifier"], HANDLE);
    assert_eq!(body_json(&creates[0])["password"], PASSWORD);
    let profiles = fx.profile_requests().await;
    assert_eq!(profiles.len(), 1);
    assert_eq!(
        profiles[0]
            .url
            .query_pairs()
            .find(|(key, _)| key == "actor")
            .map(|(_, value)| value.into_owned()),
        Some(DID.to_owned())
    );

    // A changed handle on the same DID gives the same remote ID.
    let fx = Fx::start().await;
    fx.mount_create(session_json(ACCESS, REFRESH)).await;
    fx.mount_profile(profile(Some("Ann Example"), HANDLE, None))
        .await;
    let changed = fields("new.bsky.social", PASSWORD, Some(&fx.server_field()));
    let found = fx.verify(&changed).await.unwrap();
    assert_eq!(found.accounts[0].remote_id, DID);

    // Without a profile, the tidied handle is the name.
    let fx = Fx::start().await;
    fx.mount_create(session_json(ACCESS, REFRESH)).await;
    let found = fx
        .verify(&fields(
            "\u{202A}@Ann.bsky.social\u{202C}",
            PASSWORD,
            Some(&fx.server_field()),
        ))
        .await
        .unwrap();
    let account = &found.accounts[0];
    assert_eq!(account.remote_id, DID);
    assert_eq!(account.display_name, "ann.bsky.social");
    assert_eq!(account.handle.as_deref(), Some("@ann.bsky.social"));
    assert_eq!(account.avatar_url, None);
}

#[tokio::test]
async fn wrong_password_names_app_password() {
    for (status, code) in [(401, "AuthenticationRequired"), (400, "InvalidPassword")] {
        let fx = Fx::start().await;
        let code = code.to_owned();
        fx.mount_create_fn(move |_: &Request| {
            ResponseTemplate::new(status).set_body_json(json!({
                "error": code,
                "message": "invalid identifier or password",
            }))
        })
        .await;
        let err = fx.verify(&fx.fields()).await.unwrap_err();
        assert_eq!(field_of(&err).as_deref(), Some("app_password"), "{status}");
        assert_eq!(
            err.reason().map(|m| m.en.as_ref()),
            Some("Bluesky did not accept this app password.")
        );
        assert!(fx.profile_requests().await.is_empty());
    }
}

#[tokio::test]
async fn unexpected_server_refusal_names_server() {
    let fx = Fx::start().await;
    fx.mount_create_fn(|_: &Request| {
        ResponseTemplate::new(400).set_body_json(json!({
            "error": "InvalidRequest",
            "message": "unexpected answer",
        }))
    })
    .await;
    let err = fx.verify(&fx.fields()).await.unwrap_err();
    assert_eq!(field_of(&err).as_deref(), Some("server"));
}

#[tokio::test]
async fn unreachable_server_names_server() {
    let port = closed_port().await;
    let fx = Fx::start().await;
    let unreachable = fields(HANDLE, PASSWORD, Some(&format!("127.0.0.1:{port}")));
    let err = fx.verify(&unreachable).await.unwrap_err();
    assert_eq!(field_of(&err).as_deref(), Some("server"));
}

#[tokio::test]
async fn later_calls_go_to_the_real_server() {
    // The DID document names a second mock server.
    let typed = TlsMock::start().await;
    let real = TlsMock::start().await;
    let fx = Fx::on(typed);
    let real_endpoint = format!("https://127.0.0.1:{}", real.port);
    fx.mount_create(session_json_with_did_doc(
        ACCESS,
        REFRESH,
        &json!({
            "@context": ["https://www.w3.org/ns/did/v1"],
            "id": DID,
            "service": [{
                "id": "#atproto_pds",
                "type": "AtprotoPersonalDataServer",
                "serviceEndpoint": real_endpoint,
            }],
        }),
    ))
    .await;
    mount_profile_stub(&real.mock, profile(Some("Real"), HANDLE, None)).await;
    let info = fx.client().account_info(&account(DID)).await.unwrap();
    assert_eq!(info.display_name, "Real");
    assert_eq!(requests_to(&fx.tls.mock, PROFILE).await.len(), 0);
    assert_eq!(requests_to(&real.mock, PROFILE).await.len(), 1);

    // A document with no service, an http service, or no service list falls back to the typed
    // host.
    for did_doc in [
        json!({"id": DID, "service": []}),
        json!({
            "id": DID,
            "service": [{
                "id": "#atproto_pds",
                "type": "AtprotoPersonalDataServer",
                "serviceEndpoint": "http://127.0.0.1:1",
            }],
        }),
        json!({"id": DID}),
    ] {
        let fx = Fx::start().await;
        fx.mount_create(session_json_with_did_doc(ACCESS, REFRESH, &did_doc))
            .await;
        fx.mount_profile(profile(Some("Typed"), HANDLE, None)).await;
        let info = fx.client().account_info(&account(DID)).await.unwrap();
        assert_eq!(info.display_name, "Typed");
        assert_eq!(requests_to(&fx.tls.mock, PROFILE).await.len(), 1);
    }

    // A DID document naming a private address is refused by a strict client.
    let typed = TlsMock::start().await;
    let private = TlsMock::start().await;
    let fx = Fx::on(typed);
    let private_endpoint = format!("https://127.0.0.1:{}", private.port);
    fx.mount_create(session_json_with_did_doc(
        ACCESS,
        REFRESH,
        &json!({
            "id": DID,
            "service": [{
                "id": "#atproto_pds",
                "type": "AtprotoPersonalDataServer",
                "serviceEndpoint": private_endpoint,
            }],
        }),
    ))
    .await;
    mount_profile_stub(&private.mock, profile(Some("Private"), HANDLE, None)).await;
    let strict = common::strict_handles_with(fx.ca_path(), &[("pds.test", fx.tls.addr)]);
    let typed_server = format!("pds.test:{}", fx.tls.port);
    let mut ctx = postit_agent_kit::testkit::TestContext::new().with_credentials(
        postit_core::Credentials::Fields(fields(HANDLE, PASSWORD, Some(&typed_server))),
    );
    ctx.http = strict;
    let client = fx
        .agent
        .create_client(ctx.agent_context(Value::Null))
        .unwrap();
    let err = client.account_info(&account(DID)).await.unwrap_err();
    assert_eq!(err.retry_class(), RetryClass::Permanent, "{err:?}");
    assert!(matches!(err, AgentError::Validation(_)), "{err:?}");
    assert!(requests_to(&private.mock, PROFILE).await.is_empty());
    assert_eq!(requests_to(&fx.tls.mock, CREATE).await.len(), 1);
}

#[tokio::test]
async fn expired_session_is_refreshed_once() {
    let fx = Fx::start().await;
    let script = AuthScript::default();
    mount_auth_script(&fx, &script).await;
    let client = fx.client();
    let acct = account(DID);

    // Sign in once.
    let info = client.account_info(&acct).await.unwrap();
    assert_eq!(info.display_name, "Ann");
    assert_eq!(script.create_calls.load(Ordering::SeqCst), 1);
    assert_eq!(script.refresh_calls.load(Ordering::SeqCst), 0);

    // An expired access token is refreshed once.
    script.accepted_access.lock().unwrap().clear();
    let info = client.account_info(&acct).await.unwrap();
    assert_eq!(info.display_name, "Ann");
    assert_eq!(script.create_calls.load(Ordering::SeqCst), 1);
    assert_eq!(script.refresh_calls.load(Ordering::SeqCst), 1);

    // A refresh that also fails signs in once more, using the DID.
    script.accepted_access.lock().unwrap().clear();
    *script.valid_refresh.lock().unwrap() = None;
    let info = client.account_info(&acct).await.unwrap();
    assert_eq!(info.display_name, "Ann");
    assert_eq!(script.create_calls.load(Ordering::SeqCst), 2);
    assert_eq!(script.refresh_calls.load(Ordering::SeqCst), 2);
    assert_eq!(
        script.create_identifiers.lock().unwrap().as_slice(),
        [DID, DID]
    );

    // With refresh and sign-in both refused, the answer is Authentication.
    script.accepted_access.lock().unwrap().clear();
    *script.valid_refresh.lock().unwrap() = None;
    script.create_fails.store(true, Ordering::SeqCst);
    let err = client.account_info(&acct).await.unwrap_err();
    assert!(matches!(err, AgentError::Authentication { .. }), "{err:?}");
    assert_eq!(script.create_calls.load(Ordering::SeqCst), 3);
    assert_eq!(script.refresh_calls.load(Ordering::SeqCst), 3);
}

#[tokio::test]
async fn two_calls_share_one_sign_in() {
    let fx = Fx::start().await;
    let signs_in = Arc::new(AtomicUsize::new(0));
    let counter = Arc::clone(&signs_in);
    fx.mount_create_fn(move |_: &Request| {
        counter.fetch_add(1, Ordering::SeqCst);
        ResponseTemplate::new(200)
            .set_delay(Duration::from_millis(150))
            .set_body_json(session_json(ACCESS, REFRESH))
    })
    .await;
    fx.mount_profile(profile(Some("Ann"), HANDLE, None)).await;

    let acct = account(DID);
    let first = fx.client();
    let second = fx.client();
    let (one, two) = tokio::join!(first.account_info(&acct), second.account_info(&acct));
    assert_eq!(one.unwrap().display_name, "Ann");
    assert_eq!(two.unwrap().display_name, "Ann");
    assert_eq!(signs_in.load(Ordering::SeqCst), 1);
    assert_eq!(fx.create_requests().await.len(), 1);
    assert_eq!(fx.profile_requests().await.len(), 2);
}

#[tokio::test]
async fn discovery_and_account_info_share_one_sign_in() {
    let fx = Fx::start().await;
    fx.mount_create(session_json(ACCESS, REFRESH)).await;
    fx.mount_profile(profile(Some("Ann"), HANDLE, None)).await;
    let client = fx.client();

    let found = client.discover_accounts().await.unwrap();
    assert_eq!(found.accounts[0].remote_id, DID);
    let info = client.account_info(&account("")).await.unwrap();
    assert_eq!(info.remote_id, DID);
    assert_eq!(fx.create_requests().await.len(), 1);
    assert_eq!(fx.profile_requests().await.len(), 2);

    // The other order shares the one session too.
    let fx = Fx::start().await;
    fx.mount_create(session_json(ACCESS, REFRESH)).await;
    fx.mount_profile(profile(Some("Ann"), HANDLE, None)).await;
    let client = fx.client();
    client.account_info(&account(DID)).await.unwrap();
    client.discover_accounts().await.unwrap();
    assert_eq!(fx.create_requests().await.len(), 1);
}

/// While one account's call runs, enough other accounts sign in to push its session out of the
/// cache; the call is then refused as expired. It signs in again and does not report an account
/// that needs a reconnect.
#[tokio::test]
async fn session_evicted_during_a_call_signs_in_again() {
    let fx = Fx::start().await;
    let sign_ins = Arc::new(AtomicUsize::new(0));
    let counter = Arc::clone(&sign_ins);
    fx.mount_create_fn(move |request: &Request| {
        let access = if body_json(request)["password"] == PASSWORD {
            format!("slow-{}", counter.fetch_add(1, Ordering::SeqCst) + 1)
        } else {
            "other".to_owned()
        };
        ResponseTemplate::new(200).set_body_json(session_json(&access, REFRESH))
    })
    .await;
    fx.mount_profile_fn(|request: &Request| {
        let slow = request
            .headers
            .get("authorization")
            .is_some_and(|value| value.as_bytes() == b"Bearer slow-1");
        if slow {
            ResponseTemplate::new(401)
                .set_delay(Duration::from_secs(4))
                .set_body_json(json!({"error": "ExpiredToken"}))
        } else {
            ResponseTemplate::new(200).set_body_json(profile(Some("Ann"), HANDLE, None))
        }
    })
    .await;
    let client = fx.client();
    let acct = account(DID);
    let others = async {
        while fx.profile_requests().await.is_empty() {
            tokio::time::sleep(Duration::from_millis(5)).await;
        }
        for n in 0..256 {
            let password = format!("abcd-efgh-ijkl-{n:04}");
            let other = fx.client_with(fields(HANDLE, &password, Some(&fx.server_field())));
            other.account_info(&acct).await.unwrap();
        }
    };
    let (info, ()) = tokio::join!(client.account_info(&acct), others);
    assert_eq!(info.unwrap().display_name, "Ann");
    assert_eq!(sign_ins.load(Ordering::SeqCst), 2);
}

#[tokio::test]
async fn sign_in_after_discovery_upgrades_the_identifier_to_the_did() {
    let fx = Fx::start().await;
    let script = AuthScript::default();
    mount_auth_script(&fx, &script).await;
    let client = fx.client();

    client.discover_accounts().await.unwrap();
    assert_eq!(
        script.create_identifiers.lock().unwrap().as_slice(),
        [HANDLE]
    );
    script.accepted_access.lock().unwrap().clear();
    *script.valid_refresh.lock().unwrap() = None;
    let info = client.account_info(&account(DID)).await.unwrap();
    assert_eq!(info.display_name, "Ann");
    assert_eq!(
        script.create_identifiers.lock().unwrap().as_slice(),
        [HANDLE, DID]
    );
    assert_eq!(script.refresh_calls.load(Ordering::SeqCst), 1);
}

#[tokio::test]
async fn refresh_goes_to_the_did_docs_server() {
    let typed = TlsMock::start().await;
    let real = TlsMock::start().await;
    let fx = Fx::on(typed);
    let real_endpoint = format!("https://127.0.0.1:{}", real.port);
    fx.mount_create(session_json_with_did_doc(
        ACCESS,
        REFRESH,
        &json!({
            "id": DID,
            "service": [{
                "id": "#atproto_pds",
                "type": "AtprotoPersonalDataServer",
                "serviceEndpoint": real_endpoint,
            }],
        }),
    ))
    .await;
    let fresh = "access-token-2";
    common::mount_get(&real.mock, PROFILE, move |request: &Request| {
        let auth = request
            .headers
            .get("authorization")
            .and_then(|value| value.to_str().ok())
            .unwrap_or_default();
        if auth == format!("Bearer {fresh}") {
            ResponseTemplate::new(200).set_body_json(profile(Some("Real"), HANDLE, None))
        } else {
            ResponseTemplate::new(401).set_body_json(json!({
                "error": "ExpiredToken",
                "message": "expired",
            }))
        }
    })
    .await;
    mount_post(&real.mock, "com.atproto.server.refreshSession", {
        ResponseTemplate::new(200).set_body_json(session_json(fresh, "refresh-token-2"))
    })
    .await;

    let info = fx.client().account_info(&account(DID)).await.unwrap();
    assert_eq!(info.display_name, "Real");
    assert_eq!(
        requests_to(&real.mock, "com.atproto.server.refreshSession")
            .await
            .len(),
        1
    );
    assert!(
        requests_to(&fx.tls.mock, "com.atproto.server.refreshSession")
            .await
            .is_empty()
    );
    assert_eq!(requests_to(&real.mock, PROFILE).await.len(), 2);
}

#[tokio::test]
async fn new_password_starts_a_new_session() {
    let fx = Fx::start().await;
    let bodies = Arc::new(Mutex::new(Vec::<Value>::new()));
    let recorded = Arc::clone(&bodies);
    fx.mount_create_fn(move |request: &Request| {
        let mut list = recorded.lock().unwrap();
        list.push(body_json(request));
        let number = list.len();
        drop(list);
        ResponseTemplate::new(200).set_body_json(session_json(
            &format!("access-{number}"),
            &format!("refresh-{number}"),
        ))
    })
    .await;
    fx.mount_profile(profile(Some("Ann"), HANDLE, None)).await;

    let acct = account(DID);
    fx.client().account_info(&acct).await.unwrap();
    let new_password = "wxyz-wxyz-wxyz-wxyz";
    let second = fx.context_with(fields(HANDLE, new_password, Some(&fx.server_field())));
    fx.agent
        .create_client(second.agent_context(Value::Null))
        .unwrap()
        .account_info(&acct)
        .await
        .unwrap();

    let bodies = bodies.lock().unwrap();
    assert_eq!(bodies.len(), 2);
    assert_eq!(bodies[0]["password"], PASSWORD);
    assert_eq!(bodies[1]["password"], new_password);
}

#[tokio::test]
async fn account_check_always_calls() {
    let fx = Fx::start().await;
    fx.mount_create(session_json(ACCESS, REFRESH)).await;
    let calls = Arc::new(AtomicUsize::new(0));
    let counter = Arc::clone(&calls);
    fx.mount_profile_fn(move |_: &Request| {
        let number = counter.fetch_add(1, Ordering::SeqCst) + 1;
        ResponseTemplate::new(200).set_body_json(profile(
            Some(&format!("Name {number}")),
            HANDLE,
            None,
        ))
    })
    .await;

    let client = fx.client();
    let acct = account(DID);
    let first = client.account_info(&acct).await.unwrap();
    let second = client.account_info(&acct).await.unwrap();
    assert_eq!(first.display_name, "Name 1");
    assert_eq!(second.display_name, "Name 2");
    assert_eq!(first.status, AccountStatus::Active);
    assert_eq!(second.status, AccountStatus::Active);
    assert_eq!(calls.load(Ordering::SeqCst), 2);
    assert_eq!(fx.profile_requests().await.len(), 2);
    assert_eq!(fx.create_requests().await.len(), 1);
}

#[tokio::test]
async fn takedown_suspension_and_deactivation_are_account_unreachable() {
    let mut messages = Vec::new();
    for code in ["AccountTakedown", "AccountSuspended", "AccountDeactivated"] {
        let fx = Fx::start().await;
        fx.mount_create(session_json(ACCESS, REFRESH)).await;
        let code_body = code.to_owned();
        fx.mount_profile_fn(move |_: &Request| {
            ResponseTemplate::new(400).set_body_json(json!({
                "error": code_body,
                "message": "planted platform text",
            }))
        })
        .await;
        let err = fx.client().account_info(&account(DID)).await.unwrap_err();
        assert!(
            matches!(err, AgentError::AccountUnreachable { .. }),
            "{code}: {err:?}"
        );
        assert_eq!(err.retry_class(), RetryClass::NeedsReconnect);
        let reason = err.reason().expect("a fixed reason");
        assert!(!reason.en.is_empty());
        messages.push(reason.en.to_string());
    }
    assert!(
        messages[0].to_lowercase().contains("taken down"),
        "{messages:?}"
    );
    assert!(
        messages[1].to_lowercase().contains("suspended"),
        "{messages:?}"
    );
    assert!(
        messages[2].to_lowercase().contains("deactivated"),
        "{messages:?}"
    );
    let unique: BTreeSet<_> = messages.iter().collect();
    assert_eq!(unique.len(), 3, "{messages:?}");

    // During connecting, the same answers stay AccountUnreachable.
    let fx = Fx::start().await;
    fx.mount_create_fn(|_: &Request| {
        ResponseTemplate::new(400).set_body_json(json!({
            "error": "AccountTakedown",
            "message": "taken down",
        }))
    })
    .await;
    let err = fx.verify(&fx.fields()).await.unwrap_err();
    assert!(
        matches!(err, AgentError::AccountUnreachable { .. }),
        "{err:?}"
    );
}

#[tokio::test]
async fn rate_limit_uses_the_reset_header() {
    let fx = Fx::start().await;
    fx.mount_create(session_json(ACCESS, REFRESH)).await;
    let reset = (fx.ctx.clock.now().timestamp() + 300).to_string();
    fx.mount_profile_fn(move |_: &Request| {
        ResponseTemplate::new(429).insert_header("ratelimit-reset", reset.as_str())
    })
    .await;
    let err = fx.client().account_info(&account(DID)).await.unwrap_err();
    assert_eq!(
        err,
        AgentError::RateLimited {
            retry_after: Some(Duration::from_secs(300))
        }
    );
}

#[tokio::test]
async fn server_errors_are_transport() {
    let fx = Fx::start().await;
    fx.mount_create(session_json(ACCESS, REFRESH)).await;
    fx.mount_profile_fn(|_: &Request| ResponseTemplate::new(500))
        .await;
    let err = fx.client().account_info(&account(DID)).await.unwrap_err();
    assert!(matches!(err, AgentError::Transport { .. }), "{err:?}");
    assert_eq!(err.retry_class(), RetryClass::Retryable);
}

#[tokio::test]
async fn revoke_is_unsupported() {
    let fx = Fx::start().await;
    let err = fx.client().revoke().await.unwrap_err();
    assert!(matches!(err, AgentError::Unsupported { .. }), "{err:?}");
}

#[tokio::test]
async fn secrets_stay_out() {
    const SERVICE: &str = "service-token-9f8e7d";
    let capture = logs();
    let fx = Fx::start().await;
    fx.mount_create(session_json(ACCESS, REFRESH)).await;
    let planted =
        format!("password {PASSWORD} access {ACCESS} refresh {REFRESH} service {SERVICE}");
    fx.mount_profile_fn(move |_: &Request| {
        ResponseTemplate::new(400).set_body_json(json!({
            "error": "InvalidRequest",
            "message": planted.clone(),
        }))
    })
    .await;

    let err = fx.client().account_info(&account(DID)).await.unwrap_err();
    let parsed = parse(&fx.fields()).unwrap();
    let fields = fx.fields();
    let captured = capture.text();
    let error_debug = format!("{err:?}");
    let error_display = format!("{err}");
    let parsed_debug = format!("{parsed:?}");
    let fields_debug = format!("{fields:?}");
    let outputs = [
        ("logs", captured.as_str()),
        ("error debug", error_debug.as_str()),
        ("error display", error_display.as_str()),
        ("parsed debug", parsed_debug.as_str()),
        ("fields debug", fields_debug.as_str()),
    ];
    postit_http::testkit::leak::assert_no_leak(&[PASSWORD, ACCESS, REFRESH, SERVICE], &outputs);
    assert!(
        captured.contains("Bluesky"),
        "the log capture missed the request: {captured:?}"
    );
}
