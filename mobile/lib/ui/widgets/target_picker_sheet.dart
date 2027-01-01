import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:postit/api/exports.dart';
import 'package:postit/l10n/gen/app_localizations.dart';
import 'package:postit/state/accounts.dart';
import 'package:postit/state/platforms.dart';
import 'package:postit/state/target_groups.dart';
import 'package:postit/state/workspace.dart';
import 'package:postit/ui/labels.dart';
import 'package:postit/ui/widgets/auto_text.dart';
import 'package:postit/ui/widgets/platform_badge.dart';
import 'package:postit/ui/widgets/status_badge.dart';

/// Chooses target accounts: active accounts are checkable, others show their status and stay
/// disabled, and a target group chip adds its visible active accounts.
class TargetPickerSheet extends ConsumerStatefulWidget {
  const TargetPickerSheet({super.key, required this.selected, required this.onChanged});

  final List<String> selected;
  final ValueChanged<List<String>> onChanged;

  @override
  ConsumerState<TargetPickerSheet> createState() => _TargetPickerSheetState();
}

class _TargetPickerSheetState extends ConsumerState<TargetPickerSheet> {
  late final List<String> _selected = [...widget.selected];

  @override
  void initState() {
    super.initState();
    refreshAccountsOnOpen(ref);
  }

  void _emit() => widget.onChanged(List<String>.unmodifiable(_selected));

  void _toggle(String id, bool on) {
    setState(() {
      _selected.remove(id);
      if (on) _selected.add(id);
    });
    _emit();
  }

  void _addGroup(TargetGroupDto group, List<AccountDto> visible) {
    final active = {
      for (final account in visible)
        if (account.status == AccountStatusDto.active) account.id,
    };
    setState(() {
      for (final id in group.accountIds) {
        if (active.contains(id) && !_selected.contains(id)) _selected.add(id);
      }
    });
    _emit();
  }

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final text = Theme.of(context).textTheme;
    final access = ref.watch(workspaceAccessProvider);
    final accounts = [
      for (final account in ref.watch(accountsProvider).value?.items ?? const <AccountDto>[])
        if (access.inLimit(account.id)) account,
    ];
    final groups = ref.watch(targetGroupsProvider).value ?? const <TargetGroupDto>[];
    final platforms = ref.watch(platformsProvider).value ?? const <AgentDescriptor>[];

    AgentDescriptor? platformFor(String id) {
      for (final platform in platforms) {
        if (platform.platform.toJson() == id) return platform;
      }
      return null;
    }

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(l.target_picker_title, style: text.headlineSmall),
        if (groups.isNotEmpty) ...[
          const SizedBox(height: 12),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final group in groups)
                ActionChip(
                  key: ValueKey('target-group-${group.id}'),
                  label: AutoDirectionText(group.name),
                  onPressed: () => _addGroup(group, accounts),
                ),
            ],
          ),
        ],
        const SizedBox(height: 8),
        for (final account in accounts)
          CheckboxListTile(
            key: ValueKey('target-account-${account.id}'),
            value: _selected.contains(account.id),
            onChanged: account.status == AccountStatusDto.active ? (on) => _toggle(account.id, on ?? false) : null,
            title: Row(
              children: [
                if (platformFor(account.platform) case final platform?) ...[
                  PlatformBadge(platform: platform, size: 20, showName: false),
                  const SizedBox(width: 8),
                ],
                Expanded(child: AutoDirectionText(account.displayName)),
              ],
            ),
            subtitle: account.status == AccountStatusDto.active
                ? null
                : Align(
                    alignment: AlignmentDirectional.centerStart,
                    child: StatusBadge(
                      tone: accountStatusTone(account.status),
                      label: accountStatusLabel(context, account.status),
                    ),
                  ),
          ),
      ],
    );
  }
}

/// Shows [TargetPickerSheet] in a bottom sheet with a Done button; returns the chosen IDs in
/// selection order, or null when dismissed.
Future<List<String>?> showTargetPickerSheet(BuildContext context, {required List<String> selected}) =>
    showModalBottomSheet<List<String>>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (sheetContext) {
        var current = [...selected];
        return StatefulBuilder(
          builder: (context, setSheetState) {
            final l = AppLocalizations.of(context);
            return SafeArea(
              top: false,
              child: ConstrainedBox(
                constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(context).height * 0.85),
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Flexible(
                        child: SingleChildScrollView(
                          child: TargetPickerSheet(
                            selected: selected,
                            onChanged: (next) {
                              current = [...next];
                              setSheetState(() {});
                            },
                          ),
                        ),
                      ),
                      const SizedBox(height: 8),
                      FilledButton(
                        key: const ValueKey('target-picker-done'),
                        onPressed: () => Navigator.of(sheetContext).pop(current),
                        child: Text(l.target_picker_done),
                      ),
                    ],
                  ),
                ),
              ),
            );
          },
        );
      },
    );
