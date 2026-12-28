import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:postit/api/exports.dart';
import 'package:postit/data/repositories/delegations_repository.dart';
import 'package:postit/l10n/gen/app_localizations.dart';
import 'package:postit/state/delegations.dart';
import 'package:postit/state/user_preferences.dart';
import 'package:postit/state/workspace.dart';
import 'package:postit/ui/errors/messages.dart';
import 'package:postit/ui/format.dart';
import 'package:postit/ui/theme/tokens.dart';
import 'package:postit/ui/widgets/auto_text.dart';
import 'package:postit/ui/widgets/workspace_switcher.dart';
import 'package:timezone/timezone.dart' as tz;

enum _DelegationsTab { granted, received }

String _levelLabel(AppLocalizations l, LevelDto level) => switch (level) {
  LevelDto.edit => l.delegations_level_edit,
  LevelDto.publish => l.delegations_level_publish,
  _ => l.delegations_level_view,
};

String _levelHelp(AppLocalizations l, String level) => switch (level) {
  'edit' => l.delegations_level_help_edit,
  'publish' => l.delegations_level_help_publish,
  _ => l.delegations_level_help_view,
};

String _accountsLabel(BuildContext context, AppLocalizations l, DelegationDto d) => d.allAccounts
    ? l.delegations_accounts_all
    : l.delegations_accounts_some(d.accountIds.length, formatNumber(context, d.accountIds.length));

String _expiryLabel(BuildContext context, AppLocalizations l, DelegationDto d, String zone) =>
    d.expiresAt == null ? l.delegations_expiry_never : formatDate(context, d.expiresAt!, zone: zone);

Future<bool> _confirmAction(
  BuildContext context, {
  required String title,
  required String body,
  required String confirmText,
}) async {
  final result = await showDialog<bool>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: Text(title),
      content: Text(body),
      actions: [
        TextButton(
          key: const ValueKey('dialog-cancel'),
          onPressed: () => Navigator.of(ctx).pop(false),
          child: Text(AppLocalizations.of(ctx).action_cancel),
        ),
        FilledButton(
          key: const ValueKey('dialog-confirm'),
          style: FilledButton.styleFrom(backgroundColor: ctx.tokens.danger),
          onPressed: () => Navigator.of(ctx).pop(true),
          child: Text(confirmText),
        ),
      ],
    ),
  );
  return result ?? false;
}

class DelegationsScreen extends ConsumerWidget {
  const DelegationsScreen({super.key, this.tabParam});
  final String? tabParam;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l = AppLocalizations.of(context);
    final access = ref.watch(workspaceAccessProvider);
    final tab = access.own && tabParam != 'received' ? _DelegationsTab.granted : _DelegationsTab.received;
    void changed() {
      ref
        ..invalidate(delegationsProvider(false))
        ..invalidate(delegationsProvider(true))
        ..invalidate(workspacesProvider);
    }

    return Scaffold(
      appBar: AppBar(title: Text(l.delegations_title)),
      body: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (access.own)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 4),
              child: SegmentedButton<_DelegationsTab>(
                showSelectedIcon: false,
                segments: [
                  ButtonSegment(value: _DelegationsTab.granted, label: Text(l.delegations_tab_granted)),
                  ButtonSegment(value: _DelegationsTab.received, label: Text(l.delegations_tab_received)),
                ],
                selected: {tab},
                onSelectionChanged: (selected) => context.go('/profile/delegations?tab=${selected.single.name}'),
              ),
            )
          else
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 16, 16, 4),
              child: Text(l.delegations_tab_received, style: Theme.of(context).textTheme.titleLarge),
            ),
          Expanded(
            child: tab == _DelegationsTab.granted ? _GrantedTab(onChanged: changed) : _ReceivedTab(onChanged: changed),
          ),
        ],
      ),
    );
  }
}

class _GrantedTab extends ConsumerStatefulWidget {
  const _GrantedTab({required this.onChanged});
  final VoidCallback onChanged;

  @override
  ConsumerState<_GrantedTab> createState() => _GrantedTabState();
}

class _GrantedTabState extends ConsumerState<_GrantedTab> {
  final _scroll = ScrollController();

  @override
  void initState() {
    super.initState();
    _scroll.addListener(() {
      if (_scroll.position.extentAfter < 300) ref.read(delegationsProvider(false).notifier).loadMore();
    });
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  Future<void> _openSheet(DelegationDto? grant) async {
    final changed = await showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      builder: (_) => _GrantSheet(grant: grant),
    );
    if (changed == true && mounted) widget.onChanged();
  }

  Future<void> _refresh() async {
    try {
      await ref.read(delegationsProvider(false).notifier).refresh();
    } on Object {
      // The provider state owns the error.
    }
  }

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final zone = ref.watch(zoneProvider);
    final list = ref.watch(delegationsProvider(false));
    return switch (list) {
      AsyncData(:final value) => RefreshIndicator(
        onRefresh: _refresh,
        child: Builder(
          builder: (context) {
            final showEmpty = value.items.isEmpty;
            final itemCount = 1 + (showEmpty ? 1 : value.items.length + (value.hasMore ? 1 : 0));
            return ListView.builder(
              controller: _scroll,
              physics: const AlwaysScrollableScrollPhysics(),
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
              itemCount: itemCount,
              itemBuilder: (context, i) {
                if (i == 0) {
                  return Padding(
                    padding: const EdgeInsets.only(bottom: 12),
                    child: Align(
                      alignment: AlignmentDirectional.centerStart,
                      child: FilledButton(
                        key: const ValueKey('give-access'),
                        onPressed: () => _openSheet(null),
                        child: Text(l.delegations_grant_open),
                      ),
                    ),
                  );
                }
                if (showEmpty) {
                  return Padding(
                    padding: const EdgeInsets.all(24),
                    child: Center(child: Text(l.delegations_granted_empty)),
                  );
                }
                final j = i - 1;
                if (j >= value.items.length) {
                  if (value.moreError != null) {
                    return Column(
                      children: [
                        Text(l.users_load_more_failed),
                        TextButton(
                          onPressed: () => ref.read(delegationsProvider(false).notifier).loadMore(retry: true),
                          child: Text(l.action_retry),
                        ),
                      ],
                    );
                  }
                  return const Padding(
                    padding: EdgeInsets.all(16),
                    child: Center(child: CircularProgressIndicator()),
                  );
                }
                final d = value.items[j];
                final text = Theme.of(context).textTheme;
                return Card(
                  child: ListTile(
                    title: AutoDirectionText(d.delegate.displayName),
                    subtitle: Text(
                      '${_levelLabel(l, d.level)} · ${_accountsLabel(context, l, d)} · '
                      '${_expiryLabel(context, l, d, zone)} · '
                      '${d.delegate.status == StatusDto.active ? l.delegations_status_active : l.delegations_status_paused}',
                      style: text.bodySmall,
                    ),
                    trailing: TextButton(
                      key: ValueKey('edit-${d.id}'),
                      onPressed: () => _openSheet(d),
                      child: Text(l.action_edit),
                    ),
                  ),
                );
              },
            );
          },
        ),
      ),
      AsyncError(:final error) => Center(child: Text(messageFor(context, error))),
      _ => const Center(child: CircularProgressIndicator()),
    };
  }
}

class _ReceivedTab extends ConsumerStatefulWidget {
  const _ReceivedTab({required this.onChanged});
  final VoidCallback onChanged;

  @override
  ConsumerState<_ReceivedTab> createState() => _ReceivedTabState();
}

class _ReceivedTabState extends ConsumerState<_ReceivedTab> {
  final _scroll = ScrollController();
  String? _error;

  @override
  void initState() {
    super.initState();
    _scroll.addListener(() {
      if (_scroll.position.extentAfter < 300) ref.read(delegationsProvider(true).notifier).loadMore();
    });
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  Future<void> _refresh() async {
    try {
      await ref.read(delegationsProvider(true).notifier).refresh();
    } on Object {
      // The provider state owns the error.
    }
  }

  Future<void> _leave(DelegationDto d, String name) async {
    final l = AppLocalizations.of(context);
    final ok = await _confirmAction(
      context,
      title: l.delegations_leave_title,
      body: l.delegations_leave_confirm(isolate(name)),
      confirmText: l.delegations_leave_label,
    );
    if (!ok || !mounted) return;
    try {
      await ref.read(delegationsRepositoryProvider).leave(d.id);
      if (ref.read(activeWorkspaceOwnerIdProvider) == d.owner.id) {
        ref.read(activeWorkspaceOwnerIdProvider.notifier).switchTo(null);
      }
      if (mounted) setState(() => _error = null);
      widget.onChanged();
    } on Object catch (e) {
      if (mounted) setState(() => _error = messageFor(context, e));
    }
  }

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final zone = ref.watch(zoneProvider);
    final list = ref.watch(delegationsProvider(true));
    final active = ref.watch(activeWorkspaceOwnerIdProvider);
    return switch (list) {
      AsyncData(:final value) => RefreshIndicator(
        onRefresh: _refresh,
        child: Builder(
          builder: (context) {
            final owners = [for (final d in value.items) d.owner];
            final showEmpty = value.items.isEmpty;
            final itemCount = showEmpty ? 1 : value.items.length + (value.hasMore ? 1 : 0);
            return ListView.builder(
              controller: _scroll,
              physics: const AlwaysScrollableScrollPhysics(),
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 24),
              itemCount: itemCount,
              itemBuilder: (context, i) {
                if (showEmpty) {
                  return Padding(
                    padding: const EdgeInsets.all(24),
                    child: Column(
                      children: [
                        Text(l.delegations_received_empty),
                        if (_error != null) Padding(padding: const EdgeInsets.only(top: 8), child: Text(_error!)),
                      ],
                    ),
                  );
                }
                if (i >= value.items.length) {
                  if (value.moreError != null) {
                    return Column(
                      children: [
                        Text(l.users_load_more_failed),
                        TextButton(
                          onPressed: () => ref.read(delegationsProvider(true).notifier).loadMore(retry: true),
                          child: Text(l.action_retry),
                        ),
                      ],
                    );
                  }
                  return const Padding(
                    padding: EdgeInsets.all(16),
                    child: Center(child: CircularProgressIndicator()),
                  );
                }
                final d = value.items[i];
                final name = workspaceOwnerLabel(d.owner, owners);
                return Card(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      ListTile(
                        title: AutoDirectionText(name),
                        subtitle: Text(
                          '${_levelLabel(l, d.level)} · ${_accountsLabel(context, l, d)} · '
                          '${_expiryLabel(context, l, d, zone)}',
                          style: Theme.of(context).textTheme.bodySmall,
                        ),
                      ),
                      Padding(
                        padding: const EdgeInsetsDirectional.fromSTEB(16, 0, 16, 8),
                        child: Wrap(
                          spacing: 8,
                          runSpacing: 4,
                          children: [
                            OutlinedButton(
                              key: ValueKey('open-${d.id}'),
                              onPressed: active == d.owner.id
                                  ? null
                                  : () => ref.read(activeWorkspaceOwnerIdProvider.notifier).switchTo(d.owner.id),
                              child: Text(l.delegations_open_workspace),
                            ),
                            OutlinedButton(
                              key: ValueKey('leave-${d.id}'),
                              onPressed: () => _leave(d, name),
                              child: Text(l.delegations_leave_label),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                );
              },
            );
          },
        ),
      ),
      AsyncError(:final error) => Center(child: Text(messageFor(context, error))),
      _ => const Center(child: CircularProgressIndicator()),
    };
  }
}

class _GrantSheet extends ConsumerStatefulWidget {
  const _GrantSheet({this.grant});
  final DelegationDto? grant;

  @override
  ConsumerState<_GrantSheet> createState() => _GrantSheetState();
}

class _GrantSheetState extends ConsumerState<_GrantSheet> {
  late final TextEditingController _emailController;
  Timer? _debounce;
  LookupUserDto? _found;
  String? _lookedFor;
  bool _lookupDone = false;
  Object? _lookupError;
  late String _level;
  late bool _allAccounts;
  late Set<String> _chosen;
  DateTime? _expiry;
  bool _busy = false;
  String? _error;

  bool get _editing => widget.grant != null;

  @override
  void initState() {
    super.initState();
    _emailController = TextEditingController();
    _level = widget.grant?.level.toJson() ?? LevelDto.view.toJson();
    _allAccounts = widget.grant?.allAccounts ?? true;
    _chosen = {...?widget.grant?.accountIds};
    final expires = widget.grant?.expiresAt;
    if (expires != null) {
      final wall = wallTime(expires, ref.read(zoneProvider));
      _expiry = DateTime(wall.year, wall.month, wall.day);
    }
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _emailController.dispose();
    super.dispose();
  }

  void _emailChanged(String value) {
    _debounce?.cancel();
    final email = value.trim();
    if (email.isEmpty) {
      setState(() {
        _found = null;
        _lookedFor = null;
        _lookupDone = false;
        _lookupError = null;
      });
      return;
    }
    _debounce = Timer(const Duration(milliseconds: 400), () => _lookup(email));
  }

  Future<void> _lookup(String email) async {
    if (!mounted) return;
    setState(() {
      _lookupError = null;
      _lookupDone = false;
      _lookedFor = email;
    });
    try {
      final found = await ref.read(delegationsRepositoryProvider).lookup(email);
      if (!mounted || _emailController.text.trim() != email) return;
      setState(() {
        _found = found;
        _lookupDone = true;
      });
    } on Object catch (e) {
      if (!mounted || _emailController.text.trim() != email) return;
      setState(() {
        _found = null;
        _lookupError = e;
        _lookupDone = true;
      });
    }
  }

  List<String> _orderedChosen(List<AccountDto>? accounts) {
    final ordered = <String>[];
    if (accounts != null) {
      for (final a in accounts) {
        if (_chosen.contains(a.id)) ordered.add(a.id);
      }
    }
    // Keep account IDs that are not in the visible page, so an unrelated edit does not drop them.
    for (final id in _chosen) {
      if (!ordered.contains(id)) ordered.add(id);
    }
    return ordered;
  }

  DateTime _endOfDayUtc(DateTime date, String zone) {
    ensureTimeZonesInitialized();
    try {
      return tz.TZDateTime(tz.getLocation(zone), date.year, date.month, date.day, 23, 59).toUtc();
    } on Object {
      return DateTime(date.year, date.month, date.day, 23, 59).toUtc();
    }
  }

  bool _sameDay(DateTime a, DateTime instant, String zone) {
    final b = wallTime(instant, zone);
    return a.year == b.year && a.month == b.month && a.day == b.day;
  }

  AccountLimitPatch _limitPatch(List<AccountDto>? accounts, DelegationDto? grant) {
    if (_allAccounts) {
      if (grant != null && grant.allAccounts) return const AccountLimitPatch.keep();
      return const AccountLimitPatch.all();
    }
    final chosen = _orderedChosen(accounts);
    if (grant != null && !grant.allAccounts) {
      final same = grant.accountIds.length == chosen.length && grant.accountIds.toSet().containsAll(chosen);
      if (same) return const AccountLimitPatch.keep();
    }
    return AccountLimitPatch.only(chosen);
  }

  Future<void> _pickDate() async {
    final zone = ref.read(zoneProvider);
    ensureTimeZonesInitialized();
    DateTime today;
    try {
      final now = tz.TZDateTime.now(tz.getLocation(zone));
      today = DateTime(now.year, now.month, now.day);
    } on Object {
      final now = DateTime.now();
      today = DateTime(now.year, now.month, now.day);
    }
    var initial = _expiry ?? today.add(const Duration(days: 7));
    if (initial.isBefore(today)) initial = today;
    final picked = await showDatePicker(
      context: context,
      initialDate: initial,
      firstDate: today,
      lastDate: today.add(const Duration(days: 365 * 5)),
    );
    if (picked != null && mounted) setState(() => _expiry = picked);
  }

  Future<void> _submit(List<AccountDto>? accounts) async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final repo = ref.read(delegationsRepositoryProvider);
      final level = LevelDto.fromJson(_level);
      final zone = ref.read(zoneProvider);
      if (_editing) {
        final grant = widget.grant!;
        final limit = _limitPatch(accounts, grant);
        final ExpiryPatch expiryPatch;
        if (_expiry == null) {
          expiryPatch = grant.expiresAt == null ? const ExpiryPatch.keep() : const ExpiryPatch.clear();
        } else if (grant.expiresAt != null && _sameDay(_expiry!, grant.expiresAt!, zone)) {
          expiryPatch = const ExpiryPatch.keep();
        } else {
          expiryPatch = ExpiryPatch.set(_endOfDayUtc(_expiry!, zone));
        }
        await repo.change(grant.id, level: level, accounts: limit, expiresAt: expiryPatch);
      } else {
        final found = _found;
        if (found == null) return;
        await repo.grant(
          delegateId: found.id,
          level: level,
          accountIds: _allAccounts ? null : _orderedChosen(accounts),
          expiresAt: _expiry == null ? null : _endOfDayUtc(_expiry!, zone),
        );
      }
      if (mounted) Navigator.of(context).pop(true);
    } on Object catch (e) {
      if (mounted) setState(() => _error = messageFor(context, e));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _revoke() async {
    final grant = widget.grant;
    if (grant == null) return;
    final l = AppLocalizations.of(context);
    final ok = await _confirmAction(
      context,
      title: l.delegations_revoke_title,
      body: l.delegations_revoke_confirm(isolate(grant.delegate.displayName)),
      confirmText: l.delegations_revoke_button,
    );
    if (!ok || !mounted) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await ref.read(delegationsRepositoryProvider).revoke(grant.id);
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
    final accounts = ref.watch(delegationAccountsProvider);
    final canSubmit = !_busy && (_editing || _found != null) && (_allAccounts || accounts.hasValue);
    final accountList = accounts.value;

    return Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
      child: SafeArea(
        top: false,
        child: ConstrainedBox(
          constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(context).height * 0.92),
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(20, 20, 20, 20),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(_editing ? l.delegations_grant_edit_title : l.delegations_grant_title, style: text.headlineSmall),
                const SizedBox(height: 8),
                Text(
                  _editing
                      ? l.delegations_grant_edit_body(isolate(widget.grant!.delegate.displayName))
                      : l.delegations_grant_body,
                  style: text.bodySmall,
                ),
                if (!_editing) ...[
                  const SizedBox(height: 16),
                  Text(l.delegations_grant_email, style: text.labelSmall),
                  const SizedBox(height: 4),
                  TextField(
                    key: const ValueKey('delegation-email'),
                    controller: _emailController,
                    keyboardType: TextInputType.emailAddress,
                    autocorrect: false,
                    textDirection: TextDirection.ltr,
                    decoration: const InputDecoration(),
                    onChanged: _emailChanged,
                    onSubmitted: (value) {
                      _debounce?.cancel();
                      _lookup(value.trim());
                    },
                  ),
                  if (_lookedFor != null && _lookupDone) ...[
                    const SizedBox(height: 6),
                    if (_found != null)
                      Text(l.delegations_grant_found(isolate(_found!.displayName)), style: text.bodySmall)
                    else if (_lookupError != null)
                      Text(messageFor(context, _lookupError!), style: TextStyle(color: colors.danger))
                    else
                      Text(l.delegations_grant_not_found, style: TextStyle(color: colors.danger)),
                  ],
                ],
                const SizedBox(height: 16),
                Text(l.delegations_grant_level, style: text.labelSmall),
                const SizedBox(height: 4),
                DropdownButton<String>(
                  key: const ValueKey('grant-level'),
                  value: _level,
                  isExpanded: true,
                  items: [
                    for (final level in ['view', 'edit', 'publish'])
                      DropdownMenuItem(value: level, child: Text(_levelLabel(l, LevelDto.fromJson(level)))),
                  ],
                  onChanged: (value) {
                    if (value != null) setState(() => _level = value);
                  },
                ),
                Text(_levelHelp(l, _level), style: text.bodySmall),
                const SizedBox(height: 16),
                Text(l.delegations_grant_accounts, style: text.labelSmall),
                ListTile(
                  key: const ValueKey('grant-scope-all'),
                  contentPadding: EdgeInsets.zero,
                  dense: true,
                  leading: Icon(_allAccounts ? LucideIcons.circleDot : LucideIcons.circle, size: 20),
                  title: Text(l.delegations_grant_all_accounts),
                  onTap: () => setState(() => _allAccounts = true),
                ),
                ListTile(
                  key: const ValueKey('grant-scope-only'),
                  contentPadding: EdgeInsets.zero,
                  dense: true,
                  leading: Icon(!_allAccounts ? LucideIcons.circleDot : LucideIcons.circle, size: 20),
                  title: Text(l.delegations_grant_chosen_accounts),
                  onTap: () => setState(() => _allAccounts = false),
                ),
                if (!_allAccounts) ...[
                  if (accounts.hasValue)
                    for (final account in accounts.value!)
                      CheckboxListTile(
                        key: ValueKey('account-${account.id}'),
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
                      )
                  else if (accounts.isLoading)
                    const Padding(
                      padding: EdgeInsets.all(12),
                      child: Center(child: CircularProgressIndicator()),
                    )
                  else if (accounts.hasError)
                    Padding(
                      padding: const EdgeInsets.all(12),
                      child: Text(messageFor(context, accounts.error!), style: TextStyle(color: colors.danger)),
                    ),
                ],
                const SizedBox(height: 16),
                Text(l.delegations_grant_expiry, style: text.labelSmall),
                Row(
                  children: [
                    Expanded(child: Text(_expiry == null ? l.delegations_expiry_never : formatDate(context, _expiry!))),
                    TextButton(onPressed: _pickDate, child: Text(l.action_edit)),
                    if (_expiry != null)
                      TextButton(
                        onPressed: () => setState(() => _expiry = null),
                        child: Text(l.delegations_expiry_never),
                      ),
                  ],
                ),
                Text(l.delegations_grant_expiry_help, style: text.bodySmall),
                if (_error != null)
                  Padding(
                    padding: const EdgeInsets.only(top: 12),
                    child: Text(_error!, style: TextStyle(color: colors.danger)),
                  ),
                if (_editing) ...[
                  const SizedBox(height: 16),
                  OutlinedButton(
                    key: const ValueKey('revoke-access'),
                    style: OutlinedButton.styleFrom(foregroundColor: colors.danger),
                    onPressed: _busy ? null : _revoke,
                    child: Text(l.delegations_revoke_button),
                  ),
                ],
                const SizedBox(height: 16),
                Row(
                  children: [
                    Expanded(
                      child: OutlinedButton(
                        key: const ValueKey('delegation-cancel'),
                        onPressed: _busy ? null : () => Navigator.of(context).pop(false),
                        child: Text(l.action_cancel),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: FilledButton(
                        key: const ValueKey('delegation-submit'),
                        onPressed: canSubmit ? () => _submit(accountList) : null,
                        child: _busy
                            ? const SizedBox.square(dimension: 20, child: CircularProgressIndicator(strokeWidth: 2))
                            : Text(_editing ? l.action_save : l.delegations_grant_submit),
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
