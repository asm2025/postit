//! The publishing service: what the API's publish routes call. It creates jobs, reschedules,
//! cancels, retries, and resolves them, under the caller's scope.
//!
//! No database connection or transaction is held across a platform call: a reschedule or a
//! cancel that must reach an agent (`NativeScheduler::reschedule` or `delete`) commits its
//! database part first, calls the agent with no connection held, and writes each result in its
//! own transaction fenced on the delivery's generation and `processing` state.

use std::collections::{BTreeMap, HashSet};
use std::sync::Arc;

use chrono::{DateTime, TimeDelta, Utc};
use postit_core::{
    AccountId, AgentKind, AuditEventId, DeliveryEvent, DeliveryId, DeliveryState, FormatId,
    MediaAsset, MediaAssetId, MediaItem, ParkReason, PostId, PostKind, PostOverride, PostVersion,
    PublishJobId, PublishReceipt, PublishSnapshot, ReplyTo, ResolvedOutcome, RetryClass, Schedule,
    UserId, ValidationInput, Variant, Violation, ViolationCode, pick_format, resolve_variant,
    validate_target_with_notices,
};
use postit_data::audit::{AuditContext, AuditEvent, AuditEventKind, AuditLog};
use postit_data::posts::{Post, PostOverrideRow, PostRepo};
use postit_data::publishing::{
    Applied, CancelOutcome, CancelResult, CreatedJob, Delivery, DeliveryRepo, Dispatch, Fence,
    JobRepo, JobStatusChange, NewDelivery, NewJob, Operation, PublishJob, TransitionData,
};
use postit_data::{Capability, OwnerScope};
use postit_jobs::JobError;
use postit_media::MediaServiceError;
use postit_oauth::{AccountError, BoundClient, NativeCleanup};
use serde_json::{Value, json};
use sqlx::PgConnection;

use crate::error::{PublishingError, reschedule_error, resolve_error, retry_error};
use crate::smaller_copies;
use crate::{
    AssembleError, PollDeliveryStatus, PublishDelivery, PublishingDeps, assemble, direct, notices,
};

/// How far in the past a schedule time may be and still mean "now".
const SCHEDULE_GRACE: TimeDelta = TimeDelta::seconds(60);

/// The publishing engine. Cheap to clone.
#[derive(Clone)]
pub struct PublishingService {
    pub(crate) deps: Arc<PublishingDeps>,
}

/// What a publish asks for.
#[derive(Debug, Clone)]
pub struct PublishInput {
    /// The accounts to publish to, one delivery each.
    pub targets: Vec<AccountId>,
    /// When to publish; `None` (or up to a minute in the past) is now.
    pub at: Option<DateTime<Utc>>,
    /// Whether the targets whose agents can hold the post until `at` do so. The others are
    /// scheduled by postit.
    pub native_schedule: bool,
    /// Whether the job only simulates.
    pub dry_run: bool,
    /// The caller's confirmation of a live publish.
    pub confirm: bool,
    /// The post version the caller reviewed (`If-Match`).
    pub if_match: PostVersion,
    /// Photos whose smaller-copy notice was on screen when the caller confirmed, per account.
    pub smaller_copies: Vec<(AccountId, MediaAssetId)>,
}

/// What a reschedule moved.
#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct RescheduleOutcome {
    /// Deliveries now at the new time: `pending` ones, and native uploads the platform moved.
    pub moved: Vec<DeliveryId>,
    /// Native uploads the platform did not move; they keep their old time.
    pub failed: Vec<DeliveryId>,
}

/// What a cancel did to each delivery that had not ended.
#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct CancelReport {
    /// Now `canceled`.
    pub canceled: Vec<DeliveryId>,
    /// Running: the worker stops at its next safe checkpoint.
    pub requested: Vec<DeliveryId>,
    /// Left as they were: an unknown outcome (resolved instead), a platform still processing,
    /// or a native upload the agent could not delete.
    pub not_cancelable: Vec<DeliveryId>,
}

/// What deleting one natively scheduled upload did.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub(crate) enum NativeDelete {
    /// Deleted on the platform, and the delivery is now `canceled`.
    Canceled,
    /// Left on the platform for good: the agent cannot delete it (no `NativeScheduler`, a
    /// permanent or authorization error, the account disconnected or its platform off), or
    /// the delivery changed meanwhile.
    Kept,
    /// Left on the platform for now: a transient platform error or a database failure; a
    /// later try may delete it.
    Transient,
}

/// How many natively scheduled uploads ended each way.
#[derive(Debug, Clone, Copy, Default, PartialEq, Eq)]
pub(crate) struct NativeTally {
    /// Deleted and canceled.
    pub(crate) deleted: u32,
    /// Left on the platform for good.
    pub(crate) kept: u32,
    /// Left on the platform for now.
    pub(crate) transient: u32,
}

impl NativeTally {
    /// The tally as a disconnect reports it: every upload left on the platform remains.
    pub(crate) fn cleanup(self) -> NativeCleanup {
        NativeCleanup {
            deleted: self.deleted,
            remaining: self.kept + self.transient,
        }
    }
}

/// One target of a new job, checked.
pub(crate) struct Target {
    pub(crate) account: AccountId,
    pub(crate) variant: Variant,
    pub(crate) operation: Operation,
    pub(crate) native: bool,
}

/// The verdict on one requested target: the format its content would go out as, the violations
/// found (without the `account_id` parameter), the notices that do not block publishing, and the
/// resolved target for every account whose variant resolved (set even when `violations` is
/// non-empty; the caller rejects the job on any violation).
pub(crate) struct TargetCheck {
    pub(crate) account: AccountId,
    pub(crate) format: Option<FormatId>,
    pub(crate) target: Option<Target>,
    pub(crate) violations: Vec<Violation>,
    pub(crate) notices: Vec<postit_core::PostNotice>,
}

impl TargetCheck {
    /// Every check's violations in one list, each naming its account in an `account_id`
    /// parameter.
    pub(crate) fn flatten(checks: &[Self]) -> Vec<Violation> {
        checks
            .iter()
            .flat_map(|check| tagged(check.violations.clone(), check.account))
            .collect()
    }
}

impl PublishingService {
    /// A service over `deps`.
    #[must_use]
    pub fn new(deps: PublishingDeps) -> Self {
        Self {
            deps: Arc::new(deps),
        }
    }

    /// When `delivery` resumes by itself, or `None` when it is not parked or waits for its
    /// owner.
    #[must_use]
    pub fn resumes_at(&self, delivery: &Delivery, now: DateTime<Utc>) -> Option<DateTime<Utc>> {
        let DeliveryState::Parked(reason) = delivery.state else {
            return None;
        };
        postit_core::resumes_at(
            reason,
            delivery.parked_until,
            delivery.scheduled_at,
            now,
            self.park_grace().ok()?,
        )
    }

    /// A `[publishing]` grace period as a chrono duration. Settings validation keeps it small;
    /// one too large for `now - grace` is refused rather than allowed to overflow.
    pub(crate) fn grace(duration: std::time::Duration) -> Result<TimeDelta, JobError> {
        TimeDelta::from_std(duration)
            .ok()
            .filter(|delta| *delta <= TimeDelta::days(36_500))
            .ok_or_else(|| JobError::Fatal("a publishing grace period is out of range".to_owned()))
    }

    /// The two parking graces as the sweep, notices, and delivery answers read them.
    pub(crate) fn park_grace(&self) -> Result<postit_core::ParkGrace, JobError> {
        Ok(postit_core::ParkGrace {
            park: Self::grace(self.deps.settings.park_grace)?,
            quota: Self::grace(self.deps.settings.quota_grace)?,
        })
    }

    /// Creates a publish job for `post`.
    ///
    /// A live job needs [`Capability::Publish`] and `confirm`, a dry run [`Capability::Edit`],
    /// and every target must be in the caller's account limit. `at` up to a minute in the past
    /// is now; earlier is a `schedule_in_past` violation. Every target is validated and every
    /// violation returned at once. The post is locked at `if_match` while the job, its
    /// deliveries, their `publish_delivery` jobs, and the live job's `publish_confirmed` audit
    /// event are written in one transaction. With `native_schedule`, a target whose agent can
    /// hold the post uploads now with the publish time; the others wait for `at`.
    ///
    /// # Errors
    ///
    /// [`PublishingError::Scope`], [`PublishingError::AccountNotInScope`],
    /// [`PublishingError::ConfirmationRequired`], [`PublishingError::NotFound`] (post or
    /// account), [`PublishingError::VersionConflict`], [`PublishingError::PostLocked`],
    /// [`PublishingError::ValidationFailed`], [`PublishingError::SmallerCopiesNotConfirmed`],
    /// [`PublishingError::PlatformDisabled`] and [`PublishingError::PlatformUnavailable`], and
    /// data or queue failures.
    pub async fn create_job(
        &self,
        scope: &OwnerScope,
        post: PostId,
        input: PublishInput,
        audit: AuditContext,
    ) -> Result<CreatedJob, PublishingError> {
        let deps = &self.deps;
        scope.require(if input.dry_run {
            Capability::Edit
        } else {
            Capability::Publish
        })?;
        if input
            .targets
            .iter()
            .any(|account| !scope.allows_account(*account))
        {
            return Err(PublishingError::AccountNotInScope);
        }
        if !input.dry_run && !input.confirm {
            return Err(PublishingError::ConfirmationRequired);
        }
        let now = deps.clock.now();
        let mut violations = target_list_violations(&input.targets);
        let at = match due_time(input.at, now) {
            Ok(at) => at,
            Err(PublishingError::ValidationFailed(found)) => {
                violations.extend(found);
                None
            }
            Err(other) => return Err(other),
        };
        let (row, base, overrides) = self.read_post(scope, post, input.if_match).await?;
        let checks = self
            .check_targets(scope, &base, &overrides, &input, at, now, violations)
            .await?;
        let agreements =
            smaller_copies::agreements_for_checks(&checks, &input.smaller_copies, input.dry_run)
                .map_err(PublishingError::SmallerCopiesNotConfirmed)?;
        let targets: Vec<Target> = checks
            .into_iter()
            .filter_map(|check| check.target)
            .collect();

        let scheduled_at = at.unwrap_or(now);
        let snapshot = PublishSnapshot {
            post_id: post,
            post_version: input.if_match,
            variants: targets.iter().map(|t| t.variant.clone()).collect(),
        };
        let new = NewJob {
            id: PublishJobId::from(deps.ids.generate()),
            snapshot,
            targets: targets
                .iter()
                .map(|t| NewDelivery {
                    id: DeliveryId::from(deps.ids.generate()),
                    account: t.account,
                    operation: t.operation,
                    due_at: t.native.then_some(now),
                    smaller_copies_agreed: agreements.get(&t.account).cloned().unwrap_or_default(),
                })
                .collect(),
            scheduled_at,
            native_schedule: input.native_schedule,
            dry_run: input.dry_run,
            recurrence_id: None,
        };
        let mut tx = deps.pool.begin().await?;
        let locked = PostRepo::lock(&mut tx, scope, post, Some(input.if_match.0)).await?;
        let created = JobRepo::create(&mut tx, scope, &locked, new).await?;
        for dispatch in &created.deliveries {
            deps.queue
                .enqueue_in(
                    &mut tx,
                    &PublishDelivery::from(*dispatch),
                    Some(dispatch.run_at),
                )
                .await?;
        }
        if !input.dry_run {
            let accounts: Vec<Value> = input
                .targets
                .iter()
                .map(|account| json!(account.to_string()))
                .collect();
            self.audit(
                &mut tx,
                AuditEventKind::PublishConfirmed,
                scope,
                audit,
                &[
                    ("job_id", json!(created.job.to_string())),
                    ("post_id", json!(post.to_string())),
                    ("post_kind", json!(row.kind.as_str())),
                    ("account_ids", Value::Array(accounts)),
                ],
            )
            .await?;
        }
        tx.commit().await?;
        Ok(created)
    }

    /// Moves a job that has not started to `at` (up to a minute in the past is now). Its
    /// `pending` deliveries get the new time and the next generation, and are enqueued again;
    /// then each natively scheduled upload is moved through its agent, one at a time. An upload
    /// the agent does not move, or one that changed meanwhile, is listed in `failed`; the
    /// others keep their new time. When nothing moved at all, the job gets its old time back,
    /// unless another write changed it meanwhile.
    ///
    /// # Errors
    ///
    /// [`PublishingError::VersionConflict`] when the job's version is not `if_match`,
    /// [`PublishingError::NotReschedulable`] when a delivery is past `pending` and not a
    /// native upload, or the job was canceled, [`PublishingError::ValidationFailed`] for a time
    /// in the past, and the scope and not-found errors.
    pub async fn reschedule(
        &self,
        scope: &OwnerScope,
        job: PublishJobId,
        at: DateTime<Utc>,
        if_match: i64,
        audit: AuditContext,
    ) -> Result<RescheduleOutcome, PublishingError> {
        let deps = &self.deps;
        scope.require(Capability::Publish)?;
        let now = deps.clock.now();
        let at = due_time(Some(at), now)?.unwrap_or(now);
        let current = {
            let mut conn = deps.pool.acquire().await?;
            JobRepo::get(&mut conn, scope, job).await?
        };
        if current.version != if_match {
            return Err(PublishingError::VersionConflict);
        }
        let upload_now = self.native_targets(scope, &current).await?;

        let mut tx = deps.pool.begin().await?;
        let moved = JobRepo::reschedule_pending_with(&mut tx, scope, job, at, now, &upload_now)
            .await
            .map_err(reschedule_error)?;
        // The reschedule bumps the job's version once; anything more means another write
        // landed after the caller read it.
        let after = JobRepo::get(&mut tx, scope, job).await?.version;
        if Some(after) != if_match.checked_add(1) {
            return Err(PublishingError::VersionConflict);
        }
        for dispatch in &moved.dispatches {
            deps.queue
                .enqueue_in(
                    &mut tx,
                    &PublishDelivery::from(*dispatch),
                    Some(dispatch.run_at),
                )
                .await?;
        }
        let mut natives = Vec::with_capacity(moved.needs_agent.len());
        for id in &moved.needs_agent {
            natives.push(DeliveryRepo::get(&mut tx, scope, *id).await?);
        }
        self.audit(
            &mut tx,
            AuditEventKind::PublishJobRescheduled,
            scope,
            audit,
            &[
                ("job_id", json!(job.to_string())),
                ("pending", json!(moved.dispatches.len())),
                ("native", json!(natives.len())),
            ],
        )
        .await?;
        tx.commit().await?;

        let mut outcome = RescheduleOutcome {
            moved: moved.dispatches.iter().map(|d| d.delivery).collect(),
            failed: Vec::new(),
        };
        for delivery in natives {
            if self.move_native(scope.owner, &delivery, at).await? {
                outcome.moved.push(delivery.id);
            } else {
                outcome.failed.push(delivery.id);
            }
        }
        if outcome.moved.is_empty() && !outcome.failed.is_empty() {
            self.restore_schedule(scope, &current, after, outcome.failed.len(), audit)
                .await?;
        }
        Ok(outcome)
    }

    /// Puts `job`, as read before a reschedule that every platform refused, back at its old
    /// time, while it is still at the `written` version. The reschedule is already audited, so
    /// the restore adds its own event, marked `restored`, with how many uploads were `refused`.
    async fn restore_schedule(
        &self,
        scope: &OwnerScope,
        job: &PublishJob,
        written: i64,
        refused: usize,
        audit: AuditContext,
    ) -> Result<(), PublishingError> {
        let deps = &self.deps;
        let mut tx = deps.pool.begin().await?;
        let restored = JobRepo::restore_schedule(
            &mut tx,
            scope,
            job.id,
            written,
            job.scheduled_at,
            deps.clock.now(),
        )
        .await?;
        if !restored {
            return Ok(());
        }
        self.audit(
            &mut tx,
            AuditEventKind::PublishJobRescheduled,
            scope,
            audit,
            &[
                ("job_id", json!(job.id.to_string())),
                ("restored", json!(true)),
                ("refused", json!(refused)),
            ],
        )
        .await?;
        tx.commit().await?;
        Ok(())
    }

    /// Cancels every delivery of `job` that has not ended (see [`CancelReport`]); the whole
    /// job must be in the caller's account limit. A natively scheduled upload is deleted
    /// through its agent and then canceled.
    ///
    /// # Errors
    ///
    /// [`PublishingError::Scope`], [`PublishingError::NotFound`],
    /// [`PublishingError::AccountNotInScope`], and data failures.
    pub async fn cancel_job(
        &self,
        scope: &OwnerScope,
        job: PublishJobId,
        audit: AuditContext,
    ) -> Result<CancelReport, PublishingError> {
        let deps = &self.deps;
        scope.require(Capability::Publish)?;
        let now = deps.clock.now();
        let mut tx = deps.pool.begin().await?;
        let (outcomes, change) = JobRepo::cancel_with_status(&mut tx, scope, job, now).await?;
        let row = JobRepo::get(&mut tx, scope, job).await?;
        let mut report = CancelReport::default();
        let mut natives = Vec::new();
        for (id, outcome) in outcomes {
            match outcome {
                CancelOutcome::Canceled => report.canceled.push(id),
                CancelOutcome::Requested => report.requested.push(id),
                CancelOutcome::NotCancelable => report.not_cancelable.push(id),
                CancelOutcome::NeedsAgent { .. } => {
                    natives.push(DeliveryRepo::get(&mut tx, scope, id).await?);
                }
            }
        }
        self.job_partial(&mut tx, &row, scope.owner, change).await?;
        self.audit(
            &mut tx,
            AuditEventKind::PublishJobCanceled,
            scope,
            audit,
            &[
                ("job_id", json!(job.to_string())),
                ("canceled", json!(report.canceled.len())),
                ("requested", json!(report.requested.len())),
                ("native", json!(natives.len())),
            ],
        )
        .await?;
        tx.commit().await?;
        for delivery in natives {
            self.cancel_native(scope, &row, &delivery, &mut report)
                .await;
        }
        Ok(report)
    }

    /// Cancels one delivery (see [`CancelReport`]).
    ///
    /// # Errors
    ///
    /// [`PublishingError::Scope`], [`PublishingError::NotFound`], and data failures.
    pub async fn cancel_delivery(
        &self,
        scope: &OwnerScope,
        delivery: DeliveryId,
        audit: AuditContext,
    ) -> Result<CancelReport, PublishingError> {
        let deps = &self.deps;
        scope.require(Capability::Publish)?;
        let now = deps.clock.now();
        let mut tx = deps.pool.begin().await?;
        let (outcome, change) =
            DeliveryRepo::cancel_with_status(&mut tx, scope, delivery, now).await?;
        let found = DeliveryRepo::get(&mut tx, scope, delivery).await?;
        let row = JobRepo::get(&mut tx, scope, found.job_id).await?;
        let mut report = CancelReport::default();
        let mut native = None;
        let name = match outcome {
            CancelOutcome::Canceled => {
                report.canceled.push(delivery);
                Some("canceled")
            }
            CancelOutcome::Requested => {
                report.requested.push(delivery);
                Some("requested")
            }
            CancelOutcome::NeedsAgent { .. } => {
                native = Some(found.clone());
                Some("native")
            }
            CancelOutcome::NotCancelable => {
                report.not_cancelable.push(delivery);
                None
            }
        };
        if let Some(change) = change {
            self.job_partial(&mut tx, &row, scope.owner, change).await?;
        }
        if let Some(name) = name {
            self.audit(
                &mut tx,
                AuditEventKind::DeliveryCanceled,
                scope,
                audit,
                &[
                    ("delivery_id", json!(delivery.to_string())),
                    ("job_id", json!(found.job_id.to_string())),
                    ("account_id", json!(found.account_id.to_string())),
                    ("outcome", json!(name)),
                ],
            )
            .await?;
        }
        tx.commit().await?;
        if let Some(found) = native {
            self.cancel_native(scope, &row, &found, &mut report).await;
        }
        Ok(report)
    }

    /// Sends a failed, dead-lettered, parked, or outcome-unknown delivery through again with a
    /// fresh attempt count: a new publish of the job's snapshot, so it needs `confirm`, and
    /// `acknowledge_outcome_unknown` when the post may already be live. The snapshot's variant
    /// is validated again with its media as they are now.
    ///
    /// A direct campaign that already materialized its audience is refused
    /// ([`PublishingError::NotRetryable`]): some recipients may have been sent to and the rest
    /// were stopped, so a retry would either send nothing or send twice. One that ended before
    /// materializing materializes its audience afresh.
    ///
    /// # Errors
    ///
    /// [`PublishingError::ConfirmationRequired`],
    /// [`PublishingError::AcknowledgmentRequired`], [`PublishingError::ValidationFailed`],
    /// [`PublishingError::JobActive`], [`PublishingError::NotRetryable`], and the scope and
    /// not-found errors.
    pub async fn retry(
        &self,
        scope: &OwnerScope,
        delivery: DeliveryId,
        confirm: bool,
        acknowledge_outcome_unknown: bool,
        audit: AuditContext,
    ) -> Result<Dispatch, PublishingError> {
        let deps = &self.deps;
        if !confirm {
            return Err(PublishingError::ConfirmationRequired);
        }
        scope.require(Capability::Publish)?;
        let (found, snapshot) = {
            let mut conn = deps.pool.acquire().await?;
            let found = DeliveryRepo::get(&mut conn, scope, delivery).await?;
            let snapshot = JobRepo::snapshot(&mut conn, found.job_id).await?;
            (found, snapshot)
        };
        // A delivery held for an unagreed smaller copy is refused as needing the agreement, not
        // retried: only the agree route clears that reason.
        if found.state == DeliveryState::Parked(ParkReason::SmallerCopyNotAgreed) {
            return Err(PublishingError::AgreementRequired);
        }
        // A delivery that cannot be retried in its state is refused before its post is
        // validated again: a published delivery with deleted media is not retryable, not
        // invalid. The repository checks the state again under its lock.
        if let Err(postit_core::TransitionError::NotAllowed { .. }) = postit_core::transition(
            found.state,
            DeliveryEvent::UserRetry {
                acknowledged_outcome_unknown: true,
            },
        ) {
            return Err(PublishingError::NotRetryable);
        }
        self.revalidate(scope, &found, &snapshot).await?;

        let now = deps.clock.now();
        let mut tx = deps.pool.begin().await?;
        let dispatch =
            DeliveryRepo::retry(&mut tx, scope, delivery, acknowledge_outcome_unknown, now)
                .await
                .map_err(retry_error)?;
        deps.queue
            .enqueue_in(
                &mut tx,
                &PublishDelivery::from(dispatch),
                Some(dispatch.run_at),
            )
            .await?;
        self.audit(
            &mut tx,
            AuditEventKind::DeliveryRetried,
            scope,
            audit,
            &[
                ("delivery_id", json!(delivery.to_string())),
                ("job_id", json!(found.job_id.to_string())),
                ("account_id", json!(found.account_id.to_string())),
                ("acknowledged", json!(acknowledge_outcome_unknown)),
            ],
        )
        .await?;
        tx.commit().await?;
        Ok(dispatch)
    }

    /// Settles a dead-lettered, parked, or outcome-unknown delivery by the caller's word that
    /// the post did or did not go out, and returns its new state.
    ///
    /// # Errors
    ///
    /// [`PublishingError::Scope`], [`PublishingError::NotFound`], and
    /// [`PublishingError::NotResolvable`] in a state that cannot be resolved.
    pub async fn resolve(
        &self,
        scope: &OwnerScope,
        delivery: DeliveryId,
        outcome: ResolvedOutcome,
        audit: AuditContext,
    ) -> Result<DeliveryState, PublishingError> {
        let deps = &self.deps;
        scope.require(Capability::Publish)?;
        let now = deps.clock.now();
        let mut tx = deps.pool.begin().await?;
        let (state, change) =
            DeliveryRepo::resolve_with_status(&mut tx, scope, delivery, outcome, now)
                .await
                .map_err(resolve_error)?;
        let found = DeliveryRepo::get(&mut tx, scope, delivery).await?;
        let row = JobRepo::get(&mut tx, scope, found.job_id).await?;
        self.job_partial(&mut tx, &row, scope.owner, change).await?;
        self.audit(
            &mut tx,
            AuditEventKind::DeliveryResolved,
            scope,
            audit,
            &[
                ("delivery_id", json!(delivery.to_string())),
                ("job_id", json!(found.job_id.to_string())),
                ("account_id", json!(found.account_id.to_string())),
                ("outcome", json!(state.as_str())),
            ],
        )
        .await?;
        tx.commit().await?;
        Ok(state)
    }

    /// The post as the caller sees it, checked against `if_match`, with its media and its
    /// overrides. The job's transaction locks it at the same version, so what is read here is
    /// what the snapshot freezes.
    pub(crate) async fn read_post(
        &self,
        scope: &OwnerScope,
        post: PostId,
        if_match: PostVersion,
    ) -> Result<(Post, postit_core::Post, BTreeMap<AccountId, PostOverride>), PublishingError> {
        let mut conn = self.deps.pool.acquire().await?;
        let row = PostRepo::get(&mut conn, scope, post).await?;
        if row.version != if_match.0 {
            return Err(PublishingError::VersionConflict);
        }
        let media = PostRepo::media(&mut conn, scope, post).await?;
        let overrides = PostRepo::overrides(&mut conn, scope, post).await?;
        drop(conn);
        let base = postit_core::Post {
            kind: row.kind,
            text: row.text.clone(),
            media: media
                .into_iter()
                .map(|item| MediaItem {
                    asset: item.media_id,
                    alt_text: item.alt_text,
                })
                .collect(),
            link: row
                .link
                .as_deref()
                .map(url::Url::parse)
                .transpose()
                .map_err(|_| corrupt("post_link_invalid"))?,
            tags: row.tags.clone(),
            disclose_ai_generated: row.disclose_ai_generated,
            reply_to: row
                .reply_to
                .clone()
                .map(serde_json::from_value::<ReplyTo>)
                .transpose()
                .map_err(|_| corrupt("post_reply_to_invalid"))?,
        };
        let overrides = overrides
            .into_iter()
            .map(|row| Ok((row.account_id, override_of(row)?)))
            .collect::<Result<_, PublishingError>>()?;
        Ok((row, base, overrides))
    }

    /// Resolves and validates every target of a new job. All violations are returned at once,
    /// after `found` (the target list's and the schedule's), each target's naming its account in
    /// an `account_id` parameter.
    #[allow(clippy::too_many_arguments)]
    async fn check_targets(
        &self,
        scope: &OwnerScope,
        base: &postit_core::Post,
        overrides: &BTreeMap<AccountId, PostOverride>,
        input: &PublishInput,
        at: Option<DateTime<Utc>>,
        now: DateTime<Utc>,
        mut found: Vec<Violation>,
    ) -> Result<Vec<TargetCheck>, PublishingError> {
        let checks = self
            .check_targets_for(
                scope,
                base,
                overrides,
                &input.targets,
                at,
                input.native_schedule,
                now,
            )
            .await?;
        found.extend(TargetCheck::flatten(&checks));
        if found.is_empty() {
            Ok(checks)
        } else {
            Err(PublishingError::ValidationFailed(found))
        }
    }

    /// Resolves and validates each of `accounts` for the post, and reports the verdict per
    /// target. The one target check: a new job (`create_job`) and the validate routes run it,
    /// so a draft the validate routes call valid is one a publish accepts.
    ///
    /// # Errors
    ///
    /// Not-found, platform, and data errors; violations are in the checks, not errors.
    #[allow(clippy::too_many_arguments)]
    pub(crate) async fn check_targets_for(
        &self,
        scope: &OwnerScope,
        base: &postit_core::Post,
        overrides: &BTreeMap<AccountId, PostOverride>,
        accounts: &[AccountId],
        at: Option<DateTime<Utc>>,
        native_schedule: bool,
        now: DateTime<Utc>,
    ) -> Result<Vec<TargetCheck>, PublishingError> {
        enum Slot {
            Resolved(Box<BoundClient>, Box<Variant>),
            Failed(AccountId, Vec<Violation>),
        }
        let mut slots = Vec::with_capacity(accounts.len());
        for account in accounts {
            let bound = self.bind(scope.owner, *account).await?;
            slots.push(
                match resolve_variant(base, &bound.account, overrides.get(account)) {
                    Ok(variant) => Slot::Resolved(Box::new(bound), Box::new(variant)),
                    Err(found) => Slot::Failed(*account, found),
                },
            );
        }
        let ids: Vec<MediaAssetId> = slots
            .iter()
            .filter_map(|slot| match slot {
                Slot::Resolved(_, variant) => Some(variant.media_ids()),
                Slot::Failed(..) => None,
            })
            .flatten()
            .collect();
        let assets = self.known_assets(scope, &ids).await?;
        let mut checks = Vec::with_capacity(slots.len());
        for slot in slots {
            let (bound, variant) = match slot {
                Slot::Resolved(bound, variant) => (bound, *variant),
                Slot::Failed(account, violations) => {
                    checks.push(TargetCheck {
                        account,
                        format: None,
                        target: None,
                        violations,
                        notices: Vec::new(),
                    });
                    continue;
                }
            };
            let account = bound.account.account;
            let descriptor = &bound.descriptor;
            let operation = if descriptor.kind == AgentKind::Direct {
                Operation::Direct
            } else if variant.kind == PostKind::Comment {
                Operation::Comment
            } else {
                Operation::Publish
            };
            let mut violations = Vec::new();
            let mut checked = variant.clone();
            if operation == Operation::Direct
                && let Err(entry) = direct::take_audience(&mut checked)
            {
                violations.push(direct::audience_violation(&variant, &entry));
            }
            let schedule = match at {
                Some(at) => Schedule::At {
                    at,
                    native: native_schedule,
                },
                None => Schedule::Now,
            };
            let (found, notices) =
                validate_with_agent(&bound, &checked, &assets, schedule, now, None).await;
            violations.extend(found);
            let media: Vec<&MediaAsset> = checked
                .media_ids()
                .iter()
                .filter_map(|id| assets.iter().find(|asset| asset.id == *id))
                .collect();
            let format = pick_format(descriptor, &checked, &media)
                .ok()
                .map(|spec| spec.id);
            checks.push(TargetCheck {
                account,
                format,
                target: Some(Target {
                    account,
                    native: native_schedule
                        && at.is_some()
                        && descriptor.supports_native_schedule(),
                    variant,
                    operation,
                }),
                violations,
                notices,
            });
        }
        Ok(checks)
    }

    /// Validates the snapshot's variant for `delivery` again, with its media as they are now.
    async fn revalidate(
        &self,
        scope: &OwnerScope,
        delivery: &Delivery,
        snapshot: &PublishSnapshot,
    ) -> Result<(), PublishingError> {
        let deps = &self.deps;
        let bound = self.bind(scope.owner, delivery.account_id).await?;
        let mut assembled =
            match assemble(snapshot, delivery.account_id, &deps.media, scope.owner).await {
                Ok(assembled) => assembled,
                Err(AssembleError::VariantMissing) => return Err(PublishingError::NotFound),
                Err(AssembleError::MediaMissing(ids)) => {
                    return Err(PublishingError::ValidationFailed(missing_media(
                        snapshot.variant_for(delivery.account_id),
                        &ids,
                    )));
                }
                Err(AssembleError::Data(error)) => return Err(error.into()),
            };
        let mut violations = Vec::new();
        let before = assembled.variant.clone();
        if delivery.operation == Operation::Direct
            && let Err(entry) = direct::take_audience(&mut assembled.variant)
        {
            violations.push(direct::audience_violation(&before, &entry));
        }
        let (found, _) = validate_with_agent(
            &bound,
            &assembled.variant,
            &assembled.assets,
            Schedule::Now,
            deps.clock.now(),
            Some(delivery.id),
        )
        .await;
        violations.extend(found);
        if violations.is_empty() {
            Ok(())
        } else {
            Err(PublishingError::ValidationFailed(violations))
        }
    }

    /// The accounts of `job` whose agents hold a natively scheduled post until its time, for a
    /// job that schedules natively; empty otherwise.
    async fn native_targets(
        &self,
        scope: &OwnerScope,
        job: &PublishJob,
    ) -> Result<Vec<AccountId>, PublishingError> {
        if !job.native_schedule || job.dry_run {
            return Ok(Vec::new());
        }
        let deliveries = {
            let mut conn = self.deps.pool.acquire().await?;
            DeliveryRepo::list_for_job(&mut conn, scope, job.id).await?
        };
        let mut accounts = Vec::new();
        for account in deliveries.iter().map(|d| d.account_id) {
            if accounts.contains(&account) {
                continue;
            }
            let native = self
                .deps
                .accounts
                .bound_client(scope.owner, account)
                .await
                .is_ok_and(|bound| bound.descriptor.supports_native_schedule());
            if native {
                accounts.push(account);
            }
        }
        Ok(accounts)
    }

    /// Moves a natively scheduled upload to `at` through its agent, then records the new time
    /// in its own transaction under the delivery's fence. `false` when the agent cannot or did
    /// not move it, or the delivery changed meanwhile.
    async fn move_native(
        &self,
        owner: postit_core::UserId,
        delivery: &Delivery,
        at: DateTime<Utc>,
    ) -> Result<bool, PublishingError> {
        let deps = &self.deps;
        let Ok(bound) = deps.accounts.bound_client(owner, delivery.account_id).await else {
            return Ok(false);
        };
        let Some(scheduler) = bound.client.native_scheduler() else {
            return Ok(false);
        };
        let moved = match scheduler
            .reschedule(&bound.account, &receipt_of(delivery), at)
            .await
        {
            Ok(receipt) => receipt.remote_publish_at.unwrap_or(at),
            Err(error) => {
                tracing::warn!(
                    delivery = %delivery.id,
                    class = ?error.retry_class(),
                    "the platform did not move a natively scheduled upload"
                );
                return Ok(false);
            }
        };
        let mut tx = deps.pool.begin().await?;
        let written = DeliveryRepo::set_remote_publish_at(
            &mut tx,
            Fence {
                id: delivery.id,
                dispatch_gen: delivery.dispatch_gen,
                expected: DeliveryState::Processing,
            },
            moved,
            deps.clock.now(),
        )
        .await?;
        if written.is_none() {
            return Ok(false);
        }
        // The waiting poll is due at the old time. Queue the chain's current step at the new
        // one too: whichever runs first takes the step and the other exits, so an upload moved
        // earlier is seen going live on time.
        if let Some(target) = DeliveryRepo::check_target(&mut tx, delivery.id).await? {
            let poll = PollDeliveryStatus {
                delivery: delivery.id.as_uuid(),
                dispatch_gen: delivery.dispatch_gen,
                poll: target.check_seq,
            };
            deps.queue.enqueue_in(&mut tx, &poll, Some(moved)).await?;
        }
        tx.commit().await?;
        Ok(true)
    }

    /// Deletes a natively scheduled upload through its agent, then cancels the delivery in its
    /// own transaction under its fence, and files it in `report`. A failure is this delivery's
    /// alone: it is filed as not cancelable and the caller goes on with the next one. (When
    /// the platform delete landed but the cancel could not be written, the delivery stays
    /// `processing` and its poll finds the upload gone.)
    async fn cancel_native(
        &self,
        scope: &OwnerScope,
        job: &PublishJob,
        delivery: &Delivery,
        report: &mut CancelReport,
    ) {
        match self
            .delete_native(scope.owner, Some(scope.actor), job, delivery)
            .await
        {
            Ok(NativeDelete::Canceled) => report.canceled.push(delivery.id),
            Ok(NativeDelete::Kept | NativeDelete::Transient) => {
                report.not_cancelable.push(delivery.id);
            }
            Err(_) => {
                tracing::warn!(
                    delivery = %delivery.id,
                    "could not record the cancel of a natively scheduled upload"
                );
                report.not_cancelable.push(delivery.id);
            }
        }
    }

    /// Deletes the natively scheduled upload `delivery` of `owner` through its agent, with no
    /// connection held, then cancels the delivery in its own transaction under its fence
    /// (`actor` is `None` for a system cancel). See [`NativeDelete`] for what it reports.
    pub(crate) async fn delete_native(
        &self,
        owner: UserId,
        actor: Option<UserId>,
        job: &PublishJob,
        delivery: &Delivery,
    ) -> Result<NativeDelete, PublishingError> {
        let deps = &self.deps;
        let bound = match deps.accounts.bound_client(owner, delivery.account_id).await {
            Ok(bound) => bound,
            // A database failure says nothing about the upload: try again later.
            Err(AccountError::Data(_)) => return Ok(NativeDelete::Transient),
            // Disconnected, switched off, or no longer in this build: nothing can delete it.
            Err(_) => return Ok(NativeDelete::Kept),
        };
        let Some(scheduler) = bound.client.native_scheduler() else {
            return Ok(NativeDelete::Kept);
        };
        if let Err(error) = scheduler
            .delete(&bound.account, &receipt_of(delivery))
            .await
        {
            let class = error.retry_class();
            tracing::warn!(
                delivery = %delivery.id,
                class = class.as_str(),
                "the platform did not delete a natively scheduled upload"
            );
            return Ok(match class {
                RetryClass::Retryable
                | RetryClass::RetryAfter(_)
                | RetryClass::QuotaExceeded
                | RetryClass::Ambiguous => NativeDelete::Transient,
                RetryClass::Permanent | RetryClass::NeedsReconnect | RetryClass::Canceled => {
                    NativeDelete::Kept
                }
            });
        }
        let mut tx = deps.pool.begin().await?;
        let applied = DeliveryRepo::apply(
            &mut tx,
            Fence {
                id: delivery.id,
                dispatch_gen: delivery.dispatch_gen,
                expected: DeliveryState::Processing,
            },
            DeliveryEvent::Cancel,
            TransitionData {
                actor,
                ..TransitionData::default()
            },
            deps.clock.now(),
        )
        .await?;
        let outcome = match applied {
            Applied::Done { job: change, .. } => {
                self.job_partial(&mut tx, job, owner, change).await?;
                NativeDelete::Canceled
            }
            Applied::Stale => NativeDelete::Kept,
        };
        tx.commit().await?;
        Ok(outcome)
    }

    /// Deletes every natively scheduled upload of `owner` (of `account` alone when given)
    /// through its agent and cancels it, one at a time with no connection held across a
    /// platform call, and counts each [`NativeDelete`] outcome.
    pub(crate) async fn delete_natives(
        &self,
        owner: UserId,
        account: Option<AccountId>,
    ) -> Result<NativeTally, PublishingError> {
        let deps = &self.deps;
        let scope = OwnerScope::own(owner);
        let natives = {
            let mut conn = deps.pool.acquire().await?;
            let deliveries =
                DeliveryRepo::native_scheduled(&mut conn, owner, account, deps.clock.now()).await?;
            let mut natives = Vec::with_capacity(deliveries.len());
            for delivery in deliveries {
                let job = JobRepo::get(&mut conn, &scope, delivery.job_id).await?;
                natives.push((job, delivery));
            }
            natives
        };
        let mut tally = NativeTally::default();
        for (job, delivery) in &natives {
            match self.delete_native(owner, None, job, delivery).await? {
                NativeDelete::Canceled => tally.deleted += 1,
                NativeDelete::Kept => tally.kept += 1,
                NativeDelete::Transient => tally.transient += 1,
            }
        }
        Ok(tally)
    }

    /// Records `job_partial` for each live job a system cancel in `results` first made
    /// `partial`, in the caller's transaction.
    pub(crate) async fn record_cancel_partials(
        &self,
        tx: &mut PgConnection,
        owner: UserId,
        results: &[CancelResult],
    ) -> Result<(), PublishingError> {
        let scope = OwnerScope::own(owner);
        for result in results {
            let Some(change) = result.change.filter(JobStatusChange::became_partial) else {
                continue;
            };
            let job = JobRepo::get(&mut *tx, &scope, result.job).await?;
            self.job_partial(tx, &job, owner, change).await?;
        }
        Ok(())
    }

    /// Records `job_partial` when `change` is the write that made a live job `partial`.
    async fn job_partial(
        &self,
        tx: &mut PgConnection,
        job: &PublishJob,
        owner: UserId,
        change: JobStatusChange,
    ) -> Result<(), PublishingError> {
        if job.dry_run || !change.became_partial() {
            return Ok(());
        }
        notices::record_job_partial(&self.deps.notifier, tx, job.id, job.post_id, owner)
            .await
            .map_err(PublishingError::from)
    }

    /// A client bound to `account` of `owner`, its errors mapped.
    pub(crate) async fn bind(
        &self,
        owner: postit_core::UserId,
        account: AccountId,
    ) -> Result<BoundClient, PublishingError> {
        self.deps
            .accounts
            .bound_client(owner, account)
            .await
            .map_err(|error| match error {
                AccountError::NotFound | AccountError::AccountDisconnected => {
                    PublishingError::NotFound
                }
                AccountError::PlatformDisabled => PublishingError::PlatformDisabled,
                AccountError::Data(error) => error.into(),
                AccountError::Scope(error) => PublishingError::Scope(error),
                _ => PublishingError::PlatformUnavailable,
            })
    }

    /// The assets among `ids` that the owner still has; validation reports the rest missing.
    async fn known_assets(
        &self,
        scope: &OwnerScope,
        ids: &[MediaAssetId],
    ) -> Result<Vec<MediaAsset>, PublishingError> {
        let mut seen = HashSet::new();
        let ids: Vec<MediaAssetId> = ids.iter().copied().filter(|id| seen.insert(*id)).collect();
        if ids.is_empty() {
            return Ok(Vec::new());
        }
        let owner = OwnerScope::own(scope.owner);
        let media = &self.deps.media;
        match media.assets(&owner, &ids).await {
            Ok(assets) => return Ok(assets),
            Err(MediaServiceError::NotFound) => {}
            Err(other) => return Err(media_error(other)),
        }
        let mut found = Vec::with_capacity(ids.len());
        for id in ids {
            match media.assets(&owner, &[id]).await {
                Ok(assets) => found.extend(assets),
                Err(MediaServiceError::NotFound) => {}
                Err(other) => return Err(media_error(other)),
            }
        }
        Ok(found)
    }

    /// Records an audit event by the caller, carrying IDs and counts only.
    pub(crate) async fn audit(
        &self,
        tx: &mut PgConnection,
        kind: AuditEventKind,
        scope: &OwnerScope,
        audit: AuditContext,
        details: &[(&str, Value)],
    ) -> Result<(), PublishingError> {
        let mut event = AuditEvent::new(kind)
            .actor(scope.actor)
            .owner(scope.owner)
            .context(audit);
        for (key, value) in details {
            event = event
                .detail(key, value.clone())
                .map_err(|error| PublishingError::Corrupt(error.to_string()))?;
        }
        AuditLog::record(tx, AuditEventId::from(self.deps.ids.generate()), event).await?;
        Ok(())
    }
}

/// The rules on the target list itself: at least one account, and none named twice (each
/// repeat reported once, with its `account_id`).
pub(crate) fn target_list_violations(targets: &[AccountId]) -> Vec<Violation> {
    if targets.is_empty() {
        return vec![Violation::new(ViolationCode::TargetsRequired).at("targets")];
    }
    let mut seen = std::collections::BTreeSet::new();
    let mut reported = std::collections::BTreeSet::new();
    targets
        .iter()
        .filter(|account| !seen.insert(**account) && reported.insert(**account))
        .map(|account| {
            Violation::new(ViolationCode::TargetDuplicate)
                .param("account_id", account.to_string())
                .at("targets")
        })
        .collect()
}

/// When a job runs: `None` for now, `Some(at)` for a time ahead. A time up to a minute in the
/// past is now; an earlier one is a `schedule_in_past` violation.
pub(crate) fn due_time(
    at: Option<DateTime<Utc>>,
    now: DateTime<Utc>,
) -> Result<Option<DateTime<Utc>>, PublishingError> {
    let Some(at) = at else {
        return Ok(None);
    };
    if at > now {
        return Ok(Some(at));
    }
    let earliest = now.checked_sub_signed(SCHEDULE_GRACE).unwrap_or(now);
    if at < earliest {
        return Err(PublishingError::ValidationFailed(vec![
            Violation::new(ViolationCode::ScheduleInPast).at("schedule"),
        ]));
    }
    Ok(None)
}

/// The receipt an agent's `NativeScheduler` reads for `delivery`.
fn receipt_of(delivery: &Delivery) -> PublishReceipt {
    PublishReceipt {
        remote_id: delivery.remote_id.clone(),
        remote_url: delivery
            .remote_url
            .as_deref()
            .and_then(|url| url::Url::parse(url).ok()),
        container_ref: None,
        remote_publish_at: delivery.remote_publish_at,
    }
}

/// Runs core `validate_target` (and its notices) followed by the agent's own `validate`, merging
/// the two so an agent check that refines or repeats a core `(code, path, message_key)`
/// replaces it instead of showing a duplicate violation.
pub(crate) async fn validate_with_agent(
    bound: &BoundClient,
    variant: &Variant,
    assets: &[MediaAsset],
    schedule: Schedule,
    now: DateTime<Utc>,
    delivery: Option<DeliveryId>,
) -> (Vec<Violation>, Vec<postit_core::PostNotice>) {
    let descriptor = &bound.descriptor;
    let (mut violations, notices) = validate_target_with_notices(&ValidationInput {
        descriptor,
        options_schema: &descriptor.options_schema,
        variant,
        media: assets,
        schedule,
        now,
    });
    match bound
        .client
        .validate(variant, assets, &descriptor.formats)
        .await
    {
        Ok(found) | Err(postit_core::AgentError::Validation(found)) => {
            merge_violations(&mut violations, found);
        }
        Err(error) => {
            if let Some(delivery) = delivery {
                tracing::warn!(
                    %delivery,
                    class = ?error.retry_class(),
                    "the agent's validation could not run; continuing without it"
                );
            } else {
                tracing::warn!(
                    class = ?error.retry_class(),
                    "the agent's validation could not run; creating without it"
                );
            }
        }
    }
    (violations, notices)
}

/// The `message.key` of an `agent_rule` violation, if present.
fn rule_key(violation: &Violation) -> Option<&str> {
    violation
        .params
        .get("message")
        .and_then(|message| message.get("key"))
        .and_then(Value::as_str)
}

/// Merges `extra` (agent-reported) violations into `base` (core-reported) violations,
/// replacing any existing entry with the same `(code, path, message.key)` instead of
/// duplicating it. When `params` match and the replacement carries no `fix`, the existing
/// `fix` is preserved. Each core entry is replaced at most once, so two agent violations that
/// share a code and path are both kept.
pub fn merge_violations(base: &mut Vec<Violation>, extra: Vec<Violation>) {
    // The core entries no agent violation has replaced yet.
    let mut open: Vec<usize> = (0..base.len()).collect();
    for mut violation in extra {
        let same = open.iter().position(|&i| {
            base[i].code == violation.code
                && base[i].path == violation.path
                && rule_key(&base[i]) == rule_key(&violation)
        });
        if let Some(found) = same {
            let existing = &mut base[open.remove(found)];
            if violation.fix.is_none() && existing.params == violation.params {
                violation.fix = existing.fix.take();
            }
            *existing = violation;
        } else {
            base.push(violation);
        }
    }
}

/// A stored override as core reads it: its patch with its options beside it.
fn override_of(row: PostOverrideRow) -> Result<PostOverride, PublishingError> {
    let mut over: PostOverride =
        serde_json::from_value(row.patch).map_err(|_| corrupt("post_override_invalid"))?;
    if let Value::Object(options) = row.options {
        over.options = options;
    }
    Ok(over)
}

/// `violations` with the account they are about, as an `account_id` parameter.
pub(crate) fn tagged(violations: Vec<Violation>, account: AccountId) -> Vec<Violation> {
    violations
        .into_iter()
        .map(|violation| violation.param("account_id", account.to_string()))
        .collect()
}

/// One `media_missing` violation per missing asset, at its place in the variant (`media[i]`
/// or `email.blocks[i]`).
pub(crate) fn missing_media(variant: Option<&Variant>, ids: &[MediaAssetId]) -> Vec<Violation> {
    if ids.is_empty() {
        return vec![Violation::new(ViolationCode::MediaMissing)];
    }
    ids.iter()
        .map(|id| {
            let violation = Violation::new(ViolationCode::MediaMissing).param("id", id.to_string());
            match variant.and_then(|variant| variant.media_path(*id)) {
                Some(path) => violation.at(path),
                None => violation,
            }
        })
        .collect()
}

fn corrupt(code: &str) -> PublishingError {
    PublishingError::Corrupt(code.to_owned())
}

fn media_error(error: MediaServiceError) -> PublishingError {
    match error {
        MediaServiceError::Data(error) => error.into(),
        other => PublishingError::Corrupt(other.to_string()),
    }
}

#[cfg(test)]
#[allow(clippy::panic)]
mod tests {
    use super::*;

    #[test]
    fn a_time_up_to_a_minute_past_is_now() {
        let now = Utc::now();
        assert!(matches!(due_time(None, now), Ok(None)));
        assert!(matches!(
            due_time(Some(now - TimeDelta::seconds(59)), now),
            Ok(None)
        ));
        let ahead = now + TimeDelta::minutes(5);
        assert!(matches!(due_time(Some(ahead), now), Ok(Some(at)) if at == ahead));
        let Err(PublishingError::ValidationFailed(found)) =
            due_time(Some(now - TimeDelta::seconds(61)), now)
        else {
            panic!("a time more than a minute past is a violation");
        };
        assert_eq!(found[0].code, ViolationCode::ScheduleInPast);
    }

    #[test]
    fn merge_violations_replaces_duplicates_and_keeps_distinct_agent_rules() {
        use postit_core::{Message, SuggestedFix};

        // Identical params: keeps core's suggested_fix without duplicating.
        let mut base = vec![
            Violation::new(ViolationCode::TextTooLong)
                .at("text")
                .param("max", 4_000)
                .param("actual", 4_001)
                .fix(SuggestedFix::ShortenText { max: 4_000 }),
            Violation::new(ViolationCode::EmailDocumentRequired).at("email"),
        ];
        merge_violations(
            &mut base,
            vec![
                Violation::new(ViolationCode::TextTooLong)
                    .at("text")
                    .param("max", 4_000)
                    .param("actual", 4_001),
                Violation::new(ViolationCode::EmailDocumentRequired).at("email"),
            ],
        );
        assert_eq!(base.len(), 2);
        assert!(base[0].fix.is_some());

        // Refined params (e.g. Slack escaped length): agent's actual replaces core's.
        merge_violations(
            &mut base,
            vec![
                Violation::new(ViolationCode::TextTooLong)
                    .at("text")
                    .param("max", 4_000)
                    .param("actual", 4_005),
            ],
        );
        assert_eq!(base.len(), 2);
        assert_eq!(base[0].params["actual"], 4_005);
        assert!(base[0].fix.is_none());

        // Distinct agent rules at the same path stay separate.
        merge_violations(
            &mut base,
            vec![
                Violation::agent_rule(Message::new_static("p.one", "One")).at("media"),
                Violation::agent_rule(Message::new_static("p.two", "Two")).at("media"),
            ],
        );
        assert_eq!(base.len(), 4);

        // Two agent violations with one code and path: one replaces core's, both are kept.
        let too_large = |max: u32| {
            Violation::new(ViolationCode::MediaTooLarge)
                .at("media[0]")
                .param("max_bytes", max)
        };
        let mut base = vec![too_large(50)];
        merge_violations(&mut base, vec![too_large(10), too_large(20)]);
        assert_eq!(base, vec![too_large(10), too_large(20)]);
    }
}
