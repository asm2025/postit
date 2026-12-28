import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:postit/data/http/api_error.dart';
import 'package:postit/state/accounts.dart';
import 'package:postit/state/workspace.dart';

import '../helpers/fake_accounts.dart';
import '../helpers/fake_workspaces.dart';

void main() {
  test('writingStyleProvider follows the workspace and its account limit', () async {
    final repo = FakeAccountsRepository([]);
    final c = ProviderContainer(
      retry: (retryCount, error) => null,
      overrides: [
        accountsRepositoryProvider.overrideWithValue(repo),
        workspacesProvider.overrideWith(
          (ref) async => [
            ownWorkspace(),
            delegatedWorkspace('ownerA', allAccounts: false, accountIds: ['acc1']),
          ],
        ),
      ],
    );
    addTearDown(c.dispose);
    final sub = c.listen(writingStyleProvider('acc1'), (previous, next) {});
    addTearDown(sub.close);

    await c.read(writingStyleProvider('acc1').future);
    expect(repo.calls.where((x) => x == 'style acc1'), hasLength(1));

    c.read(activeWorkspaceOwnerIdProvider.notifier).switchTo('ownerA');
    await Future<void>.delayed(Duration.zero);
    await expectLater(
      c.read(writingStyleProvider('acc2').future),
      throwsA(isA<ApiError>().having((e) => e.status, 'status', 404)),
    );
    expect(repo.calls, isNot(contains('style acc2')));
    expect(repo.calls.where((x) => x == 'style acc1'), hasLength(2));

    c.read(activeWorkspaceOwnerIdProvider.notifier).switchTo(null);
    await Future<void>.delayed(Duration.zero);
    expect(repo.calls.where((x) => x == 'style acc1'), hasLength(3));
  });
}
