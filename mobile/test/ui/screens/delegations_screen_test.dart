import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:postit/api/exports.dart';
import 'package:postit/data/repositories/delegations_repository.dart';
import 'package:postit/state/delegations.dart';
import 'package:postit/state/providers.dart';
import 'package:postit/state/workspace.dart';

import '../../helpers/fake_users.dart';
import '../../helpers/fake_workspaces.dart';
import '../../helpers/harness.dart';
import '../../helpers/isolates.dart';

Map<String, Object?> _delegationJson({
  String id = 'd1',
  String ownerId = 'o1',
  String ownerName = 'Olive Owner',
  String delegateId = 'u2',
  String delegateName = 'Dana Delegate',
  String level = 'edit',
  bool allAccounts = true,
  List<String> accountIds = const [],
  String? expiresAt,
}) => {
  'id': id,
  'owner': {'id': ownerId, 'display_name': ownerName, 'status': 'active'},
  'delegate': {'id': delegateId, 'display_name': delegateName, 'status': 'active'},
  'level': level,
  'all_accounts': allAccounts,
  'account_ids': accountIds,
  'expires_at': ?expiresAt,
  'created_at': '2026-11-01T10:00:00Z',
  'updated_at': '2026-11-01T10:00:00Z',
};

DelegationDto _delegation({
  String id = 'd1',
  String ownerId = 'o1',
  String ownerName = 'Olive Owner',
  String delegateName = 'Dana Delegate',
  String level = 'edit',
  bool allAccounts = true,
  List<String> accountIds = const [],
  String? expiresAt,
}) => DelegationDto.fromJson(
  _delegationJson(
    id: id,
    ownerId: ownerId,
    ownerName: ownerName,
    delegateName: delegateName,
    level: level,
    allAccounts: allAccounts,
    accountIds: accountIds,
    expiresAt: expiresAt,
  ),
);

Map<String, Object?> _page(List<DelegationDto> items) => {
  'data': [for (final d in items) d.toJson()],
  'total': items.length,
  'page': 1,
  'page_size': 20,
};

AccountDto _account(String id, String name) => AccountDto.fromJson({
  'id': id,
  'platform': 'p1',
  'display_name': name,
  'remote_account_id': 'remote-$id',
  'status': 'active',
  'test_account': false,
  'created_at': '2026-10-01T10:00:00Z',
  'updated_at': '2026-10-01T10:00:00Z',
});

class _FakeDelegations implements DelegationsRepository {
  _FakeDelegations({this.grantedItems = const [], this.receivedItems = const []});

  final List<DelegationDto> grantedItems;
  final List<DelegationDto> receivedItems;
  final lookups = <String>[];
  final grantCalls = <Map<String, Object?>>[];
  final changeCalls = <Map<String, Object?>>[];
  final revoked = <String>[];
  final left = <String>[];
  final pendingLookup = <String, LookupUserDto?>{};

  @override
  Future<PageDelegationDto> granted({int page = 1, int pageSize = 20}) async =>
      PageDelegationDto.fromJson(_page(grantedItems));

  @override
  Future<PageDelegationDto> received({int page = 1, int pageSize = 20}) async =>
      PageDelegationDto.fromJson(_page(receivedItems));

  @override
  Future<LookupUserDto?> lookup(String email) async {
    lookups.add(email);
    return pendingLookup.containsKey(email)
        ? pendingLookup[email]
        : email == 'dana@postit.test'
        ? LookupUserDto.fromJson({'id': 'u2', 'display_name': 'Dana Delegate'})
        : null;
  }

  @override
  Future<DelegationDto> grant({
    required String delegateId,
    required LevelDto level,
    List<String>? accountIds,
    DateTime? expiresAt,
  }) async {
    grantCalls.add({
      'delegate_id': delegateId,
      'level': level.toJson(),
      'account_ids': accountIds,
      'expires_at': expiresAt?.toUtc().toIso8601String(),
    });
    return _delegation(delegateName: 'Dana Delegate');
  }

  @override
  Future<DelegationDto> change(
    String id, {
    LevelDto? level,
    AccountLimitPatch accounts = const AccountLimitPatch.keep(),
    ExpiryPatch expiresAt = const ExpiryPatch.keep(),
  }) async {
    changeCalls.add({
      'id': id,
      'level': level?.toJson(),
      'accounts': accounts.toJsonPatch(),
      'expiry': expiresAt.toJsonPatch(),
    });
    return _delegation(id: id);
  }

  @override
  Future<void> revoke(String id) async => revoked.add(id);

  @override
  Future<void> leave(String id) async => left.add(id);
}

Future<ProviderContainer> _openDelegations(
  WidgetTester tester,
  _FakeDelegations repo, {
  String? activeOwner,
  String zone = 'UTC',
}) async {
  final manager = await signedInManager();
  await pumpApp(
    tester,
    zone: zone,
    workspaces: [
      ownWorkspace(),
      delegatedWorkspace('ownerA', name: 'Ada Owner'),
    ],
    overrides: [
      sessionManagerProvider.overrideWith((ref) async => manager),
      meProvider.overrideWith((ref) async => fakeMe(StatusDto.active)),
      delegationsRepositoryProvider.overrideWithValue(repo),
      delegationAccountsProvider.overrideWith((ref) async => [_account('a1', 'Shop'), _account('a2', 'Blog')]),
    ],
  );
  final container = ProviderScope.containerOf(tester.element(find.byType(NavigationBar)));
  if (activeOwner != null) {
    container.read(activeWorkspaceOwnerIdProvider.notifier).switchTo(activeOwner);
    await tester.pumpAndSettle();
  }
  await tester.tap(find.descendant(of: find.byType(NavigationBar), matching: find.text('Profile')));
  await tester.pumpAndSettle();
  await tester.ensureVisible(find.text('Delegations'));
  await tester.pumpAndSettle();
  await tester.tap(find.text('Delegations'));
  await tester.pumpAndSettle();
  return container;
}

void main() {
  testWidgets('own workspace shows Granted and Received tabs', (tester) async {
    final repo = _FakeDelegations(
      grantedItems: [_delegation(id: 'd1', delegateName: 'Dana Delegate')],
      receivedItems: [_delegation(id: 'd2', ownerName: 'Olive Owner', delegateName: 'Me')],
    );
    await _openDelegations(tester, repo);

    expect(find.text('Granted'), findsOneWidget);
    expect(find.text('Received'), findsOneWidget);
    expect(find.text('Dana Delegate'), findsOneWidget);

    await tester.tap(find.text('Received'));
    await tester.pumpAndSettle();
    expect(find.text('Olive Owner'), findsOneWidget);
    expect(find.text('Dana Delegate'), findsNothing);

    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('a delegated workspace shows Received only', (tester) async {
    final repo = _FakeDelegations(
      grantedItems: [_delegation(id: 'd1', delegateName: 'Dana Delegate')],
      receivedItems: [_delegation(id: 'd2', ownerName: 'Olive Owner', delegateName: 'Me')],
    );
    await _openDelegations(tester, repo, activeOwner: 'ownerA');

    expect(find.text('Granted'), findsNothing);
    expect(find.text('Received'), findsOneWidget);
    expect(find.text('Olive Owner'), findsOneWidget);
    expect(find.text('Dana Delegate'), findsNothing);

    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('lookup by exact email works and the account limit picker sends chosen accounts', (tester) async {
    final repo = _FakeDelegations();
    await _openDelegations(tester, repo);

    await tester.tap(find.byKey(const ValueKey('give-access')));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const ValueKey('delegation-email')), 'dana@postit.test');
    await tester.pump(const Duration(milliseconds: 500));
    await tester.pumpAndSettle();
    expect(repo.lookups, ['dana@postit.test']);
    expect(findIsolatedText('Found: Dana Delegate'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('grant-scope-only')));
    await tester.pumpAndSettle();
    expect(find.text('Shop'), findsOneWidget);
    await tester.ensureVisible(find.byKey(const ValueKey('account-a1')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('account-a1')));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.byKey(const ValueKey('delegation-submit')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('delegation-submit')));
    await tester.pumpAndSettle();

    expect(repo.grantCalls, hasLength(1));
    expect(repo.grantCalls.single['delegate_id'], 'u2');
    expect(repo.grantCalls.single['level'], 'view');
    expect(repo.grantCalls.single['account_ids'], ['a1']);

    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('revoking a grant asks for confirmation', (tester) async {
    final repo = _FakeDelegations(
      grantedItems: [_delegation(id: 'd1', delegateName: 'Dana Delegate')],
    );
    await _openDelegations(tester, repo);

    await tester.tap(find.byKey(const ValueKey('edit-d1')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('revoke-access')));
    await tester.pumpAndSettle();
    expect(find.text('Revoke access?'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('dialog-cancel')));
    await tester.pumpAndSettle();
    expect(repo.revoked, isEmpty);

    await tester.tap(find.byKey(const ValueKey('revoke-access')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('dialog-confirm')));
    await tester.pumpAndSettle();
    expect(repo.revoked, ['d1']);

    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('leaving a workspace asks for confirmation', (tester) async {
    final repo = _FakeDelegations(
      receivedItems: [_delegation(id: 'd2', ownerName: 'Olive Owner', delegateName: 'Me')],
    );
    await _openDelegations(tester, repo, activeOwner: 'ownerA');

    await tester.tap(find.byKey(const ValueKey('leave-d2')));
    await tester.pumpAndSettle();
    expect(find.text('Leave this workspace?'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('dialog-cancel')));
    await tester.pumpAndSettle();
    expect(repo.left, isEmpty);

    await tester.tap(find.byKey(const ValueKey('leave-d2')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('dialog-confirm')));
    await tester.pumpAndSettle();
    expect(repo.left, ['d2']);

    await tester.pumpWidget(const SizedBox.shrink());
  });
  testWidgets('editing keeps hidden account ids and compares expiry in the saved zone', (tester) async {
    final repo = _FakeDelegations(
      grantedItems: [
        _delegation(id: 'd1', allAccounts: false, accountIds: ['a1', 'hidden'], expiresAt: '2026-12-31T20:00:00Z'),
      ],
    );
    await _openDelegations(tester, repo, zone: 'Asia/Tokyo');

    expect(find.textContaining('Jan 1, 2027'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('edit-d1')));
    await tester.pumpAndSettle();
    expect(find.text('Jan 1, 2027'), findsOneWidget);

    await tester.ensureVisible(find.byKey(const ValueKey('account-a2')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('account-a2')));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.byKey(const ValueKey('delegation-submit')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('delegation-submit')));
    await tester.pumpAndSettle();

    expect(repo.changeCalls, hasLength(1));
    expect(repo.changeCalls.single['accounts'], {
      'account_ids': ['a1', 'a2', 'hidden'],
    });
    expect(repo.changeCalls.single['expiry'], const <String, Object?>{});
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('a newly picked expiry is the end of that day in the saved zone', (tester) async {
    final repo = _FakeDelegations(grantedItems: [_delegation(id: 'd1', expiresAt: null)]);
    await _openDelegations(tester, repo, zone: 'Asia/Tokyo');
    await tester.tap(find.byKey(const ValueKey('edit-d1')));
    await tester.pumpAndSettle();

    await tester.tap(find.widgetWithText(TextButton, 'Edit').last);
    await tester.pumpAndSettle();
    await tester.tap(find.text('10'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('OK'));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.byKey(const ValueKey('delegation-submit')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('delegation-submit')));
    await tester.pumpAndSettle();

    final expiry = repo.changeCalls.single['expiry'] as Map<String, Object?>;
    final set = DateTime.parse(expiry['expires_at']! as String);
    expect(set.hour, 14);
    expect(set.minute, 59);
    expect(set.isUtc, isTrue);
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
