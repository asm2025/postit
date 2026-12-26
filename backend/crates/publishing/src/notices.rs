//! The delivery notices: payloads built from the delivery's IDs and its account's labels, and
//! recorded for the workspace in the caller's transaction.

use chrono::{DateTime, Utc};
use postit_core::{
    AccountId, AccountLabel, DeliveryId, DeliveryNotice, DeliveryState, JobNotice, Notice,
    NotificationKind, ParkGrace, ParkReason, PostId, PublishJobId, UserId, resumes_at,
};
use postit_data::accounts::AccountRepo;
use postit_data::publishing::{ClaimedDelivery, JobRepo};
use postit_data::{DataError, OwnerScope};
use postit_notify::{Notifier, NotifyError, NotifyEvent, Recipients};
use sqlx::PgConnection;

/// A delivery's stored state, parked reason, reset, and job scheduled time.
type ParkTiming = (String, Option<String>, Option<DateTime<Utc>>, DateTime<Utc>);

/// The delivery a notice is about.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct NoticeSubject {
    /// The delivery.
    pub delivery: DeliveryId,
    /// Its job.
    pub job: PublishJobId,
    /// Its post.
    pub post: PostId,
    /// Whose workspace it runs in.
    pub owner: UserId,
    /// The target account.
    pub account: AccountId,
}

impl From<&ClaimedDelivery> for NoticeSubject {
    fn from(claimed: &ClaimedDelivery) -> Self {
        Self {
            delivery: claimed.id,
            job: claimed.job_id,
            post: claimed.post_id,
            owner: claimed.owner_id,
            account: claimed.account_id,
        }
    }
}

/// The payload of a delivery notice, with the account's display name and platform read from
/// `connected_accounts` now, so the notice still reads correctly after the account is gone.
/// `park_reason` is unset; parked and stale notices set it. `resumes_at` is set when the
/// delivery is parked and will resume by itself at `now`.
///
/// # Errors
///
/// [`DataError::NotFound`] when the account is gone, [`DataError::Sql`] on a database failure.
pub async fn delivery_notice(
    conn: &mut PgConnection,
    subject: impl Into<NoticeSubject>,
    grace: ParkGrace,
    now: DateTime<Utc>,
) -> Result<DeliveryNotice, DataError> {
    let subject = subject.into();
    let account = AccountRepo::get(conn, &OwnerScope::own(subject.owner), subject.account).await?;
    let timing: Option<ParkTiming> = sqlx::query_as(
        r"SELECT d.state, d.parked_reason, d.parked_until, j.scheduled_at
          FROM deliveries d
          JOIN publish_jobs j ON j.id = d.job_id
          WHERE d.id = $1",
    )
    .bind(subject.delivery.as_uuid())
    .fetch_optional(&mut *conn)
    .await?;
    let resumes_at = match timing {
        Some((state, parked_reason, parked_until, scheduled_at)) => {
            let state = DeliveryState::from_parts(&state, parked_reason.as_deref())
                .map_err(|e| DataError::Sql(sqlx::Error::Decode(Box::new(e))))?;
            match state {
                DeliveryState::Parked(reason) => {
                    resumes_at(reason, parked_until, scheduled_at, now, grace)
                }
                _ => None,
            }
        }
        None => None,
    };
    Ok(DeliveryNotice {
        delivery_id: subject.delivery,
        job_id: subject.job,
        post_id: subject.post,
        account: AccountLabel {
            account_id: subject.account,
            account_name: account.display_name,
            platform: account.platform,
        },
        park_reason: None,
        resumes_at,
    })
}

/// Records the notice `kind` builds for `subject` in `conn`, the caller's transaction, for the
/// owner and the job's creator when a live grant still reaches the account. The caller skips
/// this for dry runs.
#[allow(
    clippy::too_many_arguments,
    reason = "the notice and where it stands in time"
)]
pub(crate) async fn record(
    notifier: &Notifier,
    conn: &mut PgConnection,
    subject: NoticeSubject,
    park_reason: Option<ParkReason>,
    grace: ParkGrace,
    now: DateTime<Utc>,
    kind: fn(DeliveryNotice) -> Notice,
) -> Result<(), NotifyError> {
    let mut notice = delivery_notice(&mut *conn, subject, grace, now).await?;
    notice.park_reason = park_reason;
    let actor = JobRepo::created_by(&mut *conn, subject.job).await?;
    notifier
        .record(
            conn,
            NotifyEvent {
                recipients: Recipients::Workspace {
                    owner: subject.owner,
                    actor,
                },
                notice: kind(notice),
            },
        )
        .await?;
    Ok(())
}

/// The constructor of the delivery notice `kind`, for the kinds the worker records; `None` for
/// any other kind.
pub(crate) fn delivery_kind(kind: NotificationKind) -> Option<fn(DeliveryNotice) -> Notice> {
    Some(match kind {
        NotificationKind::DeliveryPublished => Notice::DeliveryPublished,
        NotificationKind::DeliveryFailed => Notice::DeliveryFailed,
        NotificationKind::DeliveryDeadLettered => Notice::DeliveryDeadLettered,
        NotificationKind::DeliveryOutcomeUnknown => Notice::DeliveryOutcomeUnknown,
        NotificationKind::DeliveryParked => Notice::DeliveryParked,
        NotificationKind::SmallerCopyQuestion => Notice::SmallerCopyQuestion,
        _ => return None,
    })
}

/// Records `job_partial` for `job` (of `post`, in `owner`'s workspace) in `conn`, with how many
/// of its deliveries went out and how many did not, for the owner and the job's creator.
pub(crate) async fn record_job_partial(
    notifier: &Notifier,
    conn: &mut PgConnection,
    job: PublishJobId,
    post: PostId,
    owner: UserId,
) -> Result<(), NotifyError> {
    let counts = JobRepo::delivery_counts(&mut *conn, job).await?;
    let actor = JobRepo::created_by(&mut *conn, job).await?;
    notifier
        .record(
            conn,
            NotifyEvent {
                recipients: Recipients::Workspace { owner, actor },
                notice: Notice::JobPartial(JobNotice {
                    job_id: job,
                    post_id: post,
                    published: counts.published,
                    failed: counts.failed,
                }),
            },
        )
        .await?;
    Ok(())
}
