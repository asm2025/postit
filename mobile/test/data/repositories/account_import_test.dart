import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:postit/api/exports.dart';
import 'package:postit/data/repositories/accounts_repository.dart';

import '../../helpers/scripted_adapter.dart';

Map<String, Object?> _importJson() => {
  'id': 'imp1',
  'platform': 'p1',
  'commit': false,
  'status': 'completed',
  'rows_total': 1,
  'rows_done': 1,
  'last_row': 1,
  'last_line': 2,
  'counts': {'ok': 1},
  'rows': [
    {
      'row': 1,
      'line': 2,
      'status': 'ok',
      'account_ids': <String>[],
      'violations': <String>[],
      'display_name_ignored': false,
    },
  ],
};

void main() {
  test('importCsv sends text/csv and decodes 202 AccountImportDto', () async {
    final adapter = ScriptedAdapter((o) async => ScriptedAdapter.json(202, _importJson()));
    final dio = Dio(BaseOptions(baseUrl: 'https://api.test'))..httpClientAdapter = adapter;
    final repo = AccountsRepository(dio);

    final started = await repo.importCsv('p1', 'token,chat\nabc,1', commit: false);

    final req = adapter.requests.single;
    expect(req.method, 'POST');
    expect(req.uri.path, '/api/v1/accounts/import/p1');
    expect(req.uri.queryParameters['commit'], 'false');
    expect(req.headers['content-type'], contains('text/csv'));
    expect(req.data, 'token,chat\nabc,1');
    expect(started.id, 'imp1');
    expect(started.status, ImportStateDto.completed);
    expect(started.rows.single.line, 2);
  });
}
