#![allow(clippy::unwrap_used)]

mod common;

use chrono::{DateTime, Duration, Utc};
use common::{account, later, new_job, post};
use emixdb::dto::Pagination;
use postit_core::{EmailBlock, EmailDocument, EmailLanguage, MediaAssetId};
use postit_data::media::{MediaRepo, MediaStatus, NewMedia, ReadyMedia};
use postit_data::posts::PostRepo;
use postit_data::publishing::JobRepo;
use postit_data::testkit::{callers, seed_user};
use postit_data::{DataError, ScopeError};
use sqlx::PgPool;
use uuid::Uuid;

fn page() -> Pagination {
    Pagination {
        page: 1,
        page_size: 50,
    }
}

fn new_media(status: MediaStatus, bytes: i64, declared: Option<i64>) -> NewMedia {
    NewMedia {
        id: MediaAssetId::from_uuid(Uuid::now_v7()),
        storage_key: format!("media/{}", Uuid::now_v7()),
        original_filename: Some("photo.jpg".to_string()),
        mime: "image/jpeg".to_string(),
        bytes,
        status,
        declared_bytes: declared,
        upload_expires_at: Some(Utc::now() + Duration::hours(1)),
        derived_from: None,
        fit_spec: None,
    }
}

fn ready(storage_key: &str, bytes: i64) -> ReadyMedia {
    ReadyMedia {
        storage_key: storage_key.to_string(),
        mime: "image/webp".to_string(),
        bytes,
        sha256: vec![7; 32],
        width: Some(640),
        height: Some(480),
        duration_ms: None,
        thumbnail_key: Some("thumbs/1".to_string()),
        animated: true,
    }
}

#[sqlx::test]
async fn media_isolation_matrix(pool: PgPool) {
    let owner = seed_user(&pool, "active").await;
    let who = callers(&pool, owner, &[]).await;
    let mut c = pool.acquire().await.unwrap();
    let asset = MediaRepo::insert(&mut c, &who.edit, new_media(MediaStatus::Ready, 10, None))
        .await
        .unwrap_or_else(|e| unreachable!("edit insert: {e}"));

    for scope in [&who.owner, &who.view, &who.edit, &who.publish, &who.limited] {
        assert_eq!(
            MediaRepo::get(&mut c, scope, asset.id).await.unwrap().id,
            asset.id
        );
        assert_eq!(
            MediaRepo::list(&mut c, scope, page()).await.unwrap().total,
            1
        );
    }
    assert!(matches!(
        MediaRepo::insert(&mut c, &who.view, new_media(MediaStatus::Ready, 1, None)).await,
        Err(DataError::Scope(ScopeError::InsufficientAccess))
    ));
    assert!(matches!(
        MediaRepo::delete(&mut c, &who.view, asset.id).await,
        Err(DataError::Scope(ScopeError::InsufficientAccess))
    ));
    assert!(matches!(
        MediaRepo::get(&mut c, &who.stranger, asset.id).await,
        Err(DataError::NotFound)
    ));
    assert_eq!(
        MediaRepo::list(&mut c, &who.stranger, page())
            .await
            .unwrap()
            .total,
        0
    );
    assert!(matches!(
        MediaRepo::delete(&mut c, &who.stranger, asset.id).await,
        Err(DataError::NotFound)
    ));
    MediaRepo::delete(&mut c, &who.edit, asset.id)
        .await
        .unwrap();
}

#[sqlx::test]
async fn set_ready_records_the_file_and_closes_the_session(pool: PgPool) {
    let owner = seed_user(&pool, "active").await;
    let who = callers(&pool, owner, &[]).await;
    let mut c = pool.acquire().await.unwrap();
    let asset = MediaRepo::insert(
        &mut c,
        &who.owner,
        new_media(MediaStatus::Uploading, 0, Some(500)),
    )
    .await
    .unwrap();
    assert_eq!(asset.status, MediaStatus::Uploading);

    let done = MediaRepo::set_ready(&mut c, &who.owner, asset.id, ready("cleaned/1", 480))
        .await
        .unwrap();
    assert_eq!(done.status, MediaStatus::Ready);
    assert_eq!(done.bytes, 480);
    assert_eq!(done.mime, "image/webp");
    assert_eq!(done.width, Some(640));
    assert_eq!(done.sha256.as_deref(), Some(&[7u8; 32][..]));
    assert_eq!(done.storage_key, "cleaned/1");
    assert!(done.animated);
    assert!(done.upload_expires_at.is_none());

    assert!(matches!(
        MediaRepo::set_ready(&mut c, &who.owner, asset.id, ready("cleaned/1", 480)).await,
        Err(DataError::Conflict(reason)) if reason == "media_not_pending"
    ));
    assert!(matches!(
        MediaRepo::set_ready(
            &mut c,
            &who.owner,
            MediaAssetId::from_uuid(Uuid::now_v7()),
            ready("cleaned/missing", 1)
        )
        .await,
        Err(DataError::NotFound)
    ));
}

#[sqlx::test]
async fn media_in_use_cannot_be_deleted(pool: PgPool) {
    let owner = seed_user(&pool, "active").await;
    let who = callers(&pool, owner, &[]).await;
    let mut c = pool.acquire().await.unwrap();
    let asset = MediaRepo::insert(&mut c, &who.owner, new_media(MediaStatus::Ready, 10, None))
        .await
        .unwrap();
    let post = Uuid::now_v7();
    sqlx::query("INSERT INTO posts (id, owner_id) VALUES ($1, $2)")
        .bind(post)
        .bind(owner.as_uuid())
        .execute(&pool)
        .await
        .unwrap();
    sqlx::query(
        "INSERT INTO post_media (post_id, media_id, owner_id, position) VALUES ($1, $2, $3, 0)",
    )
    .bind(post)
    .bind(asset.id.as_uuid())
    .bind(owner.as_uuid())
    .execute(&pool)
    .await
    .unwrap();

    assert!(matches!(
        MediaRepo::delete(&mut c, &who.owner, asset.id).await,
        Err(DataError::Conflict(reason)) if reason == "media_in_use"
    ));
    sqlx::query("DELETE FROM post_media")
        .execute(&pool)
        .await
        .unwrap();
    MediaRepo::delete(&mut c, &who.owner, asset.id)
        .await
        .unwrap();
}

#[sqlx::test]
async fn stored_bytes_counts_ready_and_open_sessions(pool: PgPool) {
    let owner = seed_user(&pool, "active").await;
    let other = seed_user(&pool, "active").await;
    let who = callers(&pool, owner, &[]).await;
    let mut c = pool.acquire().await.unwrap();
    assert_eq!(MediaRepo::stored_bytes(&mut c, owner).await.unwrap(), 0);

    MediaRepo::insert(&mut c, &who.owner, new_media(MediaStatus::Ready, 100, None))
        .await
        .unwrap();
    MediaRepo::insert(
        &mut c,
        &who.owner,
        new_media(MediaStatus::Uploading, 30, Some(1000)),
    )
    .await
    .unwrap();
    MediaRepo::insert(&mut c, &who.owner, new_media(MediaStatus::Failed, 55, None))
        .await
        .unwrap();
    MediaRepo::insert(
        &mut c,
        &postit_data::OwnerScope::own(other),
        new_media(MediaStatus::Ready, 9999, None),
    )
    .await
    .unwrap();

    assert_eq!(MediaRepo::stored_bytes(&mut c, owner).await.unwrap(), 1100);
}

async fn set_quota(pool: &PgPool, owner: postit_core::UserId, quota: i64) {
    sqlx::query(
        "INSERT INTO user_limits (user_id, email_daily_cap, contacts_cap, storage_quota_bytes)
         VALUES ($1, 10, 10, $2)
         ON CONFLICT (user_id) DO UPDATE SET storage_quota_bytes = $2",
    )
    .bind(owner.as_uuid())
    .bind(quota)
    .execute(pool)
    .await
    .unwrap();
}

fn upload(declared: i64) -> NewMedia {
    new_media(MediaStatus::Uploading, 0, Some(declared))
}

#[sqlx::test]
async fn reserve_refuses_over_quota(pool: PgPool) {
    let owner = seed_user(&pool, "active").await;
    let who = callers(&pool, owner, &[]).await;
    set_quota(&pool, owner, 100).await;
    let mut c = pool.acquire().await.unwrap();
    MediaRepo::insert(&mut c, &who.owner, new_media(MediaStatus::Ready, 60, None))
        .await
        .unwrap();
    let err = MediaRepo::reserve(&mut c, &who.owner, upload(50))
        .await
        .unwrap_err();
    assert!(
        matches!(
            err,
            DataError::StorageQuotaExceeded {
                quota: 100,
                used: 60
            }
        ),
        "{err:?}"
    );
    let ok = MediaRepo::reserve(&mut c, &who.owner, upload(40))
        .await
        .unwrap();
    assert_eq!(ok.upload_offset, Some(0));
    assert_eq!(ok.status, MediaStatus::Uploading);
}

#[sqlx::test]
async fn reserve_unlimited_when_quota_zero(pool: PgPool) {
    let owner = seed_user(&pool, "active").await;
    let who = callers(&pool, owner, &[]).await;
    set_quota(&pool, owner, 0).await;
    let mut c = pool.acquire().await.unwrap();
    MediaRepo::reserve(&mut c, &who.owner, upload(i64::MAX / 4))
        .await
        .unwrap();
    MediaRepo::reserve(&mut c, &who.owner, upload(i64::MAX / 4))
        .await
        .unwrap();
}

#[sqlx::test]
async fn concurrent_reservations_never_exceed_quota(pool: PgPool) {
    let owner = seed_user(&pool, "active").await;
    let who = callers(&pool, owner, &[]).await;
    set_quota(&pool, owner, 100).await;
    let mut tasks = Vec::new();
    for _ in 0..10 {
        let pool = pool.clone();
        let scope = who.owner.clone();
        tasks.push(tokio::spawn(async move {
            let mut c = pool.acquire().await.unwrap();
            MediaRepo::reserve(&mut c, &scope, upload(30)).await.is_ok()
        }));
    }
    let mut granted = 0;
    for t in tasks {
        if t.await.unwrap() {
            granted += 1;
        }
    }
    assert_eq!(granted, 3);
    let mut c = pool.acquire().await.unwrap();
    assert!(MediaRepo::stored_bytes(&mut c, owner).await.unwrap() <= 100);
}

#[sqlx::test]
async fn processing_counts_against_quota(pool: PgPool) {
    let owner = seed_user(&pool, "active").await;
    let who = callers(&pool, owner, &[]).await;
    set_quota(&pool, owner, 100).await;
    let mut c = pool.acquire().await.unwrap();
    let a = MediaRepo::reserve(&mut c, &who.owner, upload(80))
        .await
        .unwrap();
    MediaRepo::set_offset(&mut c, &who.owner, a.id, 80)
        .await
        .unwrap();
    MediaRepo::set_processing(&mut c, &who.owner, a.id)
        .await
        .unwrap();
    assert_eq!(MediaRepo::stored_bytes(&mut c, owner).await.unwrap(), 80);
    assert!(matches!(
        MediaRepo::reserve(&mut c, &who.owner, upload(30)).await,
        Err(DataError::StorageQuotaExceeded { .. })
    ));
}

#[sqlx::test]
async fn single_request_processing_counts_declared_bytes(pool: PgPool) {
    let owner = seed_user(&pool, "active").await;
    let who = callers(&pool, owner, &[]).await;
    set_quota(&pool, owner, 100).await;
    let mut c = pool.acquire().await.unwrap();
    // A single-request upload never records an offset before it moves to processing.
    let a = MediaRepo::reserve(&mut c, &who.owner, upload(80))
        .await
        .unwrap();
    let p = MediaRepo::set_processing(&mut c, &who.owner, a.id)
        .await
        .unwrap();
    assert_eq!(p.bytes, 80);
    assert_eq!(MediaRepo::stored_bytes(&mut c, owner).await.unwrap(), 80);
    assert!(matches!(
        MediaRepo::reserve(&mut c, &who.owner, upload(30)).await,
        Err(DataError::StorageQuotaExceeded { .. })
    ));
}

#[sqlx::test]
async fn reopen_returns_processing_to_uploading(pool: PgPool) {
    let owner = seed_user(&pool, "active").await;
    let who = callers(&pool, owner, &[]).await;
    let mut c = pool.acquire().await.unwrap();
    let a = MediaRepo::reserve(&mut c, &who.owner, upload(10))
        .await
        .unwrap();
    assert!(matches!(
        MediaRepo::reopen(&mut c, &who.owner, a.id).await,
        Err(DataError::Conflict(reason)) if reason == "media_not_pending"
    ));
    MediaRepo::set_processing(&mut c, &who.owner, a.id)
        .await
        .unwrap();
    assert!(matches!(
        MediaRepo::reopen(&mut c, &who.view, a.id).await,
        Err(DataError::Scope(ScopeError::InsufficientAccess))
    ));
    MediaRepo::reopen(&mut c, &who.owner, a.id).await.unwrap();
    let back = MediaRepo::get(&mut c, &who.owner, a.id).await.unwrap();
    assert_eq!(back.status, MediaStatus::Uploading);
    MediaRepo::set_processing(&mut c, &who.owner, a.id)
        .await
        .unwrap();
    let stranger = seed_user(&pool, "active").await;
    let others = callers(&pool, stranger, &[]).await;
    assert!(matches!(
        MediaRepo::reopen(&mut c, &others.owner, a.id).await,
        Err(DataError::NotFound)
    ));
}

#[sqlx::test]
async fn get_many_keeps_order_and_refuses_strangers(pool: PgPool) {
    let owner = seed_user(&pool, "active").await;
    let who = callers(&pool, owner, &[]).await;
    let mut c = pool.acquire().await.unwrap();
    let a = MediaRepo::insert(&mut c, &who.owner, new_media(MediaStatus::Ready, 10, None))
        .await
        .unwrap();
    let b = MediaRepo::insert(&mut c, &who.owner, new_media(MediaStatus::Ready, 20, None))
        .await
        .unwrap();
    let got = MediaRepo::get_many(&mut c, &who.view, &[b.id, a.id, b.id])
        .await
        .unwrap();
    let ids: Vec<_> = got.iter().map(|m| m.id).collect();
    assert_eq!(ids, vec![b.id, a.id, b.id]);
    assert_eq!(
        MediaRepo::get_many(&mut c, &who.owner, &[]).await.unwrap(),
        [] as [postit_data::media::Media; 0]
    );
    assert!(matches!(
        MediaRepo::get_many(&mut c, &who.stranger, &[a.id]).await,
        Err(DataError::NotFound | DataError::Scope(_))
    ));
    let missing = MediaAssetId::from_uuid(Uuid::now_v7());
    assert!(matches!(
        MediaRepo::get_many(&mut c, &who.owner, &[a.id, missing]).await,
        Err(DataError::NotFound)
    ));
}

#[sqlx::test]
async fn lock_session_refuses_expired_and_ready(pool: PgPool) {
    let owner = seed_user(&pool, "active").await;
    let who = callers(&pool, owner, &[]).await;
    let mut c = pool.acquire().await.unwrap();
    let open = MediaRepo::reserve(&mut c, &who.owner, upload(10))
        .await
        .unwrap();
    let now = Utc::now();
    let locked = MediaRepo::lock_session(&mut c, &who.owner, open.id, now)
        .await
        .unwrap();
    assert_eq!(locked.id, open.id);
    assert!(matches!(
        MediaRepo::lock_session(&mut c, &who.owner, open.id, now + Duration::hours(2)).await,
        Err(DataError::NotFound)
    ));
    MediaRepo::set_ready(&mut c, &who.owner, open.id, ready("cleaned/2", 10))
        .await
        .unwrap();
    assert!(matches!(
        MediaRepo::lock_session(&mut c, &who.owner, open.id, now).await,
        Err(DataError::NotFound)
    ));
}

#[sqlx::test]
async fn set_offset_then_lock_reads_it(pool: PgPool) {
    let owner = seed_user(&pool, "active").await;
    let who = callers(&pool, owner, &[]).await;
    let mut c = pool.acquire().await.unwrap();
    let open = MediaRepo::reserve(&mut c, &who.owner, upload(100))
        .await
        .unwrap();
    MediaRepo::set_offset(&mut c, &who.owner, open.id, 40)
        .await
        .unwrap();
    let locked = MediaRepo::lock_session(&mut c, &who.owner, open.id, Utc::now())
        .await
        .unwrap();
    assert_eq!(locked.upload_offset, Some(40));
    assert_eq!(locked.bytes, 40);
}

#[sqlx::test]
async fn set_processing_and_failed_change_state(pool: PgPool) {
    let owner = seed_user(&pool, "active").await;
    let who = callers(&pool, owner, &[]).await;
    let mut c = pool.acquire().await.unwrap();
    let a = MediaRepo::reserve(&mut c, &who.owner, upload(10))
        .await
        .unwrap();
    let p = MediaRepo::set_processing(&mut c, &who.owner, a.id)
        .await
        .unwrap();
    assert_eq!(p.status, MediaStatus::Processing);
    assert!(matches!(
        MediaRepo::set_processing(&mut c, &who.owner, a.id).await,
        Err(DataError::Conflict(r)) if r == "media_not_pending"
    ));
    MediaRepo::set_failed(&mut c, &who.owner, a.id)
        .await
        .unwrap();
    assert_eq!(
        MediaRepo::get(&mut c, &who.owner, a.id)
            .await
            .unwrap()
            .status,
        MediaStatus::Failed
    );
}

#[sqlx::test]
async fn new_methods_follow_the_access_matrix(pool: PgPool) {
    let owner = seed_user(&pool, "active").await;
    let who = callers(&pool, owner, &[]).await;
    let mut c = pool.acquire().await.unwrap();
    for ok in [&who.owner, &who.edit, &who.publish, &who.limited] {
        let a = MediaRepo::reserve(&mut c, ok, upload(10)).await.unwrap();
        MediaRepo::lock_session(&mut c, ok, a.id, Utc::now())
            .await
            .unwrap();
        MediaRepo::set_offset(&mut c, ok, a.id, 1).await.unwrap();
        MediaRepo::set_processing(&mut c, ok, a.id).await.unwrap();
        MediaRepo::set_failed(&mut c, ok, a.id).await.unwrap();
    }
    let a = MediaRepo::reserve(&mut c, &who.owner, upload(10))
        .await
        .unwrap();
    assert!(matches!(
        MediaRepo::reserve(&mut c, &who.view, upload(1)).await,
        Err(DataError::Scope(ScopeError::InsufficientAccess))
    ));
    assert!(matches!(
        MediaRepo::lock_session(&mut c, &who.view, a.id, Utc::now()).await,
        Err(DataError::Scope(ScopeError::InsufficientAccess))
    ));
    assert!(matches!(
        MediaRepo::set_offset(&mut c, &who.view, a.id, 1).await,
        Err(DataError::Scope(ScopeError::InsufficientAccess))
    ));
    assert!(matches!(
        MediaRepo::set_processing(&mut c, &who.view, a.id).await,
        Err(DataError::Scope(ScopeError::InsufficientAccess))
    ));
    assert!(matches!(
        MediaRepo::set_failed(&mut c, &who.view, a.id).await,
        Err(DataError::Scope(ScopeError::InsufficientAccess))
    ));
    assert!(matches!(
        MediaRepo::lock_session(&mut c, &who.stranger, a.id, Utc::now()).await,
        Err(DataError::NotFound)
    ));
    assert!(matches!(
        MediaRepo::set_offset(&mut c, &who.stranger, a.id, 1).await,
        Err(DataError::NotFound)
    ));
    assert!(matches!(
        MediaRepo::set_processing(&mut c, &who.stranger, a.id).await,
        Err(DataError::NotFound)
    ));
    assert!(matches!(
        MediaRepo::set_failed(&mut c, &who.stranger, a.id).await,
        Err(DataError::NotFound)
    ));
}

#[sqlx::test]
async fn delete_returns_keys(pool: PgPool) {
    let owner = seed_user(&pool, "active").await;
    let who = callers(&pool, owner, &[]).await;
    let mut c = pool.acquire().await.unwrap();
    let a = MediaRepo::insert(&mut c, &who.owner, new_media(MediaStatus::Ready, 10, None))
        .await
        .unwrap();
    let gone = MediaRepo::delete(&mut c, &who.owner, a.id).await.unwrap();
    assert_eq!(gone.storage_key, a.storage_key);
    assert_eq!(gone.id, a.id);
}

#[sqlx::test]
async fn find_ready_public_ignores_uploading(pool: PgPool) {
    let owner = seed_user(&pool, "active").await;
    let who = callers(&pool, owner, &[]).await;
    let mut c = pool.acquire().await.unwrap();
    let open = MediaRepo::reserve(&mut c, &who.owner, upload(10))
        .await
        .unwrap();
    assert!(
        MediaRepo::find_ready(&mut c, owner, open.id)
            .await
            .unwrap()
            .is_none()
    );
    assert!(
        MediaRepo::find_ready_public(&mut c, open.id)
            .await
            .unwrap()
            .is_none()
    );
    MediaRepo::set_ready(&mut c, &who.owner, open.id, ready("cleaned/2", 10))
        .await
        .unwrap();
    assert!(
        MediaRepo::find_ready(&mut c, owner, open.id)
            .await
            .unwrap()
            .is_some()
    );
    let m = MediaRepo::find_ready_public(&mut c, open.id)
        .await
        .unwrap()
        .unwrap();
    assert_eq!(m.id, open.id);
    let other = seed_user(&pool, "active").await;
    assert!(
        MediaRepo::find_ready(&mut c, other, open.id)
            .await
            .unwrap()
            .is_none()
    );
}

#[sqlx::test]
async fn take_garbage_takes_failed_expired_and_stale_processing(pool: PgPool) {
    let owner = seed_user(&pool, "active").await;
    let who = callers(&pool, owner, &[]).await;
    let mut c = pool.acquire().await.unwrap();
    let failed = MediaRepo::reserve(&mut c, &who.owner, upload(10))
        .await
        .unwrap();
    MediaRepo::set_failed(&mut c, &who.owner, failed.id)
        .await
        .unwrap();
    let expired = MediaRepo::reserve(&mut c, &who.owner, upload(10))
        .await
        .unwrap();
    sqlx::query(
        "UPDATE media_assets SET upload_expires_at = now() - interval '1 hour' WHERE id = $1",
    )
    .bind(expired.id.as_uuid())
    .execute(&pool)
    .await
    .unwrap();
    let stale = MediaRepo::reserve(&mut c, &who.owner, upload(10))
        .await
        .unwrap();
    MediaRepo::set_processing(&mut c, &who.owner, stale.id)
        .await
        .unwrap();
    sqlx::query("UPDATE media_assets SET updated_at = now() - interval '2 days' WHERE id = $1")
        .bind(stale.id.as_uuid())
        .execute(&pool)
        .await
        .unwrap();
    let fresh = MediaRepo::reserve(&mut c, &who.owner, upload(10))
        .await
        .unwrap();
    let fresh_processing = MediaRepo::reserve(&mut c, &who.owner, upload(10))
        .await
        .unwrap();
    MediaRepo::set_processing(&mut c, &who.owner, fresh_processing.id)
        .await
        .unwrap();
    let kept_ready = MediaRepo::insert(&mut c, &who.owner, new_media(MediaStatus::Ready, 1, None))
        .await
        .unwrap();

    let now = Utc::now();
    let taken = MediaRepo::take_garbage(&mut c, now, now - Duration::hours(24), 500)
        .await
        .unwrap();
    let mut ids: Vec<_> = taken.iter().map(|g| g.id.as_uuid()).collect();
    ids.sort();
    let mut want = vec![
        failed.id.as_uuid(),
        expired.id.as_uuid(),
        stale.id.as_uuid(),
    ];
    want.sort();
    assert_eq!(ids, want);
    for id in [fresh.id, fresh_processing.id, kept_ready.id] {
        MediaRepo::get(&mut c, &who.owner, id).await.unwrap();
    }
    let again = MediaRepo::take_garbage(&mut c, now, now - Duration::hours(24), 500)
        .await
        .unwrap();
    assert!(again.is_empty());
}

#[sqlx::test]
async fn known_keys_matches_thumbnails(pool: PgPool) {
    let owner = seed_user(&pool, "active").await;
    let who = callers(&pool, owner, &[]).await;
    let mut c = pool.acquire().await.unwrap();
    let a = MediaRepo::reserve(&mut c, &who.owner, upload(10))
        .await
        .unwrap();
    MediaRepo::set_ready(&mut c, &who.owner, a.id, ready("cleaned/3", 10))
        .await
        .unwrap();
    let keys = vec![
        a.storage_key.clone(),
        "cleaned/3".to_string(),
        "thumbs/1".to_string(),
        "unknown".to_string(),
    ];
    let known = MediaRepo::known_keys(&mut c, &keys).await.unwrap();
    assert!(!known.contains(&a.storage_key));
    assert!(known.contains("cleaned/3"));
    assert!(known.contains("thumbs/1"));
    assert!(!known.contains("unknown"));
}

/// A ready asset of `owner`.
async fn asset_of(pool: &PgPool, owner: postit_core::UserId) -> MediaAssetId {
    let who = callers(pool, owner, &[]).await;
    let mut c = pool.acquire().await.unwrap();
    MediaRepo::insert(&mut c, &who.owner, new_media(MediaStatus::Ready, 10, None))
        .await
        .unwrap()
        .id
}

async fn retain_until(pool: &PgPool, id: MediaAssetId) -> Option<DateTime<Utc>> {
    sqlx::query_scalar("SELECT retain_until FROM media_assets WHERE id = $1")
        .bind(id.as_uuid())
        .fetch_one(pool)
        .await
        .unwrap()
}

fn micros(time: DateTime<Utc>) -> DateTime<Utc> {
    DateTime::from_timestamp_micros(time.timestamp_micros()).unwrap()
}

async fn delete(pool: &PgPool, owner: postit_core::UserId, id: MediaAssetId) -> Result<(), String> {
    let mut c = pool.acquire().await.unwrap();
    MediaRepo::delete(&mut c, &postit_data::OwnerScope::own(owner), id)
        .await
        .map(|_| ())
        .map_err(|err| match err {
            DataError::Conflict(reason) => reason,
            other => format!("{other:?}"),
        })
}

async fn retain(pool: &PgPool, owner: postit_core::UserId, id: MediaAssetId, until: DateTime<Utc>) {
    let mut c = pool.acquire().await.unwrap();
    MediaRepo::retain(&mut c, owner, &[id], until)
        .await
        .unwrap();
}

#[sqlx::test]
async fn email_block_asset_refused_while_job_active(pool: PgPool) {
    let owner = seed_user(&pool, "active").await;
    let scope = postit_data::OwnerScope::own(owner);
    let acct = account(&pool, owner, "a").await;
    let p = post(&pool, owner, "hi").await;
    let asset = asset_of(&pool, owner).await;
    let mut job = new_job(p, 1, &[acct], later());
    job.snapshot.variants[0].email = Some(EmailDocument {
        subject: "News".to_owned(),
        preheader: None,
        language: EmailLanguage::EnUs,
        blocks: vec![EmailBlock::Image {
            asset,
            alt: "Header".to_owned(),
            link: None,
        }],
    });
    let job_id = job.id;
    let mut tx = pool.begin().await.unwrap();
    let locked = PostRepo::lock(&mut tx, &scope, p, None).await.unwrap();
    JobRepo::create(&mut tx, &scope, &locked, job)
        .await
        .unwrap();
    tx.commit().await.unwrap();

    assert_eq!(
        delete(&pool, owner, asset).await,
        Err("media_in_use".to_owned())
    );
    sqlx::query("UPDATE publish_jobs SET status = 'published' WHERE id = $1")
        .bind(job_id.as_uuid())
        .execute(&pool)
        .await
        .unwrap();
    assert_eq!(delete(&pool, owner, asset).await, Ok(()));
}

#[sqlx::test]
async fn retained_asset_refused_until_ttl(pool: PgPool) {
    let owner = seed_user(&pool, "active").await;
    let asset = asset_of(&pool, owner).await;
    retain(&pool, owner, asset, micros(Utc::now() + Duration::hours(1))).await;
    assert_eq!(
        delete(&pool, owner, asset).await,
        Err("media_in_use".to_owned())
    );

    // Once the TTL has passed the asset can go.
    sqlx::query("UPDATE media_assets SET retain_until = now() - interval '1 second' WHERE id = $1")
        .bind(asset.as_uuid())
        .execute(&pool)
        .await
        .unwrap();
    assert_eq!(delete(&pool, owner, asset).await, Ok(()));
}

#[sqlx::test]
async fn retention_survives_post_deletion(pool: PgPool) {
    let owner = seed_user(&pool, "active").await;
    let asset = asset_of(&pool, owner).await;
    let p = post(&pool, owner, "hi").await;
    sqlx::query(
        "INSERT INTO post_media (post_id, media_id, owner_id, position) VALUES ($1, $2, $3, 0)",
    )
    .bind(p.as_uuid())
    .bind(asset.as_uuid())
    .bind(owner.as_uuid())
    .execute(&pool)
    .await
    .unwrap();
    retain(&pool, owner, asset, micros(Utc::now() + Duration::hours(1))).await;
    sqlx::query("DELETE FROM post_media")
        .execute(&pool)
        .await
        .unwrap();
    sqlx::query("DELETE FROM posts")
        .execute(&pool)
        .await
        .unwrap();

    assert_eq!(
        delete(&pool, owner, asset).await,
        Err("media_in_use".to_owned())
    );
}

#[sqlx::test]
async fn retain_never_moves_earlier(pool: PgPool) {
    let owner = seed_user(&pool, "active").await;
    let asset = asset_of(&pool, owner).await;
    let late = micros(Utc::now() + Duration::days(300));
    let early = micros(Utc::now() + Duration::days(1));
    assert_eq!(retain_until(&pool, asset).await, None);
    retain(&pool, owner, asset, late).await;
    retain(&pool, owner, asset, early).await;
    assert_eq!(retain_until(&pool, asset).await, Some(late));
    let later_still = micros(Utc::now() + Duration::days(400));
    retain(&pool, owner, asset, later_still).await;
    assert_eq!(retain_until(&pool, asset).await, Some(later_still));
}

#[sqlx::test]
async fn retain_only_touches_the_owners_assets(pool: PgPool) {
    let owner = seed_user(&pool, "active").await;
    let other = seed_user(&pool, "active").await;
    let asset = asset_of(&pool, owner).await;
    retain(&pool, other, asset, micros(Utc::now() + Duration::days(1))).await;
    assert_eq!(retain_until(&pool, asset).await, None);
}

/// The row side of user deletion; `postit-media`'s `media_step_ignores_retain_until` runs the
/// deletion step over the files.
#[sqlx::test]
async fn deleting_the_user_cascades_held_assets(pool: PgPool) {
    let owner = seed_user(&pool, "active").await;
    let asset = asset_of(&pool, owner).await;
    retain(
        &pool,
        owner,
        asset,
        micros(Utc::now() + Duration::days(300)),
    )
    .await;
    sqlx::query("DELETE FROM users WHERE id = $1")
        .bind(owner.as_uuid())
        .execute(&pool)
        .await
        .unwrap();
    let left: i64 = sqlx::query_scalar("SELECT count(*) FROM media_assets WHERE id = $1")
        .bind(asset.as_uuid())
        .fetch_one(&pool)
        .await
        .unwrap();
    assert_eq!(left, 0);
}
