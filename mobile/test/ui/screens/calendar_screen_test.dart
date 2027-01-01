import 'dart:async';
import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:postit/api/exports.dart'
    show
        AccountDto,
        AgentDescriptor,
        CalendarItemDto,
        CampaignDto,
        MediaDto,
        PageCampaignDto,
        PreferencesDto,
        StatusDto,
        WeekdayDto,
        WorkspaceDto;
import 'package:postit/data/http/api_error.dart';
import 'package:postit/data/repositories/publishing_repository.dart';
import 'package:postit/l10n/gen/app_localizations.dart';
import 'package:postit/state/accounts.dart';
import 'package:postit/state/calendar.dart';
import 'package:postit/state/calendar_week.dart';
import 'package:postit/state/campaigns.dart';
import 'package:postit/state/media.dart';
import 'package:postit/state/platforms.dart';
import 'package:postit/state/providers.dart';
import 'package:postit/state/publishing.dart';
import 'package:postit/state/workspace.dart';
import 'package:postit/ui/screens/calendar_screen.dart';
import 'package:postit/ui/screens/shell_screen.dart';
import 'package:postit/ui/theme/app_theme.dart';
import 'package:postit/ui/theme/tokens.dart';
import 'package:postit/ui/widgets/auto_text.dart';
import 'package:postit/ui/widgets/calendar_post_card.dart';
import 'package:postit/ui/widgets/schedule_input.dart';
import 'package:table_calendar/table_calendar.dart';

import '../../helpers/fake_accounts.dart';
import '../../helpers/fake_brand_campaigns.dart';
import '../../helpers/fake_media.dart';
import '../../helpers/fake_publishing.dart';
import '../../helpers/fake_users.dart';
import '../../helpers/harness.dart';
import '../../helpers/scripted_adapter.dart';

Object? _decode(Object? data) => data is String ? jsonDecode(data) : data;

String? _ifMatch(RequestOptions o) => (o.headers['If-Match'] ?? o.headers['if-match'])?.toString();

Map<String, Object?> _postJson({
  String id = 'p1',
  String text = 'Full post text',
  String? link,
  List<Map<String, Object?>> media = const [],
  String? campaignId,
  List<String> targets = const ['a1'],
}) => {
  'id': id,
  'kind': 'post',
  'text': text,
  'tags': <String>[],
  'link': ?link,
  'campaign_id': ?campaignId,
  'disclose_ai_generated': false,
  'has_live_history': false,
  'status': 'draft',
  'version': 1,
  'created_at': '2026-12-01T10:00:00Z',
  'updated_at': '2026-12-01T11:00:00Z',
  'last_published': <Object?>[],
  'media': media,
  'targets': targets,
  'overrides': <Object?>[],
};

bool _inRange(Object? raw, DateTime from, DateTime to) {
  if (raw is! String) return false;
  final at = DateTime.tryParse(raw)?.toUtc();
  if (at == null) return false;
  return !at.isBefore(from.toUtc()) && at.isBefore(to.toUtc());
}

class _Scheduler {
  final calls = <({Duration duration, void Function() callback})>[];
  int cancels = 0;

  PublishCancel schedule(Duration duration, void Function() callback) {
    calls.add((duration: duration, callback: callback));
    return () => cancels++;
  }
}

class _CalendarServer {
  _CalendarServer({List<Map<String, Object?>> items = const [], Map<String, Map<String, Object?>>? posts})
    : items = [...items],
      posts = {...?posts};

  final List<Map<String, Object?>> items;
  final Map<String, Map<String, Object?>> posts;
  final requests = <RequestOptions>[];
  int calendarCalls = 0;
  int? calendarFailureStatus;
  Future<ResponseBody> Function(RequestOptions)? patch;
  Completer<void>? calendarGate;
  Completer<void>? patchGate;
  Completer<void>? postGate;

  late final ScriptedAdapter adapter = ScriptedAdapter(handle);

  Future<ResponseBody> handle(RequestOptions o) async {
    requests.add(o);
    final path = o.uri.path;
    final method = o.method;
    if (method == 'GET' && path == '/api/v1/calendar') {
      calendarCalls++;
      if (calendarGate case final gate?) await gate.future;
      if (calendarFailureStatus case final status?) {
        return ScriptedAdapter.json(status, {'code': 'internal', 'status': status});
      }
      final from = DateTime.parse(o.uri.queryParameters['from']!);
      final to = DateTime.parse(o.uri.queryParameters['to']!);
      return ScriptedAdapter.json(200, {
        'items': [
          for (final item in items)
            if (_inRange(item['scheduled_at'], from, to)) item,
        ],
      });
    }
    if (method == 'PATCH' && path.startsWith('/api/v1/publish-jobs/')) {
      final handler = patch;
      if (handler != null) return handler(o);
      final gate = patchGate;
      if (gate != null) await gate.future;
      final body = _decode(o.data) as Map;
      final at = Map<String, Object?>.from(body['at'] as Map);
      final instant = scheduleInstant(ScheduleLocal(local: at['local']! as String, zone: at['zone']! as String));
      final jobId = path.split('/').last;
      if (instant != null) {
        for (final item in items) {
          if (item['job_id'] == jobId) item['scheduled_at'] = instant.toIso8601String();
        }
      }
      return ScriptedAdapter.json(200, {
        'moved': ['d1'],
        'failed': <String>[],
      });
    }
    if (method == 'GET' && path == '/api/v1/publish-jobs') {
      return ScriptedAdapter.json(200, {'data': <Object?>[], 'page': 1, 'page_size': 20, 'total': 0});
    }
    if (method == 'GET' && path.startsWith('/api/v1/publish-jobs/')) {
      final id = path.split('/').last;
      return ScriptedAdapter.json(
        200,
        jobJson(id: id, postId: 'p1', scheduledAt: '2027-01-05T12:00:00Z'),
        headers: {
          'etag': ['"v1-$id"'],
        },
      );
    }
    if (method == 'GET' && path.startsWith('/api/v1/posts/')) {
      final id = path.split('/').last;
      final gate = postGate;
      if (gate != null) await gate.future;
      final post = posts[id];
      if (post == null) return ScriptedAdapter.json(404, {'code': 'not_found', 'status': 404});
      return ScriptedAdapter.json(
        200,
        post,
        headers: {
          'etag': ['"v${post['version'] ?? 1}-$id"'],
        },
      );
    }
    if (method == 'POST' && path == '/api/v1/posts') {
      final body = Map<String, Object?>.from(o.data as Map);
      const id = 'p9';
      final post = _postJson(
        id: id,
        text: body['text'] as String? ?? '',
        link: body['link'] as String?,
        campaignId: body['campaign_id'] as String?,
        targets: (body['targets'] as List?)?.cast<String>() ?? const ['a1'],
      );
      posts[id] = post;
      return ScriptedAdapter.json(
        201,
        post,
        headers: {
          'etag': ['"v1-$id"'],
        },
      );
    }
    if (method == 'PATCH' && path.startsWith('/api/v1/posts/')) {
      final id = path.split('/').last;
      final post = posts[id];
      if (post == null) return ScriptedAdapter.json(404, {'code': 'not_found', 'status': 404});
      final body = Map<String, Object?>.from(o.data as Map);
      if (body.containsKey('text')) post['text'] = body['text'];
      post['version'] = (post['version'] as int? ?? 1) + 1;
      return ScriptedAdapter.json(
        200,
        post,
        headers: {
          'etag': ['"v${post['version']}-$id"'],
        },
      );
    }
    if (method == 'POST' && path.endsWith('/validate')) {
      return ScriptedAdapter.json(200, {'valid': true, 'violations': <Object?>[], 'targets': <Object?>[]});
    }
    if (method == 'POST' && path.endsWith('/publish')) {
      final id = path.split('/')[4];
      return ScriptedAdapter.json(201, jobJson(id: 'j9', postId: id, scheduledAt: '2027-01-05T09:00:00Z'));
    }
    return ScriptedAdapter.json(404, {'code': 'not_found', 'status': 404});
  }
}

class _StubPublishingRepository extends PublishingRepository {
  _StubPublishingRepository(this.calendarItems) : super(Dio(BaseOptions(baseUrl: 'https://api.test')));
  final List<CalendarItemDto> calendarItems;

  @override
  Future<List<CalendarItemDto>> getCalendar({required DateTime from, required DateTime to}) async => calendarItems;
}

class _GatedCampaignsRepository extends FakeCampaignsRepository {
  _GatedCampaignsRepository(super.campaigns);
  Completer<void>? gate;

  @override
  Future<PageCampaignDto> list({bool includeArchived = false, int page = 1, int pageSize = 20}) async {
    final pending = gate;
    if (pending != null) await pending.future;
    return super.list(includeArchived: includeArchived, page: page, pageSize: pageSize);
  }
}

class _Rig {
  _Rig(this.server, this.container, this.scheduler, this.meRepo);
  final _CalendarServer server;
  final ProviderContainer container;
  final _Scheduler scheduler;
  final FakeMeRepository meRepo;
}

Future<_Rig> _pump(
  WidgetTester tester, {
  required _CalendarServer server,
  List<WorkspaceDto> workspaces = const [],
  String? activeOwner,
  DateTime Function()? clock,
  Size size = const Size(400, 1200),
  Locale deviceLocale = const Locale('en', 'US'),
  String timezone = 'UTC',
  WeekdayDto? weekStartsOn,
  List<WeekdayDto>? workDays,
  List<AccountDto>? accounts,
  List<CampaignDto>? campaigns,
  FakeCampaignsRepository? campaignsRepo,
  List<AgentDescriptor>? platforms,
  List<MediaDto>? media,
  Object? prefsError,
  Completer<PreferencesDto>? prefsGate,
}) async {
  final scheduler = _Scheduler();
  final meRepo =
      FakeMeRepository(fakePreferences('en-US', timezone: timezone, weekStartsOn: weekStartsOn, workDays: workDays))
        ..loadError = prefsError
        ..loadGate = prefsGate;
  final dio = Dio(BaseOptions(baseUrl: 'https://api.test'))..httpClientAdapter = server.adapter;
  final manager = await signedInManager();
  await pumpApp(
    tester,
    size: size,
    zone: null,
    clock: clock ?? () => DateTime.utc(2027, 1, 5, 8),
    workspaces: workspaces,
    overrides: [
      sessionManagerProvider.overrideWith((ref) async => manager),
      meProvider.overrideWith((ref) async => fakeMe(StatusDto.active)),
      meRepositoryProvider.overrideWithValue(meRepo),
      deviceWeekLocaleProvider.overrideWithValue(deviceLocale),
      apiDioProvider.overrideWithValue(dio),
      accountsRepositoryProvider.overrideWithValue(
        FakeAccountsRepository(accounts ?? [fakeAccount('a1', name: 'Shop')]),
      ),
      platformsRepositoryProvider.overrideWithValue(FakePlatformsRepository(platforms ?? [fakePlatform()])),
      campaignsRepositoryProvider.overrideWithValue(campaignsRepo ?? FakeCampaignsRepository(campaigns ?? [])),
      mediaRepositoryProvider.overrideWithValue(FakeMediaRepository(items: media ?? [])),
      publishSchedulerProvider.overrideWithValue(scheduler.schedule),
    ],
  );
  final container = ProviderScope.containerOf(tester.element(find.byType(ShellScreen)));
  if (activeOwner != null) {
    container.read(activeWorkspaceOwnerIdProvider.notifier).switchTo(activeOwner);
    await tester.pumpAndSettle();
  }
  GoRouter.of(tester.element(find.byType(ShellScreen))).go('/calendar');
  await tester.pumpAndSettle();
  return _Rig(server, container, scheduler, meRepo);
}

Future<_Rig> _pumpStandalone(
  WidgetTester tester, {
  required _CalendarServer server,
  DateTime Function()? clock,
  Size size = const Size(400, 1000),
  Locale deviceLocale = const Locale('en', 'US'),
  String timezone = 'UTC',
  WeekdayDto? weekStartsOn,
  List<WeekdayDto>? workDays,
  List<AccountDto>? accounts,
  List<CampaignDto>? campaigns,
  List<AgentDescriptor>? platforms,
  List<MediaDto>? media,
  Object? prefsError,
  Completer<PreferencesDto>? prefsGate,
  TextDirection direction = TextDirection.ltr,
  PublishingRepository? publishingRepository,
  bool settle = true,
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final scheduler = _Scheduler();
  final manager = await signedInManager();
  final meRepo =
      FakeMeRepository(fakePreferences('en-US', timezone: timezone, weekStartsOn: weekStartsOn, workDays: workDays))
        ..loadError = prefsError
        ..loadGate = prefsGate;
  final dio = Dio(BaseOptions(baseUrl: 'https://api.test'))..httpClientAdapter = server.adapter;
  await tester.pumpWidget(
    ProviderScope(
      retry: (retryCount, error) => null,
      overrides: [
        sessionManagerProvider.overrideWith((ref) async => manager),
        meRepositoryProvider.overrideWithValue(meRepo),
        deviceWeekLocaleProvider.overrideWithValue(deviceLocale),
        apiDioProvider.overrideWithValue(dio),
        if (publishingRepository != null) publishingRepositoryProvider.overrideWithValue(publishingRepository),
        clockProvider.overrideWithValue(clock ?? () => DateTime.utc(2027, 1, 5, 8)),
        accountsRepositoryProvider.overrideWithValue(
          FakeAccountsRepository(accounts ?? [fakeAccount('a1', name: 'Shop')]),
        ),
        platformsRepositoryProvider.overrideWithValue(FakePlatformsRepository(platforms ?? [fakePlatform()])),
        campaignsRepositoryProvider.overrideWithValue(FakeCampaignsRepository(campaigns ?? [])),
        mediaRepositoryProvider.overrideWithValue(FakeMediaRepository(items: media ?? [])),
        publishSchedulerProvider.overrideWithValue(scheduler.schedule),
      ],
      child: MaterialApp(
        locale: const Locale('en'),
        supportedLocales: AppLocalizations.supportedLocales,
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        theme: buildTheme(Brightness.light),
        home: Directionality(textDirection: direction, child: const CalendarScreen()),
      ),
    ),
  );
  if (settle) {
    await tester.pumpAndSettle();
  } else {
    await tester.pump();
    await tester.pump();
  }
  final container = ProviderScope.containerOf(tester.element(find.byType(CalendarScreen)));
  return _Rig(server, container, scheduler, meRepo);
}

void _go(WidgetTester tester, String path) {
  GoRouter.of(tester.element(find.byType(ShellScreen))).go(path);
}

String _path(WidgetTester tester) => GoRouter.of(tester.element(find.byType(ShellScreen))).state.uri.toString();

Finder _card(String jobId) => find.byKey(ValueKey('calendar-post-$jobId'));

Finder _view(String name) => find.byKey(ValueKey('calendar-view-$name'));

Future<void> _tapView(WidgetTester tester, String name) async {
  await tester.tap(_view(name));
  await tester.pumpAndSettle();
}

Future<void> _longPressDrag(WidgetTester tester, Finder from, Finder to) async {
  final start = tester.getCenter(from);
  final end = tester.getCenter(to);
  final gesture = await tester.startGesture(start);
  await tester.pump(const Duration(milliseconds: 650));
  await gesture.moveTo(end);
  await tester.pump();
  await gesture.up();
  await tester.pump();
}

Future<void> _pickSchedule(WidgetTester tester, String hour, String minute) async {
  await tester.tap(find.byKey(const ValueKey('schedule-date')));
  await tester.pumpAndSettle();
  await tester.tap(find.descendant(of: find.byType(Dialog), matching: find.text('OK')));
  await tester.pumpAndSettle();
  await tester.tap(find.byKey(const ValueKey('schedule-time')));
  await tester.pumpAndSettle();
  final fields = find.descendant(of: find.byType(Dialog), matching: find.byType(TextField));
  await tester.enterText(fields.at(0), hour);
  await tester.enterText(fields.at(1), minute);
  await tester.tap(find.descendant(of: find.byType(Dialog), matching: find.text('OK')));
  await tester.pumpAndSettle();
}

Future<void> _addTarget(WidgetTester tester, String id) async {
  await tester.ensureVisible(find.byKey(const ValueKey('composer-choose-targets')));
  await tester.pumpAndSettle();
  await tester.tap(find.byKey(const ValueKey('composer-choose-targets')));
  await tester.pumpAndSettle();
  await tester.tap(find.byKey(ValueKey('target-account-$id')));
  await tester.pumpAndSettle();
  await tester.tap(find.byKey(const ValueKey('target-picker-done')));
  await tester.pumpAndSettle();
}

void main() {
  group('views and range', () {
    testWidgets('opens on Agenda by default with a 30-day range', (tester) async {
      final server = _CalendarServer(
        items: [calendarItemJson(jobId: 'j1', scheduledAt: '2027-01-10T10:00:00Z', textHead: 'First post')],
      );
      await _pump(tester, server: server, clock: () => DateTime.utc(2027, 1, 5, 8));
      final calendarRequest = server.requests.singleWhere((r) => r.uri.path == '/api/v1/calendar');
      expect(calendarRequest.uri.queryParameters, {
        'from': '2027-01-05T00:00:00.000Z',
        'to': '2027-02-04T00:00:00.000Z',
      });
      expect(find.byType(TableCalendar<CalendarDayItem>), findsNothing);
      expect(_card('j1'), findsOneWidget);
      expect(find.byKey(const ValueKey('calendar-header-2027-01-10')), findsOneWidget);
      expect(find.byTooltip('Previous 30 days'), findsOneWidget);
      expect(find.byTooltip('Next 30 days'), findsOneWidget);
    });

    testWidgets('"Show more" requests the next 30-day chunk, stays under 62 days, and merges items', (tester) async {
      final server = _CalendarServer(
        items: [
          calendarItemJson(jobId: 'j1', scheduledAt: '2027-01-10T10:00:00Z', textHead: 'In the first chunk'),
          calendarItemJson(jobId: 'j2', scheduledAt: '2027-02-20T10:00:00Z', textHead: 'In the next chunk'),
        ],
      );
      await _pump(tester, server: server, clock: () => DateTime.utc(2027, 1, 5, 8));
      expect(server.calendarCalls, 1);
      expect(_card('j2'), findsNothing);

      await tester.ensureVisible(find.byKey(const ValueKey('calendar-show-more')));
      await tester.tap(find.byKey(const ValueKey('calendar-show-more')));
      await tester.pumpAndSettle();

      expect(server.calendarCalls, 2);
      final ranges = [
        for (final r in server.requests.where((r) => r.uri.path == '/api/v1/calendar'))
          (from: DateTime.parse(r.uri.queryParameters['from']!), to: DateTime.parse(r.uri.queryParameters['to']!)),
      ];
      expect(ranges[1].from, DateTime.utc(2027, 2, 4));
      expect(ranges[1].to, DateTime.utc(2027, 3, 6));
      for (final range in ranges) {
        expect(range.to.difference(range.from), lessThanOrEqualTo(const Duration(days: 62)));
      }
      expect(_card('j1'), findsOneWidget);
      expect(_card('j2'), findsOneWidget);

      // Stepping resets the agenda to one chunk: the first step lands on the already loaded
      // second chunk, and the next loads a single 30-day range from there.
      await tester.tap(find.byKey(const ValueKey('calendar-next')));
      await tester.pumpAndSettle();
      expect(server.calendarCalls, 2);
      await tester.tap(find.byKey(const ValueKey('calendar-next')));
      await tester.pumpAndSettle();
      expect(server.calendarCalls, 3);
      final last = server.requests.lastWhere((r) => r.uri.path == '/api/v1/calendar');
      expect(DateTime.parse(last.uri.queryParameters['from']!), DateTime.utc(2027, 3, 6));
      expect(DateTime.parse(last.uri.queryParameters['to']!), DateTime.utc(2027, 4, 5));
    });

    testWidgets('switches between Agenda, Month, Week, and Work week and updates period tooltips', (tester) async {
      final server = _CalendarServer(
        items: [calendarItemJson(jobId: 'j1', scheduledAt: '2027-01-05T12:00:00Z', textHead: 'Today post')],
      );
      await _pump(tester, server: server, clock: () => DateTime.utc(2027, 1, 5, 8));
      // Agenda.
      expect(find.byKey(const ValueKey('calendar-view-agenda')), findsOneWidget);
      expect(find.byType(TableCalendar<CalendarDayItem>), findsNothing);

      // Today is disabled while today is in the period; stepping enables it.
      expect(tester.widget<InkWell>(find.byKey(const ValueKey('calendar-today'))).onTap, isNull);
      await tester.tap(find.byKey(const ValueKey('calendar-next')));
      await tester.pumpAndSettle();
      expect(tester.widget<InkWell>(find.byKey(const ValueKey('calendar-today'))).onTap, isNotNull);
      await tester.tap(find.byKey(const ValueKey('calendar-today')));
      await tester.pumpAndSettle();
      expect(tester.widget<InkWell>(find.byKey(const ValueKey('calendar-today'))).onTap, isNull);

      // Month.
      await _tapView(tester, 'month');
      final month = tester.widget<TableCalendar<CalendarDayItem>>(find.byType(TableCalendar<CalendarDayItem>));
      expect(month.calendarFormat, CalendarFormat.month);
      expect(month.headerVisible, isFalse);
      expect(month.sixWeekMonthsEnforced, isTrue);
      expect(month.availableGestures, AvailableGestures.none);
      expect(month.firstDay, DateTime.utc(2020));
      expect(month.lastDay, DateTime.utc(2100, 12, 31));
      expect(find.byTooltip('Previous month'), findsOneWidget);
      expect(find.byTooltip('Next month'), findsOneWidget);

      // Week.
      await _tapView(tester, 'week');
      final week = tester.widget<TableCalendar<CalendarDayItem>>(find.byType(TableCalendar<CalendarDayItem>));
      expect(week.calendarFormat, CalendarFormat.week);
      expect(week.availableGestures, AvailableGestures.none);
      expect(find.byTooltip('Previous week'), findsOneWidget);
      expect(find.byTooltip('Next week'), findsOneWidget);

      // Work week.
      await _tapView(tester, 'workweek');
      expect(find.byType(TableCalendar<CalendarDayItem>), findsNothing);
      expect(find.byTooltip('Previous work week'), findsOneWidget);
      expect(find.byTooltip('Next work week'), findsOneWidget);
      for (final day in ['04', '05', '06', '07', '08']) {
        expect(find.byKey(ValueKey('calendar-day-2027-01-$day')), findsOneWidget);
      }
      expect(find.byKey(const ValueKey('calendar-day-2027-01-09')), findsNothing);
    });

    testWidgets('Month shows six weeks for February 2027', (tester) async {
      final server = _CalendarServer();
      await _pump(tester, server: server, clock: () => DateTime.utc(2027, 2, 10, 8));
      await _tapView(tester, 'month');
      final month = tester.widget<TableCalendar<CalendarDayItem>>(find.byType(TableCalendar<CalendarDayItem>));
      expect(month.sixWeekMonthsEnforced, isTrue);
      expect(find.byKey(const ValueKey('calendar-grid-day-2027-01-31')), findsOneWidget);
      expect(find.byKey(const ValueKey('calendar-grid-day-2027-03-13')), findsOneWidget);
    });

    testWidgets('day backgrounds fill their column whatever the number of digits', (tester) async {
      await _pump(tester, server: _CalendarServer());
      for (final view in ['month', 'week']) {
        await _tapView(tester, view);
        final column = tester.getSize(find.byType(TableCalendar<CalendarDayItem>)).width / 7;
        final cells = find.byWidgetPredicate(
          (w) => w.key is ValueKey<String> && (w.key! as ValueKey<String>).value.startsWith('calendar-grid-day-'),
        );
        expect(cells, findsAtLeastNWidgets(7));
        for (final cell in cells.evaluate()) {
          final background = find.descendant(of: find.byWidget(cell.widget), matching: find.byType(DecoratedBox)).first;
          // The cell keeps a 2px margin on each side.
          expect(tester.getSize(background).width, closeTo(column - 4, 0.5), reason: '$view ${cell.widget.key}');
        }
      }
    });

    testWidgets('a swipe on the grid does not change the period', (tester) async {
      final server = _CalendarServer();
      await _pump(tester, server: server, clock: () => DateTime.utc(2027, 1, 5, 8));
      await _tapView(tester, 'month');
      final before = tester.widget<Text>(find.byKey(const ValueKey('calendar-title'))).data;
      final calls = server.calendarCalls;
      await tester.drag(find.byType(TableCalendar<CalendarDayItem>), const Offset(-300, 0));
      await tester.pumpAndSettle();
      expect(tester.widget<Text>(find.byKey(const ValueKey('calendar-title'))).data, before);
      expect(server.calendarCalls, calls);
    });

    testWidgets('Work week omits non-work days, counts hidden posts, and Show the full week switches to Week', (
      tester,
    ) async {
      final server = _CalendarServer(
        items: [
          calendarItemJson(jobId: 'jmon', scheduledAt: '2027-01-04T10:00:00Z', textHead: 'Monday post'),
          calendarItemJson(jobId: 'jtue', scheduledAt: '2027-01-05T12:00:00Z', textHead: 'Tuesday post'),
          calendarItemJson(jobId: 'jsat', scheduledAt: '2027-01-09T10:00:00Z', textHead: 'Saturday post'),
        ],
      );
      await _pump(tester, server: server, clock: () => DateTime.utc(2027, 1, 5, 8));
      await _tapView(tester, 'workweek');
      expect(find.byKey(const ValueKey('calendar-day-2027-01-04')), findsOneWidget);
      expect(find.byKey(const ValueKey('calendar-day-2027-01-08')), findsOneWidget);
      expect(find.byKey(const ValueKey('calendar-day-2027-01-09')), findsNothing);
      expect(find.text('1 post is on a day outside your work week.'), findsOneWidget);
      expect(_card('jmon'), findsOneWidget);
      expect(_card('jtue'), findsOneWidget);
      expect(_card('jsat'), findsNothing);

      await tester.tap(find.byKey(const ValueKey('calendar-show-week')));
      await tester.pumpAndSettle();
      expect(find.byType(TableCalendar<CalendarDayItem>), findsOneWidget);
      expect(
        tester.widget<TableCalendar<CalendarDayItem>>(find.byType(TableCalendar<CalendarDayItem>)).calendarFormat,
        CalendarFormat.week,
      );
      expect(find.textContaining('outside your work week'), findsNothing);
      expect(_card('jsat'), findsOneWidget);
    });

    testWidgets('uses the saved time zone for day boundaries, requests, and card times', (tester) async {
      final server = _CalendarServer(
        items: [
          calendarItemJson(jobId: 'jlate', scheduledAt: '2027-01-05T16:00:00Z', textHead: 'Tokyo next day'),
          calendarItemJson(jobId: 'jearly', scheduledAt: '2027-01-05T14:00:00Z', textHead: 'Tokyo same day'),
        ],
      );
      await _pump(tester, server: server, timezone: 'Asia/Tokyo', clock: () => DateTime.utc(2027, 1, 5, 10));
      final request = server.requests.singleWhere((r) => r.uri.path == '/api/v1/calendar');
      expect(request.uri.queryParameters, {'from': '2027-01-04T15:00:00.000Z', 'to': '2027-02-03T15:00:00.000Z'});
      expect(find.byKey(const ValueKey('calendar-header-2027-01-06')), findsOneWidget);
      expect(find.byKey(const ValueKey('calendar-header-2027-01-05')), findsOneWidget);
      expect(
        find.descendant(of: find.byKey(const ValueKey('calendar-section-2027-01-06')), matching: _card('jlate')),
        findsOneWidget,
      );
      expect(
        find.descendant(of: find.byKey(const ValueKey('calendar-section-2027-01-05')), matching: _card('jearly')),
        findsOneWidget,
      );
      expect(find.descendant(of: _card('jlate'), matching: find.text('1:00 AM')), findsOneWidget);
      expect(find.descendant(of: _card('jearly'), matching: find.text('11:00 PM')), findsOneWidget);
    });

    testWidgets('respects saved weekStartsOn and workDays', (tester) async {
      final server = _CalendarServer(
        items: [calendarItemJson(jobId: 'j1', scheduledAt: '2027-01-05T12:00:00Z', textHead: 'Post')],
      );
      await _pump(
        tester,
        server: server,
        clock: () => DateTime.utc(2027, 1, 5, 8),
        weekStartsOn: WeekdayDto.monday,
        workDays: const [WeekdayDto.monday, WeekdayDto.tuesday, WeekdayDto.wednesday, WeekdayDto.thursday],
      );
      await _tapView(tester, 'month');
      final month = tester.widget<TableCalendar<CalendarDayItem>>(find.byType(TableCalendar<CalendarDayItem>));
      expect(month.startingDayOfWeek, StartingDayOfWeek.monday);
      await _tapView(tester, 'workweek');
      for (final day in ['04', '05', '06', '07']) {
        expect(find.byKey(ValueKey('calendar-day-2027-01-$day')), findsOneWidget);
      }
      expect(find.byKey(const ValueKey('calendar-day-2027-01-08')), findsNothing);
    });

    testWidgets('Work week day chips are at least 48px wide at 360dp with all seven workdays', (tester) async {
      final server = _CalendarServer();
      await _pump(
        tester,
        server: server,
        size: const Size(360, 1200),
        clock: () => DateTime.utc(2027, 1, 5, 8),
        workDays: const [
          WeekdayDto.monday,
          WeekdayDto.tuesday,
          WeekdayDto.wednesday,
          WeekdayDto.thursday,
          WeekdayDto.friday,
          WeekdayDto.saturday,
          WeekdayDto.sunday,
        ],
      );
      await _tapView(tester, 'workweek');
      for (var day = 3; day <= 9; day++) {
        final chip = find.byKey(ValueKey('calendar-day-2027-01-${day.toString().padLeft(2, '0')}'));
        expect(chip, findsOneWidget);
        final size = tester.getSize(chip);
        expect(size.width, greaterThanOrEqualTo(48), reason: 'chip $day width');
        expect(size.height, greaterThanOrEqualTo(48), reason: 'chip $day height');
      }
    });

    testWidgets('empty Month shows the empty line once', (tester) async {
      final server = _CalendarServer();
      await _pump(tester, server: server);
      await _tapView(tester, 'month');
      expect(find.text('Nothing scheduled in these days.'), findsOneWidget);
    });

    testWidgets('Month day cells localize the extra posts count', (tester) async {
      final server = _CalendarServer(
        items: [
          for (var i = 0; i < 4; i++)
            calendarItemJson(
              jobId: 'j$i',
              scheduledAt: '2027-01-05T${(10 + i).toString().padLeft(2, '0')}:00:00Z',
              textHead: 'Post $i',
            ),
        ],
      );
      await _pump(tester, server: server, clock: () => DateTime.utc(2027, 1, 5, 8));
      await _tapView(tester, 'month');
      expect(find.text('+1 more'), findsOneWidget);
    });

    testWidgets('falls back to the device locale week when none is saved', (tester) async {
      final server = _CalendarServer();
      await _pump(
        tester,
        server: server,
        clock: () => DateTime.utc(2027, 1, 5, 8),
        deviceLocale: const Locale('en', 'GB'),
      );
      await _tapView(tester, 'month');
      final month = tester.widget<TableCalendar<CalendarDayItem>>(find.byType(TableCalendar<CalendarDayItem>));
      expect(month.startingDayOfWeek, StartingDayOfWeek.monday);
      await _tapView(tester, 'workweek');
      expect(find.byKey(const ValueKey('calendar-day-2027-01-08')), findsOneWidget);
      expect(find.byKey(const ValueKey('calendar-day-2027-01-09')), findsNothing);
      expect(find.byKey(const ValueKey('calendar-day-2027-01-10')), findsNothing);
    });
  });

  group('preferences', () {
    testWidgets('waits for the preferences before rendering in a zone', (tester) async {
      final server = _CalendarServer();
      final gate = Completer<PreferencesDto>();
      await _pumpStandalone(tester, server: server, prefsGate: gate, settle: false);
      expect(find.byType(CircularProgressIndicator), findsOneWidget);
      expect(server.calendarCalls, 0);
      expect(find.byType(CalendarPostCard), findsNothing);

      gate.complete(fakePreferences('en-US', timezone: 'UTC'));
      await tester.pumpAndSettle();
      expect(find.byType(CircularProgressIndicator), findsNothing);
      expect(server.calendarCalls, 1);
    });

    testWidgets('shows a LoadError when preferences fail and retries', (tester) async {
      final server = _CalendarServer();
      await _pumpStandalone(tester, server: server, prefsError: const ApiError(500, 'internal'));
      expect(find.byKey(const ValueKey('load-error-retry')), findsOneWidget);
      expect(server.calendarCalls, 0);

      final meRepo = ProviderScope.containerOf(
        tester.element(find.byType(CalendarScreen)),
      ).read(meRepositoryProvider) as FakeMeRepository;
      meRepo.loadError = null;
      await tester.tap(find.byKey(const ValueKey('load-error-retry')));
      await tester.pumpAndSettle();
      expect(server.calendarCalls, 1);
      expect(find.byType(CalendarPostCard), findsNothing);
    });

    testWidgets('a failed range load shows LoadError once and retries', (tester) async {
      final server = _CalendarServer()..calendarFailureStatus = 500;
      await _pump(tester, server: server);
      expect(find.byKey(const ValueKey('load-error-retry')), findsOneWidget);
      expect(find.text('Retry'), findsOneWidget);
      expect(find.text('Nothing scheduled in these days.'), findsNothing);
      expect(server.calendarCalls, 1);

      server.calendarFailureStatus = null;
      await tester.tap(find.byKey(const ValueKey('load-error-retry')));
      await tester.pumpAndSettle();
      expect(server.calendarCalls, 2);
      expect(find.byKey(const ValueKey('load-error-retry')), findsNothing);
    });

    testWidgets('campaign filter shows a campaign, no campaign, and all campaigns', (tester) async {
      final server = _CalendarServer(
        items: [
          calendarItemJson(
            jobId: 'j1',
            scheduledAt: '2027-01-05T12:00:00Z',
            textHead: 'Launch post',
            campaignId: 'c1',
            campaignColor: '#112233',
          ),
          calendarItemJson(jobId: 'j2', scheduledAt: '2027-01-05T13:00:00Z', textHead: 'No campaign post'),
          calendarItemJson(jobId: 'j3', scheduledAt: '2027-01-05T14:00:00Z', textHead: 'Other post', campaignId: 'c2'),
        ],
      );
      await _pump(
        tester,
        server: server,
        campaigns: [
          fakeCampaign('c1', name: 'Launch'),
          fakeCampaign('c2', name: 'Other'),
        ],
      );
      expect(_card('j1'), findsOneWidget);
      expect(_card('j2'), findsOneWidget);
      expect(_card('j3'), findsOneWidget);

      Future<void> choose(String label) async {
        await tester.tap(find.byKey(const ValueKey('calendar-campaign')));
        await tester.pumpAndSettle();
        await tester.tap(find.text(label).last);
        await tester.pumpAndSettle();
      }

      await choose('No campaign');
      expect(_card('j1'), findsNothing);
      expect(_card('j2'), findsOneWidget);
      expect(_card('j3'), findsNothing);

      await choose('Launch');
      expect(_card('j1'), findsOneWidget);
      expect(_card('j2'), findsNothing);
      expect(_card('j3'), findsNothing);

      await choose('All campaigns');
      expect(_card('j1'), findsOneWidget);
      expect(_card('j2'), findsOneWidget);
      expect(_card('j3'), findsOneWidget);
    });

    testWidgets('a campaign that leaves the list resets the filter to all campaigns', (tester) async {
      final server = _CalendarServer(
        items: [
          calendarItemJson(jobId: 'j1', scheduledAt: '2027-01-05T12:00:00Z', textHead: 'Launch post', campaignId: 'c1'),
          calendarItemJson(jobId: 'j2', scheduledAt: '2027-01-05T13:00:00Z', textHead: 'No campaign post'),
        ],
      );
      final campaignsRepo = FakeCampaignsRepository([fakeCampaign('c1', name: 'Launch')]);
      final rig = await _pump(tester, server: server, campaignsRepo: campaignsRepo);
      await tester.tap(find.byKey(const ValueKey('calendar-campaign')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Launch').last);
      await tester.pumpAndSettle();
      expect(_card('j1'), findsOneWidget);
      expect(_card('j2'), findsNothing);

      campaignsRepo.items.clear();
      rig.container.invalidate(jobCampaignsProvider);
      await tester.pumpAndSettle();
      expect(tester.widget<DropdownButton<String>>(find.byKey(const ValueKey('calendar-campaign'))).value, '');
      expect(_card('j1'), findsOneWidget);
      expect(_card('j2'), findsOneWidget);
    });
  });

  group('items and details', () {
    testWidgets('ignores unknown calendar kinds', (tester) async {
      final items = [
        CalendarItemDto.fromJson(calendarItemJson(kind: 'occurrence', jobId: 'jo', textHead: 'Occurrence')),
        CalendarItemDto.fromJson(calendarItemJson(kind: 'mystery', jobId: 'jm', textHead: 'Mystery')),
        CalendarItemDto.fromJson(
          calendarItemJson(kind: 'job', jobId: 'j1', scheduledAt: '2027-01-05T12:00:00Z', textHead: 'Real job'),
        ),
      ];
      await _pumpStandalone(tester, server: _CalendarServer(), publishingRepository: _StubPublishingRepository(items));
      expect(_card('j1'), findsOneWidget);
      expect(find.text('Occurrence'), findsNothing);
      expect(find.text('Mystery'), findsNothing);
    });

    testWidgets('unknown kinds from the server are skipped', (tester) async {
      final server = _CalendarServer(
        items: [
          calendarItemJson(kind: 'occurrence', jobId: null, postId: null, etag: null, textHead: ''),
          calendarItemJson(kind: 'mystery', jobId: 'jm', textHead: 'Mystery'),
          calendarItemJson(kind: 'job', jobId: 'j1', scheduledAt: '2027-01-05T12:00:00Z', textHead: 'Real job'),
        ],
      );
      await _pump(tester, server: server);
      expect(_card('j1'), findsOneWidget);
      expect(find.text('Mystery'), findsNothing);
    });

    testWidgets('tapping a post opens details with full content, media, accounts, campaign, Open job, and Move to…', (
      tester,
    ) async {
      final server = _CalendarServer(
        items: [
          calendarItemJson(
            jobId: 'j1',
            postId: 'p1',
            scheduledAt: '2027-01-05T12:00:00Z',
            textHead: 'Head line',
            campaignId: 'c1',
            campaignColor: '#336699',
            accountIds: const ['a1'],
          ),
        ],
        posts: {
          'p1': _postJson(
            text: 'Full body of the post',
            link: 'https://example.com/story',
            campaignId: 'c1',
            media: [
              {'media_id': 'm1', 'position': 0, 'alt_text': 'A photo'},
            ],
          ),
        },
      );
      final gate = Completer<void>();
      server.postGate = gate;
      await _pump(
        tester,
        server: server,
        campaigns: [fakeCampaign('c1', name: 'Launch')],
        media: [fakeMedia('m1', filename: 'pic.png')],
      );
      await tester.tap(_card('j1'));
      await tester.pumpAndSettle();

      // The head shows at once while the whole post loads.
      expect(tester.widget<AutoDirectionText>(find.byKey(const ValueKey('calendar-details-text'))).text, 'Head line');
      expect(find.text('Loading the whole post…'), findsOneWidget);

      gate.complete();
      await tester.pumpAndSettle();
      expect(
        tester.widget<AutoDirectionText>(find.byKey(const ValueKey('calendar-details-text'))).text,
        'Full body of the post',
      );
      expect(find.text('Loading the whole post…'), findsNothing);
      expect(find.text('https://example.com/story'), findsOneWidget);
      expect(find.byKey(const ValueKey('media-thumb-box-m1')), findsOneWidget);
      expect(find.text('Shop'), findsOneWidget);
      expect(find.text('Launch'), findsOneWidget);
      expect(find.byKey(const ValueKey('calendar-open-job')), findsOneWidget);
      expect(find.byKey(const ValueKey('calendar-move-to')), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('calendar-open-job')));
      await tester.pumpAndSettle();
      expect(_path(tester), '/home/publish-jobs/j1');
    });

    testWidgets('details show only safe http links', (tester) async {
      final server = _CalendarServer(
        items: [
          calendarItemJson(jobId: 'j1', postId: 'p1', scheduledAt: '2027-01-05T12:00:00Z', textHead: 'Head line'),
        ],
        posts: {'p1': _postJson(text: 'Link post', link: 'javascript:alert(1)')},
      );
      await _pump(tester, server: server);
      await tester.tap(_card('j1'));
      await tester.pumpAndSettle();
      expect(find.textContaining('javascript'), findsNothing);
    });

    testWidgets('details show the campaign name once campaigns load', (tester) async {
      final server = _CalendarServer(
        items: [
          calendarItemJson(
            jobId: 'j1',
            postId: 'p1',
            scheduledAt: '2027-01-05T12:00:00Z',
            textHead: 'Head line',
            campaignId: 'c1',
          ),
        ],
        posts: {'p1': _postJson(text: 'Campaign post', campaignId: 'c1')},
      );
      final gate = Completer<void>();
      final campaignsRepo = _GatedCampaignsRepository([fakeCampaign('c1', name: 'Launch')])..gate = gate;
      await _pump(tester, server: server, campaignsRepo: campaignsRepo);
      await tester.tap(_card('j1'));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('calendar-open-job')), findsOneWidget);
      expect(find.text('Launch'), findsNothing);

      gate.complete();
      await tester.pumpAndSettle();
      expect(find.text('Launch'), findsOneWidget);
    });

    testWidgets('a published job glyph is muted by color', (tester) async {
      final server = _CalendarServer(
        items: [
          calendarItemJson(
            jobId: 'j1',
            postId: 'p1',
            scheduledAt: '2027-01-05T12:00:00Z',
            textHead: 'Went out',
            status: 'published',
          ),
        ],
      );
      await _pump(tester, server: server);
      final glyph = find.descendant(of: _card('j1'), matching: find.text('●'));
      expect(glyph, findsOneWidget);
      expect(tester.widget<Text>(glyph).style?.color, PostitTokens.light.inkMuted);
    });

    testWidgets('calendar cards announce time, text, and status to screen readers', (tester) async {
      final handle = tester.ensureSemantics();
      final server = _CalendarServer(
        items: [
          calendarItemJson(jobId: 'j1', scheduledAt: '2027-01-05T12:00:00Z', textHead: 'Hello', status: 'scheduled'),
          calendarItemJson(jobId: 'j2', scheduledAt: '2027-01-05T13:00:00Z', textHead: 'Went out', status: 'published'),
        ],
      );
      await _pump(tester, server: server, clock: () => DateTime.utc(2027, 1, 5, 8));
      await tester.pump();
      expect(find.bySemanticsLabel('12:00 PM, Hello, Scheduled'), findsOneWidget);
      expect(find.bySemanticsLabel('1:00 PM, Went out, Published'), findsOneWidget);
      handle.dispose();
    });

    testWidgets('Move to… with a partial outcome shows both moved and held lines', (tester) async {
      final server = _CalendarServer(
        items: [
          calendarItemJson(
            jobId: 'j1',
            postId: 'p1',
            scheduledAt: '2027-01-05T12:00:00Z',
            textHead: 'Move me',
            etag: '"v7-etag"',
          ),
        ],
        posts: {'p1': _postJson(text: 'Move me')},
      );
      server.patch = (o) async => ScriptedAdapter.json(200, {
        'moved': ['d1'],
        'failed': ['d2'],
      });
      await _pump(tester, server: server, clock: () => DateTime.utc(2027, 1, 5, 8));
      await tester.tap(_card('j1'));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('calendar-move-to')));
      await tester.pumpAndSettle();
      await _pickSchedule(tester, '10', '00');
      await tester.tap(find.byKey(const ValueKey('reschedule-submit')));
      await tester.pumpAndSettle();

      expect(find.text('Moved.'), findsOneWidget);
      expect(find.text('1 held by the platform kept their old time.'), findsOneWidget);
    });

    testWidgets('Move to… sends the calendar item etag as If-Match', (tester) async {
      final server = _CalendarServer(
        items: [
          calendarItemJson(
            jobId: 'j1',
            postId: 'p1',
            scheduledAt: '2027-01-05T12:00:00Z',
            textHead: 'Move me',
            etag: '"v7-etag"',
          ),
        ],
        posts: {'p1': _postJson(text: 'Move me')},
      );
      await _pump(tester, server: server, clock: () => DateTime.utc(2027, 1, 5, 8));
      await tester.tap(_card('j1'));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('calendar-move-to')));
      await tester.pumpAndSettle();

      expect(find.text('Change when this goes out'), findsOneWidget);
      await _pickSchedule(tester, '10', '00');
      await tester.tap(find.byKey(const ValueKey('reschedule-submit')));
      await tester.pumpAndSettle();

      final patch = server.requests.singleWhere((r) => r.method == 'PATCH');
      expect(_ifMatch(patch), '"v7-etag"');
      expect(_decode(patch.data), {
        'at': {'local': '2027-01-05T10:00:00', 'zone': 'UTC'},
      });
      expect(find.text('Moved.'), findsOneWidget);
      expect(server.calendarCalls, 2);
    });
  });

  group('drag and drop', () {
    testWidgets('long-press drag sends PATCH with If-Match and holds the pending overlay until refetch', (
      tester,
    ) async {
      final server = _CalendarServer(
        items: [
          calendarItemJson(
            jobId: 'j1',
            postId: 'p1',
            scheduledAt: '2027-01-05T12:00:00Z',
            textHead: 'Drag me',
            etag: '"v1"',
          ),
        ],
      );
      final gate = Completer<void>();
      server.patchGate = gate;
      await _pump(tester, server: server, size: const Size(400, 1400), clock: () => DateTime.utc(2027, 1, 5, 10));
      await _tapView(tester, 'week');
      await _longPressDrag(tester, _card('j1'), find.byKey(const ValueKey('calendar-day-2027-01-07')));
      for (var i = 0; i < 30 && !server.requests.any((r) => r.method == 'PATCH'); i++) {
        await tester.pump(const Duration(milliseconds: 10));
      }

      final patch = server.requests.singleWhere((r) => r.method == 'PATCH');
      expect(patch.uri.path, '/api/v1/publish-jobs/j1');
      expect(_ifMatch(patch), '"v1"');
      expect(_decode(patch.data), {
        'at': {'local': '2027-01-07T12:00:00', 'zone': 'UTC'},
      });
      expect(find.byKey(const ValueKey('calendar-post-pending-j1')), findsOneWidget);
      expect(
        find.descendant(of: find.byKey(const ValueKey('calendar-section-2027-01-07')), matching: _card('j1')),
        findsOneWidget,
      );
      expect(
        find.descendant(of: find.byKey(const ValueKey('calendar-section-2027-01-05')), matching: _card('j1')),
        findsNothing,
      );

      gate.complete();
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('calendar-post-pending-j1')), findsNothing);
      expect(
        find.descendant(of: find.byKey(const ValueKey('calendar-section-2027-01-07')), matching: _card('j1')),
        findsOneWidget,
      );
      expect(
        find.descendant(of: find.byKey(const ValueKey('calendar-section-2027-01-05')), matching: _card('j1')),
        findsNothing,
      );
      // One request for the initial Agenda range, one for the Week range, and one refetch after
      // the move settled.
      expect(server.calendarCalls, 3);
    });

    for (final (label, status, code, message) in [
      (
        '409 not_reschedulable',
        409,
        'not_reschedulable',
        'This post already started or was canceled, so it stayed where it was.',
      ),
      (
        '412 conflict',
        412,
        'version_conflict',
        'This post changed or started going out in the meantime, so it stayed where it was.',
      ),
    ]) {
      testWidgets('drag rolls back immediately on $label', (tester) async {
        final server = _CalendarServer(
          items: [
            calendarItemJson(
              jobId: 'j1',
              postId: 'p1',
              scheduledAt: '2027-01-05T12:00:00Z',
              textHead: 'Drag me',
              etag: '"v1"',
            ),
          ],
        );
        server.patch = (o) async => ScriptedAdapter.json(status, {'code': code, 'status': status});
        await _pump(tester, server: server, size: const Size(400, 1400), clock: () => DateTime.utc(2027, 1, 5, 10));
        await _tapView(tester, 'week');
        await _longPressDrag(tester, _card('j1'), find.byKey(const ValueKey('calendar-day-2027-01-07')));
        await tester.pumpAndSettle();

        expect(find.byKey(const ValueKey('calendar-post-pending-j1')), findsNothing);
        expect(
          find.descendant(of: find.byKey(const ValueKey('calendar-section-2027-01-05')), matching: _card('j1')),
          findsOneWidget,
        );
        expect(
          find.descendant(of: find.byKey(const ValueKey('calendar-section-2027-01-07')), matching: _card('j1')),
          findsNothing,
        );
        expect(find.text(message), findsOneWidget);
      });
    }

    testWidgets('refuses a past drop without calling the API', (tester) async {
      final server = _CalendarServer(
        items: [
          calendarItemJson(
            jobId: 'j1',
            postId: 'p1',
            scheduledAt: '2027-01-05T12:00:00Z',
            textHead: 'Drag me',
            etag: '"v1"',
          ),
        ],
      );
      await _pump(tester, server: server, size: const Size(400, 1400), clock: () => DateTime.utc(2027, 1, 5, 10));
      await _tapView(tester, 'week');
      await _longPressDrag(tester, _card('j1'), find.byKey(const ValueKey('calendar-day-2027-01-04')));
      await tester.pumpAndSettle();

      expect(server.requests.where((r) => r.method == 'PATCH'), isEmpty);
      expect(find.text('That time has already passed, so this post stayed where it was.'), findsOneWidget);
      expect(
        find.descendant(of: find.byKey(const ValueKey('calendar-section-2027-01-05')), matching: _card('j1')),
        findsOneWidget,
      );
    });

    testWidgets('a 422 DST ambiguity opens RescheduleSheet pre-filled with the target and violations', (tester) async {
      final server = _CalendarServer(
        items: [
          calendarItemJson(
            jobId: 'j1',
            postId: 'p1',
            scheduledAt: '2027-01-05T12:00:00Z',
            textHead: 'Drag me',
            etag: '"v1"',
          ),
        ],
      );
      server.patch = (o) async => ScriptedAdapter.json(422, {
        'code': 'validation_failed',
        'status': 422,
        'violations': [
          {
            'code': 'schedule_time_ambiguous',
            'path': 'at',
            'params': {
              'local': '2027-01-07T12:00:00',
              'zone': 'UTC',
              'earliest_offset': '+02:00',
              'latest_offset': '+03:00',
            },
          },
        ],
      });
      await _pump(tester, server: server, size: const Size(400, 1400), clock: () => DateTime.utc(2027, 1, 5, 10));
      await _tapView(tester, 'week');
      await _longPressDrag(tester, _card('j1'), find.byKey(const ValueKey('calendar-day-2027-01-07')));
      await tester.pumpAndSettle();

      expect(find.text('Change when this goes out'), findsOneWidget);
      expect(find.byKey(const ValueKey('reschedule-ambiguous-0-+02:00')), findsOneWidget);
      expect(find.byKey(const ValueKey('reschedule-ambiguous-0-+03:00')), findsOneWidget);
      expect(find.text('Jan 7, 2027'), findsOneWidget);
      expect(find.text('12:00'), findsOneWidget);
      expect(_card('j1'), findsOneWidget);
    });

    testWidgets('a drop into a DST gap is sent and opens RescheduleSheet on schedule_time_nonexistent', (tester) async {
      final server = _CalendarServer(
        items: [
          calendarItemJson(
            jobId: 'j1',
            postId: 'p1',
            scheduledAt: '2027-03-13T07:30:00Z',
            textHead: 'Gap drag',
            etag: '"v1"',
          ),
        ],
      );
      server.patch = (o) async => ScriptedAdapter.json(422, {
        'code': 'validation_failed',
        'status': 422,
        'violations': [
          {
            'code': 'schedule_time_nonexistent',
            'path': 'at',
            'params': {'local': '2027-03-14T02:30:00', 'zone': 'America/New_York'},
          },
        ],
      });
      await _pump(
        tester,
        server: server,
        timezone: 'America/New_York',
        size: const Size(400, 1200),
        clock: () => DateTime.utc(2027, 3, 13, 12),
      );
      await _tapView(tester, 'month');
      await _longPressDrag(tester, _card('j1'), find.byKey(const ValueKey('calendar-grid-day-2027-03-14')));
      await tester.pumpAndSettle();

      final patch = server.requests.singleWhere((r) => r.method == 'PATCH');
      expect(_decode(patch.data), {
        'at': {'local': '2027-03-14T02:30:00', 'zone': 'America/New_York'},
      });
      expect(find.text('Change when this goes out'), findsOneWidget);
      expect(find.textContaining("doesn't exist"), findsOneWidget);
      expect(find.text('Mar 14, 2027'), findsOneWidget);
      expect(find.text('02:30'), findsOneWidget);
    });

    testWidgets('dropping a post on its own day sends nothing', (tester) async {
      final server = _CalendarServer(
        items: [calendarItemJson(jobId: 'j1', postId: 'p1', scheduledAt: '2027-01-05T12:00:00Z', textHead: 'Stays')],
      );
      await _pump(tester, server: server);
      await _tapView(tester, 'month');
      await _longPressDrag(tester, _card('j1'), find.byKey(const ValueKey('calendar-grid-day-2027-01-05')));
      await tester.pumpAndSettle();
      expect(server.requests.where((r) => r.method == 'PATCH'), isEmpty);
      expect(find.byKey(const ValueKey('calendar-lines')), findsNothing);
    });

    testWidgets('a Work week chip shows a foreground highlight while a card is dragged over it', (tester) async {
      final server = _CalendarServer(
        items: [
          calendarItemJson(
            jobId: 'j1',
            postId: 'p1',
            scheduledAt: '2027-01-05T12:00:00Z',
            textHead: 'Drag me',
            etag: '"v1"',
          ),
        ],
      );
      await _pump(tester, server: server, size: const Size(400, 1400), clock: () => DateTime.utc(2027, 1, 5, 10));
      await _tapView(tester, 'workweek');
      final target = find.byKey(const ValueKey('calendar-day-2027-01-07'));
      final gesture = await tester.startGesture(tester.getCenter(_card('j1')));
      await tester.pump(const Duration(milliseconds: 650));
      await gesture.moveTo(tester.getCenter(target));
      await tester.pump();
      expect(find.byKey(const ValueKey('calendar-drop-highlight')), findsOneWidget);
      await gesture.cancel();
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('calendar-drop-highlight')), findsNothing);
    });

    testWidgets('a Month day cell shows a foreground highlight while a card is dragged over it', (tester) async {
      final server = _CalendarServer(
        items: [
          calendarItemJson(
            jobId: 'j1',
            postId: 'p1',
            scheduledAt: '2027-01-05T12:00:00Z',
            textHead: 'Drag me',
            etag: '"v1"',
          ),
        ],
      );
      await _pump(tester, server: server, size: const Size(400, 1400), clock: () => DateTime.utc(2027, 1, 5, 10));
      await _tapView(tester, 'month');
      final target = find.byKey(const ValueKey('calendar-grid-day-2027-01-07'));
      final gesture = await tester.startGesture(tester.getCenter(_card('j1')));
      await tester.pump(const Duration(milliseconds: 650));
      await gesture.moveTo(tester.getCenter(target));
      await tester.pump();
      expect(find.byKey(const ValueKey('calendar-drop-highlight')), findsOneWidget);
      await gesture.cancel();
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('calendar-drop-highlight')), findsNothing);
    });

    testWidgets('a drag reaches the pinned grid while the list is scrolled', (tester) async {
      final items = [
        for (var i = 0; i < 12; i++)
          calendarItemJson(
            jobId: 'j$i',
            postId: 'p1',
            scheduledAt: '2027-01-05T${(12 + i % 8).toString().padLeft(2, '0')}:00:00Z',
            textHead: 'Post $i',
            etag: '"v$i"',
          ),
      ];
      final server = _CalendarServer(items: items);
      await _pump(tester, server: server, size: const Size(400, 520), clock: () => DateTime.utc(2027, 1, 5, 8));
      await _tapView(tester, 'month');
      final gridCell = find.byKey(const ValueKey('calendar-grid-day-2027-01-07'));
      final gridTop = tester.getTopLeft(gridCell).dy;

      final list = find.byKey(const ValueKey('calendar-selected-list'));
      await tester.drag(list, const Offset(0, -300));
      await tester.pumpAndSettle();
      expect(tester.getTopLeft(gridCell).dy, gridTop, reason: 'the month grid stays pinned');

      final visible = find.byType(CalendarPostCard).hitTestable().first;
      final visibleCard = tester.widget<CalendarPostCard>(visible);
      await _longPressDrag(tester, visible, gridCell);
      await tester.pumpAndSettle();

      final patch = server.requests.singleWhere((r) => r.method == 'PATCH');
      expect(patch.uri.path, '/api/v1/publish-jobs/${visibleCard.entry.item.jobId}');
      expect(_decode(patch.data), {
        'at': {
          'local': '2027-01-07T${(visibleCard.entry.item.scheduledAt.hour).toString().padLeft(2, '0')}:00:00',
          'zone': 'UTC',
        },
      });
    });
  });

  group('slot compose', () {
    testWidgets(
      'an empty future slot opens /compose/new?at= and the publish sheet is pre-filled after the first save',
      (tester) async {
        final server = _CalendarServer();
        await _pump(tester, server: server, clock: () => DateTime.utc(2027, 1, 5, 8));
        await _tapView(tester, 'month');
        await tester.tap(find.byKey(const ValueKey('calendar-slot-2027-01-05')));
        await tester.pumpAndSettle();
        expect(_path(tester), '/compose/new?at=2027-01-05T09:00');

        await tester.enterText(find.byKey(const ValueKey('composer-text')), 'Slot post');
        await tester.pump();
        await _addTarget(tester, 'a1');
        await tester.ensureVisible(find.byKey(const ValueKey('composer-publish')));
        await tester.tap(find.byKey(const ValueKey('composer-publish')));
        await tester.pumpAndSettle();

        // The first save moved the route to /compose/p9 and the slot survived.
        expect(_path(tester), '/compose/p9');
        expect(find.byKey(const ValueKey('publish-when')), findsOneWidget);
        expect(tester.widget<SegmentedButton<bool>>(find.byKey(const ValueKey('publish-when'))).selected, {true});
        expect(find.text('Jan 5, 2027'), findsOneWidget);
        expect(find.text('09:00'), findsOneWidget);
      },
    );

    testWidgets('a past slot day offers no New post button and a past slot time opens the sheet as now', (
      tester,
    ) async {
      final server = _CalendarServer();
      await _pump(tester, server: server, clock: () => DateTime.utc(2027, 1, 5, 10));
      await _tapView(tester, 'month');
      await tester.tap(find.byKey(const ValueKey('calendar-grid-day-2027-01-04')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('calendar-slot-2027-01-04')), findsNothing);
      await tester.tap(find.byKey(const ValueKey('calendar-grid-day-2027-01-05')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('calendar-slot-2027-01-05')), findsOneWidget);

      _go(tester, '/compose/new?at=2027-01-04T09:00');
      await tester.pumpAndSettle();
      await tester.enterText(find.byKey(const ValueKey('composer-text')), 'Past slot');
      await tester.pump();
      await _addTarget(tester, 'a1');
      await tester.ensureVisible(find.byKey(const ValueKey('composer-publish')));
      await tester.tap(find.byKey(const ValueKey('composer-publish')));
      await tester.pumpAndSettle();
      expect(tester.widget<SegmentedButton<bool>>(find.byKey(const ValueKey('publish-when'))).selected, {false});
      expect(find.byKey(const ValueKey('schedule-date')), findsNothing);
    });

    testWidgets('an invalid slot time in the route is ignored', (tester) async {
      final server = _CalendarServer();
      await _pump(tester, server: server, clock: () => DateTime.utc(2027, 1, 5, 8));
      _go(tester, '/compose/new?at=2027-01-05T9:00');
      await tester.pumpAndSettle();
      await tester.enterText(find.byKey(const ValueKey('composer-text')), 'Bad slot');
      await tester.pump();
      await _addTarget(tester, 'a1');
      await tester.ensureVisible(find.byKey(const ValueKey('composer-publish')));
      await tester.tap(find.byKey(const ValueKey('composer-publish')));
      await tester.pumpAndSettle();
      expect(tester.widget<SegmentedButton<bool>>(find.byKey(const ValueKey('publish-when'))).selected, {false});
    });

    testWidgets('a slot time on a new post does not carry over after moving to another post', (tester) async {
      final server = _CalendarServer(posts: {'p1': _postJson(text: 'Saved post')});
      await _pump(tester, server: server, clock: () => DateTime.utc(2027, 1, 5, 8));
      _go(tester, '/compose/new?at=2027-01-05T09:00');
      await tester.pumpAndSettle();
      _go(tester, '/compose/p1');
      await tester.pumpAndSettle();
      await tester.enterText(find.byKey(const ValueKey('composer-text')), 'Other post');
      await tester.pump();
      await tester.ensureVisible(find.byKey(const ValueKey('composer-publish')));
      await tester.tap(find.byKey(const ValueKey('composer-publish')));
      await tester.pumpAndSettle();
      expect(tester.widget<SegmentedButton<bool>>(find.byKey(const ValueKey('publish-when'))).selected, {false});
      expect(find.byKey(const ValueKey('schedule-date')), findsNothing);
    });

    testWidgets('a slot tapped with unsaved work on another post asks first', (tester) async {
      final server = _CalendarServer(posts: {'p1': _postJson(text: 'Saved post')});
      await _pump(tester, server: server, clock: () => DateTime.utc(2027, 1, 5, 8));
      _go(tester, '/compose/p1');
      await tester.pumpAndSettle();
      await tester.enterText(find.byKey(const ValueKey('composer-text')), 'Dirty edit');
      await tester.pump();
      _go(tester, '/calendar');
      await tester.pumpAndSettle();
      await _tapView(tester, 'month');
      await tester.tap(find.byKey(const ValueKey('calendar-slot-2027-01-05')));
      await tester.pumpAndSettle();
      expect(find.text('Discard unsaved changes?'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('dialog-cancel')));
      await tester.pumpAndSettle();
      expect(_path(tester), '/calendar');

      await tester.tap(find.byKey(const ValueKey('calendar-slot-2027-01-05')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('dialog-confirm')));
      await tester.pumpAndSettle();
      expect(_path(tester), '/compose/new?at=2027-01-05T09:00');
    });

    testWidgets('a slot tapped with an unsaved new post keeps its text and takes the new time', (tester) async {
      final server = _CalendarServer();
      await _pump(tester, server: server, clock: () => DateTime.utc(2027, 1, 5, 8));
      await _tapView(tester, 'month');
      await tester.tap(find.byKey(const ValueKey('calendar-slot-2027-01-05')));
      await tester.pumpAndSettle();
      expect(_path(tester), '/compose/new?at=2027-01-05T09:00');
      await tester.enterText(find.byKey(const ValueKey('composer-text')), 'Keep my text');
      await tester.pump();

      _go(tester, '/calendar');
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('calendar-grid-day-2027-01-06')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('calendar-slot-2027-01-06')));
      await tester.pumpAndSettle();
      expect(find.text('Discard unsaved changes?'), findsNothing);
      expect(_path(tester), '/compose/new?at=2027-01-06T09:00');
      expect(tester.widget<TextField>(find.byKey(const ValueKey('composer-text'))).controller!.text, 'Keep my text');
      await _addTarget(tester, 'a1');
      await tester.ensureVisible(find.byKey(const ValueKey('composer-publish')));
      await tester.tap(find.byKey(const ValueKey('composer-publish')));
      await tester.pumpAndSettle();
      expect(find.text('Jan 6, 2027'), findsOneWidget);
      expect(find.text('09:00'), findsOneWidget);
    });
  });

  group('refresh and direction', () {
    testWidgets('pull-to-refresh reloads the active range', (tester) async {
      final server = _CalendarServer();
      await _pump(tester, server: server);
      expect(server.calendarCalls, 1);
      var done = false;
      unawaited(tester.widget<RefreshIndicator>(find.byType(RefreshIndicator)).onRefresh().then((_) => done = true));
      for (var i = 0; i < 20 && !done; i++) {
        await tester.pump(const Duration(milliseconds: 10));
      }
      expect(done, isTrue);
      expect(server.calendarCalls, 2);
    });

    testWidgets('refreshes every 60 seconds while foregrounded, pauses in background, and cancels on dispose', (
      tester,
    ) async {
      final server = _CalendarServer();
      final rig = await _pumpStandalone(tester, server: server);
      expect(rig.scheduler.calls, hasLength(1));
      expect(rig.scheduler.calls.single.duration, const Duration(seconds: 60));
      expect(server.calendarCalls, 1);

      rig.scheduler.calls.single.callback();
      await tester.pumpAndSettle();
      expect(server.calendarCalls, 2);

      for (final state in [AppLifecycleState.inactive, AppLifecycleState.hidden, AppLifecycleState.paused]) {
        tester.binding.handleAppLifecycleStateChanged(state);
      }
      await tester.pump();
      expect(rig.scheduler.cancels, greaterThanOrEqualTo(1));

      for (final state in [AppLifecycleState.hidden, AppLifecycleState.inactive, AppLifecycleState.resumed]) {
        tester.binding.handleAppLifecycleStateChanged(state);
      }
      await tester.pump();
      expect(rig.scheduler.calls.length, greaterThanOrEqualTo(3));

      final cancels = rig.scheduler.cancels;
      await tester.pumpWidget(const SizedBox.shrink());
      expect(rig.scheduler.cancels, greaterThan(cancels));
    });

    testWidgets('an empty Month keeps its grid while a refresh loads', (tester) async {
      final server = _CalendarServer();
      final rig = await _pumpStandalone(tester, server: server);
      await _tapView(tester, 'month');
      server.calendarGate = Completer<void>();
      rig.scheduler.calls.last.callback();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      expect(find.byKey(const ValueKey('calendar-month-grid')), findsOneWidget);
      expect(find.byType(CircularProgressIndicator), findsNothing);
      server.calendarGate!.complete();
      await tester.pumpAndSettle();
    });

    for (final view in ['agenda', 'month', 'week', 'workweek']) {
      testWidgets('$view fits a short landscape phone and the header scrolls', (tester) async {
        final server = _CalendarServer(
          items: [
            calendarItemJson(jobId: 'j1', postId: 'p1', scheduledAt: '2027-01-05T12:00:00Z', textHead: 'Shown'),
            calendarItemJson(jobId: 'j2', postId: 'p1', scheduledAt: '2027-01-09T12:00:00Z', textHead: 'Hidden'),
          ],
        );
        await _pumpStandalone(tester, server: server, size: const Size(740, 300));
        await tester.ensureVisible(_view(view));
        await _tapView(tester, view);
        expect(tester.takeException(), isNull);
      });
    }

    testWidgets('Month day cells fit at twice the text size', (tester) async {
      tester.platformDispatcher.textScaleFactorTestValue = 2;
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      final server = _CalendarServer(
        items: [
          for (var i = 0; i < 5; i++)
            calendarItemJson(jobId: 'j$i', postId: 'p1', scheduledAt: '2027-01-05T1$i:00:00Z', textHead: 'Post $i'),
        ],
      );
      await _pumpStandalone(tester, server: server);
      await _tapView(tester, 'month');
      expect(tester.takeException(), isNull);
    });

    for (final direction in [TextDirection.ltr, TextDirection.rtl]) {
      testWidgets('renders and mirrors in ${direction.name}', (tester) async {
        final server = _CalendarServer(
          items: [
            calendarItemJson(
              jobId: 'j1',
              postId: 'p1',
              scheduledAt: '2027-01-05T12:00:00Z',
              textHead: 'Post in direction',
              campaignId: 'c1',
              campaignColor: '#336699',
            ),
          ],
          posts: {'p1': _postJson(text: 'Post in direction', campaignId: 'c1')},
        );
        await _pumpStandalone(
          tester,
          server: server,
          direction: direction,
          clock: () => DateTime.utc(2027, 1, 5, 8),
          campaigns: [fakeCampaign('c1', name: 'Launch')],
          size: const Size(400, 1000),
        );
        expect(find.text('Agenda'), findsOneWidget);
        expect(_card('j1'), findsOneWidget);

        final today = tester.getCenter(find.byKey(const ValueKey('calendar-today')));
        final campaign = tester.getCenter(find.byKey(const ValueKey('calendar-campaign')));
        if (direction == TextDirection.ltr) {
          expect(today.dx, lessThan(campaign.dx));
        } else {
          expect(today.dx, greaterThan(campaign.dx));
        }
        final prev = tester.getCenter(find.byKey(const ValueKey('calendar-prev')));
        final next = tester.getCenter(find.byKey(const ValueKey('calendar-next')));
        if (direction == TextDirection.ltr) {
          expect(prev.dx, lessThan(next.dx));
        } else {
          expect(prev.dx, greaterThan(next.dx));
        }

        await tester.tap(_card('j1'));
        await tester.pumpAndSettle();
        expect(find.byKey(const ValueKey('calendar-open-job')), findsOneWidget);
        expect(find.byKey(const ValueKey('calendar-move-to')), findsOneWidget);
      });
    }
  });
}
