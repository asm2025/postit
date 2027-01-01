import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:postit/api/exports.dart';
import 'package:postit/data/auth/session_manager.dart';
import 'package:postit/data/auth/session_store.dart';
import 'package:postit/data/config/app_config.dart';
import 'package:postit/data/http/api_error.dart';
import 'package:postit/data/push/local_notifications_service.dart';
import 'package:postit/data/push/polling_scheduler.dart';
import 'package:postit/data/push/unified_push_service.dart';
import 'package:postit/data/repositories/me_repository.dart';
import 'package:postit/data/repositories/preferences_repository.dart';
import 'package:postit/data/repositories/push_repository.dart';
import 'package:postit/state/providers.dart';
import 'package:postit/state/publishing.dart'
    show AppForegroundController, PublishCancel, appForegroundProvider, publishSchedulerProvider;
import 'package:postit/state/push.dart';
import 'package:postit/state/server.dart';
import 'package:postit/ui/app.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../helpers/fake_push.dart';
import '../helpers/fake_users.dart';
import '../helpers/fakes.dart';
import '../helpers/harness.dart';
import '../helpers/scripted_adapter.dart';

final _config = AppConfig.parse(apiBaseUrl: 'https://api.test', env: 'development');

class _TestForeground extends AppForegroundController {
  _TestForeground(this.initial);
  final bool initial;

  @override
  bool build() => initial;

  void set(bool value) => state = value;
}

class _FakeTimers {
  final scheduled = <({Duration delay, void Function() callback})>[];
  final _active = <void Function(), bool>{};

  PublishCancel call(Duration duration, void Function() callback) {
    scheduled.add((delay: duration, callback: callback));
    _active[callback] = true;
    return () => _active[callback] = false;
  }

  void fireLastActive() {
    for (var i = scheduled.length - 1; i >= 0; i--) {
      final callback = scheduled[i].callback;
      if (_active[callback] == true) {
        _active[callback] = false;
        callback();
        return;
      }
    }
    fail('no active scheduled callback');
  }

  int get activeCount => _active.values.where((active) => active).length;
}

class _LoggingStore extends MemoryStore {
  _LoggingStore(this.log);
  final List<String> log;

  @override
  Future<void> clear() async {
    log.add('store.clear');
    return super.clear();
  }
}

class _DeletingMeRepo implements MeRepository {
  final deleted = <String>[];

  @override
  Future<MeDto> get() async => fakeMe(StatusDto.active);

  @override
  Future<PreferencesDto> getPreferences() async => fakePreferences('en-US');

  @override
  Future<PreferencesDto> updatePreferences(UpdatePreferences body) => throw UnimplementedError();

  @override
  Future<PreferencesDto> putPreferences(String locale) async => fakePreferences(locale);

  @override
  Future<PreferencesDto> updateCalendarWeek(Map<String, Object?> body) => throw UnimplementedError();

  @override
  Future<void> delete(String displayName) async => deleted.add(displayName);
}

Future<void> _settle([int turns = 20]) async {
  for (var i = 0; i < turns; i++) {
    await Future<void>.delayed(Duration.zero);
  }
}

Future<void> _waitFor(bool Function() condition, {String reason = 'condition'}) async {
  for (var i = 0; i < 500; i++) {
    if (condition()) return;
    await Future<void>.delayed(Duration.zero);
  }
  fail('Timed out waiting for $reason');
}

Future<PreferencesRepository> _openPrefs([Map<String, Object> initial = const {}]) async {
  SharedPreferences.setMockInitialValues(initial);
  return PreferencesRepository.open();
}

Future<PreferencesRepository> _prefsWithEndpoint({String id = 'ep-7', String etag = 'W/"1-0"'}) async {
  final prefs = await _openPrefs();
  await prefs.setPushEndpointId(id);
  await prefs.setPushEndpointServerUrl(_config.apiBaseUrl.toString());
  await prefs.setUnreadPollEtag(etag);
  return prefs;
}

Future<SessionManager> _signedIn({SessionStore? store, FakeAuthClient? client}) async {
  final manager = SessionManager(
    client: client ?? FakeAuthClient(),
    store: store ?? MemoryStore(),
    revoke: (_) async {},
  );
  await manager.signIn();
  return manager;
}

Dio _dioFor(ScriptedAdapter adapter) =>
    Dio(BaseOptions(baseUrl: _config.apiBaseUrl.toString()))..httpClientAdapter = adapter;

ProviderContainer _container(List<Override> overrides, {bool listenPush = true}) {
  final c = ProviderContainer(retry: (retryCount, error) => null, overrides: overrides);
  addTearDown(c.dispose);
  if (listenPush) c.listen(pushControllerProvider, (_, _) {});
  return c;
}

Uint8List _validMessageBytes() => Uint8List.fromList(
  utf8.encode(
    jsonEncode({
      'id': 'notice-1',
      'kind': 'delivery_failed',
      'title': 'Post failed',
      'body': 'Your post could not be published.',
      'tag': 'job-1',
    }),
  ),
);

/// A permission prompt the user never answers.
class _UnansweredNotifications extends FakeLocalNotifications {
  _UnansweredNotifications() : super(granted: false);

  @override
  Future<bool> requestPermission() {
    requestPermissionCalls++;
    return Completer<bool>().future;
  }
}

void main() {
  test('Android with VAPID and a distributor registers, stores only the endpoint id, and shows messages', () async {
    final prefs = await _openPrefs();
    final local = FakeLocalNotifications();
    final push = FakeUnifiedPushGateway(distributors: ['dist-a', 'dist-b'], currentDistributor: 'dist-a');
    final polling = FakePollingScheduler();
    Map<String, Object?>? posted;
    final adapter = ScriptedAdapter((o) async {
      if (o.method == 'GET' && o.path == '/api/v1/push/vapid-public-key') {
        return ScriptedAdapter.json(200, {'key': 'vapid-public-key'});
      }
      if (o.method == 'POST' && o.path == '/api/v1/me/push-endpoints') {
        final data = o.data;
        posted = data is String
            ? Map<String, Object?>.from(jsonDecode(data) as Map)
            : Map<String, Object?>.from(data as Map);
        return ScriptedAdapter.json(201, {'id': 'ep-42'});
      }
      fail('unexpected ${o.method} ${o.path}');
    });
    final manager = await _signedIn();
    final c = _container([
      appConfigProvider.overrideWithValue(_config),
      preferencesProvider.overrideWithValue(prefs),
      sessionManagerProvider.overrideWith((ref) async => manager),
      meProvider.overrideWith((ref) async => fakeMe(StatusDto.active)),
      platformProvider.overrideWithValue(MobilePlatform.android),
      apiDioProvider.overrideWithValue(_dioFor(adapter)),
      localNotificationsProvider.overrideWithValue(local),
      unifiedPushProvider.overrideWithValue(push),
      pollingSchedulerProvider.overrideWithValue(polling),
      publishSchedulerProvider.overrideWithValue(_FakeTimers().call),
    ]);

    await _waitFor(() => push.registeredVapids.isNotEmpty, reason: 'UnifiedPush register');
    expect(push.initialized, isTrue);
    expect(push.savedDistributors, ['dist-a']);
    expect(push.registeredVapids, ['vapid-public-key']);
    expect(local.initializeCalls, 1);

    push.emitEndpoint(
      const UnifiedPushRegistration(
        endpoint: 'https://push.example/ep',
        p256dh: 'p256dh-secret-value',
        auth: 'auth-secret-value',
      ),
    );
    await _waitFor(() => c.read(pushControllerProvider).mode == PushMode.unifiedPush, reason: 'unifiedPush state');

    expect(posted, isNotNull);
    expect(posted!['endpoint'], 'https://push.example/ep');
    expect(posted!['p256dh'], 'p256dh-secret-value');
    expect(posted!['auth'], 'auth-secret-value');
    expect(posted!['platform'], 'android');
    expect(posted!['device_label'], 'Android');

    final state = c.read(pushControllerProvider);
    expect(state.mode, PushMode.unifiedPush);
    expect(state.serverPushEnabled, isTrue);
    expect(state.hasDistributor, isTrue);
    expect(state.endpointId, 'ep-42');
    expect(polling.enableCalls, 0);
    expect(polling.disableCalls, 1);

    expect(prefs.pushEndpointId, 'ep-42');
    expect(prefs.pushEndpointServerUrl, 'https://api.test');
    final sp = await SharedPreferences.getInstance();
    for (final key in sp.getKeys()) {
      final value = sp.get(key).toString();
      expect(value, isNot(contains('https://push.example/ep')), reason: key);
      expect(value, isNot(contains('p256dh-secret-value')), reason: key);
      expect(value, isNot(contains('auth-secret-value')), reason: key);
    }

    push.emitMessage(_validMessageBytes(), true);
    await _settle();
    expect(local.shown, hasLength(1));
    expect(local.shown.single.id, 'notice-1');
    expect(local.shown.single.title, 'Post failed');

    push.emitMessage(_validMessageBytes(), false);
    push.emitMessage(Uint8List.fromList(utf8.encode('not json')), true);
    await _settle();
    expect(local.shown, hasLength(1));
  });

  test('a me refresh while active does not re-register, reset state, or clear the endpoint', () async {
    final prefs = await _openPrefs();
    final local = FakeLocalNotifications();
    final push = FakeUnifiedPushGateway(distributors: ['dist-a']);
    final polling = FakePollingScheduler();
    final repo = FakePushRepository(vapidKey: 'vapid', createdId: 'ep-survive');
    final manager = await _signedIn();
    var meCalls = 0;
    Completer<MeDto>? refreshGate;
    final c = _container([
      appConfigProvider.overrideWithValue(_config),
      preferencesProvider.overrideWithValue(prefs),
      sessionManagerProvider.overrideWith((ref) async => manager),
      meProvider.overrideWith((ref) async {
        meCalls++;
        if (meCalls == 1) return fakeMe(StatusDto.active);
        return (refreshGate ??= Completer<MeDto>()).future;
      }),
      platformProvider.overrideWithValue(MobilePlatform.android),
      pushRepositoryProvider.overrideWithValue(repo),
      localNotificationsProvider.overrideWithValue(local),
      unifiedPushProvider.overrideWithValue(push),
      pollingSchedulerProvider.overrideWithValue(polling),
      publishSchedulerProvider.overrideWithValue(_FakeTimers().call),
    ]);

    await _waitFor(() => push.registeredVapids.isNotEmpty, reason: 'initial register');
    push.emitEndpoint(const UnifiedPushRegistration(endpoint: 'https://push.example/ep', p256dh: 'p', auth: 'a'));
    await _waitFor(() => c.read(pushControllerProvider).mode == PushMode.unifiedPush, reason: 'unifiedPush');
    final before = c.read(pushControllerProvider);
    expect(before.endpointId, 'ep-survive');
    expect(prefs.pushEndpointId, 'ep-survive');

    // Home pull-to-refresh invalidates `/me`; the refresh is loading with the previous active
    // status retained.
    c.invalidate(meProvider);
    await _settle();
    expect(c.read(pushControllerProvider), before);
    expect(prefs.pushEndpointId, 'ep-survive');

    refreshGate!.complete(fakeMe(StatusDto.active));
    await _settle();

    expect(c.read(pushControllerProvider), before);
    expect(repo.registerCalls, 1);
    expect(repo.deletedIds, isEmpty);
    expect(push.registeredVapids, ['vapid']);
    expect(push.savedDistributors, ['dist-a']);
    expect(push.calls.where((call) => call == 'initialize').length, 1);
    expect(push.unregisterCalls, 0);
    expect(local.initializeCalls, 1);
    expect(prefs.pushEndpointId, 'ep-survive');
    expect(prefs.pushEndpointServerUrl, 'https://api.test');
    expect(polling.disableCalls, 1);
  });

  test('a me refresh while active does not cancel a pending network retry', () async {
    final prefs = await _openPrefs();
    final push = FakeUnifiedPushGateway(distributors: ['dist-a']);
    final polling = FakePollingScheduler();
    final timers = _FakeTimers();
    final repo = FakePushRepository(vapidKey: 'vapid');
    final manager = await _signedIn();
    var meCalls = 0;
    Completer<MeDto>? refreshGate;
    final c = _container([
      appConfigProvider.overrideWithValue(_config),
      preferencesProvider.overrideWithValue(prefs),
      sessionManagerProvider.overrideWith((ref) async => manager),
      meProvider.overrideWith((ref) async {
        meCalls++;
        if (meCalls == 1) return fakeMe(StatusDto.active);
        return (refreshGate ??= Completer<MeDto>()).future;
      }),
      platformProvider.overrideWithValue(MobilePlatform.android),
      pushRepositoryProvider.overrideWithValue(repo),
      localNotificationsProvider.overrideWithValue(FakeLocalNotifications()),
      unifiedPushProvider.overrideWithValue(push),
      pollingSchedulerProvider.overrideWithValue(polling),
      publishSchedulerProvider.overrideWithValue(timers.call),
    ]);

    await _waitFor(() => push.registeredVapids.isNotEmpty, reason: 'initial register');
    push.emitRegistrationFailed(PushFailure.network);
    await _waitFor(() => timers.scheduled.length == 1, reason: 'retry scheduled');

    c.invalidate(meProvider);
    await _settle();
    refreshGate!.complete(fakeMe(StatusDto.active));
    await _settle();

    expect(timers.activeCount, 1);
    expect(c.read(pushControllerProvider).mode, PushMode.pollingFallback);
    expect(repo.vapidCalls, 1);
    expect(push.registeredVapids, ['vapid']);
    expect(push.calls.where((call) => call == 'initialize').length, 1);

    timers.fireLastActive();
    await _waitFor(() => push.registeredVapids.length == 2, reason: 'retry after refresh');
  });

  test('saves the first distributor when the current one is no longer installed', () async {
    final prefs = await _openPrefs();
    final push = FakeUnifiedPushGateway(distributors: ['dist-b'], currentDistributor: 'dist-gone');
    final repo = FakePushRepository(vapidKey: 'vapid');
    final manager = await _signedIn();
    final c = _container([
      appConfigProvider.overrideWithValue(_config),
      preferencesProvider.overrideWithValue(prefs),
      sessionManagerProvider.overrideWith((ref) async => manager),
      meProvider.overrideWith((ref) async => fakeMe(StatusDto.active)),
      platformProvider.overrideWithValue(MobilePlatform.android),
      pushRepositoryProvider.overrideWithValue(repo),
      localNotificationsProvider.overrideWithValue(FakeLocalNotifications()),
      unifiedPushProvider.overrideWithValue(push),
      pollingSchedulerProvider.overrideWithValue(FakePollingScheduler()),
      publishSchedulerProvider.overrideWithValue(_FakeTimers().call),
    ]);

    await _waitFor(() => push.registeredVapids.isNotEmpty, reason: 'register');
    expect(push.savedDistributors, ['dist-b']);
    expect(push.registeredVapids, ['vapid']);
    expect(c.read(pushControllerProvider).mode, PushMode.inactive);
  });

  test('Android with no distributor enters polling fallback with push enabled and no distributor', () async {
    final prefs = await _openPrefs();
    final local = FakeLocalNotifications();
    final push = FakeUnifiedPushGateway(distributors: []);
    final polling = FakePollingScheduler();
    final manager = await _signedIn();
    final c = _container([
      appConfigProvider.overrideWithValue(_config),
      preferencesProvider.overrideWithValue(prefs),
      sessionManagerProvider.overrideWith((ref) async => manager),
      meProvider.overrideWith((ref) async => fakeMe(StatusDto.active)),
      platformProvider.overrideWithValue(MobilePlatform.android),
      pushRepositoryProvider.overrideWithValue(FakePushRepository(vapidKey: 'vapid')),
      localNotificationsProvider.overrideWithValue(local),
      unifiedPushProvider.overrideWithValue(push),
      pollingSchedulerProvider.overrideWithValue(polling),
      publishSchedulerProvider.overrideWithValue(_FakeTimers().call),
    ]);

    await _waitFor(() => c.read(pushControllerProvider).mode == PushMode.pollingFallback, reason: 'fallback');
    final state = c.read(pushControllerProvider);
    expect(state.serverPushEnabled, isTrue);
    expect(state.hasDistributor, isFalse);
    expect(state.endpointId, isNull);
    expect(push.savedDistributors, isEmpty);
    expect(push.registeredVapids, isEmpty);
    expect(polling.enableCalls, 1);
    expect(polling.disableCalls, 0);
  });

  test('onRegistrationFailed and onUnregistered fall back and re-ask for distributors', () async {
    final prefs = await _openPrefs();
    final push = FakeUnifiedPushGateway(distributors: ['dist-a']);
    final polling = FakePollingScheduler();
    final repo = FakePushRepository(vapidKey: 'vapid', createdId: 'ep-8');
    final manager = await _signedIn();
    final c = _container([
      appConfigProvider.overrideWithValue(_config),
      preferencesProvider.overrideWithValue(prefs),
      sessionManagerProvider.overrideWith((ref) async => manager),
      meProvider.overrideWith((ref) async => fakeMe(StatusDto.active)),
      platformProvider.overrideWithValue(MobilePlatform.android),
      pushRepositoryProvider.overrideWithValue(repo),
      localNotificationsProvider.overrideWithValue(FakeLocalNotifications()),
      unifiedPushProvider.overrideWithValue(push),
      pollingSchedulerProvider.overrideWithValue(polling),
      publishSchedulerProvider.overrideWithValue(_FakeTimers().call),
    ]);

    await _waitFor(() => push.registeredVapids.isNotEmpty, reason: 'register');
    push.emitEndpoint(const UnifiedPushRegistration(endpoint: 'https://push.example/ep', p256dh: 'p', auth: 'a'));
    await _waitFor(() => c.read(pushControllerProvider).mode == PushMode.unifiedPush, reason: 'unifiedPush');
    expect(prefs.pushEndpointId, 'ep-8');

    push.emitRegistrationFailed(PushFailure.other);
    await _waitFor(() => c.read(pushControllerProvider).mode == PushMode.pollingFallback, reason: 'failure fallback');
    var state = c.read(pushControllerProvider);
    expect(state.serverPushEnabled, isTrue);
    expect(state.hasDistributor, isTrue);
    expect(state.endpointId, isNull);
    expect(prefs.pushEndpointId, isNull);
    expect(polling.enableCalls, 1);

    push.distributors = [];
    push.emitUnregistered();
    await _waitFor(() => !c.read(pushControllerProvider).hasDistributor, reason: 'unregistered fallback');
    state = c.read(pushControllerProvider);
    expect(state.mode, PushMode.pollingFallback);
    expect(state.serverPushEnabled, isTrue);
    expect(state.hasDistributor, isFalse);
    expect(polling.enableCalls, 1);
    expect(push.calls.where((call) => call == 'getDistributors').length, greaterThanOrEqualTo(2));
  });

  test('a network failure registers again after 1 minute, doubling to 30 minutes, and at once on foreground', () async {
    final prefs = await _openPrefs();
    final push = FakeUnifiedPushGateway(distributors: ['dist-a']);
    final polling = FakePollingScheduler();
    final timers = _FakeTimers();
    final manager = await _signedIn();
    final c = _container([
      appConfigProvider.overrideWithValue(_config),
      preferencesProvider.overrideWithValue(prefs),
      sessionManagerProvider.overrideWith((ref) async => manager),
      meProvider.overrideWith((ref) async => fakeMe(StatusDto.active)),
      platformProvider.overrideWithValue(MobilePlatform.android),
      pushRepositoryProvider.overrideWithValue(FakePushRepository(vapidKey: 'vapid')),
      localNotificationsProvider.overrideWithValue(FakeLocalNotifications()),
      unifiedPushProvider.overrideWithValue(push),
      pollingSchedulerProvider.overrideWithValue(polling),
      publishSchedulerProvider.overrideWithValue(timers.call),
      appForegroundProvider.overrideWith(() => _TestForeground(true)),
    ]);

    await _waitFor(() => push.registeredVapids.isNotEmpty, reason: 'initial register');
    push.emitRegistrationFailed(PushFailure.network);
    await _waitFor(() => timers.scheduled.length == 1, reason: 'first retry scheduled');
    expect(c.read(pushControllerProvider).mode, PushMode.pollingFallback);
    expect(polling.enableCalls, 1);

    const expectedMinutes = [1, 2, 4, 8, 16, 30, 30];
    for (var i = 0; i < expectedMinutes.length; i++) {
      expect(timers.scheduled.last.delay, Duration(minutes: expectedMinutes[i]), reason: 'delay $i');
      timers.fireLastActive();
      await _waitFor(() => push.registeredVapids.length == i + 2, reason: 'retry ${i + 1}');
      push.emitRegistrationFailed(PushFailure.network);
      await _waitFor(() => timers.scheduled.length == i + 2, reason: 'next retry scheduled ${i + 1}');
    }
    expect(push.registeredVapids, hasLength(8));

    final foreground = c.read(appForegroundProvider.notifier) as _TestForeground;
    foreground.set(false);
    await _settle(5);
    foreground.set(true);
    await _waitFor(() => push.registeredVapids.length == 9, reason: 'foreground retry');
    expect(polling.enableCalls, 1);

    push.emitEndpoint(const UnifiedPushRegistration(endpoint: 'e', p256dh: 'p', auth: 'a'));
    await _waitFor(() => c.read(pushControllerProvider).mode == PushMode.unifiedPush, reason: 'registered');
    expect(polling.disableCalls, 1);
  });

  test('other registration failures wait for the next app start', () async {
    final prefs = await _openPrefs();
    final push = FakeUnifiedPushGateway(distributors: ['dist-a']);
    final timers = _FakeTimers();
    final manager = await _signedIn();
    final c = _container([
      appConfigProvider.overrideWithValue(_config),
      preferencesProvider.overrideWithValue(prefs),
      sessionManagerProvider.overrideWith((ref) async => manager),
      meProvider.overrideWith((ref) async => fakeMe(StatusDto.active)),
      platformProvider.overrideWithValue(MobilePlatform.android),
      pushRepositoryProvider.overrideWithValue(FakePushRepository(vapidKey: 'vapid')),
      localNotificationsProvider.overrideWithValue(FakeLocalNotifications()),
      unifiedPushProvider.overrideWithValue(push),
      pollingSchedulerProvider.overrideWithValue(FakePollingScheduler()),
      publishSchedulerProvider.overrideWithValue(timers.call),
      appForegroundProvider.overrideWith(() => _TestForeground(true)),
    ]);

    await _waitFor(() => push.registeredVapids.isNotEmpty, reason: 'register');
    push.emitRegistrationFailed(PushFailure.actionRequired);
    await _waitFor(() => c.read(pushControllerProvider).mode == PushMode.pollingFallback, reason: 'fallback');
    await _settle();

    expect(timers.scheduled, isEmpty);
    final foreground = c.read(appForegroundProvider.notifier) as _TestForeground;
    foreground.set(false);
    await _settle(5);
    foreground.set(true);
    await _settle();
    expect(push.registeredVapids, hasLength(1));
    expect(timers.scheduled, isEmpty);

    push.emitRegistrationFailed(PushFailure.other);
    await _settle();
    expect(timers.scheduled, isEmpty);
  });

  test('Android when the server answers 404 push_disabled skips UnifiedPush and polls', () async {
    final prefs = await _openPrefs();
    final local = FakeLocalNotifications();
    final push = FakeUnifiedPushGateway();
    final polling = FakePollingScheduler();
    final adapter = ScriptedAdapter((o) async {
      if (o.method == 'GET' && o.path == '/api/v1/push/vapid-public-key') {
        return ScriptedAdapter.json(404, {'code': 'push_disabled', 'status': 404});
      }
      fail('unexpected ${o.method} ${o.path}');
    });
    final manager = await _signedIn();
    final c = _container([
      appConfigProvider.overrideWithValue(_config),
      preferencesProvider.overrideWithValue(prefs),
      sessionManagerProvider.overrideWith((ref) async => manager),
      meProvider.overrideWith((ref) async => fakeMe(StatusDto.active)),
      platformProvider.overrideWithValue(MobilePlatform.android),
      apiDioProvider.overrideWithValue(_dioFor(adapter)),
      localNotificationsProvider.overrideWithValue(local),
      unifiedPushProvider.overrideWithValue(push),
      pollingSchedulerProvider.overrideWithValue(polling),
      publishSchedulerProvider.overrideWithValue(_FakeTimers().call),
    ]);

    await _waitFor(() => c.read(pushControllerProvider).mode == PushMode.pollingFallback, reason: 'fallback');
    final state = c.read(pushControllerProvider);
    expect(state.serverPushEnabled, isFalse);
    expect(state.hasDistributor, isFalse);
    expect(push.calls, isEmpty);
    expect(local.initializeCalls, 1);
    expect(polling.enableCalls, 1);
    expect(adapter.requests.single.path, '/api/v1/push/vapid-public-key');
  });

  test('iOS never touches UnifiedPush and polls with server push off', () async {
    final prefs = await _openPrefs();
    final local = FakeLocalNotifications();
    final push = FakeUnifiedPushGateway();
    final polling = FakePollingScheduler();
    final repo = FakePushRepository(vapidKey: 'vapid');
    final manager = await _signedIn();
    final c = _container([
      appConfigProvider.overrideWithValue(_config),
      preferencesProvider.overrideWithValue(prefs),
      sessionManagerProvider.overrideWith((ref) async => manager),
      meProvider.overrideWith((ref) async => fakeMe(StatusDto.active)),
      platformProvider.overrideWithValue(MobilePlatform.ios),
      pushRepositoryProvider.overrideWithValue(repo),
      localNotificationsProvider.overrideWithValue(local),
      unifiedPushProvider.overrideWithValue(push),
      pollingSchedulerProvider.overrideWithValue(polling),
      publishSchedulerProvider.overrideWithValue(_FakeTimers().call),
    ]);

    await _waitFor(() => c.read(pushControllerProvider).mode == PushMode.pollingFallback, reason: 'fallback');
    final state = c.read(pushControllerProvider);
    expect(state.serverPushEnabled, isFalse);
    expect(state.hasDistributor, isFalse);
    expect(state.endpointId, isNull);
    expect(push.calls, isEmpty);
    expect(repo.vapidCalls, 0);
    expect(polling.enableCalls, 1);
    expect(local.initializeCalls, 1);
  });

  test('an app restarted while the permission prompt is open does not ask again', () async {
    final prefs = await _openPrefs();
    ProviderContainer start(FakeLocalNotifications local) {
      final c = ProviderContainer(
        retry: (retryCount, error) => null,
        overrides: [
          preferencesProvider.overrideWithValue(prefs),
          localNotificationsProvider.overrideWithValue(local),
          appForegroundProvider.overrideWith(() => _TestForeground(true)),
        ],
      );
      addTearDown(c.dispose);
      return c;
    }

    // Android can recreate the activity, and with it the engine, under the open prompt.
    final interrupted = _UnansweredNotifications();
    unawaited(start(interrupted).read(notificationPermissionProvider.notifier).askOnce());
    await _settle();
    expect(interrupted.requestPermissionCalls, 1);

    final restarted = FakeLocalNotifications(granted: false, requestResult: false);
    await start(restarted).read(notificationPermissionProvider.notifier).askOnce();
    expect(restarted.requestPermissionCalls, 0);
  });

  test('notification permission is asked once, stored, and granted is re-read on foreground', () async {
    final prefs = await _openPrefs();
    final local = FakeLocalNotifications(granted: false, requestResult: false);
    final c = ProviderContainer(
      retry: (retryCount, error) => null,
      overrides: [
        preferencesProvider.overrideWithValue(prefs),
        localNotificationsProvider.overrideWithValue(local),
        appForegroundProvider.overrideWith(() => _TestForeground(true)),
      ],
    );
    addTearDown(c.dispose);
    c.listen(notificationPermissionProvider, (_, _) {});
    await _settle();
    final controller = c.read(notificationPermissionProvider.notifier);

    await controller.askOnce();
    expect(local.requestPermissionCalls, 1);
    expect(prefs.notificationPermissionAsked, isTrue);
    expect(controller.granted, isFalse);
    expect(controller.asked, isTrue);

    await controller.askOnce();
    expect(local.requestPermissionCalls, 1);

    local.requestResult = true;
    await controller.requestPermission();
    expect(local.requestPermissionCalls, 2);
    expect(controller.granted, isTrue);

    local.granted = false;
    final foreground = c.read(appForegroundProvider.notifier) as _TestForeground;
    foreground.set(false);
    await _settle(5);
    foreground.set(true);
    await _waitFor(() => !controller.granted, reason: 'granted re-read as false');

    local.granted = true;
    foreground.set(false);
    await _settle(5);
    foreground.set(true);
    await _waitFor(() => controller.granted, reason: 'granted re-read as true');
  });

  test(
    'SignOutController stops polling, deletes the endpoint before wiping tokens, unregisters, and clears state',
    () async {
      final log = <String>[];
      final prefs = await _prefsWithEndpoint(id: 'ep-9');
      final adapter = ScriptedAdapter((o) async {
        log.add('http ${o.method} ${o.path}');
        expect(o.method, 'DELETE');
        expect(o.path, '/api/v1/me/push-endpoints/ep-9');
        return ResponseBody.fromString(
          '',
          204,
          headers: {
            Headers.contentTypeHeader: ['application/json'],
          },
        );
      });
      final store = _LoggingStore(log);
      final manager = await _signedIn(store: store);
      final push = FakeUnifiedPushGateway(log: log);
      final polling = FakePollingScheduler(log: log);
      final c = ProviderContainer(
        retry: (retryCount, error) => null,
        overrides: [
          appConfigProvider.overrideWithValue(_config),
          preferencesProvider.overrideWithValue(prefs),
          sessionStoreProvider.overrideWithValue(store),
          sessionManagerProvider.overrideWith((ref) async => manager),
          platformProvider.overrideWithValue(MobilePlatform.android),
          apiDioProvider.overrideWithValue(_dioFor(adapter)),
          unifiedPushProvider.overrideWithValue(push),
          pollingSchedulerProvider.overrideWithValue(polling),
        ],
      );
      addTearDown(c.dispose);
      await c.read(sessionManagerProvider.future);

      await c.read(signOutControllerProvider).signOut();

      expect(log.indexOf('polling.disable'), greaterThanOrEqualTo(0));
      expect(log.indexOf('http DELETE /api/v1/me/push-endpoints/ep-9'), greaterThan(log.indexOf('polling.disable')));
      expect(log.indexOf('push.unregister'), greaterThan(log.indexOf('http DELETE /api/v1/me/push-endpoints/ep-9')));
      expect(log.indexOf('store.clear'), greaterThan(log.indexOf('push.unregister')));

      expect(push.unregisterCalls, 1);
      expect(prefs.pushEndpointId, isNull);
      expect(prefs.pushEndpointServerUrl, isNull);
      expect(prefs.unreadPollEtag, isNull);
      expect(manager.state.value, const SessionState.signedOut());
      expect(store.value, isNull);
      expect(adapter.requests, hasLength(1));
    },
  );

  test('a DELETE that never answers holds sign-out for three seconds at most', () async {
    final prefs = await _prefsWithEndpoint(id: 'ep-slow');
    final repo = FakePushRepository()..deleteNever = Completer<void>();
    final manager = await _signedIn();
    final push = FakeUnifiedPushGateway();
    final polling = FakePollingScheduler();
    final c = ProviderContainer(
      retry: (retryCount, error) => null,
      overrides: [
        appConfigProvider.overrideWithValue(_config),
        preferencesProvider.overrideWithValue(prefs),
        sessionManagerProvider.overrideWith((ref) async => manager),
        platformProvider.overrideWithValue(MobilePlatform.android),
        pushRepositoryProvider.overrideWithValue(repo),
        unifiedPushProvider.overrideWithValue(push),
        pollingSchedulerProvider.overrideWithValue(polling),
      ],
    );
    addTearDown(c.dispose);
    await c.read(sessionManagerProvider.future);

    final stopwatch = Stopwatch()..start();
    await c.read(signOutControllerProvider).signOut();
    stopwatch.stop();

    expect(stopwatch.elapsed, greaterThanOrEqualTo(const Duration(milliseconds: 2900)));
    expect(stopwatch.elapsed, lessThan(const Duration(seconds: 4)));
    expect(repo.deletedIds, ['ep-slow']);
    expect(push.unregisterCalls, 1);
    expect(prefs.pushEndpointId, isNull);
    expect(manager.state.value, const SessionState.signedOut());
  });

  test('ServerSwitcherController deletes the old endpoint before wiping tokens', () async {
    final log = <String>[];
    final prefs = await _prefsWithEndpoint(id: 'ep-5');
    final authAdapter = ScriptedAdapter(
      (o) async => ScriptedAdapter.json(200, {
        'issuer': 'https://idp.new.test',
        'client_id': 'web',
        'android_client_id': 'android',
        'ios_client_id': null,
        'scopes': ['openid'],
      }),
    );
    final apiAdapter = ScriptedAdapter((o) async {
      if (o.method == 'GET' && o.path == '/api/v1/me/workspaces') return ScriptedAdapter.json(200, []);
      log.add('http ${o.method} ${o.path}');
      return ResponseBody.fromString(
        '',
        204,
        headers: {
          Headers.contentTypeHeader: ['application/json'],
        },
      );
    });
    final store = _LoggingStore(log);
    final manager = await _signedIn(store: store);
    final push = FakeUnifiedPushGateway(log: log);
    final polling = FakePollingScheduler(log: log);
    final c = ProviderContainer(
      retry: (retryCount, error) => null,
      overrides: [
        appConfigProvider.overrideWithValue(_config),
        preferencesProvider.overrideWithValue(prefs),
        sessionStoreProvider.overrideWithValue(store),
        sessionManagerProvider.overrideWith((ref) async => manager),
        platformProvider.overrideWithValue(MobilePlatform.android),
        serverProbeDioProvider.overrideWithValue(
          (url) => Dio(BaseOptions(baseUrl: url.toString()))..httpClientAdapter = authAdapter,
        ),
        apiDioProvider.overrideWithValue(_dioFor(apiAdapter)),
        unifiedPushProvider.overrideWithValue(push),
        pollingSchedulerProvider.overrideWithValue(polling),
      ],
    );
    addTearDown(c.dispose);
    await c.read(sessionManagerProvider.future);

    await c.read(serverSwitcherProvider).switchTo(Uri.parse('https://new.test'));

    final deletes = apiAdapter.requests.where((r) => r.path.startsWith('/api/v1/me/push-endpoints')).toList();
    expect(deletes, hasLength(1));
    expect(deletes.single.method, 'DELETE');
    expect(deletes.single.path, '/api/v1/me/push-endpoints/ep-5');
    expect(deletes.single.uri.host, 'api.test');
    expect(log.indexOf('polling.disable'), greaterThanOrEqualTo(0));
    expect(log.indexOf('http DELETE /api/v1/me/push-endpoints/ep-5'), greaterThan(log.indexOf('polling.disable')));
    expect(log.indexOf('push.unregister'), greaterThan(log.indexOf('http DELETE /api/v1/me/push-endpoints/ep-5')));
    expect(log.indexOf('store.clear'), greaterThan(log.indexOf('push.unregister')));
    expect(prefs.pushEndpointId, isNull);
    expect(prefs.pushEndpointServerUrl, isNull);
    expect(prefs.unreadPollEtag, isNull);
    expect(prefs.serverUrl, 'https://new.test');
    expect(manager.state.value, const SessionState.signedOut());
  });

  test('PushController.deregisterAndStop is safe to call twice', () async {
    final log = <String>[];
    final prefs = await _prefsWithEndpoint(id: 'ep-3');
    final repo = FakePushRepository(log: log);
    final push = FakeUnifiedPushGateway(log: log);
    final polling = FakePollingScheduler(log: log);
    final manager = await _signedIn();
    final c = _container([
      appConfigProvider.overrideWithValue(_config),
      preferencesProvider.overrideWithValue(prefs),
      sessionManagerProvider.overrideWith((ref) async => manager),
      meProvider.overrideWith((ref) async => fakeMe(StatusDto.active)),
      platformProvider.overrideWithValue(MobilePlatform.android),
      pushRepositoryProvider.overrideWithValue(repo),
      localNotificationsProvider.overrideWithValue(FakeLocalNotifications()),
      unifiedPushProvider.overrideWithValue(push),
      pollingSchedulerProvider.overrideWithValue(polling),
      publishSchedulerProvider.overrideWithValue(_FakeTimers().call),
    ]);
    await _waitFor(() => c.read(pushControllerProvider).mode == PushMode.pollingFallback, reason: 'fallback');
    final controller = c.read(pushControllerProvider.notifier);

    await controller.deregisterAndStop(deleteRemote: true);
    await controller.deregisterAndStop(deleteRemote: true);

    expect(repo.deletedIds, ['ep-3']);
    expect(repo.deleteCalls, 1);
    expect(push.unregisterCalls, 1);
    expect(polling.disableCalls, 1);
    expect(log.indexOf('polling.disable'), lessThan(log.indexOf('push.delete')));
    expect(log.indexOf('push.delete'), lessThan(log.indexOf('push.unregister')));
    expect(prefs.pushEndpointId, isNull);
    expect(prefs.pushEndpointServerUrl, isNull);
    expect(prefs.unreadPollEtag, isNull);
    expect(c.read(pushControllerProvider).mode, PushMode.inactive);
  });

  testWidgets('the permission is not asked until setup is finished', (tester) async {
    final local = FakeLocalNotifications(granted: false, requestResult: false);
    final manager = await signedInManager();
    final me = FakeMeRepository(fakePreferences('en-US', setupPending: true));
    await pumpApp(
      tester,
      localNotifications: local,
      pushRepository: FakePushRepository(),
      unifiedPush: FakeUnifiedPushGateway(),
      pollingScheduler: FakePollingScheduler(),
      overrides: [
        sessionManagerProvider.overrideWith((ref) async => manager),
        meProvider.overrideWith((ref) async => fakeMe(StatusDto.active)),
        meRepositoryProvider.overrideWithValue(me),
      ],
    );
    for (var i = 0; i < 15; i++) {
      await tester.pump(const Duration(milliseconds: 10));
    }
    expect(local.requestPermissionCalls, 0);
    expect(find.byKey(const ValueKey('notifications-off-card')), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('a refusal still registers push and is asked only once', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await PreferencesRepository.open();
    final local = FakeLocalNotifications(granted: false, requestResult: false);
    final pushRepo = FakePushRepository(vapidKey: 'vapid');
    final gateway = FakeUnifiedPushGateway(distributors: ['dist-a']);
    final polling = FakePollingScheduler();
    final manager = await signedInManager();
    final me = FakeMeRepository(fakePreferences('en-US'));
    await pumpApp(
      tester,
      preferences: prefs,
      localNotifications: local,
      pushRepository: pushRepo,
      unifiedPush: gateway,
      pollingScheduler: polling,
      overrides: [
        sessionManagerProvider.overrideWith((ref) async => manager),
        meProvider.overrideWith((ref) async => fakeMe(StatusDto.active)),
        meRepositoryProvider.overrideWithValue(me),
      ],
    );
    for (var i = 0; i < 20; i++) {
      await tester.pump(const Duration(milliseconds: 10));
    }
    expect(local.requestPermissionCalls, 1);
    expect(local.granted, isFalse);
    expect(prefs.notificationPermissionAsked, isTrue);
    expect(gateway.registeredVapids, ['vapid']);

    final container = ProviderScope.containerOf(tester.element(find.byType(PostitApp)));
    await container.read(notificationPermissionProvider.notifier).askOnce();
    expect(local.requestPermissionCalls, 1);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('Pending and Unavailable screens sign out through the push cleanup path', (tester) async {
    for (final pending in [true, false]) {
      final prefs = await _prefsWithEndpoint(id: 'ep-7');
      final pushRepo = FakePushRepository();
      final gateway = FakeUnifiedPushGateway();
      final polling = FakePollingScheduler();
      final manager = await signedInManager();
      await pumpApp(
        tester,
        preferences: prefs,
        pushRepository: pushRepo,
        unifiedPush: gateway,
        pollingScheduler: polling,
        overrides: [
          sessionManagerProvider.overrideWith((ref) async => manager),
          meProvider.overrideWith(
            (ref) async => pending ? fakeMe(StatusDto.pending) : throw const ApiError(403, 'account_disabled'),
          ),
        ],
      );
      expect(find.text(pending ? 'Waiting for approval' : 'Account unavailable'), findsOneWidget);
      await tester.tap(find.text('Sign out'));
      await tester.pumpAndSettle();

      expect(pushRepo.deletedIds, ['ep-7'], reason: pending ? 'pending' : 'unavailable');
      expect(gateway.unregisterCalls, 1);
      expect(polling.disableCalls, greaterThanOrEqualTo(1));
      expect(prefs.pushEndpointId, isNull);
      expect(prefs.pushEndpointServerUrl, isNull);
      expect(prefs.unreadPollEtag, isNull);
      expect(find.text('Sign in'), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();
    }
  });

  testWidgets('deleting the account sends no DELETE for the endpoint', (tester) async {
    final prefs = await _prefsWithEndpoint(id: 'ep-11');
    final pushRepo = FakePushRepository();
    final gateway = FakeUnifiedPushGateway();
    final polling = FakePollingScheduler();
    final manager = await signedInManager();
    final meRepo = _DeletingMeRepo();
    await pumpApp(
      tester,
      preferences: prefs,
      pushRepository: pushRepo,
      unifiedPush: gateway,
      pollingScheduler: polling,
      overrides: [
        sessionManagerProvider.overrideWith((ref) async => manager),
        meProvider.overrideWith((ref) async => fakeMe(StatusDto.active)),
        meRepositoryProvider.overrideWithValue(meRepo),
      ],
    );
    await tester.tap(find.text('Profile'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Delete my postit account'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'Ada');
    await tester.pump();
    await tester.tap(find.widgetWithText(FilledButton, 'Delete account'));
    await tester.pumpAndSettle();

    expect(meRepo.deleted, ['Ada']);
    expect(pushRepo.deleteCalls, 0);
    expect(pushRepo.deletedIds, isEmpty);
    expect(gateway.unregisterCalls, 1);
    expect(prefs.pushEndpointId, isNull);
    expect(prefs.pushEndpointServerUrl, isNull);
    expect(find.text('Sign in'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  for (final atStart in [true, false]) {
    final when = atStart ? 'at app start' : 'while the app runs';
    testWidgets('a session rejected $when stops polling, unregisters, and clears the stored push state', (
      tester,
    ) async {
      final prefs = await _prefsWithEndpoint(id: 'ep-7');
      final pushRepo = FakePushRepository(vapidKey: 'vapid');
      final gateway = FakeUnifiedPushGateway(distributors: ['dist-a']);
      final polling = FakePollingScheduler();
      final manager = SessionManager(
        client: FakeAuthClient()..onRefresh = (_) async => throw StateError('invalid_grant'),
        store: MemoryStore(const StoredSession(refreshToken: 'expired', idToken: null)),
        revoke: (_) async {},
        wait: (_) async {},
      );
      await pumpApp(
        tester,
        preferences: prefs,
        pushRepository: pushRepo,
        unifiedPush: gateway,
        pollingScheduler: polling,
        overrides: [
          sessionManagerProvider.overrideWith((ref) async {
            await (atStart ? manager.restore() : manager.signIn());
            return manager;
          }),
          meProvider.overrideWith((ref) async => fakeMe(StatusDto.active)),
        ],
      );
      if (!atStart) {
        expect(gateway.registeredVapids, ['vapid']);
        await manager.expire();
        await tester.pumpAndSettle();
      }

      expect(find.text('Sign in'), findsOneWidget);
      expect(gateway.unregisterCalls, 1);
      expect(polling.disableCalls, 1);
      expect(pushRepo.deletedIds, isEmpty);
      expect(prefs.pushEndpointId, isNull);
      expect(prefs.pushEndpointServerUrl, isNull);
      expect(prefs.unreadPollEtag, isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }

  test('a temporary failure to read the VAPID key is tried again, then registers', () async {
    final prefs = await _openPrefs();
    final push = FakeUnifiedPushGateway(distributors: ['dist-a']);
    final timers = _FakeTimers();
    final repo = FakePushRepository(vapidKey: 'vapid')..vapidError = const ApiError(503, 'unavailable');
    final manager = await _signedIn();
    final c = _container([
      appConfigProvider.overrideWithValue(_config),
      preferencesProvider.overrideWithValue(prefs),
      sessionManagerProvider.overrideWith((ref) async => manager),
      meProvider.overrideWith((ref) async => fakeMe(StatusDto.active)),
      platformProvider.overrideWithValue(MobilePlatform.android),
      pushRepositoryProvider.overrideWithValue(repo),
      localNotificationsProvider.overrideWithValue(FakeLocalNotifications()),
      unifiedPushProvider.overrideWithValue(push),
      pollingSchedulerProvider.overrideWithValue(FakePollingScheduler()),
      publishSchedulerProvider.overrideWithValue(timers.call),
      appForegroundProvider.overrideWith(() => _TestForeground(true)),
    ]);
    await _waitFor(() => timers.scheduled.length == 1, reason: 'first retry scheduled');
    expect(timers.scheduled.single.delay, const Duration(minutes: 1));
    expect(c.read(pushControllerProvider).mode, PushMode.pollingFallback);
    timers.fireLastActive();
    await _waitFor(() => timers.scheduled.length == 2, reason: 'second retry scheduled');
    expect(timers.scheduled.last.delay, const Duration(minutes: 2));

    repo.vapidError = null;
    timers.fireLastActive();
    await _waitFor(() => push.registeredVapids.isNotEmpty, reason: 'register');
    expect(timers.activeCount, 0);

    final foreground = c.read(appForegroundProvider.notifier) as _TestForeground;
    foreground.set(false);
    await _settle(5);
    foreground.set(true);
    await _settle();
    expect(push.registeredVapids, ['vapid']);
  });

  for (final (error, retries) in [
    (const ApiError(500, 'internal'), true),
    (const ApiError(429, 'rate_limited'), true),
    (const ApiError(0, 'network'), true),
    (const ApiError(422, 'validation_failed'), false),
    (const ApiError(404, 'push_disabled'), false),
  ]) {
    test('an endpoint POST that fails with ${error.code} ${retries ? 'registers again' : 'is not retried'}', () async {
      final prefs = await _openPrefs();
      final push = FakeUnifiedPushGateway(distributors: ['dist-a']);
      final timers = _FakeTimers();
      final repo = FakePushRepository(vapidKey: 'vapid')..registerError = error;
      final manager = await _signedIn();
      final c = _container([
        appConfigProvider.overrideWithValue(_config),
        preferencesProvider.overrideWithValue(prefs),
        sessionManagerProvider.overrideWith((ref) async => manager),
        meProvider.overrideWith((ref) async => fakeMe(StatusDto.active)),
        platformProvider.overrideWithValue(MobilePlatform.android),
        pushRepositoryProvider.overrideWithValue(repo),
        localNotificationsProvider.overrideWithValue(FakeLocalNotifications()),
        unifiedPushProvider.overrideWithValue(push),
        pollingSchedulerProvider.overrideWithValue(FakePollingScheduler()),
        publishSchedulerProvider.overrideWithValue(timers.call),
      ]);
      const registration = UnifiedPushRegistration(endpoint: 'https://push.example/ep', p256dh: 'p', auth: 'a');
      await _waitFor(() => push.registeredVapids.isNotEmpty, reason: 'register');
      push.emitEndpoint(registration);
      await _waitFor(() => c.read(pushControllerProvider).mode == PushMode.pollingFallback, reason: 'fallback');
      await _settle();
      expect(timers.activeCount, retries ? 1 : 0);
      if (!retries) return;

      repo.registerError = null;
      timers.fireLastActive();
      await _waitFor(() => push.registeredVapids.length == 2, reason: 'register again');
      push.emitEndpoint(registration);
      await _waitFor(() => c.read(pushControllerProvider).mode == PushMode.unifiedPush, reason: 'registered');
      expect(timers.activeCount, 0);
    });
  }

  test('disposing the controller cancels a pending retry timer', () async {
    final prefs = await _openPrefs();
    final push = FakeUnifiedPushGateway(distributors: ['dist-a']);
    final timers = _FakeTimers();
    final manager = await _signedIn();
    final c = ProviderContainer(
      retry: (retryCount, error) => null,
      overrides: [
        appConfigProvider.overrideWithValue(_config),
        preferencesProvider.overrideWithValue(prefs),
        sessionManagerProvider.overrideWith((ref) async => manager),
        meProvider.overrideWith((ref) async => fakeMe(StatusDto.active)),
        platformProvider.overrideWithValue(MobilePlatform.android),
        pushRepositoryProvider.overrideWithValue(FakePushRepository(vapidKey: 'vapid')),
        localNotificationsProvider.overrideWithValue(FakeLocalNotifications()),
        unifiedPushProvider.overrideWithValue(push),
        pollingSchedulerProvider.overrideWithValue(FakePollingScheduler()),
        publishSchedulerProvider.overrideWithValue(timers.call),
      ],
    );
    var disposed = false;
    addTearDown(() {
      if (!disposed) c.dispose();
    });
    c.listen(pushControllerProvider, (_, _) {});
    await _waitFor(() => push.registeredVapids.isNotEmpty, reason: 'register');
    push.emitRegistrationFailed(PushFailure.network);
    await _waitFor(() => timers.scheduled.length == 1, reason: 'retry scheduled');
    expect(timers.activeCount, 1);
    c.dispose();
    disposed = true;
    expect(timers.activeCount, 0);
  });

  test('an endpoint created after sign-out is deleted instead of stored', () async {
    final prefs = await _openPrefs();
    final push = FakeUnifiedPushGateway(distributors: ['dist-a']);
    final polling = FakePollingScheduler();
    final repo = FakePushRepository(vapidKey: 'vapid', createdId: 'ep-late')..registerGate = Completer<void>();
    final manager = await _signedIn();
    final c = _container([
      appConfigProvider.overrideWithValue(_config),
      preferencesProvider.overrideWithValue(prefs),
      sessionManagerProvider.overrideWith((ref) async => manager),
      meProvider.overrideWith((ref) async => fakeMe(StatusDto.active)),
      platformProvider.overrideWithValue(MobilePlatform.android),
      pushRepositoryProvider.overrideWithValue(repo),
      localNotificationsProvider.overrideWithValue(FakeLocalNotifications()),
      unifiedPushProvider.overrideWithValue(push),
      pollingSchedulerProvider.overrideWithValue(polling),
      publishSchedulerProvider.overrideWithValue(_FakeTimers().call),
    ]);
    await _waitFor(() => push.registeredVapids.isNotEmpty, reason: 'register');
    push.emitEndpoint(const UnifiedPushRegistration(endpoint: 'https://push.example/ep', p256dh: 'p', auth: 'a'));
    await _waitFor(() => repo.registerCalls == 1, reason: 'register started');
    await c.read(pushControllerProvider.notifier).deregisterAndStop(deleteRemote: true);
    repo.registerGate!.complete();
    await _waitFor(() => repo.deletedIds.contains('ep-late'), reason: 'orphan deleted');
    expect(prefs.pushEndpointId, isNull);
    expect(c.read(pushControllerProvider).mode, PushMode.inactive);
  });

  test('a new endpoint from the distributor replaces the stored one on the server', () async {
    final prefs = await _openPrefs();
    final push = FakeUnifiedPushGateway(distributors: ['dist-a']);
    final repo = FakePushRepository(vapidKey: 'vapid', createdId: 'ep-1');
    final manager = await _signedIn();
    final c = _container([
      appConfigProvider.overrideWithValue(_config),
      preferencesProvider.overrideWithValue(prefs),
      sessionManagerProvider.overrideWith((ref) async => manager),
      meProvider.overrideWith((ref) async => fakeMe(StatusDto.active)),
      platformProvider.overrideWithValue(MobilePlatform.android),
      pushRepositoryProvider.overrideWithValue(repo),
      localNotificationsProvider.overrideWithValue(FakeLocalNotifications()),
      unifiedPushProvider.overrideWithValue(push),
      pollingSchedulerProvider.overrideWithValue(FakePollingScheduler()),
      publishSchedulerProvider.overrideWithValue(_FakeTimers().call),
    ]);
    await _waitFor(() => push.registeredVapids.isNotEmpty, reason: 'register');

    push.emitEndpoint(const UnifiedPushRegistration(endpoint: 'https://push.example/1', p256dh: 'p', auth: 'a'));
    await _waitFor(() => c.read(pushControllerProvider).endpointId == 'ep-1', reason: 'first endpoint');
    // The same endpoint again keeps its row.
    push.emitEndpoint(const UnifiedPushRegistration(endpoint: 'https://push.example/1', p256dh: 'p', auth: 'a'));
    await _waitFor(() => repo.registerCalls == 2, reason: 'same endpoint');
    await _settle();
    expect(repo.deletedIds, isEmpty);

    repo.createdId = 'ep-2';
    push.emitEndpoint(const UnifiedPushRegistration(endpoint: 'https://push.example/2', p256dh: 'p', auth: 'a'));
    await _waitFor(() => c.read(pushControllerProvider).endpointId == 'ep-2', reason: 'second endpoint');
    expect(repo.deletedIds, ['ep-1']);
    expect(prefs.pushEndpointId, 'ep-2');
  });

  test('a failed endpoint POST falls back to polling and clears the stored endpoint', () async {
    final prefs = await _prefsWithEndpoint(id: 'ep-old');
    final push = FakeUnifiedPushGateway(distributors: ['dist-a']);
    final polling = FakePollingScheduler();
    final repo = FakePushRepository(vapidKey: 'vapid')..registerError = const ApiError(500, 'internal');
    final manager = await _signedIn();
    final c = _container([
      appConfigProvider.overrideWithValue(_config),
      preferencesProvider.overrideWithValue(prefs),
      sessionManagerProvider.overrideWith((ref) async => manager),
      meProvider.overrideWith((ref) async => fakeMe(StatusDto.active)),
      platformProvider.overrideWithValue(MobilePlatform.android),
      pushRepositoryProvider.overrideWithValue(repo),
      localNotificationsProvider.overrideWithValue(FakeLocalNotifications()),
      unifiedPushProvider.overrideWithValue(push),
      pollingSchedulerProvider.overrideWithValue(polling),
      publishSchedulerProvider.overrideWithValue(_FakeTimers().call),
    ]);
    await _waitFor(() => push.registeredVapids.isNotEmpty, reason: 'register');
    push.emitEndpoint(const UnifiedPushRegistration(endpoint: 'https://push.example/ep', p256dh: 'p', auth: 'a'));
    await _waitFor(() => c.read(pushControllerProvider).mode == PushMode.pollingFallback, reason: 'fallback');
    final state = c.read(pushControllerProvider);
    expect(state.serverPushEnabled, isTrue);
    expect(state.hasDistributor, isTrue);
    expect(state.endpointId, isNull);
    expect(prefs.pushEndpointId, isNull);
    expect(polling.enableCalls, 1);
    expect(repo.registerCalls, 1);
  });

  test('a deregister that finishes after a new sign-in does not overwrite the new state', () async {
    final prefs = await _openPrefs();
    final push = FakeUnifiedPushGateway(distributors: [])..unregisterGate = Completer<void>();
    final polling = FakePollingScheduler();
    final manager = await _signedIn();
    final c = _container([
      appConfigProvider.overrideWithValue(_config),
      preferencesProvider.overrideWithValue(prefs),
      sessionManagerProvider.overrideWith((ref) async => manager),
      meProvider.overrideWith((ref) async => fakeMe(StatusDto.active)),
      platformProvider.overrideWithValue(MobilePlatform.android),
      pushRepositoryProvider.overrideWithValue(FakePushRepository(vapidKey: 'vapid')),
      localNotificationsProvider.overrideWithValue(FakeLocalNotifications()),
      unifiedPushProvider.overrideWithValue(push),
      pollingSchedulerProvider.overrideWithValue(polling),
      publishSchedulerProvider.overrideWithValue(_FakeTimers().call),
    ]);
    await _waitFor(() => c.read(pushControllerProvider).mode == PushMode.pollingFallback, reason: 'first fallback');
    final stop = c.read(pushControllerProvider.notifier).deregisterAndStop(deleteRemote: false);
    await _waitFor(() => push.calls.contains('unregister'), reason: 'unregister started');
    await manager.signOut();
    await _settle();
    await manager.signIn();
    await _waitFor(() => c.read(pushControllerProvider).mode == PushMode.pollingFallback, reason: 'new fallback');
    push.unregisterGate!.complete();
    await stop;
    await _settle();
    expect(c.read(pushControllerProvider).mode, PushMode.pollingFallback);
  });

  test('vapidPublicKey returns null on 404 and rethrows other errors', () async {
    var status = 404;
    var body = <String, Object?>{'code': 'push_disabled', 'status': 404};
    final adapter = ScriptedAdapter((o) async => ScriptedAdapter.json(status, body));
    final repo = PushRepository(_dioFor(adapter));
    expect(await repo.vapidPublicKey(), isNull);
    status = 500;
    body = {'code': 'internal', 'status': 500};
    await expectLater(repo.vapidPublicKey(), throwsA(isA<ApiError>().having((e) => e.status, 'status', 500)));
  });

  test('deleteEndpoint treats 404 as success and rethrows other errors', () async {
    var status = 404;
    final adapter = ScriptedAdapter(
      (o) async => ScriptedAdapter.json(status, {'code': status == 404 ? 'not_found' : 'internal', 'status': status}),
    );
    final repo = PushRepository(_dioFor(adapter));
    await repo.deleteEndpoint('ep-1');
    status = 500;
    await expectLater(repo.deleteEndpoint('ep-1'), throwsA(isA<ApiError>().having((e) => e.status, 'status', 500)));
  });
}
