import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:postit/api/exports.dart';
import 'package:postit/data/http/all_pages.dart';
import 'package:postit/data/http/api_error.dart';
import 'package:postit/data/repositories/accounts_repository.dart';
import 'package:postit/state/providers.dart';
import 'package:postit/state/workspace.dart';

final accountsRepositoryProvider = Provider<AccountsRepository>((ref) => AccountsRepository(ref.watch(apiDioProvider)));

class AccountsState {
  const AccountsState({required this.items, required this.includeDisconnected});
  final List<AccountDto> items;
  final bool includeDisconnected;
}

class AccountsNotifier extends AsyncNotifier<AccountsState> {
  bool _includeDisconnected = false;

  @override
  Future<AccountsState> build() async {
    final access = ref.watch(workspaceAccessProvider);
    final repo = ref.watch(accountsRepositoryProvider);
    final all = await allPages((page, pageSize) async {
      final next = await repo.list(includeDisconnected: _includeDisconnected, page: page, pageSize: pageSize);
      return (data: next.data, total: next.total);
    });
    final visible = [
      for (final account in all)
        if (access.inLimit(account.id)) account,
    ];
    return AccountsState(items: visible, includeDisconnected: _includeDisconnected);
  }

  Future<void> setIncludeDisconnected(bool value) async {
    _includeDisconnected = value;
    ref.invalidateSelf();
    await future;
  }
}

final accountsProvider = AsyncNotifierProvider.autoDispose<AccountsNotifier, AccountsState>(AccountsNotifier.new);

/// Loads the accounts again after this frame, keeping the loaded ones meanwhile. Home stays mounted
/// and keeps the accounts for the whole session, so a page that offers them asks again when it
/// opens: one may have been connected elsewhere since, such as on the web.
void refreshAccountsOnOpen(WidgetRef ref) {
  WidgetsBinding.instance.addPostFrameCallback((_) {
    if (ref.context.mounted && ref.read(accountsProvider).hasValue) ref.invalidate(accountsProvider);
  });
}

final accountProvider = FutureProvider.autoDispose.family<AccountDto, String>((ref, id) async {
  final access = ref.watch(workspaceAccessProvider);
  if (!access.inLimit(id)) throw const ApiError(404, 'not_found');
  return ref.watch(accountsRepositoryProvider).get(id);
});

final writingStyleProvider = FutureProvider.autoDispose.family<WritingStyleDto, String>((ref, id) async {
  final access = ref.watch(workspaceAccessProvider);
  if (!access.inLimit(id)) throw const ApiError(404, 'not_found');
  return ref.watch(accountsRepositoryProvider).writingStyle(id);
});

/// Unfinished credential checks for the owner's list; owner-only, always empty while acting for
/// someone else.
final pendingConnectionsProvider = FutureProvider.autoDispose<List<PendingSummaryDto>>((ref) async {
  final access = ref.watch(workspaceAccessProvider);
  if (!access.own) return const [];
  return ref.watch(accountsRepositoryProvider).pendingConnections();
});
