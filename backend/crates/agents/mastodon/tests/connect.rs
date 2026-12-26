//! Connecting a Mastodon account: the descriptor, credential parsing, limits, scope proofs,
//! and error mapping, against an HTTPS wiremock server.
#![allow(
    clippy::unwrap_used,
    clippy::expect_used,
    clippy::panic,
    clippy::too_many_lines
)]

mod common;

use std::sync::Arc;
use std::sync::atomic::{AtomicUsize, Ordering};
use std::time::Duration;

use common::{
    ACCESS_TOKEN, ACCOUNT_ID, AVATAR, DISPLAY_NAME, Fx, INSTANCE_PATH, MEDIA_PATH, SERVER_DOMAIN,
    STATUSES_PATH, USERNAME, VERIFY_PATH, account_json, default_account, fields, instance_json,
    logs, scope_denied_json, statuses_list_path,
};
use postit_agent_mastodon::credentials::parse;
use postit_agent_mastodon::descriptor::descriptor;
use postit_agent_mastodon::{Instance, formats_from};
use postit_core::{
    AccountStatus, AgentError, ConnectMethod, FieldKind, FormatId, FormatSpec, MediaKind,
    MediaRules, RetryClass, TextMeasure,
};
use secrecy::ExposeSecret as _;
use serde_json::{Value, json};
use url::Url;
use wiremock::{Request, ResponseTemplate};

const SCOPE_MESSAGE: &str = "This token lacks a permission. Create it again with read:accounts, \
                             read:statuses, write:statuses, and write:media.";

fn field_of(err: &AgentError) -> Option<String> {
    match err {
        AgentError::InvalidCredentials { field, .. } => field.clone(),
        _ => None,
    }
}

fn reason(err: &AgentError) -> &str {
    err.reason().expect("a fixed reason").en.as_ref()
}

fn strings(items: &[&str]) -> Vec<String> {
    items.iter().map(|&item| item.to_owned()).collect()
}

fn ids(formats: &[FormatSpec]) -> Vec<FormatId> {
    formats.iter().map(|format| format.id).collect()
}

fn find(formats: &[FormatSpec], id: FormatId) -> &FormatSpec {
    formats
        .iter()
        .find(|format| format.id == id)
        .unwrap_or_else(|| panic!("missing format {id:?}"))
}

fn instance_from(value: Value) -> Instance {
    serde_json::from_value(value).unwrap()
}

#[test]
fn descriptor_matches_the_spec() {
    let d = descriptor();
    d.validate().unwrap();
    assert_eq!(d.platform.as_str(), "mastodon");
    assert_eq!(d.display_name, "Mastodon");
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
        assert_eq!(format.text.measure, TextMeasure::MastodonWeighted);
        assert_eq!(format.text.max, 500);
        assert!(format.text.includes_link_and_tags);
    }
    assert!(d.formats[0].text.required);
    assert_eq!(d.formats[0].media, MediaRules::none());
    assert!(d.formats[1..].iter().all(|f| !f.text.required));

    let image = &d.formats[1];
    assert_eq!((image.media.min_count, image.media.max_count), (1, 1));
    assert_eq!(image.media.kinds, [MediaKind::Image]);
    assert_eq!(
        image.media.mime_types,
        strings(&["image/jpeg", "image/png", "image/webp", "image/gif"])
    );
    assert_eq!(image.media.max_bytes, Some(16_777_216));
    assert_eq!(image.media.max_pixels, Some(33_177_600));
    assert!(image.media.shrink_images);

    let carousel = &d.formats[2];
    assert_eq!((carousel.media.min_count, carousel.media.max_count), (2, 4));
    assert_eq!(carousel.media.kinds, [MediaKind::Image]);
    assert_eq!(
        carousel.media.mime_types,
        strings(&["image/jpeg", "image/png", "image/webp"])
    );
    assert_eq!(carousel.media.max_bytes, Some(16_777_216));
    assert_eq!(carousel.media.max_pixels, Some(33_177_600));
    assert!(carousel.media.shrink_images);

    let video = &d.formats[3];
    assert_eq!((video.media.min_count, video.media.max_count), (1, 1));
    assert_eq!(video.media.kinds, [MediaKind::Video]);
    assert_eq!(
        video.media.mime_types,
        strings(&["video/mp4", "video/quicktime"])
    );
    assert_eq!(video.media.max_bytes, Some(103_809_024));
    assert_eq!(video.media.max_pixels, Some(8_294_400));
    assert!(!video.media.shrink_images);

    let options = d.options_schema.fields();
    assert_eq!(options.len(), 3);
    let by_name = |name: &str| {
        options
            .iter()
            .find(|field| field.name == name)
            .unwrap_or_else(|| panic!("missing option {name}"))
    };

    let visibility = by_name("visibility");
    let FieldKind::Enum { values, default } = &visibility.kind else {
        panic!("visibility is an enum");
    };
    assert_eq!(default.as_deref(), Some("public"));
    let pairs: Vec<_> = values
        .iter()
        .map(|v| (v.value.as_str(), v.label.en.as_ref()))
        .collect();
    assert_eq!(
        pairs,
        [
            ("public", "Public"),
            ("unlisted", "Quiet public"),
            ("private", "Followers")
        ]
    );

    assert!(matches!(
        by_name("content_warning").kind,
        FieldKind::MultilineText {
            max_length: None,
            default: None
        }
    ));
    assert!(matches!(
        by_name("sensitive").kind,
        FieldKind::Boolean {
            default: Some(false)
        }
    ));

    let ConnectMethod::Credentials(credentials) = &d.connect else {
        panic!("expected credentials");
    };
    let credential_fields = credentials.fields();
    assert_eq!(credential_fields.len(), 2);
    let field = |name: &str| {
        credential_fields
            .iter()
            .find(|field| field.name == name)
            .unwrap_or_else(|| panic!("missing credential field {name}"))
    };
    let server = field("server");
    assert!(!server.secret && server.required);
    assert!(matches!(
        server.kind,
        FieldKind::String {
            min_length: Some(1),
            max_length: Some(255),
            default: None
        }
    ));
    let token = field("access_token");
    assert!(token.secret && token.required);
    assert!(matches!(
        token.kind,
        FieldKind::String {
            min_length: Some(1),
            ..
        }
    ));

    let guide: String = d
        .guide
        .steps
        .iter()
        .map(|step| step.en.as_ref())
        .collect::<Vec<_>>()
        .join(" ");
    for needle in [
        "Preferences",
        "Development",
        "read:accounts",
        "read:statuses",
        "write:statuses",
        "write:media",
        "delete",
    ] {
        assert!(guide.contains(needle), "guide misses {needle:?}: {guide}");
    }
    assert!(
        d.guide
            .url
            .as_deref()
            .is_some_and(|url| url.starts_with("https://"))
    );
}

#[tokio::test]
async fn server_is_reduced_to_its_host() {
    let server = |value: &str| parse(&fields(Some(value))).unwrap().server;

    for raw in [
        "mastodon.social",
        "https://Mastodon.Social/@ann",
        "https://mastodon.social/",
        "  mastodon.social  ",
        "\u{202A}Mastodon.Social\u{202C}",
    ] {
        assert_eq!(server(raw).as_str(), "https://mastodon.social/", "{raw:?}");
    }
    assert_eq!(
        server("https://mastodon.example:8443/@ann").as_str(),
        "https://mastodon.example:8443/"
    );

    for bad in [
        "http://mastodon.social",
        "ftp://mastodon.social",
        "mastodon.social/@ann",
        "https://user@mastodon.social",
        "https://mastodon.social:99999",
        "",
        "   ",
    ] {
        let err = parse(&fields(Some(bad)))
            .err()
            .unwrap_or_else(|| panic!("{bad:?} was accepted"));
        assert_eq!(field_of(&err).as_deref(), Some("server"), "{bad:?}");
    }
    let missing = parse(&fields(None)).expect_err("server is required");
    assert_eq!(field_of(&missing).as_deref(), Some("server"));

    let token = parse(&fields(Some("mastodon.social"))).unwrap();
    assert_eq!(token.access_token.expose_secret(), ACCESS_TOKEN);

    // The pasted address and the bare host connect to the same account.
    let fx = Fx::start().await;
    fx.mount_connect_ok().await;
    let bare = fx.verify(&fields(Some(&fx.server_field()))).await.unwrap();
    let pasted = format!("https://{}/@ann", fx.server_field());
    let with_path = fx.verify(&fields(Some(&pasted))).await.unwrap();
    let spaced = fx
        .verify(&fields(Some(&format!("  {}  ", fx.server_field()))))
        .await
        .unwrap();
    assert_eq!(bare.accounts[0].remote_id, with_path.accounts[0].remote_id);
    assert_eq!(bare.accounts[0].remote_id, spaced.accounts[0].remote_id);
    assert_eq!(
        fx.instance_requests().await.len(),
        3,
        "each connect reads the instance"
    );
}

#[test]
fn limits_come_from_the_instance() {
    let mut raw = instance_json();
    raw["configuration"]["statuses"]["max_characters"] = json!(5_000);
    raw["configuration"]["statuses"]["max_media_attachments"] = json!(2);
    raw["configuration"]["media_attachments"]["image_size_limit"] = json!(5_000_000_u64);
    raw["configuration"]["media_attachments"]["image_matrix_limit"] = json!(20_000_000_u64);
    raw["configuration"]["media_attachments"]["video_size_limit"] = json!(50_000_000_u64);
    raw["configuration"]["media_attachments"]["video_matrix_limit"] = json!(4_000_000_u64);
    raw["configuration"]["media_attachments"]["supported_mime_types"] = json!([
        "image/jpeg",
        "image/png",
        "image/webp",
        "image/gif",
        "video/mp4",
        "video/webm",
        "audio/mpeg"
    ]);
    let d = descriptor();
    let formats = formats_from(&instance_from(raw.clone()));
    d.check_formats(&formats).unwrap();
    assert_eq!(
        ids(&formats),
        [
            FormatId::Text,
            FormatId::Image,
            FormatId::Carousel,
            FormatId::Video
        ]
    );
    for format in &formats {
        assert_eq!(format.text.max, 5_000);
        assert_eq!(format.text.measure, TextMeasure::MastodonWeighted);
        assert!(format.text.includes_link_and_tags);
    }
    assert!(formats[0].text.required);
    assert!(formats[1..].iter().all(|format| !format.text.required));

    let image = find(&formats, FormatId::Image);
    assert_eq!((image.media.min_count, image.media.max_count), (1, 1));
    assert_eq!(image.media.kinds, [MediaKind::Image]);
    assert_eq!(
        image.media.mime_types,
        strings(&["image/jpeg", "image/png", "image/webp", "image/gif"])
    );
    assert_eq!(image.media.max_bytes, Some(5_000_000));
    assert_eq!(image.media.max_pixels, Some(20_000_000));
    assert!(image.media.shrink_images);

    let carousel = find(&formats, FormatId::Carousel);
    assert_eq!((carousel.media.min_count, carousel.media.max_count), (2, 2));
    assert_eq!(carousel.media.kinds, [MediaKind::Image]);
    assert_eq!(
        carousel.media.mime_types,
        strings(&["image/jpeg", "image/png", "image/webp"])
    );
    assert_eq!(carousel.media.max_bytes, Some(5_000_000));
    assert_eq!(carousel.media.max_pixels, Some(20_000_000));
    assert!(carousel.media.shrink_images);

    let video = find(&formats, FormatId::Video);
    assert_eq!((video.media.min_count, video.media.max_count), (1, 1));
    assert_eq!(video.media.kinds, [MediaKind::Video]);
    assert_eq!(video.media.mime_types, strings(&["video/mp4"]));
    assert_eq!(video.media.max_bytes, Some(50_000_000));
    assert_eq!(video.media.max_pixels, Some(4_000_000));
    assert!(!video.media.shrink_images);

    // One attachment means there is no carousel.
    raw["configuration"]["statuses"]["max_media_attachments"] = json!(1);
    let formats = formats_from(&instance_from(raw));
    d.check_formats(&formats).unwrap();
    assert_eq!(
        ids(&formats),
        [FormatId::Text, FormatId::Image, FormatId::Video]
    );
    assert_eq!(
        find(&formats, FormatId::Image).media.mime_types,
        strings(&["image/jpeg", "image/png", "image/webp", "image/gif"])
    );

    // A server list that names none of the standard image types falls back to the standard list.
    let mut raw = instance_json();
    raw["configuration"]["media_attachments"]["supported_mime_types"] = json!(["audio/mpeg"]);
    let formats = formats_from(&instance_from(raw));
    d.check_formats(&formats).unwrap();
    assert_eq!(
        find(&formats, FormatId::Image).media.mime_types,
        strings(&["image/jpeg", "image/png", "image/webp", "image/gif"])
    );

    // The image/jpg alias counts as image/jpeg instead of falling back to every standard type.
    let mut alias = instance_json();
    alias["configuration"]["media_attachments"]["supported_mime_types"] =
        json!(["image/jpg", "video/mp4"]);
    let formats = formats_from(&instance_from(alias));
    d.check_formats(&formats).unwrap();
    assert_eq!(
        find(&formats, FormatId::Image).media.mime_types,
        strings(&["image/jpeg"])
    );
    assert_eq!(
        find(&formats, FormatId::Carousel).media.mime_types,
        strings(&["image/jpeg"])
    );
    assert_eq!(
        find(&formats, FormatId::Video).media.mime_types,
        strings(&["video/mp4"])
    );
}

#[test]
fn missing_or_absurd_values_fall_back() {
    let d = descriptor();
    let standard = d.formats.clone();
    for absurd in [json!(null), json!(0), json!(-7), json!("lots")] {
        let mut raw = instance_json();
        raw["configuration"]["statuses"]["max_characters"] = absurd.clone();
        raw["configuration"]["statuses"]["max_media_attachments"] = absurd.clone();
        raw["configuration"]["media_attachments"]["image_size_limit"] = absurd.clone();
        raw["configuration"]["media_attachments"]["image_matrix_limit"] = absurd.clone();
        raw["configuration"]["media_attachments"]["video_size_limit"] = absurd.clone();
        raw["configuration"]["media_attachments"]["video_matrix_limit"] = absurd.clone();
        raw["configuration"]["media_attachments"]["supported_mime_types"] = absurd.clone();
        let formats = formats_from(&instance_from(raw));
        d.check_formats(&formats).unwrap();
        assert_eq!(formats, standard, "{absurd}");
    }

    let missing = json!({
        "domain": SERVER_DOMAIN,
        "version": "4.2.1",
        "configuration": null,
    });
    let formats = formats_from(&instance_from(missing));
    d.check_formats(&formats).unwrap();
    assert_eq!(formats, standard);

    let mut partial = instance_json();
    partial["configuration"] = json!({"statuses": {"max_characters": 700}});
    let formats = formats_from(&instance_from(partial));
    d.check_formats(&formats).unwrap();
    assert_eq!(formats[0].text.max, 700);
    assert_eq!(
        find(&formats, FormatId::Image).media.max_bytes,
        Some(16_777_216)
    );

    let mut huge = instance_json();
    huge["configuration"]["statuses"]["max_characters"] = json!(10_000_000);
    let formats = formats_from(&instance_from(huge));
    d.check_formats(&formats).unwrap();
    assert_eq!(formats[0].text.max, 100_000);
    assert!(formats.iter().all(|format| format.text.max == 100_000));

    let mut huge_count = instance_json();
    huge_count["configuration"]["statuses"]["max_media_attachments"] = json!(10_000_000);
    let formats = formats_from(&instance_from(huge_count));
    d.check_formats(&formats).unwrap();
    assert_eq!(formats, standard);

    let mut huge_media = instance_json();
    for field in [
        "image_size_limit",
        "image_matrix_limit",
        "video_size_limit",
        "video_matrix_limit",
    ] {
        huge_media["configuration"]["media_attachments"][field] = json!(u64::MAX);
    }
    let formats = formats_from(&instance_from(huge_media));
    d.check_formats(&formats).unwrap();
    assert_eq!(formats, standard);
}

#[tokio::test]
async fn old_server_is_refused() {
    let fx = Fx::start().await;
    fx.mount_instance_status(404, json!({"error": "Not found"}))
        .await;
    let err = fx.verify(&fx.fields()).await.unwrap_err();
    assert_eq!(field_of(&err).as_deref(), Some("server"));
    assert_eq!(reason(&err), "postit needs Mastodon 4.0 or later.");
    assert!(fx.account_requests().await.is_empty());

    let fx = Fx::start().await;
    let mut old = instance_json();
    old["version"] = json!("3.5.4");
    fx.mount_instance(old).await;
    let err = fx.verify(&fx.fields()).await.unwrap_err();
    assert_eq!(field_of(&err).as_deref(), Some("server"));
    assert_eq!(reason(&err), "postit needs Mastodon 4.0 or later.");
    assert!(fx.account_requests().await.is_empty());

    let fx = Fx::start().await;
    fx.mount_instance_fn(|_: &Request| {
        ResponseTemplate::new(200).set_body_string("<html>old</html>")
    })
    .await;
    let err = fx.verify(&fx.fields()).await.unwrap_err();
    assert_eq!(field_of(&err).as_deref(), Some("server"));
    assert_eq!(reason(&err), "postit needs Mastodon 4.0 or later.");
}

#[tokio::test]
async fn each_scope_is_proven() {
    for check in [
        "verify_credentials",
        "read_statuses",
        "write_statuses",
        "write_media",
    ] {
        let fx = Fx::start().await;
        fx.mount_instance(instance_json()).await;
        if check == "verify_credentials" {
            fx.mount_account_status(403, scope_denied_json()).await;
        } else {
            fx.mount_account(account_json()).await;
        }
        if check == "read_statuses" {
            fx.mount_statuses_list_status(403, scope_denied_json())
                .await;
        } else {
            fx.mount_statuses_list_ok().await;
        }
        if check == "write_statuses" {
            fx.mount_status_write_status(403, scope_denied_json()).await;
        } else {
            fx.mount_status_write_status(
                422,
                json!({"error": "Validation failed: Status can't be blank"}),
            )
            .await;
        }
        if check == "write_media" {
            fx.mount_media_status(403, scope_denied_json()).await;
        } else {
            fx.mount_media_status(
                422,
                json!({"error": "Validation failed: File can't be blank"}),
            )
            .await;
        }

        let err = fx.verify(&fx.fields()).await.unwrap_err();
        assert!(
            matches!(err, AgentError::InvalidCredentials { ref field, .. } if field.as_deref() == Some("access_token")),
            "{check}: {err:?}"
        );
        assert_eq!(reason(&err), SCOPE_MESSAGE, "{check}");
        assert_eq!(err.retry_class(), RetryClass::Permanent, "{check}");

        for request in fx.status_write_requests().await {
            assert!(
                request.body.is_empty(),
                "{check}: the empty post sent a body: {:?}",
                String::from_utf8_lossy(&request.body)
            );
        }
        for request in fx.media_requests().await {
            let body = String::from_utf8_lossy(&request.body).to_ascii_lowercase();
            assert!(
                !body.contains("filename=") && !body.contains("name=\"file\""),
                "{check}: the empty upload sent a file: {body}"
            );
            let content_type = request
                .headers
                .get("content-type")
                .unwrap()
                .to_str()
                .unwrap();
            assert!(
                content_type.starts_with("multipart/form-data; boundary="),
                "{check}: {content_type}"
            );
        }
        match check {
            "verify_credentials" => {
                assert!(fx.statuses_list_requests().await.is_empty());
                assert!(fx.status_write_requests().await.is_empty());
                assert!(fx.media_requests().await.is_empty());
            }
            "read_statuses" => {
                assert_eq!(fx.statuses_list_requests().await.len(), 1);
                assert!(fx.status_write_requests().await.is_empty());
                assert!(fx.media_requests().await.is_empty());
            }
            "write_statuses" => {
                assert_eq!(fx.status_write_requests().await.len(), 1);
                assert!(fx.media_requests().await.is_empty());
            }
            "write_media" => {
                assert_eq!(fx.status_write_requests().await.len(), 1);
                assert_eq!(fx.media_requests().await.len(), 1);
            }
            _ => unreachable!(),
        }
    }

    // All four scopes present: the empty post and upload are refused with 422, so nothing is
    // created, and every authenticated call carries the token.
    let fx = Fx::start().await;
    fx.mount_connect_ok().await;
    let found = fx.verify(&fx.fields()).await.unwrap();
    assert_eq!(found.accounts.len(), 1);
    let paths: Vec<_> = fx
        .all_requests()
        .await
        .iter()
        .map(|request| request.url.path().to_owned())
        .collect();
    assert_eq!(
        paths,
        [
            INSTANCE_PATH.to_owned(),
            VERIFY_PATH.to_owned(),
            statuses_list_path(),
            STATUSES_PATH.to_owned(),
            MEDIA_PATH.to_owned(),
        ]
    );
    for request in fx
        .account_requests()
        .await
        .iter()
        .chain(fx.statuses_list_requests().await.iter())
        .chain(fx.status_write_requests().await.iter())
        .chain(fx.media_requests().await.iter())
    {
        assert_eq!(
            request
                .headers
                .get("authorization")
                .unwrap()
                .to_str()
                .unwrap(),
            format!("Bearer {ACCESS_TOKEN}")
        );
    }
    let list = &fx.statuses_list_requests().await[0];
    assert!(
        list.url
            .query_pairs()
            .any(|(key, value)| key == "limit" && value == "1")
    );
    assert_eq!(fx.status_write_requests().await[0].body, Vec::<u8>::new());
    let upload = String::from_utf8_lossy(&fx.media_requests().await[0].body).to_ascii_lowercase();
    assert!(!upload.contains("filename=") && !upload.contains("name=\"file\""));
    assert!(!upload.contains("status"));
}

#[tokio::test]
async fn remote_id_has_the_server() {
    let fx = Fx::start().await;
    fx.mount_connect_ok().await;
    let found = fx.verify(&fx.fields()).await.unwrap();
    assert_eq!(found.accounts.len(), 1);
    let account = &found.accounts[0];
    assert_eq!(account.remote_id, format!("{SERVER_DOMAIN}/{ACCOUNT_ID}"));
    assert!(!account.remote_id.contains("127.0.0.1"));
    assert_eq!(account.display_name, DISPLAY_NAME);
    assert_eq!(account.handle.as_deref(), Some("@ann@social.example"));
    assert_eq!(account.avatar_url.as_ref().map(Url::as_str), Some(AVATAR));
    let formats = account.formats.as_ref().expect("limits");
    descriptor().check_formats(formats).unwrap();
    assert_eq!(formats[0].text.max, 500);

    // A local account acct without a domain gets the instance's domain.
    let fx = Fx::start().await;
    fx.mount_instance(instance_json()).await;
    let mut local = account_json();
    local["acct"] = json!(USERNAME);
    local["display_name"] = json!("");
    fx.mount_account(local).await;
    let found = fx.client().discover_accounts().await.unwrap();
    let account = &found.accounts[0];
    assert_eq!(account.remote_id, format!("{SERVER_DOMAIN}/{ACCOUNT_ID}"));
    assert_eq!(account.handle.as_deref(), Some("@ann@social.example"));
    assert_eq!(account.display_name, USERNAME);
    assert_eq!(account.formats.as_ref().map(Vec::len), Some(4));
    assert!(fx.statuses_list_requests().await.is_empty());
    assert!(fx.status_write_requests().await.is_empty());
    assert!(fx.media_requests().await.is_empty());
}

#[tokio::test]
async fn check_refreshes_the_limits() {
    let fx = Fx::start().await;
    let calls = Arc::new(AtomicUsize::new(0));
    let counter = Arc::clone(&calls);
    fx.mount_instance_fn(move |_: &Request| {
        let number = counter.fetch_add(1, Ordering::SeqCst) + 1;
        let mut body = instance_json();
        body["configuration"]["statuses"]["max_characters"] =
            json!(if number == 1 { 500 } else { 1_200 });
        body["configuration"]["statuses"]["max_media_attachments"] =
            json!(if number == 1 { 4 } else { 2 });
        ResponseTemplate::new(200).set_body_json(body)
    })
    .await;
    fx.mount_account_fn(move |_: &Request| {
        ResponseTemplate::new(200).set_body_json(account_json())
    })
    .await;

    let client = fx.client();
    let account = default_account();
    let first = client.account_info(&account).await.unwrap();
    let second = client.account_info(&account).await.unwrap();
    assert_eq!(first.status, AccountStatus::Active);
    assert_eq!(first.display_name, DISPLAY_NAME);
    assert_eq!(second.status, AccountStatus::Active);
    let first_formats = first.formats.as_ref().expect("formats");
    let second_formats = second.formats.as_ref().expect("formats");
    descriptor().check_formats(first_formats).unwrap();
    descriptor().check_formats(second_formats).unwrap();
    assert_eq!(first_formats[0].text.max, 500);
    assert_eq!(second_formats[0].text.max, 1_200);
    assert_eq!(find(first_formats, FormatId::Carousel).media.max_count, 4);
    assert_eq!(find(second_formats, FormatId::Carousel).media.max_count, 2);
    assert_eq!(calls.load(Ordering::SeqCst), 2);
    assert_eq!(fx.instance_requests().await.len(), 2);
    assert_eq!(fx.account_requests().await.len(), 2);
}

#[tokio::test]
async fn redirect_is_permanent() {
    let moved = "this server has moved; connect the account again with its new address";
    let fx = Fx::start().await;
    fx.mount_instance(instance_json()).await;
    fx.mount_account_fn(|_: &Request| {
        ResponseTemplate::new(302).insert_header(
            "location",
            "https://new.example/api/v1/accounts/verify_credentials",
        )
    })
    .await;
    let err = fx
        .client()
        .account_info(&default_account())
        .await
        .unwrap_err();
    assert_eq!(err.retry_class(), RetryClass::Permanent);
    assert!(matches!(err, AgentError::Validation(_)), "{err:?}");
    assert_eq!(reason(&err), moved);

    // While connecting, the moved server is reported on the server field.
    let fx = Fx::start().await;
    fx.mount_instance_fn(|_: &Request| {
        ResponseTemplate::new(301).insert_header("location", "https://new.example/")
    })
    .await;
    let err = fx.verify(&fx.fields()).await.unwrap_err();
    assert_eq!(field_of(&err).as_deref(), Some("server"));
    assert_eq!(reason(&err), moved);
    assert_eq!(err.retry_class(), RetryClass::Permanent);
}

#[tokio::test]
async fn other_403_answers_are_account_unreachable() {
    let fx = Fx::start().await;
    fx.mount_instance(instance_json()).await;
    fx.mount_account_status(403, json!({"error": "Your login is currently disabled"}))
        .await;
    let err = fx
        .client()
        .account_info(&default_account())
        .await
        .unwrap_err();
    assert!(
        matches!(err, AgentError::AccountUnreachable { .. }),
        "{err:?}"
    );
    assert_eq!(err.retry_class(), RetryClass::NeedsReconnect);
    assert_eq!(
        reason(&err),
        "This Mastodon server does not let the account post."
    );

    // A missing scope outside connecting is Authentication with the same message, so the
    // delivery waits for a new token.
    let fx = Fx::start().await;
    fx.mount_instance(instance_json()).await;
    fx.mount_account_status(403, scope_denied_json()).await;
    let err = fx
        .client()
        .account_info(&default_account())
        .await
        .unwrap_err();
    assert!(matches!(err, AgentError::Authentication { .. }), "{err:?}");
    assert_eq!(err.retry_class(), RetryClass::NeedsReconnect);
    assert_eq!(reason(&err), SCOPE_MESSAGE);

    // While connecting, a non-scope 403 on the account check stays AccountUnreachable.
    let fx = Fx::start().await;
    fx.mount_instance(instance_json()).await;
    fx.mount_account_status(403, json!({"error": "Your login is currently disabled"}))
        .await;
    let err = fx.verify(&fx.fields()).await.unwrap_err();
    assert!(
        matches!(err, AgentError::AccountUnreachable { .. }),
        "{err:?}"
    );
    assert_eq!(err.retry_class(), RetryClass::NeedsReconnect);
    assert_eq!(
        reason(&err),
        "This Mastodon server does not let the account post."
    );
    assert!(fx.statuses_list_requests().await.is_empty());
    assert!(fx.status_write_requests().await.is_empty());

    // A non-scope 403 on a write probe is AccountUnreachable too, not a missing scope.
    let fx = Fx::start().await;
    fx.mount_instance(instance_json()).await;
    fx.mount_account(account_json()).await;
    fx.mount_statuses_list_ok().await;
    fx.mount_status_write_status(403, json!({"error": "Your login is currently disabled"}))
        .await;
    fx.mount_media_status(
        422,
        json!({"error": "Validation failed: File can't be blank"}),
    )
    .await;
    let err = fx.verify(&fx.fields()).await.unwrap_err();
    assert!(
        matches!(err, AgentError::AccountUnreachable { .. }),
        "{err:?}"
    );
    assert_eq!(err.retry_class(), RetryClass::NeedsReconnect);
    assert_eq!(
        reason(&err),
        "This Mastodon server does not let the account post."
    );
    assert!(fx.media_requests().await.is_empty());
}

#[tokio::test]
async fn rate_limit_waits_for_the_written_date() {
    let fx = Fx::start().await;
    fx.mount_instance(instance_json()).await;
    fx.mount_account_fn(|_: &Request| {
        ResponseTemplate::new(429).insert_header("X-RateLimit-Reset", "2026-01-01T00:05:00Z")
    })
    .await;
    let err = fx
        .client()
        .account_info(&default_account())
        .await
        .unwrap_err();
    assert_eq!(
        err,
        AgentError::RateLimited {
            retry_after: Some(Duration::from_secs(300))
        }
    );
}

#[tokio::test]
async fn retry_after_is_read_on_every_status() {
    // A 429 with only Retry-After uses it.
    let fx = Fx::start().await;
    fx.mount_instance(instance_json()).await;
    fx.mount_account_fn(|_: &Request| {
        ResponseTemplate::new(429).insert_header("Retry-After", "120")
    })
    .await;
    let err = fx
        .client()
        .account_info(&default_account())
        .await
        .unwrap_err();
    assert_eq!(
        err,
        AgentError::RateLimited {
            retry_after: Some(Duration::from_secs(120))
        }
    );
    assert_eq!(fx.account_requests().await.len(), 1);

    // With both headers, the written X-RateLimit-Reset date wins on a 429.
    let fx = Fx::start().await;
    fx.mount_instance(instance_json()).await;
    fx.mount_account_fn(|_: &Request| {
        ResponseTemplate::new(429)
            .insert_header("Retry-After", "5")
            .insert_header("X-RateLimit-Reset", "2026-01-01T00:05:00Z")
    })
    .await;
    let err = fx
        .client()
        .account_info(&default_account())
        .await
        .unwrap_err();
    assert_eq!(
        err,
        AgentError::RateLimited {
            retry_after: Some(Duration::from_secs(300))
        }
    );

    // A 5xx read with Retry-After carries the wait instead of retrying at once.
    let fx = Fx::start().await;
    fx.mount_instance(instance_json()).await;
    fx.mount_account_fn(|_: &Request| ResponseTemplate::new(503).insert_header("Retry-After", "7"))
        .await;
    let err = fx
        .client()
        .account_info(&default_account())
        .await
        .unwrap_err();
    assert_eq!(
        err,
        AgentError::RateLimited {
            retry_after: Some(Duration::from_secs(7))
        }
    );
    assert_eq!(fx.account_requests().await.len(), 1);
}

#[tokio::test]
async fn accepted_empty_probe_is_refused() {
    let fx = Fx::start().await;
    fx.mount_instance(instance_json()).await;
    fx.mount_account(account_json()).await;
    fx.mount_statuses_list_ok().await;
    fx.mount_status_write_status(200, json!({})).await;
    fx.mount_media_status(
        422,
        json!({"error": "Validation failed: File can't be blank"}),
    )
    .await;
    let err = fx.verify(&fx.fields()).await.unwrap_err();
    assert!(
        matches!(
            err,
            AgentError::Remote {
                status: Some(200),
                ..
            }
        ),
        "{err:?}"
    );
    assert_eq!(err.retry_class(), RetryClass::Permanent);
    assert!(fx.media_requests().await.is_empty());

    let fx = Fx::start().await;
    fx.mount_instance(instance_json()).await;
    fx.mount_account(account_json()).await;
    fx.mount_statuses_list_ok().await;
    fx.mount_status_write_status(
        422,
        json!({"error": "Validation failed: Status can't be blank"}),
    )
    .await;
    fx.mount_media_status(200, json!({})).await;
    let err = fx.verify(&fx.fields()).await.unwrap_err();
    assert!(
        matches!(
            err,
            AgentError::Remote {
                status: Some(200),
                ..
            }
        ),
        "{err:?}"
    );
    assert_eq!(err.retry_class(), RetryClass::Permanent);
}

#[tokio::test]
async fn bad_token_names_access_token() {
    let fx = Fx::start().await;
    fx.mount_instance(instance_json()).await;
    fx.mount_account_status(401, json!({"error": "The access token is invalid"}))
        .await;
    let err = fx.verify(&fx.fields()).await.unwrap_err();
    assert_eq!(field_of(&err).as_deref(), Some("access_token"));
    assert!(
        matches!(err, AgentError::InvalidCredentials { reason: None, .. }),
        "{err:?}"
    );
    assert_eq!(err.retry_class(), RetryClass::Permanent);

    let err = fx
        .client()
        .account_info(&default_account())
        .await
        .unwrap_err();
    assert!(matches!(err, AgentError::Authentication { .. }), "{err:?}");
    assert_eq!(err.retry_class(), RetryClass::NeedsReconnect);
}

#[tokio::test]
async fn revoke_is_unsupported() {
    let fx = Fx::start().await;
    let err = fx.client().revoke().await.unwrap_err();
    assert!(matches!(err, AgentError::Unsupported { .. }), "{err:?}");
}

#[tokio::test]
async fn token_stays_out() {
    const PLANTED: &str = "planted-token-9f8e7d";
    let capture = logs();
    let fx = Fx::start().await;
    fx.mount_instance(instance_json()).await;
    let planted = format!("error for token {ACCESS_TOKEN} and {PLANTED}");
    fx.mount_account_fn(move |_: &Request| {
        ResponseTemplate::new(401).set_body_json(json!({"error": planted.clone()}))
    })
    .await;

    let err = fx
        .client()
        .account_info(&default_account())
        .await
        .unwrap_err();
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
    postit_http::testkit::leak::assert_no_leak(&[ACCESS_TOKEN, PLANTED], &outputs);
    assert!(
        captured.contains("Mastodon"),
        "the log capture missed the request: {captured:?}"
    );
}
