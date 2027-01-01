import 'dart:async';
import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:postit/api/exports.dart';
import 'package:postit/data/auth/session_manager.dart';
import 'package:postit/data/http/api_error.dart';
import 'package:postit/data/http/etag.dart';
import 'package:postit/data/notifications/notice.dart';
import 'package:postit/data/push/push_payload.dart';
import 'package:postit/data/repositories/notifications_repository.dart';
import 'package:postit/data/repositories/preferences_repository.dart';
import 'package:postit/state/composer_state.dart';
import 'package:postit/state/notifications.dart';
import 'package:postit/state/open_composer.dart';
import 'package:postit/state/providers.dart';
import 'package:postit/state/workspace.dart';
import 'package:postit/ui/app.dart';
import 'package:postit/ui/router.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../helpers/fake_push.dart';
import '../../helpers/fake_users.dart';
import '../../helpers/fake_workspaces.dart';
import '../../helpers/harness.dart';
import '../../helpers/scripted_adapter.dart';

const _label = {'account_id': 'acc1', 'account_name': 'Shop', 'platform': 'p1'};

Map<String, Object?> _payload(String kind) => switch (kind) {
  'delivery_failed' => {'account': _label, 'delivery_id': 'del1', 'job_id': 'job1', 'post_id': 'post1'},
  'user_pending' => {'user_id': 'user2'},
  _ => {'account': _label},
};

Map<String, Object?> _noticeJson(String id, String kind, {String? ownerId}) => {
  'id': id,
  'kind': kind,
  'severity': 'info',
  'created_at': '2026-11-20T10:00:00Z',
  'read_at': null,
  'owner_id': ownerId,
  'payload': _payload(kind),
};

Notice _notice(String id, String kind, {String? ownerId}) => Notice.fromJson(_noticeJson(id, kind, ownerId: ownerId))!;

class _FakeNotificationsRepository implements NotificationsRepository {
  _FakeNotificationsRepository([List<Notice> notices = const []]) : _notices = [...notices];

  final List<Notice> _notices;
  final getCalls = <String>[];
  final markCalls = <Object?>[];
  int listCalls = 0;
  Object? getError;

  @override
  Future<NoticePage> list({int page = 1, int pageSize = 20}) async {
    listCalls++;
    return NoticePage(items: _notices, total: _notices.length, page: page, pageSize: pageSize);
  }

  @override
  Future<Notice?> get(String id) async {
    getCalls.add(id);
    if (getError case final error?) throw error;
    return _notices.where((n) => n.id == id).firstOrNull;
  }

  @override
  Future<WithEtag<int>> unreadState() async => const WithEtag(0, null);

  @override
  Future<int> unreadCount() async => 0;

  @override
  Future<void> markRead({List<String>? ids, bool all = false}) async {
    markCalls.add(all ? 'all' : ids);
  }
}

ProviderContainer _container(WidgetTester tester) => ProviderScope.containerOf(tester.element(find.byType(PostitApp)));

String _path(WidgetTester tester) => _container(tester).read(routerProvider).state.uri.toString();

Future<void> _flush(WidgetTester tester, [int turns = 15]) async {
  for (var i = 0; i < turns; i++) {
    await tester.pump(const Duration(milliseconds: 10));
  }
}

Future<ProviderContainer> _pumpApp(
  WidgetTester tester, {
  required _FakeNotificationsRepository repo,
  required FakeLocalNotifications local,
  List<WorkspaceDto> workspaces = const [],
  List<Override> overrides = const [],
  Completer<MeDto>? meGate,
  SessionManager? manager,
  PreferencesRepository? preferences,
  bool settle = true,
}) async {
  final m = manager ?? await signedInManager();
  await pumpApp(
    tester,
    settle: settle,
    workspaces: workspaces,
    preferences: preferences,
    localNotifications: local,
    overrides: [
      sessionManagerProvider.overrideWith((ref) async => m),
      meProvider.overrideWith((ref) async => meGate != null ? meGate.future : fakeMe(StatusDto.active)),
      notificationsRepositoryProvider.overrideWithValue(repo),
      ...overrides,
    ],
  );
  return _container(tester);
}

void main() {
  testWidgets('a cold-start tap waits for the shell and /me before opening Alerts', (tester) async {
    final repo = _FakeNotificationsRepository();
    final local = FakeLocalNotifications(launchPayload: encodeTapPayload(const OpenAlerts()));
    final meGate = Completer<MeDto>();
    await _pumpApp(tester, repo: repo, local: local, meGate: meGate, settle: false);
    await _flush(tester, 5);

    expect(_path(tester), isNot('/alerts'));
    expect(repo.listCalls, 0);

    meGate.complete(fakeMe(StatusDto.active));
    await tester.pumpAndSettle();
    await _flush(tester);

    expect(_path(tester), '/alerts');
    expect(repo.listCalls, greaterThanOrEqualTo(1));
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('a warm tap waits for the shell and /me before opening Alerts', (tester) async {
    final repo = _FakeNotificationsRepository();
    final local = FakeLocalNotifications();
    final meGate = Completer<MeDto>();
    await _pumpApp(tester, repo: repo, local: local, meGate: meGate, settle: false);
    await _flush(tester, 5);

    local.emitTap(encodeTapPayload(const OpenAlerts()));
    await _flush(tester, 5);
    expect(_path(tester), isNot('/alerts'));

    meGate.complete(fakeMe(StatusDto.active));
    await tester.pumpAndSettle();
    await _flush(tester);

    expect(_path(tester), '/alerts');
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('a tap held before sign-out is dropped', (tester) async {
    final repo = _FakeNotificationsRepository([_notice('n1', 'delivery_failed')]);
    final local = FakeLocalNotifications(launchPayload: encodeTapPayload(const OpenNotification('n1')));
    final meGate = Completer<MeDto>();
    final manager = await signedInManager();
    await _pumpApp(tester, repo: repo, local: local, meGate: meGate, manager: manager, settle: false);
    await _flush(tester, 5);

    await manager.signOut();
    meGate.complete(fakeMe(StatusDto.active));
    await tester.pumpAndSettle();
    await _flush(tester);

    expect(repo.getCalls, isEmpty);
    expect(_path(tester), '/sign-in');
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('a tap held across a server switch is dropped', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await PreferencesRepository.open();
    final repo = _FakeNotificationsRepository([_notice('n1', 'delivery_failed')]);
    final local = FakeLocalNotifications(launchPayload: encodeTapPayload(const OpenNotification('n1')));
    final meGate = Completer<MeDto>();
    await _pumpApp(tester, repo: repo, local: local, meGate: meGate, preferences: prefs, settle: false);
    await _flush(tester, 5);
    final container = _container(tester);

    await prefs.setServerUrl('https://other.test');
    container.invalidate(activeServerUrlProvider);
    await _flush(tester, 5);
    meGate.complete(fakeMe(StatusDto.active));
    await tester.pumpAndSettle();
    await _flush(tester);

    expect(repo.getCalls, isEmpty);
    expect(_path(tester), isNot('/alerts'));
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('OpenAlerts navigates to /alerts and reloads the list', (tester) async {
    final repo = _FakeNotificationsRepository([_notice('n1', 'user_pending')]);
    final local = FakeLocalNotifications();
    final container = await _pumpApp(tester, repo: repo, local: local);
    expect(_path(tester), '/home');
    await container.read(notificationsProvider.future);
    final before = repo.listCalls;
    expect(before, greaterThanOrEqualTo(1));

    local.emitTap(encodeTapPayload(const OpenAlerts()));
    await tester.pumpAndSettle();
    await _flush(tester);

    expect(_path(tester), '/alerts');
    expect(repo.listCalls, greaterThan(before));
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('OpenNotification fetches GET /notifications/{id}, marks it read, and navigates', (tester) async {
    final requests = <RequestOptions>[];
    final adapter = ScriptedAdapter((o) async {
      requests.add(o);
      if (o.method == 'GET' && o.path == '/api/v1/notifications/n1') {
        return ScriptedAdapter.json(200, _noticeJson('n1', 'delivery_failed'));
      }
      if (o.method == 'POST' && o.path == '/api/v1/notifications/read') {
        return ScriptedAdapter.json(200, {'updated': 1});
      }
      if (o.method == 'GET' && o.path == '/api/v1/me/preferences') {
        return ScriptedAdapter.json(200, fakePreferences('en-US').toJson());
      }
      return ScriptedAdapter.json(503, {'code': 'unavailable', 'status': 503});
    });
    final dio = Dio(BaseOptions(baseUrl: 'https://api.test'))..httpClientAdapter = adapter;
    final local = FakeLocalNotifications(launchPayload: encodeTapPayload(const OpenNotification('n1')));
    final manager = await signedInManager();
    await pumpApp(
      tester,
      localNotifications: local,
      overrides: [
        sessionManagerProvider.overrideWith((ref) async => manager),
        meProvider.overrideWith((ref) async => fakeMe(StatusDto.active)),
        apiDioProvider.overrideWithValue(dio),
      ],
    );
    await tester.pumpAndSettle();
    await _flush(tester, 25);

    final paths = requests.map((r) => '${r.method} ${r.path}').toList();
    expect(paths, contains('GET /api/v1/notifications/n1'));
    expect(paths, contains('POST /api/v1/notifications/read'));
    final mark = requests.firstWhere((r) => r.path == '/api/v1/notifications/read');
    final markBody = mark.data is String ? jsonDecode(mark.data as String) : mark.data;
    expect(markBody, {
      'ids': ['n1'],
    });
    expect(_path(tester), '/alerts/publish-jobs/job1');
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('an own-workspace account notice opens the account page', (tester) async {
    final repo = _FakeNotificationsRepository([_notice('n1', 'account_needs_reconnect')]);
    final local = FakeLocalNotifications(launchPayload: encodeTapPayload(const OpenNotification('n1')));
    await _pumpApp(tester, repo: repo, local: local);
    await tester.pumpAndSettle();
    await _flush(tester);

    expect(repo.getCalls, ['n1']);
    expect(repo.markCalls, [
      ['n1'],
    ]);
    expect(_path(tester), '/profile/accounts/acc1');
    expect(_container(tester).read(activeWorkspaceOwnerIdProvider), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('a notice of the own workspace while it is active navigates without switching', (tester) async {
    final repo = _FakeNotificationsRepository([_notice('n1', 'delivery_failed', ownerId: 'u1')]);
    final local = FakeLocalNotifications(launchPayload: encodeTapPayload(const OpenNotification('n1')));
    final container = await _pumpApp(tester, repo: repo, local: local);
    await tester.pumpAndSettle();
    await _flush(tester);

    expect(_path(tester), '/alerts/publish-jobs/job1');
    expect(container.read(activeWorkspaceOwnerIdProvider), isNull);
    expect(container.read(workspaceSwitchTargetProvider).location, isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('a delegated owner-scoped notice switches workspace and navigates', (tester) async {
    final repo = _FakeNotificationsRepository([_notice('n1', 'delivery_failed', ownerId: 'ownerA')]);
    final local = FakeLocalNotifications(launchPayload: encodeTapPayload(const OpenNotification('n1')));
    final container = await _pumpApp(
      tester,
      repo: repo,
      local: local,
      workspaces: [
        ownWorkspace(),
        delegatedWorkspace('ownerA', name: 'Ada', level: 'edit'),
      ],
    );
    await tester.pumpAndSettle();
    await _flush(tester);

    expect(container.read(activeWorkspaceOwnerIdProvider), 'ownerA');
    expect(_path(tester), '/alerts/publish-jobs/job1');
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('a workspace switch asks first when the composer has unsaved work and stays on no', (tester) async {
    final repo = _FakeNotificationsRepository([_notice('n1', 'delivery_failed', ownerId: 'ownerA')]);
    final local = FakeLocalNotifications(launchPayload: encodeTapPayload(const OpenNotification('n1')));
    final meGate = Completer<MeDto>();
    final container = await _pumpApp(
      tester,
      repo: repo,
      local: local,
      meGate: meGate,
      settle: false,
      workspaces: [
        ownWorkspace(),
        delegatedWorkspace('ownerA', name: 'Ada', level: 'edit'),
      ],
    );
    await _flush(tester, 5);
    container
        .read(openComposerProvider)
        .attach('test-token', () => reduceComposer(emptyComposerState(), const SetBase({'text': 'unsaved'})));

    meGate.complete(fakeMe(StatusDto.active));
    await tester.pumpAndSettle();
    await _flush(tester, 20);

    expect(find.byKey(const ValueKey('dialog-cancel')), findsOneWidget);
    expect(container.read(activeWorkspaceOwnerIdProvider), isNull);
    expect(_path(tester), isNot('/alerts/publish-jobs/job1'));

    await tester.tap(find.byKey(const ValueKey('dialog-cancel')));
    await tester.pumpAndSettle();
    await _flush(tester);

    expect(container.read(activeWorkspaceOwnerIdProvider), isNull);
    expect(_path(tester), isNot('/alerts/publish-jobs/job1'));
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('a missing notice falls back to /alerts without marking read', (tester) async {
    final repo = _FakeNotificationsRepository();
    final local = FakeLocalNotifications(launchPayload: encodeTapPayload(const OpenNotification('missing')));
    await _pumpApp(tester, repo: repo, local: local);
    await tester.pumpAndSettle();
    await _flush(tester);

    expect(repo.getCalls, ['missing']);
    expect(repo.markCalls, isEmpty);
    expect(_path(tester), '/alerts');
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('a get error falls back to /alerts', (tester) async {
    final repo = _FakeNotificationsRepository()..getError = const ApiError(500, 'internal');
    final local = FakeLocalNotifications(launchPayload: encodeTapPayload(const OpenNotification('n1')));
    await _pumpApp(tester, repo: repo, local: local);
    await tester.pumpAndSettle();
    await _flush(tester);

    expect(_path(tester), '/alerts');
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('an unknown notice kind falls back to /alerts', (tester) async {
    final repo = _FakeNotificationsRepository([_notice('n1', 'brand_new_kind')]);
    final local = FakeLocalNotifications(launchPayload: encodeTapPayload(const OpenNotification('n1')));
    await _pumpApp(tester, repo: repo, local: local);
    await tester.pumpAndSettle();
    await _flush(tester);

    expect(repo.getCalls, ['n1']);
    expect(repo.markCalls, [
      ['n1'],
    ]);
    expect(_path(tester), '/alerts');
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
