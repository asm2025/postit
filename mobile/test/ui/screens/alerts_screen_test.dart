import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:postit/data/http/api_error.dart';
import 'package:postit/data/http/etag.dart';
import 'package:postit/api/exports.dart';
import 'package:postit/data/notifications/notice.dart';
import 'package:postit/data/push/local_notifications_service.dart';
import 'package:postit/data/repositories/notifications_repository.dart';
import 'package:postit/data/repositories/preferences_repository.dart';
import 'package:postit/state/notifications.dart';
import 'package:postit/state/providers.dart';
import 'package:postit/state/push.dart';
import 'package:postit/state/workspace.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../helpers/fake_push.dart';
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
  Object? failWith;
  Completer<void>? markGate;
  String? unreadEtag;

  void add(Notice notice) => _notices = [notice, ..._notices];

  @override
  Future<NoticePage> list({int page = 1, int pageSize = 20}) async {
    if (failWith case final error?) throw error;
    final start = (page - 1) * pageSize;
    final slice = _notices.skip(start).take(pageSize).toList();
    return NoticePage(items: slice, total: _notices.length, page: page, pageSize: pageSize);
  }

  @override
  Future<Notice?> get(String id) async => _notices.where((n) => n.id == id).firstOrNull;

  @override
  Future<WithEtag<int>> unreadState() async => WithEtag(_notices.where((n) => n.readAt == null).length, unreadEtag);

  @override
  Future<int> unreadCount() async => (await unreadState()).data;

  @override
  Future<void> markRead({List<String>? ids, bool all = false}) async {
    markCalls.add(all ? 'all' : ids);
    if (failWith case final error?) throw error;
    await markGate?.future;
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
  LocalNotificationsGateway? notifications,
  PreferencesRepository? preferences,
  List<Override> overrides = const [],
}) async {
  final manager = await signedInManager();
  await pumpApp(
    tester,
    realUnread: true,
    workspaces: workspaces ?? [ownWorkspace(), delegatedWorkspace('ownerA', name: 'Ada')],
    localNotifications: notifications,
    preferences: preferences,
    overrides: [
      sessionManagerProvider.overrideWith((ref) async => manager),
      meProvider.overrideWith((ref) async => fakeMe(StatusDto.active, role: role)),
      notificationsRepositoryProvider.overrideWithValue(repo),
      ...overrides,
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

  Finder tab(String label) => find.descendant(of: find.byType(NavigationBar), matching: find.text(label));

  testWidgets('opening the tab again shows alerts that arrived meanwhile', (tester) async {
    final repo = _FakeNotifications([_notice('n1', 'user_pending')]);
    await _pumpAlerts(tester, repo);
    await tester.tap(tab('Home'));
    await tester.pumpAndSettle();
    repo.add(_notice('n2', 'user_pending'));
    await tester.tap(tab('Alerts'));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('notice-n2')), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('a rising unread count reloads the open list', (tester) async {
    final repo = _FakeNotifications([_notice('n1', 'user_pending')]);
    await _pumpAlerts(tester, repo);
    repo.add(_notice('n2', 'user_pending'));
    await tester.pump(const Duration(seconds: 61));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('notice-n2')), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('a failed first load can be retried', (tester) async {
    final repo = _FakeNotifications([_notice('n1', 'user_pending')])..failWith = const ApiError(0, 'network');
    await _pumpAlerts(tester, repo);
    expect(find.byKey(const ValueKey('notice-n1')), findsNothing);
    repo.failWith = null;
    await tester.tap(find.byKey(const ValueKey('load-error-retry')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('notice-n1')), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('a failed mark all read says so', (tester) async {
    final repo = _FakeNotifications([_notice('n1', 'user_pending')]);
    await _pumpAlerts(tester, repo);
    repo.failWith = const ApiError(0, 'network');
    await tester.tap(find.byKey(const ValueKey('alerts-mark-all')));
    await tester.pump();
    await tester.pump();
    expect(find.byType(SnackBar), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('a notice that opens another workspace still updates the badge', (tester) async {
    final repo = _FakeNotifications([_notice('n1', 'account_needs_reconnect', ownerId: 'ownerA')]);
    final gate = repo.markGate = Completer<void>();
    await _pumpAlerts(tester, repo);
    await tester.tap(find.byKey(const ValueKey('notice-n1')));
    for (var i = 0; i < 5; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    gate.complete();
    for (var i = 0; i < 5; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    final container = ProviderScope.containerOf(tester.element(find.byType(NavigationBar)));
    expect(container.read(activeWorkspaceOwnerIdProvider), 'ownerA');
    expect(container.read(unreadCountProvider).value, 0);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  test('new notices go on top of the pages already loaded, and paging goes on without repeats', () async {
    final repo = _FakeNotifications([for (var i = 0; i < 45; i++) _notice('n$i', 'user_pending')]);
    final c = ProviderContainer(
      retry: (retryCount, error) => null,
      overrides: [notificationsRepositoryProvider.overrideWithValue(repo)],
    );
    addTearDown(c.dispose);
    c.listen(notificationsProvider, (_, _) {});
    await c.read(notificationsProvider.future);
    final notifier = c.read(notificationsProvider.notifier);
    List<String> ids() => [for (final n in c.read(notificationsProvider).requireValue.items) n.id];

    await notifier.loadMore();
    expect(ids(), hasLength(40));
    repo.add(_notice('new', 'user_pending'));
    await notifier.loadNewest();
    expect(ids(), ['new', for (var i = 0; i < 40; i++) 'n$i']);
    await notifier.loadMore();
    expect(ids(), ['new', for (var i = 0; i < 45; i++) 'n$i']);
  });

  group('notifications-off card', () {
    Future<void> pumpWithPermission(
      WidgetTester tester,
      FakeLocalNotifications notifications, {
      bool setupPending = false,
    }) async {
      final repo = _FakeNotifications([_notice('n1', 'user_pending')]);
      final me = FakeMeRepository(fakePreferences('en-US', setupPending: setupPending));
      await _pumpAlerts(
        tester,
        repo,
        notifications: notifications,
        overrides: [meRepositoryProvider.overrideWithValue(me)],
      );
      for (var i = 0; i < 10; i++) {
        await tester.pump(const Duration(milliseconds: 10));
      }
    }

    testWidgets('is absent while notifications are allowed and never asks', (tester) async {
      final notifications = FakeLocalNotifications(granted: true, requestResult: true);
      await pumpWithPermission(tester, notifications);

      expect(find.byKey(const ValueKey('notifications-off-card')), findsNothing);
      expect(notifications.requestPermissionCalls, 0);
      await tester.pumpWidget(const SizedBox.shrink());
    });

    testWidgets('is absent until setup is finished and the prompt has been asked', (tester) async {
      final notifications = FakeLocalNotifications(granted: false, requestResult: false);
      await pumpWithPermission(tester, notifications, setupPending: true);

      expect(find.byKey(const ValueKey('notifications-off-card')), findsNothing);
      expect(notifications.requestPermissionCalls, 0);
      await tester.pumpWidget(const SizedBox.shrink());
    });

    testWidgets('appears after a refusal and leaves when notifications are turned on', (tester) async {
      final notifications = FakeLocalNotifications(granted: false, requestResult: false);
      await pumpWithPermission(tester, notifications);

      final card = find.byKey(const ValueKey('notifications-off-card'));
      expect(card, findsOneWidget);
      expect(find.text('Notifications are off'), findsOneWidget);
      expect(notifications.requestPermissionCalls, 1);
      expect(notifications.granted, isFalse);

      await tester.tap(find.widgetWithText(FilledButton, 'Turn on'));
      await tester.pumpAndSettle();
      expect(notifications.requestPermissionCalls, 2);
      expect(card, findsOneWidget);
      expect(
        find.text("Allow notifications for postit in your device's settings. In-app alerts still work."),
        findsOneWidget,
      );

      notifications.requestResult = true;
      await tester.tap(find.widgetWithText(FilledButton, 'Turn on'));
      await tester.pumpAndSettle();
      expect(card, findsNothing);
      expect(notifications.granted, isTrue);

      await tester.pumpWidget(const SizedBox.shrink());
    });

    testWidgets('Turn on button is at least 48px tall', (tester) async {
      final notifications = FakeLocalNotifications(granted: false, requestResult: false);
      await pumpWithPermission(tester, notifications);

      final button = find.widgetWithText(FilledButton, 'Turn on');
      expect(button, findsOneWidget);
      expect(tester.getSize(button).height, greaterThanOrEqualTo(48));

      await tester.pumpWidget(const SizedBox.shrink());
    });
  });

  group('ntfy hint', () {
    const fallback = PushState(mode: PushMode.pollingFallback, serverPushEnabled: true, hasDistributor: false);

    Future<void> pumpHint(
      WidgetTester tester, {
      required PushState push,
      MobilePlatform platform = MobilePlatform.android,
      PreferencesRepository? preferences,
      bool granted = true,
    }) async {
      final repo = _FakeNotifications([_notice('n1', 'user_pending')]);
      await _pumpAlerts(
        tester,
        repo,
        notifications: FakeLocalNotifications(granted: granted, requestResult: granted),
        preferences: preferences,
        overrides: [
          platformProvider.overrideWithValue(platform),
          pushControllerProvider.overrideWith(() => _FixedPush(push)),
        ],
      );
    }

    testWidgets('shows on Android in polling fallback with server push enabled and no distributor', (tester) async {
      await pumpHint(tester, push: fallback);

      final card = find.byKey(const ValueKey('ntfy-hint-card'));
      expect(card, findsOneWidget);
      expect(find.textContaining('ntfy'), findsOneWidget);
      final dismiss = find.byKey(const ValueKey('ntfy-hint-dismiss'));
      expect(dismiss, findsOneWidget);
      expect(find.widgetWithText(FilledButton, 'Got it'), findsOneWidget);
      expect(tester.getSize(dismiss).height, greaterThanOrEqualTo(48));

      await tester.pumpWidget(const SizedBox.shrink());
    });

    testWidgets('persists dismissal on tap and does not reappear', (tester) async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await PreferencesRepository.open();
      await pumpHint(tester, push: fallback, preferences: prefs);
      final card = find.byKey(const ValueKey('ntfy-hint-card'));
      expect(card, findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('ntfy-hint-dismiss')));
      await tester.pumpAndSettle();
      expect(card, findsNothing);
      expect(prefs.ntfyHintDismissed, isTrue);

      await tester.pumpWidget(const SizedBox.shrink());
      await pumpHint(tester, push: fallback, preferences: prefs);
      expect(card, findsNothing);
      await tester.pumpWidget(const SizedBox.shrink());
    });

    testWidgets('never shows on iOS', (tester) async {
      await pumpHint(tester, push: fallback, platform: MobilePlatform.ios);
      expect(find.byKey(const ValueKey('ntfy-hint-card')), findsNothing);
      await tester.pumpWidget(const SizedBox.shrink());
    });

    testWidgets('never shows when UnifiedPush is active', (tester) async {
      await pumpHint(
        tester,
        push: const PushState(
          mode: PushMode.unifiedPush,
          serverPushEnabled: true,
          hasDistributor: true,
          endpointId: 'ep-1',
        ),
      );
      expect(find.byKey(const ValueKey('ntfy-hint-card')), findsNothing);
      await tester.pumpWidget(const SizedBox.shrink());
    });

    testWidgets('never shows when server push is disabled', (tester) async {
      await pumpHint(
        tester,
        push: const PushState(mode: PushMode.pollingFallback, serverPushEnabled: false, hasDistributor: false),
      );
      expect(find.byKey(const ValueKey('ntfy-hint-card')), findsNothing);
      await tester.pumpWidget(const SizedBox.shrink());
    });

    testWidgets('never shows while a distributor is known', (tester) async {
      await pumpHint(
        tester,
        push: const PushState(mode: PushMode.pollingFallback, serverPushEnabled: true, hasDistributor: true),
      );
      expect(find.byKey(const ValueKey('ntfy-hint-card')), findsNothing);
      await tester.pumpWidget(const SizedBox.shrink());
    });

    testWidgets('never shows beside the notifications-off card', (tester) async {
      final repo = _FakeNotifications([_notice('n1', 'user_pending')]);
      final notifications = FakeLocalNotifications(granted: false, requestResult: false);
      final me = FakeMeRepository(fakePreferences('en-US'));
      await _pumpAlerts(
        tester,
        repo,
        notifications: notifications,
        overrides: [
          meRepositoryProvider.overrideWithValue(me),
          platformProvider.overrideWithValue(MobilePlatform.android),
          pushControllerProvider.overrideWith(() => _FixedPush(fallback)),
        ],
      );
      for (var i = 0; i < 10; i++) {
        await tester.pump(const Duration(milliseconds: 10));
      }
      expect(find.byKey(const ValueKey('notifications-off-card')), findsOneWidget);
      expect(find.byKey(const ValueKey('ntfy-hint-card')), findsNothing);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  });

  test('foreground polling stores the unread ETag and poll time', () async {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues({});
    final prefs = await PreferencesRepository.open();
    const etag = 'W/"1-0190a000-0000-7000-8000-000000000001"';
    final repo = _FakeNotifications([_notice('n1', 'user_pending')])..unreadEtag = etag;
    final now = DateTime.utc(2027, 1, 1, 12);
    final c = ProviderContainer(
      retry: (retryCount, error) => null,
      overrides: [
        notificationsRepositoryProvider.overrideWithValue(repo),
        preferencesProvider.overrideWithValue(prefs),
        clockProvider.overrideWithValue(() => now),
      ],
    );
    c.listen(unreadCountProvider, (_, _) {});
    expect(await c.read(unreadCountProvider.future), 1);
    expect(prefs.unreadPollEtag, etag);
    expect(prefs.foregroundPolledAt, now);
    c.dispose();
  });
}

class _FixedPush extends PushController {
  _FixedPush(this._fixed);
  final PushState _fixed;

  @override
  PushState build() => _fixed;
}
