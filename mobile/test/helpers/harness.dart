import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:postit/api/exports.dart' show AiPresetDto, AuthConfigDto, LegalPagesDto, WorkspaceDto;
import 'package:postit/data/auth/session_manager.dart';
import 'package:postit/data/config/app_config.dart';
import 'package:postit/data/push/local_notifications_service.dart';
import 'package:postit/data/push/polling_scheduler.dart';
import 'package:postit/data/push/unified_push_service.dart';
import 'package:postit/data/repositories/preferences_repository.dart';
import 'package:postit/data/repositories/push_repository.dart';
import 'package:postit/state/ai.dart';
import 'package:postit/state/notifications.dart';
import 'package:postit/state/providers.dart';
import 'package:postit/state/server.dart';
import 'package:postit/state/setup.dart';
import 'package:postit/state/user_preferences.dart';
import 'package:postit/state/workspace.dart';
import 'package:postit/ui/app.dart';

import 'fake_push.dart';
import 'fakes.dart';

final testConfig = AppConfig.parse(apiBaseUrl: 'https://api.test', env: 'development');

Future<SessionManager> signedInManager([FakeAuthClient? client]) async {
  final m = SessionManager(client: client ?? FakeAuthClient(), store: MemoryStore(), revoke: (_) async {});
  await m.signIn();
  return m;
}

Future<SessionManager> signedOutManager([FakeAuthClient? client]) async {
  final m = SessionManager(client: client ?? FakeAuthClient(), store: MemoryStore(), revoke: (_) async {});
  await m.restore();
  return m;
}

class _FixedUnread extends UnreadCountNotifier {
  @override
  Future<int> build() async => 0;
}

class _FixedServerChosen extends ServerChosenController {
  _FixedServerChosen(this.initial);
  final bool initial;

  @override
  bool build() => initial;
}

class _FixedSetupHandled extends SetupSessionHandled {
  @override
  bool build() => true;
}

Future<void> pumpApp(
  WidgetTester tester, {
  required List<Override> overrides,
  Size size = const Size(400, 800),
  bool serverChosen = true,
  List<WorkspaceDto> workspaces = const [],
  bool realUnread = false,
  bool settle = true,
  bool autoSetup = false,
  DateTime Function()? clock,
  String? zone = 'UTC',
  PreferencesRepository? preferences,
  Future<List<AiPresetDto>?> Function()? aiPresets,
  LocalNotificationsGateway? localNotifications,
  UnifiedPushGateway? unifiedPush,
  PollingSchedulerGateway? pollingScheduler,
  PushRepository? pushRepository,
  LegalPagesDto? legal,
  Future<bool> Function(Uri)? launchExternalUrl,
  Override? authConfigOverride,
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    ProviderScope(
      retry: (retryCount, error) => null,
      overrides: [
        appConfigProvider.overrideWithValue(testConfig),
        preferencesProvider.overrideWithValue(preferences ?? PreferencesRepository(null)),
        authConfigOverride ??
            authConfigProvider.overrideWith(
              (ref) async => AuthConfigDto(
                issuer: 'https://idp.test',
                clientId: 'web',
                androidClientId: 'android',
                iosClientId: 'ios',
                scopes: const ['openid'],
                legal: legal ?? const LegalPagesDto(privacy: false, terms: false, dataDeletion: false),
              ),
            ),
        launchExternalUrlProvider.overrideWithValue(launchExternalUrl ?? (uri) async => true),
        clockProvider.overrideWithValue(clock ?? () => DateTime(2026, 10, 16, 9)),
        if (zone != null) zoneProvider.overrideWithValue(zone),
        serverChosenProvider.overrideWith(() => _FixedServerChosen(serverChosen)),
        if (!autoSetup) setupSessionHandledProvider.overrideWith(_FixedSetupHandled.new),
        workspacesProvider.overrideWith((ref) async => workspaces),
        aiPresetsProvider.overrideWith((ref) async => await (aiPresets ?? () async => null)()),
        if (!realUnread) unreadCountProvider.overrideWith(_FixedUnread.new),
        // Inert push seams by default, so existing tests never touch platform channels or push
        // HTTP. Tests that exercise push pass their own fakes as parameters.
        pushRepositoryProvider.overrideWithValue(pushRepository ?? FakePushRepository()),
        localNotificationsProvider.overrideWithValue(localNotifications ?? FakeLocalNotifications()),
        unifiedPushProvider.overrideWithValue(unifiedPush ?? FakeUnifiedPushGateway()),
        pollingSchedulerProvider.overrideWithValue(pollingScheduler ?? FakePollingScheduler()),
        ...overrides,
      ],
      child: const PostitApp(),
    ),
  );
  if (settle) {
    await tester.pumpAndSettle();
  } else {
    await tester.pump();
    await tester.pump();
  }
}
