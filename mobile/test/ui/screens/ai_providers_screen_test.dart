import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:postit/data/http/api_error.dart';
import 'package:postit/state/ai.dart';
import 'package:postit/state/workspace.dart';

import '../../helpers/ai_harness.dart';

List<Override> _overrides(FakeAiRepository repo, {Access access = const Access.own()}) => [
  aiPresetsProvider.overrideWith((ref) async => [aiPreset()]),
  aiRepositoryProvider.overrideWithValue(repo),
  workspaceAccessProvider.overrideWithValue(access),
];

void main() {
  testWidgets('owner sees provider rows, key state, model count, and opens one', (tester) async {
    final repo = FakeAiRepository(
      providers: [
        aiOwnerProvider(
          id: 'p1',
          name: 'My AI',
          preset: 'host-a',
          models: [
            aiModel(),
            aiModel(id: 'writer-2'),
          ],
        ),
      ],
    );
    await pumpRouted(tester, initialLocation: '/profile/ai', overrides: _overrides(repo));

    expect(find.text('AI providers'), findsOneWidget);
    expect(find.text('My AI'), findsOneWidget);
    expect(find.text('Alpha AI'), findsOneWidget);
    expect(find.text('Default'), findsOneWidget);
    expect(find.text('Stored'), findsOneWidget);
    expect(find.text('2 models'), findsOneWidget);
    expect(find.byKey(const ValueKey('ai-add-provider')), findsOneWidget);
    expect(find.byKey(const ValueKey('ai-history')), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('ai-provider-p1')));
    await tester.pumpAndSettle();
    expect(currentPath(tester), '/profile/ai/p1');
  });

  testWidgets('an edit delegate sees names and models only, managed by the owner', (tester) async {
    final repo = FakeAiRepository(
      providers: [aiDelegateProvider(id: 'p1', name: 'Owner AI')],
    );
    await pumpRouted(
      tester,
      initialLocation: '/profile/ai',
      overrides: _overrides(
        repo,
        access: Access.delegated(DelegatedLevel.edit, allAccounts: true, accountIds: const []),
      ),
    );

    expect(find.text('Owner AI'), findsOneWidget);
    expect(find.textContaining('writer-1'), findsOneWidget);
    expect(find.text('The workspace owner manages these providers.'), findsOneWidget);
    expect(find.byKey(const ValueKey('ai-add-provider')), findsNothing);
    expect(find.byKey(const ValueKey('ai-history')), findsNothing);
    await tester.tap(find.byKey(const ValueKey('ai-provider-p1')));
    await tester.pumpAndSettle();
    expect(currentPath(tester), '/profile/ai');
  });

  testWidgets('a view delegate sees the needs-edit text and sends no provider request', (tester) async {
    final repo = FakeAiRepository(providers: [aiDelegateProvider()]);
    await pumpRouted(
      tester,
      initialLocation: '/profile/ai',
      overrides: _overrides(
        repo,
        access: Access.delegated(DelegatedLevel.view, allAccounts: false, accountIds: const []),
      ),
    );

    expect(find.text("You need edit access to see this workspace's AI providers."), findsOneWidget);
    expect(find.text('Owner AI'), findsNothing);
    expect(repo.listProvidersCalls, isEmpty);
  });

  testWidgets('owner and delegate empty states differ', (tester) async {
    final repo = FakeAiRepository();
    await pumpRouted(tester, initialLocation: '/profile/ai', overrides: _overrides(repo));
    expect(find.text('Add an AI provider to draft posts with AI'), findsOneWidget);
    expect(find.byKey(const ValueKey('ai-add-provider')), findsOneWidget);

    await pumpRouted(
      tester,
      initialLocation: '/profile/ai',
      overrides: _overrides(
        repo,
        access: Access.delegated(DelegatedLevel.edit, allAccounts: true, accountIds: const []),
      ),
    );
    expect(find.text('The owner has not added an AI provider yet'), findsOneWidget);
  });

  testWidgets('a server without AI shows the unavailable message and loads nothing', (tester) async {
    final repo = FakeAiRepository(providers: [aiOwnerProvider()]);
    await pumpRouted(
      tester,
      initialLocation: '/profile/ai',
      overrides: [
        aiPresetsProvider.overrideWith((ref) async => null),
        aiRepositoryProvider.overrideWithValue(repo),
        workspaceAccessProvider.overrideWithValue(const Access.own()),
      ],
    );
    expect(find.text('AI drafting is not available on this server.'), findsOneWidget);
    expect(repo.listProvidersCalls, isEmpty);
  });

  testWidgets('a failed presets request offers retry', (tester) async {
    final repo = FakeAiRepository(providers: [aiOwnerProvider()]);
    var calls = 0;
    await pumpRouted(
      tester,
      initialLocation: '/profile/ai',
      overrides: [
        aiPresetsProvider.overrideWith((ref) async {
          calls++;
          if (calls == 1) throw const ApiError(500, 'internal');
          return [aiPreset()];
        }),
        aiRepositoryProvider.overrideWithValue(repo),
        workspaceAccessProvider.overrideWithValue(const Access.own()),
      ],
    );
    expect(find.byKey(const ValueKey('load-error-retry')), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('load-error-retry')));
    await tester.pumpAndSettle();
    expect(find.text('My AI'), findsOneWidget);
    expect(calls, 2);
  });

  testWidgets('a failed providers load offers retry', (tester) async {
    final repo = FakeAiRepository(providers: [aiOwnerProvider()])..listProvidersError = const ApiError(500, 'internal');
    await pumpRouted(tester, initialLocation: '/profile/ai', overrides: _overrides(repo));
    expect(find.byKey(const ValueKey('load-error-retry')), findsOneWidget);
    repo.listProvidersError = null;
    await tester.tap(find.byKey(const ValueKey('load-error-retry')));
    await tester.pumpAndSettle();
    expect(find.text('My AI'), findsOneWidget);
  });

  for (final direction in [TextDirection.ltr, TextDirection.rtl]) {
    testWidgets('renders in ${direction.name}', (tester) async {
      final repo = FakeAiRepository(providers: [aiOwnerProvider()]);
      await pumpRouted(tester, initialLocation: '/profile/ai', overrides: _overrides(repo), direction: direction);
      expect(find.text('My AI'), findsOneWidget);
      expect(find.byKey(const ValueKey('ai-add-provider')), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }
}
