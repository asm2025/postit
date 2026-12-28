import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:postit/data/http/etag.dart';
import 'package:postit/data/repositories/campaigns_repository.dart';

import '../../helpers/scripted_adapter.dart';

Map<String, Object?> _campaignJson({String id = 'c1', String name = 'Spring', bool archived = false}) => {
  'id': id,
  'name': name,
  'archived': archived,
  'starts_on': '2026-05-01',
  'ends_on': '2026-05-31',
  'color': '#0091FF',
  'created_at': '2026-12-01T10:00:00Z',
  'updated_at': '2026-12-01T10:00:00Z',
};

Object? _decode(Object? data) => data is String ? jsonDecode(data) : data;

void main() {
  late ScriptedAdapter adapter;
  late CampaignsRepository repo;

  setUp(() {
    adapter = ScriptedAdapter((o) async => ScriptedAdapter.json(200, _campaignJson()));
    final dio = Dio(BaseOptions(baseUrl: 'https://api.test'))..httpClientAdapter = adapter;
    repo = CampaignsRepository(dio);
  });

  test('patch omits kept fields and sends explicit nulls for cleared dates and color', () async {
    final result = await repo.patch(
      'c1',
      name: const PatchField<String>.set('Summer'),
      startsOn: const PatchField<String>.clear(),
      endsOn: const PatchField<String>.set('2026-06-30'),
      color: const PatchField<String>.clear(),
    );

    final req = adapter.requests.single;
    expect(req.method, 'PATCH');
    expect(req.uri.path, '/api/v1/campaigns/c1');
    final body = _decode(req.data) as Map<String, Object?>;
    expect(body, {'name': 'Summer', 'starts_on': null, 'ends_on': '2026-06-30', 'color': null});
    expect(body.containsKey('archived'), isFalse);
    expect(result.id, 'c1');
  });

  test('patch with every field kept sends an empty object', () async {
    await repo.patch('c1');
    expect(_decode(adapter.requests.single.data), <String, Object?>{});
  });

  test('patch can archive and restore', () async {
    await repo.patch('c1', archived: const PatchField<bool>.set(true));
    expect(_decode(adapter.requests.single.data), {'archived': true});
  });

  test('create sends only the fields given', () async {
    await repo.create(name: 'Spring', startsOn: '2026-05-01', color: '#0091FF');
    final req = adapter.requests.single;
    expect(req.method, 'POST');
    expect(req.uri.path, '/api/v1/campaigns');
    expect(_decode(req.data), {'name': 'Spring', 'starts_on': '2026-05-01', 'color': '#0091FF'});
  });

  test('list asks for archived campaigns only when asked', () async {
    adapter = ScriptedAdapter(
      (o) async => ScriptedAdapter.json(200, {
        'data': [_campaignJson()],
        'page': 1,
        'page_size': 20,
        'total': 1,
      }),
    );
    final dio = Dio(BaseOptions(baseUrl: 'https://api.test'))..httpClientAdapter = adapter;
    repo = CampaignsRepository(dio);
    await repo.list(includeArchived: true);
    expect(adapter.requests.last.uri.queryParameters['include_archived'], 'true');
    await repo.list();
    expect(adapter.requests.last.uri.queryParameters.containsKey('include_archived'), isFalse);
  });

  test('delete calls DELETE on the campaign', () async {
    adapter = ScriptedAdapter((o) async => ResponseBody.fromString('', 204));
    final dio = Dio(BaseOptions(baseUrl: 'https://api.test'))..httpClientAdapter = adapter;
    repo = CampaignsRepository(dio);
    await repo.delete('c1');
    expect(adapter.requests.single.method, 'DELETE');
    expect(adapter.requests.single.uri.path, '/api/v1/campaigns/c1');
  });
}
