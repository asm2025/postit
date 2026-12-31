import 'dart:convert';

import 'package:dio/dio.dart';

import 'scripted_adapter.dart';

/// A contact in the shape the API returns.
Map<String, Object?> contactJson({
  String id = 'c1',
  String email = 'ada@example.com',
  String status = 'subscribed',
  String? firstName = 'Ada',
  String? lastName = 'Lovelace',
  String? locale = 'en-US',
  List<String> tags = const ['vip'],
  Map<String, Object?> fields = const {},
  String? consentSource = 'signup form',
  String? consentAt = '2030-01-01T00:00:00Z',
}) => {
  'id': id,
  'email': email,
  'first_name': firstName,
  'last_name': lastName,
  'locale': locale,
  'status': status,
  'status_changed_at': '2030-01-01T00:00:00Z',
  'tags': tags,
  'fields': fields,
  'consent_source': consentSource,
  'consent_at': consentAt,
  'created_at': '2030-01-01T00:00:00Z',
  'updated_at': '2030-01-02T00:00:00Z',
};

Map<String, Object?> contactListJson({String id = 'l1', String name = 'Newsletter', int members = 3}) => {
  'id': id,
  'name': name,
  'members': members,
  'created_at': '2030-01-01T00:00:00Z',
  'updated_at': '2030-01-02T00:00:00Z',
};

Map<String, Object?> suppressionJson({
  String id = 's1',
  String reason = 'bounced',
  String? email = 'bounce@example.com',
  String? contactId = 'c2',
  String at = '2030-02-01T00:00:00Z',
}) => {'id': id, 'reason': reason, 'email': email, 'contact_id': contactId, 'at': at};

ResponseBody _noContent() => ResponseBody.fromString('', 204);

/// A scripted contacts backend holding mutable state and recording every call, like the web
/// `mockContacts`. Errors can be injected through [override].
class ContactsServer {
  ContactsServer({
    List<Map<String, Object?>>? contacts,
    List<Map<String, Object?>>? lists,
    Map<String, List<String>>? members,
    List<Map<String, Object?>>? suppressions,
  }) : contacts = [...?contacts],
       lists = [...?lists],
       members = {
         for (final entry in (members ?? const <String, List<String>>{}).entries) entry.key: [...entry.value],
       },
       suppressions = [...?suppressions];

  final List<Map<String, Object?>> contacts;
  final List<Map<String, Object?>> lists;
  final Map<String, List<String>> members;
  final List<Map<String, Object?>> suppressions;

  final contactQueries = <Map<String, String>>[];
  final contactGets = <String>[];
  final listsOfCalls = <String>[];
  final contactCreates = <Map<String, Object?>>[];
  final contactPatches = <({String id, Map<String, Object?> body})>[];
  final deletedContacts = <String>[];
  final listContactListsQueries = <Map<String, String>>[];
  final listCreates = <Map<String, Object?>>[];
  final listPatches = <({String id, Map<String, Object?> body})>[];
  final listDeletes = <String>[];
  final added = <String>[];
  final removed = <String>[];
  final suppressionQueries = <Map<String, String>>[];
  final deletedSuppressions = <String>[];

  /// Answers a request first; returning null falls through to the built-in behavior.
  Future<ResponseBody?> Function(RequestOptions o)? override;

  int _contactSeq = 0;
  int _listSeq = 0;

  int get allListQueries => listContactListsQueries.where((q) => q['page_size'] == '100').length;

  Map<String, Object?> _body(RequestOptions o) {
    final raw = o.data is String ? jsonDecode(o.data as String) : o.data;
    return Map<String, Object?>.from(raw as Map);
  }

  ResponseBody _paged(List<Map<String, Object?>> all, Map<String, String> query) {
    final page = int.tryParse(query['page'] ?? '1') ?? 1;
    final size = int.tryParse(query['page_size'] ?? '20') ?? 20;
    final start = (page - 1) * size;
    final end = (start + size).clamp(start, all.length);
    final slice = start >= all.length ? <Map<String, Object?>>[] : all.sublist(start, end);
    return ScriptedAdapter.json(200, {'data': slice, 'page': page, 'page_size': size, 'total': all.length});
  }

  List<Map<String, Object?>> _filteredContacts(Map<String, String> query) {
    final q = query['q']?.toLowerCase();
    final listId = query['list_id'];
    final tag = query['tag'];
    final status = query['status'];
    return [
      for (final c in contacts)
        if ((q == null ||
                (c['email'] as String).toLowerCase().contains(q) ||
                '${c['first_name'] ?? ''} ${c['last_name'] ?? ''}'.toLowerCase().contains(q)) &&
            (listId == null || (members[listId] ?? const []).contains(c['id'])) &&
            (tag == null || ((c['tags'] as List?) ?? const []).contains(tag)) &&
            (status == null || c['status'] == status))
          c,
    ];
  }

  Future<ResponseBody> handle(RequestOptions o) async {
    final injected = await override?.call(o);
    if (injected != null) return injected;
    final segs = o.uri.pathSegments;
    final query = o.uri.queryParameters;
    if (segs.length < 3 || segs[0] != 'api' || segs[1] != 'v1') {
      return ScriptedAdapter.json(404, {'code': 'not_found'});
    }
    final resource = segs[2];
    if (resource == 'contacts') {
      if (segs.length == 3) {
        if (o.method == 'GET') {
          contactQueries.add(Map.of(query));
          return _paged(_filteredContacts(query), query);
        }
        if (o.method == 'POST') {
          final body = _body(o);
          contactCreates.add(body);
          final created = contactJson(
            id: 'new${++_contactSeq == 1 ? '' : _contactSeq}',
            email: body['email']! as String,
            firstName: body['first_name'] as String?,
            lastName: body['last_name'] as String?,
            locale: body['locale'] as String?,
            tags: ((body['tags'] as List?) ?? const []).cast<String>(),
            fields: Map<String, Object?>.from((body['fields'] as Map?) ?? const {}),
            consentSource: body['consent_source'] as String?,
            consentAt: body['consent_at'] as String? ?? '2030-01-01T00:00:00Z',
          );
          contacts.add(created);
          return ScriptedAdapter.json(201, created);
        }
      }
      if (segs.length == 4) {
        final id = segs[3];
        if (o.method == 'GET') {
          contactGets.add(id);
          final found = contacts.where((c) => c['id'] == id).firstOrNull;
          return found == null ? ScriptedAdapter.json(404, {'code': 'not_found'}) : ScriptedAdapter.json(200, found);
        }
        if (o.method == 'PATCH') {
          final body = _body(o);
          contactPatches.add((id: id, body: body));
          final found = contacts.where((c) => c['id'] == id).firstOrNull;
          if (found == null) return ScriptedAdapter.json(404, {'code': 'not_found'});
          found.addAll(body);
          return ScriptedAdapter.json(200, found);
        }
        if (o.method == 'DELETE') {
          deletedContacts.add(id);
          contacts.removeWhere((c) => c['id'] == id);
          return _noContent();
        }
      }
      if (segs.length == 5 && segs[4] == 'lists' && o.method == 'GET') {
        final id = segs[3];
        listsOfCalls.add(id);
        return ScriptedAdapter.json(200, [
          for (final list in lists)
            if ((members[list['id']] ?? const []).contains(id)) list,
        ]);
      }
    }
    if (resource == 'contact-lists') {
      if (segs.length == 3) {
        if (o.method == 'GET') {
          listContactListsQueries.add(Map.of(query));
          return _paged(lists, query);
        }
        if (o.method == 'POST') {
          final body = _body(o);
          listCreates.add(body);
          final made = contactListJson(id: 'created${++_listSeq}', name: body['name'] as String, members: 0);
          lists.add(made);
          return ScriptedAdapter.json(201, made);
        }
      }
      if (segs.length == 4) {
        final id = segs[3];
        if (o.method == 'PATCH') {
          final body = _body(o);
          listPatches.add((id: id, body: body));
          final found = lists.where((l) => l['id'] == id).firstOrNull;
          if (found == null) return ScriptedAdapter.json(404, {'code': 'not_found'});
          found.addAll(body);
          return ScriptedAdapter.json(200, found);
        }
        if (o.method == 'DELETE') {
          listDeletes.add(id);
          lists.removeWhere((l) => l['id'] == id);
          members.remove(id);
          return _noContent();
        }
      }
      if (segs.length == 6 && segs[4] == 'members') {
        final listId = segs[3];
        final contactId = segs[5];
        if (o.method == 'PUT') {
          added.add('$listId:$contactId');
          (members[listId] ??= []).add(contactId);
          return _noContent();
        }
        if (o.method == 'DELETE') {
          removed.add('$listId:$contactId');
          members[listId]?.remove(contactId);
          return _noContent();
        }
      }
    }
    if (resource == 'suppressions') {
      if (segs.length == 3 && o.method == 'GET') {
        suppressionQueries.add(Map.of(query));
        return _paged(suppressions, query);
      }
      if (segs.length == 4 && o.method == 'DELETE') {
        final id = segs[3];
        deletedSuppressions.add(id);
        suppressions.removeWhere((s) => s['id'] == id);
        return _noContent();
      }
    }
    return ScriptedAdapter.json(404, {'code': 'not_found'});
  }
}

/// Whether a patch or create request carried a field by name.
