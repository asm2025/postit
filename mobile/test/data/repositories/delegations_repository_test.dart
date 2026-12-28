import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:postit/api/exports.dart';
import 'package:postit/data/repositories/delegations_repository.dart';

import '../../helpers/scripted_adapter.dart';

Map<String, Object?> _delegationJson({String id = 'd1'}) => {
  'id': id,
  'owner': {'id': 'o1', 'display_name': 'Olive Owner', 'status': 'active'},
  'delegate': {'id': 'u2', 'display_name': 'Dana Delegate', 'status': 'active'},
  'level': 'edit',
  'all_accounts': true,
  'account_ids': <String>[],
  'created_at': '2026-11-01T10:00:00Z',
  'updated_at': '2026-11-01T10:00:00Z',
};

Object? _decode(Object? data) => data is String ? jsonDecode(data) : data;

void main() {
  late ScriptedAdapter adapter;
  late DelegationsRepository repo;

  setUp(() {
    adapter = ScriptedAdapter((o) async => ScriptedAdapter.json(200, _delegationJson()));
    final dio = Dio(BaseOptions(baseUrl: 'https://api.test'))..httpClientAdapter = adapter;
    repo = DelegationsRepository(dio);
  });

  test('ExpiryPatch keep omits expires_at, clear sends null, set sends UTC ISO 8601', () async {
    final utc = DateTime.utc(2026, 12, 1, 10, 30);
    final cases = <(ExpiryPatch, Map<String, Object?>)>[
      (const ExpiryPatch.keep(), {'level': 'edit'}),
      (const ExpiryPatch.clear(), {'level': 'edit', 'expires_at': null}),
      (ExpiryPatch.set(utc), {'level': 'edit', 'expires_at': utc.toIso8601String()}),
    ];
    for (final (patch, expected) in cases) {
      await repo.change('d1', level: LevelDto.edit, expiresAt: patch);
      final req = adapter.requests.last;
      expect(req.method, 'PATCH');
      expect(req.uri.path, '/api/v1/delegations/d1');
      expect(_decode(req.data), expected, reason: patch.runtimeType.toString());
    }
  });

  test('AccountLimitPatch keep sends neither key, all sends only all_accounts, only sends account_ids', () async {
    final cases = <(AccountLimitPatch, Map<String, Object?>)>[
      (const AccountLimitPatch.keep(), {'level': 'edit'}),
      (const AccountLimitPatch.all(), {'level': 'edit', 'all_accounts': true}),
      (const AccountLimitPatch.only([]), {'level': 'edit', 'account_ids': <Object?>[]}),
      (
        const AccountLimitPatch.only(['a1']),
        {
          'level': 'edit',
          'account_ids': ['a1'],
        },
      ),
    ];
    for (final (patch, expected) in cases) {
      await repo.change('d1', level: LevelDto.edit, accounts: patch);
      expect(_decode(adapter.requests.last.data), expected, reason: patch.runtimeType.toString());
    }
  });

  test('change with every patch kept sends an empty object', () async {
    await repo.change('d1');
    expect(_decode(adapter.requests.last.data), <String, Object?>{});
  });
}
