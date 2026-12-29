import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:postit/api/exports.dart';
import 'package:postit/data/auth/not_signed_in.dart';
import 'package:postit/data/auth/session_manager.dart';
import 'package:postit/data/repositories/workspaces_repository.dart';
import 'package:postit/state/open_composer.dart';
import 'package:postit/state/providers.dart';

enum AccessLevel { owner, view, edit, publish }

enum DelegatedLevel { view, edit, publish }

/// What the signed-in user may do in the active workspace, for gating actions in the UI.
@immutable
class Access {
  const Access._({required this.own, required this.level, required this.allAccounts, required this.accountIds});

  const Access.own() : this._(own: true, level: AccessLevel.owner, allAccounts: true, accountIds: const []);

  factory Access.delegated(DelegatedLevel level, {required bool allAccounts, required List<String> accountIds}) =>
      Access._(
        own: false,
        level: switch (level) {
          DelegatedLevel.view => AccessLevel.view,
          DelegatedLevel.edit => AccessLevel.edit,
          DelegatedLevel.publish => AccessLevel.publish,
        },
        allAccounts: allAccounts,
        accountIds: List.unmodifiable(accountIds),
      );

  final bool own;
  final AccessLevel level;
  final bool allAccounts;
  final List<String> accountIds;

  static int _rank(AccessLevel level) => switch (level) {
    AccessLevel.owner => 4,
    AccessLevel.view => 1,
    AccessLevel.edit => 2,
    AccessLevel.publish => 3,
  };

  static int _needed(DelegatedLevel level) => switch (level) {
    DelegatedLevel.view => 1,
    DelegatedLevel.edit => 2,
    DelegatedLevel.publish => 3,
  };

  bool atLeast(DelegatedLevel needed) => own || _rank(level) >= _needed(needed);

  bool inLimit(String accountId) => own || allAccounts || accountIds.contains(accountId);

  // By value, so reloading an unchanged workspace list reloads nothing that depends on access.
  @override
  bool operator ==(Object other) =>
      other is Access &&
      other.own == own &&
      other.level == level &&
      other.allAccounts == allAccounts &&
      listEquals(other.accountIds, accountIds);

  @override
  int get hashCode => Object.hash(own, level, allAccounts, Object.hashAll(accountIds));
}

final workspacesRepositoryProvider = Provider<WorkspacesRepository>(
  (ref) => WorkspacesRepository(MeClient(ref.watch(apiDioProvider))),
);

/// Workspace-independent: the caller's own workspace first, then every live delegated workspace.
final workspacesProvider = FutureProvider<List<WorkspaceDto>>((ref) async {
  final status = ref.watch(sessionStateProvider.select((s) => s.status));
  if (status != SessionStatus.signedIn) throw const NotSignedIn();
  return ref.watch(workspacesRepositoryProvider).list();
});

class WorkspaceNoticeController extends Notifier<bool> {
  @override
  bool build() => false;

  void show() => state = true;
  void dismiss() => state = false;
}

/// Whether the "access ended" notice is showing. Dismissible by the user.
final workspaceNoticeProvider = NotifierProvider<WorkspaceNoticeController, bool>(WorkspaceNoticeController.new);

class ActiveWorkspaceController extends Notifier<String?> {
  @override
  String? build() {
    ref.listen(workspacesProvider, (previous, next) {
      // A list being reloaded still holds the old rows, which may miss a workspace just granted.
      if (next.isLoading || next.hasError) return;
      final list = next.value;
      final owner = state;
      if (list == null || owner == null) return;
      if (!list.any((w) => !w.own && w.owner.id == owner)) {
        _setOwner(null);
        ref.read(workspaceNoticeProvider.notifier).show();
      }
    });
    return null;
  }

  void _setOwner(String? owner) {
    final previous = state;
    if (previous == owner) return;
    ref.read(openComposerProvider).keepFor(previous);
    state = owner;
    if (owner != null) ref.invalidate(workspacesProvider);
  }

  /// Switches workspace with no navigation; callers that own the page decide where to go. Opening
  /// someone else's workspace reloads the list, since the grant may be newer than it.
  void switchTo(String? owner) => _setOwner(owner);

  void resetToOwn() => _setOwner(null);
}

/// The location a workspace switch should land on, when the switch also navigates (a notification
/// pointing into another workspace). The router consumes and clears it when it rebuilds.
class WorkspaceSwitchTarget {
  String? location;
}

final workspaceSwitchTargetProvider = Provider<WorkspaceSwitchTarget>((ref) => WorkspaceSwitchTarget());

/// The owner whose workspace is active; null is the user's own workspace.
final activeWorkspaceOwnerIdProvider = NotifierProvider<ActiveWorkspaceController, String?>(
  ActiveWorkspaceController.new,
);

final workspaceAccessProvider = Provider<Access>((ref) {
  final owner = ref.watch(activeWorkspaceOwnerIdProvider);
  if (owner == null) return const Access.own();
  final workspaces = ref.watch(workspacesProvider).value ?? const <WorkspaceDto>[];
  WorkspaceDto? row;
  for (final workspace in workspaces) {
    if (!workspace.own && workspace.owner.id == owner) {
      row = workspace;
      break;
    }
  }
  if (row == null) {
    return Access.delegated(DelegatedLevel.view, allAccounts: false, accountIds: const []);
  }
  final level = switch (row.level) {
    LevelDto.edit => DelegatedLevel.edit,
    LevelDto.publish => DelegatedLevel.publish,
    _ => DelegatedLevel.view,
  };
  return Access.delegated(level, allAccounts: row.allAccounts == true, accountIds: row.accountIds ?? const []);
});
