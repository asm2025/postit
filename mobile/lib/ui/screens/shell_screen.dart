import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:postit/api/exports.dart' show PreferencesDto, StatusDto;
import 'package:postit/l10n/gen/app_localizations.dart';
import 'package:postit/state/ai.dart';
import 'package:postit/state/media_uploads.dart';
import 'package:postit/state/notifications.dart';
import 'package:postit/state/open_composer.dart';
import 'package:postit/state/providers.dart';
import 'package:postit/state/setup.dart';
import 'package:postit/state/user_preferences.dart';
import 'package:postit/state/workspace.dart';
import 'package:postit/ui/compose/leave_guard.dart';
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
  bool _setupRedirectQueued = false;
  late final AppLifecycleListener _lifecycle;

  @override
  void initState() {
    super.initState();
    _lifecycle = AppLifecycleListener(
      onResume: () {
        // Access may have been given, changed, or taken away while the app was in the background.
        ref.invalidate(workspacesProvider);
        retryFailedAiPresets(ref);
      },
    );
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_adopted || !mounted) return;
      _adopted = true;
      ref.read(userPreferencesProvider.notifier).adoptDeviceTimezone();
      ref.read(uploadQueueProvider.notifier).recoverLostPick();
    });
  }

  @override
  void dispose() {
    _lifecycle.dispose();
    super.dispose();
  }

  Future<void> _go(int i) async {
    final shell = widget.shell;
    if (i == shell.currentIndex && i == 2) {
      if (!await confirmLeaveComposer(context, ref) || !mounted) return;
    }
    shell.goBranch(i, initialLocation: i == shell.currentIndex);
  }

  /// The shell with the workspace banner above it. The banner then takes the status bar's space,
  /// so the page below must not leave room for it again.
  Widget _content() {
    final banner = ref.watch(workspaceBannerVisibleProvider);
    return Column(
      children: [
        SafeArea(top: banner, bottom: false, child: const WorkspaceBanner()),
        Expanded(
          // Read below the Scaffold: it has already taken out the keyboard and the navigation bar, and
          // the shell's own context would put both back for every page and sheet.
          child: Builder(
            builder: (context) => MediaQuery.removePadding(context: context, removeTop: banner, child: widget.shell),
          ),
        ),
      ],
    );
  }

  /// Sends a first-run user to `/setup` once in this app run: in the own workspace, for an active
  /// account, and only from Home. `/setup` replaces every tab, so preferences that load late must
  /// not close the page the user went to meanwhile, nor an unsaved post waiting in its tab; the
  /// next visit to Home asks again. Scheduled after the frame so no provider changes while the
  /// tree builds, and every condition is checked again before moving.
  void _scheduleSetupRedirect() {
    if (_setupRedirectQueued) return;
    final access = ref.watch(workspaceAccessProvider);
    final me = ref.watch(meProvider).value;
    final handled = ref.watch(setupSessionHandledProvider);
    final prefs = ref.watch(userPreferencesProvider);
    final path = GoRouterState.of(context).uri.path;
    if (handled || !access.own || me?.status != StatusDto.active) return;
    if (prefs is! AsyncData<PreferencesDto> || prefs.value.setupCompletedAt != null) return;
    if (path != '/home') return;
    _setupRedirectQueued = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _setupRedirectQueued = false;
      if (!mounted) return;
      final access = ref.read(workspaceAccessProvider);
      final me = ref.read(meProvider).value;
      final handled = ref.read(setupSessionHandledProvider);
      final prefs = ref.read(userPreferencesProvider);
      final path = GoRouterState.of(context).uri.path;
      if (handled || !access.own || me?.status != StatusDto.active) return;
      if (prefs is! AsyncData<PreferencesDto> || prefs.value.setupCompletedAt != null) return;
      if (path != '/home' || ref.read(openComposerProvider).isDirty) return;
      ref.read(setupSessionHandledProvider.notifier).markHandled();
      context.go('/setup');
    });
  }

  @override
  Widget build(BuildContext context) {
    _scheduleSetupRedirect();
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

    void go(int i) => unawaited(_go(i));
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
                Expanded(child: _content()),
              ],
            ),
          );
        }
        return Scaffold(
          body: _content(),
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
