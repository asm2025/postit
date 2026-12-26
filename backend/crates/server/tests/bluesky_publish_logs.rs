//! The app password, the session tokens, and the video service token never reach a log line,
//! `deliveries.last_error`, `delivery_attempts`, or a delivery answer. Its own test binary:
//! the log capture's callsite cache is process-wide.
#![allow(
    clippy::unwrap_used,
    clippy::expect_used,
    clippy::panic,
    clippy::needless_pass_by_value
)]

mod bluesky_support;
mod campaign;

use bluesky_support::{ACCESS, PASSWORD, REFRESH, SERVICE_TOKEN, VideoLimits, fixture, world};
use chrono::{TimeZone as _, Utc};
use postit_core::{DeliveryId, DeliveryState};
use postit_http::testkit::leak::{LogCapture, assert_no_leak};
use sqlx::PgPool;

#[sqlx::test(migrations = "../data/migrations")]
async fn secrets_stay_secret(pool: PgPool) {
    let (logs, guard) = LogCapture::install();
    let world = world().await;
    let now = Utc.with_ymd_and_hms(2026, 1, 1, 12, 0, 0).unwrap();
    let fx = fixture(&pool, &world, true, now, None).await;
    let account = fx.connect().await;

    // A successful text post signs in and posts with the app password and access token.
    let text = fx.publish_job("Hello Bluesky", &[], &[account], &[]).await[0];
    fx.run(text).await;
    assert_eq!(fx.state(text.delivery).await, "published");

    // A video attempt asks for a service token, then fails because verification is missing.
    let video = fx
        .upload("clip.mp4", bluesky_support::VIDEO_MP4.to_vec())
        .await;
    fx.pds.set_video_limits(VideoLimits {
        can_upload: false,
        remaining_videos: 5,
        remaining_bytes: 100_000_000,
    });
    let clip = fx.publish_job("A clip", &[video], &[account], &[]).await[0];
    fx.run(clip).await;
    let clip_row = fx.delivery(clip.delivery).await;
    assert_eq!(clip_row.state, DeliveryState::Failed);
    assert_eq!(
        clip_row.last_error.unwrap()["message"]["en"],
        "Bluesky does not let this account upload videos. Check that its email address is verified."
    );
    assert!(fx.pds.service_tokens_issued() >= 1);
    assert_eq!(fx.pds.video_uploads(), 0);
    drop(guard);

    let log = logs.text();
    let ids: Vec<uuid::Uuid> =
        sqlx::query_scalar("SELECT id FROM deliveries WHERE owner_id = $1 ORDER BY created_at")
            .bind(fx.owner.as_uuid())
            .fetch_all(&pool)
            .await
            .unwrap();
    let mut errors = Vec::new();
    let mut answers = Vec::new();
    for id in &ids {
        let delivery = DeliveryId::from_uuid(*id);
        let err: Option<String> =
            sqlx::query_scalar("SELECT last_error::text FROM deliveries WHERE id = $1")
                .bind(id)
                .fetch_one(&pool)
                .await
                .unwrap();
        errors.push(err.unwrap_or_default());
        let answer = fx.answer(delivery).await;
        answers.push(serde_json::to_string(&answer).unwrap());
    }
    let attempts: Vec<String> = sqlx::query_scalar(
        "SELECT row_to_json(a)::text FROM delivery_attempts a \
         JOIN deliveries d ON d.id = a.delivery_id WHERE d.owner_id = $1",
    )
    .bind(fx.owner.as_uuid())
    .fetch_all(&pool)
    .await
    .unwrap();
    assert!(!log.is_empty(), "tracing capture recorded nothing");
    assert_eq!(ids.len(), 2, "expected two deliveries");
    assert!(!attempts.is_empty(), "expected delivery attempt rows");
    let mut outputs: Vec<(&str, &str)> = vec![("the captured log", log.as_str())];
    for err in &errors {
        outputs.push(("a delivery's last_error", err.as_str()));
    }
    for attempt in &attempts {
        outputs.push(("a delivery attempt", attempt.as_str()));
    }
    for answer in &answers {
        outputs.push(("a delivery answer", answer.as_str()));
    }
    assert_no_leak(&[PASSWORD, ACCESS, REFRESH, SERVICE_TOKEN], &outputs);
}
