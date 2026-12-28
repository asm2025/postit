import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:postit/api/exports.dart';
import 'package:postit/data/auth/session_manager.dart';
import 'package:postit/data/config/app_config.dart';
import 'package:postit/data/repositories/preferences_repository.dart';
import 'package:postit/state/providers.dart';
import 'package:postit/state/workspace.dart';

import '../helpers/fake_workspaces.dart';
import '../helpers/fakes.dart';
import '../helpers/scripted_adapter.dart';

void main() {
  ProviderContainer container(List<WorkspaceDto> workspaces) {
    final c = ProviderContainer(
      retry: (retryCount, error) => null,
      overrides: [workspacesProvider.overrideWith((ref) async => workspaces)],
    );
    addTearDown(c.dispose);
    return c;
  }

  test('own workspace is full owner access', () async {
    final c = container([ownWorkspace()]);
    await c.read(workspacesProvider.future);
    final access = c.read(workspaceAccessProvider);
    expect(access.own, isTrue);
    expect(access.level, AccessLevel.owner);
    for (final level in DelegatedLevel.values) {
      expect(access.atLeast(level), isTrue);
    }
    expect(access.inLimit('anything'), isTrue);
  });

  test('delegated access follows the workspace row, level, and account limit', () async {
    final c = container([
      ownWorkspace(),
      delegatedWorkspace('viewer', level: 'view'),
      delegatedWorkspace('editor', level: 'edit', allAccounts: false, accountIds: ['acc1']),
      delegatedWorkspace('publisher', level: 'publish', allAccounts: true),
    ]);
    await c.read(workspacesProvider.future);
    final notifier = c.read(activeWorkspaceOwnerIdProvider.notifier);

    notifier.switchTo('viewer');
    var access = c.read(workspaceAccessProvider);
    expect(access.own, isFalse);
    expect(access.level, AccessLevel.view);
    expect(access.atLeast(DelegatedLevel.view), isTrue);
    expect(access.atLeast(DelegatedLevel.edit), isFalse);
    expect(access.atLeast(DelegatedLevel.publish), isFalse);
    expect(access.inLimit('acc1'), isTrue);

    notifier.switchTo('editor');
    access = c.read(workspaceAccessProvider);
    expect(access.level, AccessLevel.edit);
    expect(access.atLeast(DelegatedLevel.view), isTrue);
    expect(access.atLeast(DelegatedLevel.edit), isTrue);
    expect(access.atLeast(DelegatedLevel.publish), isFalse);
    expect(access.inLimit('acc1'), isTrue);
    expect(access.inLimit('acc2'), isFalse);

    notifier.switchTo('publisher');
    access = c.read(workspaceAccessProvider);
    expect(access.level, AccessLevel.publish);
    expect(access.atLeast(DelegatedLevel.publish), isTrue);
    expect(access.inLimit('acc2'), isTrue);
  });

  test('an owner whose workspace row is not loaded gets view access with no accounts in limit', () async {
    final c = container([ownWorkspace(), delegatedWorkspace('A')]);
    await c.read(workspacesProvider.future);
    c.read(activeWorkspaceOwnerIdProvider.notifier).switchTo('missing');
    final access = c.read(workspaceAccessProvider);
    expect(access.own, isFalse);
    expect(access.level, AccessLevel.view);
    expect(access.atLeast(DelegatedLevel.view), isTrue);
    expect(access.atLeast(DelegatedLevel.edit), isFalse);
    expect(access.inLimit('acc1'), isFalse);
  });

  test('switching A -> B -> A disposes workspace-scoped providers and ignores late responses', () async {
    final events = <String>[];
    final late = Completer<String>();
    final scoped = FutureProvider.autoDispose.family<String, String>((ref, tag) {
      final owner = ref.watch(activeWorkspaceOwnerIdProvider) ?? 'own';
      events.add('start $owner');
      ref.onDispose(() => events.add('dispose $owner'));
      return owner == 'A' ? late.future : Future.value('$owner:$tag');
    });
    final c = ProviderContainer(
      retry: (retryCount, error) => null,
      overrides: [
        workspacesProvider.overrideWith(
          (ref) async => [ownWorkspace(), delegatedWorkspace('A'), delegatedWorkspace('B')],
        ),
      ],
    );
    addTearDown(c.dispose);
    final sub = c.listen(scoped('x'), (previous, next) {});
    addTearDown(sub.close);

    expect(await c.read(scoped('x').future), 'own:x');
    final notifier = c.read(activeWorkspaceOwnerIdProvider.notifier);

    notifier.switchTo('A');
    await Future<void>.delayed(Duration.zero);
    expect(c.read(scoped('x')).isLoading, isTrue);

    notifier.switchTo('B');
    expect(await c.read(scoped('x').future), 'B:x');
    expect(events, contains('dispose A'));

    late.complete('A-late');
    await Future<void>.delayed(Duration.zero);
    expect(c.read(scoped('x')).value, 'B:x');

    notifier.switchTo('A');
    expect(await c.read(scoped('x').future), 'A-late');
    expect(events.where((e) => e == 'start A'), hasLength(2));
    expect(events, contains('dispose B'));
  });

  test('403 delegation_invalid resets to own workspace once without retrying', () async {
    final config = AppConfig.parse(apiBaseUrl: 'https://api.test', env: 'development');
    final manager = SessionManager(client: FakeAuthClient(), store: MemoryStore(), revoke: (_) async {});
    await manager.signIn();
    final c = ProviderContainer(
      retry: (retryCount, error) => null,
      overrides: [
        appConfigProvider.overrideWithValue(config),
        preferencesProvider.overrideWithValue(PreferencesRepository(null)),
        sessionStoreProvider.overrideWithValue(MemoryStore()),
        sessionManagerProvider.overrideWith((ref) async => manager),
        workspacesProvider.overrideWith((ref) async => [ownWorkspace(), delegatedWorkspace('A')]),
      ],
    );
    addTearDown(c.dispose);
    await c.read(sessionManagerProvider.future);
    await c.read(workspacesProvider.future);
    c.read(activeWorkspaceOwnerIdProvider.notifier).switchTo('A');
    final dio = c.read(apiDioProvider);
    final adapter = ScriptedAdapter((o) async => ScriptedAdapter.json(403, {'code': 'delegation_invalid'}));
    dio.httpClientAdapter = adapter;

    await expectLater(dio.get<Object?>('/api/v1/accounts'), throwsA(isA<DioException>()));
    expect(adapter.requests, hasLength(1));
    expect(adapter.requests.single.headers['X-Postit-Act-As'], 'A');
    expect(c.read(activeWorkspaceOwnerIdProvider), isNull);
    expect(c.read(workspaceNoticeProvider), isTrue);

    // Two requests in flight on the same workspace reset once and neither is retried.
    c.read(activeWorkspaceOwnerIdProvider.notifier).switchTo('A');
    c.read(workspaceNoticeProvider.notifier).dismiss();
    Future<String> call() => dio.get<Object?>('/api/v1/accounts').then((_) => 'ok', onError: (_) => 'error');
    expect(await Future.wait([call(), call()]), ['error', 'error']);
    expect(adapter.requests, hasLength(3));
    expect(c.read(activeWorkspaceOwnerIdProvider), isNull);
    expect(c.read(workspaceNoticeProvider), isTrue);
  });

  test('opening a workspace granted after launch reloads the list and does not bounce back', () async {
    var granted = false;
    final c = ProviderContainer(
      retry: (retryCount, error) => null,
      overrides: [
        workspacesProvider.overrideWith(
          (ref) async => [ownWorkspace(), if (granted) delegatedWorkspace('A', level: 'publish')],
        ),
      ],
    );
    addTearDown(c.dispose);
    c.listen(workspaceAccessProvider, (_, _) {});
    await c.read(workspacesProvider.future);

    granted = true;
    c.read(activeWorkspaceOwnerIdProvider.notifier).switchTo('A');
    await c.read(workspacesProvider.future);
    await Future<void>.delayed(Duration.zero);

    expect(c.read(activeWorkspaceOwnerIdProvider), 'A');
    expect(c.read(workspaceNoticeProvider), isFalse);
    expect(c.read(workspaceAccessProvider).level, AccessLevel.publish);
  });

  test('reloading an unchanged workspace list does not rebuild what depends on access', () async {
    final c = container([
      ownWorkspace(),
      delegatedWorkspace('A', level: 'edit', allAccounts: false, accountIds: ['acc1']),
    ]);
    await c.read(workspacesProvider.future);
    c.read(activeWorkspaceOwnerIdProvider.notifier).switchTo('A');
    await c.read(workspacesProvider.future);
    var changes = 0;
    c.listen(workspaceAccessProvider, (_, _) => changes++);

    c.invalidate(workspacesProvider);
    await c.read(workspacesProvider.future);
    await Future<void>.delayed(Duration.zero);
    expect(changes, 0);
  });
}
