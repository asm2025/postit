import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:postit/data/auth/session_manager.dart';
import 'package:postit/data/notifications/notice.dart';
import 'package:postit/data/push/local_notifications_service.dart';
import 'package:postit/data/push/push_payload.dart';
import 'package:postit/state/gate.dart';
import 'package:postit/state/notifications.dart';
import 'package:postit/state/providers.dart';
import 'package:postit/state/server.dart';
import 'package:postit/state/workspace.dart';
import 'package:postit/ui/compose/leave_guard.dart';
import 'package:postit/ui/notifications/notification_links.dart';
import 'package:postit/ui/router.dart';

/// Routes notification taps to their target. A tap that arrives before the shell and `/me` are
/// ready (a cold start) is held in memory until then, and dropped on sign-out or a server switch.
/// A tap while signed out is ignored. Sits above MaterialApp, so it navigates through the router and
/// passes the navigator's own context to the workspace switch guard.
class NotificationTapListener extends ConsumerStatefulWidget {
  const NotificationTapListener({super.key, required this.child});

  final Widget child;

  @override
  ConsumerState<NotificationTapListener> createState() => _NotificationTapListenerState();
}

class _NotificationTapListenerState extends ConsumerState<NotificationTapListener> {
  StreamSubscription<String>? _subscription;
  String? _held;
  bool _handling = false;

  @override
  void initState() {
    super.initState();
    final notifications = ref.read(localNotificationsProvider);
    _subscription = notifications.taps.listen(_onTapPayload);
    unawaited(_checkLaunch(notifications));
  }

  Future<void> _checkLaunch(LocalNotificationsGateway notifications) async {
    try {
      final payload = await notifications.getLaunchPayload();
      if (!mounted || payload == null) return;
      _onTapPayload(payload);
    } on Object {
      // No launch payload available.
    }
  }

  @override
  void dispose() {
    _subscription?.cancel();
    super.dispose();
  }

  void _onTapPayload(String? payload) {
    if (!mounted || decodeTapPayload(payload) == null) return;
    if (ref.read(sessionStateProvider).status == SessionStatus.signedOut) return;
    _held = payload;
    _maybeHandle();
  }

  bool _ready() {
    final target = gateTarget(
      startup: ref.read(sessionManagerProvider),
      session: ref.read(sessionStateProvider),
      me: ref.read(meProvider),
      serverChosen: ref.read(serverChosenProvider),
    );
    return target == GateTarget.shell && ref.read(meProvider).hasValue;
  }

  void _maybeHandle() {
    if (_held == null || _handling || !mounted) return;
    if (!_ready()) return;
    final payload = _held!;
    _held = null;
    _handling = true;
    unawaited(
      _handle(payload).catchError((Object _) {}).whenComplete(() {
        _handling = false;
        if (_held != null) _maybeHandle();
      }),
    );
  }

  void _openAlerts() {
    ref.invalidate(unreadCountProvider);
    ref.invalidate(notificationsProvider);
    ref.read(routerProvider).go('/alerts');
  }

  Future<void> _handle(String payload) async {
    final target = decodeTapPayload(payload);
    switch (target) {
      case OpenAlerts():
        _openAlerts();
      case OpenNotification(:final id):
        await _openNotification(id);
      case null:
        return;
    }
  }

  Future<void> _openNotification(String id) async {
    Notice? notice;
    try {
      notice = await ref.read(notificationsRepositoryProvider).get(id);
    } on Object {
      notice = null;
    }
    if (!mounted) return;
    final found = notice;
    if (found == null) {
      _openAlerts();
      return;
    }
    unawaited(ref.read(notificationsRepositoryProvider).markRead(ids: [found.id]).catchError((Object _) {}));
    final myId = ref.read(meProvider).value?.id ?? '';
    final link = notificationLinkFor(found, myUserId: myId);
    if (link == null) {
      _openAlerts();
      return;
    }
    final active = ref.read(activeWorkspaceOwnerIdProvider) ?? myId;
    if (link.scope == NotificationLinkScope.owner && found.ownerId != null && found.ownerId != active) {
      final context = await _navigatorContext();
      if (!mounted) return;
      if (context == null || !context.mounted) {
        _openAlerts();
        return;
      }
      await switchWorkspace(context, ref, found.ownerId == myId ? null : found.ownerId, location: link.path);
      return;
    }
    ref.read(routerProvider).go(link.path);
  }

  /// The navigator's context under MaterialApp, waiting one frame at a time while the navigator
  /// is not built or the router is still redirecting off a gate screen. A fresh lookup each time,
  /// because the router is rebuilt on a workspace switch.
  Future<BuildContext?> _navigatorContext() async {
    for (var i = 0; i < 5; i++) {
      final router = ref.read(routerProvider);
      final context = router.routerDelegate.navigatorKey.currentContext;
      final location = router.state.uri.path;
      final onGate = GateTarget.values.any((target) => target.path == location);
      if (context != null && !onGate) {
        // Let the router's pending page update land before showing anything on top of it.
        await WidgetsBinding.instance.endOfFrame;
        if (!mounted) return null;
        return ref.read(routerProvider).routerDelegate.navigatorKey.currentContext;
      }
      await WidgetsBinding.instance.endOfFrame;
      if (!mounted) return null;
    }
    return ref.read(routerProvider).routerDelegate.navigatorKey.currentContext;
  }

  @override
  Widget build(BuildContext context) {
    ref.listen(activeServerUrlProvider, (previous, next) {
      if (previous != next) _held = null;
    });
    ref.listen(sessionStateProvider.select((s) => s.status), (previous, next) {
      if (next != SessionStatus.signedIn) _held = null;
      Future.microtask(_maybeHandle);
    });
    ref.listen(sessionManagerProvider, (previous, next) => Future.microtask(_maybeHandle));
    ref.listen(meProvider, (previous, next) => Future.microtask(_maybeHandle));
    ref.listen(serverChosenProvider, (previous, next) => Future.microtask(_maybeHandle));
    return widget.child;
  }
}
