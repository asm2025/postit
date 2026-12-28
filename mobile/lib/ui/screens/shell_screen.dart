import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:postit/l10n/gen/app_localizations.dart';
import 'package:postit/state/notifications.dart';
import 'package:postit/state/user_preferences.dart';
import 'package:postit/ui/format.dart';
import 'package:postit/ui/theme/tokens.dart';
import 'package:postit/ui/widgets/workspace_banner.dart';

/// Home, Calendar, New, Alerts and Profile. Workspace screens nest under these tabs.
class ShellScreen extends ConsumerStatefulWidget {
  const ShellScreen({super.key, required this.shell});
  final StatefulNavigationShell shell;

  @override
  ConsumerState<ShellScreen> createState() => _ShellScreenState();
}

class _ShellScreenState extends ConsumerState<ShellScreen> {
  static const _wide = 600.0;
  bool _adopted = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_adopted || !mounted) return;
      _adopted = true;
      ref.read(userPreferencesProvider.notifier).adoptDeviceTimezone();
    });
  }

  @override
  Widget build(BuildContext context) {
    final shell = widget.shell;
    final l = AppLocalizations.of(context);
    final tokens = context.tokens;
    final unread = ref.watch(unreadCountProvider).value ?? 0;
    final items = [
      (icon: LucideIcons.house, label: l.nav_home, badge: 0),
      (icon: LucideIcons.calendar, label: l.nav_calendar, badge: 0),
      (icon: LucideIcons.plus, label: l.nav_new, badge: 0),
      (icon: LucideIcons.bell, label: l.nav_alerts, badge: unread),
      (icon: LucideIcons.userRound, label: l.nav_profile, badge: 0),
    ];
    Widget icon(({IconData icon, String label, int badge}) item, {required bool selected}) {
      final glyph = Icon(item.icon, size: 20, color: selected ? tokens.accentStrong : tokens.inkMuted);
      if (item.badge <= 0) return glyph;
      return Badge(label: Text(formatNumber(context, item.badge)), child: glyph);
    }

    void go(int i) => shell.goBranch(i, initialLocation: i == shell.currentIndex);
    final index = shell.currentIndex.clamp(0, items.length - 1);

    return LayoutBuilder(
      builder: (context, constraints) {
        if (constraints.maxWidth >= _wide) {
          return Scaffold(
            body: Row(
              children: [
                NavigationRail(
                  selectedIndex: index,
                  onDestinationSelected: go,
                  labelType: NavigationRailLabelType.all,
                  destinations: [
                    for (final item in items)
                      NavigationRailDestination(
                        icon: icon(item, selected: false),
                        selectedIcon: icon(item, selected: true),
                        label: Text(item.label),
                      ),
                  ],
                ),
                const VerticalDivider(width: 1),
                Expanded(
                  child: Column(
                    children: [
                      const WorkspaceBanner(),
                      Expanded(child: shell),
                    ],
                  ),
                ),
              ],
            ),
          );
        }
        return Scaffold(
          body: Column(
            children: [
              const WorkspaceBanner(),
              Expanded(child: shell),
            ],
          ),
          bottomNavigationBar: NavigationBar(
            selectedIndex: index,
            onDestinationSelected: go,
            destinations: [
              for (final item in items)
                NavigationDestination(
                  icon: icon(item, selected: false),
                  selectedIcon: icon(item, selected: true),
                  label: item.label,
                ),
            ],
          ),
        );
      },
    );
  }
}
