import 'package:material_ui/material_ui.dart' show Directionality, DropdownButton, TextDirection, ValueKey;
import 'package:flutter_test/flutter_test.dart';
import 'package:postit/api/exports.dart';
import 'package:postit/data/auth/auth_client.dart';
import 'package:postit/data/auth/session_manager.dart';
import 'package:postit/state/locale.dart';
import 'package:postit/state/providers.dart';
import 'package:postit/ui/screens/sign_in_screen.dart';

import '../../helpers/fakes.dart';
import '../../helpers/harness.dart';

void main() {
  testWidgets('canceled sign-in shows no message', (tester) async {
    final client = FakeAuthClient()..onSignIn = () async => throw const AuthCanceled();
    final manager = await signedOutManager(client);
    await pumpApp(tester, overrides: [sessionManagerProvider.overrideWith((ref) async => manager)]);
    await tester.tap(find.text('Sign in'));
    await tester.pumpAndSettle();
    expect(find.text('Sign in'), findsOneWidget);
    expect(find.byKey(const ValueKey('sign-in-error')), findsNothing);
  });

  testWidgets('a provider rejection shows a plain message, not the provider text', (tester) async {
    final client = FakeAuthClient()..onSignIn = () async => throw const AuthFailed('Errors.Internal (QUERY-Dfbe2)');
    final manager = await signedOutManager(client);
    await pumpApp(tester, overrides: [sessionManagerProvider.overrideWith((ref) async => manager)]);
    await tester.tap(find.text('Sign in'));
    await tester.pumpAndSettle();
    expect(find.text("Sign-in didn't complete. Try again."), findsOneWidget);
    expect(find.textContaining('QUERY'), findsNothing);
  });

  testWidgets('an unreachable provider says so', (tester) async {
    final client = FakeAuthClient()..onSignIn = () async => throw const AuthUnavailable();
    final manager = await signedOutManager(client);
    await pumpApp(tester, overrides: [sessionManagerProvider.overrideWith((ref) async => manager)]);
    await tester.tap(find.text('Sign in'));
    await tester.pumpAndSettle();
    expect(find.textContaining("Can't reach postit"), findsOneWidget);
  });

  testWidgets('an unexpected failure is not swallowed', (tester) async {
    final client = FakeAuthClient()..onSignIn = () async => throw StateError('boom');
    final manager = await signedOutManager(client);
    await pumpApp(tester, overrides: [sessionManagerProvider.overrideWith((ref) async => manager)]);
    await tester.tap(find.text('Sign in'));
    await tester.pumpAndSettle();
    expect(find.text('Something went wrong. Try again.'), findsOneWidget);
  });

  testWidgets('an expired session explains itself', (tester) async {
    final manager = await signedInManager();
    await manager.expire();
    await pumpApp(tester, overrides: [sessionManagerProvider.overrideWith((ref) async => manager)]);
    expect(find.text(sessionExpiredNotice), findsOneWidget);
  });

  testWidgets('the sign-in screen is left to right with no language switch', (tester) async {
    final manager = await signedOutManager();
    await pumpApp(tester, overrides: [sessionManagerProvider.overrideWith((ref) async => manager)]);
    expect(Directionality.of(tester.element(find.byType(SignInScreen))), TextDirection.ltr);
    expect(find.byType(DropdownButton<AppLocale>), findsNothing);
  });

  testWidgets('the sign-in screen shows enabled legal links and launches the tapped page', (tester) async {
    final manager = await signedOutManager();
    final launched = <Uri>[];
    await pumpApp(
      tester,
      overrides: [sessionManagerProvider.overrideWith((ref) async => manager)],
      legal: const LegalPagesDto(privacy: true, terms: false, dataDeletion: true),
      launchExternalUrl: (uri) async {
        launched.add(uri);
        return true;
      },
    );
    await tester.ensureVisible(find.byKey(const ValueKey('sign-in-legal-privacy')));
    await tester.pumpAndSettle();
    expect(find.text('Privacy policy'), findsOneWidget);
    expect(find.text('Data deletion'), findsOneWidget);
    expect(find.byKey(const ValueKey('sign-in-legal-terms')), findsNothing);
    await tester.tap(find.byKey(const ValueKey('sign-in-legal-data-deletion')));
    await tester.pumpAndSettle();
    expect(launched, [Uri.parse('https://api.test/legal/data-deletion')]);
  });

  testWidgets('the sign-in screen hides legal links when no pages are configured', (tester) async {
    final manager = await signedOutManager();
    await pumpApp(tester, overrides: [sessionManagerProvider.overrideWith((ref) async => manager)]);
    expect(find.byKey(const ValueKey('sign-in-legal-privacy')), findsNothing);
    expect(find.byKey(const ValueKey('sign-in-legal-terms')), findsNothing);
    expect(find.byKey(const ValueKey('sign-in-legal-data-deletion')), findsNothing);
  });
}
