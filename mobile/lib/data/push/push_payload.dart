import 'dart:convert';
import 'dart:typed_data';

import 'package:postit/api/exports.dart' show NotificationKind;

/// One decrypted push payload: the backend's `PushPayload` JSON (IDs and labels only).
class PushMessagePayload {
  const PushMessagePayload({
    required this.id,
    required this.kind,
    required this.title,
    required this.body,
    required this.tag,
  });

  final String id;
  final NotificationKind kind;
  final String title;
  final String body;
  final String tag;

  /// Parses decrypted message bytes, or returns null on malformed or incomplete JSON. Never logs
  /// the content.
  static PushMessagePayload? tryParseBytes(Uint8List bytes) {
    try {
      return tryParse(utf8.decode(bytes));
    } on Object {
      return null;
    }
  }

  /// Parses the payload JSON text, or returns null when a field is missing or not a string.
  static PushMessagePayload? tryParse(String raw) {
    final Object? decoded;
    try {
      decoded = jsonDecode(raw);
    } on Object {
      return null;
    }
    if (decoded is! Map) return null;
    final id = decoded['id'];
    final kind = decoded['kind'];
    final title = decoded['title'];
    final body = decoded['body'];
    final tag = decoded['tag'];
    if (id is! String || id.isEmpty) return null;
    if (kind is! String || kind.isEmpty) return null;
    if (title is! String || title.isEmpty) return null;
    if (body is! String || body.isEmpty) return null;
    if (tag is! String || tag.isEmpty) return null;
    try {
      return PushMessagePayload(id: id, kind: NotificationKind.fromJson(kind), title: title, body: body, tag: tag);
    } on Object {
      return null;
    }
  }
}

/// A stable 31-bit non-negative notification ID for [tag]: pushes for the same job replace each
/// other on Android instead of stacking. FNV-1a over the tag's UTF-8 bytes.
int notificationIdForTag(String tag) {
  var hash = 0x811c9dc5;
  for (final byte in utf8.encode(tag)) {
    hash ^= byte;
    hash = (hash * 0x01000193) & 0xffffffff;
  }
  return hash & 0x7fffffff;
}

/// Where tapping a local notification leads.
sealed class LocalTapTarget {
  const LocalTapTarget();
}

/// Opens the alert list at one notification.
final class OpenNotification extends LocalTapTarget {
  const OpenNotification(this.id);
  final String id;

  @override
  bool operator ==(Object other) => other is OpenNotification && other.id == id;

  @override
  int get hashCode => Object.hash(OpenNotification, id);

  @override
  String toString() => 'OpenNotification($id)';
}

/// Opens the alert list.
final class OpenAlerts extends LocalTapTarget {
  const OpenAlerts();

  @override
  bool operator ==(Object other) => other is OpenAlerts;

  @override
  int get hashCode => Object.hash(OpenAlerts, 0);

  @override
  String toString() => 'OpenAlerts()';
}

/// Encodes [target] as the notification payload string.
String encodeTapPayload(LocalTapTarget target) => jsonEncode(switch (target) {
  OpenNotification(:final id) => {'kind': 'notification', 'id': id},
  OpenAlerts() => {'kind': 'alerts'},
});

/// Decodes a notification payload string, or returns null when it is absent or unknown.
LocalTapTarget? decodeTapPayload(String? raw) {
  if (raw == null || raw.isEmpty) return null;
  final Object? decoded;
  try {
    decoded = jsonDecode(raw);
  } on Object {
    return null;
  }
  if (decoded is! Map) return null;
  switch (decoded['kind']) {
    case 'notification':
      final id = decoded['id'];
      if (id is! String || id.isEmpty) return null;
      return OpenNotification(id);
    case 'alerts':
      return const OpenAlerts();
    default:
      return null;
  }
}
