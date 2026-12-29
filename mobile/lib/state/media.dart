import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:postit/api/exports.dart';
import 'package:postit/data/http/api_error.dart';
import 'package:postit/data/media/media_transfer_client.dart';
import 'package:postit/data/repositories/media_repository.dart';
import 'package:postit/state/media_uploads.dart';
import 'package:postit/state/providers.dart';
import 'package:postit/state/workspace.dart';

/// Rebuilt on a workspace or server switch, so a page of one workspace never answers for another.
final mediaRepositoryProvider = Provider<MediaRepository>((ref) {
  ref.watch(activeWorkspaceOwnerIdProvider);
  return MediaRepository(ref.watch(apiDioProvider));
});

class MediaList {
  const MediaList({required this.items, required this.total});
  final List<MediaDto> items;
  final int total;
}

/// Whether an upload finished since [previous]: an item is done now and was absent or not done before.
bool finishedUpload(List<UploadItem>? previous, List<UploadItem> next) {
  final before = {for (final item in previous ?? const <UploadItem>[]) item.id: item.state};
  for (final item in next) {
    if (item.state == UploadItemState.done && before[item.id] != UploadItemState.done) return true;
  }
  return false;
}

class MediaListNotifier extends AsyncNotifier<MediaList> {
  static const _pageSize = 20;
  int _page = 1;
  bool _loadingMore = false;

  @override
  Future<MediaList> build() async {
    ref.watch(activeWorkspaceOwnerIdProvider);
    ref.listen<List<UploadItem>>(uploadQueueProvider, (previous, next) {
      if (finishedUpload(previous, next)) ref.invalidateSelf();
    });
    final repo = ref.watch(mediaRepositoryProvider);
    final first = await repo.list(page: 1, pageSize: _pageSize);
    _page = 1;
    _loadingMore = false;
    return MediaList(items: first.data, total: first.total);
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
      final next = await ref.read(mediaRepositoryProvider).list(page: _page + 1, pageSize: _pageSize);
      if (!ref.mounted) return;
      _page++;
      state = AsyncData(MediaList(items: [...current.items, ...next.data], total: next.total));
    } on Object {
      // Keep the current page; the next scroll tries again.
    } finally {
      _loadingMore = false;
    }
  }
}

final mediaListProvider = AsyncNotifierProvider.autoDispose<MediaListNotifier, MediaList>(MediaListNotifier.new);

final mediaUsageProvider = FutureProvider.autoDispose<MediaUsageDto>((ref) {
  ref.watch(activeWorkspaceOwnerIdProvider);
  ref.listen<List<UploadItem>>(uploadQueueProvider, (previous, next) {
    if (finishedUpload(previous, next)) ref.invalidateSelf();
  });
  return ref.watch(mediaRepositoryProvider).usage();
});

final mediaItemProvider = FutureProvider.autoDispose.family<MediaDto, String>((ref, id) {
  ref.watch(activeWorkspaceOwnerIdProvider);
  return ref.watch(mediaRepositoryProvider).get(id);
});

/// Authenticated thumbnail bytes, cached in memory per (server, workspace, media id): the
/// provider watches the active workspace and server, so a switch never shows the old bytes.
final mediaThumbnailBytesProvider = FutureProvider.autoDispose.family<Uint8List?, String>((ref, id) async {
  final ownerId = ref.watch(activeWorkspaceOwnerIdProvider);
  final client = ref.watch(mediaTransferProvider(ownerId));
  try {
    return await client.fetchThumbnail(id);
  } on DioException catch (e) {
    final api = ApiError.fromDio(e);
    if (api.status == 404 || api.code == 'not_found') return null;
    throw api;
  }
});
