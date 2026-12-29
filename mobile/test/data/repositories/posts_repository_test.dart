import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:postit/api/exports.dart' show PostStatusDto;
import 'package:postit/data/repositories/posts_repository.dart';

import '../../helpers/scripted_adapter.dart';

Map<String, Object?> postJson({
  String id = 'p1',
  String text = 'Hi',
  int version = 1,
  List<Map<String, Object?>> overrides = const [],
}) => {
  'id': id,
  'kind': 'post',
  'text': text,
  'tags': <String>[],
  'media': <Object?>[],
  'targets': ['a1'],
  'overrides': overrides,
  'disclose_ai_generated': false,
  'has_live_history': false,
  'status': 'draft',
  'version': version,
  'created_at': '2026-12-01T10:00:00Z',
  'updated_at': '2026-12-01T11:00:00Z',
  'last_published': <Object?>[],
};

Map<String, Object?> summaryJson(String id) => {
  'id': id,
  'kind': 'post',
  'text': 'Hi',
  'tags': <String>[],
  'disclose_ai_generated': false,
  'has_live_history': false,
  'status': 'draft',
  'version': 1,
  'created_at': '2026-12-01T10:00:00Z',
  'updated_at': '2026-12-01T11:00:00Z',
};

ResponseBody jsonWithEtag(int status, Map<String, Object?> body, String etag) => ResponseBody.fromString(
  jsonEncode(body),
  status,
  headers: {
    Headers.contentTypeHeader: ['application/json'],
    'etag': [etag],
  },
);

void main() {
  late ScriptedAdapter adapter;
  late PostsRepository repo;

  void use(Future<ResponseBody> Function(RequestOptions options) respond) {
    adapter = ScriptedAdapter(respond);
    final dio = Dio(BaseOptions(baseUrl: 'https://api.test'))..httpClientAdapter = adapter;
    repo = PostsRepository(dio);
  }

  test('list always sends kind=post along with the filters', () async {
    use(
      (o) async => ScriptedAdapter.json(200, {
        'data': [summaryJson('p1')],
        'page': 1,
        'page_size': 20,
        'total': 1,
      }),
    );
    await repo.list(status: PostStatusDto.scheduled, campaignId: 'c1', page: 2, pageSize: 5);
    var query = adapter.requests.last.uri.queryParameters;
    expect(query['kind'], 'post');
    expect(query['status'], 'scheduled');
    expect(query['campaign_id'], 'c1');
    expect(query['page'], '2');
    expect(query['page_size'], '5');

    await repo.list();
    query = adapter.requests.last.uri.queryParameters;
    expect(query['kind'], 'post');
    expect(query.containsKey('status'), isFalse);
    expect(query.containsKey('campaign_id'), isFalse);
  });

  test('get returns the post and the opaque ETag header', () async {
    use((o) async => jsonWithEtag(200, postJson(text: 'Loaded'), '"v3-hash"'));
    final loaded = await repo.get('p1');
    expect(loaded.etag, '"v3-hash"');
    expect(loaded.data.post.text, 'Loaded');
    expect(adapter.requests.single.uri.path, '/api/v1/posts/p1');
  });

  test('a post loaded with link: null in an override keeps it in overridePatches', () async {
    use(
      (o) async => jsonWithEtag(
        200,
        postJson(
          overrides: [
            {
              'account_id': 'a1',
              'patch': {'link': null, 'text': 'own'},
              'options': <String, Object?>{},
              'updated_at': '2026-12-01T10:00:00Z',
            },
          ],
        ),
        '"v2-abc"',
      ),
    );
    final loaded = await repo.get('p1');
    expect(loaded.data.overridePatches['a1']!.containsKey('link'), isTrue);
    expect(loaded.data.overridePatches['a1']!['link'], isNull);
    expect(loaded.data.overridePatches['a1']!['text'], 'own');
  });

  test('create sends the raw map and returns the created post with its ETag', () async {
    use((o) async => jsonWithEtag(201, postJson(id: 'p2', text: 'New'), '"v1-new"'));
    final created = await repo.create({
      'text': 'New',
      'targets': ['a1'],
      'link': null,
    });
    final req = adapter.requests.single;
    expect(req.method, 'POST');
    expect(req.uri.path, '/api/v1/posts');
    expect(req.data, {
      'text': 'New',
      'targets': ['a1'],
      'link': null,
    });
    expect(created.etag, '"v1-new"');
    expect(created.data.post.id, 'p2');
  });

  test('patch sends If-Match and keeps explicit null for cleared link and campaign', () async {
    use((o) async => jsonWithEtag(200, postJson(version: 2), '"v2-flip"'));
    final updated = await repo.patch('p1', {'text': 'New', 'link': null, 'campaign_id': null}, etag: '"v1-old"');
    final req = adapter.requests.single;
    expect(req.method, 'PATCH');
    expect(req.uri.path, '/api/v1/posts/p1');
    expect(req.headers['If-Match'], '"v1-old"');
    final body = req.data as Map;
    expect(body['link'], isNull);
    expect(body.containsKey('link'), isTrue);
    expect(body['campaign_id'], isNull);
    expect(updated.etag, '"v2-flip"');
  });

  test('putOverride keeps options top-level and the explicit null link in patch', () async {
    use(
      (o) async => jsonWithEtag(
        200,
        postJson(
          version: 3,
          overrides: [
            {
              'account_id': 'a1',
              'patch': {'link': null},
              'options': {'board': 'b'},
              'updated_at': '2026-12-01T10:00:00Z',
            },
          ],
        ),
        '"v3-put"',
      ),
    );
    final result = await repo.putOverride('p1', 'a1', patch: {'link': null}, options: {'board': 'b'}, etag: '"v2-old"');
    final req = adapter.requests.single;
    expect(req.method, 'PUT');
    expect(req.uri.path, '/api/v1/posts/p1/overrides/a1');
    expect(req.headers['If-Match'], '"v2-old"');
    final body = req.data as Map;
    expect(body.keys.toSet(), {'patch', 'options'});
    expect((body['patch'] as Map).containsKey('link'), isTrue);
    expect((body['patch'] as Map)['link'], isNull);
    expect((body['patch'] as Map).containsKey('options'), isFalse);
    expect(body['options'], {'board': 'b'});
    expect(result.etag, '"v3-put"');
    expect(result.data.overridePatches['a1']!['link'], isNull);
  });

  test('deleteOverride sends If-Match and returns the post and ETag', () async {
    use((o) async => jsonWithEtag(200, postJson(version: 4), '"v4-del"'));
    final result = await repo.deleteOverride('p1', 'a1', etag: '"v3-old"');
    final req = adapter.requests.single;
    expect(req.method, 'DELETE');
    expect(req.uri.path, '/api/v1/posts/p1/overrides/a1');
    expect(req.headers['If-Match'], '"v3-old"');
    expect(result.etag, '"v4-del"');
  });

  test('delete sends If-Match', () async {
    use((o) async => ResponseBody.fromString('', 204));
    await repo.delete('p1', etag: '"v5-old"');
    final req = adapter.requests.single;
    expect(req.method, 'DELETE');
    expect(req.uri.path, '/api/v1/posts/p1');
    expect(req.headers['If-Match'], '"v5-old"');
  });

  test('validateDraft and validatePost post their bodies and parse the verdict', () async {
    use((o) async => ScriptedAdapter.json(200, {'valid': true, 'violations': <Object?>[], 'targets': <Object?>[]}));
    final draft = await repo.validateDraft({
      'text': 'hi',
      'targets': ['a1'],
    });
    expect(draft.valid, isTrue);
    expect(adapter.requests.last.method, 'POST');
    expect(adapter.requests.last.uri.path, '/api/v1/posts/validate');
    expect(adapter.requests.last.data, {
      'text': 'hi',
      'targets': ['a1'],
    });

    await repo.validatePost('p1', {
      'targets': ['a1'],
      'at': '2026-12-01T10:00:00Z',
    });
    expect(adapter.requests.last.uri.path, '/api/v1/posts/p1/validate');
  });
}
