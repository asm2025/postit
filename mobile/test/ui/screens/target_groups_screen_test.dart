import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:postit/data/http/api_error.dart';
import 'package:postit/api/exports.dart';
import 'package:postit/state/accounts.dart';
import 'package:postit/state/platforms.dart';
import 'package:postit/state/providers.dart';
import 'package:postit/state/target_groups.dart';
import 'package:postit/state/workspace.dart';
import 'package:postit/ui/screens/target_groups_screen.dart';

import '../../helpers/fake_accounts.dart';
import '../../helpers/fake_users.dart';
import '../../helpers/fake_workspaces.dart';
import '../../helpers/harness.dart';

TargetGroupDto _group(String id, String name, List<String> accountIds) =>
    TargetGroupDto.fromJson({'id': id, 'name': name, 'account_ids': accountIds, 'updated_at': '2026-11-20T10:00:00Z'});

void main() {
  Future<(FakeAccountsRepository, FakeTargetGroupsRepository)> pumpGroups(
    WidgetTester tester, {
    List<AccountDto>? accounts,
    List<TargetGroupDto>? groups,
    WorkspaceDto? workspace,
    String? activeOwner,
  }) async {
    final accountsRepo = FakeAccountsRepository(
      accounts ?? [fakeAccount('a1', name: 'Shop'), fakeAccount('a2', name: 'Blog')],
    );
    final groupsRepo = FakeTargetGroupsRepository(groups);
    final manager = await signedInManager();
    await pumpApp(
      tester,
      size: const Size(400, 1200),
      workspaces: workspace == null ? [ownWorkspace()] : [ownWorkspace(), workspace],
      overrides: [
        sessionManagerProvider.overrideWith((ref) async => manager),
        meProvider.overrideWith((ref) async => fakeMe(StatusDto.active)),
        accountsRepositoryProvider.overrideWithValue(accountsRepo),
        targetGroupsRepositoryProvider.overrideWithValue(groupsRepo),
        platformsRepositoryProvider.overrideWithValue(FakePlatformsRepository([fakePlatform()])),
      ],
    );
    final container = ProviderScope.containerOf(tester.element(find.byType(NavigationBar)));
    if (activeOwner != null) {
      container.read(activeWorkspaceOwnerIdProvider.notifier).switchTo(activeOwner);
      await tester.pumpAndSettle();
    }
    GoRouter.of(tester.element(find.byType(NavigationBar))).go('/profile/target-groups');
    await tester.pumpAndSettle();
    return (accountsRepo, groupsRepo);
  }

  testWidgets('accounts connected elsewhere show up on opening the page and on pulling to refresh', (tester) async {
    final (accounts, groups) = await pumpGroups(
      tester,
      groups: [
        _group('g1', 'Launch', ['a1']),
      ],
    );
    final router = GoRouter.of(tester.element(find.byType(NavigationBar)));
    router.go('/home');
    await tester.pumpAndSettle();
    router.go('/profile');
    await tester.pumpAndSettle();
    accounts.accounts.add(fakeAccount('a8', name: 'Newsletter'));
    groups.groups.add(_group('g2', 'Email', ['a8']));
    router.go('/profile/target-groups');
    await tester.pumpAndSettle();
    expect(find.text('Newsletter'), findsOneWidget);

    accounts.accounts.add(fakeAccount('a9', name: 'Podcast'));
    groups.groups.add(_group('g3', 'Audio', ['a9']));
    await tester.fling(find.text('Launch'), const Offset(0, 400), 1000);
    await tester.pumpAndSettle();
    expect(find.text('Podcast'), findsOneWidget);
  });

  testWidgets('owner creates, edits, and deletes target groups', (tester) async {
    final (_, groups) = await pumpGroups(
      tester,
      groups: [
        _group('g1', 'Launch', ['a1']),
      ],
    );
    expect(find.text('Launch'), findsOneWidget);
    expect(find.text('Shop'), findsOneWidget);
    expect(find.byKey(const ValueKey('group-new')), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('group-new')));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const ValueKey('group-name')), 'VIP');
    await tester.ensureVisible(find.byKey(const ValueKey('group-account-a2')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('group-account-a2')));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.byKey(const ValueKey('group-save')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('group-save')));
    await tester.pumpAndSettle();
    expect(groups.createCalls, [
      {
        'name': 'VIP',
        'account_ids': ['a2'],
      },
    ]);

    await tester.tap(find.byKey(const ValueKey('group-edit-g1')));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const ValueKey('group-name')), 'Launch week');
    await tester.ensureVisible(find.byKey(const ValueKey('group-save')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('group-save')));
    await tester.pumpAndSettle();
    expect(groups.replaceCalls.last, {
      'id': 'g1',
      'name': 'Launch week',
      'account_ids': ['a1'],
    });

    await tester.tap(find.byKey(const ValueKey('group-delete-g1')));
    await tester.pumpAndSettle();
    expect(find.text('Delete this group?'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('dialog-cancel')));
    await tester.pumpAndSettle();
    expect(groups.deleted, isEmpty);
    await tester.tap(find.byKey(const ValueKey('group-delete-g1')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('dialog-confirm')));
    await tester.pumpAndSettle();
    expect(groups.deleted, ['g1']);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('an edit delegate can edit but the picker only offers accounts in the limit', (tester) async {
    final (_, groups) = await pumpGroups(
      tester,
      groups: [
        _group('g1', 'Launch', ['a1']),
      ],
      workspace: delegatedWorkspace('ownerA', level: 'edit', allAccounts: false, accountIds: ['a1']),
      activeOwner: 'ownerA',
    );
    expect(find.text('Launch'), findsOneWidget);
    expect(find.byKey(const ValueKey('group-new')), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('group-new')));
    await tester.pumpAndSettle();
    expect(find.text('Shop'), findsWidgets);
    expect(find.byKey(const ValueKey('group-account-a1')), findsOneWidget);
    expect(find.byKey(const ValueKey('group-account-a2')), findsNothing);
    expect(find.text('Blog'), findsNothing);
    await tester.tap(find.byKey(const ValueKey('group-cancel')));
    await tester.pumpAndSettle();
    expect(groups.createCalls, isEmpty);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('a publish delegate can edit target groups', (tester) async {
    await pumpGroups(
      tester,
      workspace: delegatedWorkspace('ownerA', level: 'publish'),
      activeOwner: 'ownerA',
    );
    expect(find.byKey(const ValueKey('group-new')), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('a view delegate sees groups read-only', (tester) async {
    await pumpGroups(
      tester,
      groups: [
        _group('g1', 'Launch', ['a1']),
      ],
      workspace: delegatedWorkspace('ownerA', level: 'view'),
      activeOwner: 'ownerA',
    );
    expect(find.text('Launch'), findsOneWidget);
    expect(find.text('Shop'), findsOneWidget);
    expect(find.byKey(const ValueKey('group-new')), findsNothing);
    expect(find.byKey(const ValueKey('group-edit-g1')), findsNothing);
    expect(find.byKey(const ValueKey('group-delete-g1')), findsNothing);
    expect(find.byType(TargetGroupsScreen), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('groups cannot be edited until the accounts are loaded', (tester) async {
    final accounts = FakeAccountsRepository([fakeAccount('a1', name: 'Shop')])..failWith = const ApiError(0, 'network');
    final groups = FakeTargetGroupsRepository([
      _group('g1', 'Launch', ['a1']),
    ]);
    final manager = await signedInManager();
    await pumpApp(
      tester,
      size: const Size(400, 1200),
      workspaces: [ownWorkspace()],
      overrides: [
        sessionManagerProvider.overrideWith((ref) async => manager),
        meProvider.overrideWith((ref) async => fakeMe(StatusDto.active)),
        accountsRepositoryProvider.overrideWithValue(accounts),
        targetGroupsRepositoryProvider.overrideWithValue(groups),
        platformsRepositoryProvider.overrideWithValue(FakePlatformsRepository([fakePlatform()])),
      ],
    );
    GoRouter.of(tester.element(find.byType(NavigationBar))).go('/profile/target-groups');
    await tester.pumpAndSettle();
    bool enabled(String key) => tester.widget<ButtonStyleButton>(find.byKey(ValueKey(key))).onPressed != null;
    expect(enabled('group-new'), isFalse);
    expect(enabled('group-edit-g1'), isFalse);

    accounts.failWith = null;
    await tester.tap(find.byKey(const ValueKey('load-error-retry')));
    await tester.pumpAndSettle();
    expect(enabled('group-new'), isTrue);
    expect(enabled('group-edit-g1'), isTrue);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('saving keeps members the picker does not list, such as disconnected accounts', (tester) async {
    final (_, groups) = await pumpGroups(
      tester,
      groups: [
        _group('g1', 'Launch', ['a1', 'gone']),
      ],
    );
    await tester.tap(find.byKey(const ValueKey('group-edit-g1')));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const ValueKey('group-name')), 'Launch week');
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('group-save')));
    await tester.pumpAndSettle();
    expect(groups.replaceCalls.single['account_ids'], ['a1', 'gone']);
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
