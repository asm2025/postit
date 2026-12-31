import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:postit/api/exports.dart';
import 'package:postit/data/http/api_error.dart';
import 'package:postit/l10n/gen/app_localizations.dart';
import 'package:postit/state/brand_profile.dart';
import 'package:postit/state/providers.dart';
import 'package:postit/state/workspace.dart';
import 'package:postit/ui/screens/brand_profile_screen.dart';
import 'package:postit/ui/screens/shell_screen.dart';
import 'package:postit/ui/theme/app_theme.dart';

import '../../helpers/fake_brand_campaigns.dart';
import '../../helpers/fake_users.dart';
import '../../helpers/fake_workspaces.dart';
import '../../helpers/harness.dart';

void main() {
  Future<ProviderContainer> pumpBrand(
    WidgetTester tester,
    FakeBrandProfileRepository repo, {
    List<WorkspaceDto> workspaces = const [],
    String? activeOwner,
  }) async {
    final manager = await signedInManager();
    await pumpApp(
      tester,
      size: const Size(400, 2000),
      workspaces: [ownWorkspace(), ...workspaces],
      overrides: [
        sessionManagerProvider.overrideWith((ref) async => manager),
        meProvider.overrideWith((ref) async => fakeMe(StatusDto.active)),
        brandProfileRepositoryProvider.overrideWithValue(repo),
      ],
    );
    final container = ProviderScope.containerOf(tester.element(find.byType(ShellScreen)));
    if (activeOwner != null) {
      container.read(activeWorkspaceOwnerIdProvider.notifier).switchTo(activeOwner);
      await tester.pumpAndSettle();
    }
    GoRouter.of(tester.element(find.byType(ShellScreen))).go('/profile/brand');
    await tester.pumpAndSettle();
    return container;
  }

  testWidgets('saves every field, including words, language, and an example', (tester) async {
    final repo = FakeBrandProfileRepository();
    await pumpBrand(tester, repo);

    await tester.enterText(find.byKey(const ValueKey('brand-description')), 'We bake bread');
    await tester.enterText(find.byKey(const ValueKey('brand-audience')), 'Neighbors');
    await tester.enterText(find.byKey(const ValueKey('brand-offerings')), 'Sourdough');

    await tester.enterText(find.byKey(const ValueKey('brand-avoid-input')), 'cheap');
    await tester.tap(find.byKey(const ValueKey('brand-add-word')));
    await tester.pump();
    await tester.enterText(find.byKey(const ValueKey('brand-avoid-input')), 'best,');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();
    expect(find.text('cheap'), findsOneWidget);
    expect(find.text('best'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('brand-language')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('English').last);
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey('brand-add-example')));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const ValueKey('brand-example-0')), 'Fresh loaves at 8!');
    await tester.tap(find.byKey(const ValueKey('brand-save')));
    await tester.pumpAndSettle();

    expect(repo.puts, [
      {
        'description': 'We bake bread',
        'audience': 'Neighbors',
        'offerings': 'Sourdough',
        'avoid_words': ['cheap', 'best'],
        'default_language': 'en-US',
        'examples': ['Fresh loaves at 8!'],
      },
    ]);
    expect(find.text('Saved.'), findsOneWidget);
  });

  testWidgets('clears the default language and removes a word and an example', (tester) async {
    final repo = FakeBrandProfileRepository(
      fakeBrandProfile(
        description: 'We bake bread',
        avoidWords: ['x'],
        defaultLanguage: 'en-US',
        examples: ['one', 'two'],
        id: 'b1',
      ),
    );
    await pumpBrand(tester, repo);

    await tester.tap(find.byKey(const ValueKey('brand-language')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('None').last);
    await tester.pumpAndSettle();

    await tester.tap(find.descendant(of: find.byKey(const ValueKey('brand-word-x')), matching: find.byType(Icon)));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('brand-remove-example-0')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('brand-save')));
    await tester.pumpAndSettle();

    expect(repo.puts.single['default_language'], isNull);
    expect(repo.puts.single['avoid_words'], isEmpty);
    expect(repo.puts.single['examples'], ['two']);
  });

  testWidgets('Add example is disabled once five examples exist', (tester) async {
    final repo = FakeBrandProfileRepository(fakeBrandProfile(examples: ['1', '2', '3', '4', '5'], id: 'b1'));
    await pumpBrand(tester, repo);

    final button = tester.widget<OutlinedButton>(find.byKey(const ValueKey('brand-add-example')));
    expect(button.onPressed, isNull);

    final four = FakeBrandProfileRepository(fakeBrandProfile(examples: ['1', '2', '3', '4'], id: 'b1'));
    await pumpBrand(tester, four);
    expect(tester.widget<OutlinedButton>(find.byKey(const ValueKey('brand-add-example'))).onPressed, isNotNull);
    await tester.tap(find.byKey(const ValueKey('brand-add-example')));
    await tester.pumpAndSettle();
    expect(tester.widget<OutlinedButton>(find.byKey(const ValueKey('brand-add-example'))).onPressed, isNull);
  });

  testWidgets('view-only mode disables fields and hides save and editing actions', (tester) async {
    final repo = FakeBrandProfileRepository(
      fakeBrandProfile(description: 'We bake bread', avoidWords: ['x'], examples: ['one'], id: 'b1'),
    );
    await pumpBrand(
      tester,
      repo,
      workspaces: [delegatedWorkspace('ownerX', name: 'Owner', level: 'view')],
      activeOwner: 'ownerX',
    );

    expect(tester.widget<TextField>(find.byKey(const ValueKey('brand-description'))).enabled, isFalse);
    expect(tester.widget<TextField>(find.byKey(const ValueKey('brand-audience'))).enabled, isFalse);
    expect(find.byKey(const ValueKey('brand-save')), findsNothing);
    expect(find.byKey(const ValueKey('brand-add-example')), findsNothing);
    expect(find.byKey(const ValueKey('brand-remove-example-0')), findsNothing);
    expect(find.text('We bake bread'), findsOneWidget);
  });

  testWidgets('content fields keep the direction of the text typed in them', (tester) async {
    final repo = FakeBrandProfileRepository();
    await pumpBrand(tester, repo);

    await tester.enterText(find.byKey(const ValueKey('brand-description')), 'نخبز الخبز');
    await tester.pump();
    expect(tester.widget<TextField>(find.byKey(const ValueKey('brand-description'))).textDirection, TextDirection.rtl);
  });

  testWidgets('the first save reloads the brand profile and keeps the form, Saved, and later typing', (tester) async {
    final repo = CountedBrandProfileRepository();
    await pumpBrand(tester, repo);
    expect(repo.gets, 1);

    await tester.enterText(find.byKey(const ValueKey('brand-description')), 'We bake bread');
    await tester.tap(find.byKey(const ValueKey('brand-save')));
    await tester.pumpAndSettle();

    expect(repo.puts.single['description'], 'We bake bread');
    expect(repo.gets, 2);
    expect(find.text('Saved.'), findsOneWidget);
    expect(tester.widget<TextField>(find.byKey(const ValueKey('brand-description'))).controller!.text, 'We bake bread');

    await tester.enterText(find.byKey(const ValueKey('brand-description')), 'We bake bread daily');
    await tester.pump();
    expect(
      tester.widget<TextField>(find.byKey(const ValueKey('brand-description'))).controller!.text,
      'We bake bread daily',
    );
    expect(find.text('Saved.'), findsNothing);
  });

  testWidgets('a failed reload after a save keeps the form', (tester) async {
    final repo = CountedBrandProfileRepository();
    await pumpBrand(tester, repo);

    await tester.enterText(find.byKey(const ValueKey('brand-description')), 'We bake bread');
    repo.getError = const ApiError(500, 'internal');
    await tester.tap(find.byKey(const ValueKey('brand-save')));
    await tester.pumpAndSettle();

    expect(repo.puts, hasLength(1));
    expect(find.text('Saved.'), findsOneWidget);
    expect(find.byKey(const ValueKey('load-error-retry')), findsNothing);
    expect(tester.widget<TextField>(find.byKey(const ValueKey('brand-description'))).controller!.text, 'We bake bread');
  });

  testWidgets('a save that finishes after leaving the screen still reloads the brand profile', (tester) async {
    final repo = CountedBrandProfileRepository();
    final gate = Completer<void>();
    repo.putGate = gate;
    final container = await pumpBrand(tester, repo);
    final sub = container.listen(brandProfileProvider, (_, _) {});
    addTearDown(sub.close);
    expect(repo.gets, 1);

    await tester.enterText(find.byKey(const ValueKey('brand-description')), 'We bake bread');
    await tester.tap(find.byKey(const ValueKey('brand-save')));
    await tester.pump();
    expect(repo.puts, isEmpty);

    GoRouter.of(tester.element(find.byType(ShellScreen))).go('/home');
    await tester.pumpAndSettle();
    expect(find.byType(BrandProfileScreen), findsNothing);

    gate.complete();
    await tester.pumpAndSettle();
    expect(repo.puts, hasLength(1));
    expect(repo.gets, 2);
    expect(container.read(brandProfileProvider).value?.description, 'We bake bread');
  });

  testWidgets('after a workspace switch whose load is slow, the first workspace brand is never shown', (tester) async {
    final gate = Completer<void>();
    final repo = CountedBrandProfileRepository(fakeBrandProfile(description: 'Own brand', id: 'b1'));
    final container = await pumpBrand(
      tester,
      repo,
      workspaces: [delegatedWorkspace('ownerX', name: 'Owner', level: 'view')],
    );
    expect(find.text('Own brand'), findsOneWidget);

    repo.profile = fakeBrandProfile(description: 'Other brand', id: 'b2');
    repo.getGate = gate;
    container.read(activeWorkspaceOwnerIdProvider.notifier).switchTo('ownerX');
    await tester.pump();
    await tester.pump();

    expect(find.text('Own brand'), findsNothing);
    expect(find.text('Other brand'), findsNothing);
    expect(find.byType(CircularProgressIndicator), findsOneWidget);

    gate.complete();
    await tester.pumpAndSettle();
    expect(find.text('Other brand'), findsOneWidget);
    expect(find.text('Own brand'), findsNothing);
  });

  testWidgets('after a workspace switch whose load fails, the first workspace brand is never shown', (tester) async {
    final repo = CountedBrandProfileRepository(fakeBrandProfile(description: 'Own brand', id: 'b1'));
    final container = await pumpBrand(
      tester,
      repo,
      workspaces: [delegatedWorkspace('ownerX', name: 'Owner', level: 'view')],
    );
    expect(find.text('Own brand'), findsOneWidget);

    repo.getError = const ApiError(500, 'internal');
    container.read(activeWorkspaceOwnerIdProvider.notifier).switchTo('ownerX');
    await tester.pumpAndSettle();

    expect(find.text('Own brand'), findsNothing);
    expect(find.byKey(const ValueKey('load-error-retry')), findsOneWidget);
  });

  testWidgets('renders in RTL', (tester) async {
    final repo = FakeBrandProfileRepository(fakeBrandProfile(description: 'We bake bread', id: 'b1'));
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          brandProfileRepositoryProvider.overrideWithValue(repo),
          workspacesProvider.overrideWith((ref) async => [ownWorkspace()]),
        ],
        child: MaterialApp(
          locale: const Locale('en'),
          supportedLocales: AppLocalizations.supportedLocales,
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          theme: buildTheme(Brightness.light),
          home: const Directionality(textDirection: TextDirection.rtl, child: BrandProfileScreen()),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('brand-description')), findsOneWidget);
    expect(find.byKey(const ValueKey('brand-save')), findsOneWidget);
  });
}
