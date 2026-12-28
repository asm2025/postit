import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:postit/data/auth/session_manager.dart';
import 'package:postit/data/config/app_config.dart';
import 'package:postit/data/repositories/preferences_repository.dart';
import 'package:postit/state/providers.dart';
import 'package:postit/state/workspace.dart';

import '../helpers/fake_workspaces.dart';
import '../helpers/fakes.dart';
import '../helpers/scripted_adapter.dart';

/// Runs the API client against the real provider graph. `workspacesProvider` and `meProvider`
/// load through that client, so overriding them would hide a dependency cycle.
void main() {
  Future<(ProviderContainer, ScriptedAdapter)> signedIn(Future<ResponseBody> Function(RequestOptions) respond) async {
    final manager = SessionManager(client: FakeAuthClient(), store: MemoryStore(), revoke: (_) async {});
    await manager.signIn();
    final c = ProviderContainer(
      retry: (retryCount, error) => null,
      overrides: [
        appConfigProvider.overrideWithValue(AppConfig.parse(apiBaseUrl: 'https://api.test', env: 'development')),
        preferencesProvider.overrideWithValue(PreferencesRepository(null)),
        sessionManagerProvider.overrideWith((ref) async => manager),
      ],
    );
    addTearDown(c.dispose);
    await c.read(sessionManagerProvider.future);
    final adapter = ScriptedAdapter(respond);
    c.read(apiDioProvider).httpClientAdapter = adapter;
    return (c, adapter);
  }

  final workspaces = [ownWorkspace().toJson(), delegatedWorkspace('A').toJson()];

  test('a workspace route is sent while the workspace list is loaded', () async {
    final (c, adapter) = await signedIn(
      (o) async => ScriptedAdapter.json(200, o.path.endsWith('/me/workspaces') ? workspaces : {'ok': true}),
    );
    c.listen(workspaceAccessProvider, (_, _) {});
    await c.read(workspacesProvider.future);
    final dio = c.read(apiDioProvider);

    await dio.get<Object?>('/api/v1/accounts');
    expect(adapter.requests.last.path, '/api/v1/accounts');
    expect(adapter.requests.last.headers.containsKey('X-Postit-Act-As'), isFalse);

    c.read(activeWorkspaceOwnerIdProvider.notifier).switchTo('A');
    await c.read(workspacesProvider.future);
    await dio.get<Object?>('/api/v1/accounts');
    expect(adapter.requests.last.headers['X-Postit-Act-As'], 'A');
  });

  test('delegation_invalid returns to the own workspace and reloads the list', () async {
    final (c, adapter) = await signedIn(
      (o) async => o.path.endsWith('/me/workspaces')
          ? ScriptedAdapter.json(200, workspaces)
          : ScriptedAdapter.json(403, {'code': 'delegation_invalid'}),
    );
    c.listen(workspacesProvider, (_, _) {});
    c.read(activeWorkspaceOwnerIdProvider.notifier).switchTo('A');
    await c.read(workspacesProvider.future);
    int loads() => adapter.requests.where((r) => r.path.endsWith('/me/workspaces')).length;
    final before = loads();

    await expectLater(
      c.read(apiDioProvider).get<Object?>('/api/v1/accounts'),
      throwsA(isA<DioException>().having((e) => e.response?.statusCode, 'status', 403)),
    );
    expect(c.read(activeWorkspaceOwnerIdProvider), isNull);
    expect(c.read(workspaceNoticeProvider), isTrue);
    await c.read(workspacesProvider.future);
    expect(loads(), before + 1);
  });

  test('a forbidden answer keeps its error and loads the user again', () async {
    final (c, adapter) = await signedIn((o) async => ScriptedAdapter.json(403, {'code': 'forbidden'}));
    c.listen(meProvider, (_, _) {});
    await expectLater(c.read(meProvider.future), throwsA(anything));
    int loads() => adapter.requests.where((r) => r.path.endsWith('/api/v1/me')).length;
    final before = loads();

    await expectLater(
      c.read(apiDioProvider).get<Object?>('/api/v1/users'),
      throwsA(isA<DioException>().having((e) => e.response?.statusCode, 'status', 403)),
    );
    await expectLater(c.read(meProvider.future), throwsA(anything));
    expect(loads(), before + 1);
  });
}
