import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:postit/api/exports.dart';
import 'package:postit/data/http/all_pages.dart';
import 'package:postit/data/repositories/delegations_repository.dart';
import 'package:postit/state/accounts.dart';
import 'package:postit/state/providers.dart';

final delegationsRepositoryProvider = Provider<DelegationsRepository>(
  (ref) => DelegationsRepository(ref.watch(apiDioProvider)),
);

/// The caller's connected accounts, for the grant account-limit picker.
final delegationAccountsProvider = FutureProvider.autoDispose<List<AccountDto>>((ref) async {
  final repo = ref.watch(accountsRepositoryProvider);
  return allPages((page, pageSize) async {
    final next = await repo.list(page: page, pageSize: pageSize);
    return (data: next.data, total: next.total);
  });
});

class DelegationsPage {
  const DelegationsPage({required this.items, required this.total, required this.page, this.moreError});

  final List<DelegationDto> items;
  final int total;
  final int page;
  final Object? moreError;

  bool get hasMore => items.length < total;

  DelegationsPage copyWith({List<DelegationDto>? items, Object? moreError}) =>
      DelegationsPage(items: items ?? this.items, total: total, page: page, moreError: moreError);
}

class DelegationsListNotifier extends AsyncNotifier<DelegationsPage> {
  DelegationsListNotifier(this.received);
  final bool received;
  static const pageSize = 20;
  bool _loadingMore = false;

  @override
  Future<DelegationsPage> build() async {
    final repo = ref.watch(delegationsRepositoryProvider);
    final page = received
        ? await repo.received(page: 1, pageSize: pageSize)
        : await repo.granted(page: 1, pageSize: pageSize);
    return DelegationsPage(items: page.data, total: page.total, page: page.page);
  }

  Future<void> refresh() async {
    final repo = ref.read(delegationsRepositoryProvider);
    final page = received
        ? await repo.received(page: 1, pageSize: pageSize)
        : await repo.granted(page: 1, pageSize: pageSize);
    state = AsyncData(DelegationsPage(items: page.data, total: page.total, page: page.page));
  }

  Future<void> loadMore({bool retry = false}) async {
    final current = state.value;
    if (current == null || !current.hasMore || _loadingMore || state.isLoading) return;
    if (current.moreError != null && !retry) return;
    _loadingMore = true;
    try {
      final repo = ref.read(delegationsRepositoryProvider);
      final next = received
          ? await repo.received(page: current.page + 1, pageSize: pageSize)
          : await repo.granted(page: current.page + 1, pageSize: pageSize);
      if (!ref.mounted) return;
      state = AsyncData(DelegationsPage(items: [...current.items, ...next.data], total: next.total, page: next.page));
    } on Object catch (e) {
      if (ref.mounted) state = AsyncData(current.copyWith(moreError: e));
    } finally {
      _loadingMore = false;
    }
  }
}

final delegationsProvider = AsyncNotifierProvider.autoDispose.family<DelegationsListNotifier, DelegationsPage, bool>(
  DelegationsListNotifier.new,
);
