import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:postit/api/exports.dart';
import 'package:postit/data/repositories/notifications_repository.dart';

import '../../helpers/scripted_adapter.dart';

const _label = {'account_id': 'acc1', 'account_name': 'Shop', 'platform': 'p1'};

Map<String, Object?> _payloadFor(NotificationKind kind) => switch (kind) {
  NotificationKind.deliveryDeadLettered ||
  NotificationKind.deliveryFailed ||
  NotificationKind.deliveryOutcomeUnknown ||
  NotificationKind.deliveryParked ||
  NotificationKind.smallerCopyQuestion ||
  NotificationKind.deliveryStale ||
  NotificationKind.deliveryPublished => {
    'account': _label,
    'delivery_id': 'del1',
    'job_id': 'job1',
    'post_id': 'post1',
  },
  NotificationKind.jobPartial => {'job_id': 'job1', 'post_id': 'post1', 'published': 2, 'failed': 1},
  NotificationKind.accountNeedsReconnect || NotificationKind.accountRevokedByPlatform => {'account': _label},
  NotificationKind.reconnectByPassed || NotificationKind.reconnectReminder => {
    'account': _label,
    'grant_id': 'grant1',
    'reconnect_by': '2026-12-01T00:00:00Z',
  },
  NotificationKind.recurrenceSkipped => {'recurrence_id': 'rec1', 'post_id': 'post1', 'reason': 'job_active'},
  NotificationKind.newComments => {'account': _label, 'count': 3},
  NotificationKind.delegationChanged => {'delegation_id': 'deleg1', 'event': 'granted', 'party_name': 'Olive Owner'},
  NotificationKind.userPending => {'user_id': 'user2'},
  _ => {'mystery': true},
};

Map<String, Object?> _row(String kind, {String? id, Object? payload, String? createdAt}) => {
  'id': ?id,
  'kind': kind,
  'severity': 'info',
  'created_at': createdAt ?? '2026-11-20T10:00:00Z',
  'read_at': null,
  'owner_id': 'owner1',
  'payload': payload ?? _payloadFor(NotificationKind.fromJson(kind)),
};

void main() {
  test('decodes every kind, keeps unknown or misfit payloads as null, and skips unreadable rows', () async {
    final rows = [
      for (final value in NotificationKindValue.values)
        _row(value.value, id: 'n-${value.value}', payload: _payloadFor(NotificationKind.fromJson(value.value))),
      _row('future_kind', id: 'n-unknown', payload: {'mystery': true}),
      _row('delivery_failed', id: 'n-misfit', payload: {'account': _label}),
      _row('recurrence_skipped', createdAt: 'not-a-date'),
    ];
    final adapter = ScriptedAdapter(
      (o) async => ScriptedAdapter.json(200, {'data': rows, 'total': rows.length, 'page': 1, 'page_size': 20}),
    );
    final dio = Dio(BaseOptions(baseUrl: 'https://api.test'))..httpClientAdapter = adapter;
    final repo = NotificationsRepository(dio);

    final page = await repo.list(page: 1, pageSize: 20);

    expect(adapter.requests.single.uri.path, '/api/v1/notifications');
    expect(page.items, hasLength(NotificationKindValue.values.length + 2));
    expect(page.total, rows.length);
    expect(page.hasMore, isFalse);
    final byId = {for (final n in page.items) n.id: n};

    for (final value in NotificationKindValue.values) {
      expect(byId['n-${value.value}']?.payload, isNotNull, reason: value.value);
    }
    expect(byId['n-delivery_failed']!.payload, isA<DeliveryNotice>());
    expect(byId['n-delivery_published']!.payload, isA<DeliveryNotice>());
    expect(byId['n-job_partial']!.payload, isA<JobNotice>());
    expect(byId['n-account_needs_reconnect']!.payload, isA<AccountNotice>());
    expect(byId['n-account_revoked_by_platform']!.payload, isA<AccountNotice>());
    expect(byId['n-reconnect_by_passed']!.payload, isA<ReconnectNotice>());
    expect(byId['n-reconnect_reminder']!.payload, isA<ReconnectNotice>());
    expect(byId['n-recurrence_skipped']!.payload, isA<RecurrenceNotice>());
    expect(byId['n-new_comments']!.payload, isA<CommentsNotice>());
    expect(byId['n-delegation_changed']!.payload, isA<DelegationNotice>());
    expect(byId['n-user_pending']!.payload, isA<UserPendingNotice>());

    expect(byId['n-unknown']!.payload, isNull);
    expect(byId['n-unknown']!.kind, isA<NotificationKindUnknown>());
    expect(byId['n-misfit']!.payload, isNull);
    expect(page.items.where((n) => n.payload == null), hasLength(2));
    expect(page.items.any((n) => n.id.isEmpty), isFalse);
  });

  test('a delivery notice without its job id has a null payload', () async {
    final row = _row('delivery_failed', id: 'n-delivery_failed', payload: {'account': _label, 'delivery_id': 'del1'});
    final adapter = ScriptedAdapter((o) async => ScriptedAdapter.json(200, row));
    final dio = Dio(BaseOptions(baseUrl: 'https://api.test'))..httpClientAdapter = adapter;
    final notice = await NotificationsRepository(dio).get('n-delivery_failed');
    expect(notice, isNotNull);
    expect(notice!.payload, isNull);
  });

  test('get reads one notification and returns null on 404', () async {
    final adapter = ScriptedAdapter(
      (o) async => o.path.endsWith('/missing')
          ? ScriptedAdapter.json(404, {'code': 'not_found'})
          : ScriptedAdapter.json(200, _row('user_pending', id: 'n-user_pending')),
    );
    final dio = Dio(BaseOptions(baseUrl: 'https://api.test'))..httpClientAdapter = adapter;
    final repo = NotificationsRepository(dio);

    final found = await repo.get('n-user_pending');
    expect(found?.kind, NotificationKind.userPending);
    expect(await repo.get('missing'), isNull);
    expect(adapter.requests.last.uri.path, '/api/v1/notifications/missing');
  });
  test('unreadState returns the count with its ETag and unreadCount returns the count', () async {
    final adapter = ScriptedAdapter(
      (o) async => ScriptedAdapter.json(
        200,
        {'count': 3},
        headers: {
          'etag': ['W/"3-0190a000-0000-7000-8000-000000000001"'],
        },
      ),
    );
    final dio = Dio(BaseOptions(baseUrl: 'https://api.test'))..httpClientAdapter = adapter;
    final repo = NotificationsRepository(dio);

    final state = await repo.unreadState();
    expect(adapter.requests.single.uri.path, '/api/v1/notifications/unread-count');
    expect(state.data, 3);
    expect(state.etag, 'W/"3-0190a000-0000-7000-8000-000000000001"');
    expect(await repo.unreadCount(), 3);
    expect(adapter.requests, hasLength(2));
  });

  test('unreadState has a null ETag when the server sends none', () async {
    final adapter = ScriptedAdapter((o) async => ScriptedAdapter.json(200, {'count': 0}));
    final dio = Dio(BaseOptions(baseUrl: 'https://api.test'))..httpClientAdapter = adapter;
    final state = await NotificationsRepository(dio).unreadState();
    expect(state.data, 0);
    expect(state.etag, isNull);
  });

  test('hasMore follows the server page and total even when rows are dropped', () {
    expect(const NoticePage(items: [], total: 21, page: 1, pageSize: 20).hasMore, isTrue);
    expect(const NoticePage(items: [], total: 21, page: 2, pageSize: 20).hasMore, isFalse);
    expect(const NoticePage(items: [], total: 20, page: 1, pageSize: 20).hasMore, isFalse);
  });
}
