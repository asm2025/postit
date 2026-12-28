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
  @override
  PendingConnectionHolder? build() {
    // Workspace switches, sign-out/sign-in, and a different user drop any pending connection.
    ref.watch(activeWorkspaceOwnerIdProvider);
    ref.watch(sessionStateProvider.select((s) => s.status));
    ref.watch(meProvider.select((m) => m.value?.id));
    return null;
  }

  void save(PendingConnectionHolder entry) {
    final myId = ref.read(meProvider).value?.id;
    final now = ref.read(clockProvider)();
    if (myId == null || myId != entry.userId || !now.isBefore(entry.expiresAt)) {
      state = null;
      return;
    }
    state = entry;
  }

  /// The live entry, or null after clearing an expired or foreign one.
  PendingConnectionHolder? current() {
    final entry = state;
    if (entry == null) return null;
    final now = ref.read(clockProvider)();
    final myId = ref.read(meProvider).value?.id;
    if (!now.isBefore(entry.expiresAt) || myId != entry.userId) {
      state = null;
      return null;
    }
    return entry;
  }

  void clear() => state = null;
}

final pendingConnectionProvider = NotifierProvider<PendingConnectionNotifier, PendingConnectionHolder?>(
  PendingConnectionNotifier.new,
);
