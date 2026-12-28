import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:postit/api/exports.dart';
import 'package:postit/data/repositories/posts_repository.dart';
import 'package:postit/state/providers.dart';
import 'package:postit/state/workspace.dart';

final postsRepositoryProvider = Provider<PostsRepository>((ref) {
  ref.watch(activeWorkspaceOwnerIdProvider);
  return PostsRepository(ref.watch(apiDioProvider));
});

class PostsListState {
  const PostsListState({required this.items, required this.total, required this.status, required this.campaignId});
  final List<PostSummaryDto> items;
  final int total;
  final PostStatusDto? status;
  final String? campaignId;
}

class PostsListNotifier extends AsyncNotifier<PostsListState> {
  static const _pageSize = 20;
  PostStatusDto? _status = PostStatusDto.draft;
  String? _campaignId;
  int _page = 1;
  bool _loadingMore = false;

  @override
  Future<PostsListState> build() async {
    ref.watch(activeWorkspaceOwnerIdProvider);
    final repo = ref.watch(postsRepositoryProvider);
    final page = await repo.list(status: _status, campaignId: _campaignId, page: 1, pageSize: _pageSize);
    _page = 1;
    _loadingMore = false;
    return PostsListState(items: page.data, total: page.total, status: _status, campaignId: _campaignId);
  }

  Future<void> setStatus(PostStatusDto? status) async {
    _status = status;
    ref.invalidateSelf();
    await future;
  }

  Future<void> setCampaign(String? campaignId) async {
    _campaignId = campaignId;
    ref.invalidateSelf();
    await future;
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
    try {
      final next = await ref
          .read(postsRepositoryProvider)
          .list(status: _status, campaignId: _campaignId, page: _page + 1, pageSize: _pageSize);
      if (!ref.mounted) return;
      _page++;
      state = AsyncData(
        PostsListState(
          items: [...current.items, ...next.data],
          total: next.total,
          status: _status,
          campaignId: _campaignId,
        ),
      );
    } on Object {
      // Keep the current page; the next scroll tries again.
    } finally {
      _loadingMore = false;
    }
  }
}

final postsListProvider = AsyncNotifierProvider.autoDispose<PostsListNotifier, PostsListState>(PostsListNotifier.new);
