import 'package:flutter_test/flutter_test.dart';
import 'package:postit/data/media/upload_session_store.dart';
import 'package:postit/data/repositories/preferences_repository.dart';
import 'package:shared_preferences/shared_preferences.dart';

StoredUploadSession session(
  String id, {
  String serverUrl = 'https://api.test',
  String userId = 'u1',
  String? ownerId,
  String? storedFile,
  int expiresAtMs = 4102444800000, // 2100-01-01
  int chunkMax = 4,
}) => StoredUploadSession(
  sessionId: id,
  serverUrl: serverUrl,
  userId: userId,
  ownerId: ownerId,
  storedFile: storedFile ?? '$id/file.png',
  fileName: 'file.png',
  size: 10,
  chunkMax: chunkMax,
  expiresAtMs: expiresAtMs,
  idempotencyKey: 'key-$id',
);

void main() {
  Future<PreferencesRepository> openPrefs([Map<String, Object> initial = const {}]) async {
    SharedPreferences.setMockInitialValues(initial);
    return PreferencesRepository.open();
  }

  test('saves, lists, and replaces by session id', () async {
    final store = UploadSessionStore(await openPrefs());
    await store.save(session('s1'));
    await store.save(session('s2', ownerId: 'A'));
    await store.save(session('s1', chunkMax: 8));

    final listed = await store.listFor(serverUrl: 'https://api.test', userId: 'u1', now: DateTime(2026, 12, 28));
    expect(listed.map((s) => s.sessionId), ['s1', 's2']);
    expect(listed.first.chunkMax, 8);
    expect(listed.last.ownerId, 'A');
  });

  test('older sessions without an offset still restore', () {
    final legacy = session('s1').toJson()..remove('offset');
    expect(StoredUploadSession.fromJson(legacy).offset, 0);
  });

  test('persists through postit.uploadSessions', () async {
    final prefs = await openPrefs();
    final store = UploadSessionStore(prefs);
    await store.save(session('s1'));

    final raw = (await SharedPreferences.getInstance()).getString('postit.uploadSessions');
    expect(raw, contains('s1'));
    expect(raw, isNot(contains('token')));

    // A fresh store reads the same data back.
    final again = UploadSessionStore(prefs);
    final listed = await again.listFor(serverUrl: 'https://api.test', userId: 'u1', now: DateTime(2026, 12, 28));
    expect(listed.single.sessionId, 's1');
  });

  test('remove drops one session and clearAll drops everything', () async {
    final store = UploadSessionStore(await openPrefs());
    await store.save(session('s1'));
    await store.save(session('s2'));

    await store.remove('s1');
    expect(
      (await store.listFor(
        serverUrl: 'https://api.test',
        userId: 'u1',
        now: DateTime(2026, 12, 28),
      )).map((s) => s.sessionId),
      ['s2'],
    );
    await store.clearAll();
    expect(await store.listFor(serverUrl: 'https://api.test', userId: 'u1', now: DateTime(2026, 12, 28)), isEmpty);
    expect((await SharedPreferences.getInstance()).getString('postit.uploadSessions'), isNull);
  });

  test('lists only the given server and user and drops expired sessions', () async {
    final store = UploadSessionStore(await openPrefs());
    final now = DateTime.utc(2026, 12, 28, 12);
    await store.save(session('mine'));
    await store.save(session('other-user', userId: 'u2'));
    await store.save(session('other-server', serverUrl: 'https://other.test'));
    await store.save(session('expired', expiresAtMs: now.millisecondsSinceEpoch - 1));
    await store.save(session('exact-now', expiresAtMs: now.millisecondsSinceEpoch));

    final listed = await store.listFor(serverUrl: 'https://api.test', userId: 'u1', now: now);
    expect(listed.map((s) => s.sessionId), ['mine']);

    // Expired entries are gone for good; other users and servers stay untouched.
    final all = UploadSessionStore(await openPrefs());
    await all.clearAll();
    final second = UploadSessionStore(await openPrefs());
    await second.save(session('mine'));
    await second.save(session('expired', expiresAtMs: 1));
    await second.save(session('other-user', userId: 'u2'));
    await second.listFor(serverUrl: 'https://api.test', userId: 'u1', now: now);
    expect(
      (await second.listFor(serverUrl: 'https://api.test', userId: 'u2', now: now)).single.sessionId,
      'other-user',
    );
  });

  test('dropOtherUsers keeps only that user', () async {
    final store = UploadSessionStore(await openPrefs());
    await store.save(session('a', userId: 'u1'));
    await store.save(session('b', userId: 'u2'));
    await store.save(session('c', userId: 'u2', serverUrl: 'https://other.test'));

    await store.dropOtherUsers('u1');

    expect(
      (await store.listFor(
        serverUrl: 'https://api.test',
        userId: 'u1',
        now: DateTime(2026, 12, 28),
      )).map((s) => s.sessionId),
      ['a'],
    );
    expect(await store.listFor(serverUrl: 'https://api.test', userId: 'u2', now: DateTime(2026, 12, 28)), isEmpty);
    expect(await store.listFor(serverUrl: 'https://other.test', userId: 'u2', now: DateTime(2026, 12, 28)), isEmpty);
  });

  test('without storage it still works in memory', () async {
    final store = UploadSessionStore(PreferencesRepository(null));
    await store.save(session('s1'));
    expect(
      (await store.listFor(serverUrl: 'https://api.test', userId: 'u1', now: DateTime(2026, 12, 28))).single.sessionId,
      's1',
    );
    await store.dropOtherUsers('u2');
    expect(await store.listFor(serverUrl: 'https://api.test', userId: 'u1', now: DateTime(2026, 12, 28)), isEmpty);
  });
}
