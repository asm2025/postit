import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:postit/api/exports.dart';
import 'package:postit/data/auth/session_manager.dart';
import 'package:postit/data/http/api_error.dart';
import 'package:postit/l10n/gen/app_localizations.dart';
import 'package:postit/state/accounts.dart';
import 'package:postit/state/ai.dart';
import 'package:postit/state/brand_profile.dart';
import 'package:postit/state/platforms.dart';
import 'package:postit/state/providers.dart';
import 'package:postit/state/setup.dart';
import 'package:postit/state/user_preferences.dart';
import 'package:postit/state/workspace.dart';
import 'package:postit/ui/screens/shell_screen.dart';
import 'package:postit/ui/theme/app_theme.dart';
import 'package:postit/ui/widgets/setup_checklist_card.dart';

import '../../helpers/ai_harness.dart';
import '../../helpers/fake_accounts.dart';
import '../../helpers/fake_brand_campaigns.dart';
import '../../helpers/fake_users.dart';
import '../../helpers/fake_workspaces.dart';
import '../../helpers/harness.dart';
import '../../helpers/scripted_adapter.dart';

class _GatedMeRepository extends FakeMeRepository {
  _GatedMeRepository(super.prefs);

  Completer<void>? updateGate;

  @override
  Future<PreferencesDto> updatePreferences(UpdatePreferences body) async {
    if (updateGate case final gate?) await gate.future;
    return super.updatePreferences(body);
  }
}

class _Pumped {
  const _Pumped({
    required this.container,
    required this.prefs,
    required this.brand,
    required this.accounts,
    required this.ai,
  });

  final ProviderContainer container;
  final FakeMeRepository prefs;
  final CountedBrandProfileRepository brand;
  final FakeAccountsRepository accounts;
  final FakeAiRepository ai;
}

Future<ResponseBody> _serve(RequestOptions o) async {
  if (o.method == 'GET' && o.uri.path == '/api/v1/publish-jobs') {
    return ScriptedAdapter.json(200, {'data': <Object?>[], 'page': 1, 'page_size': 3, 'total': 0});
  }
  return ScriptedAdapter.json(404, {'code': 'not_found', 'status': 404});
}

Future<_Pumped> _pump(
  WidgetTester tester, {
  FakeMeRepository? prefs,
  CountedBrandProfileRepository? brand,
  FakeAccountsRepository? accounts,
  FakeAiRepository? ai,
  Future<List<AiPresetDto>?> Function()? aiPresets,
}) async {
  final prefsRepo = prefs ?? FakeMeRepository(fakePreferences('en-US', checklistDismissed: false));
  final brandRepo = brand ?? CountedBrandProfileRepository();
  final accountsRepo = accounts ?? FakeAccountsRepository([]);
  final aiRepo = ai ?? FakeAiRepository();
  final manager = await signedInManager();
  final dio = Dio(BaseOptions(baseUrl: 'https://api.test'))..httpClientAdapter = ScriptedAdapter(_serve);
  await pumpApp(
    tester,
    size: const Size(400, 2400),
    aiPresets: aiPresets,
    overrides: [
      sessionManagerProvider.overrideWith((ref) async => manager),
      meProvider.overrideWith((ref) async => fakeMe(StatusDto.active)),
      meRepositoryProvider.overrideWithValue(prefsRepo),
      brandProfileRepositoryProvider.overrideWithValue(brandRepo),
      accountsRepositoryProvider.overrideWithValue(accountsRepo),
      platformsRepositoryProvider.overrideWithValue(FakePlatformsRepository([fakePlatform()])),
      aiRepositoryProvider.overrideWithValue(aiRepo),
      apiDioProvider.overrideWithValue(dio),
    ],
  );
  final container = ProviderScope.containerOf(tester.element(find.byType(MaterialApp)));
  return _Pumped(container: container, prefs: prefsRepo, brand: brandRepo, accounts: accountsRepo, ai: aiRepo);
}

String _path(WidgetTester tester) => GoRouter.of(tester.element(find.byType(ShellScreen))).state.uri.path;

void _go(WidgetTester tester, String path) => GoRouter.of(tester.element(find.byType(ShellScreen))).go(path);

void main() {
  testWidgets('lists the undone items above Up next and opens their routes', (tester) async {
    final p = await _pump(tester, aiPresets: () async => [aiPreset()]);

    expect(find.text('Finish setting up'), findsOneWidget);
    expect(find.byKey(const ValueKey('setup-checklist-brand')), findsOneWidget);
    expect(find.byKey(const ValueKey('setup-checklist-account')), findsOneWidget);
    expect(find.byKey(const ValueKey('setup-checklist-ai')), findsOneWidget);
    expect(find.byKey(const ValueKey('setup-checklist-language')), findsNothing);
    expect(
      tester.getTopLeft(find.byKey(const ValueKey('setup-checklist'))).dy,
      lessThan(tester.getTopLeft(find.text('Up next')).dy),
    );

    await tester.tap(find.byKey(const ValueKey('setup-checklist-brand')));
    await tester.pumpAndSettle();
    expect(_path(tester), '/profile/brand');
    expect(p.container.read(setupReturnPathProvider).take(), isNull);

    _go(tester, '/home');
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('setup-checklist-account')));
    await tester.pumpAndSettle();
    expect(_path(tester), '/profile/accounts/connect');
    expect(p.container.read(setupReturnPathProvider).take(), isNull);

    _go(tester, '/home');
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('setup-checklist-ai')));
    await tester.pumpAndSettle();
    expect(_path(tester), '/profile/ai/new');
    expect(p.container.read(setupReturnPathProvider).take(), isNull);
  });

  testWidgets('Dismiss sends checklist_dismissed, disables while saving, and hides the card', (tester) async {
    final prefs = _GatedMeRepository(fakePreferences('en-US', checklistDismissed: false));
    final gate = Completer<void>();
    prefs.updateGate = gate;
    await _pump(tester, prefs: prefs);

    expect(find.text('Finish setting up'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('setup-checklist-dismiss')));
    await tester.pump();
    expect(tester.widget<OutlinedButton>(find.byKey(const ValueKey('setup-checklist-dismiss'))).onPressed, isNull);
    expect(find.text('Finish setting up'), findsOneWidget);

    gate.complete();
    await tester.pumpAndSettle();
    expect(find.text('Finish setting up'), findsNothing);
    expect(prefs.updates.single.toJson(), {'checklist_dismissed': true});
  });

  testWidgets('a failed Dismiss keeps the card and shows the error', (tester) async {
    final prefs = FakeMeRepository(fakePreferences('en-US', checklistDismissed: false))
      ..updateError = const ApiError(500, 'internal');
    await _pump(tester, prefs: prefs);

    await tester.tap(find.byKey(const ValueKey('setup-checklist-dismiss')));
    await tester.pumpAndSettle();

    expect(find.text('Finish setting up'), findsOneWidget);
    expect(find.byKey(const ValueKey('setup-checklist-error')), findsOneWidget);
    expect(find.text('Something went wrong on the server.'), findsOneWidget);
    expect(tester.widget<OutlinedButton>(find.byKey(const ValueKey('setup-checklist-dismiss'))).onPressed, isNotNull);
  });

  testWidgets('a failed Dismiss error does not return when the card hides and shows again', (tester) async {
    final prefs = FakeMeRepository(fakePreferences('en-US', checklistDismissed: false))
      ..updateError = const ApiError(500, 'internal');
    final p = await _pump(tester, prefs: prefs);

    await tester.tap(find.byKey(const ValueKey('setup-checklist-dismiss')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('setup-checklist-error')), findsOneWidget);

    prefs.prefs = fakePreferences('en-US', checklistDismissed: true);
    p.container.invalidate(userPreferencesProvider);
    await tester.pumpAndSettle();
    expect(find.text('Finish setting up'), findsNothing);

    prefs.prefs = fakePreferences('en-US', checklistDismissed: false);
    p.container.invalidate(userPreferencesProvider);
    await tester.pumpAndSettle();
    expect(find.text('Finish setting up'), findsOneWidget);
    expect(find.byKey(const ValueKey('setup-checklist-error')), findsNothing);
  });

  testWidgets('hidden when all items are done and when the preferences say dismissed', (tester) async {
    await _pump(
      tester,
      brand: CountedBrandProfileRepository(fakeBrandProfile(id: 'b1')),
      accounts: FakeAccountsRepository([fakeAccount('a1')]),
    );
    expect(find.text('Finish setting up'), findsNothing);

    await tester.pumpWidget(const SizedBox.shrink());
    await _pump(tester, prefs: FakeMeRepository(fakePreferences('en-US', checklistDismissed: true)));
    expect(find.text('Finish setting up'), findsNothing);
  });

  testWidgets('stays hidden while loading and when a source fails; Home stays usable', (tester) async {
    final gate = Completer<void>();
    final brand = CountedBrandProfileRepository()..getGate = gate;
    await _pump(tester, brand: brand);
    expect(find.text('Finish setting up'), findsNothing);
    expect(find.text('Up next'), findsOneWidget);

    gate.complete();
    await tester.pumpAndSettle();
    expect(find.text('Finish setting up'), findsOneWidget);

    await tester.pumpWidget(const SizedBox.shrink());
    final failing = CountedBrandProfileRepository()..getError = const ApiError(500, 'internal');
    await _pump(tester, brand: failing);
    expect(find.text('Finish setting up'), findsNothing);
    expect(find.text('Up next'), findsOneWidget);
  });

  testWidgets('a dismissed checklist sends no brand profile or AI provider request', (tester) async {
    final brand = CountedBrandProfileRepository();
    final ai = FakeAiRepository();
    await _pump(
      tester,
      prefs: FakeMeRepository(fakePreferences('en-US', checklistDismissed: true)),
      brand: brand,
      ai: ai,
      aiPresets: () async => [aiPreset()],
    );

    expect(brand.gets, 0);
    expect(ai.listProvidersCalls, isEmpty);
  });

  testWidgets('saving the brand from its link removes the brand item on Home', (tester) async {
    final brand = CountedBrandProfileRepository();
    await _pump(tester, brand: brand);

    expect(find.byKey(const ValueKey('setup-checklist-brand')), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('setup-checklist-brand')));
    await tester.pumpAndSettle();
    expect(_path(tester), '/profile/brand');

    await tester.enterText(find.byKey(const ValueKey('brand-description')), 'We bake bread');
    await tester.tap(find.byKey(const ValueKey('brand-save')));
    await tester.pumpAndSettle();
    expect(brand.puts, hasLength(1));

    await tester.tap(find.descendant(of: find.byType(NavigationBar), matching: find.text('Home')));
    await tester.pumpAndSettle();
    expect(_path(tester), '/home');
    expect(find.byKey(const ValueKey('setup-checklist-brand')), findsNothing);
    expect(find.byKey(const ValueKey('setup-checklist-account')), findsOneWidget);
  });

  testWidgets('the Brand screen shows a brand changed elsewhere, not the one Home keeps', (tester) async {
    final brand = CountedBrandProfileRepository(fakeBrandProfile(description: 'Old brand', id: 'b1'));
    await _pump(tester, brand: brand);
    expect(find.byKey(const ValueKey('setup-checklist')), findsOneWidget);

    brand.profile = fakeBrandProfile(description: 'Edited on the web', id: 'b1');
    final gate = Completer<void>();
    brand.getGate = gate;
    _go(tester, '/profile/brand');
    await tester.pump();
    await tester.pump();
    expect(find.text('Old brand'), findsNothing);
    expect(find.byType(CircularProgressIndicator), findsOneWidget);

    gate.complete();
    await tester.pumpAndSettle();
    expect(brand.gets, 2);
    await tester.enterText(find.byKey(const ValueKey('brand-audience')), 'Locals');
    await tester.tap(find.byKey(const ValueKey('brand-save')));
    await tester.pumpAndSettle();
    expect(brand.puts.single, containsPair('description', 'Edited on the web'));
    expect(brand.puts.single, containsPair('audience', 'Locals'));
  });

  testWidgets('a failed load on opening the Brand screen offers retry, never the brand Home keeps', (tester) async {
    final brand = CountedBrandProfileRepository(fakeBrandProfile(description: 'Old brand', id: 'b1'));
    await _pump(tester, brand: brand);

    brand
      ..profile = fakeBrandProfile(description: 'Edited on the web', id: 'b1')
      ..getError = const ApiError(500, 'internal');
    _go(tester, '/profile/brand');
    await tester.pumpAndSettle();
    expect(find.text('Old brand'), findsNothing);

    brand.getError = null;
    await tester.tap(find.byKey(const ValueKey('load-error-retry')));
    await tester.pumpAndSettle();
    expect(find.text('Edited on the web'), findsOneWidget);
  });

  testWidgets('AI providers and the composer load the providers again, not the ones Home keeps', (tester) async {
    final ai = FakeAiRepository();
    await _pump(tester, ai: ai, aiPresets: () async => [aiPreset()]);
    expect(ai.listProvidersCalls, hasLength(1));

    ai.providers = [aiOwnerProvider(id: 'p1', name: 'Added on the web')];
    _go(tester, '/profile/ai');
    await tester.pumpAndSettle();
    expect(find.text('Added on the web'), findsOneWidget);
    expect(ai.listProvidersCalls, hasLength(2));

    _go(tester, '/compose/new');
    await tester.pumpAndSettle();
    expect(ai.listProvidersCalls, hasLength(3));
  });

  testWidgets('no AI item on a presets 404', (tester) async {
    final ai = FakeAiRepository();
    await _pump(tester, ai: ai, aiPresets: () async => throw const ApiError(404, 'not_found'));

    expect(find.byKey(const ValueKey('setup-checklist-brand')), findsOneWidget);
    expect(find.byKey(const ValueKey('setup-checklist-account')), findsOneWidget);
    expect(find.byKey(const ValueKey('setup-checklist-ai')), findsNothing);
    expect(ai.listProvidersCalls, isEmpty);
  });

  for (final direction in [TextDirection.ltr, TextDirection.rtl]) {
    testWidgets('renders in ${direction.name}', (tester) async {
      final container = ProviderContainer(
        retry: (retryCount, error) => null,
        overrides: [
          sessionStateProvider.overrideWithValue(const SessionState.signedIn()),
          meRepositoryProvider.overrideWithValue(FakeMeRepository(fakePreferences('en-US', checklistDismissed: false))),
          brandProfileRepositoryProvider.overrideWithValue(CountedBrandProfileRepository()),
          accountsRepositoryProvider.overrideWithValue(FakeAccountsRepository([])),
          workspacesProvider.overrideWith((ref) async => [ownWorkspace()]),
          aiPresetsProvider.overrideWith((ref) async => null),
        ],
      );
      addTearDown(container.dispose);
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            locale: const Locale('en'),
            supportedLocales: AppLocalizations.supportedLocales,
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            theme: buildTheme(Brightness.light),
            home: Directionality(
              textDirection: direction,
              child: const Scaffold(body: SetupChecklistCard()),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(Directionality.of(tester.element(find.byType(SetupChecklistCard))), direction);
      expect(find.text('Finish setting up'), findsOneWidget);
      expect(find.byKey(const ValueKey('setup-checklist-brand')), findsOneWidget);
      expect(find.byKey(const ValueKey('setup-checklist-account')), findsOneWidget);
      final chevron = direction == TextDirection.rtl ? LucideIcons.chevronLeft : LucideIcons.chevronRight;
      expect(
        find.descendant(of: find.byKey(const ValueKey('setup-checklist-brand')), matching: find.byIcon(chevron)),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
    });
  }
}
