import 'dart:ui' show Locale;

import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:postit/api/exports.dart';
import 'package:postit/data/auth/session_manager.dart';
import 'package:postit/data/auth/session_store.dart';
import 'package:postit/data/config/app_config.dart';
import 'package:postit/data/push/local_notifications_service.dart';
import 'package:postit/data/push/polling_scheduler.dart';
import 'package:postit/data/push/unified_push_service.dart';
import 'package:postit/data/push/unread_poll_runner.dart';
import 'package:postit/data/push/workmanager_scheduler.dart';
import 'package:postit/data/repositories/preferences_repository.dart';
import 'package:postit/data/repositories/push_repository.dart';
import 'package:postit/l10n/gen/app_localizations.dart';
import 'package:postit/state/providers.dart';
import 'package:postit/state/push.dart';
import 'package:postit/state/server.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:workmanager/workmanager.dart';

import '../../helpers/fake_push.dart';
import '../../helpers/fake_users.dart';
import '../../helpers/fakes.dart';
import '../../helpers/scripted_adapter.dart';

final _config = AppConfig.parse(apiBaseUrl: 'https://api.test', env: 'production');
final _l = lookupAppLocalizations(const Locale('en'));

const _newestA = '0190a000-0000-7000-8000-000000000001';
const _newestB = '0190a000-0000-7000-8000-000000000002';
const _newestC = '0190a000-0000-7000-8000-000000000003';

String _tag(int count, String newest) => 'W/"$count-$newest"';

/// A scripted postit server, IdP, and unread-count endpoint behind one adapter.
class _FakeServer {
  _FakeServer({
    this.androidClientId = 'android-id',
    this.tokenResponse = const {'access_token': 'access-1', 'refresh_token': 'rt-2', 'id_token': 'id-2'},
    this.tokenStatus = 200,
    this.count = 0,
    this.etag,
    this.unreadStatus = 200,
    this.unreadError,
  });

  String? androidClientId;
  String? iosClientId = 'ios-id';
  String issuer = 'https://idp.test';
  String tokenEndpoint = 'https://idp.test/oauth/token';
  Map<String, Object?> tokenResponse;
  int tokenStatus;
  int count;
  String? etag;
  int unreadStatus;
  Map<String, Object?>? unreadError;

  /// Runs as the token endpoint answers, before the runner sees the response.
  void Function()? duringTokenRefresh;

  /// Runs as the unread-count endpoint answers, before the runner sees the response.
  void Function()? duringUnread;

  late final ScriptedAdapter adapter = ScriptedAdapter(_respond);

  Dio dioFor(Uri url) => Dio(BaseOptions(baseUrl: url.toString()))..httpClientAdapter = adapter;

  List<RequestOptions> get requests => adapter.requests;
  Iterable<RequestOptions> get tokenRequests => requests.where((r) => r.uri.path == '/oauth/token');
  Iterable<RequestOptions> get unreadRequests =>
      requests.where((r) => r.uri.path == '/api/v1/notifications/unread-count');

  Future<ResponseBody> _respond(RequestOptions o) async {
    final path = o.uri.path;
    if (path == '/api/v1/auth/config') {
      return ScriptedAdapter.json(200, {
        'issuer': issuer,
        'client_id': 'web',
        'android_client_id': androidClientId,
        'ios_client_id': iosClientId,
        'scopes': ['openid'],
      });
    }
    if (path == '/.well-known/openid-configuration') {
      return ScriptedAdapter.json(200, {'token_endpoint': tokenEndpoint});
    }
    if (path == '/oauth/token') {
      duringTokenRefresh?.call();
      return ScriptedAdapter.json(tokenStatus, tokenResponse);
    }
    if (path == '/api/v1/notifications/unread-count') {
      duringUnread?.call();
      if (unreadError != null) return ScriptedAdapter.json(unreadStatus, unreadError);
      if (unreadStatus == 304) {
        return ResponseBody.fromString(
          '',
          304,
          headers: {
            if (etag != null) 'etag': [etag!],
          },
        );
      }
      return ScriptedAdapter.json(
        unreadStatus,
        {'count': count},
        headers: {
          if (etag != null) 'etag': [etag!],
        },
      );
    }
    fail('unexpected ${o.method} ${o.uri}');
  }
}

Future<PreferencesRepository> _prefs([Map<String, Object> initial = const {}]) async {
  SharedPreferences.setMockInitialValues(initial);
  return PreferencesRepository.open();
}

String? _header(RequestOptions o, String name) {
  for (final entry in o.headers.entries) {
    if (entry.key.toLowerCase() == name.toLowerCase()) return entry.value?.toString();
  }
  return null;
}

Map<String, String> _form(RequestOptions o) {
  final data = o.data;
  if (data is String) return Uri.splitQueryString(data);
  if (data is Map) return {for (final entry in data.entries) '${entry.key}': '${entry.value}'};
  return const {};
}

UnreadPollRunner _runner({
  required PreferencesRepository prefs,
  required SessionStore store,
  required LocalNotificationsGateway notifications,
  required Dio Function(Uri) dioFor,
  MobilePlatform platform = MobilePlatform.android,
  DateTime Function()? clock,
}) => UnreadPollRunner(
  preferences: prefs,
  store: store,
  notifications: notifications,
  config: _config,
  platform: platform,
  dioFor: dioFor,
  localizations: _l,
  clock: clock ?? () => DateTime.utc(2027, 1, 1, 12),
);

MemoryStore _sessionStore() => MemoryStore(const StoredSession(refreshToken: 'rt-1', idToken: 'id-1'));

void main() {
  group('parseUnreadEtag', () {
    test('reads the count and the newest unread id', () {
      expect(parseUnreadEtag(_tag(3, _newestA)), (count: 3, newest: _newestA));
    });

    test('reads 0 as no newest unread', () {
      expect(parseUnreadEtag(_tag(0, '0')), (count: 0, newest: null));
    });

    test('returns null for anything else', () {
      expect(parseUnreadEtag(null), isNull);
      expect(parseUnreadEtag(''), isNull);
      expect(parseUnreadEtag('"3-$_newestA"'), isNull);
      expect(parseUnreadEtag('W/"3-"'), isNull);
      expect(parseUnreadEtag('W/"x-$_newestA"'), isNull);
      expect(parseUnreadEtag('W/"3-$_newestA'), isNull);
      expect(parseUnreadEtag('garbage'), isNull);
    });
  });

  group('UnreadPollRunner', () {
    test('no stored session makes zero requests', () async {
      final prefs = await _prefs();
      final server = _FakeServer();
      final notifications = FakeLocalNotifications();
      final ok = await _runner(
        prefs: prefs,
        store: MemoryStore(),
        notifications: notifications,
        dioFor: server.dioFor,
      ).run();

      expect(ok, isTrue);
      expect(server.requests, isEmpty);
      expect(notifications.summaries, isEmpty);
    });

    test('an app that polled less than 2 minutes ago makes zero requests', () async {
      final now = DateTime.utc(2027, 1, 1, 12);
      final prefs = await _prefs();
      await prefs.setForegroundPolledAt(now.subtract(const Duration(minutes: 1, seconds: 59)));
      final server = _FakeServer();
      final ok = await _runner(
        prefs: prefs,
        store: _sessionStore(),
        notifications: FakeLocalNotifications(),
        dioFor: server.dioFor,
        clock: () => now,
      ).run();

      expect(ok, isTrue);
      expect(server.requests, isEmpty);
    });

    test('a foreground poll 2 minutes old no longer skips the background poll', () async {
      final now = DateTime.utc(2027, 1, 1, 12);
      final prefs = await _prefs();
      await prefs.setForegroundPolledAt(now.subtract(const Duration(minutes: 2)));
      final server = _FakeServer(etag: _tag(0, '0'));
      final ok = await _runner(
        prefs: prefs,
        store: _sessionStore(),
        notifications: FakeLocalNotifications(),
        dioFor: server.dioFor,
        clock: () => now,
      ).run();

      expect(ok, isTrue);
      expect(server.unreadRequests, hasLength(1));
    });

    test('refreshes the access token and writes a rotated refresh token back', () async {
      final prefs = await _prefs();
      final store = _sessionStore();
      final server = _FakeServer(etag: _tag(0, '0'));
      final notifications = FakeLocalNotifications();
      final ok = await _runner(prefs: prefs, store: store, notifications: notifications, dioFor: server.dioFor).run();

      expect(ok, isTrue);
      expect(server.requests.map((r) => r.uri.path), [
        '/api/v1/auth/config',
        '/.well-known/openid-configuration',
        '/oauth/token',
        '/api/v1/notifications/unread-count',
      ]);
      final token = server.tokenRequests.single;
      expect(token.method, 'POST');
      expect(token.uri.toString(), 'https://idp.test/oauth/token');
      expect(_header(token, 'content-type'), contains('application/x-www-form-urlencoded'));
      expect(_form(token), {'grant_type': 'refresh_token', 'client_id': 'android-id', 'refresh_token': 'rt-1'});
      final unread = server.unreadRequests.single;
      expect(_header(unread, 'authorization'), 'Bearer access-1');

      expect(store.value?.refreshToken, 'rt-2');
      expect(store.value?.idToken, 'id-2');
      expect(notifications.summaries, isEmpty);
      expect(prefs.unreadPollEtag, _tag(0, '0'));
    });

    test('uses the iOS client ID on iOS', () async {
      final prefs = await _prefs();
      final server = _FakeServer(etag: _tag(0, '0'));
      await _runner(
        prefs: prefs,
        store: _sessionStore(),
        notifications: FakeLocalNotifications(),
        dioFor: server.dioFor,
        platform: MobilePlatform.ios,
      ).run();

      expect(_form(server.tokenRequests.single)['client_id'], 'ios-id');
    });

    test('a platform with no client ID stops after the auth config', () async {
      final prefs = await _prefs();
      final server = _FakeServer(androidClientId: null);
      final store = _sessionStore();
      final ok = await _runner(
        prefs: prefs,
        store: store,
        notifications: FakeLocalNotifications(),
        dioFor: server.dioFor,
      ).run();

      expect(ok, isTrue);
      expect(server.requests.map((r) => r.uri.path), ['/api/v1/auth/config']);
      expect(store.value?.refreshToken, 'rt-1');
    });

    test('uses the stored server URL when valid and the configured one when not', () async {
      final saved = await _prefs();
      await saved.setServerUrl('https://saved.test');
      final serverA = _FakeServer(etag: _tag(0, '0'));
      await _runner(
        prefs: saved,
        store: _sessionStore(),
        notifications: FakeLocalNotifications(),
        dioFor: serverA.dioFor,
      ).run();
      expect(serverA.unreadRequests.single.uri.host, 'saved.test');

      final invalid = await _prefs();
      await invalid.setServerUrl('http://insecure.test');
      final serverB = _FakeServer(etag: _tag(0, '0'));
      await _runner(
        prefs: invalid,
        store: _sessionStore(),
        notifications: FakeLocalNotifications(),
        dioFor: serverB.dioFor,
      ).run();
      expect(serverB.unreadRequests.single.uri.host, 'api.test');
    });

    test('writes nothing when the store was cleared during the refresh', () async {
      final prefs = await _prefs();
      final store = _sessionStore();
      final server = _FakeServer(etag: _tag(0, '0'))
        ..duringTokenRefresh = () {
          store.value = null;
        };
      final ok = await _runner(
        prefs: prefs,
        store: store,
        notifications: FakeLocalNotifications(),
        dioFor: server.dioFor,
      ).run();

      expect(ok, isTrue);
      expect(store.value, isNull);
      expect(server.unreadRequests, isEmpty);
    });

    test('a sign-out during a non-rotating refresh makes no unread request', () async {
      final prefs = await _prefs();
      final store = _sessionStore();
      final server = _FakeServer(tokenResponse: const {'access_token': 'access-1'})
        ..duringTokenRefresh = () {
          store.value = null;
        };
      final notifications = FakeLocalNotifications();
      final ok = await _runner(prefs: prefs, store: store, notifications: notifications, dioFor: server.dioFor).run();

      expect(ok, isTrue);
      expect(store.value, isNull);
      expect(server.tokenRequests, hasLength(1));
      expect(server.unreadRequests, isEmpty);
      expect(prefs.unreadPollEtag, isNull);
      expect(notifications.summaries, isEmpty);
    });

    test('a sign-out while unread-count is in flight saves no tag and does not notify', () async {
      final prefs = await _prefs();
      await prefs.setUnreadPollEtag(_tag(1, _newestA));
      final store = _sessionStore();
      final server = _FakeServer(count: 3, etag: _tag(3, _newestB))
        ..duringUnread = () {
          store.value = null;
        };
      final notifications = FakeLocalNotifications();
      final ok = await _runner(prefs: prefs, store: store, notifications: notifications, dioFor: server.dioFor).run();

      expect(ok, isTrue);
      expect(server.unreadRequests, hasLength(1));
      expect(prefs.unreadPollEtag, _tag(1, _newestA));
      expect(notifications.summaries, isEmpty);
    });

    test('writes nothing when the store holds another token after the refresh', () async {
      final prefs = await _prefs();
      final store = _sessionStore();
      final server = _FakeServer(etag: _tag(0, '0'))
        ..duringTokenRefresh = () {
          store.value = const StoredSession(refreshToken: 'app-rotated', idToken: 'id-app');
        };
      final ok = await _runner(
        prefs: prefs,
        store: store,
        notifications: FakeLocalNotifications(),
        dioFor: server.dioFor,
      ).run();

      expect(ok, isTrue);
      expect(store.value?.refreshToken, 'app-rotated');
      expect(store.value?.idToken, 'id-app');
      expect(server.unreadRequests, isEmpty);
    });

    test('sends If-None-Match when an ETag is stored and shows nothing on 304', () async {
      final prefs = await _prefs();
      await prefs.setUnreadPollEtag(_tag(2, _newestA));
      final server = _FakeServer(unreadStatus: 304, etag: _tag(2, _newestA));
      final notifications = FakeLocalNotifications();
      final ok = await _runner(
        prefs: prefs,
        store: _sessionStore(),
        notifications: notifications,
        dioFor: server.dioFor,
      ).run();

      expect(ok, isTrue);
      expect(_header(server.unreadRequests.single, 'if-none-match'), _tag(2, _newestA));
      expect(notifications.summaries, isEmpty);
      expect(prefs.unreadPollEtag, _tag(2, _newestA));
    });

    test('first poll with no previous tag records the baseline without notifying', () async {
      final prefs = await _prefs();
      final server = _FakeServer(count: 2, etag: _tag(2, _newestA));
      final notifications = FakeLocalNotifications();
      final ok = await _runner(
        prefs: prefs,
        store: _sessionStore(),
        notifications: notifications,
        dioFor: server.dioFor,
      ).run();

      expect(ok, isTrue);
      expect(_header(server.unreadRequests.single, 'if-none-match'), isNull);
      expect(prefs.unreadPollEtag, _tag(2, _newestA));
      expect(notifications.summaries, isEmpty);
    });

    test('a newer newest ID fires showUnreadSummary with a higher count', () async {
      final prefs = await _prefs();
      await prefs.setUnreadPollEtag(_tag(1, _newestA));
      final server = _FakeServer(count: 3, etag: _tag(3, _newestB));
      final notifications = FakeLocalNotifications();
      final ok = await _runner(
        prefs: prefs,
        store: _sessionStore(),
        notifications: notifications,
        dioFor: server.dioFor,
      ).run();

      expect(ok, isTrue);
      expect(prefs.unreadPollEtag, _tag(3, _newestB));
      expect(notifications.summaries, hasLength(1));
      expect(notifications.summaries.single.title, _l.push_unread_title);
      expect(notifications.summaries.single.body, _l.push_unread_body(3));
    });

    test('a newer newest ID fires showUnreadSummary when the count stays the same', () async {
      final prefs = await _prefs();
      await prefs.setUnreadPollEtag(_tag(1, _newestA));
      final server = _FakeServer(count: 1, etag: _tag(1, _newestB));
      final notifications = FakeLocalNotifications();
      final ok = await _runner(
        prefs: prefs,
        store: _sessionStore(),
        notifications: notifications,
        dioFor: server.dioFor,
      ).run();

      expect(ok, isTrue);
      expect(notifications.summaries, hasLength(1));
      expect(notifications.summaries.single.body, _l.push_unread_body(1));
    });

    test('an older newest ID with a lower count updates the tag without firing', () async {
      final prefs = await _prefs();
      await prefs.setUnreadPollEtag(_tag(3, _newestC));
      final server = _FakeServer(count: 2, etag: _tag(2, _newestB));
      final notifications = FakeLocalNotifications();
      final ok = await _runner(
        prefs: prefs,
        store: _sessionStore(),
        notifications: notifications,
        dioFor: server.dioFor,
      ).run();

      expect(ok, isTrue);
      expect(prefs.unreadPollEtag, _tag(2, _newestB));
      expect(notifications.summaries, isEmpty);
    });

    test('no unread after unread fired once is quiet', () async {
      final prefs = await _prefs();
      await prefs.setUnreadPollEtag(_tag(2, _newestA));
      final server = _FakeServer(count: 0, etag: _tag(0, '0'));
      final notifications = FakeLocalNotifications();
      await _runner(prefs: prefs, store: _sessionStore(), notifications: notifications, dioFor: server.dioFor).run();

      expect(prefs.unreadPollEtag, _tag(0, '0'));
      expect(notifications.summaries, isEmpty);
    });

    test('an unparsable new tag falls back to comparing counts', () async {
      final prefs = await _prefs();
      await prefs.setUnreadPollEtag(_tag(1, _newestA));
      final server = _FakeServer(count: 2, etag: 'not-a-tag');
      final notifications = FakeLocalNotifications();
      await _runner(prefs: prefs, store: _sessionStore(), notifications: notifications, dioFor: server.dioFor).run();

      expect(prefs.unreadPollEtag, 'not-a-tag');
      expect(notifications.summaries, hasLength(1));
      expect(notifications.summaries.single.body, _l.push_unread_body(2));
    });

    test('an unparsable new tag with an unchanged count stays quiet', () async {
      final prefs = await _prefs();
      await prefs.setUnreadPollEtag(_tag(2, _newestA));
      final server = _FakeServer(count: 2, etag: 'not-a-tag');
      final notifications = FakeLocalNotifications();
      await _runner(prefs: prefs, store: _sessionStore(), notifications: notifications, dioFor: server.dioFor).run();

      expect(prefs.unreadPollEtag, 'not-a-tag');
      expect(notifications.summaries, isEmpty);
    });

    test('an unparsable previous tag falls back to comparing the count with zero', () async {
      final prefs = await _prefs();
      await prefs.setUnreadPollEtag('not-a-tag');
      final server = _FakeServer(count: 1, etag: _tag(1, _newestA));
      final notifications = FakeLocalNotifications();
      await _runner(prefs: prefs, store: _sessionStore(), notifications: notifications, dioFor: server.dioFor).run();

      expect(notifications.summaries, hasLength(1));
      expect(notifications.summaries.single.body, _l.push_unread_body(1));
    });

    test('invalid_grant from the token endpoint does not clear the session store and returns true', () async {
      final prefs = await _prefs();
      final store = _sessionStore();
      final server = _FakeServer(tokenStatus: 400, tokenResponse: const {'error': 'invalid_grant'});
      final notifications = FakeLocalNotifications();
      final ok = await _runner(prefs: prefs, store: store, notifications: notifications, dioFor: server.dioFor).run();

      expect(ok, isTrue);
      expect(store.value?.refreshToken, 'rt-1');
      expect(store.value?.idToken, 'id-1');
      expect(server.unreadRequests, isEmpty);
      expect(notifications.summaries, isEmpty);
    });

    test('a 401 from the unread endpoint keeps the session store and returns true', () async {
      final prefs = await _prefs();
      final store = _sessionStore();
      final server = _FakeServer(
        tokenResponse: const {'access_token': 'access-1'},
        unreadStatus: 401,
        unreadError: const {'code': 'unauthenticated'},
      );
      final notifications = FakeLocalNotifications();
      final ok = await _runner(prefs: prefs, store: store, notifications: notifications, dioFor: server.dioFor).run();

      expect(ok, isTrue);
      expect(store.value?.refreshToken, 'rt-1');
      expect(notifications.summaries, isEmpty);
    });

    test('a network failure returns true and keeps the session', () async {
      final prefs = await _prefs();
      final store = _sessionStore();
      final dio = Dio(BaseOptions(baseUrl: 'https://api.test'))
        ..httpClientAdapter = ScriptedAdapter(
          (o) async => throw DioException.connectionError(requestOptions: o, reason: 'offline'),
        );
      final ok = await _runner(
        prefs: prefs,
        store: store,
        notifications: FakeLocalNotifications(),
        dioFor: (_) => dio,
      ).run();

      expect(ok, isTrue);
      expect(store.value?.refreshToken, 'rt-1');
    });
  });

  group('WorkmanagerPollingScheduler', () {
    test('registers the periodic unread poll once and cancels it by unique name', () async {
      TestWidgetsFlutterBinding.ensureInitialized();
      // The first Workmanager() installs the host's own platform (WorkmanagerLinux on CI), which
      // would replace the fake, so create it before the fake goes in.
      final workmanager = Workmanager();
      final previous = WorkmanagerPlatform.instance;
      final fake = _FakeWorkmanagerPlatform();
      WorkmanagerPlatform.instance = fake;
      addTearDown(() => WorkmanagerPlatform.instance = previous);

      expect(unreadPollTaskName, 'io.github.asm2025.postit.unreadPoll');
      final scheduler = WorkmanagerPollingScheduler(workmanager: workmanager);
      await scheduler.enable();

      expect(fake.initializeCalls, 1);
      expect(fake.registered, hasLength(1));
      final registration = fake.registered.single;
      expect(registration.uniqueName, unreadPollTaskName);
      expect(registration.taskName, unreadPollTaskName);
      expect(registration.frequency, const Duration(minutes: 15));
      expect(registration.initialDelay, const Duration(minutes: 15));
      expect(registration.existingWorkPolicy, ExistingPeriodicWorkPolicy.keep);
      expect(registration.constraints?.networkType, NetworkType.connected);

      await scheduler.enable();
      expect(fake.initializeCalls, 1);
      expect(fake.registered, hasLength(2));

      await scheduler.disable();
      expect(fake.cancelled, [unreadPollTaskName]);
    });
  });

  group('PushController polling fallback', () {
    test('enables polling on iOS', () async {
      final prefs = await _prefs();
      final manager = await _signedIn();
      final polling = FakePollingScheduler();
      final c = _pushContainer(prefs: prefs, manager: manager, platform: MobilePlatform.ios, polling: polling);

      await _waitFor(() => c.read(pushControllerProvider).mode == PushMode.pollingFallback, reason: 'iOS fallback');
      expect(c.read(pushControllerProvider).serverPushEnabled, isFalse);
      expect(polling.enableCalls, 1);
      expect(polling.disableCalls, 0);
    });

    test('enables polling on Android without a distributor', () async {
      final prefs = await _prefs();
      final manager = await _signedIn();
      final polling = FakePollingScheduler();
      final c = _pushContainer(
        prefs: prefs,
        manager: manager,
        platform: MobilePlatform.android,
        unifiedPush: FakeUnifiedPushGateway(distributors: []),
        polling: polling,
      );

      await _waitFor(() => c.read(pushControllerProvider).mode == PushMode.pollingFallback, reason: 'Android fallback');
      final state = c.read(pushControllerProvider);
      expect(state.serverPushEnabled, isTrue);
      expect(state.hasDistributor, isFalse);
      expect(polling.enableCalls, 1);
      expect(polling.disableCalls, 0);
    });

    test('enables polling on Android when server push is disabled', () async {
      final prefs = await _prefs();
      final manager = await _signedIn();
      final polling = FakePollingScheduler();
      final c = _pushContainer(
        prefs: prefs,
        manager: manager,
        platform: MobilePlatform.android,
        pushRepository: FakePushRepository(),
        polling: polling,
      );

      await _waitFor(
        () => c.read(pushControllerProvider).mode == PushMode.pollingFallback,
        reason: 'disabled push fallback',
      );
      expect(c.read(pushControllerProvider).serverPushEnabled, isFalse);
      expect(polling.enableCalls, 1);
    });

    test('disables polling when UnifiedPush registers', () async {
      final prefs = await _prefs();
      final manager = await _signedIn();
      final polling = FakePollingScheduler();
      final gateway = FakeUnifiedPushGateway(distributors: ['dist-a']);
      final c = _pushContainer(
        prefs: prefs,
        manager: manager,
        platform: MobilePlatform.android,
        unifiedPush: gateway,
        polling: polling,
      );

      await _waitFor(() => gateway.registeredVapids.isNotEmpty, reason: 'UnifiedPush register');
      expect(polling.enableCalls, 0);
      gateway.emitEndpoint(const UnifiedPushRegistration(endpoint: 'https://push.example/ep', p256dh: 'p', auth: 'a'));
      await _waitFor(() => c.read(pushControllerProvider).mode == PushMode.unifiedPush, reason: 'unifiedPush state');
      expect(polling.disableCalls, 1);
    });

    test('disables polling on sign-out', () async {
      final prefs = await _prefs();
      final manager = await _signedIn();
      final polling = FakePollingScheduler();
      final c = _pushContainer(
        prefs: prefs,
        manager: manager,
        platform: MobilePlatform.android,
        unifiedPush: FakeUnifiedPushGateway(distributors: []),
        polling: polling,
      );

      await _waitFor(
        () => c.read(pushControllerProvider).mode == PushMode.pollingFallback,
        reason: 'fallback before sign-out',
      );
      expect(polling.enableCalls, 1);
      await c.read(sessionManagerProvider.future);
      await c.read(signOutControllerProvider).signOut();

      expect(polling.disableCalls, greaterThanOrEqualTo(1));
      expect(manager.state.value, const SessionState.signedOut());
    });

    test('disables polling on a server switch', () async {
      final prefs = await _prefs();
      final manager = await _signedIn();
      final polling = FakePollingScheduler();
      final authAdapter = ScriptedAdapter(
        (o) async => ScriptedAdapter.json(200, {
          'issuer': 'https://idp.new.test',
          'client_id': 'web',
          'android_client_id': 'android-id',
          'ios_client_id': null,
          'scopes': ['openid'],
        }),
      );
      final apiAdapter = ScriptedAdapter((o) async => ScriptedAdapter.json(200, const <Object?>[]));
      final c = _pushContainer(
        prefs: prefs,
        manager: manager,
        platform: MobilePlatform.android,
        unifiedPush: FakeUnifiedPushGateway(distributors: []),
        polling: polling,
        extra: [
          serverProbeDioProvider.overrideWithValue(
            (url) => Dio(BaseOptions(baseUrl: url.toString()))..httpClientAdapter = authAdapter,
          ),
          apiDioProvider.overrideWithValue(
            Dio(BaseOptions(baseUrl: 'https://api.test'))..httpClientAdapter = apiAdapter,
          ),
        ],
      );

      await _waitFor(
        () => c.read(pushControllerProvider).mode == PushMode.pollingFallback,
        reason: 'fallback before server switch',
      );
      expect(polling.enableCalls, 1);
      await c.read(sessionManagerProvider.future);
      await c.read(serverSwitcherProvider).switchTo(Uri.parse('https://new.test'));

      expect(polling.disableCalls, greaterThanOrEqualTo(1));
      expect(manager.state.value, const SessionState.signedOut());
      expect(prefs.serverUrl, 'https://new.test');
    });
  });
}

Future<SessionManager> _signedIn() async {
  final manager = SessionManager(
    client: FakeAuthClient(),
    store: MemoryStore(),
    revoke: (_) async {},
    wait: (_) async {},
  );
  await manager.signIn();
  return manager;
}

ProviderContainer _pushContainer({
  required PreferencesRepository prefs,
  required SessionManager manager,
  required MobilePlatform platform,
  PollingSchedulerGateway? polling,
  PushRepository? pushRepository,
  UnifiedPushGateway? unifiedPush,
  List<Override> extra = const [],
}) {
  final c = ProviderContainer(
    retry: (retryCount, error) => null,
    overrides: [
      appConfigProvider.overrideWithValue(_config),
      preferencesProvider.overrideWithValue(prefs),
      sessionManagerProvider.overrideWith((ref) async => manager),
      meProvider.overrideWith((ref) async => fakeMe(StatusDto.active)),
      platformProvider.overrideWithValue(platform),
      pushRepositoryProvider.overrideWithValue(pushRepository ?? FakePushRepository(vapidKey: 'vapid')),
      localNotificationsProvider.overrideWithValue(FakeLocalNotifications()),
      unifiedPushProvider.overrideWithValue(unifiedPush ?? FakeUnifiedPushGateway()),
      pollingSchedulerProvider.overrideWithValue(polling ?? FakePollingScheduler()),
      ...extra,
    ],
  );
  addTearDown(c.dispose);
  c.listen(pushControllerProvider, (_, _) {});
  return c;
}

Future<void> _waitFor(bool Function() condition, {String reason = 'condition'}) async {
  for (var i = 0; i < 500; i++) {
    if (condition()) return;
    await Future<void>.delayed(Duration.zero);
  }
  fail('Timed out waiting for $reason');
}

class _FakeWorkmanagerPlatform extends WorkmanagerPlatform {
  int initializeCalls = 0;
  final registered =
      <
        ({
          String uniqueName,
          String taskName,
          Duration? frequency,
          Duration? initialDelay,
          Constraints? constraints,
          ExistingPeriodicWorkPolicy? existingWorkPolicy,
        })
      >[];
  final cancelled = <String>[];

  @override
  Future<void> initialize(Function callbackDispatcher, {bool isInDebugMode = false}) async {
    initializeCalls++;
  }

  @override
  Future<void> registerPeriodicTask(
    String uniqueName,
    String taskName, {
    Duration? frequency,
    Duration? flexInterval,
    Map<String, dynamic>? inputData,
    Duration? initialDelay,
    Constraints? constraints,
    ExistingPeriodicWorkPolicy? existingWorkPolicy,
    BackoffPolicy? backoffPolicy,
    Duration? backoffPolicyDelay,
    String? tag,
    ForegroundServiceConfig? foregroundServiceConfig,
  }) async {
    registered.add((
      uniqueName: uniqueName,
      taskName: taskName,
      frequency: frequency,
      initialDelay: initialDelay,
      constraints: constraints,
      existingWorkPolicy: existingWorkPolicy,
    ));
  }

  @override
  Future<void> cancelByUniqueName(String uniqueName) async {
    cancelled.add(uniqueName);
  }
}
