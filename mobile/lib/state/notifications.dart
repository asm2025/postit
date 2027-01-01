import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:postit/data/http/etag.dart';
import 'package:postit/data/notifications/notice.dart';
import 'package:postit/data/repositories/notifications_repository.dart';
import 'package:postit/state/providers.dart';

final notificationsRepositoryProvider = Provider<NotificationsRepository>(
  (ref) => NotificationsRepository(ref.watch(apiDioProvider)),
);

class _UnreadLifecycle with WidgetsBindingObserver {
  _UnreadLifecycle({required this.onPaused, required this.onResumed});
  final void Function() onPaused;
  final void Function() onResumed;

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      onResumed();
    } else if (state == AppLifecycleState.paused) {
      onPaused();
    }
  }
}

class UnreadCountNotifier extends AsyncNotifier<int> {
  Timer? _timer;

  @override
  Future<int> build() async {
    final repo = ref.watch(notificationsRepositoryProvider);
    final observer = _UnreadLifecycle(onPaused: _pause, onResumed: _resume);
    WidgetsBinding.instance.addObserver(observer);
    ref.onDispose(() {
      _timer?.cancel();
      _timer = null;
      WidgetsBinding.instance.removeObserver(observer);
    });
    _startTimer();
    final unread = await repo.unreadState();
    await _record(unread);
    return unread.data;
  }

  void _startTimer() {
    _timer?.cancel();
    _timer = Timer.periodic(const Duration(seconds: 60), (_) => _refresh());
  }

  void _pause() {
    _timer?.cancel();
    _timer = null;
  }

  void _resume() {
    if (_timer != null) return;
    _startTimer();
    _refresh();
  }

  Future<void> _refresh() async {
    try {
      final unread = await ref.read(notificationsRepositoryProvider).unreadState();
      await _record(unread);
      state = AsyncData(unread.data);
    } on Object {
      // Keep the last count on a failed poll.
    }
  }

  /// Keeps the background poll's baseline in step: its `If-None-Match` tag and how recently the
  /// open app polled, so a background run does not refresh the same token while the app is active.
  Future<void> _record(WithEtag<int> unread) async {
    final prefs = ref.read(preferencesProvider);
    await prefs.setUnreadPollEtag(unread.etag);
    await prefs.setForegroundPolledAt(ref.read(clockProvider)().toUtc());
  }
}

final unreadCountProvider = AsyncNotifierProvider.autoDispose<UnreadCountNotifier, int>(UnreadCountNotifier.new);

class NotificationsNotifier extends AsyncNotifier<NoticePage> {
  static const pageSize = 20;
  bool _loadingMore = false;

  @override
  Future<NoticePage> build() => ref.watch(notificationsRepositoryProvider).list(page: 1, pageSize: pageSize);

  Future<void> refresh() async {
    final page = await ref.read(notificationsRepositoryProvider).list(page: 1, pageSize: pageSize);
    if (ref.mounted) state = AsyncData(page);
  }

  /// Puts notices that arrived since the last load on top and keeps the pages already loaded, so
  /// the list does not jump under the reader.
  Future<void> loadNewest() async {
    final fresh = await ref.read(notificationsRepositoryProvider).list(page: 1, pageSize: pageSize);
    if (!ref.mounted) return;
    final current = state.value;
    final freshIds = {for (final n in fresh.items) n.id};
    // With nothing in common there may be a gap between the two, so the old pages go.
    if (current == null || !current.items.any((n) => freshIds.contains(n.id))) {
      state = AsyncData(fresh);
      return;
    }
    state = AsyncData(
      NoticePage(
        items: [
          ...fresh.items,
          for (final n in current.items)
            if (!freshIds.contains(n.id)) n,
        ],
        total: fresh.total,
        page: current.page,
        pageSize: fresh.pageSize,
        moreError: current.moreError,
      ),
    );
  }

  Future<void> loadMore({bool retry = false}) async {
    final current = state.value;
    if (current == null || !current.hasMore || _loadingMore || state.isLoading) return;
    if (current.moreError != null && !retry) return;
    _loadingMore = true;
    try {
      final next = await ref.read(notificationsRepositoryProvider).list(page: current.page + 1, pageSize: pageSize);
      // What is on screen now, not what was there before the wait: a notice may have been read.
      final latest = state.value;
      if (!ref.mounted || latest == null) return;
      final known = {for (final n in latest.items) n.id};
      state = AsyncData(
        NoticePage(
          items: [
            ...latest.items,
            for (final n in next.items)
              if (!known.contains(n.id)) n,
          ],
          total: next.total,
          page: next.page,
          pageSize: next.pageSize,
        ),
      );
    } on Object catch (e) {
      if (ref.mounted) state = AsyncData((state.value ?? current).copyWith(moreError: e));
    } finally {
      _loadingMore = false;
    }
  }

  Future<void> markRead(String id) => _mark((repo) => repo.markRead(ids: [id]), (n) => n.id == id);

  Future<void> markAllRead() => _mark((repo) => repo.markRead(all: true), (n) => n.readAt == null);

  Future<void> _mark(Future<void> Function(NotificationsRepository repo) send, bool Function(Notice n) marked) async {
    // Opening a notice in another workspace closes this list before the server answers.
    final alive = ref.keepAlive();
    try {
      await send(ref.read(notificationsRepositoryProvider));
      if (!ref.mounted) return;
      final current = state.value;
      if (current != null) {
        final now = ref.read(clockProvider)().toUtc();
        state = AsyncData(
          current.copyWith(items: [for (final n in current.items) marked(n) ? n.copyWith(readAt: now) : n]),
        );
      }
      ref.invalidate(unreadCountProvider);
    } finally {
      alive.close();
    }
  }
}

final notificationsProvider = AsyncNotifierProvider.autoDispose<NotificationsNotifier, NoticePage>(
  NotificationsNotifier.new,
);
