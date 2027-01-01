import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:postit/data/notifications/notice.dart';
import 'package:postit/l10n/gen/app_localizations.dart';
import 'package:postit/state/notifications.dart';
import 'package:postit/state/providers.dart';
import 'package:postit/state/push.dart';
import 'package:postit/state/user_preferences.dart';
import 'package:postit/state/workspace.dart';
import 'package:postit/ui/compose/leave_guard.dart';
import 'package:postit/ui/errors/show_error.dart';
import 'package:postit/ui/format.dart';
import 'package:postit/ui/labels.dart';
import 'package:postit/ui/notifications/notification_links.dart';
import 'package:postit/ui/theme/tokens.dart';
import 'package:postit/ui/widgets/auto_text.dart';
import 'package:postit/ui/widgets/load_error.dart';

class AlertsScreen extends ConsumerStatefulWidget {
  const AlertsScreen({super.key});

  @override
  ConsumerState<AlertsScreen> createState() => _AlertsScreenState();
}

class _AlertsScreenState extends ConsumerState<AlertsScreen> {
  final _scroll = ScrollController();
  bool? _showing;
  bool _reloading = false;
  bool _turnOnFailed = false;
  bool _ntfyHintDismissed = false;

  @override
  void initState() {
    super.initState();
    _scroll.addListener(() {
      if (_scroll.position.extentAfter < 300) ref.read(notificationsProvider.notifier).loadMore();
    });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // The tab stays alive while another one, or a page above it, is on screen.
    final showing = TickerMode.valuesOf(context).enabled;
    if (showing && _showing == false) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        ref.invalidate(unreadCountProvider);
        _loadNewest();
      });
    }
    _showing = showing;
  }

  /// Brings in new notices without being asked, so a failure stays quiet.
  Future<void> _loadNewest() async {
    if (_reloading) return;
    if (ref.read(notificationsProvider).hasError) {
      ref.invalidate(notificationsProvider);
      return;
    }
    _reloading = true;
    try {
      await ref.read(notificationsProvider.notifier).loadNewest();
    } on Object {
      // The list on screen stays; the next change of the count tries again.
    } finally {
      _reloading = false;
    }
  }

  Future<void> _reportFailure(Future<void> Function() action) async {
    final messenger = ScaffoldMessenger.of(context);
    try {
      await action();
    } on Object catch (e) {
      showError(messenger, e);
    }
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  Future<void> _refresh() async {
    await _reportFailure(ref.read(notificationsProvider.notifier).refresh);
    if (mounted) ref.invalidate(unreadCountProvider);
  }

  Future<void> _open(Notice notice) async {
    if (notice.readAt == null) {
      final notifier = ref.read(notificationsProvider.notifier);
      unawaited(_reportFailure(() => notifier.markRead(notice.id)));
    }
    final myId = ref.read(meProvider).value?.id ?? '';
    final link = notificationLinkFor(notice, myUserId: myId);
    if (link == null) return;
    final active = ref.read(activeWorkspaceOwnerIdProvider) ?? myId;
    if (link.scope == NotificationLinkScope.owner && notice.ownerId != null && notice.ownerId != active) {
      await switchWorkspace(context, ref, notice.ownerId == myId ? null : notice.ownerId, location: link.path);
      return;
    }
    context.go(link.path);
  }

  Future<void> _turnOnNotifications() async {
    final granted = await ref.read(notificationPermissionProvider.notifier).requestPermission();
    if (!mounted) return;
    setState(() => _turnOnFailed = !granted);
  }

  Future<void> _dismissNtfyHint() async {
    setState(() => _ntfyHintDismissed = true);
    await ref.read(preferencesProvider).setNtfyHintDismissed(true);
  }

  Widget _notificationsOffCard(AppLocalizations l) {
    final text = Theme.of(context).textTheme;
    return Card(
      key: const ValueKey('notifications-off-card'),
      margin: const EdgeInsets.fromLTRB(16, 8, 16, 8),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(l.alerts_notifications_off_title, style: text.titleMedium),
            const SizedBox(height: 4),
            Text(
              _turnOnFailed ? l.alerts_notifications_off_settings : l.alerts_notifications_off_body,
              style: text.bodyMedium,
            ),
            const SizedBox(height: 8),
            Align(
              alignment: AlignmentDirectional.centerStart,
              child: FilledButton(
                style: FilledButton.styleFrom(minimumSize: const Size(0, 48)),
                onPressed: _turnOnNotifications,
                child: Text(l.alerts_notifications_turn_on),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _ntfyHintCard(AppLocalizations l) {
    final text = Theme.of(context).textTheme;
    return Card(
      key: const ValueKey('ntfy-hint-card'),
      margin: const EdgeInsets.fromLTRB(16, 8, 16, 8),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(l.alerts_ntfy_hint_title, style: text.titleMedium),
            const SizedBox(height: 4),
            Text(l.alerts_ntfy_hint_body, style: text.bodyMedium),
            const SizedBox(height: 8),
            Align(
              alignment: AlignmentDirectional.centerStart,
              child: FilledButton(
                key: const ValueKey('ntfy-hint-dismiss'),
                style: FilledButton.styleFrom(minimumSize: const Size(0, 48)),
                onPressed: _dismissNtfyHint,
                child: Text(l.alerts_ntfy_hint_got_it),
              ),
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final list = ref.watch(notificationsProvider);
    final unread = ref.watch(unreadCountProvider).value ?? 0;
    final permission = ref.watch(notificationPermissionProvider);
    final showNotificationsOff = permission.asked && !permission.granted;
    final push = ref.watch(pushControllerProvider);
    final ntfyHintDismissed = _ntfyHintDismissed || ref.watch(preferencesProvider).ntfyHintDismissed;
    final showNtfyHint =
        !showNotificationsOff &&
        ref.watch(platformProvider) == MobilePlatform.android &&
        push.mode == PushMode.pollingFallback &&
        push.serverPushEnabled &&
        !push.hasDistributor &&
        !ntfyHintDismissed;
    ref.listen(unreadCountProvider, (previous, next) {
      final before = previous?.value;
      final now = next.value;
      if (before != null && now != null && now > before) _loadNewest();
    });
    return Scaffold(
      appBar: AppBar(
        title: Text(l.nav_alerts),
        actions: [
          TextButton(
            key: const ValueKey('alerts-mark-all'),
            onPressed: unread > 0 ? () => _reportFailure(ref.read(notificationsProvider.notifier).markAllRead) : null,
            child: Text(l.alerts_mark_all),
          ),
        ],
      ),
      body: Column(
        children: [
          if (showNotificationsOff) _notificationsOffCard(l),
          if (showNtfyHint) _ntfyHintCard(l),
          Expanded(
            child: switch (list) {
              AsyncData(:final value) => RefreshIndicator(
                onRefresh: _refresh,
                child: value.items.isEmpty
                    ? ListView(
                        physics: const AlwaysScrollableScrollPhysics(),
                        children: [
                          Padding(
                            padding: const EdgeInsets.all(32),
                            child: Center(child: Text(l.alerts_empty)),
                          ),
                        ],
                      )
                    : ListView.builder(
                        controller: _scroll,
                        physics: const AlwaysScrollableScrollPhysics(),
                        itemCount: value.items.length + (value.hasMore ? 1 : 0),
                        itemBuilder: (context, i) {
                          if (i >= value.items.length) {
                            if (value.moreError != null) {
                              return Padding(
                                padding: const EdgeInsets.all(16),
                                child: Column(
                                  children: [
                                    Text(l.alerts_load_more_failed),
                                    TextButton(
                                      onPressed: () => ref.read(notificationsProvider.notifier).loadMore(retry: true),
                                      child: Text(l.action_retry),
                                    ),
                                  ],
                                ),
                              );
                            }
                            return const Padding(
                              padding: EdgeInsets.all(16),
                              child: Center(child: CircularProgressIndicator()),
                            );
                          }
                          return _row(context, l, value.items[i]);
                        },
                      ),
              ),
              AsyncError() => LoadError(state: list, onRetry: () => ref.invalidate(notificationsProvider)),
              _ => const Center(child: CircularProgressIndicator()),
            },
          ),
        ],
      ),
    );
  }

  Widget _row(BuildContext context, AppLocalizations l, Notice notice) {
    final now = ref.watch(clockProvider)();
    final zone = ref.watch(zoneProvider);
    final subject = notificationSubject(notice);
    final unread = notice.readAt == null;
    return ListTile(
      key: ValueKey('notice-${notice.id}'),
      title: AutoDirectionText(
        notificationKindLabel(context, notice.kind),
        style: TextStyle(fontWeight: unread ? FontWeight.w600 : FontWeight.w400),
      ),
      subtitle: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (subject != null) AutoDirectionText(subject, style: Theme.of(context).textTheme.bodySmall),
          Text(
            formatRelative(context, notice.createdAt, now: now, zone: zone),
            style: Theme.of(context).textTheme.labelSmall,
          ),
        ],
      ),
      trailing: unread
          ? Container(
              width: 10,
              height: 10,
              decoration: BoxDecoration(color: context.tokens.accent, shape: BoxShape.circle),
            )
          : null,
      onTap: () => unawaited(_open(notice)),
    );
  }
}
