import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:postit/data/auth/session_manager.dart';
import 'package:postit/api/exports.dart';
import 'package:postit/data/http/api_error.dart';
import 'package:postit/data/repositories/me_repository.dart';
import 'package:postit/state/providers.dart';
import 'package:postit/state/user_preferences.dart';

import '../helpers/fake_users.dart';
import '../helpers/scripted_adapter.dart';

class _FakeMe implements MeRepository {
  _FakeMe(this.prefs);

  PreferencesDto prefs;
  final updates = <UpdatePreferences>[];
  final calendars = <Map<String, Object?>>[];
  bool failUpdates = false;

  @override
  Future<PreferencesDto> getPreferences() async => prefs;

  @override
  Future<PreferencesDto> updatePreferences(UpdatePreferences body) async {
    updates.add(body);
    if (failUpdates) throw const ApiError(500, 'internal');
    final b = body.toJson();
    final p = prefs;
    final tz = b.containsKey('timezone') ? body.timezone : (p.timezone ?? body.deviceTimezone);
    var switches = p.switches;
    if (body.switches case final list?) {
      final next = [...switches];
      for (final update in list) {
        final i = next.indexWhere((s) => s.kind == update.kind);
        if (i == -1) {
          next.add(KindSwitchDto(kind: update.kind, push: update.push ?? false, email: update.email));
        } else {
          final old = next[i];
          next[i] = KindSwitchDto(kind: old.kind, push: update.push ?? old.push, email: update.email ?? old.email);
        }
      }
      switches = next;
    }
    prefs = PreferencesDto(
      checklistDismissed: body.checklistDismissed ?? p.checklistDismissed,
      commentDigest: body.commentDigest ?? p.commentDigest,
      emailNotifications: body.emailNotifications ?? p.emailNotifications,
      locale: body.locale ?? p.locale,
      setupCompletedAt: body.setupCompleted == true
          ? (p.setupCompletedAt ?? DateTime.utc(2026, 11, 1, 10))
          : p.setupCompletedAt,
      storeAiPrompts: p.storeAiPrompts,
      switches: switches,
      timezone: tz,
      weekStartsOn: p.weekStartsOn,
      workDays: p.workDays,
    );
    return prefs;
  }

  @override
  Future<PreferencesDto> updateCalendarWeek(Map<String, Object?> body) async {
    calendars.add(body);
    if (failUpdates) throw const ApiError(500, 'internal');
    final p = prefs;
    prefs = PreferencesDto(
      checklistDismissed: p.checklistDismissed,
      commentDigest: p.commentDigest,
      emailNotifications: p.emailNotifications,
      locale: p.locale,
      setupCompletedAt: p.setupCompletedAt,
      storeAiPrompts: p.storeAiPrompts,
      switches: p.switches,
      timezone: p.timezone,
      weekStartsOn: body.containsKey('week_starts_on')
          ? (body['week_starts_on'] == null ? null : WeekdayDto.fromJson(body['week_starts_on']))
          : p.weekStartsOn,
      workDays: body.containsKey('work_days')
          ? (body['work_days'] == null ? null : (body['work_days'] as List<Object?>).map(WeekdayDto.fromJson).toList())
          : p.workDays,
    );
    return prefs;
  }

  @override
  Future<MeDto> get() => throw UnimplementedError();
  @override
  Future<void> delete(String displayName) => throw UnimplementedError();
  @override
  Future<PreferencesDto> putPreferences(String locale) => throw UnimplementedError();
}

class _Session extends Notifier<SessionState> {
  @override
  SessionState build() => const SessionState.signedIn();
  void set(SessionState next) => state = next;
}

final _sessionProvider = NotifierProvider<_Session, SessionState>(_Session.new);

ProviderContainer _container(_FakeMe me, {String? deviceZone}) {
  final c = ProviderContainer(
    retry: (retryCount, error) => null,
    overrides: [
      sessionStateProvider.overrideWith((ref) => ref.watch(_sessionProvider)),
      meRepositoryProvider.overrideWithValue(me),
      deviceZoneProvider.overrideWith((ref) async => deviceZone),
    ],
  );
  addTearDown(c.dispose);
  return c;
}

void main() {
  test('adoptDeviceTimezone sends only device_timezone when no zone is saved', () async {
    final me = _FakeMe(fakePreferences('en-US', timezone: null));
    final c = _container(me, deviceZone: 'America/Chicago');
    await c.read(userPreferencesProvider.future);

    await c.read(userPreferencesProvider.notifier).adoptDeviceTimezone();

    expect(me.updates, hasLength(1));
    expect(me.updates.single.toJson(), {'device_timezone': 'America/Chicago'});
    expect(c.read(userPreferencesProvider).value?.timezone, 'America/Chicago');
  });

  test('adoptDeviceTimezone sends nothing while setup is not completed', () async {
    final me = _FakeMe(fakePreferences('en-US', timezone: null, setupPending: true));
    final c = _container(me, deviceZone: 'America/Chicago');
    await c.read(userPreferencesProvider.future);
    await c.read(deviceZoneProvider.future);

    await c.read(userPreferencesProvider.notifier).adoptDeviceTimezone();

    expect(me.updates, isEmpty);
    expect(c.read(userPreferencesProvider).value?.timezone, isNull);
    expect(c.read(zoneProvider), 'America/Chicago');
  });

  test('completeSetup sends setup_completed and then adopts the device zone when none is saved', () async {
    final me = _FakeMe(fakePreferences('en-US', timezone: null, setupPending: true));
    final c = _container(me, deviceZone: 'America/Chicago');
    await c.read(userPreferencesProvider.future);
    await c.read(deviceZoneProvider.future);
    final notifier = c.read(userPreferencesProvider.notifier);

    // A first attempt while setup is pending marks the adoption as tried without saving.
    await notifier.adoptDeviceTimezone();
    expect(me.updates, isEmpty);

    await notifier.completeSetup();

    expect(me.updates.map((u) => u.toJson()).toList(), [
      {'setup_completed': true},
      {'device_timezone': 'America/Chicago'},
    ]);
    expect(c.read(userPreferencesProvider).value?.setupCompletedAt, isNotNull);
    expect(c.read(userPreferencesProvider).value?.timezone, 'America/Chicago');
  });

  test('completeSetup sends only setup_completed when a zone is already saved', () async {
    final me = _FakeMe(fakePreferences('en-US', timezone: 'UTC', setupPending: true));
    final c = _container(me, deviceZone: 'America/Chicago');
    await c.read(userPreferencesProvider.future);

    await c.read(userPreferencesProvider.notifier).completeSetup();

    expect(me.updates.map((u) => u.toJson()).toList(), [
      {'setup_completed': true},
    ]);
    expect(c.read(userPreferencesProvider).value?.timezone, 'UTC');
  });

  test('dismissChecklist sends checklist_dismissed', () async {
    final me = _FakeMe(fakePreferences('en-US', checklistDismissed: false));
    final c = _container(me);
    await c.read(userPreferencesProvider.future);

    await c.read(userPreferencesProvider.notifier).dismissChecklist();

    expect(me.updates.single.toJson(), {'checklist_dismissed': true});
    expect(c.read(userPreferencesProvider).value?.checklistDismissed, isTrue);
  });

  test('adoptDeviceTimezone sends nothing for a saved zone, UTC included', () async {
    for (final saved in ['UTC', 'Europe/Paris']) {
      final me = _FakeMe(fakePreferences('en-US', timezone: saved));
      final c = _container(me, deviceZone: 'America/Chicago');
      await c.read(userPreferencesProvider.future);

      await c.read(userPreferencesProvider.notifier).adoptDeviceTimezone();

      expect(me.updates, isEmpty, reason: saved);
      expect(c.read(zoneProvider), saved);
    }
  });

  test('a failed adopt changes nothing and shows nothing; the device zone is still used', () async {
    final me = _FakeMe(fakePreferences('en-US', timezone: null))..failUpdates = true;
    final c = _container(me, deviceZone: 'America/Chicago');
    await c.read(userPreferencesProvider.future);
    await c.read(deviceZoneProvider.future);

    await c.read(userPreferencesProvider.notifier).adoptDeviceTimezone();

    expect(me.updates, hasLength(1));
    final state = c.read(userPreferencesProvider);
    expect(state.hasError, isFalse);
    expect(state.value?.timezone, isNull);
    expect(c.read(zoneProvider), 'America/Chicago');
  });

  test('zoneProvider uses the saved zone, else the device zone, else UTC', () async {
    final savedUtc = _FakeMe(fakePreferences('en-US', timezone: 'UTC'));
    final c1 = _container(savedUtc, deviceZone: 'Asia/Tokyo');
    await c1.read(userPreferencesProvider.future);
    await c1.read(deviceZoneProvider.future);
    expect(c1.read(zoneProvider), 'UTC');

    final none = _FakeMe(fakePreferences('en-US', timezone: null));
    final c2 = _container(none, deviceZone: 'Asia/Tokyo');
    await c2.read(userPreferencesProvider.future);
    await c2.read(deviceZoneProvider.future);
    expect(c2.read(zoneProvider), 'Asia/Tokyo');

    final noDevice = _FakeMe(fakePreferences('en-US', timezone: null));
    final c3 = _container(noDevice);
    await c3.read(userPreferencesProvider.future);
    await c3.read(deviceZoneProvider.future);
    expect(c3.read(zoneProvider), 'UTC');
  });

  test('updates send only the changed preference fields', () async {
    final me = _FakeMe(fakePreferences('en-US', timezone: 'UTC'));
    final c = _container(me);
    await c.read(userPreferencesProvider.future);
    final notifier = c.read(userPreferencesProvider.notifier);

    await notifier.updateTimezone('Asia/Riyadh');
    expect(me.updates.last.toJson(), {'timezone': 'Asia/Riyadh'});

    await notifier.updateEmailNotifications(false);
    expect(me.updates.last.toJson(), {'email_notifications': false});

    await notifier.updateCommentDigest(true);
    expect(me.updates.last.toJson(), {'comment_digest': true});

    await notifier.updateSwitch(NotificationKind.deliveryFailed, push: false);
    expect(me.updates.last.toJson(), {
      'switches': [
        {'kind': 'delivery_failed', 'push': false},
      ],
    });
    await notifier.updateSwitch(NotificationKind.deliveryFailed, email: true);
    expect(me.updates.last.toJson(), {
      'switches': [
        {'kind': 'delivery_failed', 'email': true},
      ],
    });
  });

  test('calendar week updates send raw maps with explicit nulls and keep at least one work day', () async {
    final me = _FakeMe(fakePreferences('en-US', weekStartsOn: null, workDays: null));
    final c = _container(me);
    await c.read(userPreferencesProvider.future);
    final notifier = c.read(userPreferencesProvider.notifier);

    await notifier.updateWeekStartsOn(WeekdayDto.saturday);
    expect(me.calendars.last, {'week_starts_on': 'saturday'});
    expect(c.read(userPreferencesProvider).value?.weekStartsOn, WeekdayDto.saturday);

    await notifier.updateWeekStartsOn(null);
    expect(me.calendars.last.containsKey('week_starts_on'), isTrue);
    expect(me.calendars.last['week_starts_on'], isNull);
    expect(c.read(userPreferencesProvider).value?.weekStartsOn, isNull);

    await notifier.updateWorkDays([WeekdayDto.monday, WeekdayDto.tuesday]);
    expect(me.calendars.last, {
      'work_days': ['monday', 'tuesday'],
    });

    await notifier.updateWorkDays(null);
    expect(me.calendars.last.containsKey('work_days'), isTrue);
    expect(me.calendars.last['work_days'], isNull);

    final before = me.calendars.length;
    await notifier.updateWorkDays(const []);
    expect(me.calendars.length, before);
  });

  test('MeRepository.updateCalendarWeek sends an explicit JSON null for automatic', () async {
    final adapter = ScriptedAdapter(
      (o) async => ScriptedAdapter.json(200, fakePreferences('en-US', timezone: 'UTC').toJson()),
    );
    final dio = Dio(BaseOptions(baseUrl: 'https://api.test'))..httpClientAdapter = adapter;
    final repo = MeRepository(MeClient(dio), dio: dio);

    await repo.updateCalendarWeek({'week_starts_on': null, 'work_days': null});

    expect(adapter.requests.single.method, 'PUT');
    expect(adapter.requests.single.uri.path, '/api/v1/me/preferences');
    final data = adapter.requests.single.data;
    final decoded = data is String ? jsonDecode(data) : data;
    expect(decoded, {'week_starts_on': null, 'work_days': null});
  });

  test('signing in again after the session ended loads the new user, not the old zone', () async {
    final me = _FakeMe(fakePreferences('en-US', timezone: 'Europe/Paris'));
    final c = _container(me, deviceZone: 'America/Chicago');
    c.listen(zoneProvider, (_, _) {});
    await c.read(userPreferencesProvider.future);
    await c.read(deviceZoneProvider.future);
    expect(c.read(zoneProvider), 'Europe/Paris');

    c.read(_sessionProvider.notifier).set(const SessionState.signedOut());
    await expectLater(c.read(userPreferencesProvider.future), throwsA(anything));
    expect(c.read(zoneProvider), 'America/Chicago');

    me.prefs = fakePreferences('en-US', timezone: null);
    c.read(_sessionProvider.notifier).set(const SessionState.signedIn());
    await c.read(userPreferencesProvider.notifier).adoptDeviceTimezone();
    expect(me.updates.single.toJson(), {'device_timezone': 'America/Chicago'});
    expect(c.read(userPreferencesProvider).value?.timezone, 'America/Chicago');
  });
}
