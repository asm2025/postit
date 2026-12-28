#![allow(clippy::unwrap_used)]

use axum::body::Body;
use axum::http::{Method, Request, StatusCode, header};
use postit_api::testkit::{ADMIN_SUB, TestApp};
use serde_json::json;
use sqlx::PgPool;

const PATH: &str = "/api/v1/me/preferences";

#[sqlx::test(migrations = "../data/migrations")]
async fn get_returns_default_locale(pool: PgPool) {
    let app = TestApp::start(pool).await;
    let res = app
        .call(Method::GET, PATH, Some(&app.token(ADMIN_SUB)), None)
        .await;
    assert_eq!(res.status, StatusCode::OK);
    assert_eq!(res.body["locale"], "en-US");
}

#[sqlx::test(migrations = "../data/migrations")]
async fn put_sets_locale_and_get_reflects_it(pool: PgPool) {
    let app = TestApp::start(pool).await;
    let token = app.token(ADMIN_SUB);
    let put = app
        .call(
            Method::PUT,
            PATH,
            Some(&token),
            Some(json!({"locale": "en-US"})),
        )
        .await;
    assert_eq!(put.status, StatusCode::OK);
    assert_eq!(put.body["locale"], "en-US");
    let get = app.call(Method::GET, PATH, Some(&token), None).await;
    assert_eq!(get.body["locale"], "en-US");
    let back = app
        .call(
            Method::PUT,
            PATH,
            Some(&token),
            Some(json!({"locale": "en-US"})),
        )
        .await;
    assert_eq!(back.body["locale"], "en-US");
}

#[sqlx::test(migrations = "../data/migrations")]
async fn put_rejects_unsupported_locale(pool: PgPool) {
    let app = TestApp::start(pool).await;
    let token = app.token(ADMIN_SUB);
    for tag in ["fr", "en"] {
        let res = app
            .call(
                Method::PUT,
                PATH,
                Some(&token),
                Some(json!({"locale": tag})),
            )
            .await;
        assert_eq!(res.status, StatusCode::UNPROCESSABLE_ENTITY, "{tag}");
        assert_eq!(res.body["code"], "validation_failed", "{tag}");
    }
    let get = app.call(Method::GET, PATH, Some(&token), None).await;
    assert_eq!(get.body["locale"], "en-US");
}

#[sqlx::test(migrations = "../data/migrations")]
async fn pending_user_can_read_and_change(pool: PgPool) {
    let app = TestApp::start(pool).await;
    let bob = app.token("bob");
    let me = app.call(Method::GET, "/api/v1/me", Some(&bob), None).await;
    assert_eq!(me.body["status"], "pending");
    let get = app.call(Method::GET, PATH, Some(&bob), None).await;
    assert_eq!(get.status, StatusCode::OK);
    let put = app
        .call(
            Method::PUT,
            PATH,
            Some(&bob),
            Some(json!({"locale": "en-US"})),
        )
        .await;
    assert_eq!(put.status, StatusCode::OK);
    assert_eq!(put.body["locale"], "en-US");
}

#[sqlx::test(migrations = "../data/migrations")]
async fn disabled_user_is_rejected(pool: PgPool) {
    let app = TestApp::start(pool).await;
    let admin = app.token(ADMIN_SUB);
    let bob = app.token("bob");
    let me = app.call(Method::GET, "/api/v1/me", Some(&bob), None).await;
    let id = me.body["id"].as_str().unwrap_or_default().to_owned();
    let path = format!("/api/v1/users/{id}");
    for status in ["active", "disabled"] {
        let res = app
            .call(
                Method::PATCH,
                &path,
                Some(&admin),
                Some(json!({ "status": status })),
            )
            .await;
        assert_eq!(res.status, StatusCode::OK, "{status}");
    }
    for (method, body) in [
        (Method::GET, None),
        (Method::PUT, Some(json!({"locale": "en-US"}))),
    ] {
        let res = app.call(method, PATH, Some(&bob), body).await;
        assert_eq!(res.status, StatusCode::FORBIDDEN);
        assert_eq!(res.body["code"], "account_disabled");
    }
}

#[sqlx::test(migrations = "../data/migrations")]
async fn users_only_see_their_own(pool: PgPool) {
    let app = TestApp::start(pool).await;
    let (a, b) = (app.token(ADMIN_SUB), app.token("bob"));
    let put = app
        .call(
            Method::PUT,
            PATH,
            Some(&a),
            Some(json!({"locale": "en-US"})),
        )
        .await;
    assert_eq!(put.status, StatusCode::OK);
    let theirs = app.call(Method::GET, PATH, Some(&b), None).await;
    assert_eq!(theirs.body["locale"], "en-US");
}

#[sqlx::test(migrations = "../data/migrations")]
async fn act_as_header_does_not_reach_another_user(pool: PgPool) {
    let app = TestApp::start(pool).await;
    let admin = app.token(ADMIN_SUB);
    let bob = app.token("bob");
    let bob_id = app
        .call(Method::GET, "/api/v1/me", Some(&bob), None)
        .await
        .body["id"]
        .as_str()
        .unwrap_or_default()
        .to_owned();
    // Preferences are the caller's own: the header is refused, exactly as for `GET /me`.
    for (method, body) in [
        (Method::GET, Body::empty()),
        (
            Method::PUT,
            Body::from(json!({"locale": "en-US"}).to_string()),
        ),
    ] {
        let req = Request::builder()
            .method(method)
            .uri(PATH)
            .header(header::AUTHORIZATION, format!("Bearer {admin}"))
            .header(header::CONTENT_TYPE, "application/json")
            .header("x-postit-act-as", &bob_id)
            .body(body)
            .unwrap_or_else(|e| unreachable!("{e}"));
        let res = app.send(req).await;
        assert_eq!(res.status, StatusCode::FORBIDDEN);
        assert_eq!(res.body["code"], "owner_only");
    }
    let theirs = app.call(Method::GET, PATH, Some(&bob), None).await;
    assert_eq!(theirs.body["locale"], "en-US");
}

#[sqlx::test(migrations = "../data/migrations")]
async fn unauthenticated_is_401(pool: PgPool) {
    let app = TestApp::start(pool).await;
    for (method, body) in [
        (Method::GET, None),
        (Method::PUT, Some(json!({"locale": "en-US"}))),
    ] {
        let res = app.call(method, PATH, None, body).await;
        assert_eq!(res.status, StatusCode::UNAUTHORIZED);
        assert_eq!(res.body["code"], "unauthenticated");
    }
}

fn switch<'a>(body: &'a serde_json::Value, kind: &str) -> &'a serde_json::Value {
    body["switches"]
        .as_array()
        .and_then(|a| a.iter().find(|s| s["kind"] == kind))
        .unwrap_or_else(|| unreachable!("no switch for {kind}"))
}

#[sqlx::test(migrations = "../data/migrations")]
async fn get_returns_every_kind_with_defaults(pool: PgPool) {
    let app = TestApp::start(pool).await;
    let res = app
        .call(Method::GET, PATH, Some(&app.token(ADMIN_SUB)), None)
        .await;
    assert_eq!(res.status, StatusCode::OK);
    assert!(res.body["timezone"].is_null());
    assert_eq!(res.body["email_notifications"], true);
    assert_eq!(res.body["comment_digest"], false);
    let kinds: Vec<_> = postit_core::NotificationKind::ALL
        .iter()
        .map(postit_core::NotificationKind::as_str)
        .collect();
    let got: Vec<_> = res.body["switches"]
        .as_array()
        .unwrap_or_else(|| unreachable!("switches"))
        .iter()
        .map(|s| s["kind"].as_str().unwrap_or_default().to_owned())
        .collect();
    assert_eq!(got, kinds);
    let failed = switch(&res.body, "delivery_failed");
    assert_eq!(failed["push"], true);
    assert_eq!(failed["email"], true);
    let published = switch(&res.body, "delivery_published");
    assert!(published["email"].is_null());
}

#[sqlx::test(migrations = "../data/migrations")]
async fn put_creates_missing_row(pool: PgPool) {
    let app = TestApp::start(pool.clone()).await;
    let token = app.token(ADMIN_SUB);
    let me = app
        .call(Method::GET, "/api/v1/me", Some(&token), None)
        .await;
    let id = me.body["id"].as_str().unwrap_or_default().to_owned();
    sqlx::query("DELETE FROM user_preferences WHERE user_id = $1::uuid")
        .bind(&id)
        .execute(&pool)
        .await
        .unwrap_or_else(|e| unreachable!("{e}"));
    let put = app
        .call(
            Method::PUT,
            PATH,
            Some(&token),
            Some(json!({"comment_digest": true})),
        )
        .await;
    assert_eq!(put.status, StatusCode::OK);
    assert_eq!(put.body["comment_digest"], true);
    assert_eq!(put.body["locale"], "en-US");
}

#[sqlx::test(migrations = "../data/migrations")]
async fn put_applies_only_given_fields(pool: PgPool) {
    let app = TestApp::start(pool).await;
    let token = app.token(ADMIN_SUB);
    let put = app
        .call(
            Method::PUT,
            PATH,
            Some(&token),
            Some(json!({
                "locale": "en-US",
                "timezone": "Asia/Riyadh",
                "switches": [{"kind": "delivery_failed", "email": false}],
            })),
        )
        .await;
    assert_eq!(put.status, StatusCode::OK, "{}", put.body);
    let again = app
        .call(
            Method::PUT,
            PATH,
            Some(&token),
            Some(json!({"email_notifications": false, "switches": [{"kind": "new_comments", "push": false}]})),
        )
        .await;
    assert_eq!(again.status, StatusCode::OK);
    assert_eq!(again.body["locale"], "en-US");
    assert_eq!(again.body["timezone"], "Asia/Riyadh");
    assert_eq!(again.body["email_notifications"], false);
    assert_eq!(switch(&again.body, "delivery_failed")["email"], false);
    assert_eq!(switch(&again.body, "delivery_failed")["push"], true);
    assert_eq!(switch(&again.body, "new_comments")["push"], false);
}

#[sqlx::test(migrations = "../data/migrations")]
async fn null_fields_are_unchanged(pool: PgPool) {
    let app = TestApp::start(pool).await;
    let token = app.token(ADMIN_SUB);
    app.call(
        Method::PUT,
        PATH,
        Some(&token),
        Some(json!({"locale": "en-US", "timezone": "Asia/Kolkata", "comment_digest": true})),
    )
    .await;
    let put = app
        .call(
            Method::PUT,
            PATH,
            Some(&token),
            Some(json!({
                "locale": null, "timezone": null, "email_notifications": null,
                "comment_digest": null, "switches": null,
            })),
        )
        .await;
    assert_eq!(put.status, StatusCode::OK, "{}", put.body);
    assert_eq!(put.body["locale"], "en-US");
    assert_eq!(put.body["timezone"], "Asia/Kolkata");
    assert_eq!(put.body["comment_digest"], true);
    assert_eq!(put.body["email_notifications"], true);
}

#[sqlx::test(migrations = "../data/migrations")]
async fn invalid_timezone_is_422(pool: PgPool) {
    let app = TestApp::start(pool).await;
    let token = app.token(ADMIN_SUB);
    let before = app.call(Method::GET, PATH, Some(&token), None).await;
    let res = app
        .call(
            Method::PUT,
            PATH,
            Some(&token),
            Some(json!({"timezone": "Mars/Olympus-secret"})),
        )
        .await;
    assert_eq!(res.status, StatusCode::UNPROCESSABLE_ENTITY);
    assert_eq!(res.body["code"], "validation_failed");
    let text = res.body.to_string();
    assert!(text.contains("timezone"), "{text}");
    assert!(!text.contains("Olympus-secret"), "{text}");
    let after = app.call(Method::GET, PATH, Some(&token), None).await;
    assert_eq!(after.body["timezone"], before.body["timezone"]);
}

#[sqlx::test(migrations = "../data/migrations")]
async fn email_switch_on_info_kind_is_422(pool: PgPool) {
    let app = TestApp::start(pool).await;
    let token = app.token(ADMIN_SUB);
    let res = app
        .call(
            Method::PUT,
            PATH,
            Some(&token),
            Some(json!({"switches": [{"kind": "delivery_published", "email": true}]})),
        )
        .await;
    assert_eq!(res.status, StatusCode::UNPROCESSABLE_ENTITY);
    assert_eq!(res.body["code"], "validation_failed");
    assert!(res.body.to_string().contains("switches"));
}

#[test]
fn locale_is_an_enum_in_openapi() {
    let doc = serde_json::to_value(postit_api::openapi::openapi())
        .unwrap_or_else(|e| unreachable!("{e}"));
    let schemas = &doc["components"]["schemas"];
    assert_eq!(schemas["LocaleDto"]["enum"], json!(["en-US"]));
    let update = &schemas["UpdatePreferences"]["properties"]["locale"];
    assert!(update.to_string().contains("LocaleDto"), "{update}");
}

#[sqlx::test(migrations = "../data/migrations")]
async fn act_as_is_owner_only(pool: PgPool) {
    let app = TestApp::start(pool).await;
    let admin = app.token(ADMIN_SUB);
    let bob = app.token("bob");
    let bob_id = app
        .call(Method::GET, "/api/v1/me", Some(&bob), None)
        .await
        .body["id"]
        .as_str()
        .unwrap_or_default()
        .to_owned();
    for (method, body) in [
        (Method::GET, Body::empty()),
        (
            Method::PUT,
            Body::from(json!({"comment_digest": true}).to_string()),
        ),
    ] {
        let req = Request::builder()
            .method(method)
            .uri(PATH)
            .header(header::AUTHORIZATION, format!("Bearer {admin}"))
            .header(header::CONTENT_TYPE, "application/json")
            .header("x-postit-act-as", &bob_id)
            .body(body)
            .unwrap_or_else(|e| unreachable!("{e}"));
        let res = app.send(req).await;
        assert_eq!(res.status, StatusCode::FORBIDDEN);
        assert_eq!(res.body["code"], "owner_only");
    }
}

#[sqlx::test(migrations = "../data/migrations")]
async fn preferences_show_setup_fields(pool: PgPool) {
    let app = TestApp::start(pool).await;
    let token = app.token(ADMIN_SUB);
    let fresh = app.call(Method::GET, PATH, Some(&token), None).await;
    assert!(
        fresh.body["setup_completed_at"].is_null(),
        "{:?}",
        fresh.body
    );
    assert_eq!(fresh.body["checklist_dismissed"], false);

    let put = app
        .call(
            Method::PUT,
            PATH,
            Some(&token),
            Some(json!({"setup_completed": true, "checklist_dismissed": true})),
        )
        .await;
    assert_eq!(put.status, StatusCode::OK, "{:?}", put.body);
    let at = put.body["setup_completed_at"].as_str().unwrap().to_owned();
    assert_eq!(put.body["checklist_dismissed"], true);

    // Idempotent: the first time stays.
    let again = app
        .call(
            Method::PUT,
            PATH,
            Some(&token),
            Some(json!({"setup_completed": true})),
        )
        .await;
    assert_eq!(again.body["setup_completed_at"], at.as_str());
    let get = app.call(Method::GET, PATH, Some(&token), None).await;
    assert_eq!(get.body["setup_completed_at"], at.as_str());
    assert_eq!(get.body["checklist_dismissed"], true);
    let undo = app
        .call(
            Method::PUT,
            PATH,
            Some(&token),
            Some(json!({"checklist_dismissed": false})),
        )
        .await;
    assert_eq!(undo.body["checklist_dismissed"], false);
    assert_eq!(undo.body["setup_completed_at"], at.as_str());
}

#[sqlx::test(migrations = "../data/migrations")]
async fn setup_completed_false_is_422(pool: PgPool) {
    let app = TestApp::start(pool).await;
    let token = app.token(ADMIN_SUB);
    let res = app
        .call(
            Method::PUT,
            PATH,
            Some(&token),
            Some(json!({"setup_completed": false})),
        )
        .await;
    assert_eq!(res.status, StatusCode::UNPROCESSABLE_ENTITY);
    assert_eq!(res.body["code"], "validation_failed");
    // Not even after it was completed.
    app.call(
        Method::PUT,
        PATH,
        Some(&token),
        Some(json!({"setup_completed": true})),
    )
    .await;
    let res = app
        .call(
            Method::PUT,
            PATH,
            Some(&token),
            Some(json!({"setup_completed": false})),
        )
        .await;
    assert_eq!(res.status, StatusCode::UNPROCESSABLE_ENTITY);
    let get = app.call(Method::GET, PATH, Some(&token), None).await;
    assert!(get.body["setup_completed_at"].is_string());
}

#[sqlx::test(migrations = "../data/migrations")]
async fn week_settings_round_trip(pool: PgPool) {
    let app = TestApp::start(pool).await;
    let token = app.token(ADMIN_SUB);
    let get = app.call(Method::GET, PATH, Some(&token), None).await;
    assert_eq!(get.status, StatusCode::OK);
    assert_eq!(get.body["week_starts_on"], json!(null));
    assert_eq!(get.body["work_days"], json!(null));

    let put = app
        .call(
            Method::PUT,
            PATH,
            Some(&token),
            Some(json!({
                "week_starts_on": "saturday",
                "work_days": ["sunday", "monday", "wednesday"],
            })),
        )
        .await;
    assert_eq!(put.status, StatusCode::OK, "{}", put.body);
    assert_eq!(put.body["week_starts_on"], "saturday");
    assert_eq!(
        put.body["work_days"],
        json!(["monday", "wednesday", "sunday"])
    );

    let timezone = app
        .call(
            Method::PUT,
            PATH,
            Some(&token),
            Some(json!({"timezone": "Asia/Tokyo"})),
        )
        .await;
    assert_eq!(timezone.status, StatusCode::OK, "{}", timezone.body);
    assert_eq!(timezone.body["week_starts_on"], "saturday");
    assert_eq!(
        timezone.body["work_days"],
        json!(["monday", "wednesday", "sunday"])
    );

    let cleared = app
        .call(
            Method::PUT,
            PATH,
            Some(&token),
            Some(json!({"week_starts_on": null, "work_days": null})),
        )
        .await;
    assert_eq!(cleared.status, StatusCode::OK, "{}", cleared.body);
    assert_eq!(cleared.body["week_starts_on"], json!(null));
    assert_eq!(cleared.body["work_days"], json!(null));
}

#[sqlx::test(migrations = "../data/migrations")]
async fn invalid_week_settings_are_422(pool: PgPool) {
    let app = TestApp::start(pool).await;
    let token = app.token(ADMIN_SUB);
    let before = app.call(Method::GET, PATH, Some(&token), None).await;
    for body in [
        json!({"week_starts_on": "Monday"}),
        json!({"week_starts_on": ""}),
        json!({"work_days": []}),
        json!({"work_days": ["monday", "monday"]}),
        json!({"work_days": ["funday"]}),
        json!({"work_days": [null]}),
    ] {
        let res = app
            .call(Method::PUT, PATH, Some(&token), Some(body.clone()))
            .await;
        assert_eq!(
            res.status,
            StatusCode::UNPROCESSABLE_ENTITY,
            "{body}: {}",
            res.body
        );
        assert_eq!(res.body["code"], "validation_failed", "{body}");
        let after = app.call(Method::GET, PATH, Some(&token), None).await;
        assert_eq!(
            after.body["week_starts_on"], before.body["week_starts_on"],
            "{body}"
        );
        assert_eq!(after.body["work_days"], before.body["work_days"], "{body}");
    }
}

#[sqlx::test(migrations = "../data/migrations")]
async fn week_settings_belong_to_the_caller(pool: PgPool) {
    let app = TestApp::start(pool).await;
    let (a, b) = (app.token(ADMIN_SUB), app.token("bob"));
    let put = app
        .call(
            Method::PUT,
            PATH,
            Some(&a),
            Some(json!({
                "week_starts_on": "saturday",
                "work_days": ["sunday", "monday"],
            })),
        )
        .await;
    assert_eq!(put.status, StatusCode::OK, "{}", put.body);
    let theirs = app.call(Method::GET, PATH, Some(&b), None).await;
    assert_eq!(theirs.status, StatusCode::OK);
    assert_eq!(theirs.body["week_starts_on"], json!(null));
    assert_eq!(theirs.body["work_days"], json!(null));
}

#[sqlx::test(migrations = "../data/migrations")]
async fn zone_is_null_until_saved(pool: PgPool) {
    let app = TestApp::start(pool).await;
    let res = app
        .call(Method::GET, PATH, Some(&app.token(ADMIN_SUB)), None)
        .await;
    assert_eq!(res.status, StatusCode::OK);
    assert_eq!(res.body["timezone"], json!(null));
}

#[sqlx::test(migrations = "../data/migrations")]
async fn device_zone_fills_only_an_unset_zone(pool: PgPool) {
    let app = TestApp::start(pool).await;
    let token = app.token(ADMIN_SUB);

    let tokyo = app
        .call(
            Method::PUT,
            PATH,
            Some(&token),
            Some(json!({"device_timezone": "Asia/Tokyo"})),
        )
        .await;
    assert_eq!(tokyo.status, StatusCode::OK, "{}", tokyo.body);
    assert_eq!(tokyo.body["timezone"], "Asia/Tokyo");

    let paris = app
        .call(
            Method::PUT,
            PATH,
            Some(&token),
            Some(json!({"device_timezone": "Europe/Paris"})),
        )
        .await;
    assert_eq!(paris.status, StatusCode::OK, "{}", paris.body);
    assert_eq!(paris.body["timezone"], "Asia/Tokyo");

    let chosen_utc = app
        .call(
            Method::PUT,
            PATH,
            Some(&token),
            Some(json!({"timezone": "UTC"})),
        )
        .await;
    assert_eq!(chosen_utc.status, StatusCode::OK, "{}", chosen_utc.body);
    assert_eq!(chosen_utc.body["timezone"], "UTC");

    let device_again = app
        .call(
            Method::PUT,
            PATH,
            Some(&token),
            Some(json!({"device_timezone": "Europe/Paris"})),
        )
        .await;
    assert_eq!(device_again.status, StatusCode::OK, "{}", device_again.body);
    assert_eq!(device_again.body["timezone"], "UTC");

    let changed = app
        .call(
            Method::PUT,
            PATH,
            Some(&token),
            Some(json!({"timezone": "Europe/Paris"})),
        )
        .await;
    assert_eq!(changed.status, StatusCode::OK, "{}", changed.body);
    assert_eq!(changed.body["timezone"], "Europe/Paris");

    let bob = app.token("bob");
    let both = app
        .call(
            Method::PUT,
            PATH,
            Some(&bob),
            Some(json!({"timezone": "UTC", "device_timezone": "Asia/Tokyo"})),
        )
        .await;
    assert_eq!(both.status, StatusCode::OK, "{}", both.body);
    assert_eq!(both.body["timezone"], "UTC");
}

#[sqlx::test(migrations = "../data/migrations")]
async fn invalid_device_zone_is_422(pool: PgPool) {
    let app = TestApp::start(pool).await;
    let token = app.token(ADMIN_SUB);
    let before = app.call(Method::GET, PATH, Some(&token), None).await;
    let res = app
        .call(
            Method::PUT,
            PATH,
            Some(&token),
            Some(json!({"device_timezone": "Mars/Olympus"})),
        )
        .await;
    assert_eq!(res.status, StatusCode::UNPROCESSABLE_ENTITY);
    assert_eq!(res.body["code"], "validation_failed");
    let text = res.body.to_string();
    assert!(text.contains("device_timezone"), "{text}");
    assert!(!text.contains("Olympus"), "{text}");
    let after = app.call(Method::GET, PATH, Some(&token), None).await;
    assert_eq!(after.body["timezone"], before.body["timezone"]);
}

#[sqlx::test(migrations = "../data/migrations")]
async fn setup_fields_refuse_act_as(pool: PgPool) {
    let app = TestApp::start(pool).await;
    let admin = app.token(ADMIN_SUB);
    let bob = app.token("bob");
    let bob_id = app
        .call(Method::GET, "/api/v1/me", Some(&bob), None)
        .await
        .body["id"]
        .as_str()
        .unwrap_or_default()
        .to_owned();
    let req = Request::builder()
        .method(Method::PUT)
        .uri(PATH)
        .header(header::AUTHORIZATION, format!("Bearer {admin}"))
        .header(header::CONTENT_TYPE, "application/json")
        .header("x-postit-act-as", &bob_id)
        .body(Body::from(
            json!({"setup_completed": true, "checklist_dismissed": true}).to_string(),
        ))
        .unwrap_or_else(|e| unreachable!("{e}"));
    let res = app.send(req).await;
    assert_eq!(res.status, StatusCode::FORBIDDEN);
    assert_eq!(res.body["code"], "owner_only");
    let bobs = app.call(Method::GET, PATH, Some(&bob), None).await;
    assert!(bobs.body["setup_completed_at"].is_null());
    assert_eq!(bobs.body["checklist_dismissed"], false);
}
