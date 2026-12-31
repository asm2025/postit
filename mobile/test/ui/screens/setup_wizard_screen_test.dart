import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:postit/api/exports.dart';
import 'package:postit/data/auth/session_manager.dart';
import 'package:postit/data/http/api_error.dart';
import 'package:postit/data/repositories/preferences_repository.dart';
import 'package:postit/l10n/gen/app_localizations.dart';
import 'package:postit/state/accounts.dart';
import 'package:postit/state/ai.dart';
import 'package:postit/state/brand_profile.dart';
import 'package:postit/state/platforms.dart';
import 'package:postit/state/providers.dart';
import 'package:postit/state/setup.dart';
import 'package:postit/state/user_preferences.dart';
import 'package:postit/state/workspace.dart';
import 'package:postit/ui/screens/setup_wizard_screen.dart';
import 'package:postit/ui/theme/app_theme.dart';

import '../../helpers/ai_harness.dart';
import '../../helpers/fake_accounts.dart';
import '../../helpers/fake_brand_campaigns.dart';
import '../../helpers/fake_users.dart';
import '../../helpers/fake_workspaces.dart';
import '../../helpers/harness.dart';
import '../../helpers/isolates.dart';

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

Future<_Pumped> _pump(
  WidgetTester tester, {
  FakeMeRepository? prefs,
  CountedBrandProfileRepository? brand,
  FakeAccountsRepository? accounts,
  FakeAiRepository? ai,
  Future<List<AiPresetDto>?> Function()? aiPresets,
  String? zone = 'UTC',
  bool autoSetup = true,
  bool settle = true,
  List<WorkspaceDto> workspaces = const [],
  StatusDto meStatus = StatusDto.active,
  Future<String?> Function()? deviceZone,
  List<Override> overrides = const [],
}) async {
  final prefsRepo =
      prefs ??
      FakeMeRepository(fakePreferences('en-US', timezone: null, setupPending: true, checklistDismissed: false));
  final brandRepo = brand ?? CountedBrandProfileRepository();
  final accountsRepo = accounts ?? FakeAccountsRepository([]);
  final aiRepo = ai ?? FakeAiRepository();
  final manager = await signedInManager();
  await pumpApp(
    tester,
    zone: zone,
    autoSetup: autoSetup,
    settle: settle,
    workspaces: workspaces,
    aiPresets: aiPresets,
    overrides: [
      sessionManagerProvider.overrideWith((ref) async => manager),
      meProvider.overrideWith((ref) async => fakeMe(meStatus)),
      meRepositoryProvider.overrideWithValue(prefsRepo),
      brandProfileRepositoryProvider.overrideWithValue(brandRepo),
      accountsRepositoryProvider.overrideWithValue(accountsRepo),
      platformsRepositoryProvider.overrideWithValue(FakePlatformsRepository([fakePlatform()])),
      aiRepositoryProvider.overrideWithValue(aiRepo),
      deviceZoneProvider.overrideWith((ref) async => deviceZone == null ? null : await deviceZone()),
      ...overrides,
    ],
  );
  final container = ProviderScope.containerOf(tester.element(find.byType(MaterialApp)));
  return _Pumped(container: container, prefs: prefsRepo, brand: brandRepo, accounts: accountsRepo, ai: aiRepo);
}

String _path(WidgetTester tester) => GoRouter.of(tester.element(find.byType(Scaffold).first)).state.uri.path;

FakeMeRepository _pendingPrefs({String? timezone}) =>
    FakeMeRepository(fakePreferences('en-US', timezone: timezone, setupPending: true, checklistDismissed: false));

CountedBrandProfileRepository _doneBrand() => CountedBrandProfileRepository(fakeBrandProfile(id: 'b1'));

void main() {
  Future<void> pumpSettle(WidgetTester tester) async {
    await tester.pump();
    await tester.pump();
    await tester.pump();
  }

  testWidgets('first-run redirect opens the wizard once and leaving does not reopen it', (tester) async {
    final p = await _pump(tester, aiPresets: () async => null);

    expect(_path(tester), '/setup');
    expect(find.byKey(const ValueKey('setup-step-title')), findsOneWidget);
    expect(find.text('Step 1 of 3'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('setup-later')));
    await tester.pumpAndSettle();
    expect(_path(tester), '/home');
    expect(find.byKey(const ValueKey('setup-step-title')), findsNothing);

    final router = GoRouter.of(tester.element(find.byType(Scaffold).first));
    router.go('/profile/preferences');
    await tester.pumpAndSettle();
    expect(_path(tester), '/profile/preferences');
    expect(p.prefs.updates, isEmpty);
  });

  testWidgets('resumes at the first undone step', (tester) async {
    await _pump(
      tester,
      prefs: _pendingPrefs(timezone: 'Europe/Paris'),
      brand: CountedBrandProfileRepository(fakeBrandProfile(description: 'Old', id: null)),
      aiPresets: () async => null,
    );
    expect(_path(tester), '/setup');
    expect(find.text('Step 2 of 3'), findsOneWidget);
    expect(tester.widget<Text>(find.byKey(const ValueKey('setup-step-title'))).data, 'Describe your brand');
  });

  testWidgets('resumes on the last step when every step is done', (tester) async {
    await _pump(
      tester,
      prefs: _pendingPrefs(timezone: 'Europe/Paris'),
      brand: _doneBrand(),
      accounts: FakeAccountsRepository([fakeAccount('a1')]),
      aiPresets: () async => null,
    );
    expect(_path(tester), '/setup');
    expect(find.text('Step 3 of 3'), findsOneWidget);
    expect(tester.widget<Text>(find.byKey(const ValueKey('setup-step-title'))).data, 'Connect an account');
    expect(find.text('You have an account connected.'), findsOneWidget);
    expect(find.text('Select Finish to continue.'), findsOneWidget);
  });

  testWidgets('with zone null, a device zone that resolves after the step opened is shown and saved', (tester) async {
    final device = Completer<String?>();
    final p = await _pump(
      tester,
      prefs: _pendingPrefs(),
      aiPresets: () async => null,
      zone: null,
      deviceZone: () => device.future,
    );
    expect(_path(tester), '/setup');
    expect(find.text('UTC'), findsOneWidget);

    device.complete('America/Chicago');
    await tester.pumpAndSettle();
    expect(find.text('America/Chicago'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('setup-next')));
    await tester.pumpAndSettle();
    expect(p.prefs.updates.single.timezone, 'America/Chicago');
    expect(tester.widget<Text>(find.byKey(const ValueKey('setup-step-title'))).data, 'Describe your brand');
  });

  testWidgets('a picked zone wins over a device zone that arrives later', (tester) async {
    final device = Completer<String?>();
    final p = await _pump(
      tester,
      prefs: _pendingPrefs(),
      aiPresets: () async => null,
      zone: null,
      deviceZone: () => device.future,
    );
    expect(_path(tester), '/setup');

    await tester.tap(find.byKey(const ValueKey('setup-zone-picker')));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const ValueKey('zone-search')), 'Europe/Paris');
    await tester.pumpAndSettle();
    await tester.tap(find.text('Europe/Paris').last);
    await tester.pumpAndSettle();
    expect(find.text('Europe/Paris'), findsOneWidget);

    device.complete('America/Chicago');
    await tester.pumpAndSettle();
    expect(find.text('Europe/Paris'), findsOneWidget);
    expect(find.text('America/Chicago'), findsNothing);

    await tester.tap(find.byKey(const ValueKey('setup-next')));
    await tester.pumpAndSettle();
    expect(p.prefs.updates.single.timezone, 'Europe/Paris');
  });

  testWidgets('saving the zone and the brand advances, trims, keeps the rest, and reloads the brand', (tester) async {
    final brand = CountedBrandProfileRepository(
      fakeBrandProfile(
        description: '  Old description  ',
        audience: 'Old audience',
        offerings: 'Old offerings',
        avoidWords: ['cheap'],
        examples: ['An example post'],
        defaultLanguage: 'en-US',
      ),
    );
    final p = await _pump(tester, prefs: _pendingPrefs(), brand: brand, aiPresets: () async => null);

    await tester.tap(find.byKey(const ValueKey('setup-next')));
    await tester.pumpAndSettle();
    expect(p.prefs.updates.single.timezone, 'UTC');
    expect(tester.widget<Text>(find.byKey(const ValueKey('setup-step-title'))).data, 'Describe your brand');
    expect(
      tester.widget<TextField>(find.byKey(const ValueKey('setup-brand-description'))).controller!.text,
      '  Old description  ',
    );
    expect(
      tester.widget<TextField>(find.byKey(const ValueKey('setup-brand-audience'))).controller!.text,
      'Old audience',
    );
    expect(
      tester.widget<TextField>(find.byKey(const ValueKey('setup-brand-offerings'))).controller!.text,
      'Old offerings',
    );
    expect(brand.gets, 1);

    await tester.enterText(find.byKey(const ValueKey('setup-brand-description')), '  New description  ');
    await tester.enterText(find.byKey(const ValueKey('setup-brand-audience')), '  New audience ');
    await tester.enterText(find.byKey(const ValueKey('setup-brand-offerings')), '   ');
    await tester.tap(find.byKey(const ValueKey('setup-next')));
    await tester.pumpAndSettle();

    expect(brand.puts.single, {
      'description': 'New description',
      'audience': 'New audience',
      'offerings': '',
      'avoid_words': ['cheap'],
      'default_language': 'en-US',
      'examples': ['An example post'],
    });
    expect(brand.gets, 2);
    expect(tester.widget<Text>(find.byKey(const ValueKey('setup-step-title'))).data, 'Connect an account');
  });

  testWidgets('whitespace-only brand fields send nothing and still advance', (tester) async {
    final p = await _pump(
      tester,
      prefs: _pendingPrefs(timezone: 'Europe/Paris'),
      brand: CountedBrandProfileRepository(),
      aiPresets: () async => null,
    );
    expect(tester.widget<Text>(find.byKey(const ValueKey('setup-step-title'))).data, 'Describe your brand');

    await tester.enterText(find.byKey(const ValueKey('setup-brand-description')), '   ');
    await tester.enterText(find.byKey(const ValueKey('setup-brand-audience')), '\t ');
    await tester.enterText(find.byKey(const ValueKey('setup-brand-offerings')), '\n');
    await tester.tap(find.byKey(const ValueKey('setup-next')));
    await tester.pumpAndSettle();

    expect(p.brand.puts, isEmpty);
    expect(tester.widget<Text>(find.byKey(const ValueKey('setup-step-title'))).data, 'Connect an account');
  });

  testWidgets('the brand fields read in the direction of their content', (tester) async {
    await _pump(
      tester,
      prefs: _pendingPrefs(timezone: 'Europe/Paris'),
      brand: CountedBrandProfileRepository(),
      aiPresets: () async => null,
    );
    final field = find.byKey(const ValueKey('setup-brand-description'));
    await tester.enterText(field, 'مرحبا بكم');
    await tester.pump();
    expect(tester.widget<TextField>(field).textDirection, TextDirection.rtl);
    await tester.enterText(field, 'Hello there');
    await tester.pump();
    expect(tester.widget<TextField>(field).textDirection, TextDirection.ltr);
  });

  testWidgets('a failed save shows the error and stays on the step', (tester) async {
    final p = await _pump(tester, prefs: _pendingPrefs(), aiPresets: () async => null);
    p.prefs.updateError = const ApiError(500, 'internal');

    await tester.tap(find.byKey(const ValueKey('setup-next')));
    await tester.pumpAndSettle();

    expect(find.text('Something went wrong on the server.'), findsOneWidget);
    expect(tester.widget<Text>(find.byKey(const ValueKey('setup-step-title'))).data, 'Time zone');
    expect(_path(tester), '/setup');
  });

  testWidgets('Skip clears a failed save error before the next step', (tester) async {
    final p = await _pump(tester, prefs: _pendingPrefs(), aiPresets: () async => null);
    p.prefs.updateError = const ApiError(500, 'internal');

    await tester.tap(find.byKey(const ValueKey('setup-next')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('setup-error')), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('setup-skip')));
    await tester.pumpAndSettle();
    expect(tester.widget<Text>(find.byKey(const ValueKey('setup-step-title'))).data, 'Describe your brand');
    expect(find.byKey(const ValueKey('setup-error')), findsNothing);
  });

  testWidgets('whitespace-only brand fields clear a failed save error and advance', (tester) async {
    final brand = CountedBrandProfileRepository()..putError = const ApiError(500, 'internal');
    await _pump(
      tester,
      prefs: _pendingPrefs(timezone: 'Europe/Paris'),
      brand: brand,
      aiPresets: () async => null,
    );

    await tester.enterText(find.byKey(const ValueKey('setup-brand-description')), 'Draft');
    await tester.tap(find.byKey(const ValueKey('setup-next')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('setup-error')), findsOneWidget);

    await tester.enterText(find.byKey(const ValueKey('setup-brand-description')), '   ');
    await tester.ensureVisible(find.byKey(const ValueKey('setup-next')));
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('setup-next')));
    await tester.pumpAndSettle();
    expect(tester.widget<Text>(find.byKey(const ValueKey('setup-step-title'))).data, 'Connect an account');
    expect(find.byKey(const ValueKey('setup-error')), findsNothing);
  });

  testWidgets('Do this later goes home without saving and is not redirected again', (tester) async {
    final p = await _pump(tester, prefs: _pendingPrefs(), aiPresets: () async => null);
    expect(_path(tester), '/setup');

    await tester.tap(find.byKey(const ValueKey('setup-later')));
    await tester.pumpAndSettle();

    expect(_path(tester), '/home');
    expect(p.prefs.updates, isEmpty);
    expect(p.prefs.prefs.setupCompletedAt, isNull);
    expect(find.byKey(const ValueKey('setup-step-title')), findsNothing);
  });

  testWidgets('Android Back goes home without saving and is not redirected again', (tester) async {
    final p = await _pump(tester, prefs: _pendingPrefs(), aiPresets: () async => null);
    expect(_path(tester), '/setup');

    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();

    expect(_path(tester), '/home');
    expect(p.prefs.updates, isEmpty);
    expect(p.prefs.prefs.setupCompletedAt, isNull);
    expect(find.byKey(const ValueKey('setup-step-title')), findsNothing);
  });

  testWidgets('Skip setup sends setup_completed and goes home', (tester) async {
    final p = await _pump(tester, prefs: _pendingPrefs(), aiPresets: () async => null);
    expect(_path(tester), '/setup');

    await tester.tap(find.byKey(const ValueKey('setup-skip-all')));
    await tester.pumpAndSettle();

    expect(p.prefs.updates.map((u) => u.setupCompleted), [true]);
    expect(_path(tester), '/home');
  });

  testWidgets('Finish sends setup_completed and goes home', (tester) async {
    final p = await _pump(
      tester,
      prefs: _pendingPrefs(timezone: 'Europe/Paris'),
      brand: _doneBrand(),
      accounts: FakeAccountsRepository([fakeAccount('a1')]),
      aiPresets: () async => null,
    );
    expect(find.widgetWithText(FilledButton, 'Finish'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('setup-next')));
    await tester.pumpAndSettle();

    expect(p.prefs.updates.map((u) => u.setupCompleted), [true]);
    expect(_path(tester), '/home');
  });

  testWidgets('Skip advances the step without saving', (tester) async {
    final p = await _pump(tester, prefs: _pendingPrefs(), aiPresets: () async => null);

    await tester.tap(find.byKey(const ValueKey('setup-skip')));
    await tester.pumpAndSettle();

    expect(p.prefs.updates, isEmpty);
    expect(tester.widget<Text>(find.byKey(const ValueKey('setup-step-title'))).data, 'Describe your brand');
  });

  for (final status in [404, 500]) {
    testWidgets('a presets $status leaves three steps', (tester) async {
      await _pump(
        tester,
        prefs: _pendingPrefs(timezone: 'Europe/Paris'),
        brand: _doneBrand(),
        accounts: FakeAccountsRepository([fakeAccount('a1')]),
        aiPresets: () async => throw ApiError(status, status == 404 ? 'not_found' : 'internal'),
      );
      expect(_path(tester), '/setup');
      expect(find.text('Step 3 of 3'), findsOneWidget);
      expect(find.byKey(const ValueKey('setup-add-ai')), findsNothing);
    });
  }

  testWidgets('with a presets catalog there is a fourth step, and it opens add provider', (tester) async {
    final p = await _pump(
      tester,
      prefs: _pendingPrefs(timezone: 'Europe/Paris'),
      brand: _doneBrand(),
      accounts: FakeAccountsRepository([fakeAccount('a1')]),
      aiPresets: () async => [aiPreset()],
    );
    expect(_path(tester), '/setup');
    expect(find.text('Step 4 of 4'), findsOneWidget);
    expect(tester.widget<Text>(find.byKey(const ValueKey('setup-step-title'))).data, 'Add an AI provider');

    await tester.tap(find.byKey(const ValueKey('setup-add-ai')));
    await tester.pumpAndSettle();

    expect(_path(tester), '/profile/ai/new');
    expect(p.container.read(setupReturnPathProvider).take(), '/setup');
  });

  testWidgets('the account step opens connect and sets the return path', (tester) async {
    final p = await _pump(
      tester,
      prefs: _pendingPrefs(timezone: 'Europe/Paris'),
      brand: _doneBrand(),
      aiPresets: () async => null,
    );
    expect(tester.widget<Text>(find.byKey(const ValueKey('setup-step-title'))).data, 'Connect an account');
    expect(find.byKey(const ValueKey('setup-connect-account')), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('setup-connect-account')));
    await tester.pumpAndSettle();

    expect(_path(tester), '/profile/accounts/connect');
    expect(p.container.read(setupReturnPathProvider).take(), '/setup');
  });

  testWidgets('no step shows while presets load and Do this later still leaves', (tester) async {
    final presets = Completer<List<AiPresetDto>?>();
    final p = await _pump(tester, prefs: _pendingPrefs(), aiPresets: () => presets.future, settle: false);
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }

    expect(_path(tester), '/setup');
    expect(p.container.read(setupSessionHandledProvider), isTrue);
    expect(find.byType(CircularProgressIndicator), findsWidgets);
    expect(find.byKey(const ValueKey('setup-step-title')), findsNothing);
    expect(find.byKey(const ValueKey('setup-later')), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('setup-later')));
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(_path(tester), '/home');
    presets.complete(null);
    await tester.pumpAndSettle();
  });

  testWidgets('a failed load offers retry and Do this later works on the error', (tester) async {
    final brand = CountedBrandProfileRepository()..getError = const ApiError(500, 'internal');
    final p = await _pump(tester, prefs: _pendingPrefs(), brand: brand, aiPresets: () async => null);
    expect(_path(tester), '/setup');
    expect(find.byKey(const ValueKey('load-error-retry')), findsOneWidget);
    expect(find.byKey(const ValueKey('setup-later')), findsOneWidget);

    brand.getError = null;
    await tester.tap(find.byKey(const ValueKey('load-error-retry')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('setup-step-title')), findsOneWidget);
    expect(brand.gets, 2);

    brand.getError = const ApiError(500, 'internal');
    p.container.invalidate(brandProfileProvider);
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('load-error-retry')), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('setup-later')));
    await tester.pumpAndSettle();
    expect(_path(tester), '/home');
  });

  testWidgets('pending users are never redirected', (tester) async {
    await _pump(tester, prefs: _pendingPrefs(), meStatus: StatusDto.pending, aiPresets: () async => null);
    expect(_path(tester), '/pending');
    expect(find.byKey(const ValueKey('setup-step-title')), findsNothing);
  });

  testWidgets('delegated workspaces are never redirected', (tester) async {
    final gate = Completer<PreferencesDto>();
    final prefs = _pendingPrefs()..loadGate = gate;
    final p = await _pump(
      tester,
      prefs: prefs,
      workspaces: [
        ownWorkspace(),
        delegatedWorkspace('ownerA', name: 'Olive'),
      ],
      aiPresets: () async => null,
      settle: false,
    );
    await pumpSettle(tester);
    p.container.read(activeWorkspaceOwnerIdProvider.notifier).switchTo('ownerA');
    await tester.pump();
    gate.complete(prefs.prefs);
    await tester.pumpAndSettle();

    expect(_path(tester), '/home');
    expect(find.byKey(const ValueKey('setup-step-title')), findsNothing);
  });

  for (final path in ['/profile/accounts/connect', '/profile/ai/new']) {
    testWidgets('no redirect from $path', (tester) async {
      final gate = Completer<PreferencesDto>();
      final prefs = _pendingPrefs()..loadGate = gate;
      await _pump(tester, prefs: prefs, aiPresets: () async => null, settle: false);
      await pumpSettle(tester);
      await tester.pump();
      final router = GoRouter.of(tester.element(find.byType(Scaffold).first));
      router.go(path);
      await tester.pump();
      gate.complete(prefs.prefs);
      await tester.pumpAndSettle();

      expect(_path(tester), path);
      expect(find.byKey(const ValueKey('setup-step-title')), findsNothing);
    });
  }

  testWidgets('preferences that arrive late never take the user out of an unsaved post', (tester) async {
    final gate = Completer<PreferencesDto>();
    final prefs = _pendingPrefs()..loadGate = gate;
    await _pump(tester, prefs: prefs, aiPresets: () async => null, settle: false);
    await pumpSettle(tester);
    GoRouter.of(tester.element(find.byType(Scaffold).first)).go('/compose/new');
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    await tester.enterText(find.byKey(const ValueKey('composer-text')), 'My unsaved post');
    await tester.pump();

    gate.complete(prefs.prefs);
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    expect(_path(tester), '/compose/new');
    expect(find.text('My unsaved post'), findsOneWidget);

    // Home is where setup opens, but the post still waits in its tab.
    await tester.tap(find.descendant(of: find.byType(NavigationBar), matching: find.text('Home')));
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    expect(_path(tester), '/home');
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('preferences that arrive late leave the open page, and setup opens on Home', (tester) async {
    final gate = Completer<PreferencesDto>();
    final prefs = _pendingPrefs()..loadGate = gate;
    await _pump(tester, prefs: prefs, aiPresets: () async => null, settle: false);
    await pumpSettle(tester);
    GoRouter.of(tester.element(find.byType(Scaffold).first)).go('/profile/delegations');
    await tester.pump();
    gate.complete(prefs.prefs);
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    expect(_path(tester), '/profile/delegations');

    await tester.tap(find.descendant(of: find.byType(NavigationBar), matching: find.text('Home')));
    await tester.pumpAndSettle();
    expect(_path(tester), '/setup');
  });

  /// Adds a provider from the wizard's AI step, with [ai] deciding how its one test ends.
  Future<void> addProvider(WidgetTester tester, FakeAiRepository ai) async {
    await _pump(
      tester,
      prefs: _pendingPrefs(timezone: 'Europe/Paris'),
      brand: _doneBrand(),
      accounts: FakeAccountsRepository([fakeAccount('a1')]),
      ai: ai,
      aiPresets: () async => [aiPreset(name: 'Llama Local', local: true)],
    );
    await tester.tap(find.byKey(const ValueKey('setup-add-ai')));
    await tester.pumpAndSettle();
    await tester.tap(findIsolatedText('Choose Llama Local'));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.byKey(const ValueKey('ai-add-submit')));
    await tester.tap(find.byKey(const ValueKey('ai-add-submit')));
    await tester.pumpAndSettle();
    expect(ai.testCalls, hasLength(1));
    expect(_path(tester), '/setup');
    expect(tester.widget<Text>(find.byKey(const ValueKey('setup-step-title'))).data, 'Add an AI provider');
  }

  testWidgets('a provider added from setup whose test fails says why, not that all is done', (tester) async {
    await addProvider(
      tester,
      FakeAiRepository(
        testResult: aiTestResult(ok: false, reason: 'key_rejected', providerMessage: 'Invalid API key'),
      ),
    );

    expect(find.textContaining('The provider refused the key.'), findsOneWidget);
    expect(find.textContaining('Invalid API key'), findsOneWidget);
    expect(find.textContaining('its connection test failed'), findsOneWidget);
    expect(find.text('You have an AI provider added.'), findsNothing);
  });

  testWidgets('a provider added from setup that could not be tested says so', (tester) async {
    await addProvider(tester, FakeAiRepository()..testError = const ApiError(429, 'rate_limited'));

    expect(find.textContaining('could not be tested'), findsOneWidget);
    expect(find.text('You have an AI provider added.'), findsNothing);
  });

  testWidgets('a provider added from setup that answers its test is done', (tester) async {
    await addProvider(tester, FakeAiRepository());

    expect(find.text('You have an AI provider added.'), findsOneWidget);
    expect(find.byKey(const ValueKey('setup-ai-problem')), findsNothing);
  });

  testWidgets('a failed provider test opens the AI step even with an earlier step skipped', (tester) async {
    final ai = FakeAiRepository(testResult: aiTestResult(ok: false, reason: 'key_rejected'));
    await _pump(
      tester,
      prefs: _pendingPrefs(timezone: 'Europe/Paris'),
      brand: _doneBrand(),
      ai: ai,
      aiPresets: () async => [aiPreset(name: 'Llama Local', local: true)],
    );
    await tester.tap(find.byKey(const ValueKey('setup-skip')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('setup-add-ai')));
    await tester.pumpAndSettle();
    await tester.tap(findIsolatedText('Choose Llama Local'));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.byKey(const ValueKey('ai-add-submit')));
    await tester.tap(find.byKey(const ValueKey('ai-add-submit')));
    await tester.pumpAndSettle();

    expect(tester.widget<Text>(find.byKey(const ValueKey('setup-step-title'))).data, 'Add an AI provider');
    expect(find.textContaining('The provider refused the key.'), findsOneWidget);
  });

  testWidgets('connecting from the account step returns to setup after Done', (tester) async {
    final accounts = FakeAccountsRepository([])
      ..credentialResponse = CredentialCheckResponse(
        connectId: 'cid1',
        pendingId: 'pid1',
        expiresAt: DateTime.utc(2026, 12, 1),
        discovered: [
          DiscoveredAccountDto.fromJson({'remote_id': 'r1', 'display_name': 'One'}),
        ],
      )
      ..confirmResponse = ConfirmResponse(connected: const [], skippedElsewhere: 0, unknown: const []);
    await _pump(
      tester,
      prefs: _pendingPrefs(timezone: 'Europe/Paris'),
      brand: _doneBrand(),
      accounts: accounts,
      aiPresets: () async => null,
    );
    await tester.tap(find.byKey(const ValueKey('setup-connect-account')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('connect-p1')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('connect-check')));
    await tester.pumpAndSettle();
    expect(_path(tester), '/profile/accounts/connect/confirm');
    await tester.tap(find.byKey(const ValueKey('connect-confirm')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('connect-done')));
    await tester.pumpAndSettle();

    expect(_path(tester), '/setup');
    expect(tester.widget<Text>(find.byKey(const ValueKey('setup-step-title'))).data, 'Connect an account');
  });

  testWidgets('canceling from the account step returns to setup', (tester) async {
    final accounts = FakeAccountsRepository([])
      ..credentialResponse = CredentialCheckResponse(
        connectId: 'cid1',
        pendingId: 'pid1',
        expiresAt: DateTime.utc(2026, 12, 1),
        discovered: [
          DiscoveredAccountDto.fromJson({'remote_id': 'r1', 'display_name': 'One'}),
        ],
      );
    await _pump(
      tester,
      prefs: _pendingPrefs(timezone: 'Europe/Paris'),
      brand: _doneBrand(),
      accounts: accounts,
      aiPresets: () async => null,
    );
    await tester.tap(find.byKey(const ValueKey('setup-connect-account')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('connect-p1')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('connect-check')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('connect-cancel')));
    await tester.pumpAndSettle();

    expect(accounts.cancelPendingCalls, ['pid1']);
    expect(_path(tester), '/setup');
  });

  testWidgets('leaving the connect flow by the Home tab clears the return path', (tester) async {
    final accounts = FakeAccountsRepository([])
      ..credentialResponse = CredentialCheckResponse(
        connectId: 'cid1',
        pendingId: 'pid1',
        expiresAt: DateTime.utc(2026, 12, 1),
        discovered: [
          DiscoveredAccountDto.fromJson({'remote_id': 'r1', 'display_name': 'One'}),
        ],
      )
      ..confirmResponse = ConfirmResponse(connected: const [], skippedElsewhere: 0, unknown: const []);
    final p = await _pump(
      tester,
      prefs: _pendingPrefs(timezone: 'Europe/Paris'),
      brand: _doneBrand(),
      accounts: accounts,
      aiPresets: () async => null,
    );
    await tester.tap(find.byKey(const ValueKey('setup-connect-account')));
    await tester.pumpAndSettle();
    expect(_path(tester), '/profile/accounts/connect');

    await tester.tap(find.descendant(of: find.byType(NavigationBar), matching: find.text('Home')));
    await tester.pumpAndSettle();
    expect(_path(tester), '/home');
    expect(p.container.read(setupReturnPathProvider).take(), isNull);

    final router = GoRouter.of(tester.element(find.byType(Scaffold).first));
    router.go('/profile/accounts/connect');
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('connect-p1')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('connect-check')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('connect-confirm')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('connect-done')));
    await tester.pumpAndSettle();

    expect(_path(tester), '/profile/accounts');
  });

  testWidgets('the wizard renders in right-to-left', (tester) async {
    final prefs = _pendingPrefs(timezone: 'Europe/Paris');
    final container = ProviderContainer(
      retry: (retryCount, error) => null,
      overrides: [
        appConfigProvider.overrideWithValue(testConfig),
        preferencesProvider.overrideWithValue(PreferencesRepository(null)),
        sessionStateProvider.overrideWithValue(const SessionState.signedIn()),
        meRepositoryProvider.overrideWithValue(prefs),
        brandProfileRepositoryProvider.overrideWithValue(CountedBrandProfileRepository()),
        accountsRepositoryProvider.overrideWithValue(FakeAccountsRepository([])),
        aiPresetsProvider.overrideWith((ref) async => null),
        aiRepositoryProvider.overrideWithValue(FakeAiRepository()),
        deviceZoneProvider.overrideWith((ref) async => 'UTC'),
      ],
    );
    addTearDown(container.dispose);
    final router = GoRouter(
      initialLocation: '/setup',
      routes: [
        GoRoute(path: '/setup', builder: (_, _) => const SetupWizardScreen()),
        GoRoute(
          path: '/home',
          builder: (_, _) => const Scaffold(body: Text('home')),
        ),
      ],
    );
    addTearDown(router.dispose);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp.router(
          locale: const Locale('en'),
          supportedLocales: AppLocalizations.supportedLocales,
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          theme: buildTheme(Brightness.light),
          routerConfig: router,
          builder: (context, child) =>
              Directionality(textDirection: TextDirection.rtl, child: child ?? const SizedBox()),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(Directionality.of(tester.element(find.byKey(const ValueKey('setup-step-title')))), TextDirection.rtl);
    expect(find.text('Step 2 of 3'), findsOneWidget);
    expect(tester.takeException(), isNull);

    final field = find.byKey(const ValueKey('setup-brand-description'));
    await tester.enterText(field, 'مرحبا بكم');
    await tester.pump();
    expect(tester.widget<TextField>(field).textDirection, TextDirection.rtl);
    expect(tester.takeException(), isNull);
  });
}
