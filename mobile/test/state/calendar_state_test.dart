import 'dart:async';
import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:postit/api/exports.dart';
import 'package:postit/data/http/api_error.dart';
import 'package:postit/data/repositories/publishing_repository.dart';
import 'package:postit/state/calendar.dart';
import 'package:postit/state/providers.dart';
import 'package:postit/state/publishing.dart';
import 'package:postit/state/workspace.dart';
import 'package:postit/ui/calendar/calendar_math.dart';
import 'package:postit/ui/widgets/schedule_input.dart';

import '../helpers/fake_publishing.dart';
import '../helpers/fake_workspaces.dart';
import '../helpers/scripted_adapter.dart';

Object? _decode(Object? data) => data is String ? jsonDecode(data) : data;

CalendarItemDto _item({String jobId = 'j1', String scheduledAt = '2026-12-20T10:00:00Z', String etag = '"v1"'}) =>
    CalendarItemDto.fromJson(calendarItemJson(jobId: jobId, scheduledAt: scheduledAt, etag: etag));

Map<String, Object?> _postJson({String id = 'p1', String text = 'Saved'}) => {
  'id': id,
  'kind': 'post',
  'text': text,
  'tags': <String>[],
  'media': <Object?>[],
  'targets': ['a1'],
  'overrides': <Object?>[],
  'disclose_ai_generated': false,
  'has_live_history': false,
  'status': 'draft',
  'version': 1,
  'created_at': '2026-12-01T10:00:00Z',
  'updated_at': '2026-12-01T11:00:00Z',
  'last_published': <Object?>[],
};

class _CalendarServer {
  _CalendarServer({List<Map<String, Object?>> items = const []}) : items = List.of(items);

  List<Map<String, Object?>> items;
  int calendarCalls = 0;
  int jobsCalls = 0;
  int patchCalls = 0;
  Completer<void>? holdCalendar;
  Future<ResponseBody> Function(RequestOptions request)? patch;
  final requests = <RequestOptions>[];

  Future<ResponseBody> handle(RequestOptions o) async {
    requests.add(o);
    if (o.method == 'GET' && o.uri.path == '/api/v1/calendar') {
      calendarCalls++;
      final hold = holdCalendar;
      if (hold != null) await hold.future;
      final from = DateTime.parse(o.uri.queryParameters['from']!);
      final to = DateTime.parse(o.uri.queryParameters['to']!);
      return ScriptedAdapter.json(200, {
        'items': [
          for (final item in items)
            if (_inRange(item['scheduled_at'], from, to)) item,
        ],
      });
    }
    if (o.method == 'GET' && o.uri.path == '/api/v1/publish-jobs') {
      jobsCalls++;
      return ScriptedAdapter.json(200, {'data': <Object?>[], 'page': 1, 'page_size': 20, 'total': 0});
    }
    if (o.method == 'PATCH' && o.uri.path.startsWith('/api/v1/publish-jobs/')) {
      patchCalls++;
      final handler = patch;
      if (handler != null) return handler(o);
      return ScriptedAdapter.json(200, {
        'moved': ['d1'],
        'failed': <String>[],
      });
    }
    if (o.method == 'GET' && o.uri.path == '/api/v1/posts/p1') {
      return ScriptedAdapter.json(
        200,
        _postJson(),
        headers: {
          'etag': ['"v1-h"'],
        },
      );
    }
    return ScriptedAdapter.json(404, {'code': 'not_found', 'status': 404});
  }
}

bool _inRange(Object? raw, DateTime from, DateTime to) {
  if (raw is! String) return false;
  final at = DateTime.tryParse(raw)?.toUtc();
  if (at == null) return false;
  return !at.isBefore(from.toUtc()) && at.isBefore(to.toUtc());
}

class _Rig {
  _Rig(this.server, this.adapter, this.container);
  final _CalendarServer server;
  final ScriptedAdapter adapter;
  final ProviderContainer container;
}

_Rig _rig(_CalendarServer server, {List<WorkspaceDto> workspaces = const []}) {
  final adapter = ScriptedAdapter(server.handle);
  final dio = Dio(BaseOptions(baseUrl: 'https://api.test'))..httpClientAdapter = adapter;
  final container = ProviderContainer(
    retry: (retryCount, error) => null,
    overrides: [
      apiDioProvider.overrideWithValue(dio),
      workspacesProvider.overrideWith((ref) async => workspaces.isEmpty ? [ownWorkspace()] : workspaces),
    ],
  );
  addTearDown(container.dispose);
  return _Rig(server, adapter, container);
}

Future<void> _waitFor(bool Function() condition) async {
  for (var i = 0; i < 500; i++) {
    if (condition()) return;
    await Future<void>.delayed(const Duration(milliseconds: 1));
  }
  expect(condition(), isTrue);
}

Future<List<CalendarItemDto>> _loadRange(ProviderContainer container, CalendarRangeKey key) async {
  final sub = container.listen(calendarRangeProvider(key), (_, _) {});
  addTearDown(sub.close);
  return container.read(calendarRangeProvider(key).future);
}

Map<String, Object?> _ambiguousViolation({String code = 'schedule_time_ambiguous'}) => {
  'code': code,
  'path': 'at',
  'params': {'local': '2026-11-01T01:30:00', 'earliest_offset': '-04:00', 'latest_offset': '-05:00'},
};

void main() {
  group('getCalendar', () {
    test('skips unknown kinds before decoding and sorts the job items by time then id', () async {
      final adapter = ScriptedAdapter((o) async {
        expect(o.method, 'GET');
        expect(o.uri.path, '/api/v1/calendar');
        expect(o.uri.queryParameters, {'from': '2026-12-20T05:00:00.000Z', 'to': '2027-01-19T05:00:00.000Z'});
        return ScriptedAdapter.json(200, {
          'items': [
            calendarItemJson(kind: 'occurrence', jobId: null, postId: null, etag: null),
            calendarItemJson(jobId: 'j2', scheduledAt: '2026-12-20T10:00:00Z'),
            calendarItemJson(jobId: 'j1', scheduledAt: '2026-12-20T10:00:00Z'),
            calendarItemJson(jobId: 'j0', scheduledAt: '2026-12-19T09:00:00Z'),
          ],
        });
      });
      final dio = Dio(BaseOptions(baseUrl: 'https://api.test'))..httpClientAdapter = adapter;
      final items = await PublishingRepository(dio)
          .getCalendar(from: DateTime.utc(2026, 12, 20, 5), to: DateTime.utc(2027, 1, 19, 5));
      expect(items.map((item) => item.jobId), ['j0', 'j1', 'j2']);
    });

    test('throws when the response has no items list', () async {
      final adapter = ScriptedAdapter((o) async => ScriptedAdapter.json(200, <String, Object?>{}));
      final dio = Dio(BaseOptions(baseUrl: 'https://api.test'))..httpClientAdapter = adapter;
      await expectLater(
        PublishingRepository(dio).getCalendar(from: DateTime.utc(2026, 12, 19), to: DateTime.utc(2026, 12, 24)),
        throwsA(isA<FormatException>()),
      );
    });

    test('throws when items is not a list', () async {
      final adapter = ScriptedAdapter(
        (o) async => ScriptedAdapter.json(200, {
          'items': <String, Object?>{'kind': 'job'},
        }),
      );
      final dio = Dio(BaseOptions(baseUrl: 'https://api.test'))..httpClientAdapter = adapter;
      await expectLater(
        PublishingRepository(dio).getCalendar(from: DateTime.utc(2026, 12, 19), to: DateTime.utc(2026, 12, 24)),
        throwsA(isA<FormatException>()),
      );
    });

    test('skips non-Map entries beside job items', () async {
      final adapter = ScriptedAdapter(
        (o) async => ScriptedAdapter.json(200, {
          'items': ['not a map', 42, calendarItemJson(jobId: 'j1')],
        }),
      );
      final dio = Dio(BaseOptions(baseUrl: 'https://api.test'))..httpClientAdapter = adapter;
      final items = await PublishingRepository(dio)
          .getCalendar(from: DateTime.utc(2026, 12, 19), to: DateTime.utc(2026, 12, 24));
      expect(items.map((item) => item.jobId), ['j1']);
    });

    test('lets a malformed job item throw', () async {
      final adapter = ScriptedAdapter(
        (o) async => ScriptedAdapter.json(200, {
          'items': [
            {...calendarItemJson(), 'text_head': null},
          ],
        }),
      );
      final dio = Dio(BaseOptions(baseUrl: 'https://api.test'))..httpClientAdapter = adapter;
      await expectLater(
        PublishingRepository(dio).getCalendar(from: DateTime.utc(2026, 12, 19), to: DateTime.utc(2026, 12, 24)),
        throwsA(isA<Object>()),
      );
    });
  });

  group('CalendarRangeKey', () {
    test('compares by value', () {
      final a = CalendarRangeKey(from: DateTime.utc(2026, 12, 19), to: DateTime.utc(2026, 12, 24));
      final b = CalendarRangeKey(from: DateTime.utc(2026, 12, 19), to: DateTime.utc(2026, 12, 24));
      expect(a, b);
      expect(a.hashCode, b.hashCode);
      expect(a, isNot(CalendarRangeKey(from: DateTime.utc(2026, 12, 19), to: DateTime.utc(2026, 12, 25))));
    });
  });

  group('applyPendingMoves', () {
    final from = DateTime.utc(2026, 12, 19);
    final to = DateTime.utc(2026, 12, 24);

    test('moves an item within the range, marks it pending, and keeps time order', () {
      final a = _item(jobId: 'a', scheduledAt: '2026-12-20T09:00:00Z');
      final b = _item(jobId: 'b', scheduledAt: '2026-12-19T12:00:00Z');
      final c = _item(jobId: 'c', scheduledAt: '2026-12-20T15:00:00Z');
      final pending = {'b': (item: b, scheduledAt: DateTime.utc(2026, 12, 20, 12))};
      final out = applyPendingMoves([c, a, b], pending, from, to);
      expect(out.map((entry) => entry.item.jobId), ['a', 'b', 'c']);
      expect(out[0].pending, isFalse);
      expect(out[1].pending, isTrue);
      expect(out[1].item.scheduledAt, DateTime.utc(2026, 12, 20, 12));
    });

    test('removes an item moved outside the range', () {
      final a = _item(jobId: 'a', scheduledAt: '2026-12-20T09:00:00Z');
      final b = _item(jobId: 'b', scheduledAt: '2026-12-20T10:00:00Z');
      final pending = {'b': (item: b, scheduledAt: DateTime.utc(2026, 12, 25))};
      final out = applyPendingMoves([a, b], pending, from, to);
      expect(out.map((entry) => entry.item.jobId), ['a']);
    });

    test('brings in a pending item moved into the range from outside it', () {
      final b = _item(jobId: 'b', scheduledAt: '2026-12-25T10:00:00Z');
      final pending = {'b': (item: b, scheduledAt: DateTime.utc(2026, 12, 21, 8))};
      final out = applyPendingMoves(const [], pending, from, to);
      expect(out.map((entry) => entry.item.jobId), ['b']);
      expect(out.single.pending, isTrue);
    });
  });

  group('calendarMoveController', () {
    final key = CalendarRangeKey(from: DateTime.utc(2026, 12, 19), to: DateTime.utc(2026, 12, 24));

    test('move sends If-Match and holds the overlay until the refetch lands on Moved', () async {
      final original = calendarItemJson(jobId: 'j1', scheduledAt: '2026-12-20T10:00:00Z', etag: '"v7-abc"');
      final updated = calendarItemJson(jobId: 'j1', scheduledAt: '2026-12-21T10:00:00Z', etag: '"v8-abc"');
      final server = _CalendarServer(items: [original]);
      server.patch = (o) async {
        server.items = [updated];
        return ScriptedAdapter.json(200, {
          'moved': ['d1'],
          'failed': ['d2', 'd3'],
        });
      };
      final rig = _rig(server);
      final item = (await _loadRange(rig.container, key)).single;
      final hold = Completer<void>();
      server.holdCalendar = hold;
      var done = false;
      final future = rig.container
          .read(calendarMoveControllerProvider)
          .move(item, const ScheduleLocal(local: '2026-12-21T10:00:00', zone: 'UTC'), [key])
          .then((result) {
            done = true;
            return result;
          });
      await _waitFor(() => server.patchCalls == 1);
      final patch = server.requests.singleWhere((r) => r.method == 'PATCH');
      expect(patch.uri.path, '/api/v1/publish-jobs/j1');
      expect(patch.headers['If-Match'], '"v7-abc"');
      expect(_decode(patch.data), {
        'at': {'local': '2026-12-21T10:00:00', 'zone': 'UTC'},
      });

      await _waitFor(() => server.calendarCalls >= 2);
      final pending = rig.container.read(calendarPendingMovesProvider);
      expect(pending.containsKey('j1'), isTrue);
      expect(pending['j1']!.scheduledAt, DateTime.utc(2026, 12, 21, 10));
      final overlay = applyPendingMoves([item], pending, key.from, key.to);
      expect(overlay.single.pending, isTrue);
      expect(overlay.single.item.scheduledAt, DateTime.utc(2026, 12, 21, 10));
      expect(done, isFalse);

      hold.complete();
      final result = await future;
      expect(result, isA<Moved>());
      expect((result as Moved).held, 2);
      expect(rig.container.read(calendarPendingMovesProvider), isEmpty);
      final refreshed = rig.container.read(calendarRangeProvider(key)).value;
      expect(refreshed?.single.scheduledAt, DateTime.utc(2026, 12, 21, 10));
      expect(refreshed?.single.etag, '"v8-abc"');
    });

    test('a settled move invalidates publishJobsProvider', () async {
      final server = _CalendarServer(items: [calendarItemJson(jobId: 'j1')]);
      server.patch = (o) async => ScriptedAdapter.json(200, {
        'moved': ['d1'],
        'failed': <String>[],
      });
      final rig = _rig(server);
      const query = PublishJobsQuery(phase: JobPhaseDto.finished);
      final jobsSub = rig.container.listen(publishJobsProvider(query), (_, _) {});
      addTearDown(jobsSub.close);
      await rig.container.read(publishJobsProvider(query).future);
      expect(server.jobsCalls, 1);

      final item = (await _loadRange(rig.container, key)).single;
      final result = await rig.container.read(calendarMoveControllerProvider).move(
        item,
        const ScheduleLocal(local: '2026-12-21T10:00:00', zone: 'UTC'),
        [key],
      );
      expect(result, isA<Moved>());
      await _waitFor(() => server.jobsCalls >= 2);
      expect(server.jobsCalls, 2);
    });

    test('a malformed success body answers Refused, not Offline, and rolls back', () async {
      final server = _CalendarServer(items: [calendarItemJson(jobId: 'j1')]);
      server.patch = (o) async => ScriptedAdapter.json(200, {'moved': 'not-a-list', 'failed': <String>[]});
      final rig = _rig(server);
      final item = (await _loadRange(rig.container, key)).single;
      final result = await rig.container.read(calendarMoveControllerProvider).move(
        item,
        const ScheduleLocal(local: '2026-12-21T10:00:00', zone: 'UTC'),
        [key],
      );
      expect(result, isA<Refused>());
      expect((result as Refused).error, isNot(isA<ApiError>()));
      expect(result.violations, isEmpty);
      expect(rig.container.read(calendarPendingMovesProvider), isEmpty);
    });

    test('reports Held when every delivery was refused, and clears the overlay at once', () async {
      final server = _CalendarServer(items: [calendarItemJson(jobId: 'j1')]);
      server.patch = (o) async => ScriptedAdapter.json(200, {
        'moved': <String>[],
        'failed': ['d1'],
      });
      final rig = _rig(server);
      final item = (await _loadRange(rig.container, key)).single;
      final result = await rig.container.read(calendarMoveControllerProvider).move(
        item,
        const ScheduleLocal(local: '2026-12-21T10:00:00', zone: 'UTC'),
        [key],
      );
      expect(result, isA<Held>());
      expect((result as Held).held, 1);
      expect(rig.container.read(calendarPendingMovesProvider), isEmpty);
    });

    test('rolls back at once on 409 not_reschedulable and answers Started, however long the refetch', () async {
      final server = _CalendarServer(items: [calendarItemJson(jobId: 'j1')]);
      server.patch = (o) async => ScriptedAdapter.json(409, {'code': 'not_reschedulable', 'status': 409});
      final rig = _rig(server);
      final item = (await _loadRange(rig.container, key)).single;
      final hold = Completer<void>();
      server.holdCalendar = hold;
      final result = await rig.container.read(calendarMoveControllerProvider).move(
        item,
        const ScheduleLocal(local: '2026-12-21T10:00:00', zone: 'UTC'),
        [key],
      );
      expect(result, isA<Started>());
      expect(rig.container.read(calendarPendingMovesProvider), isEmpty);
      await _waitFor(() => server.calendarCalls >= 2);
      expect(rig.container.read(calendarPendingMovesProvider), isEmpty);
      hold.complete();
      await Future<void>.delayed(Duration.zero);
    });

    test('rolls back on 412 and answers Changed', () async {
      final server = _CalendarServer(items: [calendarItemJson(jobId: 'j1')]);
      server.patch = (o) async => ScriptedAdapter.json(412, {'code': 'version_conflict', 'status': 412});
      final rig = _rig(server);
      final item = (await _loadRange(rig.container, key)).single;
      final result = await rig.container.read(calendarMoveControllerProvider).move(
        item,
        const ScheduleLocal(local: '2026-12-21T10:00:00', zone: 'UTC'),
        [key],
      );
      expect(result, isA<Changed>());
      expect(rig.container.read(calendarPendingMovesProvider), isEmpty);
    });

    test('an ambiguous DST time answers PickTime with its violations and rolls back', () async {
      final server = _CalendarServer(items: [calendarItemJson(jobId: 'j1')]);
      server.patch = (o) async => ScriptedAdapter.json(422, {
        'code': 'validation_failed',
        'status': 422,
        'violations': [_ambiguousViolation()],
      });
      final rig = _rig(server);
      final item = (await _loadRange(rig.container, key)).single;
      final result = await rig.container.read(calendarMoveControllerProvider).move(
        item,
        const ScheduleLocal(local: '2026-11-01T01:30:00', zone: 'America/New_York'),
        [key],
      );
      expect(result, isA<PickTime>());
      expect((result as PickTime).violations.single.code, ViolationCode.scheduleTimeAmbiguous);
      expect(rig.container.read(calendarPendingMovesProvider), isEmpty);
    });

    test('a refusal for another violation answers Refused with the error and violations', () async {
      final server = _CalendarServer(items: [calendarItemJson(jobId: 'j1')]);
      server.patch = (o) async => ScriptedAdapter.json(422, {
        'code': 'validation_failed',
        'status': 422,
        'violations': [
          {'code': 'schedule_in_past', 'path': 'at', 'params': <String, Object?>{}},
        ],
      });
      final rig = _rig(server);
      final item = (await _loadRange(rig.container, key)).single;
      final result = await rig.container.read(calendarMoveControllerProvider).move(
        item,
        const ScheduleLocal(local: '2026-12-21T10:00:00', zone: 'UTC'),
        [key],
      );
      expect(result, isA<Refused>());
      final refused = result as Refused;
      expect(refused.violations.single.code, ViolationCode.scheduleInPast);
      expect(refused.error, isA<ApiError>());
      expect(rig.container.read(calendarPendingMovesProvider), isEmpty);
    });

    test('a drop into a DST gap is sent and drawn after the gap, then answers PickTime', () async {
      final itemJson = calendarItemJson(jobId: 'j1', scheduledAt: '2027-03-13T07:30:00Z', etag: '"v3-gap"');
      final server = _CalendarServer(items: [itemJson]);
      final patchGate = Completer<void>();
      server.patch = (o) async {
        await patchGate.future;
        return ScriptedAdapter.json(422, {
          'code': 'validation_failed',
          'status': 422,
          'violations': [
            {'code': 'schedule_time_nonexistent', 'path': 'at', 'params': <String, Object?>{}},
          ],
        });
      };
      final rig = _rig(server);
      final gapKey = CalendarRangeKey(from: DateTime.utc(2027, 3, 13, 5), to: DateTime.utc(2027, 3, 20, 4));
      final item = (await _loadRange(rig.container, gapKey)).single;
      final at = dragTargetDay(item.scheduledAt, DateTime.utc(2027, 3, 14), 'America/New_York');
      expect(at, const ScheduleLocal(local: '2027-03-14T02:30:00', zone: 'America/New_York'));
      final future = rig.container.read(calendarMoveControllerProvider).move(item, at, [gapKey]);
      await _waitFor(() => server.patchCalls == 1);
      final patch = server.requests.singleWhere((r) => r.method == 'PATCH');
      expect(patch.headers['If-Match'], '"v3-gap"');
      expect(_decode(patch.data), {
        'at': {'local': '2027-03-14T02:30:00', 'zone': 'America/New_York'},
      });
      final pending = rig.container.read(calendarPendingMovesProvider)['j1'];
      expect(pending, isNotNull);
      expect(pending!.scheduledAt, DateTime.utc(2027, 3, 14, 7, 30));

      patchGate.complete();
      final result = await future;
      expect(result, isA<PickTime>());
      expect((result as PickTime).violations.single.code, ViolationCode.scheduleTimeNonexistent);
      expect(rig.container.read(calendarPendingMovesProvider), isEmpty);
    });

    test('a network error answers Offline and rolls back', () async {
      final server = _CalendarServer(items: [calendarItemJson(jobId: 'j1')]);
      server.patch = (o) async => throw DioException(requestOptions: o, type: DioExceptionType.connectionError);
      final rig = _rig(server);
      final item = (await _loadRange(rig.container, key)).single;
      final result = await rig.container.read(calendarMoveControllerProvider).move(
        item,
        const ScheduleLocal(local: '2026-12-21T10:00:00', zone: 'UTC'),
        [key],
      );
      expect(result, isA<Offline>());
      expect(rig.container.read(calendarPendingMovesProvider), isEmpty);
    });

    test('a malformed wall time answers Invalid without sending a request', () async {
      final server = _CalendarServer(items: [calendarItemJson(jobId: 'j1')]);
      final rig = _rig(server);
      final item = (await _loadRange(rig.container, key)).single;
      final callsBefore = server.calendarCalls;
      final result = await rig.container.read(calendarMoveControllerProvider).move(
        item,
        const ScheduleLocal(local: 'not-a-date', zone: 'UTC'),
        [key],
      );
      expect(result, isA<Invalid>());
      expect(server.patchCalls, 0);
      expect(server.calendarCalls, callsBefore);
      expect(rig.container.read(calendarPendingMovesProvider), isEmpty);
    });

    test('a workspace switch reloads the active range and post', () async {
      final server = _CalendarServer(items: [calendarItemJson(jobId: 'j1')]);
      final rig = _rig(
        server,
        workspaces: [
          ownWorkspace(),
          delegatedWorkspace('A', level: 'publish'),
        ],
      );
      final rangeSub = rig.container.listen(calendarRangeProvider(key), (_, _) {});
      addTearDown(rangeSub.close);
      final postSub = rig.container.listen(calendarPostProvider('p1'), (_, _) {});
      addTearDown(postSub.close);
      await rig.container.read(calendarRangeProvider(key).future);
      await rig.container.read(calendarPostProvider('p1').future);
      final calendarBefore = server.calendarCalls;
      int postCalls() => server.requests.where((r) => r.uri.path == '/api/v1/posts/p1').length;
      final postBefore = postCalls();

      rig.container.read(activeWorkspaceOwnerIdProvider.notifier).switchTo('A');
      await _waitFor(() => server.calendarCalls > calendarBefore && postCalls() > postBefore);
      expect(server.calendarCalls, greaterThan(calendarBefore));
      expect(postCalls(), greaterThan(postBefore));
    });

    test('a workspace switch clears pending moves', () async {
      final server = _CalendarServer(items: [calendarItemJson(jobId: 'j1')]);
      final patchGate = Completer<void>();
      server.patch = (o) async {
        await patchGate.future;
        return ScriptedAdapter.json(200, {
          'moved': ['d1'],
          'failed': <String>[],
        });
      };
      final rig = _rig(
        server,
        workspaces: [
          ownWorkspace(),
          delegatedWorkspace('A', level: 'publish'),
        ],
      );
      final pendingSub = rig.container.listen(calendarPendingMovesProvider, (_, _) {});
      addTearDown(pendingSub.close);
      final item = (await _loadRange(rig.container, key)).single;
      final future = rig.container.read(calendarMoveControllerProvider).move(
        item,
        const ScheduleLocal(local: '2026-12-21T10:00:00', zone: 'UTC'),
        [key],
      );
      await _waitFor(() => server.patchCalls == 1);
      expect(rig.container.read(calendarPendingMovesProvider), contains('j1'));

      rig.container.read(activeWorkspaceOwnerIdProvider.notifier).switchTo('A');
      await Future<void>.delayed(Duration.zero);
      expect(rig.container.read(calendarPendingMovesProvider), isEmpty);

      patchGate.complete();
      await future;
      expect(rig.container.read(calendarPendingMovesProvider), isEmpty);
    });
  });

  group('calendarPostProvider', () {
    test('loads the post for the active workspace', () async {
      final server = _CalendarServer();
      final rig = _rig(server);
      final sub = rig.container.listen(calendarPostProvider('p1'), (_, _) {});
      addTearDown(sub.close);
      final post = await rig.container.read(calendarPostProvider('p1').future);
      expect(post.id, 'p1');
      expect(post.text, 'Saved');
      expect(server.requests.where((r) => r.uri.path == '/api/v1/posts/p1'), hasLength(1));
    });
  });
}
