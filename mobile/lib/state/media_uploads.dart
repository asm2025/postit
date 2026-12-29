import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:postit/api/exports.dart';
import 'package:postit/data/http/api_error.dart';
import 'package:postit/data/media/media_picker.dart';
import 'package:postit/data/media/media_transfer_client.dart';
import 'package:postit/data/media/upload_files.dart';
import 'package:postit/data/media/upload_session_store.dart';
import 'package:postit/state/providers.dart';
import 'package:postit/state/workspace.dart';

/// A UUID v4 idempotency key for one upload session start.
String newIdempotencyKey([math.Random? random]) {
  final rng = random ?? math.Random.secure();
  final bytes = List<int>.generate(16, (_) => rng.nextInt(256));
  bytes[6] = (bytes[6] & 0x0f) | 0x40;
  bytes[8] = (bytes[8] & 0x3f) | 0x80;
  String hex(int start, int end) => bytes.sublist(start, end).map((b) => b.toRadixString(16).padLeft(2, '0')).join();
  return '${hex(0, 4)}-${hex(4, 6)}-${hex(6, 8)}-${hex(8, 10)}-${hex(10, 16)}';
}

enum UploadItemState { queued, uploading, stalled, failed, done }

const _unset = Object();

/// One file in the upload queue.
class UploadItem {
  const UploadItem({
    required this.id,
    required this.storedFile,
    required this.fileName,
    required this.ownerId,
    required this.serverUrl,
    required this.userId,
    required this.sessionId,
    required this.state,
    required this.sentBytes,
    required this.totalBytes,
    required this.error,
    required this.media,
    required this.idempotencyKey,
  });

  final String id;
  final String storedFile;
  final String fileName;
  final String? ownerId;
  final String serverUrl;
  final String userId;
  final String? sessionId;
  final UploadItemState state;
  final int sentBytes;
  final int totalBytes;
  final ApiError? error;
  final MediaDto? media;
  final String idempotencyKey;

  UploadItem copyWith({
    UploadItemState? state,
    Object? sessionId = _unset,
    int? sentBytes,
    Object? error = _unset,
    Object? media = _unset,
  }) => UploadItem(
    id: id,
    storedFile: storedFile,
    fileName: fileName,
    ownerId: ownerId,
    serverUrl: serverUrl,
    userId: userId,
    sessionId: identical(sessionId, _unset) ? this.sessionId : sessionId as String?,
    state: state ?? this.state,
    sentBytes: sentBytes ?? this.sentBytes,
    totalBytes: totalBytes,
    error: identical(error, _unset) ? this.error : error as ApiError?,
    media: identical(media, _unset) ? this.media : media as MediaDto?,
    idempotencyKey: idempotencyKey,
  );
}

final uploadSessionStoreProvider = Provider<UploadSessionStore>(
  (ref) => UploadSessionStore(ref.watch(preferencesProvider)),
);
final uploadFilesProvider = Provider<UploadFiles>((ref) => UploadFiles());
final uploadDelayProvider = Provider<Future<void> Function(Duration)>((ref) => Future<void>.delayed);
final uploadRandomProvider = Provider<math.Random>((ref) => math.Random());

class _UploadCanceled implements Exception {
  const _UploadCanceled();
}

enum _Phase { start, head, put, complete }

class UploadQueueNotifier extends Notifier<List<UploadItem>> {
  bool _processing = false;
  Future<void>? _activeItemRun;
  String? _activeItemId;
  CancelToken? _activeToken;
  int _epoch = 0;
  Future<void>? _restoreFuture;
  String? _restoredUserId;
  bool _recovered = false;

  @override
  List<UploadItem> build() {
    ref.listen<String?>(activeWorkspaceOwnerIdProvider, (previous, next) {
      if (previous != next) _onWorkspaceSwitch(previous);
    });
    return const [];
  }

  UploadItem? _find(String id) {
    for (final item in state) {
      if (item.id == id) return item;
    }
    return null;
  }

  bool _exists(String id) => _find(id) != null;

  void _replace(String id, UploadItem Function(UploadItem) change) {
    if (!_exists(id)) return;
    state = [for (final item in state) item.id == id ? change(item) : item];
  }

  void _remove(String id) {
    state = [
      for (final item in state)
        if (item.id != id) item,
    ];
  }

  void _updateSession(String id, String? sessionId, int sentBytes) {
    _replace(id, (i) => i.copyWith(sessionId: sessionId, sentBytes: sentBytes));
  }

  void _onWorkspaceSwitch(String? oldOwner) {
    final active = _activeItemId;
    if (active != null) {
      final item = _find(active);
      if (item != null && item.ownerId == oldOwner) _activeToken?.cancel('workspace-switch');
    }
    state = [
      for (final item in state)
        if (item.ownerId == oldOwner &&
            (item.state == UploadItemState.uploading || item.state == UploadItemState.queued))
          item.copyWith(state: UploadItemState.stalled)
        else
          item,
    ];
  }

  bool _hasRunnable() {
    final active = ref.read(activeWorkspaceOwnerIdProvider);
    return state.any((i) => i.state == UploadItemState.queued && i.ownerId == active);
  }

  void _kick() {
    if (_processing) return;
    if (!_hasRunnable()) return;
    _processing = true;
    _drain().whenComplete(() {
      _processing = false;
      _activeItemRun = null;
      if (_hasRunnable()) _kick();
    });
  }

  Future<void> _drain() async {
    while (true) {
      final active = ref.read(activeWorkspaceOwnerIdProvider);
      UploadItem? next;
      for (final item in state) {
        if (item.state == UploadItemState.queued && item.ownerId == active) {
          next = item;
          break;
        }
      }
      if (next == null) return;
      final run = _runItem(next);
      _activeItemRun = run;
      await run;
      _activeItemRun = null;
    }
  }

  void _checkpoint(String itemId, CancelToken token, int epoch) {
    if (token.isCancelled || epoch != _epoch) throw const _UploadCanceled();
    final item = _find(itemId);
    if (item == null || item.state != UploadItemState.uploading) throw const _UploadCanceled();
  }

  bool _isCanceled(DioException e, CancelToken token, String itemId, int epoch) {
    if (token.isCancelled || e.type == DioExceptionType.cancel || epoch != _epoch) return true;
    final item = _find(itemId);
    return item == null || item.state != UploadItemState.uploading;
  }

  bool _isTerminal(ApiError api) => const {
    'storage_quota_exceeded',
    'payload_too_large',
    'unsupported_media_type',
    'media_not_cleanable',
    'video_uploads_unavailable',
  }.contains(api.code);

  bool _retryable(ApiError api) {
    if (api.status == 0 || api.code == 'network') return true;
    if (api.status == 408 || api.status == 429 || api.code == 'rate_limited') return true;
    return api.status >= 500;
  }

  Future<void> _wait(ApiError api, int failures, CancelToken token, int epoch, String itemId) async {
    final Duration delay;
    if (api.retryAfter != null) {
      delay = api.retryAfter!;
    } else if (api.status == 429 || api.code == 'rate_limited') {
      delay = const Duration(seconds: 5);
    } else {
      final capMs = math.min(30000, 1000 * math.pow(2, failures - 1).toInt());
      delay = Duration(milliseconds: ref.read(uploadRandomProvider).nextInt(capMs + 1));
    }
    final canceled = token.whenCancel.then<void>((_) {}, onError: (Object _) {});
    await Future.any([ref.read(uploadDelayProvider)(delay), canceled]);
    _checkpoint(itemId, token, epoch);
  }

  Future<void> _fail(String itemId, String? sessionId, ApiError api) async {
    if (sessionId != null) {
      try {
        await ref.read(uploadSessionStoreProvider).remove(sessionId);
      } on Object {
        // Best effort: the store tolerates a missing entry.
      }
    }
    _replace(itemId, (i) => i.copyWith(state: UploadItemState.failed, error: api, sessionId: null));
  }

  void _stall(String itemId, ApiError api) {
    _replace(itemId, (i) => i.copyWith(state: UploadItemState.stalled, error: api));
  }

  Future<void> _runItem(UploadItem item) async {
    final token = CancelToken();
    final epoch = _epoch;
    _activeItemId = item.id;
    _activeToken = token;
    try {
      _replace(item.id, (i) => i.copyWith(state: UploadItemState.uploading, error: null));
      await _upload(item, token, epoch);
    } on _UploadCanceled {
      // Canceled, stalled, cleared, or removed.
    } on Object {
      if (_exists(item.id) && epoch == _epoch) {
        await _fail(item.id, _find(item.id)?.sessionId, const ApiError(0, 'network'));
      }
    } finally {
      if (_activeItemId == item.id) {
        _activeItemId = null;
        _activeToken = null;
      }
    }
  }

  Future<void> _upload(UploadItem item, CancelToken token, int epoch) async {
    final store = ref.read(uploadSessionStoreProvider);
    final files = ref.read(uploadFilesProvider);
    final client = ref.read(mediaTransferProvider(item.ownerId));
    final total = item.totalBytes;

    final file = await files.resolve(item.storedFile);
    if (!await file.exists()) {
      if (_exists(item.id) && epoch == _epoch) {
        await _fail(item.id, item.sessionId, const ApiError(0, 'network'));
      }
      return;
    }

    String? sessionId = item.sessionId;
    var offset = item.sentBytes;
    var chunkMax = 0;
    late int expiresAtMs;
    var failures = 0;
    var mismatches = 0;
    var restarted = false;
    var idempotencyKey = item.idempotencyKey;

    if (sessionId != null) {
      final stored = await store.byId(sessionId);
      if (stored == null) {
        sessionId = null;
        offset = 0;
        _updateSession(item.id, null, 0);
      } else {
        chunkMax = stored.chunkMax;
        expiresAtMs = stored.expiresAtMs;
        if (stored.expiresAtMs <= ref.read(clockProvider)().millisecondsSinceEpoch) {
          await store.remove(sessionId);
          sessionId = null;
          offset = 0;
          _updateSession(item.id, null, 0);
        }
      }
    }

    Future<void> recordOffset(String id) async {
      await store.save(
        StoredUploadSession(
          sessionId: id,
          offset: offset,
          serverUrl: item.serverUrl,
          userId: item.userId,
          ownerId: item.ownerId,
          storedFile: item.storedFile,
          fileName: item.fileName,
          size: total,
          chunkMax: chunkMax,
          expiresAtMs: expiresAtMs,
          idempotencyKey: idempotencyKey,
        ),
      );
      _checkpoint(item.id, token, epoch);
      _updateSession(item.id, id, offset);
    }

    var phase = sessionId == null ? _Phase.start : _Phase.head;

    while (true) {
      _checkpoint(item.id, token, epoch);
      try {
        switch (phase) {
          case _Phase.start:
            final session = await client.startSession(
              filename: item.fileName,
              size: total,
              idempotencyKey: idempotencyKey,
              cancelToken: token,
            );
            _checkpoint(item.id, token, epoch);
            sessionId = session.id;
            chunkMax = session.chunkMax;
            offset = session.offset;
            expiresAtMs =
                session.expiresAt?.millisecondsSinceEpoch ??
                ref.read(clockProvider)().add(const Duration(hours: 24)).millisecondsSinceEpoch;
            await recordOffset(sessionId);
            failures = 0;
            mismatches = 0;
            phase = offset >= total ? _Phase.complete : _Phase.put;
          case _Phase.head:
            final status = await client.status(sessionId!, cancelToken: token);
            _checkpoint(item.id, token, epoch);
            offset = status.offset;
            await recordOffset(sessionId);
            phase = offset >= total ? _Phase.complete : _Phase.put;
          case _Phase.put:
            if (offset >= total) {
              phase = _Phase.complete;
              break;
            }
            final len = math.min(chunkMax, total - offset);
            final result = await client.appendChunk(
              sessionId!,
              offset: offset,
              total: total,
              bytes: file.openRead(offset, offset + len),
              length: len,
              cancelToken: token,
            );
            _checkpoint(item.id, token, epoch);
            offset = result.offset;
            failures = 0;
            mismatches = 0;
            await recordOffset(sessionId);
            phase = offset >= total ? _Phase.complete : _Phase.put;
          case _Phase.complete:
            final media = await client.complete(sessionId!, cancelToken: token);
            _checkpoint(item.id, token, epoch);
            await store.remove(sessionId);
            await files.delete(item.storedFile);
            if (_exists(item.id) && epoch == _epoch) {
              _replace(
                item.id,
                (i) => i.copyWith(
                  state: UploadItemState.done,
                  sessionId: null,
                  sentBytes: total,
                  error: null,
                  media: media,
                ),
              );
            }
            return;
        }
      } on DioException catch (e) {
        if (_isCanceled(e, token, item.id, epoch)) throw const _UploadCanceled();
        final api = ApiError.fromDio(e);
        if (_isTerminal(api)) {
          await _fail(item.id, sessionId, api);
          return;
        }
        switch (phase) {
          case _Phase.start:
            if (_retryable(api)) {
              failures++;
              if (failures >= 8) {
                _stall(item.id, api);
                return;
              }
              await _wait(api, failures, token, epoch, item.id);
            } else {
              await _fail(item.id, sessionId, api);
              return;
            }
          case _Phase.head:
          case _Phase.put:
            if (api.status == 404) {
              if (sessionId != null) await store.remove(sessionId);
              sessionId = null;
              offset = 0;
              chunkMax = 0;
              _updateSession(item.id, null, 0);
              if (restarted) {
                await _fail(item.id, null, api);
                return;
              }
              restarted = true;
              idempotencyKey = newIdempotencyKey();
              failures = 0;
              mismatches = 0;
              phase = _Phase.start;
            } else if (phase == _Phase.put && api.status == 409 && api.code == 'upload_offset_mismatch') {
              mismatches++;
              if (mismatches >= 2) {
                _stall(item.id, api);
                return;
              }
              phase = _Phase.head;
            } else if (_retryable(api)) {
              failures++;
              if (failures >= 8) {
                _stall(item.id, api);
                return;
              }
              await _wait(api, failures, token, epoch, item.id);
              phase = _Phase.head;
            } else {
              await _fail(item.id, sessionId, api);
              return;
            }
          case _Phase.complete:
            if (api.status == 404) {
              if (sessionId != null) await store.remove(sessionId);
              sessionId = null;
              offset = 0;
              chunkMax = 0;
              _updateSession(item.id, null, 0);
              if (restarted) {
                await _fail(item.id, null, api);
                return;
              }
              restarted = true;
              idempotencyKey = newIdempotencyKey();
              failures = 0;
              mismatches = 0;
              phase = _Phase.start;
            } else if (_retryable(api)) {
              final id = sessionId!;
              try {
                final media = await client.media(id, cancelToken: token);
                _checkpoint(item.id, token, epoch);
                if (media.status == MediaStatusDto.ready || media.status == MediaStatusDto.processing) {
                  await store.remove(id);
                  await files.delete(item.storedFile);
                  if (_exists(item.id) && epoch == _epoch) {
                    _replace(
                      item.id,
                      (i) => i.copyWith(
                        state: UploadItemState.done,
                        sessionId: null,
                        sentBytes: total,
                        error: null,
                        media: media,
                      ),
                    );
                  }
                  return;
                }
              } on DioException catch (checkError) {
                if (_isCanceled(checkError, token, item.id, epoch)) throw const _UploadCanceled();
                // Still not completed: retry complete under the same backoff.
              }
              failures++;
              if (failures >= 8) {
                _stall(item.id, api);
                return;
              }
              await _wait(api, failures, token, epoch, item.id);
              phase = _Phase.complete;
            } else {
              await _fail(item.id, sessionId, api);
              return;
            }
        }
      }
    }
  }

  Future<String?> _meId() async {
    try {
      final current = ref.read(meProvider).value;
      if (current != null) return current.id;
      return (await ref.read(meProvider.future)).id;
    } on Object {
      return null;
    }
  }

  /// Restores this user's non-expired stored sessions as stalled items, dropping every other
  /// user's sessions and sweeping unreferenced files. Replaces the queue in memory.
  Future<void> restore(String userId) {
    final existing = _restoreFuture;
    if (_restoredUserId == userId) return existing ?? Future.value();
    _restoredUserId = userId;
    final future = _doRestore(userId);
    _restoreFuture = future;
    future.whenComplete(() {
      if (identical(_restoreFuture, future)) _restoreFuture = null;
    });
    return future;
  }

  Future<void> _doRestore(String userId) async {
    final store = ref.read(uploadSessionStoreProvider);
    final files = ref.read(uploadFilesProvider);
    final serverUrl = ref.read(activeServerUrlProvider).toString();
    final now = ref.read(clockProvider)();
    final restored = <UploadItem>[];
    final keep = <String>{};
    try {
      await store.dropOtherUsers(userId);
      final sessions = await store.listFor(serverUrl: serverUrl, userId: userId, now: now);
      for (final s in sessions) {
        try {
          final file = await files.resolve(s.storedFile);
          if (!await file.exists() || await file.length() != s.size) {
            await store.remove(s.sessionId);
            continue;
          }
        } on Object {
          await store.remove(s.sessionId);
          continue;
        }
        keep.add(s.storedFile);
        restored.add(
          UploadItem(
            id: newIdempotencyKey(),
            storedFile: s.storedFile,
            fileName: s.fileName,
            ownerId: s.ownerId,
            serverUrl: s.serverUrl,
            userId: s.userId,
            sessionId: s.sessionId,
            state: UploadItemState.stalled,
            sentBytes: s.offset,
            totalBytes: s.size,
            error: null,
            media: null,
            idempotencyKey: s.idempotencyKey,
          ),
        );
      }
      try {
        await files.sweep(keep);
      } on Object {
        // Best effort: unreferenced files are swept next time.
      }
    } on Object {
      // Storage unavailable: keep the queue as it is.
      return;
    }
    state = restored;
  }

  /// Moves each picked file into app storage and queues it in the active workspace.
  Future<void> enqueue(List<PickedMediaFile> picked) async {
    if (picked.isEmpty) return;
    final ownerId = ref.read(activeWorkspaceOwnerIdProvider);
    final serverUrl = ref.read(activeServerUrlProvider).toString();
    final restore = _restoreFuture;
    if (restore != null) await restore;
    final userId = await _meId() ?? '';
    await _enqueueFor(picked, ownerId: ownerId, serverUrl: serverUrl, userId: userId);
  }

  Future<void> _enqueueFor(
    List<PickedMediaFile> picked, {
    required String? ownerId,
    required String serverUrl,
    required String userId,
  }) async {
    final files = ref.read(uploadFilesProvider);
    final adopted = <UploadItem>[];
    for (final file in picked) {
      try {
        final owned = await files.adopt(file);
        if (serverUrl != ref.read(activeServerUrlProvider).toString()) {
          await files.delete(owned.storedFile);
          continue;
        }
        final active = ref.read(activeWorkspaceOwnerIdProvider);
        adopted.add(
          UploadItem(
            id: newIdempotencyKey(),
            storedFile: owned.storedFile,
            fileName: owned.fileName,
            ownerId: ownerId,
            serverUrl: serverUrl,
            userId: userId,
            sessionId: null,
            state: ownerId == active ? UploadItemState.queued : UploadItemState.stalled,
            sentBytes: 0,
            totalBytes: owned.size,
            error: null,
            media: null,
            idempotencyKey: newIdempotencyKey(),
          ),
        );
      } on Object {
        // A file that cannot be adopted is skipped.
      }
    }
    if (adopted.isEmpty) return;
    state = [...state, ...adopted];
    _kick();
  }

  Future<void> pickCameraPhoto() => pick((picker) => picker.pickFromCameraPhoto());
  Future<void> pickCameraVideo() => pick((picker) => picker.pickFromCameraVideo());
  Future<void> pickGallery({bool allowMultiple = true}) =>
      pick((picker) => picker.pickFromGallery(allowMultiple: allowMultiple));
  Future<void> pickFiles() => pick((picker) => picker.pickFiles());

  /// Saves where the pick started, opens [picker], clears the pending pick, then enqueues
  /// the chosen files in the workspace that was active when it started.
  Future<void> pick(Future<List<PickedMediaFile>> Function(MediaPicker picker) picker) async {
    final ownerId = ref.read(activeWorkspaceOwnerIdProvider);
    final serverUrl = ref.read(activeServerUrlProvider).toString();
    final userId = await _meId();
    final prefs = ref.read(preferencesProvider);
    final restore = _restoreFuture;
    if (restore != null) await restore;
    if (userId != null) {
      await prefs.setPendingPick(jsonEncode({'serverUrl': serverUrl, 'userId': userId, 'ownerId': ownerId}));
    }
    List<PickedMediaFile> picked;
    try {
      picked = await picker(ref.read(mediaPickerProvider));
    } finally {
      await prefs.setPendingPick(null);
    }
    await _enqueueFor(picked, ownerId: ownerId, serverUrl: serverUrl, userId: userId ?? '');
  }

  /// Called once per app run after the first frame. Retrieves files Android lost while the
  /// camera or gallery was open and queues them in the workspace the pick started in.
  Future<void> recoverLostPick() async {
    if (_recovered) return;
    _recovered = true;
    final prefs = ref.read(preferencesProvider);
    final raw = prefs.pendingPick;
    if (raw == null) return;
    String? meId;
    try {
      meId = (await ref.read(meProvider.future)).id;
    } on Object {
      meId = null;
    }
    if (meId == null) {
      await prefs.setPendingPick(null);
      return;
    }
    await restore(meId);
    final serverUrl = ref.read(activeServerUrlProvider).toString();
    Map<String, Object?>? pending;
    try {
      final decoded = jsonDecode(raw);
      if (decoded is Map) pending = Map<String, Object?>.from(decoded);
    } on Object {
      pending = null;
    }
    if (pending == null || pending['serverUrl'] != serverUrl || pending['userId'] != meId) {
      await prefs.setPendingPick(null);
      return;
    }
    final ownerId = pending['ownerId'] as String?;
    List<PickedMediaFile> lost;
    try {
      lost = await ref.read(mediaPickerProvider).retrieveLost();
    } finally {
      await prefs.setPendingPick(null);
    }
    if (lost.isEmpty) return;
    await _enqueueFor(lost, ownerId: ownerId, serverUrl: serverUrl, userId: meId);
  }

  /// Requeues a stalled or failed item; does nothing in another workspace.
  Future<void> retry(String itemId) async {
    final item = _find(itemId);
    if (item == null) return;
    if (item.state != UploadItemState.stalled && item.state != UploadItemState.failed) return;
    if (item.ownerId != ref.read(activeWorkspaceOwnerIdProvider)) return;
    final hasSession = item.sessionId != null;
    _replace(
      itemId,
      (i) => i.copyWith(
        state: UploadItemState.queued,
        error: null,
        sessionId: hasSession ? i.sessionId : null,
        sentBytes: hasSession ? i.sentBytes : 0,
      ),
    );
    _kick();
  }

  /// Aborts the active request, waits for it to end, deletes the server session if one was
  /// started, then drops the stored entry and the file.
  Future<void> cancel(String itemId) async {
    final item = _find(itemId);
    if (item == null) return;
    final running = _activeItemId == itemId;
    final run = running ? _activeItemRun : null;
    if (running) _activeToken?.cancel('canceled');
    if (run != null) {
      try {
        await run;
      } on Object {
        // The run has ended either way.
      }
    }
    final latest = _find(itemId) ?? item;
    _remove(itemId);
    final sessionId = latest.sessionId;
    if (sessionId != null) {
      try {
        await ref.read(mediaTransferProvider(latest.ownerId)).delete(sessionId);
      } on Object {
        // Best effort: the server expires the session on its own.
      }
      await ref.read(uploadSessionStoreProvider).remove(sessionId);
    }
    await ref.read(uploadFilesProvider).delete(latest.storedFile);
  }

  Future<void> dismissDone(String itemId) async {
    final item = _find(itemId);
    if (item == null || item.state != UploadItemState.done) return;
    _remove(itemId);
    await ref.read(uploadFilesProvider).delete(item.storedFile);
  }

  /// Stalls every active or queued item, keeping stored sessions for the same user to resume.
  void stallAll() {
    _activeToken?.cancel('stalled');
    state = [
      for (final item in state)
        if (item.state == UploadItemState.uploading || item.state == UploadItemState.queued)
          item.copyWith(state: UploadItemState.stalled)
        else
          item,
    ];
  }

  /// Aborts active uploads and clears every stored session, every file, and any pending pick.
  Future<void> clearAll() async {
    _epoch++;
    _activeToken?.cancel('cleared');
    state = const [];
    try {
      await ref.read(uploadSessionStoreProvider).clearAll();
    } on Object {
      // Best effort.
    }
    try {
      await ref.read(preferencesProvider).setPendingPick(null);
    } on Object {
      // Best effort.
    }
    _restoreFuture = null;
    _restoredUserId = null;
    // File deletion is best effort and never delays a sign-out or server switch.
    try {
      unawaited(ref.read(uploadFilesProvider).clearAll().then<void>((_) {}, onError: (Object _) {}));
    } on Object {
      // Best effort.
    }
  }
}

final uploadQueueProvider = NotifierProvider<UploadQueueNotifier, List<UploadItem>>(UploadQueueNotifier.new);
