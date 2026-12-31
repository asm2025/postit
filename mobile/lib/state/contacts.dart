import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:postit/api/exports.dart';
import 'package:postit/data/repositories/contacts_repository.dart';
import 'package:postit/state/providers.dart';
import 'package:postit/state/workspace.dart';

/// Workspace-scoped: the active workspace's contacts, lists, and suppressions.
final contactsRepositoryProvider = Provider<ContactsRepository>((ref) {
  ref.watch(activeWorkspaceOwnerIdProvider);
  return ContactsRepository(ref.watch(apiDioProvider));
});

/// Filters for the contacts list. Value equality so a rebuilt screen with the same filters
/// reuses the family instance.
class ContactsQuery {
  const ContactsQuery({this.q, this.listId, this.tag, this.status});
  final String? q;
  final String? listId;
  final String? tag;
  final ContactStatusDto? status;

  @override
  bool operator ==(Object other) =>
      other is ContactsQuery && other.q == q && other.listId == listId && other.tag == tag && other.status == status;

  @override
  int get hashCode => Object.hash(q, listId, tag, status);
}

/// One or more loaded pages of an item.
class PagedItems<T> {
  const PagedItems({required this.items, required this.total, required this.page, this.moreError});
  final List<T> items;
  final int total;
  final int page;

  /// Why the next page failed; the loaded items stay.
  final Object? moreError;

  bool get hasMore => items.length < total;
}

const _pageSize = 20;

/// Shared paging: subclasses call [loadFirstPage] from `build` and supply [fetchPage].
mixin _PagedList<T> on AsyncNotifier<PagedItems<T>> {
  bool _loadingMore = false;
  int _epoch = 0;

  Future<({List<T> data, int total})> fetchPage(int page, int pageSize);

  Future<PagedItems<T>> loadFirstPage() async {
    _epoch++;
    _loadingMore = false;
    final first = await fetchPage(1, _pageSize);
    return PagedItems(items: first.data, total: first.total, page: 1);
  }

  Future<void> refresh() async {
    ref.invalidateSelf();
    await future;
  }

  /// Appends the next page; a no-op while loading or at the end. After a failure it waits
  /// for an explicit [retry] instead of retrying on every scroll.
  Future<void> loadMore({bool retry = false}) async {
    // While a refresh runs, the rows shown are about to be replaced.
    if (_loadingMore || state.isLoading) return;
    final current = state.value;
    if (current == null || !current.hasMore) return;
    if (current.moreError != null && !retry) return;
    _loadingMore = true;
    final epoch = _epoch;
    final page = current.page + 1;
    try {
      final next = await fetchPage(page, _pageSize);
      if (!ref.mounted || epoch != _epoch) return;
      state = AsyncData(PagedItems(items: [...current.items, ...next.data], total: next.total, page: page));
    } on Object catch (e) {
      if (ref.mounted && epoch == _epoch) {
        state = AsyncData(PagedItems(items: current.items, total: current.total, page: current.page, moreError: e));
      }
    } finally {
      if (epoch == _epoch) _loadingMore = false;
    }
  }
}

class ContactsListNotifier extends AsyncNotifier<PagedItems<ContactDto>> with _PagedList<ContactDto> {
  ContactsListNotifier(this.query);
  final ContactsQuery query;

  @override
  Future<PagedItems<ContactDto>> build() async {
    ref.watch(activeWorkspaceOwnerIdProvider);
    ref.watch(contactsRepositoryProvider);
    return loadFirstPage();
  }

  @override
  Future<({List<ContactDto> data, int total})> fetchPage(int page, int pageSize) async {
    final next = await ref
        .read(contactsRepositoryProvider)
        .list(q: query.q, listId: query.listId, tag: query.tag, status: query.status, page: page, pageSize: pageSize);
    return (data: next.data, total: next.total);
  }
}

final contactsListProvider = AsyncNotifierProvider.autoDispose
    .family<ContactsListNotifier, PagedItems<ContactDto>, ContactsQuery>(ContactsListNotifier.new);

final contactDetailProvider = FutureProvider.autoDispose.family<ContactDto, String>((ref, id) {
  ref.watch(activeWorkspaceOwnerIdProvider);
  return ref.watch(contactsRepositoryProvider).get(id);
});

final contactListsOfProvider = FutureProvider.autoDispose.family<List<ContactListDto>, String>((ref, id) {
  ref.watch(activeWorkspaceOwnerIdProvider);
  return ref.watch(contactsRepositoryProvider).listsOf(id);
});

class ContactListsNotifier extends AsyncNotifier<PagedItems<ContactListDto>> with _PagedList<ContactListDto> {
  @override
  Future<PagedItems<ContactListDto>> build() async {
    ref.watch(activeWorkspaceOwnerIdProvider);
    ref.watch(contactsRepositoryProvider);
    return loadFirstPage();
  }

  @override
  Future<({List<ContactListDto> data, int total})> fetchPage(int page, int pageSize) async {
    final next = await ref.read(contactsRepositoryProvider).listContactLists(page: page, pageSize: pageSize);
    return (data: next.data, total: next.total);
  }
}

final contactListsProvider = AsyncNotifierProvider.autoDispose<ContactListsNotifier, PagedItems<ContactListDto>>(
  ContactListsNotifier.new,
);

/// Every contact list, across all pages, for the composer's audience picker.
final allContactListsProvider = FutureProvider.autoDispose<List<ContactListDto>>((ref) async {
  ref.watch(activeWorkspaceOwnerIdProvider);
  return ref.watch(contactsRepositoryProvider).allContactLists();
});

class SuppressionsNotifier extends AsyncNotifier<PagedItems<SuppressionDto>> with _PagedList<SuppressionDto> {
  @override
  Future<PagedItems<SuppressionDto>> build() async {
    ref.watch(activeWorkspaceOwnerIdProvider);
    ref.watch(contactsRepositoryProvider);
    return loadFirstPage();
  }

  @override
  Future<({List<SuppressionDto> data, int total})> fetchPage(int page, int pageSize) async {
    final next = await ref.read(contactsRepositoryProvider).listSuppressions(page: page, pageSize: pageSize);
    return (data: next.data, total: next.total);
  }
}

final suppressionsProvider = AsyncNotifierProvider.autoDispose<SuppressionsNotifier, PagedItems<SuppressionDto>>(
  SuppressionsNotifier.new,
);

/// Reloads every contacts provider after a change. Tab branches stay alive, so a mutation
/// elsewhere must refresh what they show. After a contact delete, its detail and its lists are
/// left alone: that page is closing, and reloading it would answer 404 on screen first.
///
/// Takes the container, read before the request is sent: the page or form that made the change can
/// be closed by the time it finishes, and its own ref is dead then.
void refreshContacts(ProviderContainer container, {bool contactDeleted = false}) {
  container.invalidate(contactsListProvider);
  container.invalidate(contactListsProvider);
  container.invalidate(allContactListsProvider);
  container.invalidate(suppressionsProvider);
  if (!contactDeleted) {
    container.invalidate(contactDetailProvider);
    container.invalidate(contactListsOfProvider);
  }
}
