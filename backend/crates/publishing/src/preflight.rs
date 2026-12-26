//! The `account_preflight` handler: checks, ahead of time, the accounts that are about to be
//! published to, so a revoked credential is found before the delivery comes due.

use chrono::{DateTime, TimeDelta, Utc};
use postit_core::{DeliveryId, DeliveryState, Notice};
use postit_data::OwnerScope;
use postit_data::audit::AuditContext;
use postit_data::publishing::sweep::Sweep;
use postit_data::publishing::{DeliveryRepo, JobRepo, Operation};
use postit_jobs::JobError;

use crate::PublishingService;
use crate::notices::{self, NoticeSubject};
use crate::smaller_copies;
use crate::worker::{data, notify, sql};

/// How far ahead the preflight looks for due deliveries, and how recent a good check must be
/// to skip an account.
pub const PREFLIGHT_WINDOW: TimeDelta = TimeDelta::hours(1);

/// The most accounts one run checks; the next run, ten minutes later, takes the rest.
pub const PREFLIGHT_LIMIT: i64 = 500;

/// Runs one `account_preflight`: every `active` account with a live delivery due within
/// [`PREFLIGHT_WINDOW`] and no good check within it is checked with
/// `AccountService::check`, which stamps `last_checked_at` on a good answer and marks the
/// account's grant `needs_reconnect` on a rejected credential or any status but active, and only
/// that account when the platform can no longer reach it (the
/// worker then parks the delivery instead of calling the platform). An account the platform
/// cannot answer for now (transport, rate limit, platform unavailable) is skipped until the
/// next run. Returns how many accounts got an answer.
///
/// No database connection is held while a platform is asked: the list is read and released
/// first, and `check` holds none across its call.
///
/// # Errors
///
/// [`JobError::Retry`] when the list cannot be read.
pub async fn run_preflight(service: &PublishingService) -> Result<usize, JobError> {
    let deps = &service.deps;
    let now = deps.clock.now();
    let accounts = {
        let mut conn = deps.pool.acquire().await.map_err(sql)?;
        Sweep::preflight_accounts(
            &mut conn,
            shifted(now, PREFLIGHT_WINDOW),
            shifted(now, -PREFLIGHT_WINDOW),
            PREFLIGHT_LIMIT,
        )
        .await
        .map_err(data)?
    };
    let mut answered = 0;
    for (owner, account) in accounts {
        match deps
            .accounts
            .check(&OwnerScope::own(owner), account, AuditContext::default())
            .await
        {
            Ok(_) => answered += 1,
            Err(_) => {
                tracing::debug!(%account, "the account preflight could not check an account");
            }
        }
    }
    ask_smaller_copy_questions(service).await?;
    Ok(answered)
}

/// The question pass of the preflight: every live `pending` non-direct delivery due within
/// [`PREFLIGHT_WINDOW`] with no `smaller_copies_asked_at` stamp is compared with its account's
/// saved limits, whether or not the account was checked in this run. The first time a photo
/// needs an agreement, the owner gets `smaller_copy_question` and the delivery is stamped so it
/// is asked once. A delivery with nothing to ask keeps the stamp empty, so a later limit drop
/// still asks. No platform is called here.
///
/// # Errors
///
/// [`JobError::Retry`] when a page or a question's write cannot reach the database.
pub async fn ask_smaller_copy_questions(service: &PublishingService) -> Result<(), JobError> {
    ask_smaller_copy_questions_in_pages(service, PREFLIGHT_LIMIT).await
}

/// Test hook: [`ask_smaller_copy_questions`] with a chosen page size, so paging can be tested
/// on a small number of deliveries.
///
/// # Errors
///
/// The same as [`ask_smaller_copy_questions`].
#[doc(hidden)]
pub async fn ask_smaller_copy_questions_with_page_limit(
    service: &PublishingService,
    page_limit: i64,
) -> Result<(), JobError> {
    ask_smaller_copy_questions_in_pages(service, page_limit).await
}

/// The question pass, reading pages of `page_limit` deliveries until one is empty, so
/// unstamped deliveries cannot hide the ones after them.
async fn ask_smaller_copy_questions_in_pages(
    service: &PublishingService,
    page_limit: i64,
) -> Result<(), JobError> {
    let now = service.deps.clock.now();
    let until = shifted(now, PREFLIGHT_WINDOW);
    let mut after = None;
    loop {
        let page = {
            let mut conn = service.deps.pool.acquire().await.map_err(sql)?;
            Sweep::unasked_due_deliveries(&mut conn, until, after, page_limit)
                .await
                .map_err(data)?
        };
        let Some(last) = page.last() else {
            break;
        };
        after = Some(*last);
        for (_, id) in page {
            question_one(service, id, now).await?;
        }
    }
    Ok(())
}

/// Asks about one delivery's unagreed smaller copies, if it still needs the question.
async fn question_one(
    service: &PublishingService,
    id: DeliveryId,
    now: DateTime<Utc>,
) -> Result<(), JobError> {
    let deps = &service.deps;
    let target = {
        let mut conn = deps.pool.acquire().await.map_err(sql)?;
        DeliveryRepo::check_target(&mut conn, id)
            .await
            .map_err(data)?
    };
    let Some(target) = target else {
        return Ok(());
    };
    let claimed = target.delivery;
    if target.state != DeliveryState::Pending || claimed.operation == Operation::Direct {
        return Ok(());
    }
    let snapshot = {
        let mut conn = deps.pool.acquire().await.map_err(sql)?;
        match JobRepo::snapshot(&mut conn, claimed.job_id).await {
            Ok(snapshot) => snapshot,
            Err(postit_data::DataError::NotFound) => return Ok(()),
            Err(error) => return Err(data(error)),
        }
    };
    let notices = match smaller_copies::question_notices(
        service,
        claimed.owner_id,
        claimed.account_id,
        &snapshot,
        &claimed.smaller_copies_agreed,
    )
    .await
    {
        Ok(notices) => notices,
        Err(error) => {
            tracing::debug!(%id, ?error, "the account preflight could not check smaller copies");
            return Ok(());
        }
    };
    if notices.is_empty() {
        return Ok(());
    }
    let required: Vec<uuid::Uuid> = notices
        .iter()
        .filter_map(smaller_copies::notice_media_id)
        .map(|id| id.as_uuid())
        .collect();
    let mut tx = deps.pool.begin().await.map_err(sql)?;
    // Recheck in the transaction: a job cancelled or an agreement recorded between the reads
    // above and this write must not be stamped or notified.
    let stamped = sqlx::query(
        "UPDATE deliveries d SET smaller_copies_asked_at = $2
         FROM publish_jobs j
         WHERE d.id = $1
           AND j.id = d.job_id
           AND d.state = 'pending'
           AND d.smaller_copies_asked_at IS NULL
           AND j.canceled_at IS NULL
           AND d.operation <> 'direct'
           AND NOT (d.smaller_copies_agreed @> $3::uuid[])",
    )
    .bind(id.as_uuid())
    .bind(now)
    .bind(&required)
    .execute(&mut *tx)
    .await
    .map_err(sql)?
    .rows_affected();
    if stamped == 1 {
        notices::record(
            &deps.notifier,
            &mut tx,
            NoticeSubject {
                delivery: claimed.id,
                job: claimed.job_id,
                post: claimed.post_id,
                owner: claimed.owner_id,
                account: claimed.account_id,
            },
            None,
            None,
            Notice::SmallerCopyQuestion,
        )
        .await
        .map_err(notify)?;
    }
    tx.commit().await.map_err(sql)?;
    Ok(())
}

/// `now + delta`, saturating at the ends of chrono's range.
fn shifted(now: DateTime<Utc>, delta: TimeDelta) -> DateTime<Utc> {
    now.checked_add_signed(delta)
        .unwrap_or(if delta < TimeDelta::zero() {
            DateTime::<Utc>::MIN_UTC
        } else {
            DateTime::<Utc>::MAX_UTC
        })
}
