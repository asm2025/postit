import 'package:dio/dio.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:postit/api/exports.dart';
import 'package:postit/data/auth/session_manager.dart';
import 'package:postit/data/http/api_error.dart';
import 'package:postit/data/repositories/preferences_repository.dart';
import 'package:postit/state/providers.dart';
import 'package:postit/state/server.dart';
import 'package:postit/ui/screens/server_screen.dart';
import 'package:postit/ui/screens/status_screens.dart';

import '../../helpers/fake_users.dart';
import '../../helpers/fakes.dart';
import '../../helpers/harness.dart';
import '../../helpers/scripted_adapter.dart';

Map<String, Object?> _authConfig({String? androidClientId = 'android'}) => {
  'issuer': 'https://idp.new.test',
  'client_id': 'web',
  'android_client_id': androidClientId,
  'ios_client_id': null,
  'scopes': ['openid'],
};

Dio _probeDio(Uri url, ScriptedAdapter adapter) =>
    Dio(BaseOptions(baseUrl: url.toString()))..httpClientAdapter = adapter;

void main() {
  testWidgets('the sheet shows the current server and validates the address inline', (tester) async {
    final manager = await signedOutManager();
    await pumpApp(tester, overrides: [sessionManagerProvider.overrideWith((ref) async => manager)]);

    await tester.ensureVisible(find.text('Change server'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Change server'));
    await tester.pumpAndSettle();
    expect(find.text('Current server'), findsOneWidget);
    expect(find.text('https://api.test'), findsOneWidget);

    await tester.enterText(find.byType(TextField), 'http://insecure.test');
    await tester.tap(find.widgetWithText(FilledButton, 'Continue'));
    await tester.pumpAndSettle();
    expect(find.text('Enter a full https address, such as https://postit.example.com.'), findsOneWidget);
  });

  testWidgets('the sheet shows a probe network failure', (tester) async {
    final manager = await signedOutManager();
    final adapter = ScriptedAdapter(
      (o) async => throw DioException(requestOptions: o, type: DioExceptionType.connectionError),
    );
    await pumpApp(
      tester,
      overrides: [
        sessionManagerProvider.overrideWith((ref) async => manager),
        serverProbeDioProvider.overrideWithValue((url) => _probeDio(url, adapter)),
      ],
    );

    await tester.ensureVisible(find.text('Change server'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Change server'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'https://new.test');
    await tester.tap(find.widgetWithText(FilledButton, 'Continue'));
    await tester.pumpAndSettle();
    expect(find.textContaining("Can't reach postit"), findsOneWidget);
  });

  testWidgets('the sheet shows a server with no client for this platform', (tester) async {
    final manager = await signedOutManager();
    final adapter = ScriptedAdapter((o) async => ScriptedAdapter.json(200, _authConfig(androidClientId: null)));
    await pumpApp(
      tester,
      overrides: [
        sessionManagerProvider.overrideWith((ref) async => manager),
        serverProbeDioProvider.overrideWithValue((url) => _probeDio(url, adapter)),
      ],
    );

    await tester.ensureVisible(find.text('Change server'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Change server'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'https://new.test');
    await tester.tap(find.widgetWithText(FilledButton, 'Continue'));
    await tester.pumpAndSettle();
    expect(find.text('This server has no sign-in client for this app.'), findsOneWidget);
  });

  testWidgets('the sheet warns before signing out a signed-in user', (tester) async {
    final store = MemoryStore();
    final manager = SessionManager(client: FakeAuthClient(), store: store, revoke: (_) async {});
    await manager.signIn();
    final adapter = ScriptedAdapter((o) async => ScriptedAdapter.json(200, _authConfig()));
    await pumpApp(
      tester,
      overrides: [
        sessionManagerProvider.overrideWith((ref) async => manager),
        meProvider.overrideWith((ref) async => fakeMe(StatusDto.active)),
        serverProbeDioProvider.overrideWithValue((url) => _probeDio(url, adapter)),
      ],
    );

    await tester.tap(find.text('Profile'));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('Change server'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Change server'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'https://new.test');
    await tester.tap(find.widgetWithText(FilledButton, 'Continue'));
    await tester.pumpAndSettle();
    expect(find.text('Switch to this server?'), findsOneWidget);
    expect(find.textContaining('Switching to https://new.test'), findsOneWidget);

    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(manager.state.value, const SessionState.signedIn());
    expect(store.value, isNotNull);

    await tester.tap(find.widgetWithText(FilledButton, 'Continue'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, 'Switch server'));
    await tester.pumpAndSettle();
    expect(manager.state.value, const SessionState.signedOut());
    expect(store.value, isNull);
    expect(find.text('Sign in'), findsOneWidget);
  });

  testWidgets('first launch shows the server screen prefilled and Continue chooses it', (tester) async {
    final manager = await signedOutManager();
    final adapter = ScriptedAdapter((o) async => ScriptedAdapter.json(200, _authConfig()));
    await pumpApp(
      tester,
      serverChosen: false,
      overrides: [
        sessionManagerProvider.overrideWith((ref) async => manager),
        serverProbeDioProvider.overrideWithValue((url) => _probeDio(url, adapter)),
      ],
    );
    expect(find.byType(ServerScreen), findsOneWidget);
    expect(tester.widget<TextField>(find.byType(TextField)).controller?.text, 'https://api.test');

    await tester.tap(find.widgetWithText(FilledButton, 'Continue'));
    await tester.pumpAndSettle();
    expect(adapter.requests.single.path, '/api/v1/auth/config');
    expect(find.text('Sign in'), findsOneWidget);
  });

  testWidgets('a server whose session fails to load shows the error screen and can be switched away from', (
    tester,
  ) async {
    final preferences = PreferencesRepository(null);
    final adapter = ScriptedAdapter((o) async => ScriptedAdapter.json(200, _authConfig()));
    await pumpApp(
      tester,
      preferences: preferences,
      overrides: [
        sessionStoreProvider.overrideWithValue(MemoryStore()),
        // Like the real provider: one manager per server, disposed when the server changes.
        sessionManagerProvider.overrideWith((ref) async {
          final url = ref.watch(activeServerUrlProvider);
          if (url.host == 'broken.test') throw const ApiError(0, 'network');
          final manager = SessionManager(client: FakeAuthClient(), store: MemoryStore(), revoke: (_) async {});
          ref.onDispose(manager.dispose);
          await manager.restore();
          return manager;
        }),
        serverProbeDioProvider.overrideWithValue((url) => _probeDio(url, adapter)),
      ],
    );

    Future<void> switchTo(String address) async {
      await tester.ensureVisible(find.text('Change server'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Change server'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), address);
      await tester.tap(find.widgetWithText(FilledButton, 'Continue'));
      await tester.pumpAndSettle();
    }

    await switchTo('https://broken.test');
    expect(preferences.serverUrl, 'https://broken.test');
    expect(find.byType(ErrorScreen), findsOneWidget);

    await switchTo('https://api.test');
    expect(preferences.serverUrl, 'https://api.test');
    expect(find.text('Something went wrong. Try again.'), findsNothing);
    expect(find.byType(TextField), findsNothing);
    expect(find.text('Sign in'), findsOneWidget);
  });
}
