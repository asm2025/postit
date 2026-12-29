import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:postit/api/exports.dart';
import 'package:postit/state/providers.dart';
import 'package:postit/state/publishing.dart';

import '../helpers/fake_publishing.dart';
import '../helpers/scripted_adapter.dart';

class _Scheduled {
  _Scheduled(this.wait, this.callback);
  final Duration wait;
  final void Function() callback;
  bool canceled = false;
}

class _ManualScheduler {
  final scheduled = <_Scheduled>[];
  PublishCancel schedule(Duration wait, void Function() callback) {
    final entry = _Scheduled(wait, callback);
    scheduled.add(entry);
    return () => entry.canceled = true;
  }
}

class _TestForeground extends AppForegroundController {
  _TestForeground(this._initial);
  final bool _initial;

  @override
  bool build() => _initial;

  void set(bool value) => state = value;
}

PublishJobDto _job({
  String status = 'publishing',
  DateTime? scheduledAt,
  List<Map<String, Object?>> deliveries = const [
    {'state': 'pending'},
  ],
}) => PublishJobDto.fromJson({
  'id': 'j1',
  'post_id': 'p1',
  'post_version': 1,
  'status': status,
  'scheduled_at': (scheduledAt ?? DateTime.utc(2026, 12, 29, 9, 5)).toIso8601String(),
  'created_at': '2026-12-29T09:00:00Z',
  'dry_run': false,
  'native_schedule': false,
  'account_ids': ['a1'],
  'text_head': 'Hello',
  'version': 1,
  'deliveries': [
    for (var i = 0; i < deliveries.length; i++)
      {
        'id': 'd$i',
        'job_id': 'j1',
        'account_id': 'a1',
        'post_id': 'p1',
        'operation': 'publish',
        'tries': 1,
        'attempt_count': 0,
        'smaller_copies': <Object?>[],
        ...deliveries[i],
      },
  ],
});

void main() {
  final start = DateTime.utc(2026, 12, 29, 9);

  test('nextJobPollDelay backs off 5s, 10s, 20s, then caps at 30s', () {
    final job = _job();
    final cases = [
      (0, const Duration(seconds: 5)),
      (59999, const Duration(seconds: 5)),
      (60000, const Duration(seconds: 10)),
      (119999, const Duration(seconds: 10)),
      (120000, const Duration(seconds: 20)),
      (179999, const Duration(seconds: 20)),
      (180000, const Duration(seconds: 30)),
      (3600000, const Duration(seconds: 30)),
    ];
    for (final (elapsedMs, expected) in cases) {
      expect(
        nextJobPollDelay(
          job,
          now: start.add(Duration(milliseconds: elapsedMs)),
          pollingStartedAt: start,
        ),
        expected,
        reason: '$elapsedMs',
      );
    }
  });

  test('scheduled jobs more than two minutes away wait until two minutes before due', () {
    final scheduled = _job(status: 'scheduled', scheduledAt: DateTime.utc(2026, 12, 29, 10));
    expect(nextJobPollDelay(scheduled, now: start, pollingStartedAt: start), const Duration(minutes: 58));
    // Opened an hour early: once awake, the backoff counts from two minutes before due.
    final startedEarly = start.subtract(const Duration(hours: 1));
    expect(
      nextJobPollDelay(scheduled, now: DateTime.utc(2026, 12, 29, 9, 58, 30), pollingStartedAt: startedEarly),
      const Duration(seconds: 5),
    );
    expect(
      nextJobPollDelay(scheduled, now: DateTime.utc(2026, 12, 29, 9, 59, 30), pollingStartedAt: startedEarly),
      const Duration(seconds: 10),
    );
  });

  test('terminal jobs return null', () {
    final terminal = _job(
      deliveries: const [
        {'state': 'published'},
        {'state': 'canceled'},
      ],
    );
    expect(nextJobPollDelay(terminal, now: start, pollingStartedAt: start), isNull);
  });

  test('the job provider pauses polling in the background and resumes on return', () async {
    final adapter = ScriptedAdapter((o) async {
      return ScriptedAdapter.json(200, _job().toJson());
    });
    final dio = Dio(BaseOptions(baseUrl: 'https://api.test'))..httpClientAdapter = adapter;
    final scheduler = _ManualScheduler();
    var now = start;
    final container = ProviderContainer(
      retry: (retryCount, error) => null,
      overrides: [
        apiDioProvider.overrideWithValue(dio),
        publishSchedulerProvider.overrideWithValue(scheduler.schedule),
        clockProvider.overrideWithValue(() => now),
        appForegroundProvider.overrideWith(() => _TestForeground(false)),
      ],
    );
    addTearDown(container.dispose);
    final sub = container.listen(publishJobProvider('j1'), (_, _) {});
    addTearDown(sub.close);
    await container.read(publishJobProvider('j1').future);
    expect(scheduler.scheduled, isEmpty, reason: 'backgrounded');

    final foreground = container.read(appForegroundProvider.notifier) as _TestForeground;
    foreground.set(true);
    await Future<void>.delayed(Duration.zero);
    expect(scheduler.scheduled, hasLength(1));
    expect(scheduler.scheduled.single.wait, const Duration(seconds: 5));

    foreground.set(false);
    expect(scheduler.scheduled.single.canceled, isTrue);
    now = now.add(const Duration(seconds: 5));
    scheduler.scheduled.single.callback();
    await Future<void>.delayed(Duration.zero);
    expect(adapter.requests, hasLength(1), reason: 'still paused');
  });

  test('the open jobs list schedules its 30 s foreground poll from the first build', () async {
    final adapter = ScriptedAdapter(
      (o) async => ScriptedAdapter.json(200, {
        'data': [jobSummaryJson(id: 'j1')],
        'page': 1,
        'page_size': 3,
        'total': 1,
      }),
    );
    final dio = Dio(BaseOptions(baseUrl: 'https://api.test'))..httpClientAdapter = adapter;
    final scheduler = _ManualScheduler();
    final container = ProviderContainer(
      retry: (retryCount, error) => null,
      overrides: [
        apiDioProvider.overrideWithValue(dio),
        publishSchedulerProvider.overrideWithValue(scheduler.schedule),
        appForegroundProvider.overrideWith(() => _TestForeground(true)),
      ],
    );
    addTearDown(container.dispose);
    const query = PublishJobsQuery(phase: JobPhaseDto.open, pageSize: 3);
    final sub = container.listen(publishJobsProvider(query), (_, _) {});
    addTearDown(sub.close);
    await container.read(publishJobsProvider(query).future);
    expect(scheduler.scheduled, hasLength(1));
    expect(scheduler.scheduled.single.wait, const Duration(seconds: 30));

    final foreground = container.read(appForegroundProvider.notifier) as _TestForeground;
    foreground.set(false);
    expect(scheduler.scheduled.single.canceled, isTrue);
    foreground.set(true);
    await Future<void>.delayed(Duration.zero);
    expect(scheduler.scheduled, hasLength(2));
    expect(scheduler.scheduled.last.wait, const Duration(seconds: 30));
  });

  test('a terminal job schedules no poll', () async {
    final adapter = ScriptedAdapter(
      (o) async => ScriptedAdapter.json(
        200,
        _job(
          deliveries: const [
            {'state': 'published'},
          ],
        ).toJson(),
      ),
    );
    final dio = Dio(BaseOptions(baseUrl: 'https://api.test'))..httpClientAdapter = adapter;
    final scheduler = _ManualScheduler();
    final container = ProviderContainer(
      retry: (retryCount, error) => null,
      overrides: [
        apiDioProvider.overrideWithValue(dio),
        publishSchedulerProvider.overrideWithValue(scheduler.schedule),
        appForegroundProvider.overrideWith(() => _TestForeground(true)),
      ],
    );
    addTearDown(container.dispose);
    final sub = container.listen(publishJobProvider('j1'), (_, _) {});
    addTearDown(sub.close);
    await container.read(publishJobProvider('j1').future);
    expect(scheduler.scheduled, isEmpty);
  });
}
