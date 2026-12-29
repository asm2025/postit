import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:postit/api/exports.dart';
import 'package:postit/l10n/gen/app_localizations.dart';
import 'package:postit/state/workspace.dart';
import 'package:postit/ui/compose/leave_guard.dart';
import 'package:postit/ui/format.dart';
import 'package:postit/ui/theme/tokens.dart';

const _ownValue = '__own__';

/// `user`'s name as people tell it apart from [others]: with their email when another owner has
/// the same display name.
String workspaceOwnerLabel(DelegationUserDto user, Iterable<DelegationUserDto> others) {
  final key = user.displayName.trim().toLowerCase();
  final clash = others.any((o) => o.id != user.id && o.displayName.trim().toLowerCase() == key);
  return clash && user.email != null ? '${user.displayName} (${user.email})' : user.displayName;
}

String workspaceLevelLabel(AppLocalizations l, AccessLevel level) => switch (level) {
  AccessLevel.edit => l.workspace_level_edit,
  AccessLevel.publish => l.workspace_level_publish,
  _ => l.workspace_level_view,
};

String _levelLabel(AppLocalizations l, LevelDto? level) => switch (level) {
  LevelDto.edit => l.workspace_level_edit,
  LevelDto.publish => l.workspace_level_publish,
  _ => l.workspace_level_view,
};

String _label(BuildContext context, AppLocalizations l, WorkspaceDto w, List<DelegationUserDto> owners) {
  if (w.own) return l.workspace_own;
  final parts = [l.workspace_of(workspaceOwnerLabel(w.owner, owners))];
  if (w.level != null) parts.add(_levelLabel(l, w.level));
  if (w.allAccounts == false) {
    final count = w.accountIds?.length ?? 0;
    parts.add(l.workspace_accounts(count, formatNumber(context, count)));
  }
  return parts.join(' · ');
}

/// The workspace picker: the user's own, then each delegated workspace. Hidden when there is
/// nothing to choose between.
class WorkspaceSwitcher extends ConsumerWidget {
  const WorkspaceSwitcher({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l = AppLocalizations.of(context);
    final workspaces = ref.watch(workspacesProvider).value ?? const <WorkspaceDto>[];
    if (workspaces.length < 2) return const SizedBox.shrink();
    final active = ref.watch(activeWorkspaceOwnerIdProvider);
    final known = active != null && workspaces.any((w) => !w.own && w.owner.id == active);
    final value = known ? active : _ownValue;
    final owners = [
      for (final w in workspaces)
        if (!w.own) w.owner,
    ];
    final tokens = context.tokens;
    return Padding(
      padding: const EdgeInsetsDirectional.only(bottom: 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(l.workspace_switcher, style: Theme.of(context).textTheme.labelSmall),
          const SizedBox(height: 4),
          Container(
            decoration: BoxDecoration(
              color: tokens.surface,
              borderRadius: BorderRadius.circular(6),
              border: Border.all(color: tokens.lineStrong),
            ),
            padding: const EdgeInsetsDirectional.only(start: 12, end: 8),
            child: DropdownButton<String>(
              value: value,
              isExpanded: true,
              underline: const SizedBox.shrink(),
              items: [
                for (final w in workspaces)
                  DropdownMenuItem(value: w.own ? _ownValue : w.owner.id, child: Text(_label(context, l, w, owners))),
              ],
              onChanged: (selected) {
                if (selected == null) return;
                switchWorkspace(context, ref, selected == _ownValue ? null : selected);
              },
            ),
          ),
        ],
      ),
    );
  }
}
