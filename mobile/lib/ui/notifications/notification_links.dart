import 'package:postit/api/exports.dart';
import 'package:postit/data/notifications/notice.dart';

enum NotificationLinkScope { owner, self }

class NotificationLink {
  const NotificationLink(this.path, this.scope);
  final String path;
  final NotificationLinkScope scope;

  @override
  bool operator ==(Object other) => other is NotificationLink && other.path == path && other.scope == scope;

  @override
  int get hashCode => Object.hash(path, scope);

  @override
  String toString() => 'NotificationLink($path, $scope)';
}

String? _accountId(NotificationDtoPayload? payload) => switch (payload) {
  AccountNotice(:final account) => account.accountId.value,
  DeliveryNotice(:final account) => account.accountId.value,
  ReconnectNotice(:final account) => account.accountId.value,
  CommentsNotice(:final account) => account.accountId.value,
  _ => null,
};

String? _jobId(NotificationDtoPayload? payload) => switch (payload) {
  DeliveryNotice(:final jobId) => jobId.value,
  JobNotice(:final jobId) => jobId.value,
  _ => null,
};

/// The link a notice opens, or null where no page exists yet. `owner` links belong to the
/// notice's workspace and switch there first; `self` links never switch.
NotificationLink? notificationLinkFor(Notice notice, {required String myUserId}) {
  final ownerScope = notice.ownerId != null ? NotificationLinkScope.owner : NotificationLinkScope.self;
  switch (notice.kind) {
    case NotificationKind.accountNeedsReconnect ||
        NotificationKind.accountRevokedByPlatform ||
        NotificationKind.reconnectByPassed ||
        NotificationKind.reconnectReminder:
      final account = _accountId(notice.payload);
      if (account == null || account.isEmpty) return null;
      return NotificationLink('/profile/accounts/$account', ownerScope);
    case NotificationKind.delegationChanged:
      final tab = notice.ownerId == myUserId ? 'granted' : 'received';
      return NotificationLink('/profile/delegations?tab=$tab', NotificationLinkScope.self);
    case NotificationKind.userPending:
      return const NotificationLink('/profile/users', NotificationLinkScope.self);
    case NotificationKind.deliveryDeadLettered ||
        NotificationKind.deliveryFailed ||
        NotificationKind.deliveryOutcomeUnknown ||
        NotificationKind.deliveryParked ||
        NotificationKind.smallerCopyQuestion ||
        NotificationKind.deliveryStale ||
        NotificationKind.deliveryPublished ||
        NotificationKind.jobPartial:
      final job = _jobId(notice.payload);
      if (job == null || job.isEmpty) return null;
      return NotificationLink('/alerts/publish-jobs/$job', ownerScope);
    case NotificationKind.recurrenceSkipped || NotificationKind.newComments:
      return null;
    default:
      return null;
  }
}

/// A short line naming what the notice is about: the account or the other party of a grant.
String? notificationSubject(Notice notice) => switch (notice.payload) {
  AccountNotice(:final account) => account.accountName,
  DeliveryNotice(:final account) => account.accountName,
  ReconnectNotice(:final account) => account.accountName,
  CommentsNotice(:final account) => account.accountName,
  DelegationNotice(:final partyName) => partyName,
  _ => null,
};
