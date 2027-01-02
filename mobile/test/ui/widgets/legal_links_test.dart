import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:postit/api/exports.dart';
import 'package:postit/data/repositories/preferences_repository.dart';
import 'package:postit/l10n/gen/app_localizations.dart';
import 'package:postit/state/providers.dart';
import 'package:postit/ui/theme/app_theme.dart';
import 'package:postit/ui/widgets/legal_links.dart';

import '../../helpers/harness.dart' show testConfig;

AuthConfigDto _config(LegalPagesDto? legal) => AuthConfigDto(
  issuer: 'https://idp.test',
  clientId: 'web',
  androidClientId: 'android',
  iosClientId: 'ios',
  scopes: const ['openid'],
  legal: legal,
);

Future<List<Uri>> _pump(
  WidgetTester tester,
  Widget child, {
  LegalPagesDto? legal,
  TextDirection direction = TextDirection.ltr,
}) async {
  final launched = <Uri>[];
  await tester.pumpWidget(
    ProviderScope(
      retry: (retryCount, error) => null,
      overrides: [
        appConfigProvider.overrideWithValue(testConfig),
        preferencesProvider.overrideWithValue(PreferencesRepository(null)),
        authConfigProvider.overrideWith((ref) async => _config(legal)),
        launchExternalUrlProvider.overrideWithValue((uri) async {
          launched.add(uri);
          return true;
        }),
      ],
      child: MaterialApp(
        locale: const Locale('en'),
        supportedLocales: AppLocalizations.supportedLocales,
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        theme: buildTheme(Brightness.light),
        home: Directionality(
          textDirection: direction,
          child: Scaffold(body: SingleChildScrollView(child: child)),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  return launched;
}

void main() {
  group('legalUri', () {
    test('appends legal and the slug to root, trailing-slash, and subpath servers', () {
      expect(
        legalUri(Uri.parse('https://api.postit.com'), 'privacy').toString(),
        'https://api.postit.com/legal/privacy',
      );
      expect(legalUri(Uri.parse('https://api.postit.com/'), 'terms').toString(), 'https://api.postit.com/legal/terms');
      expect(
        legalUri(Uri.parse('https://host.example/postit'), 'data-deletion').toString(),
        'https://host.example/postit/legal/data-deletion',
      );
    });

    test('drops any query and fragment from the server URL', () {
      expect(
        legalUri(Uri.parse('https://host.example/postit/?x=1#section'), 'privacy').toString(),
        'https://host.example/postit/legal/privacy',
      );
    });
  });

  group('LegalSettingsCard', () {
    testWidgets('renders nothing when all flags are false or legal is null', (tester) async {
      await _pump(
        tester,
        const LegalSettingsCard(),
        legal: const LegalPagesDto(privacy: false, terms: false, dataDeletion: false),
      );
      expect(find.byKey(const ValueKey('legal-privacy')), findsNothing);
      expect(find.byKey(const ValueKey('legal-terms')), findsNothing);
      expect(find.byKey(const ValueKey('legal-data-deletion')), findsNothing);

      await _pump(tester, const LegalSettingsCard(), legal: null);
      expect(find.byKey(const ValueKey('legal-privacy')), findsNothing);
    });

    testWidgets('renders enabled rows in order and launches them', (tester) async {
      final launched = await _pump(
        tester,
        const LegalSettingsCard(),
        legal: const LegalPagesDto(privacy: true, terms: true, dataDeletion: false),
      );
      expect(find.text('Privacy policy'), findsOneWidget);
      expect(find.text('Terms of service'), findsOneWidget);
      expect(find.byKey(const ValueKey('legal-data-deletion')), findsNothing);
      expect(
        tester.getTopLeft(find.text('Privacy policy')).dy,
        lessThan(tester.getTopLeft(find.text('Terms of service')).dy),
      );

      await tester.tap(find.byKey(const ValueKey('legal-privacy')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('legal-terms')));
      await tester.pumpAndSettle();
      expect(launched, [Uri.parse('https://api.test/legal/privacy'), Uri.parse('https://api.test/legal/terms')]);
    });

    testWidgets('renders in both left-to-right and right-to-left layouts', (tester) async {
      for (final direction in [TextDirection.ltr, TextDirection.rtl]) {
        final launched = await _pump(
          tester,
          const LegalSettingsCard(),
          legal: const LegalPagesDto(privacy: true, terms: false, dataDeletion: false),
          direction: direction,
        );
        expect(find.text('Privacy policy'), findsOneWidget, reason: '$direction');
        await tester.tap(find.byKey(const ValueKey('legal-privacy')));
        await tester.pumpAndSettle();
        expect(launched, [Uri.parse('https://api.test/legal/privacy')], reason: '$direction');
      }
    });
  });

  group('LegalLinksRow', () {
    testWidgets('renders nothing when all flags are false or legal is null', (tester) async {
      await _pump(
        tester,
        const LegalLinksRow(),
        legal: const LegalPagesDto(privacy: false, terms: false, dataDeletion: false),
      );
      expect(find.byKey(const ValueKey('sign-in-legal-privacy')), findsNothing);

      await _pump(tester, const LegalLinksRow(), legal: null);
      expect(find.byKey(const ValueKey('sign-in-legal-privacy')), findsNothing);
    });

    testWidgets('renders enabled buttons in order with touch targets and launches them', (tester) async {
      final launched = await _pump(
        tester,
        const LegalLinksRow(),
        legal: const LegalPagesDto(privacy: false, terms: true, dataDeletion: true),
      );
      expect(find.text('Terms of service'), findsOneWidget);
      expect(find.text('Data deletion'), findsOneWidget);
      expect(find.byKey(const ValueKey('sign-in-legal-privacy')), findsNothing);
      expect(
        tester.getTopLeft(find.text('Terms of service')).dx,
        lessThan(tester.getTopLeft(find.text('Data deletion')).dx),
      );
      final size = tester.getSize(find.byKey(const ValueKey('sign-in-legal-terms')));
      expect(size.height, greaterThanOrEqualTo(48));

      await tester.tap(find.byKey(const ValueKey('sign-in-legal-terms')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('sign-in-legal-data-deletion')));
      await tester.pumpAndSettle();
      expect(launched, [Uri.parse('https://api.test/legal/terms'), Uri.parse('https://api.test/legal/data-deletion')]);
    });
  });
}
