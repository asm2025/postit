import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:postit/api/exports.dart';
import 'package:postit/data/notifications/notice.dart';
import 'package:postit/data/repositories/preferences_repository.dart';
import 'package:postit/state/providers.dart';
import 'package:postit/state/workspace.dart';
import 'package:postit/ui/notifications/notification_links.dart';
import 'package:postit/ui/router.dart';

import '../../helpers/fake_users.dart';
import '../../helpers/harness.dart';

const _me = 'me-id';
const _other = 'other-id';
const _label = {'account_id': 'acc1', 'account_name': 'Shop', 'platform': 'p1'};

Map<String, Object?> _payloadFor(String kind) => switch (kind) {
  'account_needs_reconnect' || 'account_revoked_by_platform' => {'account': _label},
  'reconnect_by_passed' ||
  'reconnect_reminder' => {'account': _label, 'grant_id': 'grant1', 'reconnect_by': '2026-12-01T00:00:00Z'},
  'delegation_changed' => {'delegation_id': 'deleg1', 'event': 'granted', 'party_name': 'Olive Owner'},
  'user_pending' => {'user_id': 'user2'},
  'job_partial' => {'job_id': 'job1', 'post_id': 'post1', 'published': 1, 'failed': 1},
  'recurrence_skipped' => {'recurrence_id': 'rec1', 'post_id': 'post1', 'reason': 'job_active'},
  'new_comments' => {'account': _label, 'count': 2},
  'future_kind' => {'mystery': true},
  _ => {'account': _label, 'delivery_id': 'del1', 'job_id': 'job1', 'post_id': 'post1'},
};

Notice _notice(String kind, {String? ownerId = _other, Object? payload}) {
  final n = Notice.fromJson({
    'id': 'n-$kind',
    'kind': kind,
    'severity': 'info',
    'created_at': '2026-11-20T10:00:00Z',
    'read_at': null,
    'owner_id': ownerId,
    'payload': payload ?? _payloadFor(kind),
  });
  expect(n, isNotNull, reason: kind);
  return n!;
}

void main() {
  test('account notices link to the account in the notice owner workspace', () {
    for (final kind in [
      'account_needs_reconnect',
      'account_revoked_by_platform',
      'reconnect_by_passed',
      'reconnect_reminder',
    ]) {
      final link = notificationLinkFor(_notice(kind), myUserId: _me);
      expect(link?.path, '/profile/accounts/acc1', reason: kind);
      expect(link?.scope, NotificationLinkScope.owner, reason: kind);
      final self = notificationLinkFor(_notice(kind, ownerId: null), myUserId: _me);
      expect(self?.scope, NotificationLinkScope.self, reason: kind);
    }
  });

  test('delivery and job notices link to their job', () {
    for (final kind in [
      'delivery_dead_lettered',
      'delivery_failed',
      'delivery_outcome_unknown',
      'delivery_parked',
      'smaller_copy_question',
      'delivery_stale',
      'delivery_published',
      'job_partial',
    ]) {
      final link = notificationLinkFor(_notice(kind), myUserId: _me);
      expect(link?.path, '/alerts/publish-jobs/job1', reason: kind);
      expect(link?.scope, NotificationLinkScope.owner, reason: kind);
      expect(notificationLinkFor(_notice(kind, ownerId: null), myUserId: _me)?.scope, NotificationLinkScope.self);
    }
    final noJob = _notice('delivery_failed', payload: {'account': _label});
    expect(notificationLinkFor(noJob, myUserId: _me), isNull);
  });

  test('delegation notices link to granted or received', () {
    expect(
      notificationLinkFor(_notice('delegation_changed', ownerId: _me), myUserId: _me)?.path,
      '/profile/delegations?tab=granted',
    );
    expect(
      notificationLinkFor(_notice('delegation_changed', ownerId: _other), myUserId: _me)?.path,
      '/profile/delegations?tab=received',
    );
    expect(
      notificationLinkFor(_notice('delegation_changed', ownerId: null), myUserId: _me)?.path,
      '/profile/delegations?tab=received',
    );
    expect(
      notificationLinkFor(_notice('delegation_changed', ownerId: _me), myUserId: _me)?.scope,
      NotificationLinkScope.self,
    );
  });

  test('user_pending links to Users in self scope', () {
    final link = notificationLinkFor(_notice('user_pending', ownerId: null), myUserId: _me);
    expect(link?.path, '/profile/users');
    expect(link?.scope, NotificationLinkScope.self);
  });

  test('recurrence, comments, and unknown kinds have no link', () {
    for (final kind in ['recurrence_skipped', 'new_comments', 'future_kind']) {
      expect(notificationLinkFor(_notice(kind), myUserId: _me), isNull, reason: kind);
    }
  });

  test('every non-null link matches a route in the app router', () {
    final c = ProviderContainer(
      overrides: [
        appConfigProvider.overrideWithValue(testConfig),
        preferencesProvider.overrideWithValue(PreferencesRepository(null)),
        sessionManagerProvider.overrideWith((ref) async => null),
        meProvider.overrideWith((ref) async => fakeMe(StatusDto.pending)),
        workspacesProvider.overrideWith((ref) async => []),
      ],
    );
    addTearDown(c.dispose);
    final router = c.read(routerProvider);

    final patterns = <String>[];
    void collect(RouteBase route, String prefix) {
      if (route is GoRoute) {
        final raw = route.path.startsWith('/')
            ? route.path
            : prefix == '/'
            ? '/${route.path}'
            : prefix.endsWith('/')
            ? '$prefix${route.path}'
            : '$prefix/${route.path}';
        final full = raw.replaceAll(RegExp(r'/+'), '/');
        final normalized = full.length > 1 && full.endsWith('/') ? full.substring(0, full.length - 1) : full;
        patterns.add(normalized);
        for (final child in route.routes) {
          collect(child, normalized);
        }
      } else if (route is StatefulShellRoute) {
        for (final branch in route.branches) {
          for (final child in branch.routes) {
            collect(child, '');
          }
        }
      } else if (route is ShellRoute) {
        for (final child in route.routes) {
          collect(child, prefix);
        }
      }
    }

    for (final route in router.configuration.routes) {
      collect(route, '');
    }
    bool matches(String path) {
      final routePath = Uri.parse(path).path;
      for (final pattern in patterns) {
        final regex = RegExp(
          '^${pattern.split('/').map((s) => s.startsWith(':') ? '[^/]+' : RegExp.escape(s)).join('/')}\$',
        );
        if (regex.hasMatch(routePath)) return true;
      }
      return false;
    }

    for (final value in NotificationKindValue.values) {
      final link = notificationLinkFor(_notice(value.value), myUserId: _me);
      if (link != null) {
        expect(matches(link.path), isTrue, reason: '$value -> ${link.path} in $patterns');
      }
    }
  });
}
