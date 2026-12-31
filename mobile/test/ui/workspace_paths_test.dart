import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:postit/api/exports.dart';
import 'package:postit/state/providers.dart';
import 'package:postit/state/workspace.dart';
import 'package:postit/ui/screens/profile_screen.dart';
import 'package:postit/ui/screens/shell_screen.dart';
import 'package:postit/ui/screens/user_detail_screen.dart';
import 'package:postit/ui/screens/users_screen.dart';
import 'package:postit/ui/workspace_paths.dart';

import '../helpers/fake_users.dart';
import '../helpers/fake_workspaces.dart';
import '../helpers/harness.dart';

void main() {
  test('keepsOnSwitch lists the tab roots and workspace-independent list pages only', () {
    for (final path in [
      '/home',
      '/home/queue',
      '/home/history',
      '/calendar',
      '/compose',
      '/alerts',
      '/profile',
      '/profile/accounts',
      '/profile/media',
      '/profile/brand',
      '/profile/campaigns',
      '/profile/target-groups',
      '/profile/delegations',
      '/profile/preferences',
      '/profile/users',
      '/profile/ai',
      '/profile/contacts',
      '/profile/contacts/lists',
      '/profile/contacts/suppressions',
    ]) {
      expect(keepsOnSwitch(path), isTrue, reason: path);
    }
    for (final path in [
      '/profile/users/u1',
      '/profile/accounts/a1',
      '/profile/ai/new',
      '/profile/ai/p1',
      '/alerts/publish-jobs/j1',
      '/home/publish-jobs/j1',
      '/compose/p1',
      '/profile/usersxyz',
      '/profile/contacts/c1',
      '/other',
    ]) {
      expect(keepsOnSwitch(path), isFalse, reason: path);
    }
  });

  test('locationAfterSwitch keeps a page without its post or list filter, or goes home', () {
    expect(locationAfterSwitch(Uri.parse('/home/queue?post=p1')), '/home/queue');
    expect(locationAfterSwitch(Uri.parse('/profile/delegations?tab=received')), '/profile/delegations?tab=received');
    expect(locationAfterSwitch(Uri.parse('/profile/media')), '/profile/media');
    expect(locationAfterSwitch(Uri.parse('/home/publish-jobs/j1')), '/home');
    expect(locationAfterSwitch(Uri.parse('/compose/p1')), '/home');
    expect(locationAfterSwitch(Uri.parse('/profile/accounts/a1')), '/home');
    expect(locationAfterSwitch(Uri.parse('/profile/ai')), '/profile/ai');
    expect(locationAfterSwitch(Uri.parse('/profile/ai/new')), '/home');
    expect(locationAfterSwitch(Uri.parse('/profile/ai/p1')), '/home');
    expect(locationAfterSwitch(Uri.parse('/profile/contacts?list=l1')), '/profile/contacts');
    expect(locationAfterSwitch(Uri.parse('/profile/contacts?list=l1&post=p1')), '/profile/contacts');
    expect(locationAfterSwitch(Uri.parse('/profile/contacts/lists')), '/profile/contacts/lists');
    expect(locationAfterSwitch(Uri.parse('/profile/contacts/suppressions')), '/profile/contacts/suppressions');
    expect(locationAfterSwitch(Uri.parse('/profile/contacts/c1')), '/home');
  });

  String currentPath(WidgetTester tester) => GoRouter.of(tester.element(find.byType(ShellScreen))).state.uri.path;

  Future<void> pumpWorkspaceApp(WidgetTester tester) async {
    final manager = await signedInManager();
    final users = FakeUsersRepository([fakeUser('u2', name: 'Bob')]);
    await pumpApp(
      tester,
      workspaces: [
        ownWorkspace(),
        delegatedWorkspace('other', name: 'Other'),
      ],
      overrides: [
        sessionManagerProvider.overrideWith((ref) async => manager),
        meProvider.overrideWith((ref) async => fakeMe(StatusDto.active, role: RoleDto.admin)),
        usersRepositoryProvider.overrideWithValue(users),
      ],
    );
  }

  void switchWorkspace(WidgetTester tester, String owner) {
    final container = ProviderScope.containerOf(tester.element(find.byType(ShellScreen)));
    container.read(activeWorkspaceOwnerIdProvider.notifier).switchTo(owner);
  }

  testWidgets('a detail page left open in another tab is gone after a switch', (tester) async {
    await pumpWorkspaceApp(tester);
    await tester.tap(find.descendant(of: find.byType(NavigationBar), matching: find.text('Profile')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Users'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Bob'));
    await tester.pumpAndSettle();
    expect(find.byType(UserDetailScreen), findsOneWidget);
    expect(currentPath(tester), '/profile/users/u2');

    await tester.tap(find.descendant(of: find.byType(NavigationBar), matching: find.text('Home')));
    await tester.pumpAndSettle();
    switchWorkspace(tester, 'other');
    await tester.pumpAndSettle();
    expect(currentPath(tester), '/home');

    await tester.tap(find.descendant(of: find.byType(NavigationBar), matching: find.text('Profile')));
    await tester.pumpAndSettle();
    expect(find.byType(UserDetailScreen), findsNothing);
    expect(find.byType(ProfileScreen), findsOneWidget);
    expect(currentPath(tester), '/profile');
  });

  testWidgets('a kept page stays open after a switch', (tester) async {
    await pumpWorkspaceApp(tester);
    await tester.tap(find.descendant(of: find.byType(NavigationBar), matching: find.text('Profile')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Users'));
    await tester.pumpAndSettle();
    expect(currentPath(tester), '/profile/users');

    switchWorkspace(tester, 'other');
    await tester.pumpAndSettle();
    expect(currentPath(tester), '/profile/users');
    expect(find.byType(UsersScreen), findsOneWidget);
  });
}
