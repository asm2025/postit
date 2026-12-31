import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:postit/api/exports.dart';
import 'package:postit/data/auth/session_manager.dart';
import 'package:postit/data/http/api_error.dart';
import 'package:postit/data/repositories/ai_repository.dart';
import 'package:postit/state/ai.dart';
import 'package:postit/state/providers.dart';
import 'package:postit/state/workspace.dart';

import '../helpers/ai_harness.dart';
import '../helpers/fake_workspaces.dart';
import '../helpers/scripted_adapter.dart';

Map<String, Object?> _presetJson() => {
  'available': true,
  'base_url': 'https://ai.test/v1',
  'guide_url': 'https://ai.test/keys',
  'key': 'acme',
  'local': false,
  'name': 'Acme AI',
  'protocol': 'openai-compatible',
  'subscription_note': false,
};

Map<String, Object?> _ownerProviderJson() => {
  'view': 'owner',
  'id': 'p1',
  'name': 'My AI',
  'preset': 'acme',
  'is_default': true,
  'lists_models': true,
  'models': <Object?>[],
  'has_key': true,
  'header_names': <Object?>[],
  'protocol': 'openai-compatible',
};

Dio _dio(ScriptedAdapter adapter) => Dio(BaseOptions(baseUrl: 'https://api.test'))..httpClientAdapter = adapter;

ProviderContainer _container(Dio dio, {List<WorkspaceDto> workspaces = const []}) {
  final c = ProviderContainer(
    retry: (retryCount, error) => null,
    overrides: [
      sessionStateProvider.overrideWithValue(const SessionState.signedIn()),
      activeServerUrlProvider.overrideWith((ref) => Uri.parse('https://api.test')),
      apiDioProvider.overrideWithValue(dio),
      workspacesProvider.overrideWith((ref) async => workspaces),
    ],
  );
  addTearDown(c.dispose);
  return c;
}

void main() {
  test('aiAvailableProvider is false on 404, true on 200, and null on 500 or loading', () async {
    final notFound = _container(_dio(ScriptedAdapter((_) async => ScriptedAdapter.json(404, {}))));
    expect(await notFound.read(aiPresetsProvider.future), isNull);
    expect(notFound.read(aiAvailableProvider), isFalse);

    final ok = _container(_dio(ScriptedAdapter((_) async => ScriptedAdapter.json(200, [_presetJson()]))));
    expect(await ok.read(aiPresetsProvider.future), isNotNull);
    expect(ok.read(aiAvailableProvider), isTrue);

    final failed = _container(_dio(ScriptedAdapter((_) async => ScriptedAdapter.json(500, {}))));
    await expectLater(failed.read(aiPresetsProvider.future), throwsA(isA<ApiError>()));
    expect(failed.read(aiAvailableProvider), isNull);

    final completer = Completer<ResponseBody>();
    final loading = _container(_dio(ScriptedAdapter((_) => completer.future)));
    final subPresets = loading.listen(aiPresetsProvider, (_, _) {});
    addTearDown(subPresets.close);
    final subAvailable = loading.listen(aiAvailableProvider, (_, _) {});
    addTearDown(subAvailable.close);
    await Future<void>.delayed(Duration.zero);
    expect(loading.read(aiPresetsProvider).isLoading, isTrue);
    expect(loading.read(aiAvailableProvider), isNull);
    completer.complete(ScriptedAdapter.json(200, [_presetJson()]));
    await loading.read(aiPresetsProvider.future);
    expect(loading.read(aiAvailableProvider), isTrue);
  });

  test('aiPresetsProvider survives a workspace switch without refetching', () async {
    final adapter = ScriptedAdapter((_) async => ScriptedAdapter.json(200, [_presetJson()]));
    final c = _container(_dio(adapter), workspaces: [ownWorkspace(), delegatedWorkspace('other')]);
    await c.read(workspacesProvider.future);
    await c.read(aiPresetsProvider.future);
    expect(adapter.requests, hasLength(1));

    c.read(activeWorkspaceOwnerIdProvider.notifier).switchTo('other');
    await Future<void>.delayed(Duration.zero);
    await c.read(aiPresetsProvider.future);
    expect(adapter.requests, hasLength(1));
  });

  test('loadMore does not append a stale page after a refresh', () async {
    final repo = FakeAiRepository(generations: [for (var i = 1; i <= 25; i++) aiGeneration(id: 'g$i')])
      ..generationsPage2Gate = Completer<void>();
    final c = ProviderContainer(
      retry: (retryCount, error) => null,
      overrides: [
        aiRepositoryProvider.overrideWithValue(repo),
        workspacesProvider.overrideWith((ref) async => [ownWorkspace()]),
      ],
    );
    addTearDown(c.dispose);
    final sub = c.listen(aiGenerationsProvider, (_, _) {});
    addTearDown(sub.close);
    final first = await c.read(aiGenerationsProvider.future);
    expect(first.items, hasLength(20));

    final more = c.read(aiGenerationsProvider.notifier).loadMore();
    await Future<void>.delayed(Duration.zero);
    repo.generations = [aiGeneration(id: 'fresh')];
    await c.read(aiGenerationsProvider.notifier).refresh();
    expect(c.read(aiGenerationsProvider).value!.items.map((g) => g.id), ['fresh']);

    repo.generationsPage2Gate!.complete();
    await more;
    await Future<void>.delayed(Duration.zero);
    expect(c.read(aiGenerationsProvider).value!.items.map((g) => g.id), ['fresh']);
  });

  test('loadMore does nothing while a refresh runs', () async {
    final repo = FakeAiRepository(generations: [for (var i = 1; i <= 45; i++) aiGeneration(id: 'g$i')]);
    final c = ProviderContainer(
      retry: (retryCount, error) => null,
      overrides: [
        aiRepositoryProvider.overrideWithValue(repo),
        workspacesProvider.overrideWith((ref) async => [ownWorkspace()]),
      ],
    );
    addTearDown(c.dispose);
    final sub = c.listen(aiGenerationsProvider, (_, _) {});
    addTearDown(sub.close);
    await c.read(aiGenerationsProvider.future);
    final notifier = c.read(aiGenerationsProvider.notifier);
    await notifier.loadMore();
    expect(repo.generationCalls.map((call) => call.page), [1, 2]);

    final refreshing = notifier.refresh();
    c.read(aiGenerationsProvider);
    await notifier.loadMore();
    await refreshing;
    expect(repo.generationCalls.map((call) => call.page), [1, 2, 1]);
    expect(c.read(aiGenerationsProvider).value!.items, hasLength(20));

    await notifier.loadMore();
    expect(repo.generationCalls.last.page, 2);
    expect(c.read(aiGenerationsProvider).value!.items.map((g) => g.id).toSet(), hasLength(40));
  });

  test('aiProvidersProvider reloads on a workspace switch', () async {
    final adapter = ScriptedAdapter((_) async => ScriptedAdapter.json(200, [_ownerProviderJson()]));
    final c = _container(
      _dio(adapter),
      workspaces: [
        ownWorkspace(),
        delegatedWorkspace('other', level: 'edit'),
      ],
    );
    await c.read(workspacesProvider.future);
    final sub = c.listen(aiProvidersProvider, (_, _) {});
    addTearDown(sub.close);
    final own = await c.read(aiProvidersProvider.future);
    expect(own.single.name, 'My AI');
    expect(adapter.requests, hasLength(1));

    c.read(activeWorkspaceOwnerIdProvider.notifier).switchTo('other');
    await Future<void>.delayed(Duration.zero);
    final delegated = await c.read(aiProvidersProvider.future);
    expect(delegated.single.id, 'p1');
    expect(adapter.requests, hasLength(2));
  });
}
