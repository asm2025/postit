import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:postit/api/exports.dart';
import 'package:postit/state/providers.dart';
import 'package:postit/state/workspace.dart';

/// A connection waiting for the user to pick accounts. Strictly in memory: `connect_id` is a
/// one-time secret and never touches storage, logs, or route paths.
class PendingConnectionHolder {
  const PendingConnectionHolder({
    required this.connectId,
    required this.pendingId,
    required this.platform,
    required this.discovered,
    required this.expiresAt,
    required this.userId,
  });

  final String connectId;
  final String? pendingId;
  final String platform;
  final List<DiscoveredAccountDto> discovered;
  final DateTime expiresAt;
  final String userId;
}

class PendingConnectionNotifier extends Notifier<PendingConnectionHolder?> {
  Timer? _expiryTimer;

  void _cancelTimer() {
    _expiryTimer?.cancel();
    _expiryTimer = null;
  }

  @override
  PendingConnectionHolder? build() {
    // Workspace switches, sign-out/sign-in, and a different user drop any pending connection.
    ref.watch(activeWorkspaceOwnerIdProvider);
    ref.watch(sessionStateProvider.select((s) => s.status));
    ref.watch(meProvider.select((m) => m.value?.id));
    _cancelTimer();
    ref.onDispose(_cancelTimer);
    return null;
  }

  void _scheduleExpiry(PendingConnectionHolder entry) {
    _cancelTimer();
    final delay = entry.expiresAt.difference(ref.read(clockProvider)());
    if (delay <= Duration.zero) {
      state = null;
      return;
    }
    _expiryTimer = Timer(delay, () {
      final current = state;
      if (current == null) return;
      if (!ref.read(clockProvider)().isBefore(current.expiresAt)) {
        state = null;
        _cancelTimer();
      }
    });
  }

  void save(PendingConnectionHolder entry) {
    final myId = ref.read(meProvider).value?.id;
    final now = ref.read(clockProvider)();
    if (myId == null || myId != entry.userId || !now.isBefore(entry.expiresAt)) {
      clear();
      return;
    }
    state = entry;
    _scheduleExpiry(entry);
  }

  /// The live entry, or null after clearing an expired or foreign one.
  PendingConnectionHolder? current() {
    final entry = state;
    if (entry == null) return null;
    final now = ref.read(clockProvider)();
    final myId = ref.read(meProvider).value?.id;
    if (!now.isBefore(entry.expiresAt) || myId != entry.userId) {
      clear();
      return null;
    }
    return entry;
  }

  void clear() {
    _cancelTimer();
    state = null;
  }
}

final pendingConnectionProvider = NotifierProvider<PendingConnectionNotifier, PendingConnectionHolder?>(
  PendingConnectionNotifier.new,
);
