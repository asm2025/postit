import 'package:postit/api/exports.dart';

/// A notification the app can read, with the payload decoded by its kind. A kind the app does not
/// know, or a payload that does not fit its kind, leaves [payload] null: a general line, no link.
class Notice {
  const Notice({
    required this.id,
    required this.kind,
    required this.ownerId,
    required this.createdAt,
    required this.readAt,
    required this.severity,
    required this.payload,
  });

  final String id;
  final NotificationKind kind;
  final String? ownerId;
  final DateTime createdAt;
  final DateTime? readAt;
  final Severity severity;
  final NotificationDtoPayload? payload;

  /// Parses one server row, or returns null when its `id` or `created_at` cannot be read.
  static Notice? fromJson(Map<String, Object?> json) {
    final id = json['id'];
    final createdRaw = json['created_at'];
    if (id is! String || id.isEmpty || createdRaw is! String) return null;
    final createdAt = DateTime.tryParse(createdRaw);
    if (createdAt == null) return null;
    final kindRaw = json['kind'];
    if (kindRaw is! String) return null;
    final kind = NotificationKind.fromJson(kindRaw);
    Severity severity = Severity.info;
    if (json['severity'] is String) {
      try {
        severity = Severity.fromJson(json['severity']);
      } on Object {
        severity = Severity.info;
      }
    }
    final readRaw = json['read_at'];
    final readAt = readRaw is String ? DateTime.tryParse(readRaw) : null;
    final ownerRaw = json['owner_id'];
    return Notice(
      id: id,
      kind: kind,
      ownerId: ownerRaw is String ? ownerRaw : null,
      createdAt: createdAt.toUtc(),
      readAt: readAt?.toUtc(),
      severity: severity,
      payload: _payloadFor(kind, json['payload']),
    );
  }

  static NotificationDtoPayload? _payloadFor(NotificationKind kind, Object? raw) {
    if (raw is! Map) return null;
    final json = Map<String, Object?>.from(raw);
    try {
      return switch (kind) {
        NotificationKind.deliveryDeadLettered ||
        NotificationKind.deliveryFailed ||
        NotificationKind.deliveryOutcomeUnknown ||
        NotificationKind.deliveryParked ||
        NotificationKind.smallerCopyQuestion ||
        NotificationKind.deliveryStale ||
        NotificationKind.deliveryPublished => DeliveryNotice.fromJson(json),
        NotificationKind.jobPartial => JobNotice.fromJson(json),
        NotificationKind.accountNeedsReconnect ||
        NotificationKind.accountRevokedByPlatform => AccountNotice.fromJson(json),
        NotificationKind.reconnectByPassed || NotificationKind.reconnectReminder => ReconnectNotice.fromJson(json),
        NotificationKind.recurrenceSkipped => RecurrenceNotice.fromJson(json),
        NotificationKind.newComments => CommentsNotice.fromJson(json),
        NotificationKind.delegationChanged => DelegationNotice.fromJson(json),
        NotificationKind.userPending => UserPendingNotice.fromJson(json),
        _ => null,
      };
    } on Object {
      return null;
    }
  }

  Notice copyWith({DateTime? readAt}) => Notice(
    id: id,
    kind: kind,
    ownerId: ownerId,
    createdAt: createdAt,
    readAt: readAt ?? this.readAt,
    severity: severity,
    payload: payload,
  );
}
