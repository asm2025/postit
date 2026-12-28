import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:postit/api/exports.dart';
import 'package:postit/l10n/gen/app_localizations.dart';
import 'package:postit/data/deep_links/oauth_return_listener.dart';
import 'package:postit/state/accounts.dart';
import 'package:postit/state/platforms.dart';
import 'package:postit/state/providers.dart';
import 'package:postit/state/workspace.dart';
import 'package:postit/ui/errors/messages.dart';
import 'package:postit/ui/format.dart';
import 'package:postit/ui/labels.dart';
import 'package:postit/ui/theme/tokens.dart';
import 'package:postit/ui/widgets/auto_text.dart';
import 'package:postit/ui/widgets/load_error.dart';
import 'package:postit/ui/widgets/platform_badge.dart';
import 'package:postit/ui/widgets/status_badge.dart';

class AccountsScreen extends ConsumerWidget {
  const AccountsScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l = AppLocalizations.of(context);
    final access = ref.watch(workspaceAccessProvider);
    final list = ref.watch(accountsProvider);
    final platforms = ref.watch(platformsProvider).value ?? const <AgentDescriptor>[];

    AgentDescriptor? platformFor(String id) {
      for (final p in platforms) {
        if (p.platform.toJson() == id) return p;
      }
      return null;
    }

    return Scaffold(
      appBar: AppBar(title: Text(l.accounts_title)),
      body: switch (list) {
        AsyncData(:final value) => RefreshIndicator(
          onRefresh: () async {
            ref.invalidate(accountsProvider);
            if (ref.read(platformsProvider).hasError) ref.invalidate(platformsProvider);
            await ref.read(accountsProvider.future);
          },
          child: SingleChildScrollView(
            physics: const AlwaysScrollableScrollPhysics(),
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    if (access.own)
                      FilledButton(
                        key: const ValueKey('accounts-connect'),
                        onPressed: () {
                          ref.read(oauthResultCodeProvider.notifier).set(null);
                          context.go('/profile/accounts/connect');
                        },
                        child: Text(l.accounts_connect),
                      ),
                    if (access.own)
                      OutlinedButton(
                        key: const ValueKey('accounts-import'),
                        onPressed: () async {
                          final platforms = ref.read(platformsProvider).value ?? const <AgentDescriptor>[];
                          final chosen = await showModalBottomSheet<String>(
                            context: context,
                            builder: (sheetContext) => SafeArea(
                              child: ListView(
                                shrinkWrap: true,
                                children: [
                                  for (final p in platforms)
                                    if (p.connect.method == ConnectMethodMethod.credentials)
                                      ListTile(
                                        title: Text(p.displayName),
                                        onTap: () => Navigator.of(sheetContext).pop(p.platform.toJson() as String),
                                      ),
                                ],
                              ),
                            ),
                          );
                          if (chosen != null && context.mounted) {
                            context.go('/profile/accounts/import/$chosen');
                          }
                        },
                        child: Text(l.accounts_import_csv),
                      ),
                    OutlinedButton(
                      key: const ValueKey('accounts-groups'),
                      onPressed: () => context.go('/profile/target-groups'),
                      child: Text(l.accounts_groups),
                    ),
                  ],
                ),
                if (access.own) const _PendingConnectionsSection(),
                const SizedBox(height: 8),
                SwitchListTile(
                  key: const ValueKey('accounts-show-disconnected'),
                  contentPadding: EdgeInsets.zero,
                  title: Text(l.accounts_show_disconnected),
                  value: value.includeDisconnected,
                  onChanged: (on) => ref.read(accountsProvider.notifier).setIncludeDisconnected(on),
                ),
                if (value.items.isEmpty)
                  Padding(
                    padding: const EdgeInsets.all(24),
                    child: Center(child: Text(l.accounts_empty)),
                  )
                else
                  for (final account in value.items)
                    Card(
                      key: ValueKey('account-${account.id}'),
                      child: ListTile(
                        title: AutoDirectionText(account.displayName),
                        subtitle: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            if (platformFor(account.platform) case final platform?)
                              Padding(
                                padding: const EdgeInsets.only(top: 4),
                                child: PlatformBadge(platform: platform, size: 20),
                              )
                            else
                              Padding(
                                padding: const EdgeInsets.only(top: 4),
                                child: AutoDirectionText(account.platform),
                              ),
                            if (account.testAccount)
                              Padding(
                                padding: const EdgeInsets.only(top: 2),
                                child: Text(l.accounts_test, style: Theme.of(context).textTheme.labelSmall),
                              ),
                          ],
                        ),
                        trailing: StatusBadge(
                          tone: accountStatusTone(account.status),
                          label: accountStatusLabel(context, account.status),
                        ),
                        onTap: () => context.go('/profile/accounts/${account.id}'),
                      ),
                    ),
              ],
            ),
          ),
        ),
        AsyncError() => LoadError(state: list, onRetry: () => ref.invalidate(accountsProvider)),
        _ => const Center(child: CircularProgressIndicator()),
      },
    );
  }
}

class _PendingConnectionsSection extends ConsumerStatefulWidget {
  const _PendingConnectionsSection();

  @override
  ConsumerState<_PendingConnectionsSection> createState() => _PendingConnectionsSectionState();
}

class _PendingConnectionsSectionState extends ConsumerState<_PendingConnectionsSection> {
  String? _error;

  Future<void> _cancel(PendingSummaryDto pending) async {
    setState(() => _error = null);
    try {
      await ref.read(accountsRepositoryProvider).cancelPending(pending.pendingId);
      ref.invalidate(pendingConnectionsProvider);
    } on Object catch (e) {
      if (mounted) setState(() => _error = messageFor(context, e));
    }
  }

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final pending = ref.watch(pendingConnectionsProvider);
    final rows = pending.value ?? const <PendingSummaryDto>[];
    if (rows.isEmpty && _error == null) return const SizedBox.shrink();
    final platforms = ref.watch(platformsProvider).value ?? const <AgentDescriptor>[];
    String platformName(String id) {
      for (final p in platforms) {
        if (p.platform.toJson() == id) return p.displayName;
      }
      return id;
    }

    final now = ref.watch(clockProvider)();
    return Padding(
      padding: const EdgeInsets.only(top: 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(l.pending_title, style: Theme.of(context).textTheme.titleMedium),
          const SizedBox(height: 8),
          for (final p in rows)
            Card(
              key: ValueKey('pending-${p.pendingId}'),
              child: Padding(
                padding: const EdgeInsets.fromLTRB(12, 8, 8, 8),
                child: Wrap(
                  spacing: 8,
                  runSpacing: 4,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    Text(
                      l.pending_row(platformName(p.platform), formatRelative(context, p.expiresAt, now: now)),
                      style: Theme.of(context).textTheme.bodySmall,
                    ),
                    OutlinedButton(
                      key: ValueKey('pending-cancel-${p.pendingId}'),
                      onPressed: () => _cancel(p),
                      child: Text(l.action_cancel),
                    ),
                    FilledButton(
                      key: ValueKey('pending-start-${p.pendingId}'),
                      onPressed: () => context.go('/profile/accounts/connect/${p.platform}/credentials'),
                      child: Text(l.pending_start_again),
                    ),
                  ],
                ),
              ),
            ),
          if (_error != null)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Text(_error!, style: TextStyle(color: context.tokens.danger)),
            ),
        ],
      ),
    );
  }
}
