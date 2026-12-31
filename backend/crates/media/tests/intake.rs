#![allow(clippy::unwrap_used, clippy::panic, clippy::cast_possible_truncation)]

use std::path::Path;
use std::sync::Arc;

use bytes::Bytes;
use chrono::{Duration, Utc};
use futures::StreamExt;
use postit_core::{ByteStream, Clock, SystemClock, TestClock, UserId};
use postit_data::OwnerScope;
use postit_data::media::{MediaRepo, MediaStatus};
use postit_data::testkit::{callers, seed_user};
use postit_media::testkit::{media_service, media_settings};
use postit_media::{MediaService, MediaServiceError};
use sha2::{Digest, Sha256};
use sqlx::PgPool;

fn stream(chunks: Vec<std::io::Result<Bytes>>) -> ByteStream {
    futures::stream::iter(chunks).boxed()
}

fn whole(bytes: &[u8]) -> ByteStream {
    stream(
        bytes
            .chunks(7000)
            .map(|c| Ok(Bytes::copy_from_slice(c)))
            .collect(),
    )
}

/// A noisy PNG, so its size is a few hundred KiB.
fn png(w: u32, h: u32) -> Vec<u8> {
    let mut state = 0x1234_5678_u32;
    let img = image::RgbaImage::from_fn(w, h, |_, _| {
        state = state.wrapping_mul(1_664_525).wrapping_add(1_013_904_223);
        let b = state.to_le_bytes();
        image::Rgba([b[0], b[1], b[2], 255])
    });
    let mut out = std::io::Cursor::new(Vec::new());
    img.write_to(&mut out, image::ImageFormat::Png).unwrap();
    out.into_inner()
}

struct Env {
    pool: PgPool,
    dir: tempfile::TempDir,
    owner: UserId,
    scope: OwnerScope,
    service: MediaService,
}

async fn env_with(pool: PgPool, tweak: impl FnOnce(&mut postit_config::MediaSettings)) -> Env {
    let dir = tempfile::tempdir().unwrap();
    let mut settings = media_settings(dir.path());
    tweak(&mut settings);
    let owner = seed_user(&pool, "active").await;
    let service = media_service(pool.clone(), settings, Arc::new(SystemClock)).unwrap();
    Env {
        scope: OwnerScope::own(owner),
        pool,
        dir,
        owner,
        service,
    }
}

async fn env(pool: PgPool) -> Env {
    env_with(pool, |_| {}).await
}

fn files_under(root: &Path) -> Vec<std::path::PathBuf> {
    let mut found = Vec::new();
    let mut stack = vec![root.to_path_buf()];
    while let Some(dir) = stack.pop() {
        for entry in std::fs::read_dir(&dir).unwrap() {
            let path = entry.unwrap().path();
            if path.is_dir() {
                stack.push(path);
            } else {
                found.push(path);
            }
        }
    }
    found
}

async fn only_asset(env: &Env) -> postit_data::media::Media {
    let mut c = env.pool.acquire().await.unwrap();
    let page = MediaRepo::list(
        &mut c,
        &env.scope,
        emixdb::dto::Pagination {
            page: 1,
            page_size: 50,
        },
    )
    .await
    .unwrap();
    assert_eq!(page.data.len(), 1);
    page.data.into_iter().next().unwrap()
}

#[sqlx::test(migrations = "../data/migrations")]
async fn single_upload_ready_with_hash_and_dims(pool: PgPool) {
    let env = env(pool).await;
    let bytes = png(64, 32);
    let media = env
        .service
        .upload(&env.scope, "photo.png", bytes.len() as u64, whole(&bytes))
        .await
        .unwrap();
    assert_eq!(media.status, MediaStatus::Ready);
    assert_eq!(media.mime, "image/png");
    assert_eq!(media.sha256.unwrap(), Sha256::digest(&bytes).to_vec());
    assert_eq!((media.width, media.height), (Some(64), Some(32)));
    assert_eq!(u64::try_from(media.bytes).unwrap(), bytes.len() as u64);
    let thumb = media.thumbnail_key.unwrap();
    let thumb_path = env.dir.path().join(&thumb);
    assert!(thumb_path.exists(), "{thumb}");
    assert!(env.dir.path().join(&media.storage_key).exists());
}

#[sqlx::test(migrations = "../data/migrations")]
async fn single_upload_short_body_fails(pool: PgPool) {
    let env = env(pool).await;
    let err = env
        .service
        .upload(&env.scope, "a.png", 100, whole(&[1u8; 50]))
        .await
        .unwrap_err();
    assert!(
        matches!(
            err,
            MediaServiceError::Invalid {
                field: "content_length"
            }
        ),
        "{err:?}"
    );
    assert_eq!(only_asset(&env).await.status, MediaStatus::Failed);
    assert_eq!(files_under(env.dir.path()), [] as [std::path::PathBuf; 0]);
}

#[sqlx::test(migrations = "../data/migrations")]
async fn long_body_fails(pool: PgPool) {
    let env = env(pool).await;
    let err = env
        .service
        .upload(&env.scope, "a.png", 100, whole(&[1u8; 150]))
        .await
        .unwrap_err();
    assert!(
        matches!(
            err,
            MediaServiceError::Invalid {
                field: "content_length"
            }
        ),
        "{err:?}"
    );
    assert_eq!(only_asset(&env).await.status, MediaStatus::Failed);
    assert_eq!(files_under(env.dir.path()), [] as [std::path::PathBuf; 0]);
}

#[sqlx::test(migrations = "../data/migrations")]
async fn spoofed_mime_refused(pool: PgPool) {
    let env = env(pool).await;
    let bytes = png(16, 16);
    let err = env
        .service
        .upload(&env.scope, "clip.mp4", bytes.len() as u64, whole(&bytes))
        .await
        .unwrap_err();
    assert!(
        matches!(err, MediaServiceError::UnsupportedMediaType),
        "{err:?}"
    );
    assert_eq!(only_asset(&env).await.status, MediaStatus::Failed);
    assert_eq!(files_under(env.dir.path()), [] as [std::path::PathBuf; 0]);
}

#[sqlx::test(migrations = "../data/migrations")]
async fn svg_and_html_refused(pool: PgPool) {
    let env = env(pool).await;
    for body in [
        &b"<svg xmlns=\"http://www.w3.org/2000/svg\"><script>alert(1)</script></svg>"[..],
        &b"<!doctype html><script>alert(1)</script>"[..],
    ] {
        let err = env
            .service
            .upload(&env.scope, "x.png", body.len() as u64, whole(body))
            .await
            .unwrap_err();
        assert!(
            matches!(err, MediaServiceError::UnsupportedMediaType),
            "{err:?}"
        );
    }
    assert_eq!(files_under(env.dir.path()), [] as [std::path::PathBuf; 0]);
    // An SVG name is refused before any row exists.
    let err = env
        .service
        .upload(&env.scope, "x.svg", 4, whole(b"<svg"))
        .await
        .unwrap_err();
    assert!(matches!(err, MediaServiceError::UnsupportedMediaType));
}

fn failing_after(bytes: &[u8], good: usize) -> ByteStream {
    let mut chunks: Vec<std::io::Result<Bytes>> = bytes[..good]
        .chunks(5000)
        .map(|c| Ok(Bytes::copy_from_slice(c)))
        .collect();
    chunks.push(Err(std::io::Error::new(
        std::io::ErrorKind::ConnectionReset,
        "reset",
    )));
    stream(chunks)
}

#[sqlx::test(migrations = "../data/migrations")]
async fn session_resume_after_drop_same_hash(pool: PgPool) {
    let env = env(pool).await;
    let bytes = png(256, 256);
    let total = bytes.len() as u64;
    let session = env
        .service
        .start_session(&env.scope, "big.png", total)
        .await
        .unwrap();
    let id = session.id;
    let forty = (total * 40 / 100) as usize;
    let quarter = (total * 25 / 100) as usize;

    // The connection drops after 25%: the stored offset does not move.
    let err = env
        .service
        .append(
            &env.scope,
            id,
            0,
            forty as u64 - 1,
            total,
            failing_after(&bytes, quarter),
        )
        .await
        .unwrap_err();
    assert!(matches!(err, MediaServiceError::BodyUnreadable), "{err:?}");
    assert_eq!(
        env.service.offset(&env.scope, id).await.unwrap(),
        (0, total)
    );

    // Resume from the reported offset with a chunk shorter than what the drop left behind:
    // the file is cut to the committed offset, not left at the longer length.
    let ten = (total / 10) as usize;
    let offset = env
        .service
        .append(
            &env.scope,
            id,
            0,
            ten as u64 - 1,
            total,
            whole(&bytes[..ten]),
        )
        .await
        .unwrap();
    assert_eq!(offset, ten as u64);
    let stored = std::fs::metadata(env.dir.path().join(&session.storage_key)).unwrap();
    assert_eq!(stored.len(), ten as u64);
    let offset = env
        .service
        .append(
            &env.scope,
            id,
            ten as u64,
            forty as u64 - 1,
            total,
            whole(&bytes[ten..forty]),
        )
        .await
        .unwrap();
    assert_eq!(offset, forty as u64);
    let offset = env
        .service
        .append(
            &env.scope,
            id,
            forty as u64,
            total - 1,
            total,
            whole(&bytes[forty..]),
        )
        .await
        .unwrap();
    assert_eq!(offset, total);

    let done = env.service.complete(&env.scope, id).await.unwrap();
    assert_eq!(done.status, MediaStatus::Ready);
    assert_eq!(done.sha256.unwrap(), Sha256::digest(&bytes).to_vec());
    assert_eq!(u64::try_from(done.bytes).unwrap(), total);
}

#[sqlx::test(migrations = "../data/migrations")]
async fn offset_mismatch_reports_offset(pool: PgPool) {
    let env = env(pool).await;
    let session = env
        .service
        .start_session(&env.scope, "a.png", 100)
        .await
        .unwrap();
    let err = env
        .service
        .append(&env.scope, session.id, 10, 19, 100, whole(&[0u8; 10]))
        .await
        .unwrap_err();
    assert!(
        matches!(err, MediaServiceError::UploadOffsetMismatch { offset: 0 }),
        "{err:?}"
    );
}

#[sqlx::test(migrations = "../data/migrations")]
async fn range_past_total_refused(pool: PgPool) {
    let env = env(pool).await;
    let session = env
        .service
        .start_session(&env.scope, "a.png", 100)
        .await
        .unwrap();
    for (start, end, total) in [(0, 100, 100), (0, 49, 99), (50, 10, 100)] {
        let err = env
            .service
            .append(&env.scope, session.id, start, end, total, whole(&[0u8; 50]))
            .await
            .unwrap_err();
        assert!(
            matches!(
                err,
                MediaServiceError::Invalid {
                    field: "content_range"
                }
            ),
            "{start}-{end}/{total}: {err:?}"
        );
    }
    // A body that does not match its range is refused too.
    let err = env
        .service
        .append(&env.scope, session.id, 0, 49, 100, whole(&[0u8; 20]))
        .await
        .unwrap_err();
    assert!(matches!(
        err,
        MediaServiceError::Invalid {
            field: "content_range"
        }
    ));
    assert_eq!(
        env.service.offset(&env.scope, session.id).await.unwrap().0,
        0
    );
}

#[sqlx::test(migrations = "../data/migrations")]
async fn complete_before_last_byte_refused(pool: PgPool) {
    let env = env(pool).await;
    let session = env
        .service
        .start_session(&env.scope, "a.png", 100)
        .await
        .unwrap();
    env.service
        .append(&env.scope, session.id, 0, 59, 100, whole(&[0u8; 60]))
        .await
        .unwrap();
    let err = env
        .service
        .complete(&env.scope, session.id)
        .await
        .unwrap_err();
    assert!(
        matches!(err, MediaServiceError::UploadOffsetMismatch { offset: 60 }),
        "{err:?}"
    );
    // The session is still open.
    assert_eq!(
        env.service.offset(&env.scope, session.id).await.unwrap().0,
        60
    );
}

#[sqlx::test(migrations = "../data/migrations")]
async fn expired_session_not_found(pool: PgPool) {
    let env = env(pool.clone()).await;
    let session = env
        .service
        .start_session(&env.scope, "a.png", 100)
        .await
        .unwrap();
    let later: Arc<dyn Clock> = Arc::new(TestClock::new(Utc::now() + Duration::hours(25)));
    let service = media_service(pool, media_settings(env.dir.path()), later).unwrap();
    let err = service
        .append(&env.scope, session.id, 0, 9, 100, whole(&[0u8; 10]))
        .await
        .unwrap_err();
    assert!(matches!(err, MediaServiceError::NotFound), "{err:?}");
    assert!(matches!(
        service.offset(&env.scope, session.id).await,
        Err(MediaServiceError::NotFound)
    ));
    assert!(matches!(
        service.complete(&env.scope, session.id).await,
        Err(MediaServiceError::NotFound)
    ));
}

#[sqlx::test(migrations = "../data/migrations")]
async fn quota_enforced_up_front(pool: PgPool) {
    let env = env(pool.clone()).await;
    sqlx::query(
        "INSERT INTO user_limits (user_id, email_daily_cap, contacts_cap, storage_quota_bytes)
         VALUES ($1, 1, 1, 50)",
    )
    .bind(env.owner.as_uuid())
    .execute(&pool)
    .await
    .unwrap();
    let err = env
        .service
        .start_session(&env.scope, "a.png", 51)
        .await
        .unwrap_err();
    assert!(
        matches!(
            err,
            MediaServiceError::StorageQuotaExceeded { quota: 50, used: 0 }
        ),
        "{err:?}"
    );
    let err = env
        .service
        .upload(&env.scope, "a.png", 51, whole(&[0u8; 51]))
        .await
        .unwrap_err();
    assert!(matches!(
        err,
        MediaServiceError::StorageQuotaExceeded { .. }
    ));
    assert_eq!(files_under(env.dir.path()), [] as [std::path::PathBuf; 0]);
}

#[sqlx::test(migrations = "../data/migrations")]
async fn kind_limit_up_front(pool: PgPool) {
    let env = env_with(pool, |s| {
        s.video_max_bytes = 10;
        s.image_max_bytes = 20;
    })
    .await;
    let err = env
        .service
        .start_session(&env.scope, "a.mp4", 11)
        .await
        .unwrap_err();
    assert!(
        matches!(err, MediaServiceError::PayloadTooLarge { max: 10 }),
        "{err:?}"
    );
    let err = env
        .service
        .upload(&env.scope, "a.png", 21, whole(&[0u8; 21]))
        .await
        .unwrap_err();
    assert!(
        matches!(err, MediaServiceError::PayloadTooLarge { max: 20 }),
        "{err:?}"
    );
    // Nothing was reserved.
    let mut c = env.pool.acquire().await.unwrap();
    assert_eq!(MediaRepo::stored_bytes(&mut c, env.owner).await.unwrap(), 0);
}

#[sqlx::test(migrations = "../data/migrations")]
async fn hostile_filenames(pool: PgPool) {
    let env = env(pool).await;
    let bytes = png(8, 8);
    let ok_names = ["../../etc/passwd.png", "a/b\\c.png", "תמונה יפה.png"];
    for name in ok_names {
        let media = env
            .service
            .upload(&env.scope, name, bytes.len() as u64, whole(&bytes))
            .await
            .unwrap();
        assert_eq!(media.original_filename.as_deref(), Some(name));
        assert!(!media.storage_key.contains(".."), "{}", media.storage_key);
        assert!(!media.storage_key.contains("passwd"));
        assert!(env.dir.path().join(&media.storage_key).exists());
    }
    // Every file landed under the root, under a generated name.
    for file in files_under(env.dir.path()) {
        assert!(file.starts_with(env.dir.path()));
    }
    let long = format!("{}.png", "a".repeat(300));
    for bad in [long.as_str(), "nul\0.png", "   ", ""] {
        let err = env
            .service
            .upload(&env.scope, bad, bytes.len() as u64, whole(&bytes))
            .await
            .unwrap_err();
        assert!(
            matches!(err, MediaServiceError::Invalid { field: "filename" }),
            "{bad:?}: {err:?}"
        );
    }
}

#[sqlx::test(migrations = "../data/migrations")]
async fn zero_size_refused(pool: PgPool) {
    let env = env(pool).await;
    let err = env
        .service
        .start_session(&env.scope, "a.png", 0)
        .await
        .unwrap_err();
    assert!(
        matches!(err, MediaServiceError::Invalid { field: "size" }),
        "{err:?}"
    );
    let err = env
        .service
        .upload(&env.scope, "a.png", 0, whole(b""))
        .await
        .unwrap_err();
    assert!(
        matches!(err, MediaServiceError::Invalid { field: "size" }),
        "{err:?}"
    );
}

#[sqlx::test(migrations = "../data/migrations")]
async fn viewers_cannot_upload(pool: PgPool) {
    let env = env(pool.clone()).await;
    let who = callers(&pool, env.owner, &[]).await;
    let err = env
        .service
        .start_session(&who.view, "a.png", 10)
        .await
        .unwrap_err();
    assert!(matches!(err, MediaServiceError::Scope(_)), "{err:?}");
    let session = env
        .service
        .start_session(&env.scope, "a.png", 10)
        .await
        .unwrap();
    let err = env
        .service
        .append(&who.view, session.id, 0, 9, 10, whole(&[0u8; 10]))
        .await
        .unwrap_err();
    assert!(matches!(err, MediaServiceError::Scope(_)), "{err:?}");
    let err = env
        .service
        .complete(&who.view, session.id)
        .await
        .unwrap_err();
    assert!(matches!(err, MediaServiceError::Scope(_)), "{err:?}");
}

/// A body the test feeds by hand, so a request can be held mid-stream.
fn fed() -> (
    futures::channel::mpsc::UnboundedSender<std::io::Result<Bytes>>,
    ByteStream,
) {
    let (tx, rx) = futures::channel::mpsc::unbounded();
    (tx, rx.boxed())
}

fn parts_under(env: &Env) -> Vec<std::path::PathBuf> {
    let dir = env.dir.path().join(postit_media::PARTS_DIR);
    if dir.exists() {
        files_under(&dir)
    } else {
        Vec::new()
    }
}

#[sqlx::test(migrations = "../data/migrations")]
async fn append_holds_no_row_lock_while_the_body_streams(pool: PgPool) {
    let env = env(pool).await;
    let bytes = png(64, 64);
    let total = bytes.len() as u64;
    let session = env
        .service
        .start_session(&env.scope, "a.png", total)
        .await
        .unwrap();
    let (feed, body) = fed();
    let service = env.service.clone();
    let scope = env.scope.clone();
    let append = tokio::spawn(async move {
        service
            .append(&scope, session.id, 0, total - 1, total, body)
            .await
    });
    let half = bytes.len() / 2;
    feed.unbounded_send(Ok(Bytes::copy_from_slice(&bytes[..half])))
        .unwrap();
    tokio::time::sleep(std::time::Duration::from_millis(200)).await;

    // Mid-stream the upload row is free: a slow client cannot pin a connection or a lock.
    let mut tx = env.pool.begin().await.unwrap();
    sqlx::query("SELECT id FROM media_assets WHERE id = $1 FOR UPDATE NOWAIT")
        .bind(session.id.as_uuid())
        .execute(&mut *tx)
        .await
        .unwrap();
    tx.rollback().await.unwrap();

    feed.unbounded_send(Ok(Bytes::copy_from_slice(&bytes[half..])))
        .unwrap();
    drop(feed);
    assert_eq!(append.await.unwrap().unwrap(), total);
    assert_eq!(parts_under(&env), [] as [std::path::PathBuf; 0]);
    let done = env.service.complete(&env.scope, session.id).await.unwrap();
    assert_eq!(done.sha256.unwrap(), Sha256::digest(&bytes).to_vec());
}

#[sqlx::test(migrations = "../data/migrations")]
async fn concurrent_appends_of_one_range_commit_once(pool: PgPool) {
    let env = env(pool).await;
    let session = env
        .service
        .start_session(&env.scope, "a.png", 20)
        .await
        .unwrap();
    let (slow_feed, slow_body) = fed();
    let service = env.service.clone();
    let scope = env.scope.clone();
    let slow = tokio::spawn(async move {
        service
            .append(&scope, session.id, 0, 9, 20, slow_body)
            .await
    });
    slow_feed
        .unbounded_send(Ok(Bytes::from_static(b"AAAA")))
        .unwrap();
    tokio::time::sleep(std::time::Duration::from_millis(100)).await;

    // A retry of the same range wins while the first request still streams.
    let offset = env
        .service
        .append(&env.scope, session.id, 0, 9, 20, whole(b"BBBBBBBBBB"))
        .await
        .unwrap();
    assert_eq!(offset, 10);

    slow_feed
        .unbounded_send(Ok(Bytes::from_static(b"AAAAAA")))
        .unwrap();
    drop(slow_feed);
    let err = slow.await.unwrap().unwrap_err();
    assert!(
        matches!(err, MediaServiceError::UploadOffsetMismatch { offset: 10 }),
        "{err:?}"
    );
    let stored = std::fs::read(env.dir.path().join(&session.storage_key)).unwrap();
    assert_eq!(stored, b"BBBBBBBBBB");
    assert_eq!(parts_under(&env), [] as [std::path::PathBuf; 0]);
}

#[sqlx::test(migrations = "../data/migrations")]
async fn complete_keeps_the_upload_open_after_a_failure_that_is_not_the_file(pool: PgPool) {
    let env = env(pool).await;
    let bytes = png(32, 32);
    let total = bytes.len() as u64;
    let session = env
        .service
        .start_session(&env.scope, "a.png", total)
        .await
        .unwrap();
    env.service
        .append(&env.scope, session.id, 0, total - 1, total, whole(&bytes))
        .await
        .unwrap();
    // The stored file cannot be read: a disk problem, not a refusal of its content.
    let path = env.dir.path().join(&session.storage_key);
    std::fs::remove_file(&path).unwrap();
    let err = env
        .service
        .complete(&env.scope, session.id)
        .await
        .unwrap_err();
    assert!(matches!(err, MediaServiceError::Io(_)), "{err:?}");
    assert_eq!(only_asset(&env).await.status, MediaStatus::Uploading);

    // Once the bytes are back, asking again finishes the upload.
    std::fs::write(&path, &bytes).unwrap();
    let done = env.service.complete(&env.scope, session.id).await.unwrap();
    assert_eq!(done.status, MediaStatus::Ready);
}

/// Waits `delay` before probing, or forever when `delay` is `None`.
struct SlowProbe(Option<std::time::Duration>);

#[async_trait::async_trait]
impl postit_core::MediaProbe for SlowProbe {
    async fn probe(
        &self,
        path: &Path,
        mime: &str,
    ) -> Result<postit_core::ProbeInfo, postit_core::MediaError> {
        match self.0 {
            Some(delay) => tokio::time::sleep(delay).await,
            None => futures::future::pending::<()>().await,
        }
        postit_core::MediaProbe::probe(&postit_media::NativeProbe, path, mime).await
    }
}

async fn env_with_probe<P: postit_core::MediaProbe + 'static>(
    pool: PgPool,
    probe: P,
    tweak: impl FnOnce(&mut postit_config::MediaSettings),
) -> Env {
    let dir = tempfile::tempdir().unwrap();
    let mut settings = media_settings(dir.path());
    tweak(&mut settings);
    let owner = seed_user(&pool, "active").await;
    let service = postit_media::testkit::media_service_with_probe(
        pool.clone(),
        settings,
        Arc::new(SystemClock),
        Arc::new(probe),
    )
    .unwrap();
    Env {
        scope: OwnerScope::own(owner),
        pool,
        dir,
        owner,
        service,
    }
}

#[sqlx::test(migrations = "../data/migrations")]
async fn complete_finishes_when_its_request_is_dropped(pool: PgPool) {
    let env = env_with_probe(
        pool,
        SlowProbe(Some(std::time::Duration::from_millis(300))),
        |_| {},
    )
    .await;
    let bytes = png(32, 32);
    let total = bytes.len() as u64;
    let session = env
        .service
        .start_session(&env.scope, "a.png", total)
        .await
        .unwrap();
    env.service
        .append(&env.scope, session.id, 0, total - 1, total, whole(&bytes))
        .await
        .unwrap();
    // The request goes away while the file is still being checked: only once the asset reads
    // `processing`, because a request dropped before that commits has changed nothing.
    let mut complete = Box::pin(env.service.complete(&env.scope, session.id));
    let checking = async {
        while only_asset(&env).await.status != MediaStatus::Processing {
            tokio::time::sleep(std::time::Duration::from_millis(5)).await;
        }
    };
    tokio::select! {
        result = &mut complete => panic!("finished before it was dropped: {result:?}"),
        () = checking => {}
    }
    drop(complete);
    let mut status = MediaStatus::Processing;
    for _ in 0..50 {
        status = only_asset(&env).await.status;
        if status != MediaStatus::Processing {
            break;
        }
        tokio::time::sleep(std::time::Duration::from_millis(100)).await;
    }
    assert_eq!(status, MediaStatus::Ready);
}

#[sqlx::test(migrations = "../data/migrations")]
async fn a_probe_that_never_ends_refuses_the_file(pool: PgPool) {
    let env = env_with_probe(pool, SlowProbe(None), |s| {
        s.complete_timeout = std::time::Duration::from_millis(200);
    })
    .await;
    let bytes = png(32, 32);
    let err = env
        .service
        .upload(&env.scope, "a.png", bytes.len() as u64, whole(&bytes))
        .await
        .unwrap_err();
    assert!(
        matches!(err, MediaServiceError::UnsupportedMediaType),
        "{err:?}"
    );
    assert_eq!(only_asset(&env).await.status, MediaStatus::Failed);
    assert_eq!(files_under(env.dir.path()), [] as [std::path::PathBuf; 0]);
}

#[sqlx::test(migrations = "../data/migrations")]
async fn an_idle_body_reads_as_timed_out(pool: PgPool) {
    let env = env(pool).await;
    let session = env
        .service
        .start_session(&env.scope, "a.png", 10)
        .await
        .unwrap();
    let body = stream(vec![Err(std::io::Error::new(
        std::io::ErrorKind::TimedOut,
        "idle",
    ))]);
    let err = env
        .service
        .append(&env.scope, session.id, 0, 9, 10, body)
        .await
        .unwrap_err();
    assert!(matches!(err, MediaServiceError::BodyTimedOut), "{err:?}");
}

// --- cleaning at upload ----------------------------------------------------

fn fixture(name: &str) -> std::path::PathBuf {
    Path::new(env!("CARGO_MANIFEST_DIR"))
        .join("tests")
        .join("fixtures")
        .join(name)
}

fn png_with_trailing(w: u32, h: u32) -> Vec<u8> {
    let mut bytes = png(w, h);
    bytes.extend_from_slice(b"GPS +48.8577");
    bytes
}

fn jpeg_segment(marker: u8, contents: &[u8]) -> Vec<u8> {
    let mut segment = vec![0xFF, marker];
    segment.extend_from_slice(&u16::try_from(contents.len() + 2).unwrap().to_be_bytes());
    segment.extend_from_slice(contents);
    segment
}

fn jpeg_with_orientation(w: u32, h: u32, orientation: u8) -> Vec<u8> {
    let mut out = std::io::Cursor::new(Vec::new());
    image::DynamicImage::ImageRgb8(image::RgbImage::from_pixel(w, h, image::Rgb([180, 40, 40])))
        .write_to(&mut out, image::ImageFormat::Jpeg)
        .unwrap();
    let base = out.into_inner();
    if orientation == 1 {
        return base;
    }
    let mut tiff = Vec::new();
    tiff.extend_from_slice(b"II*\0");
    tiff.extend_from_slice(&8u32.to_le_bytes());
    tiff.extend_from_slice(&1u16.to_le_bytes());
    tiff.extend_from_slice(&0x0112u16.to_le_bytes());
    tiff.extend_from_slice(&3u16.to_le_bytes());
    tiff.extend_from_slice(&1u32.to_le_bytes());
    tiff.extend_from_slice(&u32::from(orientation).to_le_bytes());
    tiff.extend_from_slice(&0u32.to_le_bytes());
    let mut exif = b"Exif\0\0".to_vec();
    exif.extend_from_slice(&tiff);
    let mut rotated = base[..2].to_vec();
    rotated.extend_from_slice(&jpeg_segment(0xE1, &exif));
    rotated.extend_from_slice(&base[2..]);
    rotated
}

#[sqlx::test(migrations = "../data/migrations")]
async fn stored_size_and_hash_are_the_cleaned_files(pool: PgPool) {
    let env = env(pool).await;
    let original = png_with_trailing(48, 32);
    let cleaned = postit_media::clean_image("image/png", &original)
        .unwrap()
        .bytes;
    assert!(cleaned.len() < original.len());

    let single = env
        .service
        .upload(
            &env.scope,
            "photo.png",
            original.len() as u64,
            whole(&original),
        )
        .await
        .unwrap();
    assert_eq!(u64::try_from(single.bytes).unwrap(), cleaned.len() as u64);
    assert_eq!(
        single.sha256.clone().unwrap(),
        Sha256::digest(&cleaned).to_vec()
    );
    assert_eq!(
        std::fs::read(env.dir.path().join(&single.storage_key)).unwrap(),
        cleaned
    );

    let total = original.len() as u64;
    let session = env
        .service
        .start_session(&env.scope, "big.png", total)
        .await
        .unwrap();
    let half = (total / 2) as usize;
    env.service
        .append(
            &env.scope,
            session.id,
            0,
            half as u64 - 1,
            total,
            whole(&original[..half]),
        )
        .await
        .unwrap();
    env.service
        .append(
            &env.scope,
            session.id,
            half as u64,
            total - 1,
            total,
            whole(&original[half..]),
        )
        .await
        .unwrap();
    let chunked = env.service.complete(&env.scope, session.id).await.unwrap();
    assert_eq!(chunked.status, MediaStatus::Ready);
    assert_eq!(u64::try_from(chunked.bytes).unwrap(), cleaned.len() as u64);
    assert_eq!(chunked.sha256.unwrap(), Sha256::digest(&cleaned).to_vec());
    assert_eq!(
        std::fs::read(env.dir.path().join(&chunked.storage_key)).unwrap(),
        cleaned
    );
}

#[sqlx::test(migrations = "../data/migrations")]
async fn rotated_photo_has_displayed_dimensions(pool: PgPool) {
    let env = env(pool).await;
    let photo = jpeg_with_orientation(40, 30, 6);
    let media = env
        .service
        .upload(&env.scope, "rotated.jpg", photo.len() as u64, whole(&photo))
        .await
        .unwrap();
    assert_eq!((media.width, media.height), (Some(30), Some(40)));

    let movie = std::fs::read(fixture("portrait.mov")).unwrap();
    let video = env
        .service
        .upload(
            &env.scope,
            "portrait.mov",
            movie.len() as u64,
            whole(&movie),
        )
        .await
        .unwrap();
    assert_eq!((video.width, video.height), (Some(240), Some(320)));
}

#[sqlx::test(migrations = "../data/migrations")]
async fn refused_file_leaves_nothing(pool: PgPool) {
    let first = env(pool.clone()).await;
    let mut damaged = png(32, 32);
    damaged.truncate(damaged.len() / 2);
    let err = first
        .service
        .upload(
            &first.scope,
            "broken.png",
            damaged.len() as u64,
            whole(&damaged),
        )
        .await
        .unwrap_err();
    assert!(matches!(err, MediaServiceError::NotCleanable), "{err:?}");
    assert_eq!(only_asset(&first).await.status, MediaStatus::Failed);
    assert_eq!(files_under(first.dir.path()), [] as [std::path::PathBuf; 0]);

    let second = env(pool).await;
    let total = damaged.len() as u64;
    let session = second
        .service
        .start_session(&second.scope, "broken.png", total)
        .await
        .unwrap();
    second
        .service
        .append(
            &second.scope,
            session.id,
            0,
            total - 1,
            total,
            whole(&damaged),
        )
        .await
        .unwrap();
    let err = second
        .service
        .complete(&second.scope, session.id)
        .await
        .unwrap_err();
    assert!(matches!(err, MediaServiceError::NotCleanable), "{err:?}");
    assert_eq!(only_asset(&second).await.status, MediaStatus::Failed);
    assert_eq!(
        files_under(second.dir.path()),
        [] as [std::path::PathBuf; 0]
    );
}

#[sqlx::test(migrations = "../data/migrations")]
async fn ready_row_names_the_cleaned_file(pool: PgPool) {
    let env = env(pool).await;
    let original = png(48, 32);
    let total = original.len() as u64;
    let session = env
        .service
        .start_session(&env.scope, "photo.png", total)
        .await
        .unwrap();
    env.service
        .append(
            &env.scope,
            session.id,
            0,
            total - 1,
            total,
            whole(&original),
        )
        .await
        .unwrap();
    let done = env.service.complete(&env.scope, session.id).await.unwrap();
    assert_eq!(done.status, MediaStatus::Ready);
    assert_ne!(done.storage_key, session.storage_key);
    let stored = std::fs::read(env.dir.path().join(&done.storage_key)).unwrap();
    assert_eq!(
        done.sha256.clone().unwrap(),
        Sha256::digest(&stored).to_vec()
    );
    assert!(!env.dir.path().join(&session.storage_key).exists());
    assert_eq!(
        done.thumbnail_key.as_deref(),
        Some(format!("{}.thumb.jpg", done.storage_key).as_str())
    );
    assert!(env.dir.path().join(done.thumbnail_key.unwrap()).exists());
    assert!(
        !env.dir
            .path()
            .join(format!("{}.thumb.jpg", session.storage_key))
            .exists()
    );
}

struct FailOnceProbe {
    failed: std::sync::atomic::AtomicBool,
}

#[async_trait::async_trait]
impl postit_core::MediaProbe for FailOnceProbe {
    async fn probe(
        &self,
        path: &Path,
        mime: &str,
    ) -> Result<postit_core::ProbeInfo, postit_core::MediaError> {
        if !self.failed.swap(true, std::sync::atomic::Ordering::SeqCst) {
            return Err(postit_core::MediaError::Io(
                "injected probe I/O failure".to_owned(),
            ));
        }
        postit_core::MediaProbe::probe(&postit_media::NativeProbe, path, mime).await
    }
}

#[sqlx::test(migrations = "../data/migrations")]
async fn completion_can_be_asked_again(pool: PgPool) {
    let env = env_with_probe(
        pool.clone(),
        FailOnceProbe {
            failed: std::sync::atomic::AtomicBool::new(false),
        },
        |_| {},
    )
    .await;
    let original = png_with_trailing(32, 32);
    let total = original.len() as u64;
    let session = env
        .service
        .start_session(&env.scope, "photo.png", total)
        .await
        .unwrap();
    env.service
        .append(
            &env.scope,
            session.id,
            0,
            total - 1,
            total,
            whole(&original),
        )
        .await
        .unwrap();
    let uploaded = env.dir.path().join(&session.storage_key);
    let err = env
        .service
        .complete(&env.scope, session.id)
        .await
        .unwrap_err();
    assert!(matches!(err, MediaServiceError::Io(_)), "{err:?}");
    let row = only_asset(&env).await;
    assert_eq!(row.status, MediaStatus::Uploading);
    assert_eq!(row.storage_key, session.storage_key);
    assert_eq!(std::fs::read(&uploaded).unwrap(), original);
    assert_eq!(files_under(env.dir.path()), vec![uploaded.clone()]);

    let done = env.service.complete(&env.scope, session.id).await.unwrap();
    assert_eq!(done.status, MediaStatus::Ready);
    assert_ne!(done.storage_key, session.storage_key);
    assert!(!uploaded.exists());
}

#[sqlx::test(migrations = "../data/migrations")]
async fn completion_can_be_asked_again_after_set_ready_failure(pool: PgPool) {
    let env = env(pool.clone()).await;
    sqlx::query(
        "CREATE FUNCTION fail_media_ready() RETURNS trigger AS $$
         BEGIN
             RAISE EXCEPTION 'injected set_ready failure';
         END;
         $$ LANGUAGE plpgsql",
    )
    .execute(&pool)
    .await
    .unwrap();
    sqlx::query(
        "CREATE TRIGGER fail_media_ready BEFORE UPDATE ON media_assets
         FOR EACH ROW WHEN (NEW.status = 'ready')
         EXECUTE FUNCTION fail_media_ready()",
    )
    .execute(&pool)
    .await
    .unwrap();

    let original = png_with_trailing(32, 32);
    let total = original.len() as u64;
    let session = env
        .service
        .start_session(&env.scope, "photo.png", total)
        .await
        .unwrap();
    env.service
        .append(
            &env.scope,
            session.id,
            0,
            total - 1,
            total,
            whole(&original),
        )
        .await
        .unwrap();
    let uploaded = env.dir.path().join(&session.storage_key);
    let err = env
        .service
        .complete(&env.scope, session.id)
        .await
        .unwrap_err();
    assert!(matches!(err, MediaServiceError::Data(_)), "{err:?}");
    let row = only_asset(&env).await;
    assert_eq!(row.status, MediaStatus::Uploading);
    assert_eq!(row.storage_key, session.storage_key);
    assert_eq!(std::fs::read(&uploaded).unwrap(), original);
    let leftover = files_under(env.dir.path());
    assert!(leftover.contains(&uploaded), "{leftover:?}");
    let cleaned: Vec<&std::path::PathBuf> = leftover
        .iter()
        .filter(|path| *path != &uploaded && !path.to_string_lossy().ends_with(".thumb.jpg"))
        .collect();
    assert_eq!(cleaned.len(), 1, "{leftover:?}");
    let thumb = std::path::PathBuf::from(format!("{}.thumb.jpg", cleaned[0].to_string_lossy()));
    assert!(
        thumb.exists(),
        "cleaned thumbnail stays for media_gc: {leftover:?}"
    );
    assert_eq!(leftover.len(), 3, "{leftover:?}");

    sqlx::query("DROP TRIGGER fail_media_ready ON media_assets")
        .execute(&pool)
        .await
        .unwrap();
    let done = env.service.complete(&env.scope, session.id).await.unwrap();
    assert_eq!(done.status, MediaStatus::Ready);
    assert_ne!(done.storage_key, session.storage_key);
    assert!(!uploaded.exists());
}

#[sqlx::test(migrations = "../data/migrations")]
async fn without_ffmpeg_images_still_upload(pool: PgPool) {
    let env = env_with(pool, |s| {
        s.ffmpeg_path = "no-such-ffmpeg-for-tests".into();
    })
    .await;
    let movie = std::fs::read(fixture("portrait.mov")).unwrap();
    let err = env
        .service
        .upload(
            &env.scope,
            "portrait.mov",
            movie.len() as u64,
            whole(&movie),
        )
        .await
        .unwrap_err();
    assert!(
        matches!(err, MediaServiceError::VideoUploadsUnavailable),
        "{err:?}"
    );
    assert_eq!(only_asset(&env).await.status, MediaStatus::Failed);
    assert_eq!(files_under(env.dir.path()), [] as [std::path::PathBuf; 0]);

    let image = jpeg_with_orientation(8, 8, 1);
    let media = env
        .service
        .upload(&env.scope, "a.jpg", image.len() as u64, whole(&image))
        .await
        .unwrap();
    assert_eq!(media.status, MediaStatus::Ready);
}

#[cfg(windows)]
fn slow_ffmpeg(dir: &Path) -> std::path::PathBuf {
    let path = dir.join("slow-ffmpeg.cmd");
    std::fs::write(
        &path,
        "@echo off\r\nping -n 2 127.0.0.1 >nul\r\nffmpeg %*\r\n",
    )
    .unwrap();
    path
}

#[cfg(not(windows))]
fn slow_ffmpeg(dir: &Path) -> std::path::PathBuf {
    use std::os::unix::fs::PermissionsExt;
    let path = dir.join("slow-ffmpeg.sh");
    std::fs::write(&path, "#!/bin/sh\nsleep 1\nexec ffmpeg \"$@\"\n").unwrap();
    std::fs::set_permissions(&path, std::fs::Permissions::from_mode(0o755)).unwrap();
    path
}

#[sqlx::test(migrations = "../data/migrations")]
async fn late_clean_counts_against_complete_timeout(pool: PgPool) {
    let dir = tempfile::tempdir().unwrap();
    let wrapper = slow_ffmpeg(dir.path());
    let env = env_with_probe(
        pool,
        SlowProbe(Some(std::time::Duration::from_millis(1_000))),
        |s| {
            s.complete_timeout = std::time::Duration::from_millis(1_500);
            s.ffmpeg_path = wrapper;
        },
    )
    .await;
    let movie = std::fs::read(fixture("landscape.mp4")).unwrap();
    let err = env
        .service
        .upload(&env.scope, "clip.mp4", movie.len() as u64, whole(&movie))
        .await
        .unwrap_err();
    assert!(
        matches!(err, MediaServiceError::UnsupportedMediaType),
        "{err:?}"
    );
    assert_eq!(only_asset(&env).await.status, MediaStatus::Failed);
    assert_eq!(files_under(env.dir.path()), [] as [std::path::PathBuf; 0]);
}
