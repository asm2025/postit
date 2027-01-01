import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:postit/data/config/app_config.dart';
import 'package:postit/data/http/dev_trust.dart';
import 'package:postit/data/push/push_background.dart';
import 'package:postit/data/push/workmanager_scheduler.dart';
import 'package:postit/data/repositories/preferences_repository.dart';
import 'package:postit/state/providers.dart';
import 'package:postit/state/user_preferences.dart';
import 'package:postit/ui/app.dart';

Future<void> main([List<String> args = const []]) async {
  LucideIcons.forceCompileTimeTreeShaking();
  WidgetsFlutterBinding.ensureInitialized();
  // UnifiedPush starts the app's main in a headless engine for a push that arrives while the app
  // is not running. It must not build the app, read the session, or reach the network.
  if (args.contains(unifiedPushBackgroundArg)) {
    return runPushBackground(polling: WorkmanagerPollingScheduler());
  }
  ensureTimeZonesInitialized();
  final config = AppConfig.fromEnvironment();
  final preferences = await PreferencesRepository.open();
  final trust = await devTrust(config);
  await initializeUnreadPolling();
  runApp(
    ProviderScope(
      // Failures surface at once; the error screens own retrying.
      retry: (retryCount, error) => null,
      overrides: [
        appConfigProvider.overrideWithValue(config),
        preferencesProvider.overrideWithValue(preferences),
        trustProvider.overrideWithValue(trust),
      ],
      child: const PostitApp(),
    ),
  );
}
