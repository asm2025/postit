import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:postit/data/notifications/notice.dart';
import 'package:postit/l10n/gen/app_localizations.dart';
import 'package:postit/state/notifications.dart';
import 'package:postit/state/providers.dart';
import 'package:postit/state/user_preferences.dart';
import 'package:postit/state/workspace.dart';
import 'package:postit/ui/errors/messages.dart';
import 'package:postit/ui/format.dart';
import 'package:postit/ui/labels.dart';
import 'package:postit/ui/notifications/notification_links.dart';
import 'package:postit/ui/theme/tokens.dart';
import 'package:postit/ui/widgets/auto_text.dart';

class AlertsScreen extends ConsumerStatefulWidget {
  const AlertsScreen({super.key});

  @override
  ConsumerState<AlertsScreen> createState() => _AlertsScreenState();
}

class _AlertsScreenState extends ConsumerState<AlertsScreen> {
  final _scroll = ScrollController();

  @override
  void initState() {
    super.initState();
    _scroll.addListener(() {
      if (_scroll.position.extentAfter < 300) ref.read(notificationsProvider.notifier).loadMore();
    });
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  Future<void> _refresh() async {
    try {
      await ref.read(notificationsProvider.notifier).refresh();
    } on Object {
      // Leave the error to the provider state.
    }
    ref.invalidate(unreadCountProvider);
  }

  void _open(Notice notice) {
    if (notice.readAt == null) {
      unawaited(ref.read(notificationsProvider.notifier).markRead(notice.id));
    }
    final myId = ref.read(meProvider).value?.id ?? '';
    final link = notificationLinkFor(notice, myUserId: myId);
    if (link == null) return;
    final active = ref.read(activeWorkspaceOwnerIdProvider) ?? myId;
    if (link.scope == NotificationLinkScope.owner && notice.ownerId != null && notice.ownerId != active) {
      ref.read(workspaceSwitchTargetProvider).location = link.path;
      ref.read(activeWorkspaceOwnerIdProvider.notifier).switchTo(notice.ownerId == myId ? null : notice.ownerId);
      return;
    }
    context.go(link.path);
  }

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final list = ref.watch(notificationsProvider);
    final unread = ref.watch(unreadCountProvider).value ?? 0;
    return Scaffold(
      appBar: AppBar(
        title: Text(l.nav_alerts),
        actions: [
          TextButton(
            key: const ValueKey('alerts-mark-all'),
            onPressed: unread > 0 ? () => ref.read(notificationsProvider.notifier).markAllRead() : null,
            child: Text(l.alerts_mark_all),
          ),
        ],
      ),
      body: switch (list) {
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
        AsyncError(:final error) => Center(child: Text(messageFor(context, error))),
        _ => const Center(child: CircularProgressIndicator()),
      },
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
      onTap: () => _open(notice),
    );
  }
}
