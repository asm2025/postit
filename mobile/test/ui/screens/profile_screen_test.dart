import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:postit/api/exports.dart';
import 'package:postit/data/auth/session_manager.dart';
import 'package:postit/data/repositories/me_repository.dart';
import 'package:postit/state/locale.dart';
import 'package:postit/state/providers.dart';
import 'package:postit/ui/screens/users_screen.dart';

import '../../helpers/fake_users.dart';
import '../../helpers/fakes.dart';
import '../../helpers/harness.dart';

class _FakeMe implements MeRepository {
  final deleted = <String>[];
  @override
  Future<MeDto> get() async => fakeMe(StatusDto.active);
  @override
  Future<PreferencesDto> updatePreferences(UpdatePreferences body) => throw UnimplementedError();

  @override
  Future<PreferencesDto> updateCalendarWeek(Map<String, Object?> body) => throw UnimplementedError();

  @override
  Future<void> delete(String displayName) async => deleted.add(displayName);
  @override
  Future<PreferencesDto> getPreferences() async => fakePreferences('en-US');
  final saved = <String>[];
  Object? failWith;
  @override
  Future<PreferencesDto> putPreferences(String locale) async {
    saved.add(locale);
    if (failWith case final error?) throw error;
    return fakePreferences(locale);
  }
}

/// A store whose clear waits until the test releases it, so sign-out stays in progress.
class _SlowClearStore extends MemoryStore {
  final release = Completer<void>();
  var clears = 0;

  @override
  Future<void> clear() async {
    clears++;
    await release.future;
    return super.clear();
  }
}

void main() {
  testWidgets('sign out cannot be started twice', (tester) async {
    final store = _SlowClearStore();
    final manager = SessionManager(client: FakeAuthClient(), store: store, revoke: (_) async {});
    await manager.signIn();
    await pumpApp(
      tester,
      overrides: [
        sessionManagerProvider.overrideWith((ref) async => manager),
        meProvider.overrideWith((ref) async => fakeMe(StatusDto.active)),
      ],
    );
    await tester.tap(find.text('Profile'));
    await tester.pumpAndSettle();
    final signOut = find.widgetWithText(OutlinedButton, 'Sign out');
    await tester.tap(signOut);
    await tester.pump();
    expect(tester.widget<OutlinedButton>(signOut).onPressed, isNull);
    await tester.tap(signOut, warnIfMissed: false);
    store.release.complete();
    await tester.pumpAndSettle();
    expect(store.clears, 1);
  });

  testWidgets('deleting the account needs the exact display name, then signs out', (tester) async {
    final client = FakeAuthClient();
    final manager = await signedInManager(client);
    final meRepo = _FakeMe();
    await pumpApp(
      tester,
      overrides: [
        sessionManagerProvider.overrideWith((ref) async => manager),
        meProvider.overrideWith((ref) async => fakeMe(StatusDto.active)),
        meRepositoryProvider.overrideWithValue(meRepo),
      ],
    );
    await tester.tap(find.text('Profile'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Delete my postit account'));
    await tester.pumpAndSettle();

    final confirm = find.widgetWithText(FilledButton, 'Delete account');
    await tester.enterText(find.byType(TextField), 'ada');
    await tester.pump();
    expect(tester.widget<FilledButton>(confirm).onPressed, isNull);

    await tester.enterText(find.byType(TextField), 'Ada');
    await tester.pump();
    await tester.tap(confirm);
    await tester.pumpAndSettle();
    expect(meRepo.deleted, ['Ada']);
    expect(client.endedSessions, ['id-signin']);
    expect(find.text('Sign in'), findsOneWidget);
  });

  testWidgets('sign out returns to sign-in', (tester) async {
    final manager = await signedInManager();
    await pumpApp(
      tester,
      overrides: [
        sessionManagerProvider.overrideWith((ref) async => manager),
        meProvider.overrideWith((ref) async => fakeMe(StatusDto.active)),
      ],
    );
    await tester.tap(find.text('Profile'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Sign out'));
    await tester.pumpAndSettle();
    expect(find.text('Sign in'), findsOneWidget);
  });

  testWidgets('admins see Users in Profile with the pending count and open it', (tester) async {
    final manager = await signedInManager();
    final users = FakeUsersRepository([fakeUser('p1', status: StatusDto.pending), fakeUser('a1')]);
    await pumpApp(
      tester,
      overrides: [
        sessionManagerProvider.overrideWith((ref) async => manager),
        meProvider.overrideWith((ref) async => fakeMe(StatusDto.active, role: RoleDto.admin)),
        usersRepositoryProvider.overrideWithValue(users),
      ],
    );
    await tester.tap(find.text('Profile'));
    await tester.pumpAndSettle();
    expect(find.text('Users'), findsOneWidget);
    expect(find.descendant(of: find.byType(Badge), matching: find.text('1')), findsOneWidget);
    await tester.tap(find.text('Users'));
    await tester.pumpAndSettle();
    expect(find.byType(UsersScreen), findsOneWidget);
  });

  testWidgets('members do not see Users in Profile', (tester) async {
    final manager = await signedInManager();
    await pumpApp(
      tester,
      overrides: [
        sessionManagerProvider.overrideWith((ref) async => manager),
        meProvider.overrideWith((ref) async => fakeMe(StatusDto.active)),
      ],
    );
    await tester.tap(find.text('Profile'));
    await tester.pumpAndSettle();
    expect(find.text('Users'), findsNothing);
  });

  testWidgets('shows no language switch while one language ships', (tester) async {
    final manager = await signedInManager();
    await pumpApp(
      tester,
      overrides: [
        sessionManagerProvider.overrideWith((ref) async => manager),
        meProvider.overrideWith((ref) async => fakeMe(StatusDto.active)),
      ],
    );
    await tester.tap(find.text('Profile'));
    await tester.pumpAndSettle();
    expect(find.byType(DropdownButton<AppLocale>), findsNothing);
    expect(find.text('LANGUAGE'), findsNothing);
  });
}
