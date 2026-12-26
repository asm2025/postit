//! Mastodon through the engine: an account connected through `AccountService`, posts created
//! and published through `PublishingService`, real files in the real media store, against a
//! fake HTTPS Mastodon server without the idempotency key lock (4.5 mode).
#![allow(
    clippy::unwrap_used,
    clippy::expect_used,
    clippy::panic,
    clippy::needless_pass_by_value
)]

mod campaign;
mod mastodon_support;

use chrono::{DateTime, Duration, TimeZone as _, Utc};
use mastodon_support::{Fx, StatusBehavior, fixture, large_noisy_jpeg, world};
use postit_core::{NotificationKind, ViolationCode};
use postit_data::audit::AuditContext;
use postit_oauth::AccountError;
use postit_publishing::preflight::run_preflight;
use sqlx::PgPool;

fn noon() -> DateTime<Utc> {
    Utc.with_ymd_and_hms(2026, 1, 1, 12, 0, 0).unwrap()
}

fn statuses_with_text(fx: &Fx, text: &str) -> Vec<mastodon_support::StatusView> {
    fx.mastodon
        .statuses()
        .into_iter()
        .filter(|status| status.text == text)
        .collect()
}

#[sqlx::test(migrations = "../data/migrations")]
async fn server_limit_is_used_everywhere(pool: PgPool) {
    let world = world().await;
    world.mastodon.set_text_limit(1_000);
    let fx = fixture(&pool, &world, true, noon(), None).await;
    let account = fx.connect().await;
    let text = "a".repeat(800);

    // 800 characters fit the server's 1,000: the check route passes and the post publishes.
    let (post, version) = fx.create_post(&text, &[], &[account]).await;
    let report = fx
        .publishing
        .posts()
        .validate_post(&fx.scope, post, Some(vec![account]), None, false)
        .await
        .unwrap();
    assert!(report.valid(), "{report:?}");
    let dispatch = fx
        .publish_post(post, version, &[account], None, &[])
        .await
        .remove(0);
    fx.run(dispatch).await;
    assert_eq!(fx.state(dispatch.delivery).await, "published");
    let statuses = fx.mastodon.statuses();
    assert_eq!(statuses.len(), 1);
    assert_eq!(statuses[0].text, text);

    // The server drops to 500 and a check refreshes the account: the check route now refuses.
    fx.mastodon.set_text_limit(500);
    fx.accounts
        .check(&fx.scope, account, AuditContext::default())
        .await
        .unwrap();
    let report = fx
        .publishing
        .posts()
        .validate_post(&fx.scope, post, Some(vec![account]), None, false)
        .await
        .unwrap();
    assert!(!report.valid(), "{report:?}");
    let violations = &report.targets[0].violations;
    assert!(
        violations.iter().any(|violation| {
            violation.code == ViolationCode::TextTooLong
                && violation
                    .params
                    .get("max")
                    .and_then(serde_json::Value::as_u64)
                    == Some(500)
        }),
        "{violations:?}"
    );
}

#[sqlx::test(migrations = "../data/migrations")]
async fn lost_answer_that_landed(pool: PgPool) {
    let world = world().await;
    let fx = fixture(&pool, &world, true, noon(), None).await;
    let account = fx.connect().await;
    fx.mastodon
        .set_status_behavior(StatusBehavior::LostAfterStore);

    let dispatch = fx
        .publish_job("Maybe posted", &[], &[account], &[])
        .await
        .remove(0);
    fx.run(dispatch).await;
    assert_eq!(fx.state(dispatch.delivery).await, "outcome_unknown");
    assert_eq!(fx.mastodon.statuses().len(), 1);
    assert_eq!(fx.mastodon.status_post_count(), 1);

    // The first reconcile round finds the post.
    fx.reconcile(dispatch.delivery).await;
    assert_eq!(fx.state(dispatch.delivery).await, "published");
    let status = fx.mastodon.statuses().remove(0);
    let answer = fx.answer(dispatch.delivery).await;
    assert_eq!(answer.remote_id.as_deref(), Some(status.id.as_str()));
    assert_eq!(answer.remote_url.as_deref(), Some(status.url.as_str()));
    assert_eq!(fx.mastodon.statuses().len(), 1);
    assert_eq!(fx.mastodon.status_post_count(), 1);
}

#[sqlx::test(migrations = "../data/migrations")]
async fn same_text_from_two_jobs(pool: PgPool) {
    let start = noon();
    let world = world().await;
    let fx = fixture(&pool, &world, true, start, None).await;
    let account = fx.connect().await;

    let first = fx
        .publish_job("Same text", &[], &[account], &[])
        .await
        .remove(0);
    fx.run(first).await;
    assert_eq!(fx.state(first.delivery).await, "published");
    let first_status = fx.mastodon.statuses().remove(0);
    assert_eq!(fx.mastodon.status_post_count(), 1);

    // A minute later the same text goes to the same account, and its answer is lost before
    // the server stores it.
    fx.clock.set(start + Duration::minutes(1));
    fx.mastodon
        .set_status_behavior(StatusBehavior::LostBeforeStore);
    let second = fx
        .publish_job("Same text", &[], &[account], &[])
        .await
        .remove(0);
    fx.run(second).await;
    assert_eq!(fx.state(second.delivery).await, "outcome_unknown");
    assert_eq!(fx.mastodon.statuses().len(), 1);
    assert_eq!(fx.mastodon.status_post_count(), 2);

    // In the first 10 minutes reconcile says too early and no new POST is sent.
    fx.clock.set(start + Duration::minutes(5));
    fx.reconcile(second.delivery).await;
    assert_eq!(fx.state(second.delivery).await, "outcome_unknown");
    assert_eq!(fx.mastodon.status_post_count(), 2);
    assert_eq!(fx.mastodon.statuses().len(), 1);

    // Past 10 minutes the first job's post is known to belong to another delivery, so the
    // second is absent.
    fx.mastodon.set_status_behavior(StatusBehavior::Ok);
    fx.clock
        .set(start + Duration::minutes(11) + Duration::seconds(1));
    fx.reconcile(second.delivery).await;
    assert_eq!(fx.state(second.delivery).await, "pending");

    fx.clock.set(start + Duration::minutes(13));
    fx.run_current(second.delivery).await;
    assert_eq!(fx.state(second.delivery).await, "published");
    assert_eq!(fx.mastodon.statuses().len(), 2);
    assert_eq!(statuses_with_text(&fx, "Same text").len(), 2);

    let first_answer = fx.answer(first.delivery).await;
    let second_answer = fx.answer(second.delivery).await;
    assert_eq!(
        first_answer.remote_id.as_deref(),
        Some(first_status.id.as_str())
    );
    assert_ne!(second_answer.remote_id, first_answer.remote_id);
    assert_ne!(second_answer.remote_url, first_answer.remote_url);
    assert_ne!(
        second_answer.remote_id.as_deref(),
        Some(first_status.id.as_str()),
        "the second delivery must not take the first job's post as its own"
    );
    assert_eq!(fx.mastodon.status_post_count(), 3);
}

#[sqlx::test(migrations = "../data/migrations")]
async fn lost_answer_that_did_not(pool: PgPool) {
    let start = noon();
    let world = world().await;
    let fx = fixture(&pool, &world, true, start, None).await;
    let account = fx.connect().await;
    fx.mastodon
        .set_status_behavior(StatusBehavior::LostBeforeStore);

    let dispatch = fx
        .publish_job("Maybe not posted", &[], &[account], &[])
        .await
        .remove(0);
    fx.run(dispatch).await;
    assert_eq!(fx.state(dispatch.delivery).await, "outcome_unknown");
    assert_eq!(fx.mastodon.statuses().len(), 0);
    assert_eq!(fx.mastodon.status_post_count(), 1);

    // No second POST in the first 10 minutes.
    fx.reconcile(dispatch.delivery).await;
    assert_eq!(fx.state(dispatch.delivery).await, "outcome_unknown");
    fx.clock.set(start + Duration::minutes(5));
    fx.reconcile(dispatch.delivery).await;
    assert_eq!(fx.state(dispatch.delivery).await, "outcome_unknown");
    assert_eq!(fx.mastodon.status_post_count(), 1);
    assert_eq!(fx.mastodon.statuses().len(), 0);

    // After 10 minutes it is absent, and the retry sends one POST.
    fx.clock
        .set(start + Duration::minutes(10) + Duration::seconds(1));
    fx.reconcile(dispatch.delivery).await;
    assert_eq!(fx.state(dispatch.delivery).await, "pending");
    assert_eq!(fx.mastodon.status_post_count(), 1);

    fx.mastodon.set_status_behavior(StatusBehavior::Ok);
    fx.clock.set(start + Duration::minutes(12));
    fx.run_current(dispatch.delivery).await;
    assert_eq!(fx.state(dispatch.delivery).await, "published");
    assert_eq!(fx.mastodon.status_post_count(), 2);
    assert_eq!(fx.mastodon.statuses().len(), 1);
}

#[sqlx::test(migrations = "../data/migrations")]
async fn post_that_appears_after_absent_is_found(pool: PgPool) {
    let start = noon();
    let world = world().await;
    let fx = fixture(&pool, &world, true, start, None).await;
    let account = fx.connect().await;
    fx.mastodon
        .set_status_behavior(StatusBehavior::LostAfterStore);

    let dispatch = fx
        .publish_job("Late post", &[], &[account], &[])
        .await
        .remove(0);
    fx.run(dispatch).await;
    assert_eq!(fx.state(dispatch.delivery).await, "outcome_unknown");
    let status = fx.mastodon.statuses().remove(0);
    assert_eq!(fx.mastodon.status_post_count(), 1);

    // The post is not visible when reconcile first decides absence.
    fx.mastodon.set_visible(&status.id, false);
    fx.clock
        .set(start + Duration::minutes(10) + Duration::seconds(1));
    fx.reconcile(dispatch.delivery).await;
    assert_eq!(fx.state(dispatch.delivery).await, "pending");

    // The post appears later. The retry comes 70 minutes after the first attempt, past the
    // idempotency key's one hour; it looks first and finds it.
    fx.mastodon.set_visible(&status.id, true);
    fx.clock.set(start + Duration::minutes(70));
    fx.run_current(dispatch.delivery).await;
    assert_eq!(fx.state(dispatch.delivery).await, "published");
    assert_eq!(fx.mastodon.statuses().len(), 1);
    assert_eq!(fx.mastodon.status_post_count(), 1);
    let answer = fx.answer(dispatch.delivery).await;
    assert_eq!(answer.remote_id.as_deref(), Some(status.id.as_str()));
    assert_eq!(answer.remote_url.as_deref(), Some(status.url.as_str()));
}

#[sqlx::test(migrations = "../data/migrations")]
async fn owner_retry_looks_first(pool: PgPool) {
    let start = noon();
    let world = world().await;
    let fx = fixture(&pool, &world, true, start, None).await;
    let account = fx.connect().await;

    // The owner's retry finds the post: it publishes that receipt and sends nothing.
    fx.mastodon
        .set_status_behavior(StatusBehavior::LostBeforeStore);
    let found = fx
        .publish_job("found me", &[], &[account], &[])
        .await
        .remove(0);
    fx.run(found).await;
    assert_eq!(fx.state(found.delivery).await, "outcome_unknown");
    let found_status = fx
        .mastodon
        .add_status("found me", 0, start + Duration::minutes(1));
    let posts_before = fx.mastodon.status_post_count();
    fx.mastodon.set_status_behavior(StatusBehavior::Ok);
    fx.clock.set(start + Duration::minutes(2));
    let retried = fx
        .publishing
        .retry(
            &fx.scope,
            found.delivery,
            true,
            true,
            AuditContext::default(),
        )
        .await
        .unwrap();
    fx.run(retried).await;
    assert_eq!(fx.state(found.delivery).await, "published");
    assert_eq!(
        fx.answer(found.delivery).await.remote_id.as_deref(),
        Some(found_status.as_str())
    );
    assert_eq!(
        fx.mastodon.status_post_count(),
        posts_before,
        "a found repeat sends nothing"
    );
    assert_eq!(statuses_with_text(&fx, "found me").len(), 1);

    // Several matches: the owner's retry sends because the risk was acknowledged.
    fx.clock.set(start + Duration::minutes(5));
    fx.mastodon
        .set_status_behavior(StatusBehavior::LostBeforeStore);
    let several = fx
        .publish_job("several", &[], &[account], &[])
        .await
        .remove(0);
    fx.run(several).await;
    assert_eq!(fx.state(several.delivery).await, "outcome_unknown");
    fx.mastodon
        .add_status("several", 0, start + Duration::minutes(6));
    fx.mastodon
        .add_status("several", 0, start + Duration::minutes(6));
    let posts_before = fx.mastodon.status_post_count();
    fx.mastodon.set_status_behavior(StatusBehavior::Ok);
    fx.clock.set(start + Duration::minutes(7));
    let retried = fx
        .publishing
        .retry(
            &fx.scope,
            several.delivery,
            true,
            true,
            AuditContext::default(),
        )
        .await
        .unwrap();
    fx.run(retried).await;
    assert_eq!(fx.state(several.delivery).await, "published");
    assert_eq!(
        fx.mastodon.status_post_count(),
        posts_before + 1,
        "the owner accepted the risk, so the retry sends"
    );
    assert_eq!(statuses_with_text(&fx, "several").len(), 3);

    // Several matches on an automatic retry: it sends nothing and ends unresolvable.
    fx.clock.set(start + Duration::minutes(10));
    fx.mastodon
        .set_status_behavior(StatusBehavior::LostBeforeStore);
    let automatic = fx
        .publish_job("automatic", &[], &[account], &[])
        .await
        .remove(0);
    fx.run(automatic).await;
    assert_eq!(fx.state(automatic.delivery).await, "outcome_unknown");
    fx.mastodon.set_status_behavior(StatusBehavior::Ok);
    fx.clock
        .set(start + Duration::minutes(20) + Duration::seconds(1));
    fx.reconcile(automatic.delivery).await;
    assert_eq!(fx.state(automatic.delivery).await, "pending");
    fx.mastodon
        .add_status("automatic", 0, start + Duration::minutes(21));
    fx.mastodon
        .add_status("automatic", 0, start + Duration::minutes(21));
    let posts_before = fx.mastodon.status_post_count();
    fx.clock.set(start + Duration::minutes(22));
    fx.run_current(automatic.delivery).await;
    assert_eq!(fx.state(automatic.delivery).await, "outcome_unknown");
    assert_eq!(
        fx.mastodon.status_post_count(),
        posts_before,
        "an automatic retry without an accepted risk sends nothing"
    );
    fx.reconcile(automatic.delivery).await;
    assert_eq!(fx.state(automatic.delivery).await, "parked");
    assert_eq!(
        fx.answer(automatic.delivery).await.parked_reason,
        Some(postit_core::ParkReason::OutcomeUnresolvable)
    );
    assert_eq!(statuses_with_text(&fx, "automatic").len(), 2);
}

#[sqlx::test(migrations = "../data/migrations")]
async fn lowered_photo_limit_asks(pool: PgPool) {
    let start = noon();
    let world = world().await;
    let fx = fixture(&pool, &world, true, start, None).await;
    let account = fx.connect().await;
    let photo = fx.upload("large.jpg", large_noisy_jpeg()).await;
    let assets = fx.media.service.assets(&fx.scope, &[photo]).await.unwrap();
    let original = assets[0].bytes;
    assert!(original > 2_000_000, "{original}");

    // Confirmed while the server's limit is high, and due within the hour.
    let due = start + Duration::minutes(30);
    let dispatch = fx
        .publish_job_at("A large photo", &[photo], &[account], due, &[])
        .await
        .remove(0);
    assert_eq!(fx.state(dispatch.delivery).await, "pending");

    // The server drops its photo limit to 1,000,000 bytes.
    let lowered = 1_000_000_u64;
    assert!(original > lowered);
    fx.mastodon.set_image_size_limit(lowered);

    // The preflight checks the account within the hour and asks the owner the question.
    let checked = run_preflight(&fx.publishing).await.unwrap();
    assert_eq!(checked, 1, "the account was checked within the hour");
    let notices = fx.notices().await;
    assert_eq!(
        notices
            .iter()
            .filter(|notice| notice.kind() == NotificationKind::SmallerCopyQuestion)
            .count(),
        1,
        "{notices:?}"
    );
    let asked: Option<DateTime<Utc>> =
        sqlx::query_scalar("SELECT smaller_copies_asked_at FROM deliveries WHERE id = $1")
            .bind(dispatch.delivery.as_uuid())
            .fetch_one(&pool)
            .await
            .unwrap();
    assert!(asked.is_some());

    // Agreeing publishes a copy under the new limit.
    fx.publishing
        .agree_smaller_copies(
            &fx.scope,
            dispatch.delivery,
            &[photo],
            true,
            AuditContext::default(),
        )
        .await
        .unwrap();
    assert_eq!(fx.state(dispatch.delivery).await, "pending");
    fx.clock.set(due + Duration::minutes(1));
    fx.run_current(dispatch.delivery).await;
    assert_eq!(fx.state(dispatch.delivery).await, "published");
    let uploads = fx.mastodon.uploads();
    assert_eq!(uploads.len(), 1, "{uploads:?}");
    assert!(
        uploads[0].bytes <= usize::try_from(lowered).unwrap(),
        "uploaded {} bytes, over the new limit {lowered}",
        uploads[0].bytes
    );
    assert!(uploads[0].bytes < usize::try_from(original).unwrap());
    let statuses = fx.mastodon.statuses();
    assert_eq!(statuses.len(), 1);
    assert_eq!(statuses[0].media_count, 1);
}

#[sqlx::test(migrations = "../data/migrations")]
async fn private_server_needs_the_setting(pool: PgPool) {
    let world = world().await;
    let closed = fixture(&pool, &world, false, noon(), None).await;
    let err = closed.start_credentials().await.unwrap_err();
    match err {
        AccountError::CredentialsInvalid { field, reason, .. } => {
            assert_eq!(field.as_deref(), Some("server"));
            assert_eq!(
                reason.expect("the agent's message").en.as_ref(),
                "postit could not reach this server. Check the server name and try again."
            );
        }
        other => panic!("a private Mastodon server must be refused by default: {other:?}"),
    }
    assert!(
        world
            .tls
            .mock
            .received_requests()
            .await
            .unwrap_or_default()
            .is_empty(),
        "a refused private host was called anyway"
    );

    let open = fixture(&pool, &world, true, noon(), Some(closed.owner)).await;
    let account = open.connect().await;
    assert_eq!(open.account_status(account).await.0, "active");
    let dispatch = open
        .publish_job("Hello from a private server", &[], &[account], &[])
        .await
        .remove(0);
    open.run(dispatch).await;
    assert_eq!(open.state(dispatch.delivery).await, "published");
}
