import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:postit/l10n/gen/app_localizations.dart';
import 'package:postit/state/user_preferences.dart';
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
    final items = [
      (icon: LucideIcons.house, label: l.nav_home),
      (icon: LucideIcons.calendar, label: l.nav_calendar),
      (icon: LucideIcons.plus, label: l.nav_new),
      (icon: LucideIcons.bell, label: l.nav_alerts),
      (icon: LucideIcons.userRound, label: l.nav_profile),
    ];
    Widget icon(IconData data, {required bool selected}) =>
        Icon(data, size: 20, color: selected ? tokens.accentStrong : tokens.inkMuted);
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
                        icon: icon(item.icon, selected: false),
                        selectedIcon: icon(item.icon, selected: true),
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
                  icon: icon(item.icon, selected: false),
                  selectedIcon: icon(item.icon, selected: true),
                  label: item.label,
                ),
            ],
          ),
        );
      },
    );
  }
}
