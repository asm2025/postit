import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:postit/api/exports.dart';
import 'package:postit/l10n/gen/app_localizations.dart';
import 'package:postit/state/platforms.dart';
import 'package:postit/state/providers.dart';
import 'package:postit/state/publishing.dart';
import 'package:postit/state/user_preferences.dart';
import 'package:postit/state/workspace.dart';
import 'package:postit/ui/theme/app_theme.dart';
import 'package:postit/ui/widgets/reschedule_sheet.dart';
import 'package:postit/ui/widgets/schedule_input.dart';

import '../../helpers/fake_publishing.dart';
import '../../helpers/fake_workspaces.dart';
import '../../helpers/scripted_adapter.dart';

Object? _decode(Object? data) => data is String ? jsonDecode(data) : data;

String? _ifMatch(RequestOptions o) => (o.headers['If-Match'] ?? o.headers['if-match'])?.toString();

Map<String, Object?> _ambiguousViolationJson() => {
  'code': 'schedule_time_ambiguous',
  'path': 'at',
  'params': {'local': '2026-11-01T01:30:00', 'earliest_offset': '-04:00', 'latest_offset': '-05:00'},
};

class _Server {
  _Server({this.job});

  Map<String, Object?>? job;
  int jobVersion = 1;
  String get etag => '"v$jobVersion-j1h"';
  Future<ResponseBody> Function(RequestOptions request)? patch;
  final requests = <RequestOptions>[];
  int jobGets = 0;

  Future<ResponseBody> handle(RequestOptions o) async {
    requests.add(o);
    if (o.method == 'GET' && o.uri.path == '/api/v1/publish-jobs/j1') {
      jobGets++;
      final body = job;
      if (body == null) return ScriptedAdapter.json(404, {'code': 'not_found', 'status': 404});
      return ScriptedAdapter.json(
        200,
        {...body, 'version': jobVersion},
        headers: {
          'etag': [etag],
        },
      );
    }
    if (o.method == 'PATCH' && o.uri.path == '/api/v1/publish-jobs/j1') {
      final handler = patch;
      if (handler != null) return handler(o);
      return ScriptedAdapter.json(200, {
        'moved': ['d1'],
        'failed': <String>[],
      });
    }
    return ScriptedAdapter.json(404, {'code': 'not_found', 'status': 404});
  }
}

Future<List<RescheduleOutcomeDto>> _openSheet(
  WidgetTester tester, {
  required _Server server,
  String? initialEtag,
  DateTime? initialScheduledAt,
  ScheduleValue? initialAt,
  List<Violation> initialViolations = const [],
  String zone = 'America/New_York',
}) async {
  final adapter = ScriptedAdapter(server.handle);
  final dio = Dio(BaseOptions(baseUrl: 'https://api.test'))..httpClientAdapter = adapter;
  final moved = <RescheduleOutcomeDto>[];
  await tester.pumpWidget(
    ProviderScope(
      retry: (retryCount, error) => null,
      overrides: [
        apiDioProvider.overrideWithValue(dio),
        zoneProvider.overrideWithValue(zone),
        clockProvider.overrideWithValue(() => DateTime.utc(2026, 10, 1)),
        publishSchedulerProvider.overrideWithValue((duration, callback) => () {}),
        workspacesProvider.overrideWith((ref) async => [ownWorkspace()]),
        jobAccountsProvider.overrideWith((ref) async => const <AccountDto>[]),
        platformsProvider.overrideWith((ref) async => const <AgentDescriptor>[]),
      ],
      child: MaterialApp(
        locale: const Locale('en'),
        supportedLocales: AppLocalizations.supportedLocales,
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        theme: buildTheme(Brightness.light),
        home: Scaffold(
          body: Builder(
            builder: (context) => Center(
              child: FilledButton(
                key: const ValueKey('open-reschedule'),
                onPressed: () => showRescheduleSheet(
                  context,
                  jobId: 'j1',
                  initialEtag: initialEtag,
                  initialScheduledAt: initialScheduledAt,
                  initialAt: initialAt,
                  initialViolations: initialViolations,
                  onMoved: moved.add,
                ),
                child: const Text('Open'),
              ),
            ),
          ),
        ),
      ),
    ),
  );
  await tester.tap(find.byKey(const ValueKey('open-reschedule')));
  await tester.pumpAndSettle();
  return moved;
}

void main() {
  testWidgets('opens with the initial etag, time, and violations and sends the initial etag without a job', (
    tester,
  ) async {
    final server = _Server();
    final violations = [Violation.fromJson(_ambiguousViolationJson())];
    final moved = await _openSheet(
      tester,
      server: server,
      initialEtag: '"v1-open"',
      initialScheduledAt: DateTime.utc(2026, 11, 1, 5, 30),
      initialAt: const ScheduleLocal(local: '2026-11-01T01:30:00', zone: 'America/New_York'),
      initialViolations: violations,
    );
    expect(find.textContaining('Nov 1, 2026 01:30'), findsOneWidget);
    expect(find.text('Which one did you mean?'), findsOneWidget);
    expect(find.byKey(const ValueKey('reschedule-ambiguous-0--04:00')), findsOneWidget);
    expect(find.byKey(const ValueKey('reschedule-ambiguous-0--05:00')), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('reschedule-submit')));
    await tester.pumpAndSettle();
    final patch = server.requests.singleWhere((r) => r.method == 'PATCH');
    expect(_ifMatch(patch), '"v1-open"');
    expect(_decode(patch.data), {
      'at': {'local': '2026-11-01T01:30:00', 'zone': 'America/New_York'},
    });
    expect(moved, hasLength(1));
    expect(find.text('Change when this goes out'), findsNothing);
  });

  testWidgets('tapping a DST offset sends the resolved instant with the initial etag', (tester) async {
    final server = _Server();
    final violations = [Violation.fromJson(_ambiguousViolationJson())];
    final moved = await _openSheet(
      tester,
      server: server,
      initialEtag: '"v1-open"',
      initialScheduledAt: DateTime.utc(2026, 11, 1, 5, 30),
      initialAt: const ScheduleLocal(local: '2026-11-01T01:30:00', zone: 'America/New_York'),
      initialViolations: violations,
    );
    await tester.tap(find.byKey(const ValueKey('reschedule-ambiguous-0--05:00')));
    await tester.pumpAndSettle();
    final patch = server.requests.singleWhere((r) => r.method == 'PATCH');
    expect(_ifMatch(patch), '"v1-open"');
    expect(_decode(patch.data), {'at': '2026-11-01T06:30:00.000Z'});
    expect(moved, hasLength(1));
    expect(find.text('Change when this goes out'), findsNothing);
  });

  testWidgets('a 412 refreshes the etag from the job provider and retries with it', (tester) async {
    final server = _Server(
      job: jobJson(
        status: 'scheduled',
        deliveries: [deliveryJson(id: 'd1')],
      ),
    );
    server.patch = (o) async => _ifMatch(o) == server.etag
        ? ScriptedAdapter.json(200, {
            'moved': ['d1'],
            'failed': <String>[],
          })
        : ScriptedAdapter.json(412, {'code': 'version_conflict', 'status': 412});
    final opened = server.etag;
    final moved = await _openSheet(
      tester,
      server: server,
      initialEtag: opened,
      initialScheduledAt: DateTime.utc(2026, 12, 20, 10),
      initialAt: const ScheduleLocal(local: '2026-12-21T10:00:00', zone: 'UTC'),
      zone: 'UTC',
    );
    expect(server.jobGets, 1);
    server.jobVersion = 2;

    await tester.tap(find.byKey(const ValueKey('reschedule-submit')));
    await tester.pumpAndSettle();
    Iterable<String?> sent() => server.requests.where((r) => r.method == 'PATCH').map(_ifMatch);
    expect(sent(), [opened]);
    expect(server.jobGets, 2);
    expect(find.byKey(const ValueKey('reschedule-error')), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('reschedule-submit')));
    await tester.pumpAndSettle();
    expect(sent(), [opened, server.etag]);
    expect(moved, hasLength(1));
    expect(find.text('Change when this goes out'), findsNothing);
  });
}
