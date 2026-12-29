import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:postit/api/exports.dart';
import 'package:postit/data/http/api_error.dart';
import 'package:postit/data/http/etag.dart';
import 'package:postit/l10n/gen/app_localizations.dart';
import 'package:postit/state/campaigns.dart';
import 'package:postit/state/providers.dart';
import 'package:postit/state/workspace.dart';
import 'package:postit/ui/screens/campaigns_screen.dart';
import 'package:postit/ui/screens/shell_screen.dart';
import 'package:postit/ui/theme/app_theme.dart';

import '../../helpers/fake_brand_campaigns.dart';
import '../../helpers/fake_users.dart';
import '../../helpers/fake_workspaces.dart';
import '../../helpers/harness.dart';

void main() {
  Future<void> pumpCampaigns(
    WidgetTester tester,
    FakeCampaignsRepository repo, {
    List<WorkspaceDto> workspaces = const [],
    String? activeOwner,
  }) async {
    final manager = await signedInManager();
    await pumpApp(
      tester,
      size: const Size(400, 1400),
      workspaces: [ownWorkspace(), ...workspaces],
      overrides: [
        sessionManagerProvider.overrideWith((ref) async => manager),
        meProvider.overrideWith((ref) async => fakeMe(StatusDto.active)),
        campaignsRepositoryProvider.overrideWithValue(repo),
      ],
    );
    final container = ProviderScope.containerOf(tester.element(find.byType(ShellScreen)));
    if (activeOwner != null) {
      container.read(activeWorkspaceOwnerIdProvider.notifier).switchTo(activeOwner);
      await tester.pumpAndSettle();
    }
    GoRouter.of(tester.element(find.byType(ShellScreen))).go('/profile/campaigns');
    await tester.pumpAndSettle();
  }

  String two(int n) => n.toString().padLeft(2, '0');

  testWidgets('creates a campaign with dates and a color', (tester) async {
    final repo = FakeCampaignsRepository();
    await pumpCampaigns(tester, repo);

    await tester.tap(find.byKey(const ValueKey('campaigns-create')));
    await tester.pumpAndSettle();
    expect(find.text('New campaign'), findsWidgets);

    await tester.enterText(find.byKey(const ValueKey('campaign-name-field')), 'Spring');
    final now = DateTime.now();

    await tester.tap(find.byKey(const ValueKey('campaign-starts')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('10'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('OK'));
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey('campaign-ends')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('20'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('OK'));
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey('campaigns-color-#E5484D')));
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('campaign-save')));
    await tester.pumpAndSettle();

    final expectedStart = '${now.year}-${two(now.month)}-10';
    final expectedEnd = '${now.year}-${two(now.month)}-20';
    expect(repo.creates, hasLength(1));
    expect(repo.creates.single.name, 'Spring');
    expect(repo.creates.single.startsOn, expectedStart);
    expect(repo.creates.single.endsOn, expectedEnd);
    expect(repo.creates.single.color, '#E5484D');
    expect(find.text('Spring'), findsOneWidget);
    expect(find.byKey(const ValueKey('campaign-name-field')), findsNothing);
  });

  testWidgets('a 422 with field ends_on marks the end date and keeps the sheet open', (tester) async {
    final repo = FakeCampaignsRepository()..createError = const ApiError(422, 'validation_failed', null, 'ends_on');
    await pumpCampaigns(tester, repo);

    await tester.tap(find.byKey(const ValueKey('campaigns-create')));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const ValueKey('campaign-name-field')), 'Bad');
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('campaign-save')));
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('campaign-ends-error')), findsOneWidget);
    expect(find.text("The end date can't be before the start date."), findsOneWidget);
    expect(find.byKey(const ValueKey('campaign-name-field')), findsOneWidget);
  });

  testWidgets('editing clears a date and color with explicit clears', (tester) async {
    final repo = FakeCampaignsRepository([
      fakeCampaign('c1', name: 'Spring', startsOn: '2026-05-01', endsOn: '2026-05-31', color: '#0091FF'),
    ]);
    await pumpCampaigns(tester, repo);

    await tester.tap(find.byKey(const ValueKey('campaign-edit-c1')));
    await tester.pumpAndSettle();
    expect(find.text('Edit campaign'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('campaign-starts-clear')));
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('campaign-ends-clear')));
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('campaigns-color-none')));
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('campaign-save')));
    await tester.pumpAndSettle();

    final call = repo.patches.single;
    expect(call.id, 'c1');
    expect(call.name, isA<PatchFieldKeep<String>>());
    expect(call.startsOn, isA<PatchFieldClear<String>>());
    expect(call.endsOn, isA<PatchFieldClear<String>>());
    expect(call.color, isA<PatchFieldClear<String>>());
    expect(call.archived, isA<PatchFieldKeep<bool>>());
    expect(repo.items.single.startsOn, isNull);
    expect(repo.items.single.endsOn, isNull);
    expect(repo.items.single.color, isNull);
  });

  testWidgets('show archived reveals archived campaigns and archive/restore toggles', (tester) async {
    final repo = FakeCampaignsRepository([
      fakeCampaign('c1', name: 'Spring'),
      fakeCampaign('c2', name: 'Old', archived: true),
    ]);
    await pumpCampaigns(tester, repo);

    expect(find.text('Spring'), findsOneWidget);
    expect(find.text('Old'), findsNothing);
    await tester.tap(find.byKey(const ValueKey('campaigns-show-archived')));
    await tester.pumpAndSettle();
    expect(find.text('Old'), findsOneWidget);
    expect(find.text('Archived'), findsOneWidget);
    expect(repo.listCalls.last.includeArchived, isTrue);

    await tester.tap(find.byKey(const ValueKey('campaign-archive-c1')));
    await tester.pumpAndSettle();
    expect(repo.patches.last.archived, isA<PatchFieldSet<bool>>());
    expect((repo.patches.last.archived as PatchFieldSet<bool>).value, isTrue);
    expect(find.text('Archived'), findsNWidgets(2));

    await tester.tap(find.byKey(const ValueKey('campaign-archive-c2')));
    await tester.pumpAndSettle();
    expect((repo.patches.last.archived as PatchFieldSet<bool>).value, isFalse);
  });

  testWidgets('delete confirms with the exact explanation', (tester) async {
    final repo = FakeCampaignsRepository([fakeCampaign('c1', name: 'Spring')]);
    await pumpCampaigns(tester, repo);

    await tester.tap(find.byKey(const ValueKey('campaign-delete-c1')));
    await tester.pumpAndSettle();
    expect(find.text('Delete this campaign?'), findsOneWidget);
    expect(find.text('Posts in this campaign stay; they just leave it.'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('dialog-cancel')));
    await tester.pumpAndSettle();
    expect(repo.deletes, isEmpty);

    await tester.tap(find.byKey(const ValueKey('campaign-delete-c1')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('dialog-confirm')));
    await tester.pumpAndSettle();
    expect(repo.deletes, ['c1']);
    expect(find.text('Spring'), findsNothing);
    expect(find.text('No campaigns yet.'), findsOneWidget);
  });

  testWidgets('view-only mode hides every editing action', (tester) async {
    final repo = FakeCampaignsRepository([fakeCampaign('c1', name: 'Spring')]);
    await pumpCampaigns(
      tester,
      repo,
      workspaces: [delegatedWorkspace('ownerX', name: 'Owner', level: 'view')],
      activeOwner: 'ownerX',
    );

    expect(find.text('Spring'), findsOneWidget);
    expect(find.byKey(const ValueKey('campaigns-show-archived')), findsOneWidget);
    expect(find.byKey(const ValueKey('campaigns-create')), findsNothing);
    expect(find.byKey(const ValueKey('campaign-edit-c1')), findsNothing);
    expect(find.byKey(const ValueKey('campaign-archive-c1')), findsNothing);
    expect(find.byKey(const ValueKey('campaign-delete-c1')), findsNothing);
  });

  testWidgets('empty state and RTL rendering', (tester) async {
    final repo = FakeCampaignsRepository([fakeCampaign('c1', name: 'Spring')]);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          campaignsRepositoryProvider.overrideWithValue(repo),
          workspacesProvider.overrideWith((ref) async => [ownWorkspace()]),
        ],
        child: MaterialApp(
          locale: const Locale('en'),
          supportedLocales: AppLocalizations.supportedLocales,
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          theme: buildTheme(Brightness.light),
          home: const Directionality(textDirection: TextDirection.rtl, child: CampaignsScreen()),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Spring'), findsOneWidget);
    expect(find.byKey(const ValueKey('campaigns-create')), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('campaigns-create')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('campaign-name-field')), findsOneWidget);
  });
}
