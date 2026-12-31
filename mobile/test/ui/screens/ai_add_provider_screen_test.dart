import 'dart:async';

import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:go_router/go_router.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:postit/api/exports.dart';
import 'package:postit/data/http/api_error.dart';
import 'package:postit/data/repositories/preferences_repository.dart';
import 'package:postit/state/ai.dart';
import 'package:postit/state/providers.dart';
import 'package:postit/state/setup.dart';

import '../../helpers/ai_harness.dart';
import '../../helpers/isolates.dart';

final _presets = [
  aiPreset(key: 'host-a', name: 'Alpha AI', subscriptionNote: true),
  aiPreset(key: 'local-a', name: 'Llama Local', local: true, baseUrl: 'http://localhost:8080/v1'),
  aiPreset(key: 'host-b', name: 'Beta AI'),
  aiPreset(key: 'local-off', name: 'Hidden Local', local: true, available: false),
];

List<Override> _overrides(
  FakeAiRepository repo, {
  List<AiPresetDto>? presets,
  PreferencesRepository? preferences,
  SetupReturnPath? returnPath,
}) => [
  aiPresetsProvider.overrideWith((ref) async => presets ?? _presets),
  aiRepositoryProvider.overrideWithValue(repo),
  setupReturnPathProvider.overrideWith((ref) => returnPath ?? SetupReturnPath()),
  if (preferences != null) preferencesProvider.overrideWithValue(preferences),
];

String _fieldText(WidgetTester tester, Key key) => tester
    .widget<EditableText>(find.descendant(of: find.byKey(key), matching: find.byType(EditableText)))
    .controller
    .text;

Future<void> _choose(WidgetTester tester, String label) async {
  await tester.tap(findIsolatedText(label));
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('hosted presets come first, local only when available, and notes show', (tester) async {
    final repo = FakeAiRepository();
    await pumpRouted(tester, initialLocation: '/profile/ai/new', overrides: _overrides(repo));

    for (final label in ['Alpha AI', 'Beta AI', 'Llama Local']) {
      expect(find.text(label), findsOneWidget);
    }
    expect(find.text('Hidden Local'), findsNothing);
    expect(find.text('Runs on your own machine'), findsOneWidget);
    expect(find.text('Needs a paid plan with this provider; a free account may not work.'), findsOneWidget);
    expect(find.text('Get your key'), findsNWidgets(3));

    final alpha = tester.getTopLeft(findIsolatedText('Choose Alpha AI')).dy;
    final beta = tester.getTopLeft(findIsolatedText('Choose Beta AI')).dy;
    final local = tester.getTopLeft(findIsolatedText('Choose Llama Local')).dy;
    final custom = tester.getTopLeft(findIsolatedText('Choose Custom provider')).dy;
    expect(alpha < beta && beta < local && local < custom, isTrue);
  });

  testWidgets('a local preset needs no key and runs one test after create', (tester) async {
    final repo = FakeAiRepository();
    await pumpRouted(tester, initialLocation: '/profile/ai/new', overrides: _overrides(repo));
    await _choose(tester, 'Choose Llama Local');
    expect(find.text('API key (optional for a local server)'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('ai-add-submit')));
    await tester.pumpAndSettle();

    expect(repo.createPresetCalls.single.preset, 'local-a');
    expect(repo.createPresetCalls.single.apiKey, isNull);
    expect(repo.testCalls, ['new-1']);
    expect(currentPath(tester), '/profile/ai/new-1');
    expect(find.text('The provider answered and lists 3 models.'), findsOneWidget);
  });

  testWidgets('the key is masked, trimmed, cleared at once on success, and never stored', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final repo = FakeAiRepository()..testGate = Completer<void>();
    await pumpRouted(
      tester,
      initialLocation: '/profile/ai/new',
      overrides: _overrides(repo, preferences: PreferencesRepository(prefs)),
    );
    await _choose(tester, 'Choose Alpha AI');
    final keyField = find.descendant(of: find.byKey(const ValueKey('ai-key')), matching: find.byType(TextField));
    expect(tester.widget<TextField>(keyField).obscureText, isTrue);
    expect(tester.widget<TextField>(keyField).textDirection, TextDirection.ltr);
    expect(_fieldText(tester, const ValueKey('ai-key')), isEmpty);

    await tester.enterText(keyField, '  sk-secret-123\n ');
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('ai-add-submit')));
    await tester.pump();
    await tester.pump();

    expect(repo.createPresetCalls.single.apiKey, 'sk-secret-123');
    expect(repo.testCalls, ['new-1']);
    expect(_fieldText(tester, const ValueKey('ai-key')), isEmpty);
    expect(repo.testGate!.isCompleted, isFalse);

    repo.testGate!.complete();
    await tester.pumpAndSettle();
    expect(currentPath(tester), '/profile/ai/new-1');
    expect(find.text('The provider answered and lists 3 models.'), findsOneWidget);
    expect(repo.testCalls, ['new-1']);
    for (final key in prefs.getKeys()) {
      expect('${prefs.get(key)}', isNot(contains('sk-secret-123')));
    }
  });

  testWidgets('someone who opened another tab stays there, and finds the provider on coming back', (tester) async {
    final repo = FakeAiRepository()..testGate = Completer<void>();
    late StatefulNavigationShell shell;
    await pumpRouted(
      tester,
      initialLocation: '/profile/ai/new',
      routes: [
        StatefulShellRoute.indexedStack(
          builder: (_, _, navigationShell) => shell = navigationShell,
          branches: [
            StatefulShellBranch(routes: aiRoutes()),
            StatefulShellBranch(
              routes: [
                GoRoute(
                  path: '/other',
                  builder: (_, _) => const Scaffold(body: Text('other tab')),
                ),
              ],
            ),
          ],
        ),
      ],
      overrides: _overrides(repo),
    );
    await _choose(tester, 'Choose Llama Local');
    await tester.tap(find.byKey(const ValueKey('ai-add-submit')));
    await tester.pump();
    shell.goBranch(1);
    await tester.pumpAndSettle();
    repo.testGate!.complete();
    await tester.pumpAndSettle();
    expect(find.text('other tab'), findsOneWidget);

    shell.goBranch(0);
    await tester.pumpAndSettle();
    expect(find.text('The provider answered and lists 3 models.'), findsOneWidget);
    expect(repo.testCalls, ['new-1']);
  });

  testWidgets('invalid JSON and JSON that is not an object are refused before sending', (tester) async {
    final repo = FakeAiRepository();
    await pumpRouted(tester, initialLocation: '/profile/ai/new', overrides: _overrides(repo));
    await _choose(tester, 'Choose Custom provider');
    for (final bad in ['provider: nope', '[1, 2]', '"text"', 'null']) {
      await tester.enterText(find.byKey(const ValueKey('ai-opencode')), bad);
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('ai-custom-submit')));
      await tester.pumpAndSettle();
      expect(find.text('This is not valid JSON. Check the braces and quotes.'), findsOneWidget, reason: bad);
      expect(repo.createOpencodeCalls, isEmpty, reason: bad);
      expect(repo.testCalls, isEmpty, reason: bad);
    }
  });

  testWidgets('a custom entry is sent parsed, its key holds no key after success, and one test runs', (tester) async {
    final repo = FakeAiRepository()..testGate = Completer<void>();
    await pumpRouted(tester, initialLocation: '/profile/ai/new', overrides: _overrides(repo));
    await _choose(tester, 'Choose Custom provider');
    const entry = '{"provider":{"mine":{"options":{"apiKey":"sk-in-entry"}}}}';
    await tester.enterText(find.byKey(const ValueKey('ai-opencode')), entry);
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('ai-custom-submit')));
    await tester.pump();
    await tester.pump();

    expect(repo.createOpencodeCalls.single, {
      'provider': {
        'mine': {
          'options': {'apiKey': 'sk-in-entry'},
        },
      },
    });
    expect(_fieldText(tester, const ValueKey('ai-opencode')), isEmpty);
    expect(repo.testCalls, ['new-1']);
    repo.testGate!.complete();
    await tester.pumpAndSettle();
    expect(currentPath(tester), '/profile/ai/new-1');
    expect(repo.testCalls, ['new-1']);
  });

  testWidgets('server violations show with their paths and a refused key stays', (tester) async {
    final repo = FakeAiRepository()
      ..createError = validationError(violations: [agentRule('api_key', 'This provider needs a key.')]);
    await pumpRouted(tester, initialLocation: '/profile/ai/new', overrides: _overrides(repo));
    await _choose(tester, 'Choose Alpha AI');
    await tester.enterText(
      find.descendant(of: find.byKey(const ValueKey('ai-key')), matching: find.byType(TextField)),
      'sk-secret-123',
    );
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('ai-add-submit')));
    await tester.pumpAndSettle();

    expect(find.text('The provider was not added:'), findsOneWidget);
    expect(find.text('api_key'), findsOneWidget);
    expect(find.text('This provider needs a key.'), findsOneWidget);
    expect(_fieldText(tester, const ValueKey('ai-key')), 'sk-secret-123');
    expect(repo.createPresetCalls, hasLength(1));
    expect(repo.testCalls, isEmpty);
  });

  testWidgets('server violations on the custom entry show at their paths and keep the entry', (tester) async {
    final repo = FakeAiRepository()
      ..createError = validationError(
        violations: [
          agentRule('provider.mine.options.apiKey', 'Values like {env:KEY} are not supported.'),
          agentRule('provider.mine.options.baseURL', 'The address must start with https://.'),
        ],
      );
    await pumpRouted(tester, initialLocation: '/profile/ai/new', overrides: _overrides(repo));
    await _choose(tester, 'Choose Custom provider');
    const entry = '{"provider":{"mine":{}}}';
    await tester.enterText(find.byKey(const ValueKey('ai-opencode')), entry);
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('ai-custom-submit')));
    await tester.pumpAndSettle();

    expect(find.text('provider.mine.options.apiKey'), findsOneWidget);
    expect(find.text('Values like {env:KEY} are not supported.'), findsOneWidget);
    expect(find.text('provider.mine.options.baseURL'), findsOneWidget);
    expect(find.text('The address must start with https://.'), findsOneWidget);
    expect(_fieldText(tester, const ValueKey('ai-opencode')), entry);
  });

  testWidgets('a preset field problem shows the either-or message', (tester) async {
    final repo = FakeAiRepository()..createError = validationError(field: 'preset');
    await pumpRouted(tester, initialLocation: '/profile/ai/new', overrides: _overrides(repo));
    await _choose(tester, 'Choose Alpha AI');
    await tester.enterText(
      find.descendant(of: find.byKey(const ValueKey('ai-key')), matching: find.byType(TextField)),
      'sk-secret-123',
    );
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('ai-add-submit')));
    await tester.pumpAndSettle();
    expect(find.text('Choose a preset or paste an entry, not both.'), findsOneWidget);
  });

  testWidgets('Choose another provider drops the key and the error', (tester) async {
    final repo = FakeAiRepository()..createError = const ApiError(500, 'internal');
    await pumpRouted(tester, initialLocation: '/profile/ai/new', overrides: _overrides(repo));
    await _choose(tester, 'Choose Alpha AI');
    await tester.enterText(
      find.descendant(of: find.byKey(const ValueKey('ai-key')), matching: find.byType(TextField)),
      'sk-secret-123',
    );
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('ai-add-submit')));
    await tester.pumpAndSettle();
    expect(find.text('Something went wrong on the server.'), findsOneWidget);
    expect(find.byKey(const ValueKey('ai-key')), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('ai-choose-another')));
    await tester.pumpAndSettle();
    expect(findIsolatedText('Choose Beta AI'), findsOneWidget);
    expect(find.byKey(const ValueKey('ai-key')), findsNothing);
    expect(find.text('Something went wrong on the server.'), findsNothing);

    await _choose(tester, 'Choose Alpha AI');
    expect(_fieldText(tester, const ValueKey('ai-key')), isEmpty);
  });

  testWidgets('leaving while create is in flight keeps the disposed form and runs no test', (tester) async {
    final repo = FakeAiRepository()..createGate = Completer<void>();
    await pumpRouted(tester, initialLocation: '/profile/ai/new', overrides: _overrides(repo));
    await _choose(tester, 'Choose Alpha AI');
    await tester.enterText(find.byKey(const ValueKey('ai-key')), 'sk-secret-123');
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('ai-add-submit')));
    await tester.pump();
    expect(repo.createPresetCalls, hasLength(1));

    GoRouter.of(tester.element(find.byType(Scaffold).first)).go('/profile/ai');
    await tester.pumpAndSettle();
    repo.createGate!.complete();
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(repo.testCalls, isEmpty);
  });

  for (final direction in [TextDirection.ltr, TextDirection.rtl]) {
    testWidgets('renders in ${direction.name} and keeps the key left to right', (tester) async {
      final repo = FakeAiRepository();
      await pumpRouted(tester, initialLocation: '/profile/ai/new', overrides: _overrides(repo), direction: direction);
      await _choose(tester, 'Choose Alpha AI');
      final field = tester.widget<TextField>(
        find.descendant(of: find.byKey(const ValueKey('ai-key')), matching: find.byType(TextField)),
      );
      expect(field.textDirection, TextDirection.ltr);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('with the return path set a create returns to setup after its one test', (tester) async {
    final repo = FakeAiRepository();
    final returnPath = SetupReturnPath()..setForSetup();
    await pumpRouted(
      tester,
      initialLocation: '/profile/ai/new',
      routes: [
        ...aiRoutes(),
        GoRoute(
          path: '/setup',
          builder: (_, _) => const Scaffold(body: Text('setup')),
        ),
      ],
      overrides: _overrides(repo, returnPath: returnPath),
    );
    await _choose(tester, 'Choose Llama Local');
    await tester.tap(find.byKey(const ValueKey('ai-add-submit')));
    await tester.pumpAndSettle();

    expect(repo.createPresetCalls, hasLength(1));
    expect(repo.testCalls, ['new-1']);
    expect(currentPath(tester), '/setup');
  });
}
