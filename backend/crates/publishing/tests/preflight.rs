//! The account preflight: accounts with a delivery due within the hour are checked
//! with the platform unless they were checked within the hour.
#![allow(clippy::unwrap_used, clippy::panic)]

mod common;

use chrono::{Duration, Utc};
use common::{JobSpec, account_status, create_job, fixture, run, state};
use postit_agent_mock::InfoScript;
use postit_core::{AccountId, DeliveryState, ParkReason};
use postit_publishing::preflight::run_preflight;
use sqlx::PgPool;

/// Sets the account's last good check `minutes` ago, or never.
async fn checked(pool: &PgPool, account: AccountId, minutes: Option<i64>) {
    sqlx::query("UPDATE connected_accounts SET last_checked_at = $2 WHERE id = $1")
        .bind(account.as_uuid())
        .bind(minutes.map(|m| Utc::now() - Duration::minutes(m)))
        .execute(pool)
        .await
        .unwrap();
}

async fn last_checked(pool: &PgPool, account: AccountId) -> Option<chrono::DateTime<Utc>> {
    sqlx::query_scalar("SELECT last_checked_at FROM connected_accounts WHERE id = $1")
        .bind(account.as_uuid())
        .fetch_one(pool)
        .await
        .unwrap()
}

#[sqlx::test(migrations = "../data/migrations")]
async fn preflight_detects_revoked_credential(pool: PgPool) {
    let fx = fixture(&pool).await;
    let dispatch = create_job(&pool, fx.env.owner, &[fx.account], JobSpec::live()).await[0];
    checked(&pool, fx.account, Some(120)).await;
    // The platform no longer accepts the stored token.
    fx.script.set_account_info(InfoScript::AuthFailed);

    let asked = run_preflight(&fx.service).await.unwrap();

    assert_eq!(asked, 1);
    assert_eq!(
        account_status(&pool, fx.account).await,
        ("needs_reconnect".to_owned(), "needs_reconnect".to_owned())
    );
    // The delivery parks when it comes due instead of reaching the platform.
    run(&fx.service, dispatch).await;
    assert_eq!(
        state(&pool, dispatch.delivery).await,
        DeliveryState::Parked(ParkReason::AccountNeedsReconnect)
    );
    assert_eq!(fx.script.posts(), [] as [postit_agent_mock::MockPost; 0]);
}

#[sqlx::test(migrations = "../data/migrations")]
async fn preflight_stamps_a_good_account(pool: PgPool) {
    let fx = fixture(&pool).await;
    create_job(&pool, fx.env.owner, &[fx.account], JobSpec::live()).await;
    checked(&pool, fx.account, None).await;

    let asked = run_preflight(&fx.service).await.unwrap();

    assert_eq!(asked, 1);
    assert!(last_checked(&pool, fx.account).await.is_some());
    assert_eq!(
        account_status(&pool, fx.account).await,
        ("active".to_owned(), "active".to_owned())
    );
}

#[sqlx::test(migrations = "../data/migrations")]
async fn preflight_skips_recently_checked_accounts(pool: PgPool) {
    let fx = fixture(&pool).await;
    create_job(&pool, fx.env.owner, &[fx.account], JobSpec::live()).await;
    checked(&pool, fx.account, Some(10)).await;
    fx.script.set_account_info(InfoScript::AuthFailed);

    let asked = run_preflight(&fx.service).await.unwrap();

    assert_eq!(asked, 0);
    assert_eq!(
        account_status(&pool, fx.account).await,
        ("active".to_owned(), "active".to_owned())
    );
}

#[sqlx::test(migrations = "../data/migrations")]
async fn preflight_skips_accounts_with_nothing_due_soon(pool: PgPool) {
    let fx = fixture(&pool).await;
    // Due in three hours, and a dry run due now: neither needs the account checked yet.
    create_job(
        &pool,
        fx.env.owner,
        &[fx.account],
        JobSpec {
            scheduled_at: Utc::now() + Duration::hours(3),
            ..JobSpec::live()
        },
    )
    .await;
    create_job(&pool, fx.env.owner, &[fx.account], JobSpec::dry_run()).await;
    checked(&pool, fx.account, None).await;
    fx.script.set_account_info(InfoScript::AuthFailed);

    let asked = run_preflight(&fx.service).await.unwrap();

    assert_eq!(asked, 0);
    assert_eq!(
        account_status(&pool, fx.account).await,
        ("active".to_owned(), "active".to_owned())
    );
}

// ----- smaller-copy questions -----

use common::{connect, notices, save_formats, upload};
use postit_core::{
    DeliveryId, FormatId, FormatSpec, MediaAssetId, MediaKind, MediaRules, Notice,
    NotificationKind, TextMeasure, TextRules,
};
use postit_publishing::preflight::ask_smaller_copy_questions_with_page_limit;

fn image_format(max_bytes: u64) -> FormatSpec {
    FormatSpec {
        id: FormatId::Image,
        text: TextRules {
            measure: TextMeasure::Graphemes,
            max: 500,
            required: false,
            includes_link_and_tags: false,
        },
        media: MediaRules {
            min_count: 0,
            max_count: 4,
            kinds: vec![MediaKind::Image],
            mime_types: vec!["image/png".to_owned()],
            max_bytes: Some(max_bytes),
            max_pixels: None,
            shrink_images: true,
            ..MediaRules::none()
        },
        selected_by: None,
    }
}

async fn big_photo(fx: &common::Fixture, name: &str, bytes: u64) -> MediaAssetId {
    let id = upload(&fx.env, name).await;
    sqlx::query(
        "UPDATE media_assets SET bytes = $2, width = 1000, height = 1000, animated = false WHERE id = $1",
    )
    .bind(id.as_uuid())
    .bind(i64::try_from(bytes).unwrap())
    .execute(&fx.env.pool)
    .await
    .unwrap();
    id
}

async fn asked_at(pool: &PgPool, id: DeliveryId) -> Option<chrono::DateTime<Utc>> {
    sqlx::query_scalar("SELECT smaller_copies_asked_at FROM deliveries WHERE id = $1")
        .bind(id.as_uuid())
        .fetch_one(pool)
        .await
        .unwrap()
}

async fn question_count(fx: &common::Fixture) -> usize {
    notices(&fx.env.pool, fx.env.owner)
        .await
        .iter()
        .filter(|notice| notice.kind() == NotificationKind::SmallerCopyQuestion)
        .count()
}

#[sqlx::test(migrations = "../data/migrations")]
async fn question_is_asked_within_the_hour(pool: PgPool) {
    let fx = fixture(&pool).await;
    let second = connect(&fx.accounts, &fx.env.scope, "second").await;
    let formats = vec![image_format(2_000_000)];
    // The account checked in this run gets its limits from the check.
    fx.script.set_formats(Some(formats.clone()));
    // The account checked 20 minutes ago keeps its saved limits and is not checked again.
    save_formats(&fx.env, second, Some(&formats)).await;
    checked(&pool, second, Some(20)).await;
    let photo = big_photo(&fx, "big.png", 5_100_000).await;

    let dispatches = create_job(
        &pool,
        fx.env.owner,
        &[fx.account, second],
        JobSpec {
            media: vec![photo],
            ..JobSpec::live()
        },
    )
    .await;
    let answered = run_preflight(&fx.service).await.unwrap();

    assert_eq!(answered, 1, "only the never-checked account is checked");
    assert_eq!(question_count(&fx).await, 2);
    for dispatch in dispatches {
        assert!(
            asked_at(&pool, dispatch.delivery).await.is_some(),
            "{:?}",
            dispatch.delivery
        );
    }
}

#[sqlx::test(migrations = "../data/migrations")]
async fn question_is_asked_once(pool: PgPool) {
    let fx = fixture(&pool).await;
    let formats = vec![image_format(2_000_000)];
    save_formats(&fx.env, fx.account, Some(&formats)).await;
    checked(&pool, fx.account, Some(20)).await;
    let photo = big_photo(&fx, "big.png", 5_100_000).await;
    let dispatch = create_job(
        &pool,
        fx.env.owner,
        &[fx.account],
        JobSpec {
            media: vec![photo],
            ..JobSpec::live()
        },
    )
    .await
    .remove(0);

    for _ in 0..3 {
        run_preflight(&fx.service).await.unwrap();
    }

    assert_eq!(question_count(&fx).await, 1);
    assert!(asked_at(&pool, dispatch.delivery).await.is_some());
}

#[sqlx::test(migrations = "../data/migrations")]
async fn nothing_to_ask_sends_nothing(pool: PgPool) {
    let fx = fixture(&pool).await;
    save_formats(&fx.env, fx.account, Some(&[image_format(10_000_000)])).await;
    checked(&pool, fx.account, Some(20)).await;
    let photo = big_photo(&fx, "big.png", 5_100_000).await;
    let dispatch = create_job(
        &pool,
        fx.env.owner,
        &[fx.account],
        JobSpec {
            media: vec![photo],
            ..JobSpec::live()
        },
    )
    .await
    .remove(0);

    run_preflight(&fx.service).await.unwrap();

    assert_eq!(question_count(&fx).await, 0);
    assert_eq!(
        asked_at(&pool, dispatch.delivery).await,
        None,
        "nothing to ask leaves the stamp empty"
    );

    // The limit drops 10 minutes later: the delivery is still unasked, so it is asked now.
    save_formats(&fx.env, fx.account, Some(&[image_format(2_000_000)])).await;
    run_preflight(&fx.service).await.unwrap();

    assert_eq!(question_count(&fx).await, 1);
    assert!(asked_at(&pool, dispatch.delivery).await.is_some());
}

#[sqlx::test(migrations = "../data/migrations")]
async fn nothing_to_ask_hides_nobody(pool: PgPool) {
    let fx = fixture(&pool).await;
    save_formats(&fx.env, fx.account, Some(&[image_format(2_000_000)])).await;
    checked(&pool, fx.account, Some(20)).await;
    let small = upload(&fx.env, "small.png").await;
    let big = big_photo(&fx, "big.png", 5_100_000).await;

    // Three deliveries due first need no question; the fourth, due last, does.
    let mut dispatches = Vec::new();
    for i in 0..4 {
        let media = if i == 3 { big } else { small };
        let dispatch = create_job(
            &pool,
            fx.env.owner,
            &[fx.account],
            JobSpec {
                media: vec![media],
                scheduled_at: Utc::now() - Duration::seconds(4 - i),
                ..JobSpec::live()
            },
        )
        .await
        .remove(0);
        dispatches.push(dispatch);
    }

    // A page of two would return only the first two, in every run, without paging in one run.
    ask_smaller_copy_questions_with_page_limit(&fx.service, 2)
        .await
        .unwrap();

    assert_eq!(question_count(&fx).await, 1);
    for (i, dispatch) in dispatches.iter().enumerate() {
        let stamp = asked_at(&pool, dispatch.delivery).await;
        assert_eq!(stamp.is_some(), i == 3, "delivery {i}");
    }
}

#[sqlx::test(migrations = "../data/migrations")]
async fn question_is_not_asked_beyond_the_hour(pool: PgPool) {
    let fx = fixture(&pool).await;
    save_formats(&fx.env, fx.account, Some(&[image_format(2_000_000)])).await;
    checked(&pool, fx.account, Some(20)).await;
    let photo = big_photo(&fx, "big.png", 5_100_000).await;
    let dispatch = create_job(
        &pool,
        fx.env.owner,
        &[fx.account],
        JobSpec {
            media: vec![photo],
            scheduled_at: Utc::now() + Duration::hours(2),
            ..JobSpec::live()
        },
    )
    .await
    .remove(0);

    run_preflight(&fx.service).await.unwrap();

    assert_eq!(question_count(&fx).await, 0);
    assert_eq!(asked_at(&pool, dispatch.delivery).await, None);
}

#[sqlx::test(migrations = "../data/migrations")]
async fn question_skips_dry_runs_and_canceled_jobs(pool: PgPool) {
    let fx = fixture(&pool).await;
    save_formats(&fx.env, fx.account, Some(&[image_format(2_000_000)])).await;
    checked(&pool, fx.account, Some(20)).await;
    let photo = big_photo(&fx, "big.png", 5_100_000).await;
    let dry = create_job(
        &pool,
        fx.env.owner,
        &[fx.account],
        JobSpec {
            media: vec![photo],
            ..JobSpec::dry_run()
        },
    )
    .await
    .remove(0);
    let canceled = create_job(
        &pool,
        fx.env.owner,
        &[fx.account],
        JobSpec {
            media: vec![photo],
            ..JobSpec::live()
        },
    )
    .await
    .remove(0);
    sqlx::query(
        "UPDATE publish_jobs SET canceled_at = now()
         WHERE id = (SELECT job_id FROM deliveries WHERE id = $1)",
    )
    .bind(canceled.delivery.as_uuid())
    .execute(&pool)
    .await
    .unwrap();

    run_preflight(&fx.service).await.unwrap();

    assert_eq!(question_count(&fx).await, 0);
    assert_eq!(asked_at(&pool, dry.delivery).await, None);
    assert_eq!(asked_at(&pool, canceled.delivery).await, None);
}

#[sqlx::test(migrations = "../data/migrations")]
async fn question_paging_breaks_ties_on_equal_due_times(pool: PgPool) {
    let fx = fixture(&pool).await;
    save_formats(&fx.env, fx.account, Some(&[image_format(2_000_000)])).await;
    checked(&pool, fx.account, Some(20)).await;
    let photo = big_photo(&fx, "big.png", 5_100_000).await;
    // Every delivery is due at the same instant; a page of two must still reach all four.
    let due = Utc::now() - Duration::seconds(1);
    let mut dispatches = Vec::new();
    for _ in 0..4 {
        dispatches.push(
            create_job(
                &pool,
                fx.env.owner,
                &[fx.account],
                JobSpec {
                    media: vec![photo],
                    scheduled_at: due,
                    ..JobSpec::live()
                },
            )
            .await
            .remove(0),
        );
    }

    ask_smaller_copy_questions_with_page_limit(&fx.service, 2)
        .await
        .unwrap();

    assert_eq!(question_count(&fx).await, 4);
    for dispatch in dispatches {
        assert!(asked_at(&pool, dispatch.delivery).await.is_some());
    }
}

#[sqlx::test(migrations = "../data/migrations")]
async fn asking_calls_no_platform(pool: PgPool) {
    let fx = fixture(&pool).await;
    let formats = vec![image_format(2_000_000)];
    fx.script.set_formats(Some(formats));
    let photo = big_photo(&fx, "big.png", 5_100_000).await;
    // The account is unchecked, so the preflight's check calls the mock once.
    create_job(
        &pool,
        fx.env.owner,
        &[fx.account],
        JobSpec {
            media: vec![photo],
            ..JobSpec::live()
        },
    )
    .await;

    let calls_before = fx.script.remote_calls();
    let seen_before = fx.script.seen_remote_ids().len();
    run_preflight(&fx.service).await.unwrap();

    assert_eq!(question_count(&fx).await, 1);
    // Only the check's account_info reached the platform; asking called nothing.
    assert_eq!(fx.script.seen_remote_ids().len() - seen_before, 1);
    assert_eq!(fx.script.remote_calls() - calls_before, 1);
    assert_eq!(fx.script.mutating_calls(), 0);
    assert_eq!(fx.script.posts(), [] as [postit_agent_mock::MockPost; 0]);
}

#[sqlx::test(migrations = "../data/migrations")]
async fn parking_after_the_question_still_notifies(pool: PgPool) {
    let fx = fixture(&pool).await;
    save_formats(&fx.env, fx.account, Some(&[image_format(2_000_000)])).await;
    checked(&pool, fx.account, Some(20)).await;
    let photo = big_photo(&fx, "big.png", 5_100_000).await;
    let dispatch = create_job(
        &pool,
        fx.env.owner,
        &[fx.account],
        JobSpec {
            media: vec![photo],
            ..JobSpec::live()
        },
    )
    .await
    .remove(0);

    run_preflight(&fx.service).await.unwrap();
    assert_eq!(question_count(&fx).await, 1);

    run(&fx.service, dispatch).await;

    assert_eq!(
        state(&pool, dispatch.delivery).await,
        DeliveryState::Parked(ParkReason::SmallerCopyNotAgreed)
    );
    let all = notices(&fx.env.pool, fx.env.owner).await;
    assert_eq!(
        all.iter()
            .filter(|n| n.kind() == NotificationKind::DeliveryParked)
            .count(),
        1
    );
    assert!(matches!(
        all.iter().find(|n| n.kind() == NotificationKind::DeliveryParked),
        Some(Notice::DeliveryParked(n)) if n.park_reason == Some(ParkReason::SmallerCopyNotAgreed)
    ));
}
