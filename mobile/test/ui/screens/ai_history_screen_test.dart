import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:postit/api/exports.dart';
import 'package:postit/data/http/api_error.dart';
import 'package:postit/state/ai.dart';
import 'package:postit/state/delegations.dart';
import 'package:postit/state/providers.dart';
import 'package:postit/state/user_preferences.dart';
import 'package:postit/state/workspace.dart';
import 'package:postit/ui/widgets/status_badge.dart';

import '../../helpers/ai_harness.dart';
import '../../helpers/fake_users.dart';

List<Override> _overrides(FakeAiRepository repo, {String zone = 'UTC', List<DelegationDto> granted = const []}) => [
  aiPresetsProvider.overrideWith((ref) async => [aiPreset()]),
  aiRepositoryProvider.overrideWithValue(repo),
  meProvider.overrideWith((ref) async => fakeMe(StatusDto.active)),
  delegationsRepositoryProvider.overrideWithValue(FakeDelegationsRepository(grantedList: granted)),
  workspacesProvider.overrideWith((ref) async => const <WorkspaceDto>[]),
  workspaceAccessProvider.overrideWithValue(const Access.own()),
  zoneProvider.overrideWithValue(zone),
];

void main() {
  testWidgets('pages through generation history', (tester) async {
    final repo = FakeAiRepository(
      generations: [for (var i = 1; i <= 25; i++) aiGeneration(id: 'g$i', model: 'model-$i')],
    );
    final container = await pumpRouted(
      tester,
      initialLocation: '/profile/ai/history',
      overrides: _overrides(repo),
      size: const Size(400, 6000),
    );
    expect(repo.generationCalls, [(page: 1, pageSize: 20)]);
    expect(find.text('model-1'), findsOneWidget);
    expect(find.text('model-25'), findsNothing);

    await container.read(aiGenerationsProvider.notifier).loadMore();
    await tester.pumpAndSettle();
    expect(repo.generationCalls, [(page: 1, pageSize: 20), (page: 2, pageSize: 20)]);
    expect(find.text('model-25'), findsOneWidget);
  });

  testWidgets('labels a deleted actor, named people, you, and a deleted provider', (tester) async {
    final repo = FakeAiRepository(
      generations: [
        aiGeneration(id: 'g1', actor: null, providerName: null),
        aiGeneration(id: 'g2', actor: 'd1', providerName: 'My AI'),
        aiGeneration(id: 'g3', actor: 'u1'),
        aiGeneration(id: 'g4', actor: 'stranger'),
      ],
    );
    await pumpRouted(
      tester,
      initialLocation: '/profile/ai/history',
      overrides: _overrides(repo, granted: [aiDelegation()]),
      size: const Size(400, 3000),
    );
    expect(find.text('Someone who no longer has access'), findsOneWidget);
    expect(find.text('Deleted provider'), findsOneWidget);
    expect(find.text('Dee Delegate'), findsOneWidget);
    expect(find.text('You'), findsOneWidget);
    expect(find.text('Someone with access'), findsOneWidget);
  });

  testWidgets('shows every outcome badge and timestamps in the saved zone', (tester) async {
    final repo = FakeAiRepository(
      generations: [
        aiGeneration(
          id: 'g1',
          outcome: 'ok',
          createdAt: DateTime.utc(2026, 12, 30, 16, 30),
          inputTokens: 120,
          outputTokens: 80,
        ),
        aiGeneration(id: 'g2', outcome: 'invalid_output', mode: 'reply'),
        aiGeneration(id: 'g3', outcome: 'failed', mode: 'rewrite'),
      ],
    );
    await pumpRouted(
      tester,
      initialLocation: '/profile/ai/history',
      overrides: _overrides(repo, zone: 'Asia/Tokyo'),
      size: const Size(400, 3000),
    );
    expect(find.text('Written'), findsOneWidget);
    expect(find.text('Unusable output'), findsOneWidget);
    expect(find.text('Failed'), findsOneWidget);
    final badges = tester.widgetList<StatusBadge>(find.byType(StatusBadge)).toList();
    expect(
      [for (final b in badges) b.tone],
      [PostitStatusTone.success, PostitStatusTone.warning, PostitStatusTone.danger],
    );
    expect(find.textContaining('Dec 31, 2026 01:30'), findsOneWidget);
    expect(find.textContaining('120'), findsWidgets);
    expect(find.textContaining('80'), findsWidgets);
  });

  testWidgets('shows a prompt on request, says Not kept, and opens the post', (tester) async {
    final repo = FakeAiRepository(
      generations: [
        aiGeneration(id: 'g1', prompt: 'Write about our spring sale', postId: 'post-1'),
        aiGeneration(id: 'g2', prompt: null),
      ],
    );
    await pumpRouted(
      tester,
      initialLocation: '/profile/ai/history',
      overrides: _overrides(repo),
      size: const Size(400, 3000),
    );
    expect(find.text('Not kept'), findsOneWidget);
    expect(find.text('Write about our spring sale'), findsNothing);
    await tester.tap(find.text('Show prompt'));
    await tester.pumpAndSettle();
    expect(find.text('Write about our spring sale'), findsOneWidget);

    expect(find.byKey(const ValueKey('ai-history-open-g1')), findsOneWidget);
    expect(find.byKey(const ValueKey('ai-history-open-g2')), findsNothing);
    await tester.tap(find.byKey(const ValueKey('ai-history-open-g1')));
    await tester.pumpAndSettle();
    expect(currentPath(tester), '/compose/post-1');
    expect(find.text('composer post-1'), findsOneWidget);
  });

  testWidgets('says so when history is empty', (tester) async {
    final repo = FakeAiRepository();
    await pumpRouted(tester, initialLocation: '/profile/ai/history', overrides: _overrides(repo));
    expect(find.text('No generations yet'), findsOneWidget);
  });

  testWidgets('a failed history load offers retry', (tester) async {
    final repo = FakeAiRepository(generations: [aiGeneration()])..generationsError = const ApiError(500, 'internal');
    await pumpRouted(tester, initialLocation: '/profile/ai/history', overrides: _overrides(repo));
    expect(find.byKey(const ValueKey('load-error-retry')), findsOneWidget);
    repo.generationsError = null;
    await tester.tap(find.byKey(const ValueKey('load-error-retry')));
    await tester.pumpAndSettle();
    expect(find.text('You'), findsOneWidget);
  });

  testWidgets('scrolling to the end loads the next page', (tester) async {
    final repo = FakeAiRepository(
      generations: [for (var i = 1; i <= 25; i++) aiGeneration(id: 'g$i', model: 'model-$i')],
    );
    await pumpRouted(
      tester,
      initialLocation: '/profile/ai/history',
      overrides: _overrides(repo),
      size: const Size(400, 800),
    );
    expect(repo.generationCalls, [(page: 1, pageSize: 20)]);
    await tester.drag(find.byType(ListView), const Offset(0, -4000));
    await tester.pumpAndSettle();
    expect(repo.generationCalls, [(page: 1, pageSize: 20), (page: 2, pageSize: 20)]);
  });

  for (final direction in [TextDirection.ltr, TextDirection.rtl]) {
    testWidgets('renders in ${direction.name}', (tester) async {
      final repo = FakeAiRepository(generations: [aiGeneration(id: 'g1')]);
      await pumpRouted(
        tester,
        initialLocation: '/profile/ai/history',
        overrides: _overrides(repo),
        direction: direction,
      );
      expect(find.text('Written'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }
}
