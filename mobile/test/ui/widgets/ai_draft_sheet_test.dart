import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:go_router/go_router.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:postit/api/exports.dart';
import 'package:postit/data/http/api_error.dart';
import 'package:postit/state/accounts.dart';
import 'package:postit/state/ai.dart';
import 'package:postit/state/composer.dart';
import 'package:postit/state/composer_state.dart';
import 'package:postit/state/media.dart';
import 'package:postit/state/workspace.dart';
import 'package:postit/ui/ai/ai_generate_helpers.dart';
import 'package:postit/ui/widgets/ai_draft_sheet.dart';

import '../../helpers/ai_harness.dart';
import '../../helpers/fake_accounts.dart';
import '../../helpers/fake_media.dart';
import '../../helpers/fake_workspaces.dart';
import '../../helpers/isolates.dart';

class _Harness {
  _Harness({AiDraftChoices? choices}) : choices = choices ?? AiDraftChoices();
  final Object token = Object();
  final AiDraftChoices choices;
  final applied = <GenerationDto>[];
  int generateStarts = 0;
}

class _Host extends ConsumerWidget {
  const _Host(this.harness);
  final _Harness harness;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    ref.watch(composerSessionProvider(harness.token));
    return Scaffold(
      body: Center(
        child: FilledButton(
          key: const ValueKey('open-ai-sheet'),
          onPressed: () => showAiDraftSheet(
            context,
            composerToken: harness.token,
            choices: harness.choices,
            onGenerateStart: () => harness.generateStarts++,
            onApplied: harness.applied.add,
          ),
          child: const Text('Open AI sheet'),
        ),
      ),
    );
  }
}

Future<({ProviderContainer container, _Harness harness, FakeAiRepository repo})> _pump(
  WidgetTester tester, {
  FakeAiRepository? repo,
  List<AiPresetDto>? presets,
  List<AccountDto>? accounts,
  List<MediaDto>? media,
  Access access = const Access.own(),
  TextDirection direction = TextDirection.ltr,
  List<Override> extra = const [],
}) async {
  final r = repo ?? FakeAiRepository(providers: [aiOwnerProvider()]);
  final h = _Harness();
  final container = await pumpRouted(
    tester,
    initialLocation: '/',
    routes: [
      GoRoute(path: '/', builder: (_, _) => _Host(h)),
      GoRoute(
        path: '/profile/ai/new',
        builder: (_, _) => const Scaffold(body: Text('add provider')),
      ),
    ],
    direction: direction,
    size: const Size(400, 2400),
    overrides: [
      aiPresetsProvider.overrideWith((ref) async => presets ?? [aiPreset()]),
      aiRepositoryProvider.overrideWithValue(r),
      accountsRepositoryProvider.overrideWithValue(
        FakeAccountsRepository(accounts ?? [fakeAccount('a1', name: 'Shop'), fakeAccount('a2', name: 'Cafe')]),
      ),
      mediaRepositoryProvider.overrideWithValue(FakeMediaRepository(items: media ?? const [])),
      workspacesProvider.overrideWith((ref) async => [ownWorkspace()]),
      workspaceAccessProvider.overrideWithValue(access),
      ...extra,
    ],
  );
  return (container: container, harness: h, repo: r);
}

Future<void> _open(WidgetTester tester) async {
  await tester.tap(find.byKey(const ValueKey('open-ai-sheet')));
  await tester.pumpAndSettle();
}

Future<void> _prompt(WidgetTester tester, String text) async {
  await tester.enterText(find.byKey(const ValueKey('ai-sheet-prompt')), text);
  await tester.pump();
}

void main() {
  testWidgets('fills the targets and marks disclosure', (tester) async {
    final repo = FakeAiRepository(providers: [aiOwnerProvider()])
      ..generationResult = aiGenerationResult(text: 'AI first');
    final (:container, :harness, repo: _) = await _pump(tester, repo: repo);
    container.read(composerSessionProvider(harness.token).notifier).dispatch(const SetTargets(['a1', 'a2']));
    await tester.pump();
    await _open(tester);
    await _prompt(tester, 'Spring sale');
    await tester.tap(find.byKey(const ValueKey('ai-generate')));
    await tester.pumpAndSettle();

    final request = repo.generateCalls.single;
    expect(request.mode, AiModeDto.post);
    expect(request.prompt, 'Spring sale');
    expect(request.targets, ['a1', 'a2']);
    expect(request.providerId, 'p1');
    expect(request.model, 'writer-1');
    expect(request.language, isNull);
    expect(harness.applied, hasLength(1));
    expect(harness.generateStarts, 1);
    final state = container.read(composerSessionProvider(harness.token)).state;
    expect(state.base.text, 'AI first');
    expect(state.base.discloseAiGenerated, isTrue);
  });

  testWidgets('unsent targets keep their text and the confirmation names them', (tester) async {
    final repo = FakeAiRepository(providers: [aiOwnerProvider()])
      ..generationResult = aiGenerationResult(text: 'AI first');
    final (:container, :harness, repo: _) = await _pump(tester, repo: repo);
    final controller = container.read(composerSessionProvider(harness.token).notifier);
    controller.dispatch(const SetTargets(['a1', 'a2']));
    controller.dispatch(const SetBase({'text': 'My own words'}));
    await tester.pump();
    await _open(tester);
    await tester.tap(find.byKey(const ValueKey('ai-target-a2')));
    await tester.pump();
    await _prompt(tester, 'Spring sale');
    await tester.tap(find.byKey(const ValueKey('ai-generate')));
    await tester.pumpAndSettle();

    expect(find.text('Replace the text for 1 account?'), findsOneWidget);
    expect(
      find.byWidgetPredicate((w) => w is Text && stripIsolates(w.data ?? '').contains('Kept as they are: Cafe.')),
      findsOneWidget,
    );
    await tester.tap(find.byKey(const ValueKey('dialog-confirm')));
    await tester.pumpAndSettle();

    expect(repo.generateCalls.single.targets, ['a1']);
    final state = container.read(composerSessionProvider(harness.token)).state;
    expect(state.base.text, 'AI first');
    expect(state.overrides['a2']!.patch['text'], 'My own words');
    expect(harness.applied, hasLength(1));
  });

  testWidgets('asks before replacing typed text, and Cancel leaves the draft untouched', (tester) async {
    final repo = FakeAiRepository(providers: [aiOwnerProvider()])
      ..generationResult = aiGenerationResult(text: 'AI first');
    final (:container, :harness, repo: _) = await _pump(tester, repo: repo);
    final controller = container.read(composerSessionProvider(harness.token).notifier);
    controller.dispatch(const SetTargets(['a1']));
    controller.dispatch(const SetBase({'text': 'My own words'}));
    await tester.pump();
    await _open(tester);
    await _prompt(tester, 'Spring sale');
    await tester.tap(find.byKey(const ValueKey('ai-generate')));
    await tester.pumpAndSettle();

    expect(find.text('Replace the text for 1 account?'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('dialog-cancel')));
    await tester.pumpAndSettle();
    final state = container.read(composerSessionProvider(harness.token)).state;
    expect(state.base.text, 'My own words');
    expect(state.beforeDraft, isNull);
    expect(harness.applied, isEmpty);
  });

  testWidgets('asks before replacing an existing email document', (tester) async {
    final repo = FakeAiRepository(providers: [aiOwnerProvider()])
      ..generationResult = aiGenerationResult(text: 'AI first');
    final (:container, :harness, repo: _) = await _pump(tester, repo: repo);
    final controller = container.read(composerSessionProvider(harness.token).notifier);
    controller.dispatch(const SetTargets(['a1']));
    controller.dispatch(
      const SetOverride(
        'a1',
        TargetOverride(
          patch: {
            'email': {
              'subject': 'Hello',
              'preheader': '',
              'blocks': [
                {'type': 'paragraph', 'text': 'Body'},
              ],
            },
          },
          options: {},
        ),
      ),
    );
    await tester.pump();
    await _open(tester);
    await _prompt(tester, 'Spring sale');
    await tester.tap(find.byKey(const ValueKey('ai-generate')));
    await tester.pumpAndSettle();
    expect(find.text('Replace the text for 1 account?'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('dialog-cancel')));
    await tester.pumpAndSettle();
    expect(harness.applied, isEmpty);
    expect(container.read(composerSessionProvider(harness.token)).state.overrides['a1']!.patch['email'], isNotNull);
  });

  testWidgets('language is omitted by default and sent when chosen', (tester) async {
    final repo = FakeAiRepository(providers: [aiOwnerProvider()])
      ..generationResult = aiGenerationResult(text: 'AI first');
    final (:container, :harness, repo: _) = await _pump(tester, repo: repo);
    container.read(composerSessionProvider(harness.token).notifier).dispatch(const SetTargets(['a1']));
    await tester.pump();
    await _open(tester);
    await _prompt(tester, 'One');
    await tester.tap(find.byKey(const ValueKey('ai-generate')));
    await tester.pumpAndSettle();
    expect(repo.generateCalls.single.language, isNull);

    await _open(tester);
    await tester.ensureVisible(find.byKey(const ValueKey('ai-sheet-language')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('ai-sheet-language')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Français').last);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('ai-generate')));
    await tester.pumpAndSettle();
    if (find.byKey(const ValueKey('dialog-confirm')).evaluate().isNotEmpty) {
      await tester.tap(find.byKey(const ValueKey('dialog-confirm')));
      await tester.pumpAndSettle();
    }
    expect(repo.generateCalls.last.language, 'fr');
  });

  testWidgets('422 violations and repair notes reach the applied result', (tester) async {
    final repo = FakeAiRepository(providers: [aiOwnerProvider()])
      ..generationResult = aiGenerationResult(
        text: 'AI first',
        violations: {
          'a1': [
            {
              'code': 'text_too_long',
              'path': 'text',
              'params': {'actual': 301, 'max': 280},
              'fix': {'type': 'shorten_text', 'max': 280},
            },
          ],
        },
        notes: [
          {'key': 'ai.repaired_text', 'en': 'One text was shortened to fit.'},
        ],
        inputTokens: 120,
        outputTokens: 80,
      );
    final (:container, :harness, repo: _) = await _pump(tester, repo: repo);
    container.read(composerSessionProvider(harness.token).notifier).dispatch(const SetTargets(['a1']));
    await tester.pump();
    await _open(tester);
    await _prompt(tester, 'Long one');
    await tester.tap(find.byKey(const ValueKey('ai-generate')));
    await tester.pumpAndSettle();
    expect(harness.applied.single.violations['a1']!.single.fix, isA<ShortenTextFix>());
    expect(harness.applied.single.notes.single.en, 'One text was shortened to fit.');
    expect(harness.applied.single.usage?.inputTokens, 120);
  });

  testWidgets('a refused 422 request shows its violations in the sheet', (tester) async {
    final repo = FakeAiRepository(providers: [aiOwnerProvider()])
      ..generateError = ApiError.from(422, {
        'code': 'validation_failed',
        'violations': [agentRule('prompt', 'The prompt is not allowed.')],
      });
    final (:container, :harness, repo: _) = await _pump(tester, repo: repo);
    container.read(composerSessionProvider(harness.token).notifier).dispatch(const SetTargets(['a1']));
    await tester.pump();
    await _open(tester);
    await _prompt(tester, 'Bad');
    await tester.tap(find.byKey(const ValueKey('ai-generate')));
    await tester.pumpAndSettle();
    expect(find.text('The prompt is not allowed.'), findsOneWidget);
    expect(harness.applied, isEmpty);
  });

  testWidgets('a failed request leaves the draft unchanged', (tester) async {
    final repo = FakeAiRepository(providers: [aiOwnerProvider()])..generateError = _providerFailed('key_rejected');
    final (:container, :harness, repo: _) = await _pump(tester, repo: repo);
    final controller = container.read(composerSessionProvider(harness.token).notifier);
    controller.dispatch(const SetTargets(['a1']));
    controller.dispatch(const SetBase({'text': 'My own words'}));
    await tester.pump();
    await _open(tester);
    await _prompt(tester, 'Spring sale');
    await tester.tap(find.byKey(const ValueKey('ai-generate')));
    await tester.pumpAndSettle();

    expect(find.text('The provider refused the key. Check that it is copied whole and still active.'), findsOneWidget);
    final state = container.read(composerSessionProvider(harness.token)).state;
    expect(state.base.text, 'My own words');
    expect(state.beforeDraft, isNull);
    expect(harness.applied, isEmpty);
  });

  testWidgets('provider failures, rate limits, and timeouts show the error banner', (tester) async {
    final repo = FakeAiRepository(providers: [aiOwnerProvider()]);
    final (:container, :harness, repo: _) = await _pump(tester, repo: repo);
    container.read(composerSessionProvider(harness.token).notifier).dispatch(const SetTargets(['a1']));
    await tester.pump();
    await _open(tester);
    await _prompt(tester, 'Spring sale');

    repo.generateError = const ApiError(429, 'rate_limited');
    await tester.tap(find.byKey(const ValueKey('ai-generate')));
    await tester.pumpAndSettle();
    expect(find.text('Too many requests. Wait a moment and try again.'), findsOneWidget);

    repo.generateError = _providerFailed('timeout');
    await tester.tap(find.byKey(const ValueKey('ai-generate')));
    await tester.pumpAndSettle();
    expect(find.textContaining('The provider took too long to answer.'), findsOneWidget);

    repo.generateError = const ApiError(408, 'request_timeout');
    await tester.tap(find.byKey(const ValueKey('ai-generate')));
    await tester.pumpAndSettle();
    expect(find.text('The provider took too long. Try again, or choose a faster model.'), findsOneWidget);
    expect(harness.applied, isEmpty);
  });

  testWidgets('the generation history reloads after a success and after a failure', (tester) async {
    final repo = FakeAiRepository(providers: [aiOwnerProvider()]);
    final (:container, :harness, repo: _) = await _pump(tester, repo: repo);
    final sub = container.listen(aiGenerationsProvider, (_, _) {});
    addTearDown(sub.close);
    await tester.pump();
    await tester.pump();
    expect(repo.generationCalls, hasLength(1));
    container.read(composerSessionProvider(harness.token).notifier).dispatch(const SetTargets(['a1']));
    await tester.pump();
    await _open(tester);
    await _prompt(tester, 'Spring sale');
    await tester.tap(find.byKey(const ValueKey('ai-generate')));
    await tester.pumpAndSettle();
    expect(repo.generationCalls, hasLength(2));

    repo.generateError = _providerFailed('timeout');
    await _open(tester);
    await tester.tap(find.byKey(const ValueKey('ai-generate')));
    await tester.pumpAndSettle();
    expect(repo.generationCalls, hasLength(3));
  });

  testWidgets('owner without providers is linked to add one; a delegate is told to ask', (tester) async {
    final ownerRepo = FakeAiRepository();
    final (container: ownerContainer, harness: ownerHarness, repo: _) = await _pump(tester, repo: ownerRepo);
    ownerContainer
        .read(composerSessionProvider(ownerHarness.token).notifier)
        .dispatch(const SetBase({'text': 'Keep me'}));
    await tester.pump();
    await _open(tester);
    expect(find.text('No AI provider is set up yet.'), findsOneWidget);
    expect(find.text('Connect an AI provider'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('ai-required-add-provider')));
    await tester.pumpAndSettle();
    expect(find.text('add provider'), findsOneWidget);
    expect(find.text('Discard unsaved changes?'), findsNothing);

    final delegateRepo = FakeAiRepository();
    final (container: _, harness: _, repo: _) = await _pump(
      tester,
      repo: delegateRepo,
      access: Access.delegated(DelegatedLevel.edit, allAccounts: true, accountIds: const []),
    );
    await _open(tester);
    expect(find.text('Ask the workspace owner to add an AI provider.'), findsOneWidget);
    expect(find.byKey(const ValueKey('ai-required-add-provider')), findsNothing);
  });

  testWidgets('ai_provider_required from a generation shows the required message', (tester) async {
    final repo = FakeAiRepository(providers: [aiOwnerProvider()])
      ..generateError = const ApiError(409, 'ai_provider_required');
    final (:container, :harness, repo: _) = await _pump(tester, repo: repo);
    container.read(composerSessionProvider(harness.token).notifier).dispatch(const SetTargets(['a1']));
    await tester.pump();
    await _open(tester);
    await _prompt(tester, 'Spring sale');
    repo.providers = [];
    await tester.tap(find.byKey(const ValueKey('ai-generate')));
    await tester.pumpAndSettle();
    expect(find.text('No AI provider is set up yet.'), findsOneWidget);
    expect(find.byKey(const ValueKey('ai-required-add-provider')), findsOneWidget);
  });

  testWidgets('closing the sheet mid-request still delivers the draft', (tester) async {
    final repo = FakeAiRepository(providers: [aiOwnerProvider()])
      ..generationResult = aiGenerationResult(text: 'AI first')
      ..generateGate = Completer<void>();
    final (:container, :harness, repo: _) = await _pump(tester, repo: repo);
    container.read(composerSessionProvider(harness.token).notifier).dispatch(const SetTargets(['a1']));
    await tester.pump();
    await _open(tester);
    await _prompt(tester, 'Spring sale');
    await tester.tap(find.byKey(const ValueKey('ai-generate')));
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('ai-sheet-close')));
    await tester.pumpAndSettle();

    // Opened again, it is still writing, so a second request cannot start.
    await _open(tester);
    expect(tester.widget<FilledButton>(find.byKey(const ValueKey('ai-generate'))).onPressed, isNull);
    await tester.tap(find.byKey(const ValueKey('ai-sheet-close')));
    await tester.pumpAndSettle();

    repo.generateGate!.complete();
    await tester.pumpAndSettle();
    expect(repo.generateCalls, hasLength(1));
    expect(harness.applied, hasLength(1));
    expect(container.read(composerSessionProvider(harness.token)).state.base.text, 'AI first');
    expect(find.byKey(const ValueKey('open-ai-sheet')), findsOneWidget);
  });

  testWidgets('a draft that arrives after closing still asks before replacing text', (tester) async {
    final repo = FakeAiRepository(providers: [aiOwnerProvider()])
      ..generationResult = aiGenerationResult(text: 'AI first')
      ..generateGate = Completer<void>();
    final (:container, :harness, repo: _) = await _pump(tester, repo: repo);
    container.read(composerSessionProvider(harness.token).notifier)
      ..dispatch(const SetTargets(['a1']))
      ..dispatch(const SetBase({'text': 'typed'}));
    await tester.pump();
    await _open(tester);
    await _prompt(tester, 'Spring sale');
    await tester.tap(find.byKey(const ValueKey('ai-generate')));
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('ai-sheet-close')));
    await tester.pumpAndSettle();
    repo.generateGate!.complete();
    await tester.pumpAndSettle();
    expect(container.read(composerSessionProvider(harness.token)).state.base.text, 'typed');
    await tester.tap(find.byKey(const ValueKey('dialog-confirm')));
    await tester.pumpAndSettle();
    expect(container.read(composerSessionProvider(harness.token)).state.base.text, 'AI first');
  });

  testWidgets('failed providers offer retry', (tester) async {
    final repo = FakeAiRepository(providers: [aiOwnerProvider()])..listProvidersError = const ApiError(500, 'internal');
    final (container: _, harness: _, repo: _) = await _pump(tester, repo: repo);
    await tester.pump();
    await _open(tester);
    expect(find.byKey(const ValueKey('load-error-retry')), findsOneWidget);
    repo.listProvidersError = null;
    await tester.tap(find.byKey(const ValueKey('load-error-retry')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('ai-sheet-prompt')), findsOneWidget);
  });

  testWidgets('opening the sheet loads no live models until Show all models is tapped', (tester) async {
    final repo = FakeAiRepository(providers: [aiOwnerProvider()])
      ..modelsResult = aiModelList(
        models: [aiModel(id: 'live-1', source: 'remote')],
      );
    final (:container, :harness, repo: _) = await _pump(tester, repo: repo);
    container.read(composerSessionProvider(harness.token).notifier).dispatch(const SetTargets(['a1']));
    await tester.pump();
    await _open(tester);
    expect(repo.modelsCalls, isEmpty);
    expect(find.text('live-1'), findsNothing);
    await tester.ensureVisible(find.byKey(const ValueKey('ai-sheet-show-models')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('ai-sheet-show-models')));
    await tester.pumpAndSettle();
    expect(repo.modelsCalls, ['p1']);
    expect(find.text('The provider answered.'), findsNothing);
  });

  testWidgets('a closed and reopened sheet keeps prompt and picks and sends no /models request', (tester) async {
    final repo = FakeAiRepository(
      providers: [
        aiOwnerProvider(
          models: [aiModel(id: 'live-1', source: 'remote')],
        ),
      ],
    );
    final (:container, :harness, repo: _) = await _pump(tester, repo: repo);
    container.read(composerSessionProvider(harness.token).notifier).dispatch(const SetTargets(['a1']));
    await tester.pump();
    await _open(tester);
    await _prompt(tester, 'Keep this prompt');
    await tester.tap(find.byKey(const ValueKey('ai-target-a1')));
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('ai-sheet-close')));
    await tester.pumpAndSettle();
    expect(repo.modelsCalls, isEmpty);

    await _open(tester);
    final editable = tester.widget<EditableText>(
      find.descendant(of: find.byKey(const ValueKey('ai-sheet-prompt')), matching: find.byType(EditableText)),
    );
    expect(editable.controller.text, 'Keep this prompt');
    expect(tester.widget<CheckboxListTile>(find.byKey(const ValueKey('ai-target-a1'))).value, isFalse);
    expect(repo.modelsCalls, isEmpty);
  });

  testWidgets('other model warning and ignores-images warning show when relevant', (tester) async {
    final repo = FakeAiRepository(
      providers: [
        aiOwnerProvider(
          defaultModel: 'img-model',
          models: [aiModel(id: 'img-model', kind: 'other', images: false)],
        ),
      ],
    );
    final (:container, :harness, repo: _) = await _pump(
      tester,
      repo: repo,
      media: [fakeMedia('m1', filename: 'photo.jpg')],
    );
    final controller = container.read(composerSessionProvider(harness.token).notifier);
    controller.dispatch(const SetTargets(['a1']));
    controller.dispatch(
      const SetBase({
        'media': [(mediaId: 'm1', altText: null)],
      }),
    );
    await tester.pump();
    await _open(tester);
    expect(find.text('This model may not write text; generation may fail.'), findsOneWidget);
    expect(find.text('Ignores images'), findsOneWidget);
  });

  testWidgets('a reload mid-request drops the generation', (tester) async {
    final repo = FakeAiRepository(providers: [aiOwnerProvider()])..generateGate = Completer<void>();
    final (:container, :harness, repo: _) = await _pump(tester, repo: repo);
    container.read(composerSessionProvider(harness.token).notifier).dispatch(const SetTargets(['a1']));
    await tester.pump();
    await _open(tester);
    await _prompt(tester, 'Spring sale');
    await tester.tap(find.byKey(const ValueKey('ai-generate')));
    await tester.pump();
    await container.read(composerSessionProvider(harness.token).notifier).load('new');
    await tester.pump();
    repo.generateGate!.complete();
    await tester.pumpAndSettle();
    expect(harness.applied, isEmpty);
    expect(container.read(composerSessionProvider(harness.token)).state.base.text, isEmpty);
  });

  testWidgets('double-tapping Generate sends one request', (tester) async {
    final repo = FakeAiRepository(providers: [aiOwnerProvider()])..generateGate = Completer<void>();
    final (:container, :harness, repo: _) = await _pump(tester, repo: repo);
    container.read(composerSessionProvider(harness.token).notifier).dispatch(const SetTargets(['a1']));
    await tester.pump();
    await _open(tester);
    await _prompt(tester, 'Spring sale');
    await tester.tap(find.byKey(const ValueKey('ai-generate')));
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('ai-generate')), warnIfMissed: false);
    await tester.pump();
    expect(repo.generateCalls, hasLength(1));
    repo.generateGate!.complete();
    await tester.pumpAndSettle();
    expect(repo.generateCalls, hasLength(1));
    expect(harness.applied, hasLength(1));
  });

  testWidgets('Provider default is shown, and a provider with no models says who can fix it', (tester) async {
    final defaultRepo = FakeAiRepository(providers: [aiOwnerProvider(defaultModel: 'writer-1')]);
    final (:container, :harness, repo: _) = await _pump(tester, repo: defaultRepo);
    container.read(composerSessionProvider(harness.token).notifier).dispatch(const SetTargets(['a1']));
    await tester.pump();
    await _open(tester);
    await tester.ensureVisible(find.byKey(const ValueKey('ai-sheet-model')));
    await tester.pumpAndSettle();
    expect(find.text('Provider default'), findsWidgets);

    final bareRepo = FakeAiRepository(
      providers: [aiOwnerProvider(name: 'Local Box', models: const [], defaultModel: null, listsModels: false)],
    );
    final (container: bareContainer, harness: bareHarness, repo: _) = await _pump(tester, repo: bareRepo);
    bareContainer.read(composerSessionProvider(bareHarness.token).notifier).dispatch(const SetTargets(['a1']));
    await tester.pump();
    await _open(tester);
    await _prompt(tester, 'Write');
    expect(find.byKey(const ValueKey('ai-sheet-show-models')), findsNothing);
    expect(
      find.byWidgetPredicate(
        (w) => w is Text && stripIsolates(w.data ?? '').contains('Local Box has no default model.'),
      ),
      findsOneWidget,
    );
    expect(tester.widget<FilledButton>(find.byKey(const ValueKey('ai-generate'))).onPressed, isNull);
  });

  testWidgets('a provider with no configured models lists live models when the sheet opens', (tester) async {
    final repo = FakeAiRepository(providers: [aiOwnerProvider(models: const [], defaultModel: null, listsModels: true)])
      ..modelsResult = aiModelList(
        models: [aiModel(id: 'listed-1', source: 'remote')],
      );
    final (:container, :harness, repo: _) = await _pump(tester, repo: repo);
    container.read(composerSessionProvider(harness.token).notifier).dispatch(const SetTargets(['a1']));
    await tester.pump();
    await _open(tester);
    await _prompt(tester, 'Write');
    expect(repo.modelsCalls, ['p1']);
    expect(find.textContaining('Choose a model.'), findsOneWidget);
  });

  testWidgets('a limited delegate sends only targets inside their account limit', (tester) async {
    final repo = FakeAiRepository(providers: [aiOwnerProvider()])
      ..generationResult = aiGenerationResult(text: 'AI first');
    final (:container, :harness, repo: _) = await _pump(
      tester,
      repo: repo,
      access: Access.delegated(DelegatedLevel.edit, allAccounts: false, accountIds: ['a1']),
    );
    container.read(composerSessionProvider(harness.token).notifier).dispatch(const SetTargets(['a1', 'a2']));
    await tester.pump();
    await _open(tester);
    expect(find.byKey(const ValueKey('ai-target-a1')), findsOneWidget);
    expect(find.byKey(const ValueKey('ai-target-a2')), findsNothing);
    await _prompt(tester, 'Spring sale');
    await tester.tap(find.byKey(const ValueKey('ai-generate')));
    await tester.pumpAndSettle();
    expect(repo.generateCalls.single.targets, ['a1']);
  });

  for (final direction in [TextDirection.ltr, TextDirection.rtl]) {
    testWidgets('renders in ${direction.name} and keeps the prompt direction from its text', (tester) async {
      final repo = FakeAiRepository(providers: [aiOwnerProvider()]);
      final (:container, :harness, repo: _) = await _pump(tester, repo: repo, direction: direction);
      container.read(composerSessionProvider(harness.token).notifier).dispatch(const SetTargets(['a1']));
      await tester.pump();
      await _open(tester);
      await _prompt(tester, 'اكتب منشوراً');
      final field = tester.widget<TextField>(find.byKey(const ValueKey('ai-sheet-prompt')));
      expect(field.textDirection, TextDirection.rtl);
      expect(tester.takeException(), isNull);
    });
  }
}

ApiError _providerFailed(String reason, {String? providerMessage}) =>
    ApiError.from(502, {'code': 'ai_provider_failed', 'detail': reason, 'provider_message': ?providerMessage});
