import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:postit/data/auth/session_manager.dart';
import 'package:postit/api/exports.dart';
import 'package:postit/data/http/api_error.dart';
import 'package:postit/data/repositories/me_repository.dart';
import 'package:postit/data/repositories/preferences_repository.dart';
import 'package:postit/l10n/gen/app_localizations.dart';
import 'package:postit/state/ai.dart';
import 'package:postit/state/calendar_week.dart';
import 'package:postit/state/providers.dart';
import 'package:postit/state/user_preferences.dart';
import 'package:postit/ui/screens/preferences_screen.dart';
import 'package:postit/ui/theme/app_theme.dart';
import 'package:postit/ui/widgets/theme_control.dart';

import '../../helpers/ai_harness.dart';
import '../../helpers/fake_users.dart';
import '../../helpers/harness.dart';

class _FakeMe implements MeRepository {
  _FakeMe(this.prefs);

  PreferencesDto prefs;
  final updates = <UpdatePreferences>[];
  final calendars = <Map<String, Object?>>[];
  bool failUpdates = false;
  bool failLoad = false;
  Completer<void>? calendarGate;

  @override
  Future<PreferencesDto> getPreferences() async => failLoad ? throw const ApiError(0, 'network') : prefs;

  @override
  Future<PreferencesDto> updatePreferences(UpdatePreferences body) async {
    updates.add(body);
    if (failUpdates) throw const ApiError(500, 'internal');
    final p = prefs;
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
      checklistDismissed: p.checklistDismissed,
      commentDigest: body.commentDigest ?? p.commentDigest,
      emailNotifications: body.emailNotifications ?? p.emailNotifications,
      locale: body.locale ?? p.locale,
      setupCompletedAt: p.setupCompletedAt,
      storeAiPrompts: body.storeAiPrompts ?? p.storeAiPrompts,
      switches: switches,
      timezone: body.timezone ?? p.timezone,
      weekStartsOn: p.weekStartsOn,
      workDays: p.workDays,
    );
    return prefs;
  }

  @override
  Future<PreferencesDto> updateCalendarWeek(Map<String, Object?> body) async {
    calendars.add(body);
    await calendarGate?.future;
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

Future<ProviderContainer> _pumpPreferences(
  WidgetTester tester,
  _FakeMe me, {
  Locale weekLocale = const Locale('en', 'US'),
  String? deviceZone = 'America/Chicago',
  Future<List<AiPresetDto>?> Function()? aiPresets,
}) async {
  final container = ProviderContainer(
    retry: (retryCount, error) => null,
    overrides: [
      sessionStateProvider.overrideWithValue(const SessionState.signedIn()),
      meRepositoryProvider.overrideWithValue(me),
      preferencesProvider.overrideWithValue(PreferencesRepository(null)),
      deviceZoneProvider.overrideWith((ref) async => deviceZone),
      deviceWeekLocaleProvider.overrideWithValue(weekLocale),
      aiPresetsProvider.overrideWith((ref) async => await (aiPresets ?? () async => null)()),
    ],
  );
  addTearDown(container.dispose);
  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: MaterialApp(
        locale: const Locale('en'),
        supportedLocales: AppLocalizations.supportedLocales,
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        theme: buildTheme(Brightness.light),
        home: const PreferencesScreen(),
      ),
    ),
  );
  await tester.pumpAndSettle();
  return container;
}

String _kindKey(NotificationKind kind) => kind.toJson();

Future<void> _tapVisible(WidgetTester tester, Finder finder) async {
  await tester.ensureVisible(finder);
  await tester.pumpAndSettle();
  await tester.tap(finder);
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('the time zone picker searches IANA zones and saves the chosen one', (tester) async {
    final me = _FakeMe(fakePreferences('en-US', timezone: null));
    await _pumpPreferences(tester, me);

    expect(find.text('Time zone'), findsOneWidget);
    expect(find.text('America/Chicago'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('zone-picker')));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const ValueKey('zone-search')), 'Riyadh');
    await tester.pumpAndSettle();
    expect(find.text('Asia/Riyadh'), findsOneWidget);
    await tester.tap(find.text('Asia/Riyadh'));
    await tester.pumpAndSettle();

    expect(me.updates.last.toJson(), {'timezone': 'Asia/Riyadh'});
    expect(find.byKey(const ValueKey('zone-search')), findsNothing);
    expect(find.text('Asia/Riyadh'), findsOneWidget);
  });

  testWidgets('renders every notification kind with push and only allowed email switches', (tester) async {
    final switches = [
      for (final kind in NotificationKindValue.values)
        KindSwitchDto(
          kind: NotificationKind.fromJson(kind.value),
          push: true,
          email: kind == NotificationKindValue.deliveryPublished ? null : true,
        ),
    ];
    final me = _FakeMe(fakePreferences('en-US', switches: switches));
    await _pumpPreferences(tester, me);

    for (final kind in switches) {
      final key = _kindKey(kind.kind);
      expect(find.text(_kindName(kind.kind)), findsOneWidget, reason: key);
      expect(find.byKey(ValueKey('switch-push-$key')), findsOneWidget, reason: key);
      if (kind.email == null) {
        expect(find.byKey(ValueKey('switch-email-$key')), findsNothing, reason: key);
      } else {
        expect(find.byKey(ValueKey('switch-email-$key')), findsOneWidget, reason: key);
      }
    }
    expect(find.byKey(const ValueKey('store-ai-prompts')), findsNothing);
    expect(find.textContaining('Store AI'), findsNothing);
  });

  testWidgets('toggling a kind sends only that KindSwitchUpdate', (tester) async {
    final me = _FakeMe(
      fakePreferences(
        'en-US',
        switches: const [
          KindSwitchDto(kind: NotificationKind.deliveryFailed, push: true, email: true),
          KindSwitchDto(kind: NotificationKind.newComments, push: true, email: null),
        ],
      ),
    );
    await _pumpPreferences(tester, me);

    await _tapVisible(
      tester,
      find.descendant(of: find.byKey(const ValueKey('switch-push-delivery_failed')), matching: find.byType(Switch)),
    );
    expect(me.updates.last.toJson(), {
      'switches': [
        {'kind': 'delivery_failed', 'push': false},
      ],
    });

    await _tapVisible(
      tester,
      find.descendant(of: find.byKey(const ValueKey('switch-email-delivery_failed')), matching: find.byType(Switch)),
    );
    expect(me.updates.last.toJson(), {
      'switches': [
        {'kind': 'delivery_failed', 'email': false},
      ],
    });
  });

  testWidgets('calendar week first day sends the day and automatic sends null', (tester) async {
    final me = _FakeMe(fakePreferences('en-US', weekStartsOn: null, workDays: null));
    await _pumpPreferences(tester, me);
    expect(find.text('Automatic (Sunday)'), findsOneWidget);
    expect(find.text('Automatic (Monday to Friday)'), findsOneWidget);

    await _tapVisible(tester, find.byKey(const ValueKey('first-day-dropdown')));
    await tester.tap(find.text('Saturday').last);
    await tester.pumpAndSettle();
    expect(me.calendars.last, {'week_starts_on': 'saturday'});

    await _tapVisible(tester, find.byKey(const ValueKey('first-day-dropdown')));
    await tester.tap(find.text('Automatic (Sunday)').last);
    await tester.pumpAndSettle();
    expect(me.calendars.last.containsKey('week_starts_on'), isTrue);
    expect(me.calendars.last['week_starts_on'], isNull);
  });

  testWidgets('work days cannot turn off the last day and automatic clears them', (tester) async {
    final me = _FakeMe(fakePreferences('en-US', workDays: [WeekdayDto.friday]));
    await _pumpPreferences(tester, me);

    final friday = find.byKey(const ValueKey('work-day-friday'));
    await tester.ensureVisible(friday);
    await tester.pumpAndSettle();
    expect(friday, findsOneWidget);
    expect(tester.widget<CheckboxListTile>(friday).onChanged, isNull);
    await tester.tap(friday, warnIfMissed: false);
    await tester.pumpAndSettle();
    expect(me.calendars, isEmpty);

    await _tapVisible(tester, find.byKey(const ValueKey('work-days-mode')));
    await tester.tap(find.text('Automatic (Monday to Friday)').last);
    await tester.pumpAndSettle();
    expect(me.calendars.last.containsKey('work_days'), isTrue);
    expect(me.calendars.last['work_days'], isNull);
  });

  testWidgets('work days toggle sends the chosen days Monday first', (tester) async {
    final me = _FakeMe(fakePreferences('en-US', workDays: [WeekdayDto.monday, WeekdayDto.tuesday]));
    await _pumpPreferences(tester, me);

    await _tapVisible(tester, find.byKey(const ValueKey('work-day-tuesday')));
    expect(me.calendars.last, {
      'work_days': ['monday'],
    });
  });

  testWidgets('master email and digest switches send their own fields', (tester) async {
    final me = _FakeMe(fakePreferences('en-US', emailNotifications: true, commentDigest: false));
    await _pumpPreferences(tester, me);

    await _tapVisible(tester, find.byKey(const ValueKey('email-notifications')));
    expect(me.updates.last.toJson(), {'email_notifications': false});

    await _tapVisible(tester, find.byKey(const ValueKey('comment-digest')));
    expect(me.updates.last.toJson(), {'comment_digest': true});
  });

  testWidgets('Profile links to Preferences, which holds theme and language', (tester) async {
    final manager = await signedInManager();
    final me = _FakeMe(fakePreferences('en-US'));
    await pumpApp(
      tester,
      overrides: [
        sessionManagerProvider.overrideWith((ref) async => manager),
        meProvider.overrideWith((ref) async => fakeMe(StatusDto.active)),
        meRepositoryProvider.overrideWithValue(me),
        deviceZoneProvider.overrideWith((ref) async => 'UTC'),
      ],
    );
    await tester.tap(find.descendant(of: find.byType(NavigationBar), matching: find.text('Profile')));
    await tester.pumpAndSettle();
    expect(find.byType(SegmentedButton<ThemeMode>), findsNothing);
    await tester.tap(find.text('Preferences'));
    await tester.pumpAndSettle();
    expect(find.byType(PreferencesScreen), findsOneWidget);
    expect(find.byType(ThemeControl), findsOneWidget);
    final path = GoRouter.of(tester.element(find.byType(PreferencesScreen))).state.uri.path;
    expect(path, '/profile/preferences');
  });

  testWidgets('choosing the zone already shown saves it while none is saved', (tester) async {
    final me = _FakeMe(fakePreferences('en-US', timezone: null));
    await _pumpPreferences(tester, me);
    await tester.tap(find.byKey(const ValueKey('zone-picker')));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const ValueKey('zone-search')), 'America/Chicago');
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(ListTile, 'America/Chicago').last);
    await tester.pumpAndSettle();
    expect(me.updates.single.timezone, 'America/Chicago');
  });

  testWidgets('two quick work day changes are both kept', (tester) async {
    final me = _FakeMe(fakePreferences('en-US', timezone: 'UTC'));
    await _pumpPreferences(tester, me);
    await tester.ensureVisible(find.byKey(const ValueKey('work-days-mode')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('work-days-mode')));
    await tester.pumpAndSettle();
    await tester.tap(find.byType(DropdownMenuItem<String>).last);
    await tester.pumpAndSettle();
    final gate = me.calendarGate = Completer<void>();
    for (final day in ['saturday', 'sunday']) {
      await tester.ensureVisible(find.byKey(ValueKey('work-day-$day')));
      await tester.pump();
      await tester.tap(find.byKey(ValueKey('work-day-$day')));
      await tester.pump();
    }
    gate.complete();
    await tester.pumpAndSettle();
    expect(me.calendars.last['work_days'], [
      'monday', 'tuesday', 'wednesday', 'thursday', 'friday', 'saturday', 'sunday', //
    ]);
  });

  testWidgets('store_ai_prompts is shown and saved only when AI is available', (tester) async {
    final me = _FakeMe(fakePreferences('en-US', storeAiPrompts: false));
    await _pumpPreferences(tester, me, aiPresets: () async => [aiPreset()]);

    final tile = find.byKey(const ValueKey('store-ai-prompts'));
    await tester.ensureVisible(tile);
    await tester.pumpAndSettle();
    expect(tile, findsOneWidget);
    expect(find.text('Keep AI prompts'), findsOneWidget);
    expect(find.textContaining('This applies to your own workspace only.'), findsOneWidget);
    await tester.tap(tile);
    await tester.pumpAndSettle();
    expect(me.updates.last.toJson(), {'store_ai_prompts': true});
    expect(tester.widget<SwitchListTile>(tile).value, isTrue);
  });

  testWidgets('store_ai_prompts stays hidden when AI is unavailable or fails', (tester) async {
    for (final presets in <Future<List<AiPresetDto>?> Function()>[
      () async => null,
      () async => throw const ApiError(500, 'internal'),
    ]) {
      final me = _FakeMe(fakePreferences('en-US'));
      await _pumpPreferences(tester, me, aiPresets: presets);
      expect(find.byKey(const ValueKey('store-ai-prompts')), findsNothing);
      await tester.pumpWidget(const SizedBox.shrink());
    }
  });

  testWidgets('preferences that failed to load can be retried', (tester) async {
    final me = _FakeMe(fakePreferences('en-US', timezone: 'UTC'))..failLoad = true;
    await _pumpPreferences(tester, me);
    expect(find.text('Time zone'), findsNothing);
    me.failLoad = false;
    await tester.tap(find.byKey(const ValueKey('load-error-retry')));
    await tester.pumpAndSettle();
    expect(find.text('Time zone'), findsOneWidget);
  });
}

String _kindName(NotificationKind kind) => switch (kind) {
  NotificationKind.deliveryDeadLettered => 'Post not published',
  NotificationKind.deliveryFailed => 'Post failed',
  NotificationKind.deliveryOutcomeUnknown => 'Post status unknown',
  NotificationKind.deliveryParked => 'Post on hold',
  NotificationKind.smallerCopyQuestion => 'Post needs a smaller copy',
  NotificationKind.deliveryStale => 'Post needs you',
  NotificationKind.jobPartial => 'Post partly published',
  NotificationKind.accountNeedsReconnect => 'Reconnect an account',
  NotificationKind.accountRevokedByPlatform => 'Account access revoked',
  NotificationKind.reconnectByPassed => 'Reconnect date passed',
  NotificationKind.recurrenceSkipped => 'Recurring post skipped',
  NotificationKind.deliveryPublished => 'Post published',
  NotificationKind.reconnectReminder => 'Reconnect soon',
  NotificationKind.delegationChanged => 'Shared access changed',
  NotificationKind.newComments => 'New comments',
  NotificationKind.userPending => 'New user waiting',
  _ => kind.toJson(),
};
