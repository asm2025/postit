#![allow(clippy::unwrap_used, clippy::panic)]

use std::sync::Arc;

use emixdb::dto::Pagination;
use postit_config::ContactsSettings;
use postit_contacts::{
    ContactError, ContactPatch, ContactService, ContactsDeps, NewContactInput, SettableStatus,
    parse_address,
};
use postit_core::{
    ContactId, MERGE_VALUE_MAX_CHARS, SuppressionId, SystemClock, SystemIdGenerator, UserId,
};
use postit_data::contacts::{ContactFilter, SuppressionReason, SuppressionRepo};
use postit_data::email_hash::KEY_CHECK_LABEL;
use postit_data::testkit::{callers, seed_user};
use postit_data::{Capability, OwnerScope};
use postit_jobs::JobQueue;
use sqlx::PgPool;

const KEY: &[u8] = b"contacts-test-key";

fn service(pool: &PgPool) -> ContactService {
    ContactService::new(ContactsDeps {
        pool: pool.clone(),
        clock: Arc::new(SystemClock),
        ids: Arc::new(SystemIdGenerator),
        queue: JobQueue::new(
            pool.clone(),
            Arc::new(SystemIdGenerator),
            Arc::new(SystemClock),
        ),
        hash_key: secrecy::SecretSlice::from(KEY.to_vec()),
        settings: ContactsSettings {
            csv_max_bytes: 1024 * 1024,
            csv_max_rows: 1000,
        },
    })
}

/// `seed_user` skips provisioning, so it has no limits row; this adds one.
async fn set_cap(pool: &PgPool, user: UserId, cap: i32) {
    sqlx::query(
        "INSERT INTO user_limits (user_id, email_daily_cap, contacts_cap, storage_quota_bytes)
         VALUES ($1, 100, $2, 1000000)
         ON CONFLICT (user_id) DO UPDATE SET contacts_cap = EXCLUDED.contacts_cap",
    )
    .bind(user.as_uuid())
    .bind(cap)
    .execute(pool)
    .await
    .unwrap();
}

fn input(email: &str) -> NewContactInput {
    NewContactInput {
        email: email.to_string(),
        first_name: None,
        last_name: None,
        fields: None,
        tags: None,
        locale: None,
        consent_source: "signup form".to_string(),
        consent_at: None,
    }
}

fn page() -> Pagination {
    Pagination {
        page: 1,
        page_size: 50,
    }
}

#[test]
fn key_check_label_is_not_an_address() {
    assert_eq!(parse_address(KEY_CHECK_LABEL), None);
}

async fn audit_count(pool: &PgPool, kind: &str) -> i64 {
    sqlx::query_scalar("SELECT COUNT(*) FROM audit_events WHERE kind = $1")
        .bind(kind)
        .fetch_one(pool)
        .await
        .unwrap()
}

#[test]
fn parse_address_normalizes_and_refuses() {
    assert_eq!(
        parse_address("  Bob@Example.COM ").as_deref(),
        Some("bob@example.com")
    );
    for bad in [
        "",
        "bob",
        "bob@",
        "@example.com",
        "a b@example.com",
        "Bob <bob@example.com>",
        "bob\0@example.com",
        "bob@exa\0mple.com",
    ] {
        assert_eq!(parse_address(bad), None, "{bad:?}");
    }
    let long = format!("{}@example.com", "a".repeat(250));
    assert_eq!(parse_address(&long), None);
}

#[sqlx::test(migrations = "../data/migrations")]
async fn create_requires_consent_source(pool: PgPool) {
    let owner = seed_user(&pool, "active").await;
    set_cap(&pool, owner, 0).await;
    let scope = OwnerScope::own(owner);
    let svc = service(&pool);

    let mut blank = input("bob@example.com");
    blank.consent_source = "   ".to_string();
    assert!(matches!(
        svc.create(&scope, blank).await,
        Err(ContactError::ConsentRequired)
    ));

    let ok = svc.create(&scope, input("bob@example.com")).await.unwrap();
    assert_eq!(ok.consent_source.as_deref(), Some("signup form"));
    assert!(ok.consent_at.is_some());
}

#[sqlx::test(migrations = "../data/migrations")]
async fn create_refuses_invalid_address(pool: PgPool) {
    let owner = seed_user(&pool, "active").await;
    set_cap(&pool, owner, 0).await;
    let svc = service(&pool);
    assert!(matches!(
        svc.create(&OwnerScope::own(owner), input("not an address"))
            .await,
        Err(ContactError::InvalidEmail)
    ));
}

/// The field a NUL in each of a contact's text values is refused under.
fn nul_cases() -> Vec<(&'static str, NewContactInput, ContactPatch)> {
    let nul = || Some("Ad\0a".to_string());
    let mut cases = Vec::new();
    let mut first = input("nul@example.com");
    first.first_name = nul();
    cases.push((
        "first_name",
        first,
        ContactPatch {
            first_name: Some(nul()),
            ..ContactPatch::default()
        },
    ));
    let mut last = input("nul@example.com");
    last.last_name = nul();
    cases.push((
        "last_name",
        last,
        ContactPatch {
            last_name: Some(nul()),
            ..ContactPatch::default()
        },
    ));
    let mut locale = input("nul@example.com");
    locale.locale = nul();
    cases.push((
        "locale",
        locale,
        ContactPatch {
            locale: Some(nul()),
            ..ContactPatch::default()
        },
    ));
    let mut consent = input("nul@example.com");
    consent.consent_source = "sign\0up".to_string();
    cases.push((
        "consent_source",
        consent,
        ContactPatch {
            consent_source: Some("sign\0up".to_string()),
            ..ContactPatch::default()
        },
    ));
    let mut tags = input("nul@example.com");
    tags.tags = Some(vec!["ok".to_string(), "v\0ip".to_string()]);
    cases.push((
        "tags",
        tags,
        ContactPatch {
            tags: Some(vec!["v\0ip".to_string()]),
            ..ContactPatch::default()
        },
    ));
    for fields in [
        serde_json::json!({ "comp\0any": "Acme" }),
        serde_json::json!({ "company": "Ac\0me" }),
        serde_json::json!({ "nested": { "deep": ["x", "y\0"] } }),
    ] {
        let mut with = input("nul@example.com");
        with.fields = fields.as_object().cloned();
        cases.push((
            "fields",
            with,
            ContactPatch {
                fields: Some(fields),
                ..ContactPatch::default()
            },
        ));
    }
    cases
}

#[sqlx::test(migrations = "../data/migrations")]
async fn nul_in_contact_text_is_refused(pool: PgPool) {
    let owner = seed_user(&pool, "active").await;
    set_cap(&pool, owner, 0).await;
    let scope = OwnerScope::own(owner);
    let svc = service(&pool);
    let existing = svc.create(&scope, input("bob@example.com")).await.unwrap();

    for (field, new, patch) in nul_cases() {
        match svc.create(&scope, new).await {
            Err(ContactError::InvalidText { field: got }) => assert_eq!(got, field),
            other => panic!("create with a NUL in {field}: {other:?}"),
        }
        match svc.update(&scope, existing.id, patch).await {
            Err(ContactError::InvalidText { field: got }) => assert_eq!(got, field),
            other => panic!("update with a NUL in {field}: {other:?}"),
        }
    }
    let mut nul_address = input("bob@example.com");
    nul_address.email = "bob\0@example.com".to_string();
    assert!(matches!(
        svc.create(&scope, nul_address).await,
        Err(ContactError::InvalidEmail)
    ));
    let filter = ContactFilter {
        tag: Some("v\0ip".to_string()),
        ..ContactFilter::default()
    };
    assert!(matches!(
        svc.list(&scope, page(), filter).await,
        Err(ContactError::InvalidText { field: "tag" })
    ));
    // Nothing was written, and the contact that was there is unchanged.
    let all = svc
        .list(&scope, page(), ContactFilter::default())
        .await
        .unwrap();
    assert_eq!(all.data.len(), 1);
    assert_eq!(all.data[0], existing);
}

#[sqlx::test(migrations = "../data/migrations")]
async fn nul_in_list_name_is_refused(pool: PgPool) {
    let owner = seed_user(&pool, "active").await;
    let scope = OwnerScope::own(owner);
    let svc = service(&pool);
    assert!(matches!(
        svc.create_list(&scope, "Cust\0omers").await,
        Err(ContactError::InvalidName)
    ));
    let list = svc.create_list(&scope, "Customers").await.unwrap();
    assert!(matches!(
        svc.rename_list(&scope, list.id, "Cust\0omers").await,
        Err(ContactError::InvalidName)
    ));
    assert_eq!(
        svc.lists(&scope, page()).await.unwrap().data[0].name,
        "Customers"
    );
}

#[sqlx::test(migrations = "../data/migrations")]
async fn cap_blocks_new_contact(pool: PgPool) {
    let owner = seed_user(&pool, "active").await;
    set_cap(&pool, owner, 2).await;
    let scope = OwnerScope::own(owner);
    let svc = service(&pool);

    svc.create(&scope, input("a@example.com")).await.unwrap();
    svc.create(&scope, input("b@example.com")).await.unwrap();
    assert!(matches!(
        svc.create(&scope, input("c@example.com")).await,
        Err(ContactError::Limit { cap: 2 })
    ));
}

#[sqlx::test(migrations = "../data/migrations")]
async fn cap_zero_is_unlimited(pool: PgPool) {
    let owner = seed_user(&pool, "active").await;
    set_cap(&pool, owner, 0).await;
    let scope = OwnerScope::own(owner);
    let svc = service(&pool);
    for n in 0..5 {
        svc.create(&scope, input(&format!("u{n}@example.com")))
            .await
            .unwrap();
    }
}

#[sqlx::test(migrations = "../data/migrations")]
async fn update_of_existing_ignores_cap(pool: PgPool) {
    let owner = seed_user(&pool, "active").await;
    set_cap(&pool, owner, 1).await;
    let scope = OwnerScope::own(owner);
    let svc = service(&pool);

    let first = svc.create(&scope, input("a@example.com")).await.unwrap();
    // At the cap: a new address is refused, the same address in another case is not.
    let mut again = input(" A@Example.com ");
    again.first_name = Some("Ann".to_string());
    let updated = svc.create(&scope, again).await.unwrap();
    assert_eq!(updated.id, first.id);
    assert_eq!(updated.first_name.as_deref(), Some("Ann"));
    assert!(matches!(
        svc.create(&scope, input("b@example.com")).await,
        Err(ContactError::Limit { cap: 1 })
    ));
}

#[sqlx::test(migrations = "../data/migrations")]
async fn concurrent_creates_never_pass_cap(pool: PgPool) {
    let owner = seed_user(&pool, "active").await;
    set_cap(&pool, owner, 3).await;
    let scope = OwnerScope::own(owner);
    let svc = Arc::new(service(&pool));
    svc.create(&scope, input("a@example.com")).await.unwrap();
    svc.create(&scope, input("b@example.com")).await.unwrap();

    // One slot left, two writers.
    let tasks: Vec<_> = ["c@example.com", "d@example.com"]
        .into_iter()
        .map(|email| {
            let svc = Arc::clone(&svc);
            let scope = scope.clone();
            tokio::spawn(async move { svc.create(&scope, input(email)).await })
        })
        .collect();
    let mut ok = 0;
    let mut limited = 0;
    for task in tasks {
        match task.await.unwrap() {
            Ok(_) => ok += 1,
            Err(ContactError::Limit { .. }) => limited += 1,
            Err(other) => panic!("unexpected error: {other}"),
        }
    }
    assert_eq!((ok, limited), (1, 1));
    let total = svc
        .list(&scope, page(), ContactFilter::default())
        .await
        .unwrap();
    assert_eq!(total.total, 3);
}

#[sqlx::test(migrations = "../data/migrations")]
async fn update_changes_fields_and_status(pool: PgPool) {
    let owner = seed_user(&pool, "active").await;
    set_cap(&pool, owner, 0).await;
    let scope = OwnerScope::own(owner);
    let svc = service(&pool);
    let contact = svc.create(&scope, input("a@example.com")).await.unwrap();

    let patched = svc
        .update(
            &scope,
            contact.id,
            ContactPatch {
                first_name: Some(Some("Ann".to_string())),
                status: Some(SettableStatus::Unsubscribed),
                ..ContactPatch::default()
            },
        )
        .await
        .unwrap();
    assert_eq!(patched.first_name.as_deref(), Some("Ann"));
    assert_eq!(patched.email, "a@example.com");
    assert_eq!(patched.status.as_str(), "unsubscribed");

    assert!(matches!(
        svc.update(
            &scope,
            contact.id,
            ContactPatch {
                consent_source: Some(" ".to_string()),
                ..ContactPatch::default()
            },
        )
        .await,
        Err(ContactError::ConsentRequired)
    ));
    assert!(matches!(
        svc.update(
            &scope,
            ContactId::from_uuid(uuid::Uuid::now_v7()),
            ContactPatch::default()
        )
        .await,
        Err(ContactError::NotFound)
    ));
}

#[sqlx::test(migrations = "../data/migrations")]
async fn view_delegate_cannot_create_or_update(pool: PgPool) {
    let owner = seed_user(&pool, "active").await;
    set_cap(&pool, owner, 0).await;
    let who = callers(&pool, owner, &[]).await;
    let svc = service(&pool);
    let contact = svc
        .create(&who.owner, input("a@example.com"))
        .await
        .unwrap();

    assert!(matches!(
        svc.create(&who.view, input("b@example.com")).await,
        Err(ContactError::Forbidden(Capability::Edit))
    ));
    assert!(matches!(
        svc.update(
            &who.view,
            contact.id,
            ContactPatch {
                first_name: Some(Some("Ann".to_string())),
                ..ContactPatch::default()
            },
        )
        .await,
        Err(ContactError::Forbidden(Capability::Edit))
    ));
    let unchanged = svc.get(&who.owner, contact.id).await.unwrap();
    assert_eq!(unchanged.first_name, None);
}

#[sqlx::test(migrations = "../data/migrations")]
async fn update_resubscribing_suppressed_address_is_refused(pool: PgPool) {
    let owner = seed_user(&pool, "active").await;
    set_cap(&pool, owner, 0).await;
    let scope = OwnerScope::own(owner);
    let svc = service(&pool);
    let contact = svc.create(&scope, input("a@example.com")).await.unwrap();
    let mut conn = pool.acquire().await.unwrap();
    SuppressionRepo::add(
        &mut conn,
        &scope,
        KEY,
        "a@example.com",
        SuppressionReason::Unsubscribed,
    )
    .await
    .unwrap();
    drop(conn);

    assert!(matches!(
        svc.update(
            &scope,
            contact.id,
            ContactPatch {
                status: Some(SettableStatus::Subscribed),
                ..ContactPatch::default()
            },
        )
        .await,
        Err(ContactError::Suppressed)
    ));
    let still = svc.get(&scope, contact.id).await.unwrap();
    assert_eq!(still.status.as_str(), "unsubscribed");
}

#[sqlx::test(migrations = "../data/migrations")]
async fn delete_list_audits(pool: PgPool) {
    let owner = seed_user(&pool, "active").await;
    set_cap(&pool, owner, 0).await;
    let scope = OwnerScope::own(owner);
    let svc = service(&pool);
    let list = svc.create_list(&scope, "News").await.unwrap();
    let contact = svc.create(&scope, input("a@example.com")).await.unwrap();
    svc.add_member(&scope, list.id, &[contact.id])
        .await
        .unwrap();

    svc.delete_list(&scope, list.id).await.unwrap();

    assert_eq!(audit_count(&pool, "contact_list_deleted").await, 1);
    let details: serde_json::Value =
        sqlx::query_scalar("SELECT details FROM audit_events WHERE kind = 'contact_list_deleted'")
            .fetch_one(&pool)
            .await
            .unwrap();
    assert_eq!(details["members"], 1);
    assert_eq!(details["list_id"], list.id.to_string());
    assert!(!details.to_string().contains("example.com"));
    // The contact stays.
    svc.get(&scope, contact.id).await.unwrap();
    assert!(matches!(
        svc.delete_list(&scope, list.id).await,
        Err(ContactError::NotFound)
    ));
    assert_eq!(audit_count(&pool, "contact_list_deleted").await, 1);
}

#[sqlx::test(migrations = "../data/migrations")]
async fn remove_suppression_audits(pool: PgPool) {
    let owner = seed_user(&pool, "active").await;
    set_cap(&pool, owner, 0).await;
    let who = callers(&pool, owner, &[]).await;
    let svc = service(&pool);
    let mut conn = pool.acquire().await.unwrap();
    SuppressionRepo::add(
        &mut conn,
        &who.owner,
        KEY,
        "a@example.com",
        SuppressionReason::Bounced,
    )
    .await
    .unwrap();
    SuppressionRepo::add(
        &mut conn,
        &who.owner,
        KEY,
        "b@example.com",
        SuppressionReason::Manual,
    )
    .await
    .unwrap();
    drop(conn);
    let entries = svc.suppressions(&who.owner, page()).await.unwrap().data;
    let bounce = entries
        .iter()
        .find(|s| s.reason == SuppressionReason::Bounced)
        .unwrap()
        .id;
    let manual = entries
        .iter()
        .find(|s| s.reason == SuppressionReason::Manual)
        .unwrap()
        .id;

    // A delegate may not remove one.
    assert!(matches!(
        svc.remove_suppression(&who.edit, bounce).await,
        Err(ContactError::Forbidden(Capability::OwnerOnly))
    ));
    assert!(matches!(
        svc.remove_suppression(&who.owner, manual).await,
        Err(ContactError::NotRemovable)
    ));
    assert_eq!(audit_count(&pool, "suppression_removed").await, 0);

    svc.remove_suppression(&who.owner, bounce).await.unwrap();
    assert_eq!(audit_count(&pool, "suppression_removed").await, 1);
    let details: serde_json::Value =
        sqlx::query_scalar("SELECT details FROM audit_events WHERE kind = 'suppression_removed'")
            .fetch_one(&pool)
            .await
            .unwrap();
    assert_eq!(details["suppression_id"], bounce.to_string());
    assert!(!details.to_string().contains("example.com"));
    assert!(matches!(
        svc.remove_suppression(&who.owner, SuppressionId::from_uuid(uuid::Uuid::now_v7()))
            .await,
        Err(ContactError::NotFound)
    ));
}

#[sqlx::test(migrations = "../data/migrations")]
async fn create_merges_custom_fields_into_an_existing_contact(pool: PgPool) {
    let owner = seed_user(&pool, "active").await;
    set_cap(&pool, owner, 0).await;
    let scope = OwnerScope::own(owner);
    let svc = service(&pool);
    let fields = |value: serde_json::Value| match value {
        serde_json::Value::Object(map) => Some(map),
        other => unreachable!("not an object: {other}"),
    };
    let mut first = input("a@example.com");
    first.fields = fields(serde_json::json!({"plan": "pro", "city": "Cairo"}));
    svc.create(&scope, first).await.unwrap();
    let mut again = input("a@example.com");
    again.fields = fields(serde_json::json!({"city": "Giza"}));
    let merged = svc.create(&scope, again).await.unwrap();
    // Always an object: a non-object can no longer reach the merge and turn it into an array.
    assert_eq!(
        merged.fields,
        serde_json::json!({"plan": "pro", "city": "Giza"})
    );
}

/// The field each over-long merge value is refused under, at one character past the maximum.
fn too_long_cases() -> Vec<(&'static str, NewContactInput, ContactPatch)> {
    let long = || Some("\u{e9}".repeat(MERGE_VALUE_MAX_CHARS + 1));
    let mut first = input("long@example.com");
    first.first_name = long();
    let mut last = input("long@example.com");
    last.last_name = long();
    let mut cases = vec![
        (
            "first_name",
            first,
            ContactPatch {
                first_name: Some(long()),
                ..ContactPatch::default()
            },
        ),
        (
            "last_name",
            last,
            ContactPatch {
                last_name: Some(long()),
                ..ContactPatch::default()
            },
        ),
    ];
    // A custom field fills a merge tag as text: a string as it is, anything else as JSON.
    for fields in [
        serde_json::json!({ "company": "x".repeat(MERGE_VALUE_MAX_CHARS + 1) }),
        serde_json::json!({ "seats": vec![1; MERGE_VALUE_MAX_CHARS] }),
    ] {
        let mut with = input("long@example.com");
        with.fields = fields.as_object().cloned();
        cases.push((
            "fields",
            with,
            ContactPatch {
                fields: Some(fields),
                ..ContactPatch::default()
            },
        ));
    }
    cases
}

#[sqlx::test(migrations = "../data/migrations")]
async fn merge_values_over_the_maximum_are_refused(pool: PgPool) {
    let owner = seed_user(&pool, "active").await;
    set_cap(&pool, owner, 0).await;
    let scope = OwnerScope::own(owner);
    let svc = service(&pool);
    let existing = svc.create(&scope, input("bob@example.com")).await.unwrap();

    for (field, new, patch) in too_long_cases() {
        match svc.create(&scope, new).await {
            Err(ContactError::TooLong { field: got }) => assert_eq!(got, field),
            other => panic!("create with a long {field}: {other:?}"),
        }
        match svc.update(&scope, existing.id, patch).await {
            Err(ContactError::TooLong { field: got }) => assert_eq!(got, field),
            other => panic!("update with a long {field}: {other:?}"),
        }
    }

    // At the maximum, in characters rather than bytes, every value is kept.
    let most = "\u{e9}".repeat(MERGE_VALUE_MAX_CHARS);
    let mut at = input("most@example.com");
    at.first_name = Some(most.clone());
    at.last_name = Some(most.clone());
    at.fields = serde_json::json!({ "company": most }).as_object().cloned();
    let saved = svc.create(&scope, at).await.unwrap();
    assert_eq!(saved.first_name.as_deref(), Some(most.as_str()));
    let patched = svc
        .update(
            &scope,
            existing.id,
            ContactPatch {
                last_name: Some(Some(most.clone())),
                ..ContactPatch::default()
            },
        )
        .await
        .unwrap();
    assert_eq!(patched.last_name.as_deref(), Some(most.as_str()));
}
