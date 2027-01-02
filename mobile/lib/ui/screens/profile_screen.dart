import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:postit/api/exports.dart';
import 'package:go_router/go_router.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:postit/l10n/gen/app_localizations.dart';
import 'package:postit/state/ai.dart';
import 'package:postit/state/providers.dart';
import 'package:postit/state/push.dart';
import 'package:postit/state/workspace.dart';
import 'package:postit/ui/errors/messages.dart';
import 'package:postit/ui/compose/leave_guard.dart';
import 'package:postit/ui/format.dart';
import 'package:postit/ui/screens/server_picker_sheet.dart';
import 'package:postit/ui/theme/tokens.dart';
import 'package:postit/ui/widgets/account_card.dart';
import 'package:postit/ui/widgets/auto_text.dart';
import 'package:postit/ui/widgets/label_text.dart';
import 'package:postit/ui/widgets/legal_links.dart';
import 'package:postit/ui/widgets/workspace_switcher.dart';
import 'package:url_launcher/url_launcher.dart';

/// Disabled while signing out, so a second tap cannot start a second sign-out.
class _SignOutButton extends ConsumerStatefulWidget {
  const _SignOutButton();

  @override
  ConsumerState<_SignOutButton> createState() => _SignOutButtonState();
}

class _SignOutButtonState extends ConsumerState<_SignOutButton> {
  bool _busy = false;

  Future<void> _signOut() async {
    final manager = ref.read(sessionManagerProvider).value;
    if (manager == null) return;
    setState(() => _busy = true);
    try {
      if (!await confirmLeaveComposer(context, ref)) {
        if (mounted) setState(() => _busy = false);
        return;
      }
      if (!mounted) return;
      await ref.read(signOutControllerProvider).signOut();
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) =>
      OutlinedButton(onPressed: _busy ? null : _signOut, child: Text(AppLocalizations.of(context).action_sign_out));
}

class ProfileScreen extends ConsumerWidget {
  const ProfileScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l = AppLocalizations.of(context);
    final me = ref.watch(meProvider).value;
    if (me == null) return const SizedBox.shrink();
    final text = Theme.of(context).textTheme;
    final accountUrl = me.accountUrl;
    final isAdmin = me.role == RoleDto.admin;
    final access = ref.watch(workspaceAccessProvider);
    final showAi = ref.watch(aiAvailableProvider) == true && access.atLeast(DelegatedLevel.edit);
    return Scaffold(
      body: SafeArea(
        // The danger zone stays pinned under the scrolling settings, set apart from them.
        child: Column(
          children: [
            Expanded(
              child: ListView(
                padding: const EdgeInsets.all(16),
                children: [
                  Text(l.profile_title, style: text.headlineMedium),
                  const SizedBox(height: 16),
                  AccountCard(me: me),
                  if (isAdmin) ...[const SizedBox(height: 8), Card(child: const _AdminUsersTile())],
                  const SizedBox(height: 8),
                  const WorkspaceSwitcher(),
                  Text(l.profile_idp_note, style: text.bodySmall),
                  if (accountUrl != null)
                    TextButton.icon(
                      onPressed: () => launchUrl(Uri.parse(accountUrl), mode: LaunchMode.externalApplication),
                      icon: const Icon(LucideIcons.externalLink, size: 20),
                      label: Text(l.profile_manage_account),
                    ),
                  const SizedBox(height: 8),
                  Card(
                    child: Column(
                      children: [
                        ListTile(
                          leading: const Icon(LucideIcons.settings, size: 20),
                          title: Text(l.preferences_title),
                          trailing: const Icon(LucideIcons.chevronRight, size: 20),
                          onTap: () => context.go('/profile/preferences'),
                        ),
                        const Divider(height: 1),
                        ListTile(
                          leading: const Icon(LucideIcons.atSign, size: 20),
                          title: Text(l.accounts_title),
                          trailing: const Icon(LucideIcons.chevronRight, size: 20),
                          onTap: () => context.go('/profile/accounts'),
                        ),
                        const Divider(height: 1),
                        ListTile(
                          key: const ValueKey('profile-contacts'),
                          leading: const Icon(LucideIcons.contactRound, size: 20),
                          title: Text(l.contacts_title),
                          trailing: const Icon(LucideIcons.chevronRight, size: 20),
                          onTap: () => context.go('/profile/contacts'),
                        ),
                        if (showAi) ...[
                          const Divider(height: 1),
                          ListTile(
                            key: const ValueKey('profile-ai'),
                            leading: const Icon(LucideIcons.sparkles, size: 20),
                            title: Text(l.ai_providers_title),
                            trailing: const Icon(LucideIcons.chevronRight, size: 20),
                            onTap: () => context.go('/profile/ai'),
                          ),
                        ],
                        const Divider(height: 1),
                        ListTile(
                          leading: const Icon(LucideIcons.tags, size: 20),
                          title: Text(l.accounts_groups),
                          trailing: const Icon(LucideIcons.chevronRight, size: 20),
                          onTap: () => context.go('/profile/target-groups'),
                        ),
                        const Divider(height: 1),
                        ListTile(
                          key: const ValueKey('profile-media'),
                          leading: const Icon(LucideIcons.image, size: 20),
                          title: Text(l.media_title),
                          trailing: const Icon(LucideIcons.chevronRight, size: 20),
                          onTap: () => context.go('/profile/media'),
                        ),
                        const Divider(height: 1),
                        ListTile(
                          key: const ValueKey('profile-campaigns'),
                          leading: const Icon(LucideIcons.megaphone, size: 20),
                          title: Text(l.campaigns_title),
                          trailing: const Icon(LucideIcons.chevronRight, size: 20),
                          onTap: () => context.go('/profile/campaigns'),
                        ),
                        const Divider(height: 1),
                        ListTile(
                          key: const ValueKey('profile-brand'),
                          leading: const Icon(LucideIcons.palette, size: 20),
                          title: Text(l.brand_title),
                          trailing: const Icon(LucideIcons.chevronRight, size: 20),
                          onTap: () => context.go('/profile/brand'),
                        ),
                        const Divider(height: 1),
                        ListTile(
                          leading: const Icon(LucideIcons.shieldCheck, size: 20),
                          title: Text(l.delegations_title),
                          trailing: const Icon(LucideIcons.chevronRight, size: 20),
                          onTap: () => context.go('/profile/delegations'),
                        ),
                        const Divider(height: 1),
                        ListTile(
                          leading: const Icon(LucideIcons.server, size: 20),
                          title: Text(l.profile_server),
                          subtitle: Text(ref.watch(activeServerUrlProvider).toString(), style: text.labelSmall),
                          trailing: TextButton(
                            onPressed: () => showServerPickerSheet(context),
                            child: Text(l.server_change),
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 16),
                  const LegalSettingsCard(),
                ],
              ),
            ),
            const Divider(height: 1),
            Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  const _SignOutButton(),
                  const SizedBox(height: 16),
                  LabelText(l.profile_danger_zone, color: context.tokens.danger),
                  const SizedBox(height: 8),
                  OutlinedButton(
                    style: OutlinedButton.styleFrom(foregroundColor: context.tokens.danger),
                    onPressed: () => showDialog<void>(
                      context: context,
                      builder: (_) => _DeleteAccountDialog(displayName: me.displayName),
                    ),
                    child: Text(l.profile_delete_button),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _AdminUsersTile extends ConsumerWidget {
  const _AdminUsersTile();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l = AppLocalizations.of(context);
    final pending = ref.watch(pendingCountProvider).value ?? 0;
    return ListTile(
      leading: const Icon(LucideIcons.users, size: 20),
      title: Text(l.nav_users),
      trailing: pending > 0 ? Badge(label: Text(formatNumber(context, pending))) : null,
      onTap: () => context.go('/profile/users'),
    );
  }
}

class _DeleteAccountDialog extends ConsumerStatefulWidget {
  const _DeleteAccountDialog({required this.displayName});
  final String displayName;

  @override
  ConsumerState<_DeleteAccountDialog> createState() => _DeleteAccountDialogState();
}

class _DeleteAccountDialogState extends ConsumerState<_DeleteAccountDialog> {
  final _controller = TextEditingController();
  bool _busy = false;
  String? _error;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  Future<void> _delete() async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await ref.read(meRepositoryProvider).delete(_controller.text);
      if (mounted) Navigator.of(context).pop();
      // The endpoints went with the account: never call DELETE for them.
      await ref.read(signOutControllerProvider).signOut(deleteRemote: false);
    } on Object catch (e) {
      if (mounted) setState(() => _error = messageFor(context, e));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final matches = _controller.text == widget.displayName;
    return AlertDialog(
      title: Text(l.profile_delete_title),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(l.profile_delete_body(isolate(widget.displayName))),
          const SizedBox(height: 12),
          TextField(controller: _controller, autofocus: true, onChanged: (_) => setState(() {})),
          if (_error != null) Padding(padding: const EdgeInsetsDirectional.only(top: 8), child: Text(_error!)),
        ],
      ),
      actions: [
        TextButton(onPressed: () => Navigator.of(context).pop(), child: Text(l.action_cancel)),
        FilledButton(
          style: FilledButton.styleFrom(backgroundColor: context.tokens.danger),
          onPressed: matches && !_busy ? _delete : null,
          child: Text(l.profile_delete_confirm),
        ),
      ],
    );
  }
}
