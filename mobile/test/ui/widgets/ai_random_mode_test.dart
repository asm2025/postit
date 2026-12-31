import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:postit/api/exports.dart';
import 'package:postit/data/http/api_error.dart';
import 'package:postit/state/accounts.dart';
import 'package:postit/state/ai.dart';
import 'package:postit/state/composer.dart';
import 'package:postit/state/composer_state.dart';
import 'package:postit/state/media.dart';
import 'package:postit/state/platforms.dart';
import 'package:postit/state/target_groups.dart';
import 'package:postit/state/workspace.dart';
import 'package:postit/ui/ai/ai_generate_helpers.dart';
import 'package:postit/ui/widgets/ai_random_mode.dart';

import '../../helpers/ai_harness.dart';
import '../../helpers/fake_accounts.dart';
import '../../helpers/fake_media.dart';
import '../../helpers/fake_workspaces.dart';
import '../../helpers/isolates.dart';

class _Harness {
  _Harness({AiDraftChoices? choices}) : choices = choices ?? AiDraftChoices();
  final Object token = Object();
  final AiDraftChoices choices;
  final generated = <GenerationDto>[];
  int backs = 0;
}

class _Host extends StatelessWidget {
  const _Host(this.harness);
  final _Harness harness;

  @override
  Widget build(BuildContext context) => Scaffold(
    body: SingleChildScrollView(
      padding: const EdgeInsets.all(16),
      child: AiRandomModeView(
        composerToken: harness.token,
        choices: harness.choices,
        onGenerated: harness.generated.add,
        onBack: () => harness.backs++,
      ),
    ),
  );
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
      targetGroupsRepositoryProvider.overrideWithValue(FakeTargetGroupsRepository()),
      platformsRepositoryProvider.overrideWithValue(FakePlatformsRepository([fakePlatform()])),
      workspacesProvider.overrideWith((ref) async => [ownWorkspace()]),
      workspaceAccessProvider.overrideWithValue(access),
      ...extra,
    ],
  );
  return (container: container, harness: h, repo: r);
}

Future<void> _prompt(WidgetTester tester, String text) async {
  await tester.enterText(find.byKey(const ValueKey('random-prompt')), text);
  await tester.pump();
}

void main() {
  testWidgets('has no language, provider, or model picker and sends the default provider model', (tester) async {
    final repo = FakeAiRepository(
      providers: [
        aiOwnerProvider(id: 'p2', isDefault: false, defaultModel: 'other-model'),
        aiOwnerProvider(id: 'p1', isDefault: true, defaultModel: 'writer-1'),
      ],
    )..generationResult = aiGenerationResult(text: 'AI first');
    final (:container, :harness, repo: _) = await _pump(tester, repo: repo);
    final controller = container.read(composerSessionProvider(harness.token).notifier);
    controller.dispatch(const SetTargets(['a1', 'a2']));
    await tester.pump();

    expect(find.text('Language'), findsNothing);
    expect(find.text('Provider'), findsNothing);
    expect(find.text('Model'), findsNothing);
    expect(find.byKey(const ValueKey('ai-sheet-language')), findsNothing);

    await _prompt(tester, 'Spring sale');
    await tester.tap(find.byKey(const ValueKey('random-generate')));
    await tester.pumpAndSettle();

    final request = repo.generateCalls.single;
    expect(request.providerId, 'p1');
    expect(request.model, 'writer-1');
    expect(request.language, isNull);
    expect(request.targets, ['a1', 'a2']);
    expect(request.prompt, 'Spring sale');
    expect(harness.generated, hasLength(1));
    expect(harness.choices.prompt, 'Spring sale');
    expect(container.read(composerSessionProvider(harness.token)).state.base.text, 'AI first');
  });

  testWidgets('a provider without a default model disables Generate and says why', (tester) async {
    final repo = FakeAiRepository(
      providers: [
        aiOwnerProvider(name: 'Local Box', defaultModel: null, models: [aiModel()]),
      ],
    );
    final (:container, :harness, repo: _) = await _pump(tester, repo: repo);
    container.read(composerSessionProvider(harness.token).notifier).dispatch(const SetTargets(['a1']));
    await tester.pump();
    await _prompt(tester, 'Write');
    await tester.ensureVisible(find.byKey(const ValueKey('random-generate')));
    await tester.pumpAndSettle();

    expect(
      find.byWidgetPredicate(
        (w) => w is Text && stripIsolates(w.data ?? '').contains('Local Box has no default model.'),
      ),
      findsOneWidget,
    );
    expect(tester.widget<FilledButton>(find.byKey(const ValueKey('random-generate'))).onPressed, isNull);
    expect(repo.modelsCalls, isEmpty);
  });

  testWidgets('targets and media picked here are on the post before Generate and stay after', (tester) async {
    final repo = FakeAiRepository(providers: [aiOwnerProvider()])
      ..generationResult = aiGenerationResult(text: 'AI first');
    final (:container, :harness, repo: _) = await _pump(
      tester,
      repo: repo,
      media: [fakeMedia('m1', filename: 'photo.jpg')],
    );
    final controller = container.read(composerSessionProvider(harness.token).notifier);
    controller.dispatch(const SetTargets(['a1']));
    controller.dispatch(const SetBase({'text': 'Earlier text'}));
    controller.dispatch(const SetOverride('a1', TargetOverride(patch: {'text': 'Own words'}, options: {})));
    await tester.pump();

    await tester.ensureVisible(find.byKey(const ValueKey('random-choose-targets')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('random-choose-targets')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('target-account-a2')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('target-picker-done')));
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey('random-add-media')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('media-pick-m1')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('media-picker-done')));
    await tester.pumpAndSettle();
    expect(
      find.byWidgetPredicate((w) => w is Text && stripIsolates(w.data ?? '') == 'Remove photo.jpg'),
      findsOneWidget,
    );

    final before = container.read(composerSessionProvider(harness.token)).state;
    expect(before.targets, ['a1', 'a2']);
    expect(before.base.media.single.mediaId, 'm1');

    await _prompt(tester, 'Spring sale');
    await tester.tap(find.byKey(const ValueKey('random-generate')));
    await tester.pumpAndSettle();
    if (find.byKey(const ValueKey('dialog-confirm')).evaluate().isNotEmpty) {
      await tester.tap(find.byKey(const ValueKey('dialog-confirm')));
      await tester.pumpAndSettle();
    }
    expect(harness.generated, hasLength(1));
    final applied = container.read(composerSessionProvider(harness.token)).state;
    expect(applied.targets, ['a1', 'a2']);
    expect(applied.base.media.single.mediaId, 'm1');
    expect(applied.base.text, 'AI first');

    controller.dispatch(const UndoDraft());
    final undone = container.read(composerSessionProvider(harness.token)).state;
    expect(undone.targets, ['a1', 'a2']);
    expect(undone.base.media.single.mediaId, 'm1');
    expect(undone.base.text, 'Earlier text');
    expect(undone.overrides['a1']!.patch['text'], 'Own words');
  });

  testWidgets('a result after a reload is dropped', (tester) async {
    final repo = FakeAiRepository(providers: [aiOwnerProvider()])..generateGate = Completer<void>();
    final (:container, :harness, repo: _) = await _pump(tester, repo: repo);
    container.read(composerSessionProvider(harness.token).notifier).dispatch(const SetTargets(['a1']));
    await tester.pump();
    await _prompt(tester, 'Spring sale');
    await tester.tap(find.byKey(const ValueKey('random-generate')));
    await tester.pump();
    await container.read(composerSessionProvider(harness.token).notifier).load('new');
    await tester.pump();
    repo.generateGate!.complete();
    await tester.pumpAndSettle();
    expect(harness.generated, isEmpty);
    expect(container.read(composerSessionProvider(harness.token)).state.base.text, isEmpty);
  });

  testWidgets('no provider shows the owner message and Back to editor; a delegate is told to ask', (tester) async {
    final ownerRepo = FakeAiRepository();
    final (:container, :harness, repo: _) = await _pump(tester, repo: ownerRepo);
    container.read(composerSessionProvider(harness.token).notifier).dispatch(const SetBase({'text': 'Keep'}));
    await tester.pump();
    expect(find.text('No AI provider is set up yet.'), findsOneWidget);
    expect(find.byKey(const ValueKey('ai-required-add-provider')), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('random-back')));
    await tester.pump();
    expect(harness.backs, 1);
    expect(container.read(composerSessionProvider(harness.token)).state.base.text, 'Keep');

    final delegateRepo = FakeAiRepository();
    final (container: _, harness: _, repo: _) = await _pump(
      tester,
      repo: delegateRepo,
      access: Access.delegated(DelegatedLevel.edit, allAccounts: true, accountIds: const []),
    );
    expect(find.text('Ask the workspace owner to add an AI provider.'), findsOneWidget);
    expect(find.byKey(const ValueKey('ai-required-add-provider')), findsNothing);
    expect(find.byKey(const ValueKey('random-back')), findsOneWidget);
  });

  testWidgets('a failed providers request offers retry', (tester) async {
    final repo = FakeAiRepository(providers: [aiOwnerProvider()])..listProvidersError = const ApiError(500, 'internal');
    final (container: _, harness: _, repo: _) = await _pump(tester, repo: repo);
    expect(find.byKey(const ValueKey('load-error-retry')), findsOneWidget);
    repo.listProvidersError = null;
    await tester.tap(find.byKey(const ValueKey('load-error-retry')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('random-prompt')), findsOneWidget);
  });

  testWidgets('a failed generation stays in random mode and shows why', (tester) async {
    final repo = FakeAiRepository(providers: [aiOwnerProvider()])
      ..generateError = ApiError.from(502, {'code': 'ai_provider_failed', 'detail': 'timeout'});
    final (:container, :harness, repo: _) = await _pump(tester, repo: repo);
    container.read(composerSessionProvider(harness.token).notifier).dispatch(const SetTargets(['a1']));
    await tester.pump();
    await _prompt(tester, 'Spring sale');
    await tester.tap(find.byKey(const ValueKey('random-generate')));
    await tester.pumpAndSettle();
    expect(find.textContaining('The provider took too long to answer.'), findsOneWidget);
    expect(harness.generated, isEmpty);
    expect(find.byKey(const ValueKey('random-prompt')), findsOneWidget);
  });

  testWidgets('ai_provider_required from a generation shows the required message and Back', (tester) async {
    final repo = FakeAiRepository(providers: [aiOwnerProvider()])
      ..generateError = const ApiError(409, 'ai_provider_required');
    final (:container, :harness, repo: _) = await _pump(tester, repo: repo);
    container.read(composerSessionProvider(harness.token).notifier).dispatch(const SetTargets(['a1']));
    await tester.pump();
    await _prompt(tester, 'Spring sale');
    repo.providers = [];
    await tester.tap(find.byKey(const ValueKey('random-generate')));
    await tester.pumpAndSettle();
    expect(find.text('No AI provider is set up yet.'), findsOneWidget);
    expect(find.byKey(const ValueKey('random-back')), findsOneWidget);

    // The form comes back, without the old error, once a provider was added in another tab.
    repo.providers = [aiOwnerProvider(id: 'p9')];
    container.invalidate(aiProvidersProvider);
    await tester.pumpAndSettle();
    expect(find.text('No AI provider is set up yet.'), findsNothing);
    expect(find.text('Connect an AI provider first, or choose one of yours.'), findsNothing);
    repo.generateError = null;
    await tester.tap(find.byKey(const ValueKey('random-generate')));
    await tester.pumpAndSettle();
    expect(repo.generateCalls.last.providerId, 'p9');
  });

  testWidgets('a provider deleted elsewhere is replaced by the ones that are left', (tester) async {
    final repo = FakeAiRepository(
      providers: [
        aiOwnerProvider(id: 'p1'),
        aiOwnerProvider(id: 'p2', isDefault: false),
      ],
    )..generateError = const ApiError(409, 'ai_provider_required');
    final (:container, :harness, repo: _) = await _pump(tester, repo: repo);
    container.read(composerSessionProvider(harness.token).notifier).dispatch(const SetTargets(['a1']));
    await tester.pump();
    await _prompt(tester, 'Spring sale');
    repo.providers = [aiOwnerProvider(id: 'p2')];
    await tester.tap(find.byKey(const ValueKey('random-generate')));
    await tester.pumpAndSettle();
    expect(find.text('Connect an AI provider first, or choose one of yours.'), findsOneWidget);
    repo.generateError = null;
    await tester.tap(find.byKey(const ValueKey('random-generate')));
    await tester.pumpAndSettle();
    expect(repo.generateCalls.map((r) => r.providerId), ['p1', 'p2']);
  });

  testWidgets('choosing accounts keeps targets the picker does not list, with their own text', (tester) async {
    final (:container, :harness, repo: _) = await _pump(tester);
    container.read(composerSessionProvider(harness.token).notifier)
      ..dispatch(const SetTargets(['a1', 'gone']))
      ..dispatch(const SetOverride('gone', TargetOverride(patch: {'text': 'own words'}, options: {})));
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('random-choose-targets')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('target-account-a2')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('target-picker-done')));
    await tester.pumpAndSettle();
    final state = container.read(composerSessionProvider(harness.token)).state;
    expect(state.targets, ['a1', 'gone', 'a2']);
    expect(state.overrides['gone']!.patch, {'text': 'own words'});
  });

  testWidgets('a limited delegate sends only accounts inside their account limit', (tester) async {
    final repo = FakeAiRepository(providers: [aiOwnerProvider()])
      ..generationResult = aiGenerationResult(text: 'AI first');
    final (:container, :harness, repo: _) = await _pump(
      tester,
      repo: repo,
      access: Access.delegated(DelegatedLevel.edit, allAccounts: false, accountIds: ['a1']),
    );
    container.read(composerSessionProvider(harness.token).notifier).dispatch(const SetTargets(['a1', 'a2']));
    await tester.pump();
    expect(find.byKey(const ValueKey('random-target-a1')), findsOneWidget);
    expect(find.byKey(const ValueKey('random-target-a2')), findsNothing);
    await _prompt(tester, 'Spring sale');
    await tester.tap(find.byKey(const ValueKey('random-generate')));
    await tester.pumpAndSettle();
    expect(repo.generateCalls.single.targets, ['a1']);
  });

  for (final direction in [TextDirection.ltr, TextDirection.rtl]) {
    testWidgets('keeps the prompt in its own direction in ${direction.name}', (tester) async {
      final repo = FakeAiRepository(providers: [aiOwnerProvider()]);
      final (:container, :harness, repo: _) = await _pump(tester, repo: repo, direction: direction);
      container.read(composerSessionProvider(harness.token).notifier).dispatch(const SetTargets(['a1']));
      await tester.pump();
      await _prompt(tester, 'اكتب منشوراً');
      final field = tester.widget<TextField>(find.byKey(const ValueKey('random-prompt')));
      expect(field.textDirection, TextDirection.rtl);
      expect(tester.takeException(), isNull);
    });
  }
}
