import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:postit/api/exports.dart';
import 'package:postit/data/repositories/publishing_repository.dart';

import '../../helpers/scripted_adapter.dart';

Map<String, Object?> _jobJson({String id = 'j1', String status = 'scheduled', bool dryRun = false}) => {
  'id': id,
  'post_id': 'p1',
  'post_version': 1,
  'status': status,
  'scheduled_at': '2026-12-30T10:00:00Z',
  'created_at': '2026-12-29T10:00:00Z',
  'dry_run': dryRun,
  'native_schedule': false,
  'account_ids': ['a1'],
  'text_head': 'Hello',
  'version': 1,
  'deliveries': <Object?>[],
};

Map<String, Object?> _deliveryJson({String id = 'd1', String state = 'pending'}) => {
  'id': id,
  'job_id': 'j1',
  'account_id': 'a1',
  'post_id': 'p1',
  'state': state,
  'operation': 'publish',
  'tries': 1,
  'attempt_count': 0,
  'smaller_copies': <Object?>[],
};

Object? _decode(Object? data) => data is String ? jsonDecode(data) : data;

void main() {
  late ScriptedAdapter adapter;
  late PublishingRepository repo;

  void use(Future<ResponseBody> Function(RequestOptions options) respond) {
    adapter = ScriptedAdapter(respond);
    final dio = Dio(BaseOptions(baseUrl: 'https://api.test'))..httpClientAdapter = adapter;
    repo = PublishingRepository(dio);
  }

  test('publish sends If-Match, omits confirm and smaller copies on dry runs, and sends them live', () async {
    use((o) async => ScriptedAdapter.json(201, _jobJson()));
    final at = toScheduleInputForTest();
    await repo.publish(
      'p1',
      targets: ['a1'],
      at: at,
      nativeSchedule: true,
      dryRun: true,
      confirm: true,
      smallerCopies: const [SmallerCopyDto(accountId: 'a1', mediaId: 'm1')],
      etag: '"v1-p1h"',
    );
    var req = adapter.requests.last;
    expect(req.method, 'POST');
    expect(req.uri.path, '/api/v1/posts/p1/publish');
    expect(req.headers['If-Match'], '"v1-p1h"');
    var body = _decode(req.data) as Map<String, Object?>;
    expect(body['targets'], ['a1']);
    expect(body['native_schedule'], isTrue);
    expect(body['dry_run'], isTrue);
    expect(body['at'], {'local': '2026-12-30T10:00:00', 'zone': 'UTC'});
    expect(body.containsKey('confirm'), isFalse);
    expect(body.containsKey('smaller_copies'), isFalse);

    await repo.publish(
      'p1',
      targets: ['a1'],
      dryRun: false,
      confirm: true,
      smallerCopies: const [SmallerCopyDto(accountId: 'a1', mediaId: 'm1')],
      etag: '"v2-p1h"',
    );
    req = adapter.requests.last;
    body = _decode(req.data) as Map<String, Object?>;
    expect(body.containsKey('at'), isFalse);
    expect(body['dry_run'], isFalse);
    expect(body['confirm'], isTrue);
    expect(body['smaller_copies'], [
      {'account_id': 'a1', 'media_id': 'm1'},
    ]);
  });

  test('getJob returns the opaque ETag header', () async {
    use(
      (o) async => ResponseBody.fromString(
        jsonEncode(_jobJson(id: 'j9')),
        200,
        headers: {
          Headers.contentTypeHeader: ['application/json'],
          'etag': ['"v4-j9h"'],
        },
      ),
    );
    final job = await repo.getJob('j9');
    expect(job.etag, '"v4-j9h"');
    expect(job.data.id, 'j9');
    expect(adapter.requests.single.uri.path, '/api/v1/publish-jobs/j9');
  });

  test('reschedule sends If-Match and the schedule input', () async {
    use(
      (o) async => ScriptedAdapter.json(200, {
        'moved': ['d1'],
        'failed': ['d2'],
      }),
    );
    final result = await repo.reschedule(
      'j1',
      at: ScheduleInputString(DateTime.utc(2026, 12, 31, 10)),
      etag: '"v3-j1h"',
    );
    final req = adapter.requests.single;
    expect(req.method, 'PATCH');
    expect(req.uri.path, '/api/v1/publish-jobs/j1');
    expect(req.headers['If-Match'], '"v3-j1h"');
    expect(_decode(req.data), {'at': '2026-12-31T10:00:00.000Z'});
    expect(result.moved, ['d1']);
    expect(result.failed, ['d2']);
  });

  test('cancelJob and cancelDelivery parse the report', () async {
    use(
      (o) async => ScriptedAdapter.json(200, {
        'canceled': ['d1'],
        'requested': ['d2'],
        'not_cancelable': ['d3'],
      }),
    );
    final job = await repo.cancelJob('j1');
    expect(adapter.requests.last.method, 'POST');
    expect(adapter.requests.last.uri.path, '/api/v1/publish-jobs/j1/cancel');
    expect(job.notCancelable, ['d3']);

    final delivery = await repo.cancelDelivery('d1');
    expect(adapter.requests.last.uri.path, '/api/v1/deliveries/d1/cancel');
    expect(delivery.canceled, ['d1']);
  });

  test('retryDelivery sends confirm and acknowledge_outcome_unknown', () async {
    use((o) async => ScriptedAdapter.json(200, _deliveryJson(state: 'pending')));
    final delivery = await repo.retryDelivery('d1', confirm: true, acknowledgeOutcomeUnknown: true);
    final req = adapter.requests.single;
    expect(req.uri.path, '/api/v1/deliveries/d1/retry');
    expect(_decode(req.data), {'confirm': true, 'acknowledge_outcome_unknown': true});
    expect(delivery.id, 'd1');
  });

  test('resolveDelivery sends the outcome and agreeSmallerCopies sends confirm and media_ids', () async {
    use((o) async => ScriptedAdapter.json(200, _deliveryJson(state: 'published')));
    await repo.resolveDelivery('d1', ResolvedOutcome.published);
    expect(adapter.requests.last.uri.path, '/api/v1/deliveries/d1/resolve');
    expect(_decode(adapter.requests.last.data), {'outcome': 'published'});

    await repo.agreeSmallerCopies('d1', confirm: true, mediaIds: ['m1', 'm2']);
    expect(adapter.requests.last.uri.path, '/api/v1/deliveries/d1/agree-smaller-copies');
    expect(_decode(adapter.requests.last.data), {
      'confirm': true,
      'media_ids': ['m1', 'm2'],
    });
  });

  test('listJobs passes the filters', () async {
    use(
      (o) async => ScriptedAdapter.json(200, {
        'data': [_jobJson()],
        'page': 1,
        'page_size': 20,
        'total': 1,
      }),
    );
    await repo.listJobs(
      phase: JobPhaseDto.open,
      status: JobStatus.scheduled,
      campaignId: 'c1',
      postId: 'p1',
      dryRun: false,
      from: DateTime.utc(2026, 12, 1),
      to: DateTime.utc(2027, 1, 1),
      page: 2,
      pageSize: 10,
    );
    final query = adapter.requests.single.uri.queryParameters;
    expect(query['phase'], 'open');
    expect(query['status'], 'scheduled');
    expect(query['campaign_id'], 'c1');
    expect(query['post_id'], 'p1');
    expect(query['dry_run'], 'false');
    expect(query['from'], '2026-12-01T00:00:00.000Z');
    expect(query['to'], '2027-01-01T00:00:00.000Z');
    expect(query['page'], '2');
    expect(query['page_size'], '10');
  });
}

ScheduleInput toScheduleInputForTest() => const ScheduleInputObject(local: '2026-12-30T10:00:00', zone: 'UTC');
