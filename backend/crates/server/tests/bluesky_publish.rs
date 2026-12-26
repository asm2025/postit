//! Bluesky through the engine: an account connected through `AccountService`, posts created
//! and published through `PublishingService`, real files in the real media store, against a
//! fake HTTPS PDS.
#![allow(
    clippy::unwrap_used,
    clippy::expect_used,
    clippy::panic,
    clippy::needless_pass_by_value
)]

mod bluesky_support;
mod campaign;

use bluesky_support::{
    CreateBehavior, DID, NEW_PASSWORD, PASSWORD, VideoLimits, fixture, large_noisy_jpeg, png, world,
};
use chrono::{DateTime, TimeZone as _, Utc};
use postit_core::{DeliveryState, ParkReason};
use postit_oauth::AccountError;
use postit_publishing::sweep::run_sweep;
use sqlx::PgPool;

fn noon() -> DateTime<Utc> {
    Utc.with_ymd_and_hms(2026, 1, 1, 12, 0, 0).unwrap()
}

#[sqlx::test(migrations = "../data/migrations")]
async fn text_post_is_published_with_a_bsky_link(pool: PgPool) {
    let world = world().await;
    let fx = fixture(&pool, &world, true, noon(), None).await;
    let account = fx.connect().await;

    let dispatch = fx
        .publish_job("Fresh bread today", &[], &[account], &[])
        .await[0];
    fx.run(dispatch).await;

    assert_eq!(fx.state(dispatch.delivery).await, "published");
    let key = postit_agent_bluesky::record_key(dispatch.delivery);
    let answer = fx.answer(dispatch.delivery).await;
    assert_eq!(
        answer.remote_id.as_deref(),
        Some(format!("at://{DID}/app.bsky.feed.post/{key}").as_str())
    );
    assert_eq!(
        answer.remote_url.as_deref(),
        Some(format!("https://bsky.app/profile/{DID}/post/{key}").as_str())
    );
    assert_eq!(fx.pds.record_count(), 1);
    let records = fx.pds.records();
    assert_eq!(records[0]["$type"], "app.bsky.feed.post");
    assert_eq!(records[0]["text"], "Fresh bread today");
}

#[sqlx::test(migrations = "../data/migrations")]
async fn photo_over_the_limit_arrives_under_two_megabytes(pool: PgPool) {
    let world = world().await;
    let fx = fixture(&pool, &world, true, noon(), None).await;
    let account = fx.connect().await;
    let photo = fx.upload("large.jpg", large_noisy_jpeg()).await;
    let assets = fx.media.service.assets(&fx.scope, &[photo]).await.unwrap();
    assert!(assets[0].bytes > 2_000_000, "{:?}", assets[0].bytes);

    let dispatch = fx
        .publish_job("A large photo", &[photo], &[account], &[(account, photo)])
        .await[0];
    fx.run(dispatch).await;

    assert_eq!(fx.state(dispatch.delivery).await, "published");
    let key = postit_agent_bluesky::record_key(dispatch.delivery);
    assert_eq!(
        fx.answer(dispatch.delivery).await.remote_url.as_deref(),
        Some(format!("https://bsky.app/profile/{DID}/post/{key}").as_str())
    );
    let uploads = fx.pds.uploads();
    assert_eq!(uploads.len(), 1, "{uploads:?}");
    assert!(uploads[0].mime.starts_with("image/"), "{uploads:?}");
    assert!(
        uploads[0].bytes <= 2_000_000,
        "the uploaded photo is {} bytes",
        uploads[0].bytes
    );
    assert!(uploads[0].bytes > 0);
    let records = fx.pds.records();
    assert_eq!(records[0]["embed"]["$type"], "app.bsky.embed.images");
    let image = &records[0]["embed"]["images"][0];
    assert!(image["aspectRatio"]["width"].as_u64().is_some());
    assert!(image["aspectRatio"]["height"].as_u64().is_some());
}

#[sqlx::test(migrations = "../data/migrations")]
async fn lost_answer_that_landed(pool: PgPool) {
    let world = world().await;
    let fx = fixture(&pool, &world, true, noon(), None).await;
    let account = fx.connect().await;
    fx.pds.set_create_behavior(CreateBehavior::DropAfterStore);

    let dispatch = fx.publish_job("Maybe posted", &[], &[account], &[]).await[0];
    fx.run(dispatch).await;

    assert_eq!(fx.state(dispatch.delivery).await, "published");
    let key = postit_agent_bluesky::record_key(dispatch.delivery);
    assert_eq!(
        fx.answer(dispatch.delivery).await.remote_url.as_deref(),
        Some(format!("https://bsky.app/profile/{DID}/post/{key}").as_str())
    );
    assert_eq!(fx.pds.record_count(), 1);
    assert_eq!(fx.pds.record_writes(), 1);
    run_sweep(&fx.publishing).await.unwrap();
    assert_eq!(fx.pds.record_count(), 1);
    assert_eq!(fx.pds.record_writes(), 1);
}

#[sqlx::test(migrations = "../data/migrations")]
async fn lost_answer_that_did_not(pool: PgPool) {
    let world = world().await;
    let fx = fixture(&pool, &world, true, noon(), None).await;
    let account = fx.connect().await;
    fx.pds.set_create_behavior(CreateBehavior::DropWithoutStore);

    let dispatch = fx
        .publish_job("Maybe not posted", &[], &[account], &[])
        .await[0];
    fx.run(dispatch).await;
    assert_eq!(fx.state(dispatch.delivery).await, "pending");
    assert_eq!(fx.pds.record_count(), 0);
    assert_eq!(fx.pds.record_writes(), 0);

    fx.pds.set_create_behavior(CreateBehavior::Ok);
    fx.clock.set(noon() + chrono::Duration::hours(1));
    fx.run_current(dispatch.delivery).await;

    assert_eq!(fx.state(dispatch.delivery).await, "published");
    let key = postit_agent_bluesky::record_key(dispatch.delivery);
    assert_eq!(
        fx.answer(dispatch.delivery).await.remote_url.as_deref(),
        Some(format!("https://bsky.app/profile/{DID}/post/{key}").as_str())
    );
    assert_eq!(fx.pds.record_count(), 1);
    assert_eq!(fx.pds.record_writes(), 1);
}

#[sqlx::test(migrations = "../data/migrations")]
async fn lost_answer_after_an_image_upload_retries_and_posts_once(pool: PgPool) {
    let world = world().await;
    let fx = fixture(&pool, &world, true, noon(), None).await;
    let account = fx.connect().await;
    let picture = fx.upload("one.png", png(40)).await;
    fx.pds.set_create_behavior(CreateBehavior::DropWithoutStore);

    let dispatch = fx
        .publish_job("A picture", &[picture], &[account], &[])
        .await[0];
    fx.run(dispatch).await;
    assert_eq!(fx.state(dispatch.delivery).await, "pending");
    assert_eq!(fx.pds.record_count(), 0);
    assert_eq!(
        fx.pds.uploads().len(),
        1,
        "the first try uploaded the image"
    );

    fx.pds.set_create_behavior(CreateBehavior::Ok);
    fx.clock.set(noon() + chrono::Duration::hours(1));
    fx.run_current(dispatch.delivery).await;

    assert_eq!(fx.state(dispatch.delivery).await, "published");
    let key = postit_agent_bluesky::record_key(dispatch.delivery);
    assert_eq!(
        fx.answer(dispatch.delivery).await.remote_url.as_deref(),
        Some(format!("https://bsky.app/profile/{DID}/post/{key}").as_str())
    );
    assert_eq!(fx.pds.uploads().len(), 2, "the retry uploaded again");
    assert_eq!(fx.pds.record_count(), 1);
    assert_eq!(fx.pds.record_writes(), 1);
    let records = fx.pds.records();
    assert_eq!(records[0]["embed"]["$type"], "app.bsky.embed.images");
}

#[sqlx::test(migrations = "../data/migrations")]
async fn refused_password_parks_with_the_reason(pool: PgPool) {
    let world = world().await;
    let fx = fixture(&pool, &world, true, noon(), None).await;
    let account = fx.connect().await;
    fx.pds.accept_no_password();

    let dispatch = fx
        .publish_job("Needs a new password", &[], &[account], &[])
        .await[0];
    fx.run(dispatch).await;

    let row = fx.delivery(dispatch.delivery).await;
    assert_eq!(
        row.state,
        DeliveryState::Parked(ParkReason::AccountNeedsReconnect)
    );
    let answer = fx.answer(dispatch.delivery).await;
    assert_eq!(
        answer.parked_reason,
        Some(ParkReason::AccountNeedsReconnect)
    );
    let error = answer.last_error.expect("the agent's error is kept");
    assert_eq!(error.class, "needs_reconnect");
    assert_eq!(
        error.message.expect("the agent's message").en.as_ref(),
        "Bluesky did not accept this app password."
    );
    assert!(answer.resumes_at.is_none());
    assert_eq!(fx.pds.record_count(), 0);

    // A new app password reaches the same DID, so it reconnects the same account.
    fx.pds.accept_only_password(NEW_PASSWORD);
    let same = fx.connect_with(NEW_PASSWORD).await.unwrap();
    assert_eq!(same, account);
    assert_eq!(fx.account_status(account).await.0, "active");

    let report = run_sweep(&fx.publishing).await.unwrap();
    assert_eq!(report.unparked, 1);
    assert_eq!(fx.state(dispatch.delivery).await, "pending");
    fx.run_current(dispatch.delivery).await;

    assert_eq!(fx.state(dispatch.delivery).await, "published");
    assert_eq!(fx.pds.record_count(), 1);
    assert_eq!(fx.pds.records()[0]["text"], "Needs a new password");
    let old_password = fx.start_credentials(PASSWORD).await.unwrap_err();
    assert!(
        matches!(
            old_password,
            AccountError::CredentialsInvalid {
                field: Some(ref field),
                ..
            } if field == "app_password"
        ),
        "the revoked app password is still refused: {old_password:?}"
    );
}

#[sqlx::test(migrations = "../data/migrations")]
async fn daily_video_limit_resumes(pool: PgPool) {
    let start = Utc.with_ymd_and_hms(2026, 1, 1, 23, 0, 0).unwrap();
    let midnight = Utc.with_ymd_and_hms(2026, 1, 2, 0, 0, 0).unwrap();
    let world = world().await;
    let fx = fixture(&pool, &world, true, start, None).await;
    let account = fx.connect().await;
    let video = fx
        .upload("clip.mp4", bluesky_support::VIDEO_MP4.to_vec())
        .await;
    fx.pds.set_video_limits(VideoLimits {
        can_upload: true,
        remaining_videos: 0,
        remaining_bytes: 100_000_000,
    });

    let dispatch = fx.publish_job("A clip", &[video], &[account], &[]).await[0];
    fx.run(dispatch).await;

    let row = fx.delivery(dispatch.delivery).await;
    assert_eq!(row.state, DeliveryState::Parked(ParkReason::QuotaExceeded));
    assert_eq!(row.parked_until, Some(midnight));
    let answer = fx.answer(dispatch.delivery).await;
    assert_eq!(answer.parked_reason, Some(ParkReason::QuotaExceeded));
    assert_eq!(answer.resumes_at, Some(midnight));
    assert_eq!(fx.pds.video_uploads(), 0);
    assert_eq!(fx.pds.record_count(), 0);

    fx.clock
        .set(Utc.with_ymd_and_hms(2026, 1, 2, 0, 5, 0).unwrap());
    fx.pds.set_video_limits(VideoLimits {
        can_upload: true,
        remaining_videos: 5,
        remaining_bytes: 100_000_000,
    });
    let report = run_sweep(&fx.publishing).await.unwrap();
    assert_eq!(report.unparked, 1);
    assert_eq!(fx.state(dispatch.delivery).await, "pending");
    fx.run_current(dispatch.delivery).await;

    assert_eq!(fx.state(dispatch.delivery).await, "published");
    let key = postit_agent_bluesky::record_key(dispatch.delivery);
    assert_eq!(
        fx.answer(dispatch.delivery).await.remote_url.as_deref(),
        Some(format!("https://bsky.app/profile/{DID}/post/{key}").as_str())
    );
    assert_eq!(fx.pds.video_uploads(), 1);
    assert_eq!(fx.pds.record_count(), 1);
    let records = fx.pds.records();
    assert_eq!(records[0]["embed"]["$type"], "app.bsky.embed.video");
}

#[sqlx::test(migrations = "../data/migrations")]
async fn private_server_needs_the_setting(pool: PgPool) {
    let world = world().await;
    let closed = fixture(&pool, &world, false, noon(), None).await;
    let err = closed.start_credentials(PASSWORD).await.unwrap_err();
    match err {
        AccountError::CredentialsInvalid { field, reason, .. } => {
            assert_eq!(field.as_deref(), Some("server"));
            assert_eq!(
                reason.expect("the agent's message").en.as_ref(),
                "postit could not reach this server. Check the server name and try again."
            );
        }
        other => panic!("a private PDS must be refused by default: {other:?}"),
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
        .await[0];
    open.run(dispatch).await;
    assert_eq!(open.state(dispatch.delivery).await, "published");
}
