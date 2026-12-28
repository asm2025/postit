import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:postit/data/repositories/platforms_repository.dart';

import '../../helpers/scripted_adapter.dart';

void main() {
  (PlatformsRepository, ScriptedAdapter) repository(List<ResponseBody Function()> answers) {
    final adapter = ScriptedAdapter((o) async => answers.removeAt(0)());
    final dio = Dio(BaseOptions(baseUrl: 'https://api.test'))..httpClientAdapter = adapter;
    return (PlatformsRepository(dio), adapter);
  }

  ResponseBody png() => ResponseBody.fromBytes(
    [1, 2, 3],
    200,
    headers: {
      Headers.contentTypeHeader: ['image/png'],
    },
  );

  test('an icon that failed to load is asked for again, then cached', () async {
    final (repo, adapter) = repository([
      () => ScriptedAdapter.json(503, {'code': 'unavailable'}),
      png,
    ]);
    expect(await repo.icon('p1'), isNull);
    expect(await repo.icon('p1'), [1, 2, 3]);
    expect(await repo.icon('p1'), [1, 2, 3]);
    expect(adapter.requests, hasLength(2));
  });

  test('a platform without an icon is asked for once', () async {
    final (repo, adapter) = repository([
      () => ScriptedAdapter.json(404, {'code': 'not_found'}),
    ]);
    expect(await repo.icon('p1'), isNull);
    expect(await repo.icon('p1'), isNull);
    expect(adapter.requests, hasLength(1));
  });
}
