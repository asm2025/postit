import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:postit/api/exports.dart';
import 'package:postit/state/accounts.dart';
import 'package:postit/state/platforms.dart';
import 'package:postit/state/providers.dart';
import 'package:postit/state/target_groups.dart';
import 'package:postit/state/workspace.dart';
import 'package:postit/ui/screens/shell_screen.dart';
import 'package:postit/ui/widgets/target_picker_sheet.dart';

import '../../helpers/fake_accounts.dart';
import '../../helpers/fake_users.dart';
import '../../helpers/fake_workspaces.dart';
import '../../helpers/harness.dart';

TargetGroupDto _group(String id, String name, List<String> accounts) =>
    TargetGroupDto.fromJson({'id': id, 'name': name, 'account_ids': accounts, 'updated_at': '2026-12-01T10:00:00Z'});

void main() {
  testWidgets('a target group adds its visible active accounts and skips disabled rows', (tester) async {
    var selected = <String>[];
    final manager = await signedInManager();
    await pumpApp(
      tester,
      size: const Size(400, 1200),
      overrides: [
        sessionManagerProvider.overrideWith((ref) async => manager),
        meProvider.overrideWith((ref) async => fakeMe(StatusDto.active)),
        accountsRepositoryProvider.overrideWithValue(
          FakeAccountsRepository([
            fakeAccount('a1', name: 'Shop'),
            fakeAccount('a2', name: 'Blog'),
            fakeAccount('a3', name: 'Old', status: AccountStatusDto.needsReconnect),
          ]),
        ),
        targetGroupsRepositoryProvider.overrideWithValue(
          FakeTargetGroupsRepository([
            _group('g1', 'Team', ['a1', 'a2', 'a3']),
          ]),
        ),
        platformsRepositoryProvider.overrideWithValue(FakePlatformsRepository([fakePlatform()])),
      ],
    );
    final navigator = Navigator.of(tester.element(find.byType(ShellScreen)));
    navigator.push(
      MaterialPageRoute<void>(
        builder: (_) => Scaffold(
          body: TargetPickerSheet(selected: const [], onChanged: (next) => selected = [...next]),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Needs reconnecting'), findsOneWidget);
    final disabled = tester.widget<CheckboxListTile>(find.byKey(const ValueKey('target-account-a3')));
    expect(disabled.onChanged, isNull);

    await tester.tap(find.byKey(const ValueKey('target-group-g1')));
    await tester.pumpAndSettle();
    expect(selected, ['a1', 'a2']);

    await tester.tap(find.byKey(const ValueKey('target-account-a3')));
    await tester.pumpAndSettle();
    expect(selected, ['a1', 'a2']);
  });

  testWidgets('offers an account connected elsewhere since the accounts were loaded', (tester) async {
    final repo = FakeAccountsRepository([fakeAccount('a1', name: 'Shop')]);
    final manager = await signedInManager();
    await pumpApp(
      tester,
      size: const Size(400, 1200),
      overrides: [
        sessionManagerProvider.overrideWith((ref) async => manager),
        meProvider.overrideWith((ref) async => fakeMe(StatusDto.active)),
        accountsRepositoryProvider.overrideWithValue(repo),
        targetGroupsRepositoryProvider.overrideWithValue(FakeTargetGroupsRepository()),
        platformsRepositoryProvider.overrideWithValue(FakePlatformsRepository([fakePlatform()])),
      ],
    );
    repo.accounts.add(fakeAccount('a2', name: 'Newsletter'));
    unawaited(showTargetPickerSheet(tester.element(find.byType(ShellScreen)), selected: const []));
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('target-account-a1')), findsOneWidget);
    expect(find.byKey(const ValueKey('target-account-a2')), findsOneWidget);
  });

  testWidgets('account checkboxes keep selection order and toggle off', (tester) async {
    var selected = <String>[];
    final manager = await signedInManager();
    await pumpApp(
      tester,
      size: const Size(400, 1200),
      overrides: [
        sessionManagerProvider.overrideWith((ref) async => manager),
        meProvider.overrideWith((ref) async => fakeMe(StatusDto.active)),
        accountsRepositoryProvider.overrideWithValue(
          FakeAccountsRepository([fakeAccount('a1', name: 'Shop'), fakeAccount('a2', name: 'Blog')]),
        ),
        targetGroupsRepositoryProvider.overrideWithValue(FakeTargetGroupsRepository()),
        platformsRepositoryProvider.overrideWithValue(FakePlatformsRepository([fakePlatform()])),
      ],
    );
    final navigator = Navigator.of(tester.element(find.byType(ShellScreen)));
    navigator.push(
      MaterialPageRoute<void>(
        builder: (_) => Scaffold(
          body: TargetPickerSheet(selected: const [], onChanged: (next) => selected = [...next]),
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey('target-account-a2')));
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('target-account-a1')));
    await tester.pump();
    expect(selected, ['a2', 'a1']);

    await tester.tap(find.byKey(const ValueKey('target-account-a2')));
    await tester.pump();
    expect(selected, ['a1']);
  });

  testWidgets('a limited delegate sees only accounts inside the limit', (tester) async {
    final manager = await signedInManager();
    await pumpApp(
      tester,
      size: const Size(400, 1200),
      workspaces: [
        ownWorkspace(),
        delegatedWorkspace('ownerX', name: 'Owner', level: 'edit', allAccounts: false, accountIds: ['a1']),
      ],
      overrides: [
        sessionManagerProvider.overrideWith((ref) async => manager),
        meProvider.overrideWith((ref) async => fakeMe(StatusDto.active)),
        accountsRepositoryProvider.overrideWithValue(
          FakeAccountsRepository([fakeAccount('a1', name: 'Shop'), fakeAccount('a2', name: 'Blog')]),
        ),
        targetGroupsRepositoryProvider.overrideWithValue(
          FakeTargetGroupsRepository([
            _group('g1', 'Team', ['a1', 'a2']),
          ]),
        ),
        platformsRepositoryProvider.overrideWithValue(FakePlatformsRepository([fakePlatform()])),
      ],
    );
    final container = ProviderScope.containerOf(tester.element(find.byType(ShellScreen)));
    container.read(activeWorkspaceOwnerIdProvider.notifier).switchTo('ownerX');
    await tester.pumpAndSettle();

    var selected = <String>[];
    final navigator = Navigator.of(tester.element(find.byType(ShellScreen)));
    navigator.push(
      MaterialPageRoute<void>(
        builder: (_) => Scaffold(
          body: TargetPickerSheet(selected: const [], onChanged: (next) => selected = [...next]),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('target-account-a1')), findsOneWidget);
    expect(find.byKey(const ValueKey('target-account-a2')), findsNothing);
    await tester.tap(find.byKey(const ValueKey('target-group-g1')));
    await tester.pumpAndSettle();
    expect(selected, ['a1']);
  });
}
