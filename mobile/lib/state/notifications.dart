import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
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
    return repo.unreadCount();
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
      final count = await ref.read(notificationsRepositoryProvider).unreadCount();
      state = AsyncData(count);
    } on Object {
      // Keep the last count on a failed poll.
    }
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
    state = AsyncData(page);
  }

  Future<void> loadMore({bool retry = false}) async {
    final current = state.value;
    if (current == null || !current.hasMore || _loadingMore || state.isLoading) return;
    if (current.moreError != null && !retry) return;
    _loadingMore = true;
    try {
      final next = await ref.read(notificationsRepositoryProvider).list(page: current.page + 1, pageSize: pageSize);
      state = AsyncData(
        NoticePage(
          items: [...current.items, ...next.items],
          total: next.total,
          page: next.page,
          pageSize: next.pageSize,
        ),
      );
    } on Object catch (e) {
      state = AsyncData(current.copyWith(moreError: e));
    } finally {
      _loadingMore = false;
    }
  }

  Future<void> markRead(String id) async {
    await ref.read(notificationsRepositoryProvider).markRead(ids: [id]);
    final current = state.value;
    if (current != null) {
      final now = ref.read(clockProvider)().toUtc();
      state = AsyncData(
        current.copyWith(items: [for (final n in current.items) n.id == id ? n.copyWith(readAt: now) : n]),
      );
    }
    ref.invalidate(unreadCountProvider);
  }

  Future<void> markAllRead() async {
    await ref.read(notificationsRepositoryProvider).markRead(all: true);
    final current = state.value;
    if (current != null) {
      final now = ref.read(clockProvider)().toUtc();
      state = AsyncData(
        current.copyWith(items: [for (final n in current.items) n.readAt == null ? n.copyWith(readAt: now) : n]),
      );
    }
    ref.invalidate(unreadCountProvider);
  }
}

final notificationsProvider = AsyncNotifierProvider.autoDispose<NotificationsNotifier, NoticePage>(
  NotificationsNotifier.new,
);
