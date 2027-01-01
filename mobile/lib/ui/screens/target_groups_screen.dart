import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:postit/api/exports.dart';
import 'package:postit/l10n/gen/app_localizations.dart';
import 'package:postit/state/accounts.dart';
import 'package:postit/state/target_groups.dart';
import 'package:postit/state/workspace.dart';
import 'package:postit/ui/errors/messages.dart';
import 'package:postit/ui/theme/tokens.dart';
import 'package:postit/ui/widgets/auto_text.dart';
import 'package:postit/ui/widgets/confirm_dialog.dart';
import 'package:postit/ui/widgets/load_error.dart';

class TargetGroupsScreen extends ConsumerStatefulWidget {
  const TargetGroupsScreen({super.key});

  @override
  ConsumerState<TargetGroupsScreen> createState() => _TargetGroupsScreenState();
}

class _TargetGroupsScreenState extends ConsumerState<TargetGroupsScreen> {
  String? _error;

  @override
  void initState() {
    super.initState();
    refreshAccountsOnOpen(ref);
  }

  Future<void> _openSheet(TargetGroupDto? group, List<AccountDto> accounts) async {
    final changed = await showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (_) => _TargetGroupSheet(group: group, accounts: accounts),
    );
    if (changed == true && mounted) {
      setState(() => _error = null);
      ref.invalidate(targetGroupsProvider);
    }
  }

  Future<void> _delete(TargetGroupDto group) async {
    final l = AppLocalizations.of(context);
    final ok = await confirmAction(
      context,
      title: l.target_groups_delete_title,
      body: l.target_groups_delete_body(isolate(group.name)),
      confirmText: l.target_groups_delete_button,
    );
    if (!ok || !mounted) return;
    try {
      await ref.read(targetGroupsRepositoryProvider).delete(group.id);
      ref.invalidate(targetGroupsProvider);
      if (mounted) setState(() => _error = null);
    } on Object catch (e) {
      if (mounted) setState(() => _error = messageFor(context, e));
    }
  }

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final text = Theme.of(context).textTheme;
    final colors = context.tokens;
    final access = ref.watch(workspaceAccessProvider);
    final canEdit = access.atLeast(DelegatedLevel.edit);
    final groups = ref.watch(targetGroupsProvider);
    final accountsState = ref.watch(accountsProvider);
    final accounts = accountsState.value?.items ?? const <AccountDto>[];
    // Without the accounts the sheet has nothing to choose from.
    final canOpen = accountsState is AsyncData;
    final names = {for (final a in accounts) a.id: a.displayName};

    return Scaffold(
      appBar: AppBar(title: Text(l.target_groups_title)),
      body: switch (groups) {
        AsyncData(:final value) => RefreshIndicator(
          onRefresh: () async {
            ref
              ..invalidate(accountsProvider)
              ..invalidate(targetGroupsProvider);
            await ref.read(targetGroupsProvider.future);
          },
          child: SingleChildScrollView(
            physics: const AlwaysScrollableScrollPhysics(),
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(l.target_groups_intro, style: text.bodySmall),
                if (canEdit) ...[
                  const SizedBox(height: 12),
                  Align(
                    alignment: AlignmentDirectional.centerStart,
                    child: FilledButton(
                      key: const ValueKey('group-new'),
                      onPressed: canOpen ? () => _openSheet(null, accounts) : null,
                      child: Text(l.target_groups_create),
                    ),
                  ),
                ],
                if (canEdit && accountsState is AsyncError)
                  LoadError(state: accountsState, onRetry: () => ref.invalidate(accountsProvider)),
                if (_error != null)
                  Padding(
                    padding: const EdgeInsets.only(top: 12),
                    child: Text(_error!, style: TextStyle(color: colors.danger)),
                  ),
                const SizedBox(height: 12),
                if (value.isEmpty)
                  Padding(
                    padding: const EdgeInsets.all(24),
                    child: Center(child: Text(l.target_groups_empty)),
                  )
                else
                  for (final group in value)
                    Card(
                      key: ValueKey('group-${group.id}'),
                      child: Padding(
                        padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            AutoDirectionText(group.name, style: text.titleMedium),
                            const SizedBox(height: 6),
                            if (group.accountIds.isEmpty)
                              Text(l.target_groups_no_accounts, style: text.bodySmall)
                            else
                              Wrap(
                                spacing: 6,
                                runSpacing: 4,
                                children: [
                                  for (final id in group.accountIds) Chip(label: AutoDirectionText(names[id] ?? '…')),
                                ],
                              ),
                            if (canEdit) ...[
                              const SizedBox(height: 8),
                              Wrap(
                                spacing: 8,
                                children: [
                                  OutlinedButton(
                                    key: ValueKey('group-edit-${group.id}'),
                                    onPressed: canOpen ? () => _openSheet(group, accounts) : null,
                                    child: Text(l.action_edit),
                                  ),
                                  OutlinedButton(
                                    key: ValueKey('group-delete-${group.id}'),
                                    style: OutlinedButton.styleFrom(foregroundColor: colors.danger),
                                    onPressed: () => _delete(group),
                                    child: Text(l.action_delete),
                                  ),
                                ],
                              ),
                            ],
                          ],
                        ),
                      ),
                    ),
              ],
            ),
          ),
        ),
        AsyncError() => LoadError(state: groups, onRetry: () => ref.invalidate(targetGroupsProvider)),
        _ => const Center(child: CircularProgressIndicator()),
      },
    );
  }
}

class _TargetGroupSheet extends ConsumerStatefulWidget {
  const _TargetGroupSheet({this.group, required this.accounts});
  final TargetGroupDto? group;
  final List<AccountDto> accounts;

  @override
  ConsumerState<_TargetGroupSheet> createState() => _TargetGroupSheetState();
}

class _TargetGroupSheetState extends ConsumerState<_TargetGroupSheet> {
  late final TextEditingController _name;
  late final Set<String> _chosen;
  bool _busy = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _name = TextEditingController(text: widget.group?.name ?? '');
    _chosen = {...?widget.group?.accountIds};
  }

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    final name = _name.text.trim();
    if (name.isEmpty) return;
    final ordered = [
      for (final account in widget.accounts)
        if (_chosen.contains(account.id)) account.id,
    ];
    // Members the list does not show, such as disconnected accounts, stay in the group.
    ordered.addAll(_chosen.difference(ordered.toSet()));
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final repo = ref.read(targetGroupsRepositoryProvider);
      final group = widget.group;
      if (group == null) {
        await repo.create(name: name, accountIds: ordered);
      } else {
        await repo.replace(group.id, name: name, accountIds: ordered);
      }
      if (mounted) Navigator.of(context).pop(true);
    } on Object catch (e) {
      if (mounted) setState(() => _error = messageFor(context, e));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final text = Theme.of(context).textTheme;
    final colors = context.tokens;
    final editing = widget.group != null;
    return Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
      child: SafeArea(
        top: false,
        child: ConstrainedBox(
          constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(context).height * 0.9),
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(20, 20, 20, 20),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  editing ? l.target_groups_dialog_edit_title : l.target_groups_dialog_create_title,
                  style: text.headlineSmall,
                ),
                const SizedBox(height: 12),
                Text(l.target_groups_dialog_name, style: text.labelSmall),
                const SizedBox(height: 4),
                TextField(
                  key: const ValueKey('group-name'),
                  controller: _name,
                  maxLength: 100,
                  onChanged: (_) => setState(() {}),
                ),
                const SizedBox(height: 12),
                Text(l.target_groups_dialog_accounts, style: text.labelSmall),
                if (widget.accounts.isEmpty)
                  Padding(padding: const EdgeInsets.all(12), child: Text(l.target_groups_dialog_none))
                else
                  for (final account in widget.accounts)
                    CheckboxListTile(
                      key: ValueKey('group-account-${account.id}'),
                      contentPadding: EdgeInsets.zero,
                      dense: true,
                      controlAffinity: ListTileControlAffinity.leading,
                      title: AutoDirectionText(account.displayName),
                      value: _chosen.contains(account.id),
                      onChanged: (on) {
                        setState(() {
                          if (on == true) {
                            _chosen.add(account.id);
                          } else {
                            _chosen.remove(account.id);
                          }
                        });
                      },
                    ),
                if (_error != null)
                  Padding(
                    padding: const EdgeInsets.only(top: 8),
                    child: Text(_error!, style: TextStyle(color: colors.danger)),
                  ),
                const SizedBox(height: 16),
                Row(
                  children: [
                    Expanded(
                      child: OutlinedButton(
                        key: const ValueKey('group-cancel'),
                        onPressed: _busy ? null : () => Navigator.of(context).pop(false),
                        child: Text(l.action_cancel),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: FilledButton(
                        key: const ValueKey('group-save'),
                        onPressed: _busy || _name.text.trim().isEmpty ? null : _save,
                        child: _busy
                            ? const SizedBox.square(dimension: 20, child: CircularProgressIndicator(strokeWidth: 2))
                            : Text(l.target_groups_dialog_save),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
