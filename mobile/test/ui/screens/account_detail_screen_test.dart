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
import 'package:postit/ui/screens/accounts_screen.dart';

import '../../helpers/fake_accounts.dart';
import '../../helpers/fake_users.dart';
import '../../helpers/fake_workspaces.dart';
import '../../helpers/harness.dart';

void main() {
  Future<(FakeAccountsRepository, ProviderContainer)> pumpDetail(
    WidgetTester tester, {
    WorkspaceDto? workspace,
    String? activeOwner,
    String accountId = 'a1',
    List<AccountDto>? accountList,
    WritingStyleDto? style,
    String zone = 'UTC',
  }) async {
    final accountsRepo = FakeAccountsRepository(accountList ?? [fakeAccount('a1', name: 'Shop')]);
    if (style != null) accountsRepo.styles[accountId] = style;
    final manager = await signedInManager();
    await pumpApp(
      tester,
      size: const Size(400, 1400),
      zone: zone,
      workspaces: workspace == null ? [ownWorkspace()] : [ownWorkspace(), workspace],
      overrides: [
        sessionManagerProvider.overrideWith((ref) async => manager),
        meProvider.overrideWith((ref) async => fakeMe(StatusDto.active)),
        accountsRepositoryProvider.overrideWithValue(accountsRepo),
        targetGroupsRepositoryProvider.overrideWithValue(FakeTargetGroupsRepository()),
        platformsRepositoryProvider.overrideWithValue(FakePlatformsRepository([fakePlatform()])),
      ],
    );
    final container = ProviderScope.containerOf(tester.element(find.byType(NavigationBar)));
    if (activeOwner != null) {
      container.read(activeWorkspaceOwnerIdProvider.notifier).switchTo(activeOwner);
      await tester.pumpAndSettle();
    }
    GoRouter.of(tester.element(find.byType(NavigationBar))).go('/profile/accounts/$accountId');
    await tester.pumpAndSettle();
    return (accountsRepo, container);
  }

  testWidgets('owner sees all controls, renames, toggles test, checks, saves style, and disconnects', (tester) async {
    final (repo, _) = await pumpDetail(
      tester,
      style: fakeWritingStyle(
        'a1',
        tone: 'Warm',
        emoji: EmojiUseDto.light,
        hashtags: HashtagUseDto.few,
        language: 'en-US',
        notes: 'Short',
      ),
    );

    for (final key in [
      'account-name-field',
      'account-name-save',
      'account-test-switch',
      'account-check-button',
      'account-disconnect-button',
      'style-tone',
      'style-save',
    ]) {
      await tester.ensureVisible(find.byKey(ValueKey(key)));
      await tester.pumpAndSettle();
      expect(find.byKey(ValueKey(key)), findsOneWidget, reason: key);
    }

    await tester.enterText(find.byKey(const ValueKey('account-name-field')), 'New name');
    await tester.pump();
    await tester.ensureVisible(find.byKey(const ValueKey('account-name-save')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('account-name-save')));
    await tester.pumpAndSettle();
    expect(repo.calls, contains('update a1 New name'));
    expect(find.text('New name'), findsWidgets);

    await tester.tap(find.byKey(const ValueKey('account-test-switch')));
    await tester.pumpAndSettle();
    expect(repo.calls, contains('update a1 true'));

    await tester.ensureVisible(find.byKey(const ValueKey('account-check-button')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('account-check-button')));
    await tester.pumpAndSettle();
    expect(repo.calls, contains('check a1'));

    await tester.ensureVisible(find.byKey(const ValueKey('style-tone')));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const ValueKey('style-tone')), 'Dry');
    await tester.ensureVisible(find.byKey(const ValueKey('style-save')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('style-save')));
    await tester.pumpAndSettle();
    expect(repo.savedStyles, hasLength(1));
    expect(repo.savedStyles.single.toJson()['tone'], 'Dry');
    expect(repo.savedStyles.single.toJson()['language'], 'en-US');

    await tester.ensureVisible(find.byKey(const ValueKey('account-disconnect-button')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('account-disconnect-button')));
    await tester.pumpAndSettle();
    expect(find.text('Disconnect this account?'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('dialog-cancel')));
    await tester.pumpAndSettle();
    expect(repo.calls, isNot(contains('disconnect a1')));

    await tester.tap(find.byKey(const ValueKey('account-disconnect-button')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('dialog-confirm')));
    await tester.pumpAndSettle();
    expect(repo.calls, contains('disconnect a1'));
    expect(find.byType(AccountsScreen), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('a right-to-left writing style field follows its content direction', (tester) async {
    await pumpDetail(tester, style: fakeWritingStyle('a1', tone: 'دافئ'));
    await tester.ensureVisible(find.byKey(const ValueKey('style-tone')));
    await tester.pumpAndSettle();
    expect(Directionality.of(tester.element(find.byKey(const ValueKey('style-tone')))), TextDirection.rtl);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('an edit delegate inside the limit edits writing style but sees no owner controls', (tester) async {
    final (repo, _) = await pumpDetail(
      tester,
      workspace: delegatedWorkspace('ownerA', level: 'edit', allAccounts: false, accountIds: ['a1']),
      activeOwner: 'ownerA',
      style: fakeWritingStyle('a1', tone: 'Warm'),
    );

    for (final key in [
      'account-name-field',
      'account-test-switch',
      'account-check-button',
      'account-disconnect-button',
    ]) {
      expect(find.byKey(ValueKey(key)), findsNothing, reason: key);
    }
    expect(find.byKey(const ValueKey('style-save')), findsOneWidget);
    final tone = tester.widget<EditableText>(
      find.descendant(of: find.byKey(const ValueKey('style-tone')), matching: find.byType(EditableText)),
    );
    expect(tone.readOnly, isFalse);
    await tester.enterText(find.byKey(const ValueKey('style-tone')), 'Dry');
    await tester.ensureVisible(find.byKey(const ValueKey('style-save')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('style-save')));
    await tester.pumpAndSettle();
    expect(repo.savedStyles.single.toJson()['tone'], 'Dry');
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('a view delegate sees read-only writing style and no owner controls', (tester) async {
    await pumpDetail(
      tester,
      workspace: delegatedWorkspace('ownerA', level: 'view'),
      activeOwner: 'ownerA',
      style: fakeWritingStyle('a1', tone: 'Warm'),
    );
    for (final key in [
      'account-name-field',
      'account-test-switch',
      'account-check-button',
      'account-disconnect-button',
      'style-save',
    ]) {
      expect(find.byKey(ValueKey(key)), findsNothing, reason: key);
    }
    final tone = tester.widget<EditableText>(
      find.descendant(of: find.byKey(const ValueKey('style-tone')), matching: find.byType(EditableText)),
    );
    expect(tone.readOnly, isTrue);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('an account outside a limited delegate limit is shown as not found', (tester) async {
    await pumpDetail(
      tester,
      workspace: delegatedWorkspace('ownerA', level: 'edit', allAccounts: false, accountIds: ['a1']),
      activeOwner: 'ownerA',
      accountId: 'a2',
      accountList: [fakeAccount('a1'), fakeAccount('a2')],
    );
    expect(find.text('Account not found'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });
  testWidgets('connected and checked dates show in the saved time zone', (tester) async {
    final account = AccountDto.fromJson({
      ...fakeAccount('a1').toJson(),
      'created_at': '2026-12-31T16:30:00Z',
      'last_checked_at': '2026-12-31T16:30:00Z',
    });
    await pumpDetail(tester, accountList: [account], zone: 'Asia/Tokyo');
    expect(find.text('Jan 1, 2027'), findsNWidgets(2));
    expect(find.text('Dec 31, 2026'), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('pulling down reloads the account and keeps unsaved style edits', (tester) async {
    final (repo, _) = await pumpDetail(
      tester,
      style: fakeWritingStyle('a1', tone: 'Warm', notes: 'Old'),
    );
    await tester.enterText(find.byKey(const ValueKey('style-tone')), 'My edit');
    await tester.pumpAndSettle();
    repo.accounts[0] = fakeAccount('a1', name: 'Renamed elsewhere');
    repo.styles['a1'] = fakeWritingStyle('a1', tone: 'Cold', notes: 'New');

    await tester.fling(find.text('Shop').first, const Offset(0, 400), 1200);
    await tester.pumpAndSettle();

    String field(String key) => tester.widget<TextField>(find.byKey(ValueKey(key))).controller!.text;
    expect(field('account-name-field'), 'Renamed elsewhere');
    expect(field('style-tone'), 'My edit');
    expect(field('style-notes'), 'New');
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
