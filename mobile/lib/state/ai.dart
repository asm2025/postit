import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:postit/api/exports.dart';
import 'package:postit/data/auth/session_manager.dart';
import 'package:postit/data/repositories/ai_repository.dart';
import 'package:postit/state/providers.dart';
import 'package:postit/state/workspace.dart';

/// Workspace-scoped AI calls. `aiPresetsProvider` uses its own repository over [apiDioProvider],
/// since `/ai/presets` is the same in every workspace and sent without act-as.
final aiRepositoryProvider = Provider<AiRepository>((ref) {
  ref.watch(activeWorkspaceOwnerIdProvider);
  return AiRepository(ref.watch(apiDioProvider));
});

/// The preset catalog, or null when the server was built without AI (`404`).
final aiPresetsProvider = FutureProvider<List<AiPresetDto>?>((ref) async {
  final status = ref.watch(sessionStateProvider.select((s) => s.status));
  if (status != SessionStatus.signedIn) return null;
  ref.watch(activeServerUrlProvider);
  return AiRepository(ref.watch(apiDioProvider)).listPresets();
});

/// Whether this server has AI at all: false on `404`, true once the catalog loads, and null
/// while it loads or after any other error. Every piece of AI UI waits for true.
final aiAvailableProvider = Provider<bool?>((ref) {
  return switch (ref.watch(aiPresetsProvider)) {
    AsyncData(:final value) => value != null,
    _ => null,
  };
});

final aiProvidersProvider = FutureProvider.autoDispose<List<AiProviderDto>>((ref) {
  ref.watch(activeWorkspaceOwnerIdProvider);
  return ref.watch(aiRepositoryProvider).listProviders();
});

final aiProviderDetailProvider = FutureProvider.autoDispose.family<AiProviderDto, String>((ref, id) {
  ref.watch(activeWorkspaceOwnerIdProvider);
  return ref.watch(aiRepositoryProvider).getProvider(id);
});

/// A provider's live model list. Each load charges the AI bucket, so it stays alive for ten
/// minutes without refetching; the timer only closes the link, never invalidates it.
final aiModelsProvider = FutureProvider.autoDispose.family<AiModelListDto, String>((ref, id) async {
  ref.watch(activeWorkspaceOwnerIdProvider);
  final link = ref.keepAlive();
  final timer = Timer(const Duration(minutes: 10), link.close);
  ref.onDispose(timer.cancel);
  return ref.watch(aiRepositoryProvider).listModels(id);
});

class AiGenerations {
  const AiGenerations({required this.items, required this.total});
  final List<AiGenerationDto> items;
  final int total;
}

class AiGenerationsNotifier extends AsyncNotifier<AiGenerations> {
  static const _pageSize = 20;
  int _page = 1;
  bool _loadingMore = false;
  int _epoch = 0;

  @override
  Future<AiGenerations> build() async {
    ref.watch(activeWorkspaceOwnerIdProvider);
    _epoch++;
    final first = await ref.watch(aiRepositoryProvider).listGenerations(page: 1, pageSize: _pageSize);
    _page = 1;
    _loadingMore = false;
    return AiGenerations(items: first.data, total: first.total);
  }

  Future<void> refresh() async {
    ref.invalidateSelf();
    await future;
  }

  Future<void> loadMore() async {
    if (_loadingMore) return;
    final current = state.value;
    if (current == null || current.items.length >= current.total) return;
    _loadingMore = true;
    final epoch = _epoch;
    try {
      final next = await ref.read(aiRepositoryProvider).listGenerations(page: _page + 1, pageSize: _pageSize);
      if (!ref.mounted || epoch != _epoch) return;
      _page++;
      state = AsyncData(AiGenerations(items: [...current.items, ...next.data], total: next.total));
    } on Object {
      // Keep the current page; the next scroll tries again.
    } finally {
      _loadingMore = false;
    }
  }
}

final aiGenerationsProvider = AsyncNotifierProvider.autoDispose<AiGenerationsNotifier, AiGenerations>(
  AiGenerationsNotifier.new,
);
