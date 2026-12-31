import 'dart:async';

import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:go_router/go_router.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:postit/api/exports.dart';
import 'package:postit/data/http/api_error.dart';
import 'package:postit/data/http/etag.dart';
import 'package:postit/state/ai.dart';
import 'package:postit/state/workspace.dart';

import '../../helpers/ai_harness.dart';

List<Override> _overrides(FakeAiRepository repo, {List<AiPresetDto>? presets}) => [
  aiPresetsProvider.overrideWith((ref) async => presets ?? [aiPreset()]),
  aiRepositoryProvider.overrideWithValue(repo),
  workspaceAccessProvider.overrideWithValue(const Access.own()),
];

String _fieldText(WidgetTester tester, Key key) => tester
    .widget<EditableText>(find.descendant(of: find.byKey(key), matching: find.byType(EditableText)))
    .controller
    .text;

Finder _textField(Key key) {
  final byKey = find.byKey(key);
  final nested = find.descendant(of: byKey, matching: find.byType(TextField));
  return nested.evaluate().isNotEmpty ? nested : byKey;
}

Future<void> _enterAndTap(WidgetTester tester, Key field, String text, Key button) async {
  await tester.enterText(_textField(field), text);
  await tester.pump();
  await tester.ensureVisible(find.byKey(button));
  await tester.pumpAndSettle();
  await tester.tap(find.byKey(button));
  await tester.pumpAndSettle();
}

Future<void> _pickDefault(WidgetTester tester, String optionText) async {
  await tester.ensureVisible(find.byKey(const ValueKey('ai-default-model-dropdown')));
  await tester.pumpAndSettle();
  await tester.tap(find.byKey(const ValueKey('ai-default-model-dropdown')));
  await tester.pumpAndSettle();
  await tester.tap(find.text(optionText).last);
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('shows the facts without a key and the first test without rerunning it', (tester) async {
    final repo = FakeAiRepository(
      providers: [
        aiOwnerProvider(name: 'My AI', baseUrl: 'https://api.alpha.test/v1', headerNames: ['X-Org']),
      ],
    );
    await pumpRouted(
      tester,
      initialLocation: '/profile/ai/p1',
      routes: aiRoutes(initialTest: aiTestResult(modelsFound: 3)),
      overrides: _overrides(repo),
    );

    expect(find.text('My AI'), findsWidgets);
    expect(find.text('Alpha AI'), findsOneWidget);
    expect(find.text('openai-compatible'), findsOneWidget);
    expect(find.text('https://api.alpha.test/v1'), findsWidgets);
    expect(find.text('Stored, never shown'), findsOneWidget);
    expect(find.text('X-Org'), findsOneWidget);
    expect(find.text('The provider answered and lists 3 models.'), findsOneWidget);
    expect(repo.testCalls, isEmpty);
    expect(repo.modelsCalls, isEmpty);
    expect(repo.getCalls, ['p1']);
  });

  testWidgets('manual test reports success, failure with provider words, and a failed request', (tester) async {
    final repo = FakeAiRepository(providers: [aiOwnerProvider()])..testResult = aiTestResult();
    await pumpRouted(tester, initialLocation: '/profile/ai/p1', overrides: _overrides(repo));
    await tester.tap(find.byKey(const ValueKey('ai-test')));
    await tester.pumpAndSettle();
    expect(repo.testCalls, ['p1']);
    expect(find.text('The provider answered.'), findsOneWidget);

    repo.testResult = aiTestResult(
      ok: false,
      reason: 'bad_request',
      providerMessage: 'Your credit balance is too low.',
    );
    await tester.tap(find.byKey(const ValueKey('ai-test')));
    await tester.pumpAndSettle();
    expect(
      find.text('The provider could not accept this request. Try another model, or shorten the prompt.'),
      findsOneWidget,
    );
    expect(find.text('The provider said:'), findsOneWidget);
    expect(find.textContaining('Your credit balance is too low.'), findsOneWidget);

    repo.testError = const ApiError(429, 'rate_limited');
    await tester.tap(find.byKey(const ValueKey('ai-test')));
    await tester.pumpAndSettle();
    expect(find.text('Too many requests. Wait a moment and try again.'), findsOneWidget);
    expect(repo.testCalls, hasLength(3));
  });

  testWidgets('Make default sends only make_default', (tester) async {
    final repo = FakeAiRepository(providers: [aiOwnerProvider(isDefault: false)]);
    await pumpRouted(tester, initialLocation: '/profile/ai/p1', overrides: _overrides(repo));
    expect(find.byKey(const ValueKey('ai-make-default')), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('ai-make-default')));
    await tester.pumpAndSettle();
    final call = repo.updateCalls.single;
    expect(call.name, isNull);
    expect(call.apiKey, isNull);
    expect(call.baseUrl, isNull);
    expect(call.makeDefault, isTrue);
    expect(call.body(), {'make_default': true});
    expect(find.byKey(const ValueKey('ai-make-default')), findsNothing);
    expect(find.text('Default'), findsOneWidget);
  });

  testWidgets('Replace key sends only api_key, trims it, clears the field, and shows the notice', (tester) async {
    const key = 'sk-new-key-999';
    final repo = FakeAiRepository(providers: [aiOwnerProvider()]);
    await pumpRouted(tester, initialLocation: '/profile/ai/p1', overrides: _overrides(repo));
    final field = _textField(const ValueKey('ai-replace-key'));
    expect(tester.widget<TextField>(field).obscureText, isTrue);
    expect(tester.widget<TextField>(field).textDirection, TextDirection.ltr);

    await _enterAndTap(tester, const ValueKey('ai-replace-key'), ' $key\n ', const ValueKey('ai-save-key'));
    final call = repo.updateCalls.single;
    expect(call.apiKey, key);
    expect(call.name, isNull);
    expect(call.baseUrl, isNull);
    expect(call.makeDefault, isNull);
    expect(call.body(), {'api_key': key});
    expect(_fieldText(tester, const ValueKey('ai-replace-key')), isEmpty);
    expect(find.textContaining(key), findsNothing);
    expect(find.text('The key was replaced.'), findsOneWidget);

    await tester.enterText(field, 'x');
    await tester.pump();
    expect(find.text('The key was replaced.'), findsNothing);
  });

  testWidgets('clearing the default model sends an explicit null', (tester) async {
    final repo = FakeAiRepository(
      providers: [
        aiOwnerProvider(
          models: [
            aiModel(),
            aiModel(id: 'embed-1', kind: 'other'),
          ],
          defaultModel: 'writer-1',
        ),
      ],
    );
    await pumpRouted(tester, initialLocation: '/profile/ai/p1', overrides: _overrides(repo));
    await _pickDefault(tester, 'No default model');
    final call = repo.updateCalls.single;
    expect(call.defaultModel, isA<PatchFieldClear<String>>());
    expect(call.body(), {'default_model': null});
    expect(call.name, isNull);
    expect(call.apiKey, isNull);
    expect(call.baseUrl, isNull);
    expect(call.makeDefault, isNull);
  });

  testWidgets('a typed model ID saves through Another model and is shown even when unlisted', (tester) async {
    final repo = FakeAiRepository(providers: [aiOwnerProvider(defaultModel: 'writer-1')]);
    await pumpRouted(tester, initialLocation: '/profile/ai/p1', overrides: _overrides(repo));
    await _pickDefault(tester, 'Another model…');
    expect(tester.widget<OutlinedButton>(find.byKey(const ValueKey('ai-model-save'))).onPressed, isNull);
    await tester.enterText(_textField(const ValueKey('ai-model-id')), ' llama3.2 ');
    await tester.pump();
    expect(tester.widget<OutlinedButton>(find.byKey(const ValueKey('ai-model-save'))).onPressed, isNotNull);
    await tester.tap(find.byKey(const ValueKey('ai-model-save')));
    await tester.pumpAndSettle();

    final call = repo.updateCalls.single;
    expect(call.defaultModel, isA<PatchFieldSet<String>>());
    expect(call.body(), {'default_model': 'llama3.2'});
    expect(find.text('llama3.2'), findsOneWidget);
    expect(find.byKey(const ValueKey('ai-default-model-dropdown')), findsOneWidget);
  });

  testWidgets('with no known models the default model is typed and no live list is offered', (tester) async {
    final repo = FakeAiRepository(
      providers: [aiOwnerProvider(models: const [], defaultModel: null, listsModels: false)],
    );
    await pumpRouted(tester, initialLocation: '/profile/ai/p1', overrides: _overrides(repo));
    expect(find.byKey(const ValueKey('ai-default-model-dropdown')), findsNothing);
    expect(find.byKey(const ValueKey('ai-show-models')), findsNothing);
    await tester.enterText(_textField(const ValueKey('ai-model-id')), 'qwen3');
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('ai-model-save')));
    await tester.pumpAndSettle();
    expect(repo.updateCalls.single.body(), {'default_model': 'qwen3'});
  });

  testWidgets('saving the address sends only base_url, drops the old result, and tests once', (tester) async {
    final repo = FakeAiRepository(providers: [aiOwnerProvider(baseUrl: 'https://old.test/v1')])
      ..testResult = aiTestResult(modelsFound: 1);
    await pumpRouted(tester, initialLocation: '/profile/ai/p1', overrides: _overrides(repo));
    await tester.tap(find.byKey(const ValueKey('ai-test')));
    await tester.pumpAndSettle();
    expect(find.text('The provider answered and lists 1 model.'), findsOneWidget);

    repo.testResult = aiTestResult(modelsFound: 2);
    await _enterAndTap(
      tester,
      const ValueKey('ai-address'),
      ' https://new.test/v1 ',
      const ValueKey('ai-save-address'),
    );

    final call = repo.updateCalls.single;
    expect(call.baseUrl, 'https://new.test/v1');
    expect(call.name, isNull);
    expect(call.apiKey, isNull);
    expect(call.makeDefault, isNull);
    expect(call.body(), {'base_url': 'https://new.test/v1'});
    expect(repo.testCalls, hasLength(2));
    expect(find.text('The provider answered and lists 1 model.'), findsNothing);
    expect(find.text('The provider answered and lists 2 models.'), findsOneWidget);
    expect(_fieldText(tester, const ValueKey('ai-address')), 'https://new.test/v1');
  });

  testWidgets('a refused address shows its violation and runs no test', (tester) async {
    final repo = FakeAiRepository(providers: [aiOwnerProvider(baseUrl: 'https://old.test/v1')])
      ..updateError = validationError(
        violations: [
          agentRule(
            'base_url',
            'Local and private addresses need ai.allow_private_endpoints turned on by the administrator.',
          ),
        ],
      );
    await pumpRouted(tester, initialLocation: '/profile/ai/p1', overrides: _overrides(repo));
    await _enterAndTap(tester, const ValueKey('ai-address'), 'http://10.0.0.5/v1', const ValueKey('ai-save-address'));
    expect(find.text('The change was not saved:'), findsOneWidget);
    expect(find.text('base_url'), findsOneWidget);
    expect(
      find.text('Local and private addresses need ai.allow_private_endpoints turned on by the administrator.'),
      findsOneWidget,
    );
    expect(repo.testCalls, isEmpty);
    expect(repo.updateCalls, hasLength(1));
    expect(_fieldText(tester, const ValueKey('ai-address')), 'http://10.0.0.5/v1');
  });

  testWidgets('a local loopback address gets the Docker hint and Use this address saves it', (tester) async {
    final presets = [aiPreset(key: 'local-a', name: 'Llama Local', local: true, baseUrl: 'http://localhost:11434/v1')];
    final repo = FakeAiRepository(
      providers: [aiOwnerProvider(preset: 'local-a', baseUrl: 'http://localhost:11434/v1')],
    );
    await pumpRouted(
      tester,
      initialLocation: '/profile/ai/p1',
      overrides: _overrides(repo, presets: presets),
    );
    expect(find.textContaining('http://host.docker.internal:11434/v1'), findsOneWidget);
    await tester.ensureVisible(find.byKey(const ValueKey('ai-use-address')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('ai-use-address')));
    await tester.pumpAndSettle();

    expect(repo.updateCalls.single.body(), {'base_url': 'http://host.docker.internal:11434/v1'});
    expect(repo.testCalls, ['p1']);
    expect(_fieldText(tester, const ValueKey('ai-address')), 'http://host.docker.internal:11434/v1');
    expect(find.byKey(const ValueKey('ai-use-address')), findsNothing);
  });

  testWidgets('hosted presets get no Docker hint; IPv6 loopback does for local presets', (tester) async {
    final hosted = FakeAiRepository(providers: [aiOwnerProvider(baseUrl: 'http://localhost:11434/v1')]);
    await pumpRouted(tester, initialLocation: '/profile/ai/p1', overrides: _overrides(hosted));
    expect(find.byKey(const ValueKey('ai-use-address')), findsNothing);

    final presets = [aiPreset(key: 'local-a', name: 'Llama Local', local: true)];
    final v6 = FakeAiRepository(
      providers: [aiOwnerProvider(preset: 'local-a', baseUrl: 'http://[::1]:11434/v1')],
    );
    await pumpRouted(
      tester,
      initialLocation: '/profile/ai/p1',
      overrides: _overrides(v6, presets: presets),
    );
    expect(find.byKey(const ValueKey('ai-use-address')), findsOneWidget);
    expect(find.textContaining('http://host.docker.internal:11434/v1'), findsOneWidget);
  });

  testWidgets('Show all models loads live models on demand, shows remoteError, and keeps them on default', (
    tester,
  ) async {
    final repo = FakeAiRepository(providers: [aiOwnerProvider(defaultModel: 'writer-1')])
      ..modelsResult = aiModelList(
        models: [
          aiModel(),
          aiModel(id: 'live-embed', kind: 'other', source: 'remote'),
          aiModel(id: 'live-img', source: 'remote', images: false),
        ],
        remoteError: 'rate_limited',
        remoteMessage: 'Slow down',
      );
    await pumpRouted(tester, initialLocation: '/profile/ai/p1', overrides: _overrides(repo));
    expect(repo.modelsCalls, isEmpty);
    expect(find.text('live-embed'), findsNothing);

    await tester.ensureVisible(find.byKey(const ValueKey('ai-show-models')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('ai-show-models')));
    await tester.pumpAndSettle();
    expect(repo.modelsCalls, ['p1']);
    expect(find.text('live-embed'), findsOneWidget);
    expect(find.text('Probably not for writing posts'), findsOneWidget);
    expect(find.textContaining('The provider is limiting requests. Wait a little and try again.'), findsOneWidget);
    expect(find.textContaining('Showing the models from the settings only.'), findsOneWidget);
    expect(find.textContaining('Slow down'), findsOneWidget);

    await tester.ensureVisible(find.byKey(const ValueKey('ai-default-model-dropdown')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('ai-default-model-dropdown')));
    await tester.pumpAndSettle();
    await tester.tap(find.textContaining('live-embed (').last);
    await tester.pumpAndSettle();

    expect(repo.updateCalls.single.body(), {'default_model': 'live-embed'});
    expect(find.text('This model may not write text; generation may fail.'), findsOneWidget);
    expect(find.text('live-embed'), findsOneWidget);
    expect(repo.modelsCalls, ['p1']);
    expect(find.byKey(const ValueKey('ai-show-models')), findsNothing);
  });

  testWidgets('replacing the key drops loaded live models without another /models request', (tester) async {
    final repo = FakeAiRepository(providers: [aiOwnerProvider()])
      ..modelsResult = aiModelList(
        models: [aiModel(id: 'live-1', source: 'remote')],
      );
    await pumpRouted(tester, initialLocation: '/profile/ai/p1', overrides: _overrides(repo));
    await tester.ensureVisible(find.byKey(const ValueKey('ai-show-models')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('ai-show-models')));
    await tester.pumpAndSettle();
    expect(find.text('live-1'), findsOneWidget);
    expect(repo.modelsCalls, ['p1']);

    await _enterAndTap(tester, const ValueKey('ai-replace-key'), 'sk-new', const ValueKey('ai-save-key'));
    expect(find.text('live-1'), findsNothing);
    expect(find.byKey(const ValueKey('ai-show-models')), findsOneWidget);
    expect(repo.modelsCalls, ['p1']);
  });

  testWidgets('changing the address drops loaded live models without another /models request', (tester) async {
    final repo = FakeAiRepository(providers: [aiOwnerProvider(baseUrl: 'https://old.test/v1')])
      ..modelsResult = aiModelList(
        models: [aiModel(id: 'live-1', source: 'remote')],
      );
    await pumpRouted(tester, initialLocation: '/profile/ai/p1', overrides: _overrides(repo));
    await tester.ensureVisible(find.byKey(const ValueKey('ai-show-models')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('ai-show-models')));
    await tester.pumpAndSettle();
    expect(find.text('live-1'), findsOneWidget);
    expect(repo.modelsCalls, ['p1']);

    await _enterAndTap(tester, const ValueKey('ai-address'), 'https://new.test/v1', const ValueKey('ai-save-address'));
    expect(find.text('live-1'), findsNothing);
    expect(find.byKey(const ValueKey('ai-show-models')), findsOneWidget);
    expect(repo.modelsCalls, ['p1']);
    expect(repo.testCalls, ['p1']);
  });

  testWidgets('Show all models is hidden when the provider lists none', (tester) async {
    final repo = FakeAiRepository(providers: [aiOwnerProvider(listsModels: false)]);
    await pumpRouted(tester, initialLocation: '/profile/ai/p1', overrides: _overrides(repo));
    expect(find.byKey(const ValueKey('ai-show-models')), findsNothing);
    expect(find.text('writer-1'), findsWidgets);
    expect(repo.modelsCalls, isEmpty);
  });

  testWidgets('Delete confirms, deletes, goes back to the list, and sends no further provider GET', (tester) async {
    final repo = FakeAiRepository(
      providers: [aiOwnerProvider(id: 'p1', name: 'Doomed')],
    );
    await pumpRouted(tester, initialLocation: '/profile/ai/p1', overrides: _overrides(repo));
    expect(repo.getCalls, ['p1']);

    await tester.ensureVisible(find.byKey(const ValueKey('ai-delete')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('ai-delete')));
    await tester.pumpAndSettle();
    expect(find.text('Delete this provider?'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('dialog-cancel')));
    await tester.pumpAndSettle();
    expect(repo.deleteCalls, isEmpty);

    await tester.tap(find.byKey(const ValueKey('ai-delete')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('dialog-confirm')));
    await tester.pumpAndSettle();

    expect(repo.deleteCalls, ['p1']);
    expect(currentPath(tester), '/profile/ai');
    expect(repo.getCalls.where((id) => id == 'p1'), hasLength(1));
    expect(find.text('Doomed'), findsNothing);
  });

  testWidgets('a missing or delegate-shaped provider shows not found with a way back', (tester) async {
    final missing = FakeAiRepository()..getError = const ApiError(404, 'not_found');
    await pumpRouted(tester, initialLocation: '/profile/ai/p1', overrides: _overrides(missing));
    expect(find.text('This provider does not exist.'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('ai-not-found-back')));
    await tester.pumpAndSettle();
    expect(currentPath(tester), '/profile/ai');

    final delegate = FakeAiRepository(providers: [aiDelegateProvider(id: 'p1')]);
    await pumpRouted(tester, initialLocation: '/profile/ai/p1', overrides: _overrides(delegate));
    expect(find.text('This provider does not exist.'), findsOneWidget);
    expect(find.byKey(const ValueKey('ai-not-found-back')), findsOneWidget);
  });

  testWidgets('a stale refresh snapshot does not overwrite a saved address', (tester) async {
    final original = aiOwnerProvider(baseUrl: 'https://old.test/v1');
    final repo = FakeAiRepository(providers: [original])..getProviderOverride = original;
    await pumpRouted(tester, initialLocation: '/profile/ai/p1', overrides: _overrides(repo));
    await _enterAndTap(tester, const ValueKey('ai-address'), 'https://new.test/v1', const ValueKey('ai-save-address'));
    expect(_fieldText(tester, const ValueKey('ai-address')), 'https://new.test/v1');
    expect(repo.updateCalls.single.body(), {'base_url': 'https://new.test/v1'});
    expect(find.text('https://new.test/v1'), findsWidgets);
  });

  testWidgets('saving the address supersedes an in-flight manual test and tests the new one once', (tester) async {
    final manualGate = Completer<void>();
    final repo = FakeAiRepository(providers: [aiOwnerProvider(baseUrl: 'https://old.test/v1')])
      ..testResult = aiTestResult(modelsFound: 1)
      ..testGate = manualGate;
    await pumpRouted(tester, initialLocation: '/profile/ai/p1', overrides: _overrides(repo));
    await tester.ensureVisible(find.byKey(const ValueKey('ai-test')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('ai-test')));
    await tester.pump();
    expect(repo.testCalls, ['p1']);

    repo
      ..testResult = aiTestResult(modelsFound: 2)
      ..testGate = null;
    await _enterAndTap(tester, const ValueKey('ai-address'), 'https://new.test/v1', const ValueKey('ai-save-address'));
    expect(repo.testCalls, hasLength(2));
    expect(find.text('The provider answered and lists 2 models.'), findsOneWidget);

    manualGate.complete();
    await tester.pumpAndSettle();
    expect(find.text('The provider answered and lists 2 models.'), findsOneWidget);
    expect(find.text('The provider answered and lists 1 model.'), findsNothing);
  });

  testWidgets('a change that finishes after leaving still refreshes the list', (tester) async {
    final repo = FakeAiRepository(
      providers: [
        aiOwnerProvider(name: 'Old name'),
        aiOwnerProvider(id: 'p2', name: 'Other', isDefault: false),
      ],
    )..updateGate = Completer<void>();
    await pumpRouted(tester, initialLocation: '/profile/ai/p1', overrides: _overrides(repo));
    await _enterAndTap(tester, const ValueKey('ai-name'), 'New name', const ValueKey('ai-rename'));
    GoRouter.of(tester.element(find.byType(Scaffold).first)).go('/profile/ai');
    await tester.pumpAndSettle();
    expect(find.text('Old name'), findsOneWidget);
    repo.updateGate!.complete();
    await tester.pumpAndSettle();
    expect(find.text('New name'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('closing the page right after an address is saved neither throws nor tests', (tester) async {
    final repo = FakeAiRepository(providers: [aiOwnerProvider(baseUrl: 'https://old.test/v1')])
      ..updateGate = Completer<void>();
    await pumpRouted(tester, initialLocation: '/profile/ai/p1', overrides: _overrides(repo));
    await _enterAndTap(tester, const ValueKey('ai-address'), 'https://new.test/v1', const ValueKey('ai-save-address'));
    repo.updateGate!.complete();
    // The save's answer is handled, but no frame has run yet when the page goes away.
    await tester.idle();
    await tester.pumpWidget(const SizedBox());
    await tester.pump();
    expect(tester.takeException(), isNull);
    expect(repo.testCalls, isEmpty);
  });

  testWidgets('leaving while a key replacement runs does not touch a disposed controller', (tester) async {
    final repo = FakeAiRepository(providers: [aiOwnerProvider()])..updateGate = Completer<void>();
    await pumpRouted(tester, initialLocation: '/profile/ai/p1', overrides: _overrides(repo));
    await _enterAndTap(tester, const ValueKey('ai-replace-key'), 'sk-new', const ValueKey('ai-save-key'));
    expect(repo.updateCalls, hasLength(1));
    // _enterAndTap waited for the pending future via pumpAndSettle? No: pumpAndSettle does not wait on futures.
    // The screen is still mounted and waiting on updateGate.
    GoRouter.of(tester.element(find.byType(Scaffold).first)).go('/profile/ai');
    await tester.pumpAndSettle();
    repo.updateGate!.complete();
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });

  for (final direction in [TextDirection.ltr, TextDirection.rtl]) {
    testWidgets('renders in ${direction.name} with the user-written name kept as typed', (tester) async {
      final repo = FakeAiRepository(providers: [aiOwnerProvider(name: 'مزود')]);
      await pumpRouted(tester, initialLocation: '/profile/ai/p1', overrides: _overrides(repo), direction: direction);
      expect(find.text('مزود'), findsWidgets);
      expect(tester.takeException(), isNull);
    });
  }
}
