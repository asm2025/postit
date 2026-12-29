import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:postit/api/exports.dart' show AccountDto, StatusDto, WorkspaceDto;
import 'package:postit/l10n/gen/app_localizations.dart';
import 'package:postit/state/accounts.dart';
import 'package:postit/state/campaigns.dart';
import 'package:postit/state/platforms.dart';
import 'package:postit/state/providers.dart';
import 'package:postit/state/publishing.dart';
import 'package:postit/state/user_preferences.dart';
import 'package:postit/state/workspace.dart';
import 'package:postit/ui/screens/publish_job_screen.dart';
import 'package:postit/ui/screens/shell_screen.dart';
import 'package:postit/ui/theme/app_theme.dart';

import '../../helpers/fake_accounts.dart';
import '../../helpers/fake_brand_campaigns.dart';
import '../../helpers/fake_publishing.dart';
import '../../helpers/fake_users.dart';
import '../../helpers/fake_workspaces.dart';
import '../../helpers/harness.dart';
import '../../helpers/scripted_adapter.dart';

class _JobServer {
  _JobServer(this.job);
  final Map<String, Object?> job;
  int version = 1;
  String get etag => '"v$version-j1h"';
  final requests = <RequestOptions>[];
  Future<ResponseBody> Function(RequestOptions)? onPatchJob;
  Future<ResponseBody> Function(RequestOptions)? onCancelJob;
  Future<ResponseBody> Function(RequestOptions)? onCancelDelivery;
  Future<ResponseBody> Function(RequestOptions)? onRetry;
  Future<ResponseBody> Function(RequestOptions)? onAgree;
  Future<ResponseBody> Function(RequestOptions)? onResolve;

  int getJobCount() => requests.where((r) => r.method == 'GET' && r.uri.path == '/api/v1/publish-jobs/j1').length;

  Map<String, Object?>? _delivery(String id) {
    for (final delivery in job['deliveries']! as List<Object?>) {
      final map = (delivery! as Map).cast<String, Object?>();
      if (map['id'] == id) return map;
    }
    return null;
  }

  Future<ResponseBody> handle(RequestOptions o) async {
    requests.add(o);
    final path = o.uri.path;
    if (o.method == 'GET' && path == '/api/v1/publish-jobs/j1') {
      return ScriptedAdapter.json(
        200,
        {...job, 'version': version},
        headers: {
          'etag': [etag],
        },
      );
    }
    if (o.method == 'PATCH' && path == '/api/v1/publish-jobs/j1') {
      return onPatchJob?.call(o) ??
          ScriptedAdapter.json(200, {
            'moved': ['d1'],
            'failed': <String>[],
          });
    }
    if (o.method == 'POST' && path == '/api/v1/publish-jobs/j1/cancel') {
      return onCancelJob?.call(o) ??
          ScriptedAdapter.json(200, {'canceled': <String>[], 'requested': <String>[], 'not_cancelable': <String>[]});
    }
    final deliveryMatch = RegExp(r'^/api/v1/deliveries/([^/]+)/(cancel|retry|agree-smaller-copies|resolve)$')
        .firstMatch(path);
    if (o.method == 'POST' && deliveryMatch != null) {
      final id = deliveryMatch.group(1)!;
      final action = deliveryMatch.group(2)!;
      final hook = switch (action) {
        'cancel' => onCancelDelivery,
        'retry' => onRetry,
        'agree-smaller-copies' => onAgree,
        'resolve' => onResolve,
        _ => null,
      };
      if (hook != null) return hook(o);
      return ScriptedAdapter.json(200, _delivery(id) ?? deliveryJson(id: id));
    }
    if (o.method == 'GET' && path.startsWith('/api/v1/posts/')) {
      return ScriptedAdapter.json(404, {'code': 'not_found', 'status': 404});
    }
    if (o.method == 'GET' && path == '/api/v1/delegations') {
      return ScriptedAdapter.json(200, {'data': <Object?>[], 'page': 1, 'page_size': 100, 'total': 0});
    }
    return ScriptedAdapter.json(404, {'code': 'not_found', 'status': 404});
  }
}

Future<({ProviderContainer container, ScriptedAdapter adapter, _JobServer server})> _pumpJob(
  WidgetTester tester,
  _JobServer server, {
  List<WorkspaceDto> workspaces = const [],
  String? activeOwner,
  List<AccountDto>? accounts,
  String location = '/home/publish-jobs/j1',
}) async {
  final adapter = ScriptedAdapter(server.handle);
  final dio = Dio(BaseOptions(baseUrl: 'https://api.test'))..httpClientAdapter = adapter;
  final manager = await signedInManager();
  await pumpApp(
    tester,
    size: const Size(400, 1600),
    clock: () => DateTime.utc(2026, 12, 29, 9),
    workspaces: [ownWorkspace(), ...workspaces],
    overrides: [
      sessionManagerProvider.overrideWith((ref) async => manager),
      meProvider.overrideWith((ref) async => fakeMe(StatusDto.active)),
      apiDioProvider.overrideWithValue(dio),
      accountsRepositoryProvider.overrideWithValue(
        FakeAccountsRepository(accounts ?? [fakeAccount('a1', name: 'Shop', platform: 'p1')]),
      ),
      platformsRepositoryProvider.overrideWithValue(FakePlatformsRepository([fakePlatform(name: 'Social One')])),
      campaignsRepositoryProvider.overrideWithValue(FakeCampaignsRepository()),
    ],
  );
  final container = ProviderScope.containerOf(tester.element(find.byType(ShellScreen)));
  if (activeOwner != null) {
    container.read(activeWorkspaceOwnerIdProvider.notifier).switchTo(activeOwner);
    await tester.pumpAndSettle();
  }
  GoRouter.of(tester.element(find.byType(ShellScreen))).go(location);
  await tester.pumpAndSettle();
  return (container: container, adapter: adapter, server: server);
}

String _path(WidgetTester tester) => GoRouter.of(tester.element(find.byType(ShellScreen))).state.uri.toString();

Future<void> _pickSchedule(WidgetTester tester, String hour, String minute) async {
  await tester.tap(find.byKey(const ValueKey('schedule-date')));
  await tester.pumpAndSettle();
  await tester.tap(find.descendant(of: find.byType(Dialog), matching: find.text('OK')));
  await tester.pumpAndSettle();
  await tester.tap(find.byKey(const ValueKey('schedule-time')));
  await tester.pumpAndSettle();
  final fields = find.descendant(of: find.byType(Dialog), matching: find.byType(TextField));
  await tester.enterText(fields.at(0), hour);
  await tester.enterText(fields.at(1), minute);
  await tester.tap(find.descendant(of: find.byType(Dialog), matching: find.text('OK')));
  await tester.pumpAndSettle();
}

String? _ifMatch(RequestOptions o) => (o.headers['If-Match'] ?? o.headers['if-match'])?.toString();

void main() {
  testWidgets('the job header shows content, badges, time, creator, and links to the post', (tester) async {
    final server = _JobServer(
      jobJson(
        dryRun: true,
        nativeSchedule: true,
        createdBy: 'u1',
        scheduledAt: '2026-12-29T10:00:00Z',
        deliveries: [deliveryJson(id: 'd1')],
      ),
    );
    await _pumpJob(tester, server);
    expect(find.text('Publish job'), findsOneWidget);
    expect(find.text('Hello'), findsOneWidget);
    expect(find.text('Scheduled'), findsOneWidget);
    expect(find.text('Test run'), findsOneWidget);
    expect(find.text('Held by the platform'), findsOneWidget);
    expect(find.text('You'), findsOneWidget);
    expect(find.textContaining('Dec 29, 2026 10:00'), findsOneWidget);
    expect(find.text('Deliveries'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('job-post-link')));
    await tester.pumpAndSettle();
    expect(_path(tester), '/compose/p1');
  });

  testWidgets('reschedule sends If-Match, resolves an ambiguous time, and reports native-held failures', (
    tester,
  ) async {
    final server = _JobServer(
      jobJson(
        status: 'scheduled',
        scheduledAt: '2026-12-29T10:00:00Z',
        deliveries: [deliveryJson(id: 'd1')],
      ),
    );
    var patches = 0;
    server.onPatchJob = (o) async {
      patches++;
      if (patches == 1) {
        return ScriptedAdapter.json(422, {
          'code': 'validation_failed',
          'message': 'Check the time.',
          'status': 422,
          'violations': [
            {
              'code': 'schedule_time_ambiguous',
              'path': 'at',
              'message': 'ambiguous',
              'params': {'local': '2026-12-29T02:30:00', 'earliest_offset': '+02:00', 'latest_offset': '+03:00'},
            },
          ],
        });
      }
      return ScriptedAdapter.json(200, {
        'moved': ['d1'],
        'failed': ['d2', 'd3'],
      });
    };
    await _pumpJob(tester, server);

    await tester.tap(find.byKey(const ValueKey('job-reschedule')));
    await tester.pumpAndSettle();
    expect(find.text('Change when this goes out'), findsOneWidget);
    await _pickSchedule(tester, '02', '30');
    await tester.tap(find.byKey(const ValueKey('reschedule-submit')));
    await tester.pumpAndSettle();

    final patchesRequests = server.requests.where((r) => r.method == 'PATCH').toList();
    expect(patchesRequests, hasLength(1));
    expect(_ifMatch(patchesRequests.first), server.etag);
    expect(patchesRequests.first.data, {
      'at': {'local': '2026-12-29T02:30:00', 'zone': 'UTC'},
    });

    expect(find.text('Which one did you mean?'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('reschedule-ambiguous-0-+02:00')));
    await tester.pumpAndSettle();

    final allPatches = server.requests.where((r) => r.method == 'PATCH').toList();
    expect(allPatches, hasLength(2));
    expect(_ifMatch(allPatches.last), server.etag);
    expect(allPatches.last.data, {'at': '2026-12-29T00:30:00.000Z'});
    expect(find.text('2 held by the platform kept their old time.'), findsOneWidget);
    expect(find.text('Change when this goes out'), findsNothing);
  });

  testWidgets('reschedule keeps the ETag it opened with until the server refuses it', (tester) async {
    final server = _JobServer(jobJson(deliveries: [deliveryJson(id: 'd1')]));
    server.onPatchJob = (o) async => _ifMatch(o) == server.etag
        ? ScriptedAdapter.json(200, {
            'moved': ['d1'],
            'failed': <String>[],
          })
        : ScriptedAdapter.json(412, {'code': 'version_conflict', 'status': 412});
    final (:container, adapter: _, server: _) = await _pumpJob(tester, server);
    await tester.tap(find.byKey(const ValueKey('job-reschedule')));
    await tester.pumpAndSettle();
    await _pickSchedule(tester, '11', '00');

    // Another person moves the job, and a poll brings the new version in behind the open sheet.
    final opened = server.etag;
    server.version = 2;
    unawaited(container.read(publishJobProvider('j1').notifier).refresh());
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey('reschedule-submit')));
    await tester.pumpAndSettle();
    Iterable<String?> sent() => server.requests.where((r) => r.method == 'PATCH').map(_ifMatch);
    expect(sent(), [opened]);
    expect(find.byKey(const ValueKey('reschedule-error')), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('reschedule-submit')));
    await tester.pumpAndSettle();
    expect(sent(), [opened, server.etag]);
    expect(find.text('Change when this goes out'), findsNothing);
  });

  testWidgets('a job that is gone says so', (tester) async {
    final server = _JobServer(jobJson());
    await _pumpJob(tester, server, location: '/home/publish-jobs/gone');
    expect(find.text('That job no longer exists.'), findsOneWidget);
    expect(find.byKey(const ValueKey('load-error-retry')), findsOneWidget);
  });

  testWidgets('canceling the job shows the cancel report lines', (tester) async {
    final server = _JobServer(
      jobJson(
        deliveries: [
          deliveryJson(id: 'd1'),
          deliveryJson(id: 'd2'),
          deliveryJson(id: 'd3', state: 'processing', remotePublishAt: '2026-12-29T10:05:00Z'),
        ],
      ),
    );
    server.onCancelJob = (o) async => ScriptedAdapter.json(200, {
      'canceled': ['d1'],
      'requested': ['d2'],
      'not_cancelable': ['d3'],
    });
    await _pumpJob(tester, server);
    final getsBefore = server.getJobCount();

    await tester.tap(find.byKey(const ValueKey('job-cancel')));
    await tester.pumpAndSettle();
    expect(find.text('Cancel this job?'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('dialog-confirm')));
    await tester.pumpAndSettle();

    expect(server.requests.any((r) => r.method == 'POST' && r.uri.path == '/api/v1/publish-jobs/j1/cancel'), isTrue);
    expect(find.text('1 canceled.'), findsOneWidget);
    expect(find.text('1 will stop at its next safe point and may still go out.'), findsOneWidget);
    expect(find.text('The platform holds it, and postit could not take it back.'), findsOneWidget);
    expect(server.getJobCount(), greaterThan(getsBefore));
  });

  testWidgets('canceling a delivery shows the cancel report lines', (tester) async {
    final server = _JobServer(
      jobJson(
        deliveries: [
          deliveryJson(id: 'd1'),
          deliveryJson(id: 'd2', state: 'processing', remotePublishAt: '2026-12-29T10:05:00Z'),
        ],
      ),
    );
    server.onCancelDelivery = (o) async => ScriptedAdapter.json(200, {
      'canceled': ['d1'],
      'requested': <String>[],
      'not_cancelable': ['d2'],
    });
    await _pumpJob(tester, server);

    await tester.tap(find.byKey(const ValueKey('delivery-cancel-d1')));
    await tester.pumpAndSettle();
    expect(find.text('Cancel this delivery?'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('delivery-cancel-confirm')));
    await tester.pumpAndSettle();

    expect(server.requests.any((r) => r.method == 'POST' && r.uri.path == '/api/v1/deliveries/d1/cancel'), isTrue);
    expect(find.text('1 canceled.'), findsOneWidget);
    expect(find.text('The platform holds it, and postit could not take it back.'), findsOneWidget);
  });

  testWidgets('retrying an outcome-unknown delivery needs both ticks', (tester) async {
    final server = _JobServer(
      jobJson(
        deliveries: [deliveryJson(id: 'd1', state: 'outcome_unknown')],
      ),
    );
    server.onRetry = (o) async => ScriptedAdapter.json(200, deliveryJson(id: 'd1', state: 'pending'));
    await _pumpJob(tester, server);

    expect(find.byKey(const ValueKey('delivery-cancel-d1')), findsNothing);
    await tester.tap(find.byKey(const ValueKey('delivery-retry-d1')));
    await tester.pumpAndSettle();
    expect(find.text('Send it again?'), findsOneWidget);
    FilledButton submit() => tester.widget<FilledButton>(find.byKey(const ValueKey('retry-submit')));
    expect(submit().onPressed, isNull);
    await tester.tap(find.byKey(const ValueKey('retry-confirm')));
    await tester.pump();
    expect(submit().onPressed, isNull);
    await tester.tap(find.byKey(const ValueKey('retry-acknowledge')));
    await tester.pump();
    expect(submit().onPressed, isNotNull);
    await tester.tap(find.byKey(const ValueKey('retry-submit')));
    await tester.pumpAndSettle();

    final retry = server.requests.singleWhere((r) => r.uri.path == '/api/v1/deliveries/d1/retry');
    expect(retry.data, {'confirm': true, 'acknowledge_outcome_unknown': true});
    expect(find.text('Send it again?'), findsNothing);
  });

  testWidgets('sending smaller copies confirms with the notice media ids', (tester) async {
    final server = _JobServer(
      jobJson(
        deliveries: [
          deliveryJson(
            id: 'd1',
            state: 'parked',
            parkedReason: 'smaller_copy_not_agreed',
            smallerCopies: [
              {
                'code': 'image_will_shrink',
                'path': 'media[0]',
                'params': {'media_id': 'm1', 'bytes': 2000000, 'max_bytes': 1000000},
              },
            ],
          ),
        ],
      ),
    );
    server.onAgree = (o) async => ScriptedAdapter.json(200, deliveryJson(id: 'd1', state: 'pending'));
    await _pumpJob(tester, server);

    expect(find.byKey(const ValueKey('delivery-retry-d1')), findsNothing);
    await tester.tap(find.byKey(const ValueKey('delivery-agree-d1')));
    await tester.pumpAndSettle();
    expect(find.text('Send a smaller copy?'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('agree-confirm')));
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('agree-submit')));
    await tester.pumpAndSettle();

    final agree = server.requests.singleWhere((r) => r.uri.path == '/api/v1/deliveries/d1/agree-smaller-copies');
    expect(agree.data, {
      'confirm': true,
      'media_ids': ['m1'],
    });
  });

  testWidgets('resolving a delivery posts the chosen outcome', (tester) async {
    final server = _JobServer(
      jobJson(
        deliveries: [deliveryJson(id: 'd1', state: 'parked', parkedReason: 'outcome_unresolvable')],
      ),
    );
    server.onResolve = (o) async => ScriptedAdapter.json(200, deliveryJson(id: 'd1', state: 'published'));
    await _pumpJob(tester, server);

    await tester.tap(find.byKey(const ValueKey('delivery-resolve-d1')));
    await tester.pumpAndSettle();
    expect(find.text('What happened?'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('resolve-published')));
    await tester.pumpAndSettle();

    final resolve = server.requests.singleWhere((r) => r.uri.path == '/api/v1/deliveries/d1/resolve');
    expect(resolve.data, {'outcome': 'published'});
    expect(find.text('What happened?'), findsNothing);
  });

  testWidgets('a 409 from a delivery action refreshes the job once and shows the error', (tester) async {
    final server = _JobServer(
      jobJson(
        deliveries: [deliveryJson(id: 'd1', state: 'parked', parkedReason: 'outcome_unresolvable')],
      ),
    );
    server.onResolve = (o) async =>
        ScriptedAdapter.json(409, {'code': 'not_resolvable', 'message': 'The job moved on.', 'status': 409});
    await _pumpJob(tester, server);
    final getsBefore = server.getJobCount();

    await tester.tap(find.byKey(const ValueKey('delivery-resolve-d1')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('resolve-published')));
    await tester.pumpAndSettle();

    expect(server.getJobCount(), getsBefore + 1);
    expect(find.byKey(const ValueKey('action-error')), findsOneWidget);
    expect(find.byKey(const ValueKey('resolve-published')), findsOneWidget);
  });

  testWidgets('a view delegate and a limited publish delegate see no job or delivery actions', (tester) async {
    final viewServer = _JobServer(jobJson(deliveries: [deliveryJson(id: 'd1')]));
    await _pumpJob(
      tester,
      viewServer,
      workspaces: [delegatedWorkspace('ownerX', name: 'Owner', level: 'view')],
      activeOwner: 'ownerX',
    );
    expect(find.byKey(const ValueKey('job-reschedule')), findsNothing);
    expect(find.byKey(const ValueKey('job-cancel')), findsNothing);
    expect(find.byKey(const ValueKey('delivery-cancel-d1')), findsNothing);

    await tester.pumpWidget(const SizedBox.shrink());
    final limitedServer = _JobServer(jobJson(deliveries: [deliveryJson(id: 'd1')]));
    await _pumpJob(
      tester,
      limitedServer,
      workspaces: [
        delegatedWorkspace('ownerX', name: 'Owner', level: 'publish', allAccounts: false, accountIds: ['a1']),
      ],
      activeOwner: 'ownerX',
    );
    expect(find.byKey(const ValueKey('job-reschedule')), findsNothing);
    expect(find.byKey(const ValueKey('job-cancel')), findsNothing);
    expect(find.byKey(const ValueKey('delivery-cancel-d1')), findsNothing);
  });

  testWidgets('a delivery row shows retries, a resume time, an agent error message, and direct-send counts', (
    tester,
  ) async {
    final server = _JobServer(
      jobJson(
        deliveries: [
          deliveryJson(
            id: 'd1',
            state: 'parked',
            parkedReason: 'quota_exceeded',
            resumesAt: '2026-12-30T10:00:00Z',
            tries: 3,
            lastTriedAt: '2026-12-29T09:30:00Z',
            nextAttemptAt: '2026-12-29T09:40:00Z',
            lastError: {
              'class': 'retry_after',
              'code': 'rate_limited',
              'message': {'key': 'agent.rate_limited', 'en': 'Wait a little.'},
            },
          ),
          deliveryJson(
            id: 'd2',
            accountId: 'a2',
            state: 'processing',
            operation: 'direct',
            direct: {'sent': 2, 'audience': 10, 'failed': 1, 'bounced': 1, 'skipped': 3, 'queued': 3},
          ),
        ],
      ),
    );
    await _pumpJob(
      tester,
      server,
      accounts: [
        fakeAccount('a1', name: 'Shop', platform: 'p1'),
        fakeAccount('a2', name: 'Mail', platform: 'p1'),
      ],
    );
    expect(find.text('The platform limit for today was reached.'), findsOneWidget);
    expect(find.text('It resumes at Dec 30, 2026 10:00. You can cancel this post until then.'), findsOneWidget);
    expect(find.text('Last error: Wait a little.'), findsOneWidget);
    expect(find.text('Next try Dec 29, 2026 09:40'), findsOneWidget);
    expect(find.text('Tried 3 times, last Dec 29, 2026 09:30'), findsOneWidget);
    expect(find.text('2 of 10 sent, 1 failed, 1 bounced, 3 skipped'), findsOneWidget);
  });

  testWidgets('an alert links to the job under the alerts branch', (tester) async {
    final server = _JobServer(jobJson(deliveries: [deliveryJson(id: 'd1')]));
    await _pumpJob(tester, server, location: '/alerts/publish-jobs/j1');
    expect(find.text('Publish job'), findsOneWidget);
    expect(find.text('Hello'), findsOneWidget);
    expect(_path(tester), '/alerts/publish-jobs/j1');
  });

  testWidgets('the job page renders in RTL', (tester) async {
    final server = _JobServer(jobJson(deliveries: [deliveryJson(id: 'd1')]));
    tester.view.physicalSize = const Size(400, 1200);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final dio = Dio(BaseOptions(baseUrl: 'https://api.test'))..httpClientAdapter = ScriptedAdapter(server.handle);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          apiDioProvider.overrideWithValue(dio),
          accountsRepositoryProvider.overrideWithValue(FakeAccountsRepository([fakeAccount('a1', name: 'Shop')])),
          platformsRepositoryProvider.overrideWithValue(FakePlatformsRepository([fakePlatform()])),
          campaignsRepositoryProvider.overrideWithValue(FakeCampaignsRepository()),
          workspacesProvider.overrideWith((ref) async => [ownWorkspace()]),
          meProvider.overrideWith((ref) async => fakeMe(StatusDto.active)),
          clockProvider.overrideWithValue(() => DateTime.utc(2026, 12, 29, 9)),
          zoneProvider.overrideWithValue('UTC'),
        ],
        child: MaterialApp(
          locale: const Locale('en'),
          supportedLocales: AppLocalizations.supportedLocales,
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          theme: buildTheme(Brightness.light),
          home: const Directionality(
            textDirection: TextDirection.rtl,
            child: PublishJobScreen(id: 'j1'),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Publish job'), findsOneWidget);
    expect(find.byKey(const ValueKey('delivery-cancel-d1')), findsOneWidget);
  });
}
