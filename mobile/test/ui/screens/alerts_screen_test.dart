import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:postit/api/exports.dart';
import 'package:postit/data/notifications/notice.dart';
import 'package:postit/data/repositories/notifications_repository.dart';
import 'package:postit/state/notifications.dart';
import 'package:postit/state/providers.dart';
import 'package:postit/state/workspace.dart';

import '../../helpers/fake_users.dart';
import '../../helpers/fake_workspaces.dart';
import '../../helpers/harness.dart';

const _label = {'account_id': 'acc1', 'account_name': 'Shop', 'platform': 'p1'};

Map<String, Object?> _payload(String kind) => switch (kind) {
  'delivery_failed' => {'account': _label, 'delivery_id': 'del1', 'job_id': 'job1', 'post_id': 'post1'},
  'user_pending' => {'user_id': 'user2'},
  'recurrence_skipped' => {'recurrence_id': 'rec1', 'post_id': 'post1', 'reason': 'job_active'},
  _ => {'account': _label},
};

Notice _notice(String id, String kind, {String? ownerId, String? readAt}) => Notice.fromJson({
  'id': id,
  'kind': kind,
  'severity': 'info',
  'created_at': '2026-11-20T10:00:00Z',
  'read_at': readAt,
  'owner_id': ownerId,
  'payload': _payload(kind),
})!;

class _FakeNotifications implements NotificationsRepository {
  _FakeNotifications(List<Notice> notices) : _notices = [...notices];

  List<Notice> _notices;
  final markCalls = <Object?>[];

  @override
  Future<NoticePage> list({int page = 1, int pageSize = 20}) async {
    final start = (page - 1) * pageSize;
    final slice = _notices.skip(start).take(pageSize).toList();
    return NoticePage(items: slice, total: _notices.length, page: page, pageSize: pageSize);
  }

  @override
  Future<Notice?> get(String id) async => _notices.where((n) => n.id == id).firstOrNull;

  @override
  Future<int> unreadCount() async => _notices.where((n) => n.readAt == null).length;

  @override
  Future<void> markRead({List<String>? ids, bool all = false}) async {
    markCalls.add(all ? 'all' : ids);
    final now = DateTime(2026, 11, 20, 11);
    _notices = [
      for (final n in _notices)
        if (n.readAt == null && (all || (ids?.contains(n.id) ?? false))) n.copyWith(readAt: now) else n,
    ];
  }
}

Future<void> _pumpAlerts(
  WidgetTester tester,
  _FakeNotifications repo, {
  List<WorkspaceDto>? workspaces,
  RoleDto role = RoleDto.admin,
  String? activeOwner,
  String? currentPath,
}) async {
  final manager = await signedInManager();
  await pumpApp(
    tester,
    realUnread: true,
    workspaces: workspaces ?? [ownWorkspace(), delegatedWorkspace('ownerA', name: 'Ada')],
    overrides: [
      sessionManagerProvider.overrideWith((ref) async => manager),
      meProvider.overrideWith((ref) async => fakeMe(StatusDto.active, role: role)),
      notificationsRepositoryProvider.overrideWithValue(repo),
    ],
  );
  final container = ProviderScope.containerOf(tester.element(find.byType(NavigationBar)));
  if (activeOwner != null) {
    container.read(activeWorkspaceOwnerIdProvider.notifier).switchTo(activeOwner);
    await tester.pumpAndSettle();
  }
  await tester.tap(find.descendant(of: find.byType(NavigationBar), matching: find.text('Alerts')));
  await tester.pumpAndSettle();
  if (currentPath != null) {
    final element = tester.element(find.byType(Scaffold).last);
    GoRouter.of(element).go(currentPath);
    await tester.pumpAndSettle();
  }
}

String _path(WidgetTester tester) {
  final element = tester.element(find.byType(Scaffold).last);
  return GoRouter.of(element).state.uri.toString();
}

void main() {
  testWidgets('tapping an owner-scoped notice switches workspace before navigating', (tester) async {
    final repo = _FakeNotifications([_notice('n1', 'delivery_failed', ownerId: 'ownerA')]);
    await _pumpAlerts(tester, repo);

    await tester.tap(find.byKey(const ValueKey('notice-n1')));
    await tester.pumpAndSettle();

    final container = ProviderScope.containerOf(tester.element(find.byType(NavigationBar)));
    expect(container.read(activeWorkspaceOwnerIdProvider), 'ownerA');
    expect(_path(tester), '/alerts/publish-jobs/job1');
    expect(repo.markCalls, [
      ['n1'],
    ]);

    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('tapping a self-scoped notice never switches workspace', (tester) async {
    final repo = _FakeNotifications([_notice('n1', 'user_pending')]);
    await _pumpAlerts(tester, repo, activeOwner: 'ownerA');

    await tester.tap(find.byKey(const ValueKey('notice-n1')));
    await tester.pumpAndSettle();

    final container = ProviderScope.containerOf(tester.element(find.byType(Scaffold).last));
    expect(container.read(activeWorkspaceOwnerIdProvider), 'ownerA');
    expect(Uri.parse(_path(tester)).path, '/profile/users');

    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('tapping a notice with no link only marks it read', (tester) async {
    final repo = _FakeNotifications([_notice('n1', 'recurrence_skipped', ownerId: 'ownerA')]);
    await _pumpAlerts(tester, repo);

    await tester.tap(find.byKey(const ValueKey('notice-n1')));
    await tester.pumpAndSettle();

    final container = ProviderScope.containerOf(tester.element(find.byType(NavigationBar)));
    expect(repo.markCalls, [
      ['n1'],
    ]);
    expect(container.read(activeWorkspaceOwnerIdProvider), isNull);
    expect(Uri.parse(_path(tester)).path, '/alerts');
    expect(repo._notices.single.readAt, isNotNull);

    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('the unread badge updates on mark read and clears on mark all read', (tester) async {
    final repo = _FakeNotifications([_notice('n1', 'recurrence_skipped'), _notice('n2', 'recurrence_skipped')]);
    await _pumpAlerts(tester, repo);

    final nav = find.byType(NavigationBar);
    expect(
      find.descendant(
        of: nav,
        matching: find.descendant(of: find.byType(Badge), matching: find.text('2')),
      ),
      findsOneWidget,
    );

    await tester.tap(find.byKey(const ValueKey('notice-n1')));
    await tester.pumpAndSettle();
    expect(
      find.descendant(
        of: nav,
        matching: find.descendant(of: find.byType(Badge), matching: find.text('1')),
      ),
      findsOneWidget,
    );

    await tester.tap(find.byKey(const ValueKey('alerts-mark-all')));
    await tester.pumpAndSettle();
    expect(repo.markCalls.last, 'all');
    expect(
      find.descendant(
        of: nav,
        matching: find.descendant(of: find.byType(Badge), matching: find.text('1')),
      ),
      findsNothing,
    );
    expect(repo._notices.every((n) => n.readAt != null), isTrue);

    await tester.pumpWidget(const SizedBox.shrink());
  });
}
