import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:postit/api/exports.dart' show StatusDto;
import 'package:postit/data/auth/session_manager.dart';
import 'package:postit/data/auth/session_store.dart';
import 'package:postit/data/config/app_config.dart';
import 'package:postit/data/http/api_error.dart';
import 'package:postit/data/media/media_picker.dart';
import 'package:postit/data/media/upload_files.dart';
import 'package:postit/data/media/upload_session_store.dart';
import 'package:postit/data/repositories/preferences_repository.dart';
import 'package:postit/state/media_uploads.dart';
import 'package:postit/state/pending_connection.dart';
import 'package:postit/state/providers.dart';
import 'package:postit/state/server.dart';
import 'package:postit/state/workspace.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../helpers/fake_users.dart';
import '../helpers/fake_workspaces.dart';
import '../helpers/fakes.dart';
import '../helpers/scripted_adapter.dart';

void main() {
  final config = AppConfig.parse(apiBaseUrl: 'https://api.test', env: 'development');

  Map<String, Object?> authConfig({String? androidClientId = 'android'}) => {
    'issuer': 'https://idp.new.test',
    'client_id': 'web',
    'android_client_id': androidClientId,
    'ios_client_id': null,
    'scopes': ['openid'],
  };

  ProviderContainer container({
    required PreferencesRepository prefs,
    required MemoryStore store,
    required ScriptedAdapter adapter,
    SessionManager? manager,
    bool managerError = false,
  }) {
    final c = ProviderContainer(
      retry: (retryCount, error) => null,
      overrides: [
        appConfigProvider.overrideWithValue(config),
        preferencesProvider.overrideWithValue(prefs),
        sessionStoreProvider.overrideWithValue(store),
        platformProvider.overrideWithValue(MobilePlatform.android),
        serverProbeDioProvider.overrideWithValue(
          (url) => Dio(BaseOptions(baseUrl: url.toString()))..httpClientAdapter = adapter,
        ),
        if (manager != null) sessionManagerProvider.overrideWith((ref) async => manager),
        if (managerError) sessionManagerProvider.overrideWith((ref) async => throw const ApiError(0, 'network')),
      ],
    );
    addTearDown(c.dispose);
    return c;
  }

  test('switching to the address in use marks it chosen and keeps the session', () async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await PreferencesRepository.open();
    final store = MemoryStore();
    final client = FakeAuthClient();
    final manager = SessionManager(client: client, store: store, revoke: (_) async {});
    await manager.signIn();
    final adapter = ScriptedAdapter((o) async => ScriptedAdapter.json(200, authConfig()));
    final c = container(prefs: prefs, store: store, adapter: adapter, manager: manager);
    await c.read(sessionManagerProvider.future);

    await c.read(serverSwitcherProvider).switchTo(Uri.parse('https://api.test'));

    expect(adapter.requests, isEmpty);
    expect(store.value, isNotNull);
    expect(manager.state.value, const SessionState.signedIn());
    expect(client.endedSessions, isEmpty);
    expect(prefs.serverChosen, isTrue);
    expect(prefs.serverUrl, isNull);
  });

  test('switchTo probes, checks the client id, signs out, clears the store, and persists the URL', () async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await PreferencesRepository.open();
    final store = MemoryStore();
    final client = FakeAuthClient();
    final revoked = <String>[];
    final manager = SessionManager(
      client: client,
      store: store,
      revoke: (refreshToken) async => revoked.add(refreshToken),
    );
    await manager.signIn();
    final adapter = ScriptedAdapter((o) async => ScriptedAdapter.json(200, authConfig()));
    final c = container(prefs: prefs, store: store, adapter: adapter, manager: manager);
    await c.read(sessionManagerProvider.future);
    expect(c.read(activeServerUrlProvider), Uri.parse('https://api.test'));

    await c.read(serverSwitcherProvider).switchTo(Uri.parse('https://new.test/'));

    expect(adapter.requests, hasLength(1));
    expect(adapter.requests.single.path, '/api/v1/auth/config');
    expect(adapter.requests.single.uri.host, 'new.test');
    expect(revoked, ['refresh-signin']);
    expect(client.endedSessions, ['id-signin']);
    expect(store.value, isNull);
    expect(prefs.serverUrl, 'https://new.test');
    expect((await SharedPreferences.getInstance()).getString('postit.serverUrl'), 'https://new.test');
    expect(prefs.serverChosen, isTrue);
    expect(manager.state.value, const SessionState.signedOut());
    expect(c.read(activeServerUrlProvider), Uri.parse('https://new.test'));
  });

  test('a server without a client for this platform is refused before anything changes', () async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await PreferencesRepository.open();
    final store = MemoryStore();
    final client = FakeAuthClient();
    final manager = SessionManager(client: client, store: store, revoke: (_) async {});
    await manager.signIn();
    final adapter = ScriptedAdapter((o) async => ScriptedAdapter.json(200, authConfig(androidClientId: null)));
    final c = container(prefs: prefs, store: store, adapter: adapter, manager: manager);
    await c.read(sessionManagerProvider.future);

    await expectLater(
      c.read(serverSwitcherProvider).switchTo(Uri.parse('https://new.test')),
      throwsA(isA<ServerNoClientException>()),
    );

    expect(adapter.requests, hasLength(1));
    expect(store.value, isNotNull);
    expect(manager.state.value, const SessionState.signedIn());
    expect(prefs.serverUrl, isNull);
    expect(c.read(activeServerUrlProvider), Uri.parse('https://api.test'));
  });

  test('a failed probe changes nothing', () async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await PreferencesRepository.open();
    final store = MemoryStore();
    final client = FakeAuthClient();
    final manager = SessionManager(client: client, store: store, revoke: (_) async {});
    await manager.signIn();
    final adapter = ScriptedAdapter(
      (o) async => throw DioException(requestOptions: o, type: DioExceptionType.connectionError),
    );
    final c = container(prefs: prefs, store: store, adapter: adapter, manager: manager);
    await c.read(sessionManagerProvider.future);

    await expectLater(
      c.read(serverSwitcherProvider).switchTo(Uri.parse('https://new.test')),
      throwsA(isA<ApiError>().having((e) => e.code, 'code', 'network')),
    );

    expect(store.value, isNotNull);
    expect(manager.state.value, const SessionState.signedIn());
    expect(prefs.serverUrl, isNull);
    expect(c.read(activeServerUrlProvider), Uri.parse('https://api.test'));
  });

  test('the stored session is cleared even when the session manager failed to load', () async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await PreferencesRepository.open();
    final store = MemoryStore(const StoredSession(refreshToken: 'old-refresh', idToken: 'old-id'));
    final adapter = ScriptedAdapter((o) async => ScriptedAdapter.json(200, authConfig()));
    final c = container(prefs: prefs, store: store, adapter: adapter, managerError: true);
    await expectLater(c.read(sessionManagerProvider.future), throwsA(isA<ApiError>()));

    await c.read(serverSwitcherProvider).switchTo(Uri.parse('https://new.test'));

    expect(store.value, isNull);
    expect(prefs.serverUrl, 'https://new.test');
    expect(prefs.serverChosen, isTrue);
    expect(c.read(activeServerUrlProvider), Uri.parse('https://new.test'));
  });
  test('switchTo resets the active workspace and clears any pending connection', () async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await PreferencesRepository.open();
    final store = MemoryStore();
    final manager = SessionManager(client: FakeAuthClient(), store: store, revoke: (_) async {});
    await manager.signIn();
    final adapter = ScriptedAdapter((o) async => ScriptedAdapter.json(200, authConfig()));
    final c = ProviderContainer(
      retry: (retryCount, error) => null,
      overrides: [
        appConfigProvider.overrideWithValue(config),
        preferencesProvider.overrideWithValue(prefs),
        sessionStoreProvider.overrideWithValue(store),
        platformProvider.overrideWithValue(MobilePlatform.android),
        serverProbeDioProvider.overrideWithValue(
          (url) => Dio(BaseOptions(baseUrl: url.toString()))..httpClientAdapter = adapter,
        ),
        sessionManagerProvider.overrideWith((ref) async => manager),
        meProvider.overrideWith((ref) async => fakeMe(StatusDto.active)),
        workspacesProvider.overrideWith((ref) async => [ownWorkspace(), delegatedWorkspace('ownerA', name: 'Ada')]),
      ],
    );
    addTearDown(c.dispose);
    await c.read(sessionManagerProvider.future);
    await c.read(meProvider.future);
    await c.read(workspacesProvider.future);
    c.read(activeWorkspaceOwnerIdProvider.notifier).switchTo('ownerA');
    c
        .read(pendingConnectionProvider.notifier)
        .save(
          PendingConnectionHolder(
            connectId: 'cid',
            pendingId: 'pid',
            platform: 'p1',
            discovered: const [],
            expiresAt: DateTime.now().add(const Duration(hours: 1)),
            userId: fakeMe(StatusDto.active).id,
          ),
        );
    expect(c.read(pendingConnectionProvider), isNotNull);

    await c.read(serverSwitcherProvider).switchTo(Uri.parse('https://new.test'));

    expect(c.read(activeWorkspaceOwnerIdProvider), isNull);
    expect(c.read(pendingConnectionProvider), isNull);
  });

  test('a chosen server lasts until the app closes when storage is unavailable', () async {
    final prefs = PreferencesRepository(null);
    final adapter = ScriptedAdapter((o) async => ScriptedAdapter.json(200, authConfig()));
    final manager = SessionManager(client: FakeAuthClient(), store: MemoryStore(), revoke: (_) async {});
    final c = container(prefs: prefs, store: MemoryStore(), adapter: adapter, manager: manager);

    await c.read(serverSwitcherProvider).switchTo(Uri.parse('https://other.test'));
    expect(c.read(activeServerUrlProvider), Uri.parse('https://other.test'));

    await prefs.clearServerUrl();
    c.invalidate(activeServerUrlProvider);
    expect(c.read(activeServerUrlProvider), Uri.parse('https://api.test'));
  });

  test('switchTo clears stored upload sessions and files', () async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await PreferencesRepository.open();
    final temp = await Directory.systemTemp.createTemp('postit-server-switch-');
    addTearDown(() async {
      if (await temp.exists()) await temp.delete(recursive: true);
    });
    final files = UploadFiles(root: () async => temp);
    final owned = await files.adopt(
      PickedMediaFile(
        path: (File('${temp.path}/src.bin')..writeAsBytesSync([1, 2])).path,
        name: 'src.bin',
        size: 2,
        ownedTempCopy: true,
      ),
    );
    await UploadSessionStore(prefs).save(
      StoredUploadSession(
        sessionId: 's1',
        serverUrl: 'https://api.test',
        userId: 'u1',
        ownerId: null,
        storedFile: owned.storedFile,
        fileName: 'src.bin',
        size: 2,
        chunkMax: 2,
        expiresAtMs: DateTime.utc(2099).millisecondsSinceEpoch,
        idempotencyKey: 'k1',
      ),
    );
    expect((await files.resolve(owned.storedFile)).existsSync(), isTrue);
    final adapter = ScriptedAdapter((o) async => ScriptedAdapter.json(200, authConfig()));
    final manager = SessionManager(client: FakeAuthClient(), store: MemoryStore(), revoke: (_) async {});
    final c = ProviderContainer(
      retry: (retryCount, error) => null,
      overrides: [
        appConfigProvider.overrideWithValue(config),
        preferencesProvider.overrideWithValue(prefs),
        sessionStoreProvider.overrideWithValue(MemoryStore()),
        platformProvider.overrideWithValue(MobilePlatform.android),
        uploadFilesProvider.overrideWithValue(files),
        serverProbeDioProvider.overrideWithValue(
          (url) => Dio(BaseOptions(baseUrl: url.toString()))..httpClientAdapter = adapter,
        ),
        sessionManagerProvider.overrideWith((ref) async => manager),
      ],
    );
    addTearDown(c.dispose);
    await c.read(sessionManagerProvider.future);

    await c.read(serverSwitcherProvider).switchTo(Uri.parse('https://new.test'));
    await Future<void>.delayed(const Duration(milliseconds: 100));

    expect(
      await UploadSessionStore(prefs).listFor(serverUrl: 'https://api.test', userId: 'u1', now: DateTime.now()),
      isEmpty,
    );
    expect((await files.resolve(owned.storedFile)).existsSync(), isFalse);
  });

  test('switchTo clears uploads on first launch with no session', () async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await PreferencesRepository.open();
    final temp = await Directory.systemTemp.createTemp('postit-server-switch-first-');
    addTearDown(() async {
      if (await temp.exists()) await temp.delete(recursive: true);
    });
    final files = UploadFiles(root: () async => temp);
    final adapter = ScriptedAdapter((o) async => ScriptedAdapter.json(200, authConfig()));
    final c = ProviderContainer(
      retry: (retryCount, error) => null,
      overrides: [
        appConfigProvider.overrideWithValue(config),
        preferencesProvider.overrideWithValue(prefs),
        sessionStoreProvider.overrideWithValue(MemoryStore()),
        platformProvider.overrideWithValue(MobilePlatform.android),
        uploadFilesProvider.overrideWithValue(files),
        serverProbeDioProvider.overrideWithValue(
          (url) => Dio(BaseOptions(baseUrl: url.toString()))..httpClientAdapter = adapter,
        ),
        sessionManagerProvider.overrideWith((ref) async => throw const ApiError(0, 'network')),
      ],
    );
    addTearDown(c.dispose);
    await expectLater(c.read(sessionManagerProvider.future), throwsA(isA<ApiError>()));

    await c.read(serverSwitcherProvider).switchTo(Uri.parse('https://new.test'));

    expect(prefs.serverUrl, 'https://new.test');
    expect(prefs.serverChosen, isTrue);
  });
}
