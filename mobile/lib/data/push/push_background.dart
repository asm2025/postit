import 'dart:async';

import 'package:postit/data/push/local_notifications_service.dart';
import 'package:postit/data/push/polling_scheduler.dart';
import 'package:postit/data/push/unified_push_service.dart';

/// The engine argument UnifiedPush starts `main` with when a push arrives while the app is not
/// running.
const unifiedPushBackgroundArg = '--unifiedpush-bg';

/// Runs the headless push background entrypoint: local notifications first, then the UnifiedPush
/// callbacks (queued events fire as soon as they are set). It never reads the session store, calls
/// the server, or asks for a permission. Every registration event, a new endpoint included,
/// enables the polling fallback so alerts keep coming until the app next opens and registers again.
Future<void> runPushBackground({
  LocalNotificationsGateway? notifications,
  UnifiedPushGateway? push,
  PollingSchedulerGateway? polling,
}) async {
  final local = notifications ?? FlutterLocalNotificationsGateway();
  final gateway = push ?? AndroidUnifiedPushGateway();
  final scheduler = polling ?? const NoopPollingScheduler();
  await local.initialize();
  await gateway.initialize(
    onNewEndpoint: (_) => unawaited(scheduler.enable()),
    onMessage: (content, decrypted) => showIncomingPush(content, decrypted, local),
    onRegistrationFailed: (_) => unawaited(scheduler.enable()),
    onUnregistered: () => unawaited(scheduler.enable()),
  );
}
