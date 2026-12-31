import 'dart:async';

import 'package:flutter/widgets.dart';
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

/// Asks for the preset catalog again after a failed request. AI links stay hidden while it is
/// failed, so the user has no Retry to tap.
void retryFailedAiPresets(WidgetRef ref) {
  if (ref.read(aiPresetsProvider).hasError) ref.invalidate(aiPresetsProvider);
}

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

/// Loads the AI providers again after this frame, keeping the loaded ones meanwhile. Home's setup
/// checklist keeps them for the whole session, so a page that offers them asks again when it
/// opens: one may have been added or removed elsewhere since, such as on the web.
void refreshAiProvidersOnOpen(WidgetRef ref) {
  WidgetsBinding.instance.addPostFrameCallback((_) {
    if (!ref.context.mounted || !ref.read(aiProvidersProvider.exists)) return;
    if (ref.read(aiProvidersProvider).hasValue) ref.invalidate(aiProvidersProvider);
  });
}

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
  const AiGenerations({required this.items, required this.total, required this.page});
  final List<AiGenerationDto> items;
  final int total;
  final int page;
}

class AiGenerationsNotifier extends AsyncNotifier<AiGenerations> {
  static const _pageSize = 20;
  bool _loadingMore = false;
  int _epoch = 0;

  @override
  Future<AiGenerations> build() async {
    ref.watch(activeWorkspaceOwnerIdProvider);
    _epoch++;
    final first = await ref.watch(aiRepositoryProvider).listGenerations(page: 1, pageSize: _pageSize);
    _loadingMore = false;
    return AiGenerations(items: first.data, total: first.total, page: 1);
  }

  Future<void> refresh() async {
    ref.invalidateSelf();
    await future;
  }

  Future<void> loadMore() async {
    // While a refresh runs, the rows shown are about to be replaced.
    if (_loadingMore || state.isLoading) return;
    final current = state.value;
    if (current == null || current.items.length >= current.total) return;
    _loadingMore = true;
    final epoch = _epoch;
    final page = current.page + 1;
    try {
      final next = await ref.read(aiRepositoryProvider).listGenerations(page: page, pageSize: _pageSize);
      if (!ref.mounted || epoch != _epoch) return;
      state = AsyncData(AiGenerations(items: [...current.items, ...next.data], total: next.total, page: page));
    } on Object {
      // Keep the current page; the next scroll tries again.
    } finally {
      if (epoch == _epoch) _loadingMore = false;
    }
  }
}

final aiGenerationsProvider = AsyncNotifierProvider.autoDispose<AiGenerationsNotifier, AiGenerations>(
  AiGenerationsNotifier.new,
);
