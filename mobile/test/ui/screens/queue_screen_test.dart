import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:postit/api/exports.dart' show AccountDto, CampaignDto, StatusDto, WorkspaceDto;
import 'package:postit/l10n/gen/app_localizations.dart';
import 'package:postit/state/accounts.dart';
import 'package:postit/state/campaigns.dart';
import 'package:postit/state/platforms.dart';
import 'package:postit/state/providers.dart';
import 'package:postit/state/user_preferences.dart';
import 'package:postit/state/workspace.dart';
import 'package:postit/ui/screens/queue_screen.dart';
import 'package:postit/ui/screens/shell_screen.dart';
import 'package:postit/ui/theme/app_theme.dart';

import '../../helpers/fake_accounts.dart';
import '../../helpers/fake_brand_campaigns.dart';
import '../../helpers/fake_publishing.dart';
import '../../helpers/fake_users.dart';
import '../../helpers/fake_workspaces.dart';
import '../../helpers/harness.dart';
import '../../helpers/scripted_adapter.dart';

Future<({ProviderContainer container, ScriptedAdapter adapter})> _pumpQueue(
  WidgetTester tester, {
  required List<Map<String, Object?>> summaries,
  List<WorkspaceDto> workspaces = const [],
  String? activeOwner,
  List<AccountDto>? accounts,
  List<CampaignDto>? campaigns,
  String location = '/home/queue',
  String zone = 'UTC',
  DateTime Function()? clock,
}) async {
  final adapter = ScriptedAdapter((o) async {
    if (o.uri.path == '/api/v1/publish-jobs' && o.method == 'GET') {
      return ScriptedAdapter.json(200, {
        'data': summaries,
        'page': int.tryParse(o.uri.queryParameters['page'] ?? '1') ?? 1,
        'page_size': int.tryParse(o.uri.queryParameters['page_size'] ?? '20') ?? 20,
        'total': summaries.length,
      });
    }
    return ScriptedAdapter.json(404, {'code': 'not_found', 'status': 404});
  });
  final dio = Dio(BaseOptions(baseUrl: 'https://api.test'))..httpClientAdapter = adapter;
  final manager = await signedInManager();
  await pumpApp(
    tester,
    size: const Size(400, 1400),
    zone: zone,
    clock: clock,
    workspaces: [ownWorkspace(), ...workspaces],
    overrides: [
      sessionManagerProvider.overrideWith((ref) async => manager),
      meProvider.overrideWith((ref) async => fakeMe(StatusDto.active)),
      apiDioProvider.overrideWithValue(dio),
      accountsRepositoryProvider.overrideWithValue(
        FakeAccountsRepository(accounts ?? [fakeAccount('a1', name: 'Shop')]),
      ),
      platformsRepositoryProvider.overrideWithValue(FakePlatformsRepository([fakePlatform(name: 'Social One')])),
      campaignsRepositoryProvider.overrideWithValue(FakeCampaignsRepository(campaigns ?? [])),
    ],
  );
  final container = ProviderScope.containerOf(tester.element(find.byType(ShellScreen)));
  if (activeOwner != null) {
    container.read(activeWorkspaceOwnerIdProvider.notifier).switchTo(activeOwner);
    await tester.pumpAndSettle();
  }
  GoRouter.of(tester.element(find.byType(ShellScreen))).go(location);
  await tester.pumpAndSettle();
  return (container: container, adapter: adapter);
}

RequestOptions _lastQueueRequest(ScriptedAdapter adapter) => adapter.requests.lastWhere(
  (r) => r.uri.path == '/api/v1/publish-jobs' && r.uri.queryParameters['page_size'] == '20',
);

String _path(WidgetTester tester) => GoRouter.of(tester.element(find.byType(ShellScreen))).state.uri.toString();

void main() {
  testWidgets('the queue shows open jobs with badges, targets, time, and a campaign swatch', (tester) async {
    final (:container, :adapter) = await _pumpQueue(
      tester,
      summaries: [
        jobSummaryJson(
          id: 'j1',
          textHead: 'First job',
          dryRun: true,
          scheduledAt: '2026-12-29T10:00:00Z',
          campaignId: 'c1',
        ),
        jobSummaryJson(id: 'j2', textHead: '', status: 'publishing', scheduledAt: '2026-12-29T11:00:00Z'),
      ],
      accounts: [fakeAccount('a1', name: 'Shop', platform: 'p1')],
      campaigns: [fakeCampaign('c1', name: 'Spring', color: '#E5484D')],
    );

    final firstRequest = adapter.requests.firstWhere(
      (r) => r.uri.path == '/api/v1/publish-jobs' && r.uri.queryParameters['page_size'] == '20',
    );
    expect(firstRequest.uri.path, '/api/v1/publish-jobs');
    expect(firstRequest.uri.queryParameters['phase'], 'open');
    expect(firstRequest.uri.queryParameters['page'], '1');
    expect(firstRequest.uri.queryParameters['page_size'], '20');
    expect(firstRequest.uri.queryParameters.containsKey('status'), isFalse);

    expect(find.text('Queue'), findsOneWidget);
    expect(find.byKey(const ValueKey('job-row-j1')), findsOneWidget);
    expect(find.byKey(const ValueKey('job-row-j2')), findsOneWidget);
    expect(find.text('First job'), findsOneWidget);
    expect(find.text('No text'), findsOneWidget);
    expect(find.text('Test run'), findsOneWidget);
    expect(find.byKey(const ValueKey('job-campaign-swatch-j1')), findsOneWidget);
    expect(find.text('Spring'), findsOneWidget);
    expect(find.textContaining('10:00'), findsOneWidget);
    expect(container.read(activeWorkspaceOwnerIdProvider), isNull);
  });

  testWidgets('pulling to refresh also loads accounts connected elsewhere', (tester) async {
    final summaries = [jobSummaryJson(id: 'j1', textHead: 'First job')];
    final (:container, adapter: _) = await _pumpQueue(tester, summaries: summaries);
    final accounts = container.read(accountsRepositoryProvider) as FakeAccountsRepository;
    accounts.accounts.add(fakeAccount('a9', name: 'Newsletter'));
    summaries.add(jobSummaryJson(id: 'j2', textHead: 'Second job', accountIds: ['a9']));

    await tester.fling(find.text('First job'), const Offset(0, 400), 1000);
    await tester.pumpAndSettle();
    expect(find.text('Second job'), findsOneWidget);
    expect(find.byTooltip('Newsletter'), findsOneWidget);
  });

  testWidgets('status, runs, and campaign filters change the request', (tester) async {
    final (:container, :adapter) = await _pumpQueue(
      tester,
      summaries: [jobSummaryJson(id: 'j1')],
      campaigns: [fakeCampaign('c1', name: 'Spring')],
    );

    await tester.tap(find.byKey(const ValueKey('job-filter-status')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Publishing').last);
    await tester.pumpAndSettle();
    expect(_lastQueueRequest(adapter).uri.queryParameters['status'], 'publishing');
    expect(_lastQueueRequest(adapter).uri.queryParameters['phase'], 'open');

    await tester.tap(find.byKey(const ValueKey('job-filter-runs')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Test runs only').last);
    await tester.pumpAndSettle();
    expect(_lastQueueRequest(adapter).uri.queryParameters['dry_run'], 'true');

    await tester.tap(find.byKey(const ValueKey('campaign-selector')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Spring').last);
    await tester.pumpAndSettle();
    expect(_lastQueueRequest(adapter).uri.queryParameters['campaign_id'], 'c1');
  });

  // 05:00 on Dec 29 in Tokyo, still Dec 28 in UTC; 22:00 on Dec 28 in New York, already Dec 29 in UTC.
  for (final (zone, now, label, from, to) in [
    (
      'Asia/Tokyo',
      DateTime.utc(2026, 12, 28, 20),
      'Dec 29, 2026',
      DateTime.utc(2026, 12, 28, 15),
      DateTime.utc(2026, 12, 29, 14, 59, 59),
    ),
    (
      'America/New_York',
      DateTime.utc(2026, 12, 29, 3),
      'Dec 28, 2026',
      DateTime.utc(2026, 12, 28, 5),
      DateTime.utc(2026, 12, 29, 4, 59, 59),
    ),
  ]) {
    testWidgets('the date filters cover the picked day in $zone', (tester) async {
      final (container: _, :adapter) = await _pumpQueue(
        tester,
        summaries: [jobSummaryJson(id: 'j1', scheduledAt: '2026-06-01T10:00:00Z')],
        zone: zone,
        clock: () => now,
      );
      Future<void> pickShownDay(String key) async {
        await tester.tap(find.byKey(ValueKey(key)));
        await tester.pumpAndSettle();
        await tester.tap(find.text('OK'));
        await tester.pumpAndSettle();
      }

      DateTime sent(String name) => DateTime.parse(_lastQueueRequest(adapter).uri.queryParameters[name]!).toUtc();

      await pickShownDay('job-filter-from');
      expect(sent('from'), from);
      expect(find.text(label), findsOneWidget);

      await pickShownDay('job-filter-to');
      expect(sent('to'), to);
      expect(find.text(label), findsNWidgets(2));

      // The picker opens on the chosen day, so confirming it again changes nothing.
      await pickShownDay('job-filter-from');
      await pickShownDay('job-filter-to');
      expect(sent('from'), from);
      expect(sent('to'), to);
    });
  }

  testWidgets('a ?post chip filters, and a workspace switch keeps the queue without the filter', (tester) async {
    final (:container, :adapter) = await _pumpQueue(
      tester,
      summaries: [jobSummaryJson(id: 'j1')],
      workspaces: [delegatedWorkspace('ownerA', name: 'Owner', level: 'view')],
      location: '/home/queue?post=p1',
    );

    expect(_lastQueueRequest(adapter).uri.queryParameters['post_id'], 'p1');
    expect(find.byKey(const ValueKey('job-filter-post-chip')), findsOneWidget);

    container.read(activeWorkspaceOwnerIdProvider.notifier).switchTo('ownerA');
    await tester.pumpAndSettle();

    expect(_path(tester), '/home/queue');
    expect(_lastQueueRequest(adapter).uri.queryParameters.containsKey('post_id'), isFalse);
    expect(find.byKey(const ValueKey('job-filter-post-chip')), findsNothing);
  });

  testWidgets('the empty queue offers New post for edit and hides it for view', (tester) async {
    final (container: _, :adapter) = await _pumpQueue(tester, summaries: const []);
    expect(find.text('Nothing is waiting to go out.'), findsOneWidget);
    expect(find.byKey(const ValueKey('queue-new-post')), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('queue-new-post')));
    await tester.pumpAndSettle();
    expect(_path(tester), '/compose/new');
    expect(adapter.requests, isNotEmpty);

    await tester.pumpWidget(const SizedBox.shrink());
    final (container: _, adapter: _) = await _pumpQueue(
      tester,
      summaries: const [],
      workspaces: [delegatedWorkspace('ownerX', name: 'Owner', level: 'view')],
      activeOwner: 'ownerX',
    );
    expect(find.text('Nothing is waiting to go out.'), findsOneWidget);
    expect(find.byKey(const ValueKey('queue-new-post')), findsNothing);
  });

  testWidgets('the queue renders in RTL', (tester) async {
    tester.view.physicalSize = const Size(400, 1200);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final adapter = ScriptedAdapter(
      (o) async => ScriptedAdapter.json(200, {
        'data': [jobSummaryJson(id: 'j1', textHead: 'Hello')],
        'page': 1,
        'page_size': 20,
        'total': 1,
      }),
    );
    final dio = Dio(BaseOptions(baseUrl: 'https://api.test'))..httpClientAdapter = adapter;
    final router = GoRouter(
      initialLocation: '/',
      routes: [
        GoRoute(
          path: '/',
          builder: (_, _) => const Directionality(textDirection: TextDirection.rtl, child: QueueScreen()),
        ),
      ],
    );
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          apiDioProvider.overrideWithValue(dio),
          accountsRepositoryProvider.overrideWithValue(FakeAccountsRepository([fakeAccount('a1')])),
          platformsRepositoryProvider.overrideWithValue(FakePlatformsRepository([fakePlatform()])),
          campaignsRepositoryProvider.overrideWithValue(FakeCampaignsRepository()),
          workspacesProvider.overrideWith((ref) async => [ownWorkspace()]),
          zoneProvider.overrideWithValue('UTC'),
        ],
        child: MaterialApp.router(
          locale: const Locale('en'),
          supportedLocales: AppLocalizations.supportedLocales,
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          theme: buildTheme(Brightness.light),
          routerConfig: router,
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Queue'), findsOneWidget);
    expect(find.byKey(const ValueKey('job-row-j1')), findsOneWidget);
  });
}
