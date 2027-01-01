import 'dart:io' show Platform;

import 'package:flutter/widgets.dart';
import 'package:postit/data/auth/session_store.dart';
import 'package:postit/data/config/app_config.dart';
import 'package:postit/data/http/dev_trust.dart';
import 'package:postit/data/http/dio_factory.dart';
import 'package:postit/data/push/local_notifications_service.dart';
import 'package:postit/data/push/polling_scheduler.dart';
import 'package:postit/data/push/unread_poll_runner.dart';
import 'package:postit/data/repositories/preferences_repository.dart';
import 'package:postit/l10n/gen/app_localizations.dart';
import 'package:postit/state/locale.dart' show AppLocale;
import 'package:postit/state/providers.dart' show MobilePlatform;
import 'package:workmanager/workmanager.dart';

/// The WorkManager unique name and task name of the background unread poll. It matches the
/// Android application ID and the iOS `BGTaskSchedulerPermittedIdentifiers` entry.
const unreadPollTaskName = 'io.github.asm2025.postit.unreadPoll';

/// WorkManager's background entry point. Runs in its own isolate, so it opens storage, trust,
/// and notifications itself and never reads the app's providers.
@pragma('vm:entry-point')
void unreadPollCallbackDispatcher() {
  WidgetsFlutterBinding.ensureInitialized();
  Workmanager().executeTask((taskName, inputData) async {
    if (taskName != unreadPollTaskName && taskName != Workmanager.iOSBackgroundTask) return true;
    return _runUnreadPoll();
  });
}

Future<bool> _runUnreadPoll() async {
  try {
    final config = AppConfig.fromEnvironment();
    final preferences = await PreferencesRepository.open();
    final trust = await devTrust(config);
    final platform = Platform.isIOS ? MobilePlatform.ios : MobilePlatform.android;
    final runner = UnreadPollRunner(
      preferences: preferences,
      store: SecureSessionStore(),
      notifications: FlutterLocalNotificationsGateway(),
      config: config,
      platform: platform,
      dioFor: (url) => createDio(url, trust: trustFor(config, trust, url)),
      localizations: lookupAppLocalizations(AppLocale.fromTag(preferences.localeTag).flutterLocale),
    );
    return await runner.run();
  } on Object {
    return true;
  }
}

/// Registers the background callback once at app startup, so an enabled task can find it.
Future<void> initializeUnreadPolling() async {
  try {
    await WorkmanagerPollingScheduler().initialize();
  } on Object {
    // WorkManager unavailable: the open app still polls, and background polling stays off.
  }
}

/// Schedules the periodic unread poll through WorkManager (or BGTaskScheduler on iOS).
class WorkmanagerPollingScheduler implements PollingSchedulerGateway {
  WorkmanagerPollingScheduler({Workmanager? workmanager}) : _workmanager = workmanager ?? Workmanager();

  final Workmanager _workmanager;
  static bool _initialized = false;
  static Future<void>? _initializing;

  /// Registers the callback once per isolate. `runPushBackground` enables polling without the
  /// app's startup, so [enable] calls this first.
  @override
  Future<void> initialize() async {
    if (_initialized) return;
    final inFlight = _initializing;
    if (inFlight != null) return inFlight;
    final done = _workmanager.initialize(unreadPollCallbackDispatcher);
    _initializing = done;
    try {
      await done;
      _initialized = true;
    } finally {
      _initializing = null;
    }
  }

  @override
  Future<void> enable() async {
    await initialize();
    await _workmanager.registerPeriodicTask(
      unreadPollTaskName,
      unreadPollTaskName,
      frequency: const Duration(minutes: 15),
      initialDelay: const Duration(minutes: 15),
      existingWorkPolicy: ExistingPeriodicWorkPolicy.keep,
      constraints: Constraints(networkType: NetworkType.connected),
    );
  }

  @override
  Future<void> disable() => _workmanager.cancelByUniqueName(unreadPollTaskName);
}
