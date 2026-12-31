import 'package:flutter/widgets.dart';
import 'package:postit/api/exports.dart';
import 'package:postit/l10n/gen/app_localizations.dart';
import 'package:postit/ui/widgets/status_badge.dart';

String statusLabel(BuildContext context, StatusDto s) {
  final l = AppLocalizations.of(context);
  return switch (s) {
    StatusDto.pending => l.user_status_pending,
    StatusDto.active => l.user_status_active,
    StatusDto.disabled => l.user_status_disabled,
    StatusDto.deleting => l.user_status_deleting,
    _ => l.user_status_unknown,
  };
}

String accountStatusLabel(BuildContext context, AccountStatusDto s) {
  final l = AppLocalizations.of(context);
  return switch (s) {
    AccountStatusDto.active => l.account_status_active,
    AccountStatusDto.needsReconnect => l.account_status_needs_reconnect,
    AccountStatusDto.revoked => l.account_status_revoked,
    AccountStatusDto.disconnected => l.account_status_disconnected,
    _ => l.account_status_unknown,
  };
}

String notificationKindLabel(BuildContext context, NotificationKind kind) {
  final l = AppLocalizations.of(context);
  return switch (kind) {
    NotificationKind.deliveryDeadLettered => l.notification_kind_delivery_dead_lettered,
    NotificationKind.deliveryFailed => l.notification_kind_delivery_failed,
    NotificationKind.deliveryOutcomeUnknown => l.notification_kind_delivery_outcome_unknown,
    NotificationKind.deliveryParked => l.notification_kind_delivery_parked,
    NotificationKind.smallerCopyQuestion => l.notification_kind_smaller_copy_question,
    NotificationKind.deliveryStale => l.notification_kind_delivery_stale,
    NotificationKind.jobPartial => l.notification_kind_job_partial,
    NotificationKind.accountNeedsReconnect => l.notification_kind_account_needs_reconnect,
    NotificationKind.accountRevokedByPlatform => l.notification_kind_account_revoked_by_platform,
    NotificationKind.reconnectByPassed => l.notification_kind_reconnect_by_passed,
    NotificationKind.recurrenceSkipped => l.notification_kind_recurrence_skipped,
    NotificationKind.deliveryPublished => l.notification_kind_delivery_published,
    NotificationKind.reconnectReminder => l.notification_kind_reconnect_reminder,
    NotificationKind.delegationChanged => l.notification_kind_delegation_changed,
    NotificationKind.newComments => l.notification_kind_new_comments,
    NotificationKind.userPending => l.notification_kind_user_pending,
    _ => kind.toJson(),
  };
}

String roleLabel(BuildContext context, RoleDto r) {
  final l = AppLocalizations.of(context);
  return r == RoleDto.admin ? l.role_admin : l.role_member;
}

/// The badge tone for an account's status.
PostitStatusTone accountStatusTone(AccountStatusDto status) => switch (status) {
  AccountStatusDto.active => PostitStatusTone.success,
  AccountStatusDto.needsReconnect || AccountStatusDto.revoked => PostitStatusTone.warning,
  _ => PostitStatusTone.muted,
};

String postStatusLabel(BuildContext context, PostStatusDto status) {
  final l = AppLocalizations.of(context);
  return switch (status) {
    PostStatusDto.draft => l.post_status_draft,
    PostStatusDto.scheduled => l.post_status_scheduled,
    PostStatusDto.publishing => l.post_status_publishing,
    PostStatusDto.published => l.post_status_published,
    PostStatusDto.partial => l.post_status_partial,
    PostStatusDto.failed => l.post_status_failed,
    PostStatusDto.canceled => l.post_status_canceled,
    _ => l.post_status_unknown,
  };
}

PostitStatusTone postStatusTone(PostStatusDto status) => switch (status) {
  PostStatusDto.draft => PostitStatusTone.draft,
  PostStatusDto.scheduled => PostitStatusTone.scheduled,
  PostStatusDto.publishing => PostitStatusTone.publishing,
  PostStatusDto.published => PostitStatusTone.success,
  PostStatusDto.partial => PostitStatusTone.warning,
  PostStatusDto.failed => PostitStatusTone.danger,
  _ => PostitStatusTone.muted,
};

String contactStatusLabel(BuildContext context, ContactStatusDto status) {
  final l = AppLocalizations.of(context);
  return switch (status) {
    ContactStatusDto.subscribed => l.contact_status_subscribed,
    ContactStatusDto.unsubscribed => l.contact_status_unsubscribed,
    ContactStatusDto.bounced => l.contact_status_bounced,
    ContactStatusDto.complained => l.contact_status_complained,
    _ => l.contact_status_unknown,
  };
}

PostitStatusTone contactStatusTone(ContactStatusDto status) => switch (status) {
  ContactStatusDto.subscribed => PostitStatusTone.success,
  ContactStatusDto.unsubscribed => PostitStatusTone.muted,
  ContactStatusDto.bounced => PostitStatusTone.warning,
  ContactStatusDto.complained => PostitStatusTone.danger,
  _ => PostitStatusTone.muted,
};

String suppressionReasonLabel(BuildContext context, SuppressionReasonDto reason) {
  final l = AppLocalizations.of(context);
  return switch (reason) {
    SuppressionReasonDto.unsubscribed => l.suppression_reason_unsubscribed,
    SuppressionReasonDto.bounced => l.suppression_reason_bounced,
    SuppressionReasonDto.complained => l.suppression_reason_complained,
    SuppressionReasonDto.manual => l.suppression_reason_manual,
    _ => l.suppression_reason_unknown,
  };
}
