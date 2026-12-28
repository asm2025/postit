import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:postit/api/exports.dart';
import 'package:postit/state/accounts.dart';
import 'package:postit/state/platforms.dart';
import 'package:postit/state/providers.dart';
import 'package:postit/state/target_groups.dart';
import 'package:postit/state/workspace.dart';
import 'package:postit/ui/labels.dart';
import 'package:postit/ui/screens/accounts_screen.dart';
import 'package:postit/ui/screens/account_detail_screen.dart';
import 'package:postit/ui/screens/target_groups_screen.dart';
import 'package:postit/ui/widgets/status_badge.dart';
import 'package:postit/ui/widgets/workspace_banner.dart';

import '../../helpers/fake_accounts.dart';
import '../../helpers/fake_users.dart';
import '../../helpers/fake_workspaces.dart';
import '../../helpers/harness.dart';

void main() {
  Future<ProviderContainer> pumpAccounts(
    WidgetTester tester, {
    required List<AccountDto> accounts,
    WorkspaceDto? workspace,
    String? activeOwner,
  }) async {
    final manager = await signedInManager();
    final workspaces = workspace == null ? [ownWorkspace()] : [ownWorkspace(), workspace];
    await pumpApp(
      tester,
      workspaces: workspaces,
      overrides: [
        sessionManagerProvider.overrideWith((ref) async => manager),
        meProvider.overrideWith((ref) async => fakeMe(StatusDto.active)),
        accountsRepositoryProvider.overrideWithValue(FakeAccountsRepository(accounts)),
        targetGroupsRepositoryProvider.overrideWithValue(FakeTargetGroupsRepository()),
        platformsRepositoryProvider.overrideWithValue(FakePlatformsRepository([fakePlatform()])),
      ],
    );
    final container = ProviderScope.containerOf(tester.element(find.byType(NavigationBar)));
    if (activeOwner != null) {
      container.read(activeWorkspaceOwnerIdProvider.notifier).switchTo(activeOwner);
      await tester.pumpAndSettle();
    }
    return container;
  }

  Future<void> openAccounts(WidgetTester tester) async {
    GoRouter.of(tester.element(find.byType(NavigationBar))).go('/profile/accounts');
    await tester.pumpAndSettle();
  }

  test('accountStatusTone maps every status', () {
    expect(accountStatusTone(AccountStatusDto.active), PostitStatusTone.success);
    expect(accountStatusTone(AccountStatusDto.needsReconnect), PostitStatusTone.warning);
    expect(accountStatusTone(AccountStatusDto.revoked), PostitStatusTone.warning);
    expect(accountStatusTone(AccountStatusDto.disconnected), PostitStatusTone.muted);
    expect(accountStatusTone(const AccountStatusDtoUnknown('paused')), PostitStatusTone.muted);
  });

  testWidgets('owner sees Connect and every account status has its badge and tone', (tester) async {
    final accounts = [
      fakeAccount('a1', name: 'Active one', status: AccountStatusDto.active),
      fakeAccount('a2', name: 'Reconnect one', status: AccountStatusDto.needsReconnect),
      fakeAccount('a3', name: 'Revoked one', status: AccountStatusDto.revoked),
      fakeAccount('a4', name: 'Disconnected one', status: AccountStatusDto.disconnected),
      fakeAccount('a5', name: 'Paused one', status: const AccountStatusDtoUnknown('paused')),
    ];
    await pumpAccounts(tester, accounts: accounts);
    await openAccounts(tester);

    expect(find.byKey(const ValueKey('accounts-connect')), findsOneWidget);
    expect(find.text('Connect an account'), findsOneWidget);
    expect(find.byKey(const ValueKey('accounts-groups')), findsOneWidget);
    expect(find.text('Social One'), findsWidgets);

    final badges = tester.widgetList<StatusBadge>(find.byType(StatusBadge)).toList();
    expect(badges.map((b) => b.tone).toList(), [
      PostitStatusTone.success,
      PostitStatusTone.warning,
      PostitStatusTone.warning,
      PostitStatusTone.muted,
      PostitStatusTone.muted,
    ]);
    for (final label in ['Active', 'Needs reconnecting', 'Revoked', 'Disconnected', 'Unknown status']) {
      expect(find.text(label), findsOneWidget, reason: label);
    }
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('delegates with view, edit limited, and publish access see the right accounts and no Connect', (
    tester,
  ) async {
    for (final (level, allAccounts, accountIds, visible) in [
      ('view', true, <String>[], ['a1', 'a2']),
      ('edit', false, ['a1'], ['a1']),
      ('publish', true, <String>[], ['a1', 'a2']),
    ]) {
      await pumpAccounts(
        tester,
        accounts: [
          fakeAccount('a1', name: 'Shop'),
          fakeAccount('a2', name: 'Blog'),
        ],
        workspace: delegatedWorkspace(
          'ownerA',
          name: 'Ada Owner',
          level: level,
          allAccounts: allAccounts,
          accountIds: accountIds,
        ),
        activeOwner: 'ownerA',
      );
      await openAccounts(tester);

      expect(find.byKey(const ValueKey('accounts-connect')), findsNothing, reason: level);
      expect(find.text('Shop'), findsOneWidget, reason: level);
      expect(find.text('Blog'), visible.contains('a2') ? findsOneWidget : findsNothing, reason: level);
      expect(find.byType(WorkspaceBanner), findsOneWidget, reason: level);
      expect(find.byType(NavigationBar), findsOneWidget, reason: level);
      await tester.pumpWidget(const SizedBox.shrink());
    }
  });

  testWidgets('Profile links to Accounts and Target groups', (tester) async {
    await pumpAccounts(tester, accounts: [fakeAccount('a1', name: 'Shop')]);
    await tester.tap(find.descendant(of: find.byType(NavigationBar), matching: find.text('Profile')));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('Accounts'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Accounts'));
    await tester.pumpAndSettle();
    expect(find.byType(AccountsScreen), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('accounts-groups')));
    await tester.pumpAndSettle();
    expect(find.byType(TargetGroupsScreen), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('WorkspaceBanner and the tab bar stay on accounts, detail, and target groups', (tester) async {
    final accounts = FakeAccountsRepository([fakeAccount('a1', name: 'Shop')]);
    final groups = FakeTargetGroupsRepository();
    final manager = await signedInManager();
    await pumpApp(
      tester,
      workspaces: [
        ownWorkspace(),
        delegatedWorkspace('ownerA', name: 'Ada Owner', level: 'edit'),
      ],
      overrides: [
        sessionManagerProvider.overrideWith((ref) async => manager),
        meProvider.overrideWith((ref) async => fakeMe(StatusDto.active)),
        accountsRepositoryProvider.overrideWithValue(accounts),
        targetGroupsRepositoryProvider.overrideWithValue(groups),
        platformsRepositoryProvider.overrideWithValue(FakePlatformsRepository([fakePlatform()])),
      ],
    );
    final container = ProviderScope.containerOf(tester.element(find.byType(NavigationBar)));
    container.read(activeWorkspaceOwnerIdProvider.notifier).switchTo('ownerA');
    await tester.pumpAndSettle();

    for (final (path, screen) in [
      ('/profile/accounts', AccountsScreen),
      ('/profile/accounts/a1', AccountDetailScreen),
      ('/profile/target-groups', TargetGroupsScreen),
    ]) {
      GoRouter.of(tester.element(find.byType(NavigationBar))).go(path);
      await tester.pumpAndSettle();
      expect(find.byType(WorkspaceBanner), findsOneWidget, reason: path);
      expect(find.byType(NavigationBar), findsOneWidget, reason: path);
      expect(find.byType(screen), findsOneWidget, reason: path);
    }
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
