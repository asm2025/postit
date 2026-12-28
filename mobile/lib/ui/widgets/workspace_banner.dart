import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:postit/api/exports.dart';
import 'package:postit/l10n/gen/app_localizations.dart';
import 'package:postit/state/workspace.dart';
import 'package:postit/ui/theme/tokens.dart';
import 'package:postit/ui/widgets/workspace_switcher.dart';

/// Whether [WorkspaceBanner] has anything to show.
final workspaceBannerVisibleProvider = Provider<bool>(
  (ref) => ref.watch(activeWorkspaceOwnerIdProvider) != null || ref.watch(workspaceNoticeProvider),
);

/// Above the shell content while acting in someone else's workspace, and the notice after a grant
/// ends.
class WorkspaceBanner extends ConsumerWidget {
  const WorkspaceBanner({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l = AppLocalizations.of(context);
    final tokens = context.tokens;
    final owner = ref.watch(activeWorkspaceOwnerIdProvider);
    final access = ref.watch(workspaceAccessProvider);
    final notice = ref.watch(workspaceNoticeProvider);
    final workspaces = ref.watch(workspacesProvider).value ?? const <WorkspaceDto>[];
    final delegated = !access.own;
    if (!delegated && !notice) return const SizedBox.shrink();

    WorkspaceDto? current;
    for (final w in workspaces) {
      if (!w.own && w.owner.id == owner) {
        current = w;
        break;
      }
    }
    final owners = [
      for (final w in workspaces)
        if (!w.own) w.owner,
    ];
    // The list may still be loading right after a switch.
    final name = current == null ? '…' : workspaceOwnerLabel(current.owner, owners);
    final level = workspaceLevelLabel(l, access.level);

    Widget box(List<Widget> children) => Container(
      width: double.infinity,
      decoration: BoxDecoration(
        color: tokens.raised,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: tokens.line),
      ),
      padding: const EdgeInsetsDirectional.fromSTEB(12, 8, 8, 8),
      margin: const EdgeInsetsDirectional.only(bottom: 8),
      child: Wrap(
        alignment: WrapAlignment.spaceBetween,
        crossAxisAlignment: WrapCrossAlignment.center,
        spacing: 8,
        runSpacing: 8,
        children: children,
      ),
    );

    return Padding(
      padding: const EdgeInsetsDirectional.fromSTEB(16, 8, 16, 0),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (notice)
            box([
              Text(l.workspace_ended, style: Theme.of(context).textTheme.bodySmall),
              TextButton(
                onPressed: () => ref.read(workspaceNoticeProvider.notifier).dismiss(),
                child: Text(l.workspace_dismiss),
              ),
            ]),
          if (delegated)
            box([
              Text(l.workspace_banner(name, level), style: Theme.of(context).textTheme.bodySmall),
              TextButton(
                onPressed: () => ref.read(activeWorkspaceOwnerIdProvider.notifier).switchTo(null),
                child: Text(l.workspace_back),
              ),
            ]),
        ],
      ),
    );
  }
}
