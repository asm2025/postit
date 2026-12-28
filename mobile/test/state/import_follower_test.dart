import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:postit/api/exports.dart';
import 'package:postit/data/auth/session_manager.dart';
import 'package:postit/data/http/api_error.dart';
import 'package:postit/state/accounts.dart';
import 'package:postit/state/import_follower.dart';
import 'package:postit/state/providers.dart';
import 'package:postit/state/workspace.dart';

import '../helpers/fake_accounts.dart';
import '../helpers/fake_workspaces.dart';

AccountImportDto _import(String id, String status) => AccountImportDto.fromJson({
  'id': id,
  'platform': 'p1',
  'commit': true,
  'status': status,
  'rows_done': 0,
  'rows_total': 1,
  'last_row': 0,
  'last_line': 1,
  'counts': <String, int>{},
  'rows': <Object?>[],
});

void main() {
  // `testWidgets` for its fake clock; the container is disposed inside the test, before the
  // binding looks for timers left behind.
  (ProviderContainer, FakeAccountsRepository) setUpFollower() {
    final repo = FakeAccountsRepository([]);
    final c = ProviderContainer(
      retry: (retryCount, error) => null,
      overrides: [
        sessionStateProvider.overrideWithValue(const SessionState.signedIn()),
        workspacesProvider.overrideWith((ref) async => [ownWorkspace()]),
        accountsRepositoryProvider.overrideWithValue(repo),
      ],
    );
    return (c, repo);
  }

  testWidgets('a finished import closed later does not stop following a running one', (tester) async {
    final (c, repo) = setUpFollower();
    repo.currentImport = _import('a', 'processing');
    c.read(importFollowerProvider)
      ..follow(_import('a', 'processing'))
      ..follow(_import('b', 'completed'));
    await tester.pump(importPollInterval);
    await tester.pump(importPollInterval);
    expect(repo.importGetCalls, ['a', 'a']);
    c.dispose();
  });

  testWidgets('an import that is gone is not asked for again', (tester) async {
    final (c, repo) = setUpFollower();
    repo.importGetErrors.add(const ApiError(404, 'not_found'));
    c.read(importFollowerProvider).follow(_import('a', 'processing'));
    await tester.pump(importPollInterval);
    await tester.pump(importPollInterval);
    expect(repo.importGetCalls, ['a']);
    c.dispose();
  });
}
