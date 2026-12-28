import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:postit/api/exports.dart';
import 'package:postit/l10n/gen/app_localizations.dart';
import 'package:postit/state/providers.dart';
import 'package:postit/state/user_preferences.dart';
import 'package:postit/state/workspace.dart';
import 'package:postit/ui/format.dart';
import 'package:postit/ui/theme/tokens.dart';
import 'package:postit/ui/widgets/account_card.dart';
import 'package:postit/ui/widgets/auto_text.dart';
import 'package:postit/ui/widgets/label_text.dart';
import 'package:postit/ui/widgets/workspace_switcher.dart';

String greetingFor(AppLocalizations l, DateTime now, String name) => now.hour < 12
    ? l.home_greeting_morning(name)
    : now.hour < 18
    ? l.home_greeting_afternoon(name)
    : l.home_greeting_evening(name);

class HomeScreen extends ConsumerWidget {
  const HomeScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l = AppLocalizations.of(context);
    final me = ref.watch(meProvider).value;
    if (me == null) return const SizedBox.shrink();
    final now = ref.watch(clockProvider)();
    final zone = ref.watch(zoneProvider);
    final localNow = wallTime(now, zone);
    final isAdmin = me.role == RoleDto.admin;
    final text = Theme.of(context).textTheme;
    final tokens = context.tokens;
    final firstName = me.displayName.split(' ').first;

    return Scaffold(
      body: SafeArea(
        child: RefreshIndicator(
          onRefresh: () async {
            ref
              ..invalidate(meProvider)
              ..invalidate(workspacesProvider)
              ..invalidate(pendingCountProvider)
              ..invalidate(activeAdminCountProvider);
          },
          child: ListView(
            padding: const EdgeInsets.all(16),
            children: [
              LabelText(formatDate(context, now, pattern: 'EEEE, d MMMM', zone: zone)),
              const SizedBox(height: 4),
              Text(greetingFor(l, localNow, isolate(firstName)), style: text.headlineMedium),
              const SizedBox(height: 8),
              const WorkspaceSwitcher(),
              const SizedBox(height: 8),
              if (isAdmin && ref.watch(activeAdminCountProvider).value == 1)
                Card(
                  color: tokens.surface,
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(12),
                    side: BorderSide(color: tokens.warning),
                  ),
                  child: ListTile(
                    leading: Icon(LucideIcons.triangleAlert, size: 20, color: tokens.warning),
                    title: Text(l.home_admin_warning, style: TextStyle(color: tokens.ink)),
                  ),
                ),
              if (isAdmin) ...[
                const SizedBox(height: 8),
                Card(
                  child: Padding(
                    padding: const EdgeInsets.all(16),
                    child: Row(
                      children: [
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              LabelText(l.home_queue_title),
                              Text(
                                formatNumber(context, ref.watch(pendingCountProvider).value ?? 0),
                                style: text.displaySmall,
                              ),
                              Text(l.home_queue_waiting, style: text.bodySmall),
                            ],
                          ),
                        ),
                        FilledButton(onPressed: () => context.go('/profile/users'), child: Text(l.home_queue_review)),
                      ],
                    ),
                  ),
                ),
              ],
              const SizedBox(height: 8),
              AccountCard(me: me),
              const SizedBox(height: 8),
              Card(
                child: Column(
                  children: [
                    ListTile(
                      leading: const Icon(LucideIcons.link, size: 20),
                      title: Text(l.accounts_title),
                      trailing: const Icon(LucideIcons.chevronRight, size: 20),
                      onTap: () => context.go('/profile/accounts'),
                    ),
                    const Divider(height: 1),
                    ListTile(
                      leading: const Icon(LucideIcons.tags, size: 20),
                      title: Text(l.accounts_groups),
                      trailing: const Icon(LucideIcons.chevronRight, size: 20),
                      onTap: () => context.go('/profile/target-groups'),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
