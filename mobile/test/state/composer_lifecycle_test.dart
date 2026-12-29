import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:postit/data/repositories/posts_repository.dart';
import 'package:postit/state/composer.dart';
import 'package:postit/state/workspace.dart';

import '../helpers/fake_workspaces.dart';
import '../helpers/scripted_adapter.dart';

Map<String, Object?> _postJson() => {
  'id': 'p1',
  'kind': 'post',
  'text': 'Saved',
  'tags': <String>[],
  'media': <Object?>[],
  'targets': ['a1'],
  'overrides': <Object?>[],
  'disclose_ai_generated': false,
  'has_live_history': false,
  'status': 'draft',
  'version': 1,
  'created_at': '2026-12-29T09:00:00Z',
  'updated_at': '2026-12-29T09:00:00Z',
  'last_published': <Object?>[],
};

void main() {
  test('disposing the composer while a load is in flight does not throw', () async {
    final gate = Completer<ResponseBody>();
    final dio = Dio(BaseOptions(baseUrl: 'https://api.test'))..httpClientAdapter = ScriptedAdapter((o) => gate.future);
    final container = ProviderContainer(
      retry: (retryCount, error) => null,
      overrides: [
        postsRepositoryProvider.overrideWithValue(PostsRepository(dio)),
        workspacesProvider.overrideWith((ref) async => [ownWorkspace()]),
      ],
    );
    final sub = container.listen(composerSessionProvider('t'), (_, _) {});
    final load = container.read(composerSessionProvider('t').notifier).load('p1');
    await Future<void>.delayed(Duration.zero);
    sub.close();
    container.dispose();
    gate.complete(
      ScriptedAdapter.json(
        200,
        _postJson(),
        headers: {
          'etag': ['"v1-p1h"'],
        },
      ),
    );
    await expectLater(load, completes);
  });
}
