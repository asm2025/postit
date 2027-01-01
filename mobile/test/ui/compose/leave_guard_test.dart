import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:postit/api/exports.dart';
import 'package:postit/data/auth/session_manager.dart';
import 'package:postit/data/http/etag.dart';
import 'package:postit/data/notifications/notice.dart';
import 'package:postit/data/repositories/delegations_repository.dart';
import 'package:postit/data/repositories/notifications_repository.dart';
import 'package:postit/state/composer_state.dart';
import 'package:postit/state/delegations.dart';
import 'package:postit/state/notifications.dart';
import 'package:postit/state/open_composer.dart';
import 'package:postit/state/providers.dart';
import 'package:postit/state/server.dart';
import 'package:postit/state/workspace.dart';
import 'package:postit/ui/screens/shell_screen.dart';

import '../../helpers/fake_users.dart';
import '../../helpers/fake_workspaces.dart';
import '../../helpers/harness.dart';
import '../../helpers/scripted_adapter.dart';

void _attachDirty(ProviderContainer container) {
  final open = container.read(openComposerProvider);
  open.attach('test-token', () => reduceComposer(emptyComposerState(), const SetBase({'text': 'unsaved'})));
}

class _FakeNotifications implements NotificationsRepository {
  _FakeNotifications(this._notices);
  final List<Notice> _notices;

  @override
  Future<NoticePage> list({int page = 1, int pageSize = 20}) async =>
      NoticePage(items: _notices, total: _notices.length, page: page, pageSize: pageSize);

  @override
  Future<Notice?> get(String id) async => _notices.where((n) => n.id == id).firstOrNull;

  @override
  Future<WithEtag<int>> unreadState() async => WithEtag(_notices.where((n) => n.readAt == null).length, null);

  @override
  Future<int> unreadCount() async => _notices.where((n) => n.readAt == null).length;

  @override
  Future<void> markRead({List<String>? ids, bool all = false}) async {}
}

Notice _notice(String id, String kind, {String? ownerId}) => Notice.fromJson({
  'id': id,
  'kind': kind,
  'severity': 'info',
  'created_at': '2026-11-20T10:00:00Z',
  'read_at': null,
  'owner_id': ownerId,
  'payload': {
    'account': {'account_id': 'acc1', 'account_name': 'Shop', 'platform': 'p1'},
    'delivery_id': 'del1',
    'job_id': 'job1',
    'post_id': 'post1',
  },
})!;

Map<String, Object?> _delegationJson() => {
  'id': 'd1',
  'owner': {'id': 'ownerA', 'display_name': 'Ada Owner', 'status': 'active'},
  'delegate': {'id': 'u1', 'display_name': 'Ada', 'status': 'active'},
  'level': 'edit',
  'all_accounts': true,
  'account_ids': <String>[],
  'created_at': '2026-11-01T10:00:00Z',
  'updated_at': '2026-11-01T10:00:00Z',
};

class _FakeDelegations implements DelegationsRepository {
  @override
  Future<PageDelegationDto> granted({int page = 1, int pageSize = 20}) async =>
      PageDelegationDto.fromJson({'data': <Object?>[], 'total': 0, 'page': 1, 'page_size': 20});

  @override
  Future<PageDelegationDto> received({int page = 1, int pageSize = 20}) async => PageDelegationDto.fromJson({
    'data': [_delegationJson()],
    'total': 1,
    'page': 1,
    'page_size': 20,
  });

  @override
  Future<LookupUserDto?> lookup(String email) async => null;

  @override
  Future<DelegationDto> grant({
    required String delegateId,
    required LevelDto level,
    List<String>? accountIds,
    DateTime? expiresAt,
  }) async => DelegationDto.fromJson(_delegationJson());

  @override
  Future<DelegationDto> change(
    String id, {
    LevelDto? level,
    AccountLimitPatch accounts = const AccountLimitPatch.keep(),
    ExpiryPatch expiresAt = const ExpiryPatch.keep(),
  }) async => DelegationDto.fromJson(_delegationJson());

  @override
  Future<void> revoke(String id) async {}

  @override
  Future<void> leave(String id) async {}
}

void main() {
  Future<(ProviderContainer, SessionManager)> pumpWorkspaceApp(
    WidgetTester tester, {
    List<WorkspaceDto>? workspaces,
    List<Override> extra = const [],
  }) async {
    final manager = await signedInManager();
    await pumpApp(
      tester,
      workspaces: workspaces ?? [ownWorkspace(name: 'Ada'), delegatedWorkspace('ownerA', name: 'Ada Owner')],
      overrides: [
        sessionManagerProvider.overrideWith((ref) async => manager),
        meProvider.overrideWith((ref) async => fakeMe(StatusDto.active)),
        ...extra,
      ],
    );
    final container = ProviderScope.containerOf(tester.element(find.byType(ShellScreen)));
    return (container, manager);
  }

  testWidgets('switching workspace from the Home switcher asks; Cancel changes nothing and Discard switches', (
    tester,
  ) async {
    final (container, _) = await pumpWorkspaceApp(tester);
    _attachDirty(container);

    Future<void> chooseDelegated() async {
      await tester.tap(find.byType(DropdownButton<String>));
      await tester.pumpAndSettle();
      await tester.tap(find.textContaining('Ada Owner').last);
      await tester.pumpAndSettle();
    }

    await chooseDelegated();
    expect(find.text('Discard unsaved changes?'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('dialog-cancel')));
    await tester.pumpAndSettle();
    expect(container.read(activeWorkspaceOwnerIdProvider), isNull);
    expect(container.read(openComposerProvider).isDirty, isTrue);

    await chooseDelegated();
    await tester.tap(find.byKey(const ValueKey('dialog-confirm')));
    await tester.pumpAndSettle();
    expect(container.read(activeWorkspaceOwnerIdProvider), 'ownerA');
    expect(container.read(openComposerProvider).isDirty, isFalse);
  });

  testWidgets('the workspace banner Back button asks before leaving', (tester) async {
    final (container, _) = await pumpWorkspaceApp(tester);
    container.read(activeWorkspaceOwnerIdProvider.notifier).switchTo('ownerA');
    await tester.pumpAndSettle();
    _attachDirty(container);

    await tester.tap(find.text('Return to my workspace'));
    await tester.pumpAndSettle();
    expect(find.text('Discard unsaved changes?'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('dialog-cancel')));
    await tester.pumpAndSettle();
    expect(container.read(activeWorkspaceOwnerIdProvider), 'ownerA');

    await tester.tap(find.text('Return to my workspace'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('dialog-confirm')));
    await tester.pumpAndSettle();
    expect(container.read(activeWorkspaceOwnerIdProvider), isNull);
  });

  testWidgets('tapping the New tab again asks, another tab does not, and a hidden composer still guards', (
    tester,
  ) async {
    final (container, _) = await pumpWorkspaceApp(tester);
    String path() => GoRouter.of(tester.element(find.byType(ShellScreen))).state.uri.path;
    final nav = find.byType(NavigationBar);

    _attachDirty(container);
    await tester.tap(find.descendant(of: nav, matching: find.text('New')));
    await tester.pumpAndSettle();
    expect(path(), '/compose');
    expect(find.text('Discard unsaved changes?'), findsNothing);

    await tester.tap(find.descendant(of: nav, matching: find.text('New')));
    await tester.pumpAndSettle();
    expect(find.text('Discard unsaved changes?'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('dialog-cancel')));
    await tester.pumpAndSettle();
    expect(path(), '/compose');
    expect(container.read(openComposerProvider).isDirty, isTrue);

    // Going to another tab does not ask, and the dirty composer in the hidden New tab still guards a switch.
    await tester.tap(find.descendant(of: nav, matching: find.text('Home')));
    await tester.pumpAndSettle();
    expect(path(), '/home');
    expect(find.text('Discard unsaved changes?'), findsNothing);

    await tester.tap(find.byType(DropdownButton<String>));
    await tester.pumpAndSettle();
    await tester.tap(find.textContaining('Ada Owner').last);
    await tester.pumpAndSettle();
    expect(find.text('Discard unsaved changes?'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('dialog-cancel')));
    await tester.pumpAndSettle();
    expect(container.read(activeWorkspaceOwnerIdProvider), isNull);
  });

  testWidgets('signing out from Profile asks first', (tester) async {
    final (container, manager) = await pumpWorkspaceApp(tester);
    _attachDirty(container);
    await tester.tap(find.descendant(of: find.byType(NavigationBar), matching: find.text('Profile')));
    await tester.pumpAndSettle();

    await tester.tap(find.widgetWithText(OutlinedButton, 'Sign out'));
    await tester.pumpAndSettle();
    expect(find.text('Discard unsaved changes?'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('dialog-cancel')));
    await tester.pumpAndSettle();
    expect(manager.state.value, const SessionState.signedIn());
    expect(container.read(openComposerProvider).isDirty, isTrue);

    await tester.tap(find.widgetWithText(OutlinedButton, 'Sign out'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('dialog-confirm')));
    await tester.pumpAndSettle();
    expect(manager.state.value, const SessionState.signedOut());
    expect(container.read(openComposerProvider).isDirty, isFalse);
  });

  testWidgets('switching server from the picker asks before leaving the composer', (tester) async {
    final adapter = ScriptedAdapter(
      (o) async => ScriptedAdapter.json(200, {
        'issuer': 'https://idp.new.test',
        'client_id': 'web',
        'android_client_id': 'android',
        'ios_client_id': null,
        'scopes': ['openid'],
      }),
    );
    final (container, manager) = await pumpWorkspaceApp(
      tester,
      extra: [
        serverProbeDioProvider.overrideWithValue(
          (url) => Dio(BaseOptions(baseUrl: url.toString()))..httpClientAdapter = adapter,
        ),
      ],
    );
    _attachDirty(container);
    await tester.tap(find.descendant(of: find.byType(NavigationBar), matching: find.text('Profile')));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('Change server'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Change server'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'https://new.test');
    await tester.tap(find.widgetWithText(FilledButton, 'Continue'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, 'Switch server'));
    await tester.pumpAndSettle();
    expect(find.text('Discard unsaved changes?'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('dialog-cancel')));
    await tester.pumpAndSettle();
    expect(manager.state.value, const SessionState.signedIn());
    expect(container.read(openComposerProvider).isDirty, isTrue);
  });

  testWidgets('tapping an alert of another workspace asks before switching', (tester) async {
    final (container, _) = await pumpWorkspaceApp(
      tester,
      extra: [
        notificationsRepositoryProvider.overrideWithValue(
          _FakeNotifications([_notice('n1', 'delivery_failed', ownerId: 'ownerA')]),
        ),
      ],
    );
    _attachDirty(container);
    await tester.tap(find.descendant(of: find.byType(NavigationBar), matching: find.text('Alerts')));
    await tester.pumpAndSettle();
    String path() => GoRouter.of(tester.element(find.byType(ShellScreen))).state.uri.path;

    await tester.tap(find.byKey(const ValueKey('notice-n1')));
    await tester.pumpAndSettle();
    expect(find.text('Discard unsaved changes?'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('dialog-cancel')));
    await tester.pumpAndSettle();
    expect(container.read(activeWorkspaceOwnerIdProvider), isNull);
    expect(path(), '/alerts');

    await tester.tap(find.byKey(const ValueKey('notice-n1')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('dialog-confirm')));
    await tester.pumpAndSettle();
    expect(container.read(activeWorkspaceOwnerIdProvider), 'ownerA');
    expect(path(), '/alerts/publish-jobs/job1');
  });

  testWidgets('Open workspace in Delegations asks first', (tester) async {
    final (container, _) = await pumpWorkspaceApp(
      tester,
      extra: [
        delegationsRepositoryProvider.overrideWithValue(_FakeDelegations()),
        delegationAccountsProvider.overrideWith((ref) async => const <AccountDto>[]),
      ],
    );
    _attachDirty(container);
    await tester.tap(find.descendant(of: find.byType(NavigationBar), matching: find.text('Profile')));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('Delegations'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Delegations'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Received'));
    await tester.pumpAndSettle();

    final open = find.byKey(const ValueKey('open-d1'));
    await tester.ensureVisible(open);
    await tester.tap(open);
    await tester.pumpAndSettle();
    expect(find.text('Discard unsaved changes?'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('dialog-cancel')));
    await tester.pumpAndSettle();
    expect(container.read(activeWorkspaceOwnerIdProvider), isNull);

    await tester.tap(open);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('dialog-confirm')));
    await tester.pumpAndSettle();
    expect(container.read(activeWorkspaceOwnerIdProvider), 'ownerA');
  });

  test('only the leave guard and the router navigate to /compose directly', () {
    final allowed = {
      'lib/ui/compose/leave_guard.dart',
      'lib/ui/router.dart',
      'lib/ui/screens/composer_screen.dart',
      'lib/state/composer.dart',
    };
    final pattern = RegExp(r'''\.(?:go|push|pushReplacement|replace)\s*\([^)]*['"]/compose''');
    final offenders = <String>[];
    for (final entry in Directory('lib').listSync(recursive: true).whereType<File>()) {
      if (!entry.path.endsWith('.dart')) continue;
      final path = entry.path.replaceAll('\\', '/');
      if (allowed.contains(path)) continue;
      if (pattern.hasMatch(entry.readAsStringSync())) offenders.add(path);
    }
    expect(offenders, isEmpty);
  });
}
