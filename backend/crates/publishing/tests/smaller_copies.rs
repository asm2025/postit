//! Holding a post until its owner agrees to send a smaller copy.
#![allow(clippy::unwrap_used, clippy::panic, clippy::too_many_lines)]

mod common;

use chrono::{Duration, Utc};
use common::{
    Fixture, JobSpec, account_units, attempts, connect, create_job, fixture, last_error, make_due,
    queued, run, save_formats, state, upload,
};
use postit_core::{
    AccountId, DeliveryId, DeliveryState, FormatId, FormatSpec, MediaAssetId, MediaKind,
    MediaRules, NoticeCode, ParkReason, PostId, PostKind, PostVersion, TextMeasure, TextRules,
};
use postit_data::audit::AuditContext;
use postit_data::publishing::DeliveryRepo;
use postit_data::publishing::sweep::{Sweep, UnparkInput};
use postit_publishing::{
    PostDraft, PostMediaInput, PublishDelivery, PublishInput, PublishingError, PublishingService,
    run_publish,
};
use serde_json::json;
use sqlx::PgPool;
use uuid::Uuid;

fn ctx() -> AuditContext {
    AuditContext::default()
}

fn image_format(
    max_bytes: Option<u64>,
    max_pixels: Option<u64>,
    shrink_images: bool,
) -> FormatSpec {
    image_format_with_id(max_bytes, max_pixels, shrink_images, FormatId::Image)
}

fn image_format_with_id(
    max_bytes: Option<u64>,
    max_pixels: Option<u64>,
    shrink_images: bool,
    id: FormatId,
) -> FormatSpec {
    FormatSpec {
        id,
        text: TextRules {
            measure: TextMeasure::Graphemes,
            max: 500,
            required: false,
            includes_link_and_tags: false,
        },
        media: MediaRules {
            min_count: 1,
            max_count: 4,
            kinds: vec![MediaKind::Image],
            mime_types: vec!["image/png".to_owned()],
            max_bytes,
            max_pixels,
            shrink_images,
            ..MediaRules::none()
        },
        selected_by: None,
    }
}

async fn set_asset(
    pool: &PgPool,
    id: MediaAssetId,
    bytes: u64,
    width: u32,
    height: u32,
    animated: bool,
) {
    sqlx::query(
        "UPDATE media_assets SET bytes = $2, width = $3, height = $4, animated = $5 WHERE id = $1",
    )
    .bind(id.as_uuid())
    .bind(i64::try_from(bytes).unwrap())
    .bind(i32::try_from(width).unwrap())
    .bind(i32::try_from(height).unwrap())
    .bind(animated)
    .execute(pool)
    .await
    .unwrap();
}

async fn big_photo(fx: &Fixture, name: &str, bytes: u64) -> MediaAssetId {
    let id = upload(&fx.env, name).await;
    set_asset(&fx.env.pool, id, bytes, 1_000, 1_000, false).await;
    id
}

fn draft(targets: &[AccountId], media: &[MediaAssetId]) -> PostDraft {
    PostDraft {
        kind: PostKind::Post,
        reply_to: None,
        campaign_id: None,
        text: "hello".to_owned(),
        link: None,
        tags: vec![],
        disclose_ai_generated: false,
        media: media
            .iter()
            .map(|&media_id| PostMediaInput {
                media_id,
                alt_text: None,
            })
            .collect(),
        targets: targets.to_vec(),
    }
}

async fn post_with_media(
    fx: &Fixture,
    targets: &[AccountId],
    media: &[MediaAssetId],
) -> (PostId, i64) {
    let view = fx
        .service
        .posts()
        .create(&fx.env.scope, draft(targets, media), None)
        .await
        .unwrap();
    (view.post.id, view.post.version)
}

fn live_input(
    targets: &[AccountId],
    at: Option<chrono::DateTime<Utc>>,
    version: i64,
    smaller_copies: Vec<(AccountId, MediaAssetId)>,
) -> PublishInput {
    PublishInput {
        targets: targets.to_vec(),
        at,
        native_schedule: false,
        dry_run: false,
        confirm: true,
        if_match: PostVersion(version),
        smaller_copies,
    }
}

async fn agreed(pool: &PgPool, id: DeliveryId) -> Vec<MediaAssetId> {
    let ids: Vec<Uuid> =
        sqlx::query_scalar("SELECT smaller_copies_agreed FROM deliveries WHERE id = $1")
            .bind(id.as_uuid())
            .fetch_one(pool)
            .await
            .unwrap();
    ids.into_iter().map(MediaAssetId::from_uuid).collect()
}

async fn run_queued(service: &PublishingService, pool: &PgPool, id: DeliveryId) {
    let generation: i32 = sqlx::query_scalar("SELECT dispatch_gen FROM deliveries WHERE id = $1")
        .bind(id.as_uuid())
        .fetch_one(pool)
        .await
        .unwrap();
    run_publish(
        service,
        PublishDelivery {
            delivery: id.as_uuid(),
            dispatch_gen: generation,
        },
    )
    .await
    .unwrap();
}

#[sqlx::test(migrations = "../data/migrations")]
async fn unlisted_photo_is_refused_with_the_fresh_check(pool: PgPool) {
    let fx = fixture(&pool).await;
    save_formats(
        &fx.env,
        fx.account,
        Some(&[image_format(Some(2_000_000), Some(4_000_000), true)]),
    )
    .await;
    let photo = big_photo(&fx, "big.png", 5_100_000).await;
    let (post, version) = post_with_media(&fx, &[fx.account], &[photo]).await;

    let err = fx
        .service
        .create_job(
            &fx.env.scope,
            post,
            live_input(&[fx.account], None, version, Vec::new()),
            ctx(),
        )
        .await
        .unwrap_err();

    let PublishingError::SmallerCopiesNotConfirmed(report) = err else {
        panic!("{err:?}");
    };
    assert!(report.valid(), "{report:?}");
    assert_eq!(report.targets.len(), 1);
    let notices = &report.targets[0].notices;
    assert_eq!(notices.len(), 1, "{notices:?}");
    assert_eq!(notices[0].code, NoticeCode::ImageWillShrink);
    assert_eq!(notices[0].path.as_deref(), Some("media[0]"));
    assert_eq!(notices[0].params["media_id"], json!(photo.to_string()));
    let jobs: i64 = sqlx::query_scalar("SELECT count(*) FROM publish_jobs")
        .fetch_one(&pool)
        .await
        .unwrap();
    assert_eq!(jobs, 0, "no job was created");
}

#[sqlx::test(migrations = "../data/migrations")]
async fn listed_photo_is_saved_as_agreed(pool: PgPool) {
    let fx = fixture(&pool).await;
    let other = connect(&fx.accounts, &fx.env.scope, "second").await;
    let formats = [image_format(Some(2_000_000), Some(4_000_000), true)];
    save_formats(&fx.env, fx.account, Some(&formats)).await;
    save_formats(&fx.env, other, Some(&formats)).await;
    let photo = big_photo(&fx, "big.png", 5_100_000).await;
    let (post, version) = post_with_media(&fx, &[fx.account, other], &[photo]).await;

    // Listing the photo for one account does not agree for the other.
    let err = fx
        .service
        .create_job(
            &fx.env.scope,
            post,
            live_input(
                &[fx.account, other],
                None,
                version,
                vec![(fx.account, photo)],
            ),
            ctx(),
        )
        .await
        .unwrap_err();
    let PublishingError::SmallerCopiesNotConfirmed(report) = err else {
        panic!("{err:?}");
    };
    let missing = report
        .targets
        .iter()
        .find(|t| t.account_id == other)
        .unwrap();
    assert_eq!(missing.notices.len(), 1);

    let created = fx
        .service
        .create_job(
            &fx.env.scope,
            post,
            live_input(
                &[fx.account, other],
                None,
                version,
                vec![(fx.account, photo), (other, photo)],
            ),
            ctx(),
        )
        .await
        .unwrap();
    let mut conn = pool.acquire().await.unwrap();
    let deliveries = DeliveryRepo::list_for_job(&mut conn, &fx.env.scope, created.job)
        .await
        .unwrap();
    assert_eq!(deliveries.len(), 2);
    for delivery in deliveries {
        assert_eq!(delivery.smaller_copies_agreed, vec![photo]);
    }
}

#[sqlx::test(migrations = "../data/migrations")]
async fn listed_photo_that_needs_no_shrinking_is_ignored(pool: PgPool) {
    let fx = fixture(&pool).await;
    save_formats(
        &fx.env,
        fx.account,
        Some(&[image_format(Some(2_000_000), Some(4_000_000), true)]),
    )
    .await;
    let photo = upload(&fx.env, "small.png").await;
    let (post, version) = post_with_media(&fx, &[fx.account], &[photo]).await;

    let created = fx
        .service
        .create_job(
            &fx.env.scope,
            post,
            live_input(&[fx.account], None, version, vec![(fx.account, photo)]),
            ctx(),
        )
        .await
        .unwrap();
    assert_eq!(agreed(&pool, created.deliveries[0].delivery).await, vec![]);
}

#[sqlx::test(migrations = "../data/migrations")]
async fn dry_run_needs_no_list(pool: PgPool) {
    let fx = fixture(&pool).await;
    save_formats(
        &fx.env,
        fx.account,
        Some(&[image_format(Some(2_000_000), Some(4_000_000), true)]),
    )
    .await;
    let photo = big_photo(&fx, "big.png", 5_100_000).await;
    let (post, version) = post_with_media(&fx, &[fx.account], &[photo]).await;

    let mut input = live_input(&[fx.account], None, version, Vec::new());
    input.dry_run = true;
    input.confirm = false;
    let created = fx
        .service
        .create_job(&fx.env.scope, post, input, ctx())
        .await
        .unwrap();
    assert_eq!(agreed(&pool, created.deliveries[0].delivery).await, vec![]);
}

#[sqlx::test(migrations = "../data/migrations")]
async fn lowered_limit_parks_and_sends_nothing(pool: PgPool) {
    let fx = fixture(&pool).await;
    save_formats(
        &fx.env,
        fx.account,
        Some(&[image_format(Some(10_000_000), Some(10_000_000), true)]),
    )
    .await;
    let photo = big_photo(&fx, "big.png", 5_100_000).await;
    let (post, version) = post_with_media(&fx, &[fx.account], &[photo]).await;
    let created = fx
        .service
        .create_job(
            &fx.env.scope,
            post,
            live_input(&[fx.account], None, version, Vec::new()),
            ctx(),
        )
        .await
        .unwrap();
    let dispatch = created.deliveries[0];

    // The platform reports a lower limit after the user confirmed.
    fx.script.set_formats(Some(vec![image_format(
        Some(2_000_000),
        Some(4_000_000),
        true,
    )]));
    fx.accounts
        .check(&fx.env.scope, fx.account, ctx())
        .await
        .unwrap();

    run(&fx.service, dispatch).await;

    assert_eq!(
        state(&pool, dispatch.delivery).await,
        DeliveryState::Parked(ParkReason::SmallerCopyNotAgreed)
    );
    assert_eq!(attempts(&pool, dispatch.delivery).await, 0);
    assert_eq!(fx.script.mutating_calls(), 0, "no publish call");
    assert_eq!(
        fx.script.publish_assets(),
        [] as [Vec<postit_core::MediaAsset>; 0]
    );
    assert_eq!(
        account_units(&pool, fx.account).await,
        0,
        "quota given back"
    );
    assert_eq!(
        last_error(&pool, dispatch.delivery).await.unwrap()["code"],
        json!("smaller_copy_not_agreed")
    );
}

#[sqlx::test(migrations = "../data/migrations")]
async fn lower_again_does_not_ask_again(pool: PgPool) {
    let fx = fixture(&pool).await;
    save_formats(
        &fx.env,
        fx.account,
        Some(&[image_format(Some(2_000_000), Some(4_000_000), true)]),
    )
    .await;
    let photo = big_photo(&fx, "big.png", 5_100_000).await;
    let (post, version) = post_with_media(&fx, &[fx.account], &[photo]).await;
    let created = fx
        .service
        .create_job(
            &fx.env.scope,
            post,
            live_input(&[fx.account], None, version, vec![(fx.account, photo)]),
            ctx(),
        )
        .await
        .unwrap();
    let dispatch = created.deliveries[0];

    // The limit drops further: the first agreement already covers the photo.
    save_formats(
        &fx.env,
        fx.account,
        Some(&[image_format(Some(1_000_000), Some(1_000_000), true)]),
    )
    .await;

    run(&fx.service, dispatch).await;

    assert_eq!(
        state(&pool, dispatch.delivery).await,
        DeliveryState::Published
    );
    assert_eq!(attempts(&pool, dispatch.delivery).await, 1);
    assert_eq!(fx.script.publish_assets().len(), 1);
    assert_eq!(agreed(&pool, dispatch.delivery).await, vec![photo]);
}

#[sqlx::test(migrations = "../data/migrations")]
async fn dry_run_is_not_held(pool: PgPool) {
    let fx = fixture(&pool).await;
    save_formats(
        &fx.env,
        fx.account,
        Some(&[image_format(Some(2_000_000), Some(4_000_000), true)]),
    )
    .await;
    let photo = big_photo(&fx, "big.png", 5_100_000).await;
    let spec = JobSpec {
        dry_run: true,
        media: vec![photo],
        ..JobSpec::live()
    };
    let dispatch = create_job(&pool, fx.env.owner, &[fx.account], spec).await[0];

    run(&fx.service, dispatch).await;

    assert_eq!(
        state(&pool, dispatch.delivery).await,
        DeliveryState::Simulated
    );
}

#[sqlx::test(migrations = "../data/migrations")]
async fn the_sweep_never_resumes_it(pool: PgPool) {
    let fx = fixture(&pool).await;
    save_formats(
        &fx.env,
        fx.account,
        Some(&[image_format(Some(2_000_000), Some(4_000_000), true)]),
    )
    .await;
    let photo = big_photo(&fx, "big.png", 5_100_000).await;
    let spec = JobSpec {
        media: vec![photo],
        ..JobSpec::live()
    };
    let dispatch = create_job(&pool, fx.env.owner, &[fx.account], spec).await[0];
    run(&fx.service, dispatch).await;
    assert_eq!(
        state(&pool, dispatch.delivery).await,
        DeliveryState::Parked(ParkReason::SmallerCopyNotAgreed)
    );

    // Even when the limit rises again, only a person agrees.
    save_formats(
        &fx.env,
        fx.account,
        Some(&[image_format(Some(10_000_000), Some(10_000_000), true)]),
    )
    .await;
    let mut conn = pool.acquire().await.unwrap();
    let result = Sweep::unpark(
        &mut conn,
        UnparkInput {
            now: Utc::now(),
            park_grace: Duration::minutes(15),
            quota_grace: Duration::hours(24),
            compiled_platforms: &[common::mock()],
            limit: 100,
        },
    )
    .await
    .unwrap();
    assert!(result.resumed.is_empty(), "{result:?}");
    assert!(result.needs_owner.is_empty(), "{result:?}");
    assert_eq!(
        state(&pool, dispatch.delivery).await,
        DeliveryState::Parked(ParkReason::SmallerCopyNotAgreed)
    );
}

#[sqlx::test(migrations = "../data/migrations")]
async fn agreeing_before_the_due_time_publishes_on_time(pool: PgPool) {
    let fx = fixture(&pool).await;
    save_formats(
        &fx.env,
        fx.account,
        Some(&[image_format(Some(10_000_000), Some(10_000_000), true)]),
    )
    .await;
    let photo = big_photo(&fx, "big.png", 5_100_000).await;
    let (post, version) = post_with_media(&fx, &[fx.account], &[photo]).await;
    let at = Utc::now() + Duration::hours(2);
    let created = fx
        .service
        .create_job(
            &fx.env.scope,
            post,
            live_input(&[fx.account], Some(at), version, Vec::new()),
            ctx(),
        )
        .await
        .unwrap();
    let delivery = created.deliveries[0];
    let due = created.deliveries[0].run_at;
    save_formats(
        &fx.env,
        fx.account,
        Some(&[image_format(Some(2_000_000), Some(4_000_000), true)]),
    )
    .await;

    let agreed_delivery = fx
        .service
        .agree_smaller_copies(&fx.env.scope, delivery.delivery, &[photo], true, ctx())
        .await
        .unwrap();

    assert_eq!(agreed_delivery.state, DeliveryState::Pending);
    assert_eq!(
        agreed_delivery.next_attempt_at.unwrap().timestamp_micros(),
        due.timestamp_micros()
    );
    assert_eq!(agreed(&pool, delivery.delivery).await, vec![photo]);
    // Not sent before its time: making it due is what runs it.
    assert_eq!(
        state(&pool, delivery.delivery).await,
        DeliveryState::Pending
    );
    make_due(&pool, delivery.delivery).await;
    run_queued(&fx.service, &pool, delivery.delivery).await;
    assert_eq!(
        state(&pool, delivery.delivery).await,
        DeliveryState::Published
    );
}

#[sqlx::test(migrations = "../data/migrations")]
async fn agreeing_three_days_late_publishes_at_once(pool: PgPool) {
    let fx = fixture(&pool).await;
    save_formats(
        &fx.env,
        fx.account,
        Some(&[image_format(Some(10_000_000), Some(10_000_000), true)]),
    )
    .await;
    let photo = big_photo(&fx, "big.png", 5_100_000).await;
    let (post, version) = post_with_media(&fx, &[fx.account], &[photo]).await;
    let created = fx
        .service
        .create_job(
            &fx.env.scope,
            post,
            live_input(&[fx.account], None, version, Vec::new()),
            ctx(),
        )
        .await
        .unwrap();
    let delivery = created.deliveries[0];
    // It became due three days ago, before anyone agreed.
    sqlx::query("UPDATE deliveries SET next_attempt_at = now() - interval '3 days' WHERE id = $1")
        .bind(delivery.delivery.as_uuid())
        .execute(&pool)
        .await
        .unwrap();
    save_formats(
        &fx.env,
        fx.account,
        Some(&[image_format(Some(2_000_000), Some(4_000_000), true)]),
    )
    .await;
    run(&fx.service, delivery).await;
    assert_eq!(
        state(&pool, delivery.delivery).await,
        DeliveryState::Parked(ParkReason::SmallerCopyNotAgreed)
    );

    let before = Utc::now();
    let agreed_delivery = fx
        .service
        .agree_smaller_copies(&fx.env.scope, delivery.delivery, &[photo], true, ctx())
        .await
        .unwrap();

    assert_eq!(agreed_delivery.state, DeliveryState::Pending);
    let next = agreed_delivery.next_attempt_at.unwrap();
    assert!(next >= before - Duration::seconds(5), "{next}");
    assert!(next <= Utc::now() + Duration::seconds(5), "{next}");
    let queued_jobs = queued(&pool, "publish_delivery").await;
    let (last_payload, last_run_at) = queued_jobs.last().unwrap();
    assert_eq!(
        last_payload["dispatch_gen"],
        json!(agreed_delivery.dispatch_gen)
    );
    assert!(*last_run_at >= before - Duration::seconds(5));
    assert!(*last_run_at <= Utc::now() + Duration::seconds(5));

    run_queued(&fx.service, &pool, delivery.delivery).await;
    assert_eq!(
        state(&pool, delivery.delivery).await,
        DeliveryState::Published
    );
}

#[sqlx::test(migrations = "../data/migrations")]
async fn agreeing_covers_only_the_photos_shown(pool: PgPool) {
    let fx = fixture(&pool).await;
    save_formats(
        &fx.env,
        fx.account,
        Some(&[
            image_format(Some(2_000_000), Some(4_000_000), true),
            image_format_with_id(Some(2_000_000), Some(4_000_000), true, FormatId::Carousel),
        ]),
    )
    .await;
    let first = big_photo(&fx, "first.png", 5_100_000).await;
    let second = upload(&fx.env, "second.png").await;
    let spec = JobSpec {
        media: vec![first, second],
        ..JobSpec::live()
    };
    let dispatch = create_job(&pool, fx.env.owner, &[fx.account], spec).await[0];
    run(&fx.service, dispatch).await;
    assert_eq!(
        state(&pool, dispatch.delivery).await,
        DeliveryState::Parked(ParkReason::SmallerCopyNotAgreed)
    );
    assert_eq!(agreed(&pool, dispatch.delivery).await, vec![]);

    // The user is shown the first photo and agrees to it.
    fx.service
        .agree_smaller_copies(&fx.env.scope, dispatch.delivery, &[first], true, ctx())
        .await
        .unwrap();
    assert_eq!(agreed(&pool, dispatch.delivery).await, vec![first]);

    // The second photo began to shrink meanwhile.
    set_asset(&pool, second, 5_100_000, 1_000, 1_000, false).await;

    run_queued(&fx.service, &pool, dispatch.delivery).await;

    assert_eq!(
        state(&pool, dispatch.delivery).await,
        DeliveryState::Parked(ParkReason::SmallerCopyNotAgreed),
        "{:?}",
        last_error(&pool, dispatch.delivery).await
    );
    assert_eq!(agreed(&pool, dispatch.delivery).await, vec![first]);
}

#[sqlx::test(migrations = "../data/migrations")]
async fn agreement_lookup_failure_leaves_agreement_unchanged(pool: PgPool) {
    let fx = fixture(&pool).await;
    save_formats(
        &fx.env,
        fx.account,
        Some(&[image_format(Some(2_000_000), Some(4_000_000), true)]),
    )
    .await;
    let photo = big_photo(&fx, "big.png", 5_100_000).await;
    let spec = JobSpec {
        media: vec![photo],
        ..JobSpec::live()
    };
    let dispatch = create_job(&pool, fx.env.owner, &[fx.account], spec).await[0];
    run(&fx.service, dispatch).await;
    assert_eq!(
        state(&pool, dispatch.delivery).await,
        DeliveryState::Parked(ParkReason::SmallerCopyNotAgreed)
    );
    let queued_before = queued(&pool, "publish_delivery").await.len();
    // The stored snapshot can no longer be read, so the fresh notice lookup fails.
    sqlx::query(
        "UPDATE publish_jobs SET content_snapshot = '{\"bad\": true}'::jsonb \
         WHERE id = (SELECT job_id FROM deliveries WHERE id = $1)",
    )
    .bind(dispatch.delivery.as_uuid())
    .execute(&pool)
    .await
    .unwrap();

    let err = fx
        .service
        .agree_smaller_copies(&fx.env.scope, dispatch.delivery, &[photo], true, ctx())
        .await
        .unwrap_err();

    assert!(matches!(err, PublishingError::Data(_)), "{err:?}");
    assert_eq!(
        state(&pool, dispatch.delivery).await,
        DeliveryState::Parked(ParkReason::SmallerCopyNotAgreed)
    );
    assert_eq!(agreed(&pool, dispatch.delivery).await, vec![]);
    assert_eq!(
        queued(&pool, "publish_delivery").await.len(),
        queued_before,
        "nothing new was enqueued"
    );
    assert_eq!(common::audits(&pool, "delivery_retried").await, 0);
}
