import 'dart:convert';

import 'package:postit/data/repositories/preferences_repository.dart';

/// A resumable upload that can survive an app restart. Holds no secrets or signed URLs:
/// only the session id, workspace, the file's name in the app's own `uploads/` folder, the
/// chunk size, expiry, and idempotency key.
class StoredUploadSession {
  const StoredUploadSession({
    required this.sessionId,
    required this.serverUrl,
    required this.userId,
    required this.ownerId,
    required this.storedFile,
    required this.fileName,
    required this.size,
    this.offset = 0,
    required this.chunkMax,
    required this.expiresAtMs,
    required this.idempotencyKey,
  });

  final String sessionId;
  final String serverUrl;
  final String userId;
  final String? ownerId;
  final String storedFile;
  final String fileName;
  final int size;

  /// Last server acknowledgement for display while offline. Resume always rechecks HEAD.
  final int offset;
  final int chunkMax;
  final int expiresAtMs;
  final String idempotencyKey;

  Map<String, Object?> toJson() => {
    'sessionId': sessionId,
    'serverUrl': serverUrl,
    'userId': userId,
    'ownerId': ownerId,
    'storedFile': storedFile,
    'fileName': fileName,
    'size': size,
    'offset': offset,
    'chunkMax': chunkMax,
    'expiresAtMs': expiresAtMs,
    'idempotencyKey': idempotencyKey,
  };

  factory StoredUploadSession.fromJson(Map<String, Object?> json) => StoredUploadSession(
    sessionId: json['sessionId'] as String,
    serverUrl: json['serverUrl'] as String,
    userId: json['userId'] as String,
    ownerId: json['ownerId'] as String?,
    storedFile: json['storedFile'] as String,
    fileName: json['fileName'] as String,
    size: json['size'] as int,
    offset: json['offset'] as int? ?? 0,
    chunkMax: json['chunkMax'] as int,
    expiresAtMs: json['expiresAtMs'] as int,
    idempotencyKey: json['idempotencyKey'] as String,
  );
}

/// Persists [StoredUploadSession]s under `postit.uploadSessions`, with an in-memory fallback
/// when device storage is unavailable.
class UploadSessionStore {
  UploadSessionStore(this._prefs);

  final PreferencesRepository _prefs;
  List<StoredUploadSession>? _memory;

  Future<List<StoredUploadSession>> _load() async {
    if (_memory case final cached?) return cached;
    final list = <StoredUploadSession>[];
    final raw = _prefs.uploadSessions;
    if (raw != null) {
      try {
        final decoded = jsonDecode(raw);
        if (decoded is List) {
          for (final item in decoded) {
            if (item is! Map) continue;
            try {
              list.add(StoredUploadSession.fromJson(Map<String, Object?>.from(item)));
            } on Object {
              // A malformed entry is dropped; it never blocks the rest.
            }
          }
        }
      } on Object {
        // Corrupt storage starts clean.
      }
    }
    return _memory = list;
  }

  Future<void> _persist(List<StoredUploadSession> list) async {
    _memory = list;
    await _prefs.setUploadSessions(list.isEmpty ? null : jsonEncode([for (final s in list) s.toJson()]));
  }

  /// This user's sessions on this server that have not expired at [now]; expired entries are
  /// dropped for good.
  Future<List<StoredUploadSession>> listFor({
    required String serverUrl,
    required String userId,
    required DateTime now,
  }) async {
    final all = await _load();
    final nowMs = now.millisecondsSinceEpoch;
    final live = [
      for (final s in all)
        if (s.expiresAtMs > nowMs) s,
    ];
    if (live.length != all.length) await _persist(live);
    return [
      for (final s in live)
        if (s.serverUrl == serverUrl && s.userId == userId) s,
    ];
  }

  /// The stored session with [sessionId], if any.
  Future<StoredUploadSession?> byId(String sessionId) async {
    for (final s in await _load()) {
      if (s.sessionId == sessionId) return s;
    }
    return null;
  }

  Future<void> save(StoredUploadSession session) async {
    final all = await _load();
    var replaced = false;
    final next = <StoredUploadSession>[];
    for (final s in all) {
      if (s.sessionId == session.sessionId) {
        next.add(session);
        replaced = true;
      } else {
        next.add(s);
      }
    }
    if (!replaced) next.add(session);
    await _persist(next);
  }

  Future<void> remove(String sessionId) async {
    final all = await _load();
    final next = [
      for (final s in all)
        if (s.sessionId != sessionId) s,
    ];
    if (next.length != all.length) await _persist(next);
  }

  /// Drops every stored session that belongs to someone other than [userId].
  Future<void> dropOtherUsers(String userId) async {
    final all = await _load();
    final next = [
      for (final s in all)
        if (s.userId == userId) s,
    ];
    if (next.length != all.length) await _persist(next);
  }

  Future<void> clearAll() async => _persist(const []);
}
