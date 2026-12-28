import 'package:material_ui/material_ui.dart';
import 'package:postit/api/exports.dart';
import 'package:postit/l10n/gen/app_localizations.dart';
import 'package:postit/ui/format.dart';
import 'package:postit/ui/widgets/status_badge.dart';

/// What a user can do to a delivery in its state.
class DeliveryActionsModel {
  const DeliveryActionsModel({
    required this.cancel,
    required this.retry,
    required this.agree,
    required this.resolve,
    required this.acknowledgeUnknown,
  });

  final bool cancel;
  final bool retry;
  final bool agree;
  final bool resolve;

  /// The post may already be live: a retry then needs a second, explicit tick.
  final bool acknowledgeUnknown;
}

/// A delivery with nothing left to happen to it: it is not worth polling for.
bool isTerminalDelivery(DeliveryStateDto state) => switch (state) {
  DeliveryStateDto.published ||
  DeliveryStateDto.failed ||
  DeliveryStateDto.deadLetter ||
  DeliveryStateDto.canceled ||
  DeliveryStateDto.simulated => true,
  _ => false,
};

/// What a user can do to a delivery in this state: cancel while it has not finished (never
/// while its outcome is unknown: resolve that instead), retry a failure, and mark by hand a
/// delivery whose outcome nobody knows.
DeliveryActionsModel actionsForDelivery(DeliveryDto delivery) {
  final state = delivery.state;
  final parked = state == DeliveryStateDto.parked;
  final unresolvable = parked && delivery.parkedReason == ParkReason.outcomeUnresolvable;
  final smallerCopyParked = parked && delivery.parkedReason == ParkReason.smallerCopyNotAgreed;
  return DeliveryActionsModel(
    cancel:
        state == DeliveryStateDto.pending ||
        state == DeliveryStateDto.parked ||
        state == DeliveryStateDto.claimed ||
        state == DeliveryStateDto.inFlight ||
        state == DeliveryStateDto.processing,
    retry:
        (state == DeliveryStateDto.deadLetter ||
            state == DeliveryStateDto.failed ||
            state == DeliveryStateDto.parked ||
            state == DeliveryStateDto.outcomeUnknown) &&
        !smallerCopyParked,
    agree: smallerCopyParked || (state == DeliveryStateDto.pending && delivery.smallerCopies.isNotEmpty),
    resolve: state == DeliveryStateDto.outcomeUnknown || unresolvable || state == DeliveryStateDto.deadLetter,
    acknowledgeUnknown: state == DeliveryStateDto.outcomeUnknown || unresolvable,
  );
}

/// What a cancel report says, line by line: how many were canceled, how many stop at their next
/// safe point (and may still go out), and for each that could not be canceled, why.
List<String> cancelSummaryLines(BuildContext context, CancelReportDto report, List<DeliveryDto> deliveries) {
  final l = AppLocalizations.of(context);
  final lines = <String>[];
  if (report.canceled.isNotEmpty) lines.add(l.cancel_canceled(report.canceled.length));
  if (report.requested.isNotEmpty) lines.add(l.cancel_requested(report.requested.length));
  for (final id in report.notCancelable) {
    DeliveryDto? delivery;
    for (final candidate in deliveries) {
      if (candidate.id == id) {
        delivery = candidate;
        break;
      }
    }
    final reason = delivery == null
        ? 'finished'
        : delivery.state == DeliveryStateDto.outcomeUnknown
        ? 'unknown'
        : delivery.state == DeliveryStateDto.processing && delivery.remotePublishAt != null
        ? 'held'
        : delivery.state == DeliveryStateDto.processing
        ? 'processing'
        : 'finished';
    lines.add(switch (reason) {
      'unknown' => l.cancel_not_unknown,
      'held' => l.cancel_not_held,
      'processing' => l.cancel_not_processing,
      _ => l.cancel_not_finished,
    });
  }
  return lines;
}

PostitStatusTone jobStatusTone(JobStatus status) => switch (status) {
  JobStatus.scheduled => PostitStatusTone.scheduled,
  JobStatus.publishing => PostitStatusTone.publishing,
  JobStatus.published => PostitStatusTone.success,
  JobStatus.partial => PostitStatusTone.warning,
  JobStatus.failed => PostitStatusTone.danger,
  _ => PostitStatusTone.muted,
};

String jobStatusLabel(BuildContext context, JobStatus status) {
  final l = AppLocalizations.of(context);
  final value = switch (status) {
    JobStatusKnown(:final value) => value,
    JobStatusUnknown() => null,
  };
  return switch (value) {
    JobStatusValue.scheduled => l.job_status_scheduled,
    JobStatusValue.publishing => l.job_status_publishing,
    JobStatusValue.published => l.job_status_published,
    JobStatusValue.canceled => l.job_status_canceled,
    JobStatusValue.failed => l.job_status_failed,
    JobStatusValue.partial => l.job_status_partial,
    null => l.job_status_unknown,
  };
}

PostitStatusTone deliveryStateTone(DeliveryStateDto state) => switch (state) {
  DeliveryStateDto.pending || DeliveryStateDto.claimed => PostitStatusTone.draft,
  DeliveryStateDto.inFlight || DeliveryStateDto.processing => PostitStatusTone.publishing,
  DeliveryStateDto.outcomeUnknown || DeliveryStateDto.parked => PostitStatusTone.warning,
  DeliveryStateDto.published || DeliveryStateDto.simulated => PostitStatusTone.success,
  DeliveryStateDto.failed || DeliveryStateDto.deadLetter => PostitStatusTone.danger,
  _ => PostitStatusTone.muted,
};

String deliveryStateLabel(BuildContext context, DeliveryStateDto state) {
  final l = AppLocalizations.of(context);
  final value = switch (state) {
    DeliveryStateDtoKnown(:final value) => value,
    DeliveryStateDtoUnknown() => null,
  };
  return switch (value) {
    DeliveryStateDtoValue.pending => l.delivery_state_pending,
    DeliveryStateDtoValue.claimed => l.delivery_state_claimed,
    DeliveryStateDtoValue.inFlight => l.delivery_state_in_flight,
    DeliveryStateDtoValue.processing => l.delivery_state_processing,
    DeliveryStateDtoValue.outcomeUnknown => l.delivery_state_outcome_unknown,
    DeliveryStateDtoValue.parked => l.delivery_state_parked,
    DeliveryStateDtoValue.published => l.delivery_state_published,
    DeliveryStateDtoValue.failed => l.delivery_state_failed,
    DeliveryStateDtoValue.deadLetter => l.delivery_state_dead_letter,
    DeliveryStateDtoValue.canceled => l.delivery_state_canceled,
    DeliveryStateDtoValue.simulated => l.delivery_state_simulated,
    null => l.delivery_state_unknown,
  };
}

String parkReasonLabel(BuildContext context, ParkReason reason) {
  final l = AppLocalizations.of(context);
  final value = switch (reason) {
    ParkReasonKnown(:final value) => value,
    ParkReasonUnknown() => null,
  };
  return switch (value) {
    ParkReasonValue.ownerDisabled => l.park_reason_owner_disabled,
    ParkReasonValue.accountNeedsReconnect => l.park_reason_account_needs_reconnect,
    ParkReasonValue.platformUnavailable => l.park_reason_platform_unavailable,
    ParkReasonValue.platformDisabled => l.park_reason_platform_disabled,
    ParkReasonValue.livePublishDisabled => l.park_reason_live_publish_disabled,
    ParkReasonValue.quotaExceeded => l.park_reason_quota_exceeded,
    ParkReasonValue.smallerCopyNotAgreed => l.park_reason_smaller_copy_not_agreed,
    ParkReasonValue.outcomeUnresolvable => l.park_reason_outcome_unresolvable,
    null => l.park_reason_unknown,
  };
}

/// What happens next for a parked delivery: when it resumes, or why it waits for a person.
String? parkHintFor(BuildContext context, DeliveryDto delivery, {required String zone}) {
  final reason = delivery.parkedReason;
  if (reason == null) return null;
  final l = AppLocalizations.of(context);
  if (delivery.resumesAt case final resumesAt?) {
    return l.park_hint_resumes(formatDateTime(context, resumesAt, zone: zone));
  }
  final value = switch (reason) {
    ParkReasonKnown(:final value) => value,
    ParkReasonUnknown() => null,
  };
  return switch (value) {
    ParkReasonValue.ownerDisabled => l.park_hint_owner_disabled,
    ParkReasonValue.accountNeedsReconnect => l.park_hint_account_needs_reconnect,
    ParkReasonValue.platformUnavailable => l.park_hint_platform_unavailable,
    ParkReasonValue.platformDisabled => l.park_hint_platform_disabled,
    ParkReasonValue.livePublishDisabled => l.park_hint_live_publish_disabled,
    ParkReasonValue.quotaExceeded => l.park_hint_quota_exceeded,
    ParkReasonValue.smallerCopyNotAgreed => l.park_hint_smaller_copy_not_agreed,
    ParkReasonValue.outcomeUnresolvable => l.park_hint_outcome_unresolvable,
    null => null,
  };
}

/// The localized label of an engine error class, with a fallback for classes this build does not know.
String errorClassLabel(BuildContext context, String errorClass) {
  final l = AppLocalizations.of(context);
  return switch (errorClass) {
    'retryable' => l.error_class_retryable,
    'retry_after' => l.error_class_retry_after,
    'permanent' => l.error_class_permanent,
    'needs_reconnect' => l.error_class_needs_reconnect,
    'quota_exceeded' => l.error_class_quota_exceeded,
    'ambiguous' => l.error_class_ambiguous,
    'canceled' => l.error_class_canceled,
    _ => l.error_class_unknown,
  };
}
