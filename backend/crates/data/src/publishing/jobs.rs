//! Publish jobs: creation with a frozen snapshot, and reads.
//!
//! A job is created while its post is locked ([`LockedPost`]), so no edit commits between the
//! lock and the snapshot, and the snapshot is never written again.

use chrono::{DateTime, Utc};
use emixdb::dto::{Pagination, ResultSet};
use postit_core::{
    AccountId, CampaignId, DeliveryId, DeliveryState, JobStatus, MediaAssetId, PostId,
    PublishJobId, PublishSnapshot, RecurrenceId, UserId,
};
use sha2::{Digest, Sha256};
use sqlx::{Connection, PgConnection};
use uuid::Uuid;

use super::Dispatch;
use super::deliveries::{
    CancelOutcome, Delivery, DeliveryRepo, JobStatusChange, cancel_loaded, lock_job_deliveries,
    touch_job,
};
use crate::constraint::translate;
use crate::error::DataError;
use crate::paging;
use crate::posts::{LockedPost, Post, lock_row};
use crate::text::{corrupt, text_enum};
use crate::{Capability, OwnerScope};

text_enum! {
    /// What a delivery does on its platform.
    Operation {
        /// Publishes a post.
        Publish => "publish",
        /// Publishes a comment on someone's post.
        Comment => "comment",
        /// Sends to each contact of an audience.
        Direct => "direct",
    }
}

/// The idempotency key of the delivery of `job` to `account`: SHA-256 of the job's 16 UUID
/// bytes followed by the account's 16. Platforms that accept a client key receive it, and the
/// unique column keeps a job from holding two deliveries for one account.
#[must_use]
pub fn delivery_idempotency_key(job: PublishJobId, account: AccountId) -> [u8; 32] {
    let mut hasher = Sha256::new();
    hasher.update(job.as_uuid().as_bytes());
    hasher.update(account.as_uuid().as_bytes());
    let mut key = [0_u8; 32];
    key.copy_from_slice(&hasher.finalize());
    key
}

/// One delivery of a new job.
#[derive(Debug, Clone)]
pub struct NewDelivery {
    /// The delivery's ID.
    pub id: DeliveryId,
    /// The account it goes to.
    pub account: AccountId,
    /// What it does there.
    pub operation: Operation,
    /// When it becomes due, when not at the job's time: a natively scheduled upload goes to
    /// the platform at once and waits there. `None` is the job's time.
    pub due_at: Option<DateTime<Utc>>,
    /// Photos the owner agreed to send as a smaller copy on this delivery.
    pub smaller_copies_agreed: Vec<MediaAssetId>,
}

/// A job to create.
#[derive(Debug, Clone)]
pub struct NewJob {
    /// The job's ID.
    pub id: PublishJobId,
    /// What every target publishes, frozen now.
    pub snapshot: PublishSnapshot,
    /// One delivery per target account.
    pub targets: Vec<NewDelivery>,
    /// When the deliveries become due.
    pub scheduled_at: DateTime<Utc>,
    /// Whether the platforms hold the post until its time.
    pub native_schedule: bool,
    /// Whether the job only simulates.
    pub dry_run: bool,
    /// The recurrence that made the job.
    pub recurrence_id: Option<RecurrenceId>,
}

/// A created job and the deliveries to enqueue.
#[derive(Debug, Clone)]
pub struct CreatedJob {
    /// The job.
    pub job: PublishJobId,
    /// One dispatch per delivery.
    pub deliveries: Vec<Dispatch>,
}

/// A publish job.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct PublishJob {
    /// The job.
    pub id: PublishJobId,
    /// The post it publishes.
    pub post_id: PostId,
    /// The post revision it froze.
    pub post_version: i64,
    /// The recurrence that made it.
    pub recurrence_id: Option<RecurrenceId>,
    /// When its deliveries become due.
    pub scheduled_at: DateTime<Utc>,
    /// Whether the platforms hold the post until its time.
    pub native_schedule: bool,
    /// Whether it only simulates.
    pub dry_run: bool,
    /// Where it is, derived from its deliveries.
    pub status: JobStatus,
    /// Bumped on every delivery change.
    pub version: i64,
    /// When it was canceled.
    pub canceled_at: Option<DateTime<Utc>>,
    /// When it was created.
    pub created_at: DateTime<Utc>,
    /// Who created it.
    pub created_by: Option<UserId>,
}

struct JobRow {
    id: Uuid,
    post_id: Uuid,
    post_version: i32,
    recurrence_id: Option<Uuid>,
    scheduled_at: DateTime<Utc>,
    native_schedule: bool,
    dry_run: bool,
    status: String,
    version: i32,
    canceled_at: Option<DateTime<Utc>>,
    created_at: DateTime<Utc>,
    created_by: Option<Uuid>,
}

impl TryFrom<JobRow> for PublishJob {
    type Error = DataError;

    fn try_from(row: JobRow) -> Result<Self, DataError> {
        Ok(Self {
            id: PublishJobId::from_uuid(row.id),
            post_id: PostId::from_uuid(row.post_id),
            post_version: i64::from(row.post_version),
            recurrence_id: row.recurrence_id.map(RecurrenceId::from_uuid),
            scheduled_at: row.scheduled_at,
            native_schedule: row.native_schedule,
            dry_run: row.dry_run,
            status: row.status.parse().map_err(corrupt)?,
            version: i64::from(row.version),
            canceled_at: row.canceled_at,
            created_at: row.created_at,
            created_by: row.created_by.map(UserId::from_uuid),
        })
    }
}

/// A publish job with what a list row shows of its post.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct JobSummary {
    /// The job.
    pub job: PublishJob,
    /// The first line of the post's current text (not the text the job froze).
    pub text_head: String,
    /// The post's campaign.
    pub campaign_id: Option<CampaignId>,
    /// The accounts the job goes to that the caller's limit reaches, in ID order.
    pub account_ids: Vec<AccountId>,
}

struct SummaryRow {
    id: Uuid,
    post_id: Uuid,
    post_version: i32,
    recurrence_id: Option<Uuid>,
    scheduled_at: DateTime<Utc>,
    native_schedule: bool,
    dry_run: bool,
    status: String,
    version: i32,
    canceled_at: Option<DateTime<Utc>>,
    created_at: DateTime<Utc>,
    created_by: Option<Uuid>,
    text_head: String,
    campaign_id: Option<Uuid>,
    account_ids: Vec<Uuid>,
}

impl TryFrom<SummaryRow> for JobSummary {
    type Error = DataError;

    fn try_from(row: SummaryRow) -> Result<Self, DataError> {
        let job = PublishJob::try_from(JobRow {
            id: row.id,
            post_id: row.post_id,
            post_version: row.post_version,
            recurrence_id: row.recurrence_id,
            scheduled_at: row.scheduled_at,
            native_schedule: row.native_schedule,
            dry_run: row.dry_run,
            status: row.status,
            version: row.version,
            canceled_at: row.canceled_at,
            created_at: row.created_at,
            created_by: row.created_by,
        })?;
        Ok(Self {
            job,
            text_head: row.text_head,
            campaign_id: row.campaign_id.map(CampaignId::from_uuid),
            account_ids: row
                .account_ids
                .into_iter()
                .map(AccountId::from_uuid)
                .collect(),
        })
    }
}

/// One scheduled live job as the calendar shows it.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct CalendarJob {
    /// The job.
    pub job_id: PublishJobId,
    /// The post it publishes.
    pub post_id: PostId,
    /// When it is due.
    pub scheduled_at: DateTime<Utc>,
    /// Where it is.
    pub status: JobStatus,
    /// The post's campaign.
    pub campaign_id: Option<CampaignId>,
    /// The campaign's display color.
    pub campaign_color: Option<String>,
    /// The first line of the post's text.
    pub text_head: String,
    /// The accounts it goes to that the caller's limit reaches.
    pub account_ids: Vec<AccountId>,
    /// The job's version, for its `If-Match` tag.
    pub version: i64,
}

/// Whether a job is still going to run.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum JobPhase {
    /// `scheduled` or `publishing`: listed soonest first.
    Open,
    /// Every other status: listed newest first.
    Finished,
}

impl JobPhase {
    const fn as_str(self) -> &'static str {
        match self {
            Self::Open => "open",
            Self::Finished => "finished",
        }
    }
}

/// Narrows [`JobRepo::list`].
#[derive(Debug, Clone, Copy, Default)]
pub struct JobFilter {
    /// Only open or only finished jobs.
    pub phase: Option<JobPhase>,
    /// Only this post's jobs.
    pub post_id: Option<PostId>,
    /// Only jobs in this status.
    pub status: Option<JobStatus>,
    /// Only jobs of posts in this campaign.
    pub campaign_id: Option<CampaignId>,
    /// Only dry runs (`true`) or only live jobs (`false`).
    pub dry_run: Option<bool>,
    /// Only jobs scheduled at or after this time.
    pub from: Option<DateTime<Utc>>,
    /// Only jobs scheduled before this time.
    pub to: Option<DateTime<Utc>>,
}

/// What [`JobRepo::reschedule_pending`] moved.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Rescheduled {
    /// The deliveries to enqueue again, at their new time and generation.
    pub dispatches: Vec<Dispatch>,
    /// Natively scheduled uploads the caller moves through their agents.
    pub needs_agent: Vec<DeliveryId>,
}

/// Publish jobs.
pub struct JobRepo;

impl JobRepo {
    /// Creates a job for the locked post, with one `pending` delivery per target, due at
    /// `scheduled_at`. The job starts `publishing` when it is already due, else `scheduled`,
    /// and a live job puts the same status on the post (through [`DeliveryRepo::refresh_job_status`]). The post version is not bumped.
    ///
    /// A live job needs [`Capability::Publish`] and a dry run [`Capability::Edit`]. Every
    /// target must be in the scope's account limit.
    ///
    /// # Errors
    ///
    /// [`DataError::AccountNotInScope`] for a target outside the limit,
    /// [`DataError::JobActive`] when a concurrent job took the post's live slot, and
    /// [`DataError::Conflict`] when the snapshot is of another post or two targets share an
    /// account.
    pub async fn create(
        conn: &mut PgConnection,
        scope: &OwnerScope,
        locked: &LockedPost,
        new: NewJob,
    ) -> Result<CreatedJob, DataError> {
        scope.require(if new.dry_run {
            Capability::Edit
        } else {
            Capability::Publish
        })?;
        if new
            .targets
            .iter()
            .any(|target| !scope.allows_account(target.account))
        {
            return Err(DataError::AccountNotInScope);
        }
        insert(conn, scope.owner, Some(scope.actor), locked.post(), new).await
    }

    /// Creates the job for a recurrence's occurrence, as a system write. It locks the post
    /// itself, so the tick needs no scope, and acts as the recurrence's `confirmed_by`.
    ///
    /// # Errors
    ///
    /// [`DataError::PostLocked`] when a live job of the post is still scheduled or running; the
    /// tick records a skip. [`DataError::NotFound`] when the owner has no such post.
    pub async fn create_for_occurrence(
        conn: &mut PgConnection,
        owner: UserId,
        post_id: PostId,
        new: NewJob,
    ) -> Result<CreatedJob, DataError> {
        let mut tx = conn.begin().await?;
        let post = lock_row(&mut tx, owner, post_id, None).await?;
        let actor = match new.recurrence_id {
            Some(recurrence) => sqlx::query_scalar!(
                "UPDATE recurrences SET occurrences_created = occurrences_created + 1
                     WHERE id = $1 AND owner_id = $2
                     RETURNING confirmed_by",
                recurrence.as_uuid(),
                owner.as_uuid(),
            )
            .fetch_optional(&mut *tx)
            .await?
            .ok_or(DataError::NotFound)?
            .map(UserId::from_uuid),
            None => None,
        };
        let created = insert(&mut tx, owner, actor, &post, new).await?;
        tx.commit().await?;
        Ok(created)
    }

    /// One job the scope can see: a delegate limited to some accounts sees a job only when one
    /// of its deliveries is in the limit.
    ///
    /// # Errors
    ///
    /// [`DataError::NotFound`] when the owner has no such job in view.
    pub async fn get(
        conn: &mut PgConnection,
        scope: &OwnerScope,
        id: PublishJobId,
    ) -> Result<PublishJob, DataError> {
        scope.require(Capability::View)?;
        let filter = scope.account_filter();
        sqlx::query_as!(
            JobRow,
            "SELECT j.id, j.post_id, j.post_version, j.recurrence_id, j.scheduled_at,
                    j.native_schedule, j.dry_run, j.status, j.version, j.canceled_at,
                    j.created_at, j.created_by
             FROM publish_jobs j
             WHERE j.owner_id = $1 AND j.id = $2
               AND ($3::uuid[] IS NULL OR EXISTS (
                   SELECT 1 FROM deliveries d
                   WHERE d.job_id = j.id AND d.account_id = ANY($3)))",
            scope.owner.as_uuid(),
            id.as_uuid(),
            filter.as_deref(),
        )
        .fetch_optional(&mut *conn)
        .await?
        .ok_or(DataError::NotFound)?
        .try_into()
    }

    /// The live jobs due in `[from, to)`, soonest first, with the accounts the scope's limit
    /// reaches. Dry runs are left out, and so are jobs with no delivery inside the limit.
    ///
    /// # Errors
    ///
    /// [`DataError::Sql`] on a database failure.
    pub async fn calendar(
        conn: &mut PgConnection,
        scope: &OwnerScope,
        from: DateTime<Utc>,
        to: DateTime<Utc>,
    ) -> Result<Vec<CalendarJob>, DataError> {
        scope.require(Capability::View)?;
        let accounts = scope.account_filter();
        let rows = sqlx::query!(
            r#"SELECT j.id, j.post_id, j.scheduled_at, j.status, j.version, p.campaign_id,
                      c.color AS "color?",
                      split_part(p.text, E'
', 1) AS "text_head!",
                      ARRAY(SELECT d.account_id FROM deliveries d
                            WHERE d.job_id = j.id
                              AND ($4::uuid[] IS NULL OR d.account_id = ANY($4))
                            ORDER BY d.account_id) AS "account_ids!"
               FROM publish_jobs j
               JOIN posts p ON p.owner_id = j.owner_id AND p.id = j.post_id
               LEFT JOIN campaigns c ON c.owner_id = p.owner_id AND c.id = p.campaign_id
               WHERE j.owner_id = $1 AND NOT j.dry_run
                 AND j.scheduled_at >= $2 AND j.scheduled_at < $3
                 AND EXISTS (SELECT 1 FROM deliveries d
                             WHERE d.job_id = j.id
                               AND ($4::uuid[] IS NULL OR d.account_id = ANY($4)))
               ORDER BY j.scheduled_at, j.id"#,
            scope.owner.as_uuid(),
            from,
            to,
            accounts.as_deref(),
        )
        .fetch_all(&mut *conn)
        .await?;
        rows.into_iter()
            .map(|row| {
                Ok(CalendarJob {
                    job_id: PublishJobId::from_uuid(row.id),
                    post_id: PostId::from_uuid(row.post_id),
                    scheduled_at: row.scheduled_at,
                    status: row.status.parse().map_err(corrupt)?,
                    campaign_id: row.campaign_id.map(CampaignId::from_uuid),
                    campaign_color: row.color,
                    text_head: row.text_head,
                    account_ids: row
                        .account_ids
                        .into_iter()
                        .map(AccountId::from_uuid)
                        .collect(),
                    version: i64::from(row.version),
                })
            })
            .collect()
    }

    /// The jobs the scope can see, newest first (soonest first for [`JobPhase::Open`]).
    ///
    /// # Errors
    ///
    /// [`DataError::Sql`] on a database failure.
    pub async fn list(
        conn: &mut PgConnection,
        scope: &OwnerScope,
        pagination: Pagination,
        filter: JobFilter,
    ) -> Result<ResultSet<JobSummary>, DataError> {
        scope.require(Capability::View)?;
        let (limit, offset) = paging::bounds(pagination);
        let accounts = scope.account_filter();
        let post = filter.post_id.map(|id| id.as_uuid());
        let status = filter.status.map(|status| status.as_str());
        let campaign = filter.campaign_id.map(|id| id.as_uuid());
        let phase = filter.phase.map(JobPhase::as_str);
        let rows = sqlx::query_as!(
            SummaryRow,
            r#"SELECT j.id, j.post_id, j.post_version, j.recurrence_id, j.scheduled_at,
                      j.native_schedule, j.dry_run, j.status, j.version, j.canceled_at,
                      j.created_at, j.created_by,
                      split_part(p.text, E'
', 1) AS "text_head!",
                      p.campaign_id,
                      ARRAY(SELECT d.account_id FROM deliveries d
                            WHERE d.job_id = j.id
                              AND ($4::uuid[] IS NULL OR d.account_id = ANY($4))
                            ORDER BY d.account_id) AS "account_ids!"
               FROM publish_jobs j
               JOIN posts p ON p.owner_id = j.owner_id AND p.id = j.post_id
               WHERE j.owner_id = $1
                 AND ($2::uuid IS NULL OR j.post_id = $2)
                 AND ($3::text IS NULL OR j.status = $3)
                 AND ($4::uuid[] IS NULL OR EXISTS (
                     SELECT 1 FROM deliveries d
                     WHERE d.job_id = j.id AND d.account_id = ANY($4)))
                 AND ($7::uuid IS NULL OR p.campaign_id = $7)
                 AND ($8::bool IS NULL OR j.dry_run = $8)
                 AND ($9::timestamptz IS NULL OR j.scheduled_at >= $9)
                 AND ($10::timestamptz IS NULL OR j.scheduled_at < $10)
                 AND ($11::text IS NULL
                      OR ($11 = 'open') = (j.status IN ('scheduled', 'publishing')))
               ORDER BY CASE WHEN $11::text = 'open' THEN j.scheduled_at END ASC,
                        CASE WHEN $11::text = 'open' THEN j.id END ASC,
                        j.created_at DESC, j.id DESC
               LIMIT $5 OFFSET $6"#,
            scope.owner.as_uuid(),
            post,
            status,
            accounts.as_deref(),
            limit,
            offset,
            campaign,
            filter.dry_run,
            filter.from,
            filter.to,
            phase,
        )
        .fetch_all(&mut *conn)
        .await?;
        let total = sqlx::query_scalar!(
            "SELECT COUNT(*) FROM publish_jobs j
             JOIN posts p ON p.owner_id = j.owner_id AND p.id = j.post_id
             WHERE j.owner_id = $1
               AND ($2::uuid IS NULL OR j.post_id = $2)
               AND ($3::text IS NULL OR j.status = $3)
               AND ($4::uuid[] IS NULL OR EXISTS (
                   SELECT 1 FROM deliveries d
                   WHERE d.job_id = j.id AND d.account_id = ANY($4)))
               AND ($5::uuid IS NULL OR p.campaign_id = $5)
               AND ($6::bool IS NULL OR j.dry_run = $6)
               AND ($7::timestamptz IS NULL OR j.scheduled_at >= $7)
               AND ($8::timestamptz IS NULL OR j.scheduled_at < $8)
               AND ($9::text IS NULL
                    OR ($9 = 'open') = (j.status IN ('scheduled', 'publishing')))",
            scope.owner.as_uuid(),
            post,
            status,
            accounts.as_deref(),
            campaign,
            filter.dry_run,
            filter.from,
            filter.to,
            phase,
        )
        .fetch_one(&mut *conn)
        .await?;
        Ok(ResultSet {
            data: rows
                .into_iter()
                .map(JobSummary::try_from)
                .collect::<Result<_, _>>()?,
            total: paging::total(total),
            pagination: Some(pagination),
        })
    }

    /// One job as [`JobRepo::list`] shows it.
    ///
    /// # Errors
    ///
    /// [`DataError::NotFound`] when the owner has no such job in view, or none of its
    /// deliveries is inside the scope's account limit.
    pub async fn summary(
        conn: &mut PgConnection,
        scope: &OwnerScope,
        id: PublishJobId,
    ) -> Result<JobSummary, DataError> {
        scope.require(Capability::View)?;
        let accounts = scope.account_filter();
        sqlx::query_as!(
            SummaryRow,
            r#"SELECT j.id, j.post_id, j.post_version, j.recurrence_id, j.scheduled_at,
                      j.native_schedule, j.dry_run, j.status, j.version, j.canceled_at,
                      j.created_at, j.created_by,
                      split_part(p.text, E'
', 1) AS "text_head!",
                      p.campaign_id,
                      ARRAY(SELECT d.account_id FROM deliveries d
                            WHERE d.job_id = j.id
                              AND ($3::uuid[] IS NULL OR d.account_id = ANY($3))
                            ORDER BY d.account_id) AS "account_ids!"
               FROM publish_jobs j
               JOIN posts p ON p.owner_id = j.owner_id AND p.id = j.post_id
               WHERE j.owner_id = $1 AND j.id = $2
                 AND ($3::uuid[] IS NULL OR EXISTS (
                     SELECT 1 FROM deliveries d
                     WHERE d.job_id = j.id AND d.account_id = ANY($3)))"#,
            scope.owner.as_uuid(),
            id.as_uuid(),
            accounts.as_deref(),
        )
        .fetch_optional(&mut *conn)
        .await?
        .ok_or(DataError::NotFound)?
        .try_into()
    }

    /// Cancels a job: `pending`, `claimed`, and `parked` deliveries become `canceled`, an
    /// `in_flight` one records the request, and the job stops accepting claims. The job stays
    /// open until the in-flight delivery finishes. Returns what happened to each delivery that
    /// had not ended.
    ///
    /// The whole job is canceled or none of it: every delivery that has not ended must be in
    /// the scope's account limit.
    ///
    /// # Errors
    ///
    /// [`DataError::NotFound`] when the job is missing or none of its deliveries are in the
    /// limit, and [`DataError::AccountNotInScope`] when only some of them are.
    pub async fn cancel(
        conn: &mut PgConnection,
        scope: &OwnerScope,
        id: PublishJobId,
        now: DateTime<Utc>,
    ) -> Result<Vec<(DeliveryId, CancelOutcome)>, DataError> {
        Self::cancel_with_status(conn, scope, id, now)
            .await
            .map(|(outcomes, _)| outcomes)
    }

    /// [`Self::cancel`], also returning the job's status before the cancel and after it, so
    /// the caller can tell whether the cancel made the job `partial`.
    ///
    /// # Errors
    ///
    /// As [`Self::cancel`].
    pub async fn cancel_with_status(
        conn: &mut PgConnection,
        scope: &OwnerScope,
        id: PublishJobId,
        now: DateTime<Utc>,
    ) -> Result<(Vec<(DeliveryId, CancelOutcome)>, JobStatusChange), DataError> {
        scope.require(Capability::Publish)?;
        let deliveries = lock_visible_job(conn, scope, id).await?;
        sqlx::query!(
            "UPDATE publish_jobs
             SET canceled_at = COALESCE(canceled_at, $2), updated_at = $2, updated_by = $3
             WHERE id = $1",
            id.as_uuid(),
            now,
            scope.actor.as_uuid(),
        )
        .execute(&mut *conn)
        .await?;
        let mut outcomes = Vec::new();
        let mut before = None;
        for delivery in deliveries.iter().filter(|d| !d.state.is_terminal()) {
            let (outcome, change) = cancel_loaded(conn, delivery, Some(scope.actor), now).await?;
            if let Some(change) = change {
                before.get_or_insert(change.before);
            }
            outcomes.push((delivery.id, outcome));
        }
        let last = touch_job(conn, id, now).await?;
        Ok((
            outcomes,
            JobStatusChange {
                before: before.unwrap_or(last.before),
                after: last.after,
            },
        ))
    }

    /// Moves a job that has not started to `at`: every `pending` delivery gets the new time
    /// and the next generation. Natively scheduled uploads (`processing` with a publish time)
    /// are listed for the caller to move through their agents. Refuses, changing nothing, when
    /// any other delivery has not ended.
    ///
    /// # Errors
    ///
    /// [`DataError::NotFound`] when the job is missing or none of its deliveries are in the
    /// limit, [`DataError::AccountNotInScope`] when only some are, and
    /// [`DataError::Conflict`] (`not_reschedulable`) when a delivery is already running.
    pub async fn reschedule_pending(
        conn: &mut PgConnection,
        scope: &OwnerScope,
        id: PublishJobId,
        at: DateTime<Utc>,
        now: DateTime<Utc>,
    ) -> Result<Rescheduled, DataError> {
        Self::reschedule_pending_with(conn, scope, id, at, now, &[]).await
    }

    /// [`Self::reschedule_pending`] for a natively scheduled job: a `pending` delivery to one
    /// of `upload_now` (the targets whose agents hold the post until its time) becomes due at
    /// `now` instead of `at`, so it uploads ahead of the new time as it did at creation.
    ///
    /// # Errors
    ///
    /// As [`Self::reschedule_pending`].
    pub async fn reschedule_pending_with(
        conn: &mut PgConnection,
        scope: &OwnerScope,
        id: PublishJobId,
        at: DateTime<Utc>,
        now: DateTime<Utc>,
        upload_now: &[AccountId],
    ) -> Result<Rescheduled, DataError> {
        scope.require(Capability::Publish)?;
        let deliveries = lock_visible_job(conn, scope, id).await?;
        let canceled = sqlx::query_scalar!(
            r#"SELECT canceled_at IS NOT NULL AS "canceled!" FROM publish_jobs WHERE id = $1"#,
            id.as_uuid(),
        )
        .fetch_one(&mut *conn)
        .await?;
        if canceled {
            return Err(DataError::Conflict("job_canceled".to_string()));
        }
        let open = || deliveries.iter().filter(|d| !d.state.is_terminal());
        let movable = |d: &Delivery| {
            d.state == DeliveryState::Pending
                || (d.state == DeliveryState::Processing && d.remote_publish_at.is_some())
        };
        if !open().all(movable) {
            return Err(DataError::Conflict("not_reschedulable".to_string()));
        }
        let pending: Vec<Uuid> = open()
            .filter(|d| d.state == DeliveryState::Pending)
            .map(|d| d.id.as_uuid())
            .collect();
        let uploads: Vec<Uuid> = upload_now.iter().map(AccountId::as_uuid).collect();
        let rows = sqlx::query!(
            r#"UPDATE deliveries
               SET next_attempt_at = CASE WHEN account_id = ANY($5) THEN $3::timestamptz
                                          ELSE $2::timestamptz END,
                   dispatch_gen = dispatch_gen + 1, updated_at = $3, updated_by = $4
               WHERE id = ANY($1) AND state = 'pending'
               RETURNING id, dispatch_gen, next_attempt_at AS "next_attempt_at!""#,
            &pending,
            at,
            now,
            scope.actor.as_uuid(),
            &uploads,
        )
        .fetch_all(&mut *conn)
        .await?;
        sqlx::query!(
            "UPDATE publish_jobs SET scheduled_at = $2, updated_at = $3, updated_by = $4
             WHERE id = $1",
            id.as_uuid(),
            at,
            now,
            scope.actor.as_uuid(),
        )
        .execute(&mut *conn)
        .await?;
        touch_job(conn, id, now).await?;
        Ok(Rescheduled {
            dispatches: rows
                .into_iter()
                .map(|row| Dispatch {
                    delivery: DeliveryId::from_uuid(row.id),
                    dispatch_gen: row.dispatch_gen,
                    run_at: row.next_attempt_at,
                })
                .collect(),
            needs_agent: open()
                .filter(|d| d.state == DeliveryState::Processing)
                .map(|d| d.id)
                .collect(),
        })
    }

    /// Puts `scheduled_at` back after a reschedule that moved nothing, only while the job is
    /// still at `version`, the one that reschedule wrote. `false`, changing nothing, when
    /// another write landed since. Bumps the version like every job write.
    ///
    /// # Errors
    ///
    /// [`DataError::NotFound`] when the job is missing or none of its deliveries are in the
    /// limit, and [`DataError::AccountNotInScope`] when only some are.
    pub async fn restore_schedule(
        conn: &mut PgConnection,
        scope: &OwnerScope,
        id: PublishJobId,
        version: i64,
        scheduled_at: DateTime<Utc>,
        now: DateTime<Utc>,
    ) -> Result<bool, DataError> {
        scope.require(Capability::Publish)?;
        lock_visible_job(conn, scope, id).await?;
        let restored = sqlx::query!(
            "UPDATE publish_jobs SET scheduled_at = $3, updated_at = $4, updated_by = $5
             WHERE id = $1 AND version::bigint = $2",
            id.as_uuid(),
            version,
            scheduled_at,
            now,
            scope.actor.as_uuid(),
        )
        .execute(&mut *conn)
        .await?
        .rows_affected()
            == 1;
        if restored {
            touch_job(conn, id, now).await?;
        }
        Ok(restored)
    }

    /// The content the job froze. A system read for the worker, which holds no scope.
    ///
    /// # Errors
    ///
    /// [`DataError::NotFound`] when there is no such job.
    pub async fn snapshot(
        conn: &mut PgConnection,
        id: PublishJobId,
    ) -> Result<PublishSnapshot, DataError> {
        let value = sqlx::query_scalar!(
            "SELECT content_snapshot FROM publish_jobs WHERE id = $1",
            id.as_uuid(),
        )
        .fetch_optional(&mut *conn)
        .await?
        .ok_or(DataError::NotFound)?;
        serde_json::from_value(value).map_err(corrupt)
    }

    /// Who created the job, for addressing its notices; `None` when that user is gone. A
    /// system read for the worker, which holds no scope.
    ///
    /// # Errors
    ///
    /// [`DataError::NotFound`] when there is no such job.
    pub async fn created_by(
        conn: &mut PgConnection,
        id: PublishJobId,
    ) -> Result<Option<UserId>, DataError> {
        let row = sqlx::query_scalar!(
            "SELECT created_by FROM publish_jobs WHERE id = $1",
            id.as_uuid(),
        )
        .fetch_optional(&mut *conn)
        .await?
        .ok_or(DataError::NotFound)?;
        Ok(row.map(UserId::from_uuid))
    }

    /// How many of the job's deliveries went out (`published`) and how many ended without
    /// going out (`failed` or `dead_letter`), for the `job_partial` notice. A system read.
    ///
    /// # Errors
    ///
    /// [`DataError::Sql`] on a database failure.
    pub async fn delivery_counts(
        conn: &mut PgConnection,
        id: PublishJobId,
    ) -> Result<DeliveryCounts, DataError> {
        let row = sqlx::query!(
            r#"SELECT count(*) FILTER (WHERE state = 'published') AS "published!",
                      count(*) FILTER (WHERE state IN ('failed', 'dead_letter')) AS "failed!"
               FROM deliveries WHERE job_id = $1"#,
            id.as_uuid(),
        )
        .fetch_one(&mut *conn)
        .await?;
        Ok(DeliveryCounts {
            published: u32::try_from(row.published).map_err(corrupt)?,
            failed: u32::try_from(row.failed).map_err(corrupt)?,
        })
    }
}

/// What [`JobRepo::delivery_counts`] found.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct DeliveryCounts {
    /// Deliveries that went out.
    pub published: u32,
    /// Deliveries that ended without going out.
    pub failed: u32,
}

/// Locks the job and its deliveries for a whole-job action and checks the scope reaches it:
/// the job is invisible when none of its deliveries are in the account limit, and the action
/// is refused when only some of the deliveries that have not ended are.
async fn lock_visible_job(
    conn: &mut PgConnection,
    scope: &OwnerScope,
    id: PublishJobId,
) -> Result<Vec<Delivery>, DataError> {
    sqlx::query_scalar!(
        "SELECT id FROM publish_jobs WHERE owner_id = $1 AND id = $2",
        scope.owner.as_uuid(),
        id.as_uuid(),
    )
    .fetch_optional(&mut *conn)
    .await?
    .ok_or(DataError::NotFound)?;
    // Deliveries first, then the job: `apply` and `claim` lock a delivery and then bump the
    // job, so any other order can deadlock against a worker.
    let deliveries = lock_job_deliveries(conn, id).await?;
    sqlx::query_scalar!(
        "SELECT id FROM publish_jobs WHERE owner_id = $1 AND id = $2 FOR UPDATE",
        scope.owner.as_uuid(),
        id.as_uuid(),
    )
    .fetch_optional(&mut *conn)
    .await?
    .ok_or(DataError::NotFound)?;
    if scope.account_filter().is_some()
        && !deliveries
            .iter()
            .any(|d| scope.allows_account(d.account_id))
    {
        return Err(DataError::NotFound);
    }
    if deliveries
        .iter()
        .any(|d| !d.state.is_terminal() && !scope.allows_account(d.account_id))
    {
        return Err(DataError::AccountNotInScope);
    }
    Ok(deliveries)
}

/// Inserts the job and its deliveries for `post`, in a savepoint. `actor` is `None` for a
/// system write. Shared by [`JobRepo::create`] and the recurrence tick.
pub(crate) async fn insert(
    conn: &mut PgConnection,
    owner: UserId,
    actor: Option<UserId>,
    post: &Post,
    new: NewJob,
) -> Result<CreatedJob, DataError> {
    if new.snapshot.post_id != post.id {
        return Err(DataError::Conflict("snapshot_post_mismatch".to_string()));
    }
    if new.targets.is_empty() {
        return Err(DataError::Conflict("no_targets".to_string()));
    }
    if new.snapshot.post_version.0 != post.version {
        // The snapshot was built from other content than the post now holds.
        return Err(DataError::Conflict("snapshot_version_mismatch".to_string()));
    }
    let post_version = i32::try_from(post.version)
        .map_err(|_| DataError::Conflict("post_version_out_of_range".to_string()))?;
    let snapshot = serde_json::to_value(&new.snapshot).map_err(corrupt)?;
    let actor = actor.map(|actor| actor.as_uuid());
    let mut tx = conn.begin().await?;
    sqlx::query!(
        r#"INSERT INTO publish_jobs
               (id, owner_id, post_id, post_version, recurrence_id, content_snapshot,
                scheduled_at, native_schedule, dry_run, status, created_by, updated_by)
           VALUES ($1, $2, $3, $4, $5, $6, $7, $8, $9,
                   CASE WHEN $7 <= now() THEN 'publishing' ELSE 'scheduled' END, $10, $10)"#,
        new.id.as_uuid(),
        owner.as_uuid(),
        post.id.as_uuid(),
        post_version,
        new.recurrence_id.map(|id| id.as_uuid()),
        snapshot,
        new.scheduled_at,
        new.native_schedule,
        new.dry_run,
        actor,
    )
    .execute(&mut *tx)
    .await
    .map_err(translate)?;
    let mut deliveries = Vec::with_capacity(new.targets.len());
    for target in &new.targets {
        let key = delivery_idempotency_key(new.id, target.account);
        let due_at = target.due_at.unwrap_or(new.scheduled_at);
        let agreed: Vec<Uuid> = target
            .smaller_copies_agreed
            .iter()
            .map(MediaAssetId::as_uuid)
            .collect();
        sqlx::query!(
            "INSERT INTO deliveries
                 (id, owner_id, job_id, post_id, account_id, operation, idempotency_key,
                  next_attempt_at, created_by, updated_by, smaller_copies_agreed)
             VALUES ($1, $2, $3, $4, $5, $6, $7, $8, $9, $9, $10)",
            target.id.as_uuid(),
            owner.as_uuid(),
            new.id.as_uuid(),
            post.id.as_uuid(),
            target.account.as_uuid(),
            target.operation.as_str(),
            &key[..],
            due_at,
            actor,
            &agreed,
        )
        .execute(&mut *tx)
        .await
        .map_err(translate)?;
        deliveries.push(Dispatch {
            delivery: target.id,
            dispatch_gen: 0,
            run_at: due_at,
        });
    }
    DeliveryRepo::refresh_job_status(&mut tx, new.id, Utc::now()).await?;
    tx.commit().await?;
    Ok(CreatedJob {
        job: new.id,
        deliveries,
    })
}

#[cfg(test)]
mod tests {
    use sqlx::PgPool;
    use uuid::Uuid;

    use crate::constraint::translate;
    use crate::error::DataError;
    use crate::testkit::seed_user;

    async fn live_job(pool: &PgPool, owner: Uuid, post: Uuid) -> Result<(), sqlx::Error> {
        sqlx::query(
            "INSERT INTO publish_jobs              (id, owner_id, post_id, post_version, content_snapshot, scheduled_at, status)              VALUES ($1, $2, $3, 1, '{}', now(), 'publishing')",
        )
        .bind(Uuid::now_v7())
        .bind(owner)
        .bind(post)
        .execute(pool)
        .await
        .map(|_| ())
    }

    #[sqlx::test]
    async fn one_live_job_index_maps_to_job_active(pool: PgPool) {
        let owner = seed_user(&pool, "active").await.as_uuid();
        let post = Uuid::now_v7();
        sqlx::query("INSERT INTO posts (id, owner_id, text) VALUES ($1, $2, 'hi')")
            .bind(post)
            .bind(owner)
            .execute(&pool)
            .await
            .unwrap_or_else(|e| unreachable!("post: {e}"));
        live_job(&pool, owner, post)
            .await
            .unwrap_or_else(|e| unreachable!("first job: {e}"));

        let err = live_job(&pool, owner, post)
            .await
            .err()
            .unwrap_or_else(|| unreachable!("a second live job"));

        assert!(matches!(translate(err), DataError::JobActive));
    }
}
