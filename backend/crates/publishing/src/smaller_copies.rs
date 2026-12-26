//! Smaller-copy agreement: comparing the notices that a delivery will send smaller copies with
//! the photos the owner agreed to, and recording that agreement.

use std::collections::BTreeMap;

use postit_core::{
    AccountId, DeliveryId, DeliveryState, MediaAssetId, NoticeCode, ParkReason, PostNotice,
    PublishSnapshot, Schedule, UserId, ValidationInput, notices_for_target,
};
use postit_data::audit::{AuditContext, AuditEventKind};
use postit_data::publishing::{Delivery, DeliveryRepo, JobRepo, Operation};
use postit_data::{Capability, OwnerScope};
use serde_json::json;

use crate::error::PublishingError;
use crate::posts::{TargetReport, ValidationReport};
use crate::service::TargetCheck;
use crate::{AssembleError, PublishDelivery, PublishingService, assemble};

/// Whether `delivery` is in a state that can need a smaller-copy lookup at all: pending or
/// parked. The agreement path uses this alone: the account's effective format decides whether
/// shrinking is possible, not the delivery's operation.
fn may_need_smaller_copies_lookup(delivery: &Delivery) -> bool {
    matches!(
        delivery.state,
        DeliveryState::Pending | DeliveryState::Parked(_)
    )
}

/// Whether the DTO and preflight paths can skip `delivery`: a pending or parked non-direct
/// delivery, whose account's effective format may still turn out to allow shrinking. No direct
/// format enables shrinking today, so skipping Direct here is only a shortcut; the agreement
/// path never skips on operation.
#[must_use]
pub fn may_need_smaller_copies(delivery: &Delivery) -> bool {
    may_need_smaller_copies_lookup(delivery) && delivery.operation != Operation::Direct
}

/// The photo a notice is about, when the notice says it will be sent as a smaller copy.
pub(crate) fn notice_media_id(notice: &PostNotice) -> Option<MediaAssetId> {
    if notice.code != NoticeCode::ImageWillShrink {
        return None;
    }
    notice
        .params
        .get("media_id")?
        .as_str()?
        .parse::<uuid::Uuid>()
        .ok()
        .map(MediaAssetId::from_uuid)
}

/// The photos among `notices` that would be sent as a smaller copy.
pub(crate) fn required_photos(notices: &[PostNotice]) -> Vec<MediaAssetId> {
    let mut photos = Vec::new();
    for notice in notices {
        if let Some(id) = notice_media_id(notice)
            && !photos.contains(&id)
        {
            photos.push(id);
        }
    }
    photos
}

/// The notices that would send a photo smaller than the owner agreed to.
pub(crate) fn unagreed<'a>(
    notices: &'a [PostNotice],
    agreed: &[MediaAssetId],
) -> Vec<&'a PostNotice> {
    notices
        .iter()
        .filter(|notice| notice_media_id(notice).is_some_and(|id| !agreed.contains(&id)))
        .collect()
}

/// Whether any notice needs a photo the owner has not agreed to.
pub(crate) fn needs_agreement(notices: &[PostNotice], agreed: &[MediaAssetId]) -> bool {
    !unagreed(notices, agreed).is_empty()
}

/// The photos listed in a publish request for `account` that actually need a smaller copy;
/// a listed photo that needs none is ignored.
pub(crate) fn listed_for_account(
    notices: &[PostNotice],
    listed: &[(AccountId, MediaAssetId)],
    account: AccountId,
) -> Vec<MediaAssetId> {
    let required = required_photos(notices);
    let mut agreed = Vec::new();
    for &(listed_account, photo) in listed {
        if listed_account == account && required.contains(&photo) && !agreed.contains(&photo) {
            agreed.push(photo);
        }
    }
    agreed
}

/// Whether `account` has a notice whose photo is not in `listed`.
pub(crate) fn unconfirmed(
    notices: &[PostNotice],
    listed: &[(AccountId, MediaAssetId)],
    account: AccountId,
) -> bool {
    let agreed = listed_for_account(notices, listed, account);
    needs_agreement(notices, &agreed)
}

/// The per-account photos agreed to in a publish request, or the fresh check when a live
/// publish leaves one of its notices unlisted. A dry run needs no list.
pub(crate) fn agreements_for_checks(
    checks: &[TargetCheck],
    listed: &[(AccountId, MediaAssetId)],
    dry_run: bool,
) -> Result<BTreeMap<AccountId, Vec<MediaAssetId>>, ValidationReport> {
    if !dry_run
        && checks
            .iter()
            .any(|check| unconfirmed(&check.notices, listed, check.account))
    {
        return Err(ValidationReport {
            targets: checks
                .iter()
                .map(|check| TargetReport {
                    account_id: check.account,
                    format: check.format,
                    violations: check.violations.clone(),
                    notices: check.notices.clone(),
                })
                .collect(),
            violations: Vec::new(),
        });
    }
    Ok(checks
        .iter()
        .map(|check| {
            let agreed = if dry_run {
                Vec::new()
            } else {
                listed_for_account(&check.notices, listed, check.account)
            };
            (check.account, agreed)
        })
        .collect())
}

impl PublishingService {
    /// The notices on `delivery` that would send a photo as a smaller copy without the owner's
    /// agreement, for a pending or parked non-direct delivery. Empty for any other delivery,
    /// and best effort for the DTO: a missing snapshot or an unavailable account leaves the
    /// list empty.
    pub async fn smaller_copies_for(
        &self,
        scope: &OwnerScope,
        delivery: &Delivery,
    ) -> Vec<PostNotice> {
        if !may_need_smaller_copies(delivery) {
            return Vec::new();
        }
        let snapshot = {
            let Ok(mut conn) = self.deps.pool.acquire().await else {
                return Vec::new();
            };
            // A test run sends nothing, so it never needs an agreement.
            match JobRepo::summary(&mut conn, scope, delivery.job_id).await {
                Ok(summary) if !summary.job.dry_run => {}
                _ => return Vec::new(),
            }
            let Ok(snapshot) = JobRepo::snapshot(&mut conn, delivery.job_id).await else {
                return Vec::new();
            };
            snapshot
        };
        self.smaller_copies_for_snapshot(scope, &snapshot, delivery)
            .await
    }

    /// [`Self::smaller_copies_for`] against a snapshot the caller already loaded, for a job's
    /// deliveries. Best effort: a missing media asset or unavailable account leaves the list
    /// empty.
    pub async fn smaller_copies_for_snapshot(
        &self,
        scope: &OwnerScope,
        snapshot: &PublishSnapshot,
        delivery: &Delivery,
    ) -> Vec<PostNotice> {
        if !may_need_smaller_copies(delivery) {
            return Vec::new();
        }
        let Ok(mut notices) =
            notices_with_snapshot(self, scope.owner, delivery.account_id, snapshot).await
        else {
            return Vec::new();
        };
        notices.retain(|notice| {
            notice_media_id(notice).is_some_and(|id| !delivery.smaller_copies_agreed.contains(&id))
        });
        notices
    }

    /// Records that the caller agreed to send `photos` as smaller copies on `delivery`: a
    /// `pending` delivery keeps its due time, and one parked as `smaller_copy_not_agreed` goes
    /// out at once. Photos that do not need a smaller copy are ignored. Needs `publish` and
    /// `confirm`.
    ///
    /// # Errors
    ///
    /// [`PublishingError::ConfirmationRequired`], [`PublishingError::Scope`],
    /// [`PublishingError::NotFound`], [`PublishingError::NotRetryable`] in a state that cannot
    /// agree, and data, queue, or audit failures.
    pub async fn agree_smaller_copies(
        &self,
        scope: &OwnerScope,
        delivery: DeliveryId,
        photos: &[MediaAssetId],
        confirm: bool,
        audit: AuditContext,
    ) -> Result<Delivery, PublishingError> {
        let deps = &self.deps;
        if !confirm {
            return Err(PublishingError::ConfirmationRequired);
        }
        scope.require(Capability::Publish)?;
        let found = {
            let mut conn = deps.pool.acquire().await?;
            DeliveryRepo::get(&mut conn, scope, delivery).await?
        };
        if !matches!(
            found.state,
            DeliveryState::Pending | DeliveryState::Parked(ParkReason::SmallerCopyNotAgreed)
        ) {
            return Err(PublishingError::NotRetryable);
        }
        let notices = notices_for_agreement(self, scope, &found).await?;
        let required = required_photos(&notices);
        let accepted: Vec<MediaAssetId> = photos
            .iter()
            .copied()
            .filter(|photo| required.contains(photo))
            .collect();
        let now = deps.clock.now();
        let mut tx = deps.pool.begin().await?;
        let (updated, dispatch) =
            DeliveryRepo::agree_smaller_copies(&mut tx, scope, delivery, &accepted, now)
                .await
                .map_err(agree_error)?;
        if let Some(dispatch) = dispatch {
            deps.queue
                .enqueue_in(
                    &mut tx,
                    &PublishDelivery::from(dispatch),
                    Some(dispatch.run_at),
                )
                .await?;
        }
        self.audit(
            &mut tx,
            AuditEventKind::DeliveryRetried,
            scope,
            audit,
            &[
                ("delivery_id", json!(delivery.to_string())),
                ("job_id", json!(found.job_id.to_string())),
                ("account_id", json!(found.account_id.to_string())),
                ("smaller_copies", json!(accepted.len())),
            ],
        )
        .await?;
        tx.commit().await?;
        Ok(updated)
    }
}

/// The fresh notices of `delivery` against the account's effective format, propagating any
/// failure so an agreement is never recorded from a lookup that did not finish.
async fn notices_for_agreement(
    service: &PublishingService,
    scope: &OwnerScope,
    delivery: &Delivery,
) -> Result<Vec<PostNotice>, PublishingError> {
    if !may_need_smaller_copies_lookup(delivery) {
        return Ok(Vec::new());
    }
    let snapshot = {
        let mut conn = service.deps.pool.acquire().await?;
        JobRepo::snapshot(&mut conn, delivery.job_id).await?
    };
    notices_with_snapshot(service, scope.owner, delivery.account_id, &snapshot).await
}

/// The fresh notices of `account_id` against `snapshot` and the account's effective format,
/// without filtering by the agreement.
async fn notices_with_snapshot(
    service: &PublishingService,
    owner: UserId,
    account_id: AccountId,
    snapshot: &PublishSnapshot,
) -> Result<Vec<PostNotice>, PublishingError> {
    let deps = &service.deps;
    let bound = service.bind(owner, account_id).await?;
    let descriptor = &bound.descriptor;
    if !descriptor
        .formats
        .iter()
        .any(|format| format.media.shrink_images)
    {
        return Ok(Vec::new());
    }
    let assembled = assemble(snapshot, account_id, &deps.media, owner)
        .await
        .map_err(|error| match error {
            AssembleError::VariantMissing => PublishingError::NotFound,
            AssembleError::MediaMissing(ids) => PublishingError::ValidationFailed(
                crate::service::missing_media(snapshot.variant_for(account_id), &ids),
            ),
            AssembleError::Data(error) => error.into(),
        })?;
    Ok(notices_for_target(&ValidationInput {
        descriptor,
        options_schema: &descriptor.options_schema,
        variant: &assembled.variant,
        media: &assembled.assets,
        schedule: Schedule::Now,
        now: deps.clock.now(),
    }))
}

/// The fresh notices on one delivery that still need the owner's agreement, for the preflight
/// question. Any lookup failure is returned so the caller can leave the delivery unasked.
pub(crate) async fn question_notices(
    service: &PublishingService,
    owner: UserId,
    account_id: AccountId,
    snapshot: &PublishSnapshot,
    agreed: &[MediaAssetId],
) -> Result<Vec<PostNotice>, PublishingError> {
    let mut notices = notices_with_snapshot(service, owner, account_id, snapshot).await?;
    notices.retain(|notice| notice_media_id(notice).is_some_and(|id| !agreed.contains(&id)));
    Ok(notices)
}

/// Maps a repository agreement failure.
fn agree_error(error: postit_data::DataError) -> PublishingError {
    match error {
        postit_data::DataError::Conflict(code)
            if matches!(code.as_str(), "transition_not_allowed" | "delivery_changed") =>
        {
            PublishingError::NotRetryable
        }
        other => other.into(),
    }
}
