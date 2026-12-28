import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:postit/api/exports.dart';
import 'package:postit/l10n/gen/app_localizations.dart';
import 'package:postit/state/accounts.dart';
import 'package:postit/state/platforms.dart';
import 'package:postit/state/workspace.dart';
import 'package:postit/ui/errors/messages.dart';
import 'package:postit/ui/labels.dart';
import 'package:postit/ui/widgets/auto_text.dart';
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
                        onPressed: () => context.go('/profile/accounts/connect'),
                        child: Text(l.accounts_connect),
                      ),
                    OutlinedButton(
                      key: const ValueKey('accounts-groups'),
                      onPressed: () => context.go('/profile/target-groups'),
                      child: Text(l.accounts_groups),
                    ),
                  ],
                ),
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
        AsyncError(:final error) => Center(child: Text(messageFor(context, error))),
        _ => const Center(child: CircularProgressIndicator()),
      },
    );
  }
}
