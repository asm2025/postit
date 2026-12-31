import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:postit/data/repositories/posts_repository.dart';
import 'package:postit/state/composer.dart';
import 'package:postit/state/composer_state.dart';
import 'package:postit/state/workspace.dart';

import '../helpers/fake_workspaces.dart';
import '../helpers/scripted_adapter.dart';

Map<String, Object?> _postJson({String id = 'p1', String text = 'Saved', int version = 1}) => {
  'id': id,
  'kind': 'post',
  'text': text,
  'tags': <String>[],
  'media': <Object?>[],
  'targets': ['a1'],
  'overrides': <Object?>[],
  'disclose_ai_generated': false,
  'has_live_history': false,
  'status': 'draft',
  'version': version,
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

  test('loadCount grows on load, reload, and conflict reload, and not on a successful save', () async {
    var version = 1;
    var conflictNext = false;
    final adapter = ScriptedAdapter((o) async {
      final path = o.uri.path;
      if (o.method == 'GET' && path == '/api/v1/posts/p1') {
        return ScriptedAdapter.json(
          200,
          _postJson(text: version == 1 ? 'Saved' : 'Server v$version', version: version),
          headers: {
            'etag': ['"v$version-p1h"'],
          },
        );
      }
      if (o.method == 'POST' && path == '/api/v1/posts') {
        return ScriptedAdapter.json(
          201,
          _postJson(id: 'p9', text: 'Created'),
          headers: {
            'etag': ['"v1-p9h"'],
          },
        );
      }
      if (o.method == 'PATCH' && path == '/api/v1/posts/p1') {
        if (conflictNext) {
          conflictNext = false;
          version++;
          return ScriptedAdapter.json(412, {'code': 'version_conflict'});
        }
        version++;
        return ScriptedAdapter.json(
          200,
          _postJson(text: 'Patched', version: version),
          headers: {
            'etag': ['"v$version-p1h"'],
          },
        );
      }
      return ScriptedAdapter.json(404, {'code': 'not_found'});
    });
    final dio = Dio(BaseOptions(baseUrl: 'https://api.test'))..httpClientAdapter = adapter;
    final container = ProviderContainer(
      retry: (retryCount, error) => null,
      overrides: [
        postsRepositoryProvider.overrideWithValue(PostsRepository(dio)),
        workspacesProvider.overrideWith((ref) async => [ownWorkspace()]),
      ],
    );
    addTearDown(container.dispose);
    final sub = container.listen(composerSessionProvider('t'), (_, _) {});
    addTearDown(sub.close);
    final controller = container.read(composerSessionProvider('t').notifier);
    expect(controller.state.loadCount, 0);

    await controller.load('new');
    expect(controller.state.loadCount, 1);
    controller.dispatch(const SetBase({'text': 'Hello'}));
    expect(await controller.save(), isTrue);
    expect(controller.state.loadCount, 1);

    await controller.load('p1');
    expect(controller.state.loadCount, 2);
    await controller.reload();
    expect(controller.state.loadCount, 3);

    controller.dispatch(const SetBase({'text': 'Mine'}));
    conflictNext = true;
    expect(await controller.save(), isFalse);
    expect(controller.state.state.base.text, 'Server v2');
    expect(controller.state.conflict, isNotNull);
    expect(controller.state.loadCount, 4);
  });
}
