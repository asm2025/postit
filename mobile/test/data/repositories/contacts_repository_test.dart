import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:postit/api/exports.dart';
import 'package:postit/data/http/etag.dart';
import 'package:postit/data/repositories/contacts_repository.dart';

import '../../helpers/scripted_adapter.dart';

Map<String, Object?> _contactJson({String id = 'c1'}) => {
  'id': id,
  'email': 'ada@example.com',
  'first_name': 'Ada',
  'last_name': 'Lovelace',
  'locale': 'en-US',
  'status': 'subscribed',
  'status_changed_at': '2030-01-01T00:00:00Z',
  'tags': ['vip'],
  'fields': {'plan': 'gold'},
  'consent_source': 'signup form',
  'consent_at': '2030-01-01T00:00:00Z',
  'created_at': '2030-01-01T00:00:00Z',
  'updated_at': '2030-01-02T00:00:00Z',
};

Map<String, Object?> _listJson({String id = 'l1', String name = 'Newsletter', int members = 3}) => {
  'id': id,
  'name': name,
  'members': members,
  'created_at': '2030-01-01T00:00:00Z',
  'updated_at': '2030-01-02T00:00:00Z',
};

Map<String, Object?> _suppressionJson({String id = 's1'}) => {
  'id': id,
  'reason': 'bounced',
  'email': 'bounce@example.com',
  'contact_id': 'c2',
  'at': '2030-02-01T00:00:00Z',
};

Map<String, Object?> _page(List<Map<String, Object?>> data, {int page = 1, int pageSize = 20, int? total}) => {
  'data': data,
  'page': page,
  'page_size': pageSize,
  'total': total ?? data.length,
};

Object? _decode(Object? data) => data is String ? jsonDecode(data) : data;

void main() {
  late ScriptedAdapter adapter;

  ContactsRepository repoWith(Object? Function(RequestOptions o) body, {int status = 200}) {
    adapter = ScriptedAdapter((o) async => ScriptedAdapter.json(status, body(o)));
    final dio = Dio(BaseOptions(baseUrl: 'https://api.test'))..httpClientAdapter = adapter;
    return ContactsRepository(dio);
  }

  test('list sends q, list_id, tag, status, and paging', () async {
    final repo = repoWith((_) => _page([_contactJson()]));
    final result = await repo.list(
      q: 'ada',
      listId: 'l1',
      tag: 'vip',
      status: ContactStatusDto.bounced,
      page: 2,
      pageSize: 50,
    );

    final req = adapter.requests.single;
    expect(req.method, 'GET');
    expect(req.uri.path, '/api/v1/contacts');
    expect(req.uri.queryParameters, {
      'q': 'ada',
      'list_id': 'l1',
      'tag': 'vip',
      'status': 'bounced',
      'page': '2',
      'page_size': '50',
    });
    expect(result.data.single.id, 'c1');
    expect(result.total, 1);
  });

  test('list leaves blank filters out', () async {
    final repo = repoWith((_) => _page([_contactJson()]));
    await repo.list(q: '', listId: '', tag: '');
    final query = adapter.requests.single.uri.queryParameters;
    expect(query.containsKey('q'), isFalse);
    expect(query.containsKey('list_id'), isFalse);
    expect(query.containsKey('tag'), isFalse);
  });

  test('listsOf calls the contact lists route', () async {
    final repo = repoWith((_) => [_listJson()]);
    final lists = await repo.listsOf('c1');

    final req = adapter.requests.single;
    expect(req.method, 'GET');
    expect(req.uri.path, '/api/v1/contacts/c1/lists');
    expect(lists.single.name, 'Newsletter');
  });

  test('update omits kept fields and sends explicit nulls for cleared names and locale', () async {
    final repo = repoWith((_) => _contactJson());
    await repo.update(
      'c1',
      firstName: const PatchField<String>.set('Grace'),
      lastName: const PatchField<String>.clear(),
      locale: const PatchField<String>.clear(),
    );

    final req = adapter.requests.single;
    expect(req.method, 'PATCH');
    expect(req.uri.path, '/api/v1/contacts/c1');
    final body = _decode(req.data) as Map<String, Object?>;
    expect(body, {'first_name': 'Grace', 'last_name': null, 'locale': null});
  });

  test('update with every field kept sends an empty object', () async {
    final repo = repoWith((_) => _contactJson());
    await repo.update('c1');
    expect(_decode(adapter.requests.single.data), <String, Object?>{});
  });

  test('update sends the other fields when given', () async {
    final repo = repoWith((_) => _contactJson());
    await repo.update(
      'c1',
      consentSource: 'event',
      consentAt: DateTime.utc(2030, 1, 2, 3, 4, 5),
      status: ContactStatusDto.unsubscribed,
      tags: ['a', 'b'],
      fields: {'plan': 'gold', 'tier': 2},
    );

    final body = _decode(adapter.requests.single.data) as Map<String, Object?>;
    expect(body, {
      'consent_source': 'event',
      'consent_at': '2030-01-02T03:04:05.000Z',
      'status': 'unsubscribed',
      'tags': ['a', 'b'],
      'fields': {'plan': 'gold', 'tier': 2},
    });
  });

  test('allContactLists pages through every page', () async {
    final repo = repoWith((o) {
      expect(o.uri.path, '/api/v1/contact-lists');
      expect(o.uri.queryParameters['page_size'], '100');
      return switch (o.uri.queryParameters['page']) {
        '1' => _page([_listJson(id: 'l1'), _listJson(id: 'l2')], page: 1, pageSize: 100, total: 3),
        '2' => _page([_listJson(id: 'l3')], page: 2, pageSize: 100, total: 3),
        final other => fail('unexpected page $other'),
      };
    });

    final lists = await repo.allContactLists();
    expect(lists.map((l) => l.id), ['l1', 'l2', 'l3']);
    expect(adapter.requests.map((r) => r.uri.queryParameters['page']), ['1', '2']);
  });

  test('membership and suppression calls hit their exact routes', () async {
    final repo = repoWith((_) => null, status: 204);
    await repo.addMember('l1', 'c1');
    await repo.removeMember('l1', 'c1');
    await repo.deleteSuppression('s1');
    expect(
      [for (final r in adapter.requests) '${r.method} ${r.uri.path}'],
      [
        'PUT /api/v1/contact-lists/l1/members/c1',
        'DELETE /api/v1/contact-lists/l1/members/c1',
        'DELETE /api/v1/suppressions/s1',
      ],
    );
  });

  test('contact, list, and suppression routes use the generated endpoints', () async {
    final repo = repoWith((o) {
      if (o.path == '/api/v1/contacts/c1' && o.method == 'GET') return _contactJson();
      if (o.path == '/api/v1/contacts' && o.method == 'POST') return _contactJson(id: 'c9');
      if (o.path == '/api/v1/contacts/c1' && o.method == 'DELETE') return null;
      if (o.path == '/api/v1/contact-lists' && o.method == 'GET') return _page([_listJson()]);
      if (o.path == '/api/v1/contact-lists' && o.method == 'POST') return _listJson(id: 'l9', members: 0);
      if (o.path == '/api/v1/contact-lists/l1' && o.method == 'PATCH') return _listJson(name: 'Renamed');
      if (o.path == '/api/v1/contact-lists/l1' && o.method == 'DELETE') return null;
      if (o.path == '/api/v1/suppressions' && o.method == 'GET') return _page([_suppressionJson()]);
      fail('unexpected ${o.method} ${o.path}');
    });

    await repo.get('c1');
    await repo.create(const CreateContactRequest(email: 'new@example.com', consentSource: 'event'));
    await repo.delete('c1');
    await repo.listContactLists(page: 2, pageSize: 10);
    await repo.createList('Newsletter');
    await repo.renameList('l1', 'Renamed');
    await repo.deleteList('l1');
    await repo.listSuppressions(page: 2, pageSize: 10);

    expect(
      [for (final r in adapter.requests) '${r.method} ${r.uri.path}'],
      [
        'GET /api/v1/contacts/c1',
        'POST /api/v1/contacts',
        'DELETE /api/v1/contacts/c1',
        'GET /api/v1/contact-lists',
        'POST /api/v1/contact-lists',
        'PATCH /api/v1/contact-lists/l1',
        'DELETE /api/v1/contact-lists/l1',
        'GET /api/v1/suppressions',
      ],
    );
    expect(adapter.requests[3].uri.queryParameters, {'page': '2', 'page_size': '10'});
    expect(_decode(adapter.requests[4].data), {'name': 'Newsletter'});
    expect(_decode(adapter.requests[5].data), {'name': 'Renamed'});
    expect(adapter.requests[7].uri.queryParameters, {'page': '2', 'page_size': '10'});
  });
}
