import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:postit/api/exports.dart';
import 'package:postit/state/accounts.dart';
import 'package:postit/state/delegations.dart';
import 'package:postit/state/target_groups.dart';
import 'package:postit/state/workspace.dart';

import '../helpers/fake_accounts.dart';
import '../helpers/fake_workspaces.dart';

Map<String, Object?> _slice(List<Object?> all, int page, int pageSize) => {
  'data': all.skip((page - 1) * pageSize).take(pageSize).toList(),
  'page': page,
  'page_size': pageSize,
  'total': all.length,
};

class _PagedAccounts extends FakeAccountsRepository {
  _PagedAccounts(super.accounts);

  @override
  Future<PageAccountDto> list({bool includeDisconnected = false, int page = 1, int pageSize = 20}) async =>
      PageAccountDto.fromJson(_slice([for (final a in accounts) a.toJson()], page, pageSize));
}

class _PagedGroups extends FakeTargetGroupsRepository {
  _PagedGroups(super.groups);

  @override
  Future<PageTargetGroupDto> list({int page = 1, int pageSize = 20}) async =>
      PageTargetGroupDto.fromJson(_slice([for (final g in groups) g.toJson()], page, pageSize));
}

void main() {
  test('accounts, the access picker, and target groups hold every page', () async {
    final c = ProviderContainer(
      retry: (retryCount, error) => null,
      overrides: [
        workspacesProvider.overrideWith((ref) async => [ownWorkspace()]),
        accountsRepositoryProvider.overrideWithValue(
          _PagedAccounts([for (var i = 0; i < 205; i++) fakeAccount('a$i')]),
        ),
        targetGroupsRepositoryProvider.overrideWithValue(
          _PagedGroups([
            for (var i = 0; i < 101; i++)
              TargetGroupDto.fromJson({
                'id': 'g$i',
                'name': 'G$i',
                'account_ids': <String>[],
                'updated_at': '2026-11-20T10:00:00Z',
              }),
          ]),
        ),
      ],
    );
    addTearDown(c.dispose);
    c
      ..listen(accountsProvider, (_, _) {})
      ..listen(delegationAccountsProvider, (_, _) {})
      ..listen(targetGroupsProvider, (_, _) {});
    expect((await c.read(accountsProvider.future)).items, hasLength(205));
    expect(await c.read(delegationAccountsProvider.future), hasLength(205));
    expect(await c.read(targetGroupsProvider.future), hasLength(101));
  });
}
