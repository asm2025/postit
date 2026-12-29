import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:postit/api/exports.dart';
import 'package:postit/data/config/app_config.dart';
import 'package:postit/data/http/act_as.dart';
import 'package:postit/data/http/dio_factory.dart';
import 'package:postit/data/media/media_picker.dart';
import 'package:postit/data/media/upload_files.dart';
import 'package:postit/data/media/upload_session_store.dart';
import 'package:postit/data/repositories/preferences_repository.dart';
import 'package:postit/state/media_uploads.dart';
import 'package:postit/state/providers.dart';
import 'package:postit/state/workspace.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../helpers/fake_users.dart';
import '../helpers/scripted_adapter.dart';

class _Session {
  _Session(this.id, this.total, this.chunkMax);
  final String id;
  final int total;
  final int chunkMax;
  final bytes = <int>[];
  int offset = 0;
  String status = 'processing';
}

class FakeUploadServer {
  FakeUploadServer({this.chunkMax = 4});
  final int chunkMax;
  int _nextId = 1;
  final sessions = <String, _Session>{};
  final requests = <RequestOptions>[];
  final deletes = <String>[];
  Future<ResponseBody?> Function(RequestOptions options, FakeUploadServer server)? interceptor;

  late final ScriptedAdapter adapter = ScriptedAdapter(_handle);

  Map<String, Object?> mediaJson(String id, String status) => {
    'id': id,
    'kind': 'image',
    'status': status,
    'bytes': 10,
    'animated': false,
    'has_thumbnail': true,
    'created_at': '2026-12-28T10:00:00Z',
  };

  String? _header(RequestOptions o, String name) {
    for (final entry in o.headers.entries) {
      if (entry.key.toLowerCase() == name.toLowerCase()) return '${entry.value}';
    }
    return null;
  }

  Future<ResponseBody> _handle(RequestOptions o) async {
    requests.add(o);
    if (interceptor != null) {
      final override = await interceptor!(o, this);
      if (override != null) return override;
    }
    final path = o.uri.path;
    final method = o.method;
    if (method == 'POST' && path == '/api/v1/media/uploads') {
      final body = o.data as Map;
      final size = body['size'] as int;
      final id = 'm${_nextId++}';
      sessions[id] = _Session(id, size, chunkMax);
      return ScriptedAdapter.json(201, {
        'id': id,
        'chunk_max': chunkMax,
        'offset': 0,
        'size': size,
        'expires_at': '2099-01-01T00:00:00Z',
      });
    }
    final parts = path.split('/');
    if (method == 'HEAD' && path.startsWith('/api/v1/media/uploads/')) {
      final session = sessions[parts[5]];
      if (session == null) return ScriptedAdapter.json(404, {'code': 'not_found', 'status': 404});
      return ResponseBody.fromString(
        '',
        200,
        headers: {
          'upload-offset': ['${session.offset}'],
          'upload-length': ['${session.total}'],
        },
      );
    }
    if (method == 'PUT' && path.startsWith('/api/v1/media/uploads/')) {
      final session = sessions[parts[5]];
      if (session == null) return ScriptedAdapter.json(404, {'code': 'not_found', 'status': 404});
      final range = _header(o, 'Content-Range')!;
      final match = RegExp(r'^bytes (\d+)-(\d+)/(\d+)$').firstMatch(range)!;
      final start = int.parse(match[1]!);
      final end = int.parse(match[2]!);
      final chunk = <int>[];
      final data = o.data;
      if (data is Stream<List<int>>) {
        await for (final part in data) {
          chunk.addAll(part);
        }
      } else if (data is List<int>) {
        chunk.addAll(data);
      }
      if (start != session.offset) {
        return ScriptedAdapter.json(409, {'code': 'upload_offset_mismatch', 'status': 409, 'offset': session.offset});
      }
      if (chunk.length != end - start + 1) {
        return ScriptedAdapter.json(422, {'code': 'validation_failed', 'status': 422});
      }
      if (session.bytes.length > start) session.bytes.removeRange(start, session.bytes.length);
      session.bytes.addAll(chunk);
      session.offset = start + chunk.length;
      return ScriptedAdapter.json(200, {'offset': session.offset});
    }
    if (method == 'POST' && path.endsWith('/complete')) {
      final session = sessions[parts[5]];
      if (session == null) return ScriptedAdapter.json(404, {'code': 'not_found', 'status': 404});
      session.status = 'ready';
      return ScriptedAdapter.json(201, mediaJson(session.id, 'ready'));
    }
    if (method == 'GET' && path.startsWith('/api/v1/media/') && !path.endsWith('/thumbnail')) {
      final session = sessions[parts[4]];
      if (session == null) return ScriptedAdapter.json(404, {'code': 'not_found', 'status': 404});
      return ScriptedAdapter.json(200, mediaJson(session.id, session.status));
    }
    if (method == 'DELETE' && path.startsWith('/api/v1/media/')) {
      final id = parts[4];
      deletes.add(id);
      sessions.remove(id);
      return ResponseBody.fromBytes(const [], 204);
    }
    return ScriptedAdapter.json(404, {'code': 'not_found', 'status': 404});
  }
}

class _Owner {
  String? value;
}

class FakeMediaPicker implements MediaPicker {
  List<PickedMediaFile> photo = const [];
  List<PickedMediaFile> lost = const [];
  void Function()? onPick;
  bool lostCalled = false;

  @override
  Future<List<PickedMediaFile>> pickFromCameraPhoto() async {
    onPick?.call();
    return photo;
  }

  @override
  Future<List<PickedMediaFile>> pickFromCameraVideo() async => const [];

  @override
  Future<List<PickedMediaFile>> pickFromGallery({bool allowMultiple = true}) async => const [];

  @override
  Future<List<PickedMediaFile>> pickFiles() async => const [];

  @override
  Future<List<PickedMediaFile>> retrieveLost() async {
    lostCalled = true;
    return lost;
  }
}

final _appConfig = AppConfig.parse(apiBaseUrl: 'https://api.test', env: 'development');

Future<PreferencesRepository> _openPrefs() async {
  SharedPreferences.setMockInitialValues({});
  return PreferencesRepository.open();
}

PickedMediaFile _pick(Directory dir, String name, List<int> bytes) {
  final file = File('${dir.path}/$name')..writeAsBytesSync(bytes);
  return PickedMediaFile(path: file.path, name: name, size: bytes.length, ownedTempCopy: true);
}

({ProviderContainer container, _Owner owner}) _makeContainer({
  required PreferencesRepository prefs,
  required Directory root,
  required FakeUploadServer server,
  List<Duration>? delays,
  Future<void> Function(Duration)? delay,
  MediaPicker? picker,
  DateTime Function()? clock,
}) {
  final owner = _Owner();
  final dio = createDio(Uri.parse('https://api.test'))..httpClientAdapter = server.adapter;
  dio.interceptors.add(ActAsInterceptor(owner: () => owner.value, onDelegationInvalid: () {}));
  final container = ProviderContainer(
    retry: (retryCount, error) => null,
    overrides: [
      appConfigProvider.overrideWithValue(_appConfig),
      preferencesProvider.overrideWithValue(prefs),
      uploadFilesProvider.overrideWithValue(UploadFiles(root: () async => root)),
      apiDioProvider.overrideWithValue(dio),
      meProvider.overrideWith((ref) async => fakeMe(StatusDto.active)),
      uploadDelayProvider.overrideWithValue(
        delay ??
            (d) async {
              delays?.add(d);
            },
      ),
      uploadRandomProvider.overrideWithValue(Random(7)),
      if (picker != null) mediaPickerProvider.overrideWithValue(picker),
      if (clock != null) clockProvider.overrideWithValue(clock),
    ],
  );
  addTearDown(container.dispose);
  return (container: container, owner: owner);
}

Future<void> _waitFor(
  ProviderContainer c,
  bool Function(List<UploadItem> items) done, {
  Duration timeout = const Duration(seconds: 5),
}) async {
  final end = DateTime.now().add(timeout);
  while (DateTime.now().isBefore(end)) {
    if (done(c.read(uploadQueueProvider))) return;
    await Future<void>.delayed(const Duration(milliseconds: 1));
  }
  fail('condition not met: ${c.read(uploadQueueProvider).map((i) => '${i.state} ${i.error}').toList()}');
}

void _setActiveWorkspace(ProviderContainer c, _Owner owner, String? id) {
  owner.value = id;
  c.read(activeWorkspaceOwnerIdProvider.notifier).switchTo(id);
}

void main() {
  late Directory temp;
  late Directory src;
  late Directory root;

  setUp(() async {
    temp = await Directory.systemTemp.createTemp('postit-uploads-');
    src = Directory('${temp.path}/src')..createSync();
    root = Directory('${temp.path}/support')..createSync();
  });

  tearDown(() async {
    if (await temp.exists()) await temp.delete(recursive: true);
  });

  test('uploads in chunk_max pieces and deletes the file when done', () async {
    final prefs = await _openPrefs();
    final server = FakeUploadServer();
    final (:container, :owner) = _makeContainer(prefs: prefs, root: root, server: server);
    final bytes = [10, 20, 30, 40, 50, 60, 70, 80, 90, 100];
    final picked = _pick(src, 'a.bin', bytes);

    await container.read(uploadQueueProvider.notifier).enqueue([picked]);
    await _waitFor(container, (items) => items.length == 1 && items.single.state == UploadItemState.done);

    final item = container.read(uploadQueueProvider).single;
    expect(server.sessions['m1']!.bytes, bytes);
    expect(server.requests.where((r) => r.method == 'PUT').map((r) => r.headers['Content-Range']).toList(), [
      'bytes 0-3/10',
      'bytes 4-7/10',
      'bytes 8-9/10',
    ]);
    expect(item.media!.id, 'm1');
    expect(item.sentBytes, 10);
    expect((await UploadFiles(root: () async => root).resolve(item.storedFile)).existsSync(), isFalse);
    final store = UploadSessionStore(prefs);
    expect(await store.listFor(serverUrl: 'https://api.test', userId: 'u1', now: DateTime.now()), isEmpty);
  });

  test('a dropped chunk resumes from HEAD offset', () async {
    final prefs = await _openPrefs();
    final server = FakeUploadServer();
    var putCount = 0;
    server.interceptor = (o, s) async {
      if (o.method == 'PUT') {
        putCount++;
        if (putCount == 2) throw DioException(requestOptions: o, type: DioExceptionType.connectionError);
      }
      return null;
    };
    final (:container, :owner) = _makeContainer(prefs: prefs, root: root, server: server);
    final bytes = [1, 2, 3, 4, 5, 6, 7, 8, 9, 10];

    await container.read(uploadQueueProvider.notifier).enqueue([_pick(src, 'a.bin', bytes)]);
    await _waitFor(container, (items) => items.single.state == UploadItemState.done);

    expect(server.sessions['m1']!.bytes, bytes);
    expect(server.requests.where((r) => r.method == 'HEAD').length, 1);
  });

  test('409 upload_offset_mismatch re-reads HEAD once and succeeds', () async {
    final prefs = await _openPrefs();
    final server = FakeUploadServer();
    var first = true;
    server.interceptor = (o, s) async {
      if (o.method == 'PUT' && first) {
        first = false;
        return ScriptedAdapter.json(409, {'code': 'upload_offset_mismatch', 'status': 409, 'offset': 0});
      }
      return null;
    };
    final (:container, :owner) = _makeContainer(prefs: prefs, root: root, server: server);
    final bytes = [1, 2, 3, 4];

    await container.read(uploadQueueProvider.notifier).enqueue([_pick(src, 'a.bin', bytes)]);
    await _waitFor(container, (items) => items.single.state == UploadItemState.done);

    expect(server.sessions['m1']!.bytes, bytes);
    expect(server.requests.where((r) => r.method == 'PUT').length, 2);
    expect(server.requests.where((r) => r.method == 'HEAD').length, 1);
  });

  test('a second consecutive 409 mismatch stalls with the error', () async {
    final prefs = await _openPrefs();
    final server = FakeUploadServer();
    server.interceptor = (o, s) async {
      if (o.method == 'PUT') {
        return ScriptedAdapter.json(409, {'code': 'upload_offset_mismatch', 'status': 409, 'offset': 0});
      }
      return null;
    };
    final (:container, :owner) = _makeContainer(prefs: prefs, root: root, server: server);

    await container.read(uploadQueueProvider.notifier).enqueue([
      _pick(src, 'a.bin', [1, 2, 3, 4]),
    ]);
    await _waitFor(container, (items) => items.single.state == UploadItemState.stalled);

    final item = container.read(uploadQueueProvider).single;
    expect(item.error?.code, 'upload_offset_mismatch');
    expect(server.requests.where((r) => r.method == 'PUT').length, 2);
    expect(server.requests.where((r) => r.method == 'HEAD').length, 1);
    expect(
      await UploadSessionStore(prefs).listFor(serverUrl: 'https://api.test', userId: 'u1', now: DateTime.now()),
      hasLength(1),
    );
  });

  test('a persisted session restores in a fresh container and resumes only the remaining bytes', () async {
    final prefs = await _openPrefs();
    final server = FakeUploadServer();
    final bytes = [1, 2, 3, 4, 5, 6, 7, 8, 9, 10];
    var putCount = 0;
    server.interceptor = (o, s) async {
      if (o.method == 'PUT') {
        putCount++;
        if (putCount > 1) throw DioException(requestOptions: o, type: DioExceptionType.connectionError);
      }
      return null;
    };
    final first = _makeContainer(prefs: prefs, root: root, server: server);
    await first.container.read(uploadQueueProvider.notifier).enqueue([_pick(src, 'a.bin', bytes)]);
    await _waitFor(first.container, (items) => items.single.state == UploadItemState.stalled);
    final saved = first.container.read(uploadQueueProvider).single;
    expect(saved.sessionId, 'm1');
    expect(server.sessions['m1']!.offset, 4);
    first.container.dispose();

    server.interceptor = null;
    final before = server.requests.length;
    final second = _makeContainer(prefs: prefs, root: root, server: server);
    await second.container.read(uploadQueueProvider.notifier).restore('u1');
    final restored = second.container.read(uploadQueueProvider).single;
    expect(restored.state, UploadItemState.stalled);
    expect(restored.sessionId, 'm1');
    expect(restored.sentBytes, 4);
    expect(server.requests, hasLength(before));
    expect(restored.storedFile, saved.storedFile);

    await second.container.read(uploadQueueProvider.notifier).retry(restored.id);
    await _waitFor(second.container, (items) => items.single.state == UploadItemState.done);

    expect(server.sessions['m1']!.bytes, bytes);
    expect(server.sessions.length, 1, reason: 'no new session was started');
    final resumed = server.requests.sublist(before);
    expect(resumed.first.method, 'HEAD');
    expect(resumed.where((r) => r.method == 'POST' && r.uri.path == '/api/v1/media/uploads'), isEmpty);
    expect(resumed.where((r) => r.method == 'PUT').map((r) => r.headers['Content-Range']).toList(), [
      'bytes 4-7/10',
      'bytes 8-9/10',
    ]);
  });

  test('a session left by user A is not restored for user B, and its entry and file are gone', () async {
    final prefs = await _openPrefs();
    final server = FakeUploadServer();
    final files = UploadFiles(root: () async => root);
    final owned = await files.adopt(_pick(src, 'a.bin', [1, 2, 3, 4]));
    final store = UploadSessionStore(prefs);
    await store.save(
      StoredUploadSession(
        sessionId: 's-a',
        serverUrl: 'https://api.test',
        userId: 'u1',
        ownerId: null,
        storedFile: owned.storedFile,
        fileName: 'a.bin',
        size: 4,
        chunkMax: 4,
        expiresAtMs: DateTime.utc(2099).millisecondsSinceEpoch,
        idempotencyKey: 'k-a',
      ),
    );
    final (:container, :owner) = _makeContainer(prefs: prefs, root: root, server: server);

    await container.read(uploadQueueProvider.notifier).restore('u2');

    expect(container.read(uploadQueueProvider), isEmpty);
    expect(server.requests, isEmpty);
    expect((await files.resolve(owned.storedFile)).existsSync(), isFalse);
    expect(
      await UploadSessionStore(prefs).listFor(serverUrl: 'https://api.test', userId: 'u1', now: DateTime.now()),
      isEmpty,
    );
  });

  test('the same user gets a stored session back after signing in again', () async {
    final prefs = await _openPrefs();
    final server = FakeUploadServer();
    final files = UploadFiles(root: () async => root);
    final owned = await files.adopt(_pick(src, 'a.bin', [1, 2, 3, 4]));
    final store = UploadSessionStore(prefs);
    await store.save(
      StoredUploadSession(
        sessionId: 'm1',
        serverUrl: 'https://api.test',
        userId: 'u1',
        ownerId: null,
        storedFile: owned.storedFile,
        fileName: 'a.bin',
        size: 4,
        chunkMax: 4,
        expiresAtMs: DateTime.utc(2099).millisecondsSinceEpoch,
        idempotencyKey: 'k-a',
      ),
    );
    server.sessions['m1'] = _Session('m1', 4, 4);
    final (:container, :owner) = _makeContainer(prefs: prefs, root: root, server: server);

    await container.read(uploadQueueProvider.notifier).restore('u1');
    expect(container.read(uploadQueueProvider).single.state, UploadItemState.stalled);

    // An expiry stalls without dropping the stored session or file, and signing in again gets it back.
    container.read(uploadQueueProvider.notifier).stallAll();
    await container.read(uploadQueueProvider.notifier).restore('u1');
    final item = container.read(uploadQueueProvider).single;
    expect(item.state, UploadItemState.stalled);
    expect((await files.resolve(item.storedFile)).existsSync(), isTrue);
  });

  test('a session already past expiresAt is dropped and its file swept', () async {
    final prefs = await _openPrefs();
    final server = FakeUploadServer();
    final files = UploadFiles(root: () async => root);
    final owned = await files.adopt(_pick(src, 'a.bin', [1, 2, 3, 4]));
    final now = DateTime.utc(2026, 12, 28, 12);
    await UploadSessionStore(prefs).save(
      StoredUploadSession(
        sessionId: 'm1',
        serverUrl: 'https://api.test',
        userId: 'u1',
        ownerId: null,
        storedFile: owned.storedFile,
        fileName: 'a.bin',
        size: 4,
        chunkMax: 4,
        expiresAtMs: now.millisecondsSinceEpoch - 1,
        idempotencyKey: 'k-a',
      ),
    );
    final (:container, :owner) = _makeContainer(prefs: prefs, root: root, server: server, clock: () => now);

    await container.read(uploadQueueProvider.notifier).restore('u1');

    expect(container.read(uploadQueueProvider), isEmpty);
    expect(server.requests, isEmpty);
    expect((await files.resolve(owned.storedFile)).existsSync(), isFalse);
  });

  test('HEAD 404 starts a fresh session from the same file once', () async {
    final prefs = await _openPrefs();
    final server = FakeUploadServer();
    final files = UploadFiles(root: () async => root);
    final bytes = [1, 2, 3, 4, 5, 6, 7, 8];
    final owned = await files.adopt(_pick(src, 'a.bin', bytes));
    await UploadSessionStore(prefs).save(
      StoredUploadSession(
        sessionId: 'ghost',
        serverUrl: 'https://api.test',
        userId: 'u1',
        ownerId: null,
        storedFile: owned.storedFile,
        fileName: 'a.bin',
        size: bytes.length,
        chunkMax: 4,
        expiresAtMs: DateTime.utc(2099).millisecondsSinceEpoch,
        idempotencyKey: 'k-old',
      ),
    );
    final (:container, :owner) = _makeContainer(prefs: prefs, root: root, server: server);
    await container.read(uploadQueueProvider.notifier).restore('u1');

    final item = container.read(uploadQueueProvider).single;
    expect(item.sessionId, 'ghost');
    await container.read(uploadQueueProvider.notifier).retry(item.id);
    await _waitFor(container, (items) => items.single.state == UploadItemState.done);

    expect(server.sessions.keys, ['m1']);
    expect(server.sessions['m1']!.bytes, bytes);
  });

  test('terminal refusals fail immediately and drop the stored session', () async {
    final cases = [
      (413, 'storage_quota_exceeded', 'PUT'),
      (413, 'payload_too_large', 'PUT'),
      (415, 'unsupported_media_type', 'PUT'),
      (422, 'media_not_cleanable', 'complete'),
      (503, 'video_uploads_unavailable', 'PUT'),
    ];
    for (final (status, code, method) in cases) {
      final caseRoot = Directory('${root.path}/$code')..createSync(recursive: true);
      final caseSrc = Directory('${src.path}/$code')..createSync(recursive: true);
      final prefs = await _openPrefs();
      final server = FakeUploadServer();
      var refused = 0;
      server.interceptor = (o, s) async {
        final isTarget = method == 'PUT' ? o.method == 'PUT' : o.method == 'POST' && o.uri.path.endsWith('/complete');
        if (isTarget) {
          refused++;
          return ScriptedAdapter.json(status, {'code': code, 'status': status});
        }
        return null;
      };
      final (:container, :owner) = _makeContainer(prefs: prefs, root: caseRoot, server: server);
      await container.read(uploadQueueProvider.notifier).enqueue([
        _pick(caseSrc, 'a.bin', [1, 2, 3, 4]),
      ]);
      await _waitFor(container, (items) => items.single.state == UploadItemState.failed);

      final item = container.read(uploadQueueProvider).single;
      expect(item.error?.code, code, reason: code);
      expect(refused, 1, reason: code);
      expect(
        await UploadSessionStore(prefs).listFor(serverUrl: 'https://api.test', userId: 'u1', now: DateTime.now()),
        isEmpty,
      );
      expect((await UploadFiles(root: () async => caseRoot).resolve(item.storedFile)).existsSync(), isTrue);
    }
  });

  test('eight consecutive failures stall and keep the session and file', () async {
    final prefs = await _openPrefs();
    final server = FakeUploadServer();
    var puts = 0;
    server.interceptor = (o, s) async {
      if (o.method == 'PUT') {
        puts++;
        throw DioException(requestOptions: o, type: DioExceptionType.connectionError);
      }
      return null;
    };
    final delays = <Duration>[];
    final (:container, :owner) = _makeContainer(prefs: prefs, root: root, server: server, delays: delays);

    await container.read(uploadQueueProvider.notifier).enqueue([
      _pick(src, 'a.bin', [1, 2, 3, 4]),
    ]);
    await _waitFor(container, (items) => items.single.state == UploadItemState.stalled);

    final item = container.read(uploadQueueProvider).single;
    expect(puts, 8);
    expect(delays, hasLength(7));
    for (final delay in delays) {
      expect(delay, greaterThanOrEqualTo(Duration.zero));
      expect(delay, lessThanOrEqualTo(const Duration(seconds: 30)));
    }
    expect(item.error?.code, 'network');
    expect(item.sessionId, 'm1');
    expect(
      await UploadSessionStore(prefs).listFor(serverUrl: 'https://api.test', userId: 'u1', now: DateTime.now()),
      hasLength(1),
    );
    expect((await UploadFiles(root: () async => root).resolve(item.storedFile)).existsSync(), isTrue);
  });

  test('408 retries with backoff and 429 waits Retry-After', () async {
    final prefs = await _openPrefs();
    final server = FakeUploadServer();
    var first = true;
    server.interceptor = (o, s) async {
      if (o.method == 'PUT' && first) {
        first = false;
        return ScriptedAdapter.json(408, {'code': 'request_timeout', 'status': 408});
      }
      return null;
    };
    final delays = <Duration>[];
    final (:container, :owner) = _makeContainer(prefs: prefs, root: root, server: server, delays: delays);
    await container.read(uploadQueueProvider.notifier).enqueue([
      _pick(src, 'a408.bin', [1, 2, 3, 4]),
    ]);
    await _waitFor(container, (items) => items.single.state == UploadItemState.done);
    expect(delays, hasLength(1));

    // 429 with Retry-After.
    final prefs2 = await _openPrefs();
    final server2 = FakeUploadServer();
    var first429 = true;
    server2.interceptor = (o, s) async {
      if (o.method == 'PUT' && first429) {
        first429 = false;
        return ResponseBody.fromString(
          jsonEncode({'code': 'rate_limited', 'status': 429}),
          429,
          headers: {
            Headers.contentTypeHeader: ['application/json'],
            'retry-after': ['7'],
          },
        );
      }
      return null;
    };
    final delays2 = <Duration>[];
    final root2 = Directory('${root.path}/r429')..createSync(recursive: true);
    final src2 = Directory('${src.path}/r429')..createSync(recursive: true);
    final second = _makeContainer(prefs: prefs2, root: root2, server: server2, delays: delays2);
    await second.container.read(uploadQueueProvider.notifier).enqueue([
      _pick(src2, 'a429.bin', [1, 2, 3, 4]),
    ]);
    await _waitFor(second.container, (items) => items.single.state == UploadItemState.done);
    expect(delays2, contains(const Duration(seconds: 7)));
  });

  test('Idempotency-Key is reused on a start retry', () async {
    final prefs = await _openPrefs();
    final server = FakeUploadServer();
    var first = true;
    server.interceptor = (o, s) async {
      if (o.method == 'POST' && o.uri.path == '/api/v1/media/uploads' && first) {
        first = false;
        throw DioException(requestOptions: o, type: DioExceptionType.connectionError);
      }
      return null;
    };
    final (:container, :owner) = _makeContainer(prefs: prefs, root: root, server: server);

    await container.read(uploadQueueProvider.notifier).enqueue([
      _pick(src, 'a.bin', [1, 2, 3, 4]),
    ]);
    await _waitFor(container, (items) => items.single.state == UploadItemState.done);

    final starts = server.requests.where((r) => r.method == 'POST' && r.uri.path == '/api/v1/media/uploads').toList();
    expect(starts, hasLength(2));
    expect(starts[0].headers['Idempotency-Key'], isNotNull);
    expect(starts[1].headers['Idempotency-Key'], starts[0].headers['Idempotency-Key']);
  });

  test('a timed-out complete checks GET /media/{id} and finishes when processing', () async {
    final prefs = await _openPrefs();
    final server = FakeUploadServer();
    var first = true;
    server.interceptor = (o, s) async {
      if (o.method == 'POST' && o.uri.path.endsWith('/complete') && first) {
        first = false;
        throw DioException(requestOptions: o, type: DioExceptionType.connectionError);
      }
      return null;
    };
    final (:container, :owner) = _makeContainer(prefs: prefs, root: root, server: server);

    await container.read(uploadQueueProvider.notifier).enqueue([
      _pick(src, 'a.bin', [1, 2, 3, 4]),
    ]);
    await _waitFor(container, (items) => items.single.state == UploadItemState.done);

    final item = container.read(uploadQueueProvider).single;
    expect(item.media!.status, MediaStatusDto.processing);
    expect(server.requests.where((r) => r.method == 'POST' && r.uri.path.endsWith('/complete')).length, 1);
    expect(server.requests.where((r) => r.method == 'GET' && r.uri.path == '/api/v1/media/m1').length, 1);
  });

  test('cancel aborts the request and calls DELETE /media/{id}', () async {
    final prefs = await _openPrefs();
    final server = FakeUploadServer();
    final hold = Completer<void>();
    final started = Completer<void>();
    server.interceptor = (o, s) async {
      if (o.method == 'PUT') {
        if (!started.isCompleted) started.complete();
        await hold.future;
        return ScriptedAdapter.json(200, {'offset': 0});
      }
      return null;
    };
    final (:container, :owner) = _makeContainer(prefs: prefs, root: root, server: server);
    await container.read(uploadQueueProvider.notifier).enqueue([
      _pick(src, 'a.bin', [1, 2, 3, 4, 5]),
    ]);
    await started.future;

    final item = container.read(uploadQueueProvider).single;
    expect(item.state, UploadItemState.uploading);
    await container.read(uploadQueueProvider.notifier).cancel(item.id);
    hold.complete();
    await Future<void>.delayed(const Duration(milliseconds: 5));

    expect(server.deletes, ['m1']);
    final delete = server.requests.singleWhere((r) => r.method == 'DELETE');
    expect(delete.uri.path, '/api/v1/media/m1');
    expect(container.read(uploadQueueProvider), isEmpty);
    expect((await UploadFiles(root: () async => root).resolve(item.storedFile)).existsSync(), isFalse);
    expect(
      await UploadSessionStore(prefs).listFor(serverUrl: 'https://api.test', userId: 'u1', now: DateTime.now()),
      isEmpty,
    );
  });

  test('cancel during a retry backoff ends promptly', () async {
    final prefs = await _openPrefs();
    final server = FakeUploadServer();
    final entered = Completer<void>();
    final hold = Completer<void>();
    server.interceptor = (o, s) async {
      if (o.method == 'POST' && o.uri.path == '/api/v1/media/uploads') {
        throw DioException(requestOptions: o, type: DioExceptionType.connectionError);
      }
      return null;
    };
    final (:container, :owner) = _makeContainer(
      prefs: prefs,
      root: root,
      server: server,
      delay: (d) {
        entered.complete();
        return hold.future;
      },
    );
    await container.read(uploadQueueProvider.notifier).enqueue([
      _pick(src, 'a.bin', [1, 2, 3, 4]),
    ]);
    await entered.future;
    final item = container.read(uploadQueueProvider).single;
    await container.read(uploadQueueProvider.notifier).cancel(item.id).timeout(const Duration(seconds: 1));
    expect(container.read(uploadQueueProvider), isEmpty);
    expect((await UploadFiles(root: () async => root).resolve(item.storedFile)).existsSync(), isFalse);
    hold.complete();
  });

  test('canceling an item of workspace A while B is active sends DELETE with A as act-as', () async {
    final prefs = await _openPrefs();
    final server = FakeUploadServer();
    final files = UploadFiles(root: () async => root);
    final owned = await files.adopt(_pick(src, 'a.bin', [1, 2, 3, 4]));
    await UploadSessionStore(prefs).save(
      StoredUploadSession(
        sessionId: 's-a',
        serverUrl: 'https://api.test',
        userId: 'u1',
        ownerId: 'A',
        storedFile: owned.storedFile,
        fileName: 'a.bin',
        size: 4,
        chunkMax: 4,
        expiresAtMs: DateTime.utc(2099).millisecondsSinceEpoch,
        idempotencyKey: 'k-a',
      ),
    );
    final (:container, :owner) = _makeContainer(prefs: prefs, root: root, server: server);
    await container.read(uploadQueueProvider.notifier).restore('u1');
    _setActiveWorkspace(container, owner, 'B');

    final item = container.read(uploadQueueProvider).single;
    expect(item.ownerId, 'A');
    await container.read(uploadQueueProvider.notifier).cancel(item.id);

    expect(server.deletes, ['s-a']);
    final delete = server.requests.singleWhere((r) => r.method == 'DELETE');
    expect(delete.headers['X-Postit-Act-As'], 'A');
    expect(container.read(uploadQueueProvider), isEmpty);
    expect((await files.resolve(owned.storedFile)).existsSync(), isFalse);
  });

  test('runs one upload at a time', () async {
    final prefs = await _openPrefs();
    final server = FakeUploadServer();
    var active = 0;
    var maxActive = 0;
    server.interceptor = (o, s) async {
      if (o.method == 'PUT') {
        active++;
        if (active > maxActive) maxActive = active;
        await Future<void>.delayed(const Duration(milliseconds: 3));
        active--;
      }
      return null;
    };
    final (:container, :owner) = _makeContainer(prefs: prefs, root: root, server: server);

    await container.read(uploadQueueProvider.notifier).enqueue([
      _pick(src, 'one.bin', [1, 2, 3, 4]),
      _pick(src, 'two.bin', [5, 6, 7, 8]),
    ]);
    await _waitFor(container, (items) => items.length == 2 && items.every((i) => i.state == UploadItemState.done));

    expect(maxActive, 1);
    expect(server.sessions.length, 2);
    expect(server.sessions['m1']!.bytes, [1, 2, 3, 4]);
    expect(server.sessions['m2']!.bytes, [5, 6, 7, 8]);
  });

  test('workspace switch aborts the active upload and every request of an A item carries A as act-as', () async {
    final prefs = await _openPrefs();
    final server = FakeUploadServer();
    final hold = Completer<void>();
    final started = Completer<void>();
    server.interceptor = (o, s) async {
      if (o.method == 'PUT') {
        if (!started.isCompleted) started.complete();
        await hold.future;
        return ScriptedAdapter.json(200, {'offset': 0});
      }
      return null;
    };
    final (:container, :owner) = _makeContainer(prefs: prefs, root: root, server: server);
    _setActiveWorkspace(container, owner, 'A');
    final bytes = [1, 2, 3, 4, 5, 6, 7, 8];
    await container.read(uploadQueueProvider.notifier).enqueue([_pick(src, 'a.bin', bytes)]);
    await started.future;

    _setActiveWorkspace(container, owner, 'B');
    await _waitFor(container, (items) => items.single.state == UploadItemState.stalled);
    hold.complete();
    await Future<void>.delayed(const Duration(milliseconds: 5));

    final item = container.read(uploadQueueProvider).single;
    expect(item.state, UploadItemState.stalled);
    expect(item.sessionId, 'm1');
    expect(server.requests.map((r) => r.headers['X-Postit-Act-As']), everyElement('A'));
    expect(
      await UploadSessionStore(prefs).listFor(serverUrl: 'https://api.test', userId: 'u1', now: DateTime.now()),
      hasLength(1),
    );

    // Retry in the wrong workspace does nothing.
    final count = server.requests.length;
    await container.read(uploadQueueProvider.notifier).retry(item.id);
    await Future<void>.delayed(const Duration(milliseconds: 5));
    expect(container.read(uploadQueueProvider).single.state, UploadItemState.stalled);
    expect(server.requests.length, count);

    // Back in A, retry resumes the same session.
    server.interceptor = null;
    _setActiveWorkspace(container, owner, 'A');
    await container.read(uploadQueueProvider.notifier).retry(item.id);
    await _waitFor(container, (items) => items.single.state == UploadItemState.done);
    expect(server.sessions['m1']!.bytes, bytes);
  });

  test('a lost pick goes to the workspace it was started in and is stalled there while another is active', () async {
    final prefs = await _openPrefs();
    await prefs.setPendingPick(jsonEncode({'serverUrl': 'https://api.test', 'userId': 'u1', 'ownerId': 'A'}));
    final server = FakeUploadServer();
    final picker = FakeMediaPicker();
    final lostFile = _pick(src, 'lost.bin', [9, 9]);
    picker.lost = [lostFile];
    final (:container, :owner) = _makeContainer(prefs: prefs, root: root, server: server, picker: picker);
    _setActiveWorkspace(container, owner, 'B');

    await container.read(uploadQueueProvider.notifier).recoverLostPick();

    final item = container.read(uploadQueueProvider).single;
    expect(item.ownerId, 'A');
    expect(item.state, UploadItemState.stalled);
    expect((await UploadFiles(root: () async => root).resolve(item.storedFile)).existsSync(), isTrue);
    expect(prefs.pendingPick, isNull);
    expect(server.requests, isEmpty);
  });

  test('a lost pick for another user or server is dropped', () async {
    final prefs = await _openPrefs();
    await prefs.setPendingPick(
      jsonEncode({'serverUrl': 'https://api.test', 'userId': 'someone-else', 'ownerId': null}),
    );
    final server = FakeUploadServer();
    final picker = FakeMediaPicker()
      ..lost = [
        _pick(src, 'lost.bin', [9]),
      ];
    final (:container, :owner) = _makeContainer(prefs: prefs, root: root, server: server, picker: picker);

    await container.read(uploadQueueProvider.notifier).recoverLostPick();

    expect(container.read(uploadQueueProvider), isEmpty);
    expect(picker.lostCalled, isFalse);
    expect(prefs.pendingPick, isNull);
  });

  test('pick saves the pending pick while open and clears it when the picker returns', () async {
    final prefs = await _openPrefs();
    final server = FakeUploadServer();
    final picker = FakeMediaPicker();
    String? duringPick;
    picker.onPick = () => duringPick = prefs.pendingPick;
    picker.photo = [
      _pick(src, 'a.bin', [1, 2, 3, 4]),
    ];
    final (:container, :owner) = _makeContainer(prefs: prefs, root: root, server: server, picker: picker);

    await container.read(uploadQueueProvider.notifier).pickCameraPhoto();
    await _waitFor(container, (items) => items.single.state == UploadItemState.done);

    expect(duringPick, isNotNull);
    final pending = jsonDecode(duringPick!) as Map<String, Object?>;
    expect(pending['serverUrl'], 'https://api.test');
    expect(pending['userId'], 'u1');
    expect(prefs.pendingPick, isNull);
  });

  test('newIdempotencyKey makes UUID v4 strings', () {
    final key = newIdempotencyKey();
    expect(key, matches(RegExp(r'^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$')));
    expect(newIdempotencyKey(), isNot(key));
  });
}
