import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:postit/api/exports.dart'
    show AccountDto, AccountStatusDto, AiPresetDto, BrandProfileDto, RoleDto, StatusDto, WorkspaceDto;
import 'package:postit/l10n/gen/app_localizations.dart';
import 'package:postit/state/accounts.dart';
import 'package:postit/state/ai.dart';
import 'package:postit/state/brand_profile.dart';
import 'package:postit/state/platforms.dart';
import 'package:postit/state/providers.dart';
import 'package:postit/state/user_preferences.dart';
import 'package:postit/state/workspace.dart';
import 'package:postit/ui/screens/home_screen.dart';
import 'package:postit/ui/screens/shell_screen.dart';
import 'package:postit/ui/theme/app_theme.dart';

import '../../helpers/ai_harness.dart';
import '../../helpers/fake_accounts.dart';
import '../../helpers/fake_brand_campaigns.dart';
import '../../helpers/fake_publishing.dart';
import '../../helpers/fake_users.dart';
import '../../helpers/fake_workspaces.dart';
import '../../helpers/harness.dart';
import '../../helpers/isolates.dart';
import '../../helpers/scripted_adapter.dart';

class _BrandRepo extends FakeBrandProfileRepository {
  int gets = 0;

  @override
  Future<BrandProfileDto> get() {
    gets++;
    return super.get();
  }
}

class _HomeServer {
  _HomeServer({this.openJobs = const [], this.failedJobs = const [], this.partialJobs = const []});
  final List<Map<String, Object?>> openJobs;
  final List<Map<String, Object?>> failedJobs;
  final List<Map<String, Object?>> partialJobs;
  final requests = <RequestOptions>[];

  Future<ResponseBody> handle(RequestOptions o) async {
    requests.add(o);
    if (o.method == 'GET' && o.uri.path == '/api/v1/publish-jobs') {
      final status = o.uri.queryParameters['status'];
      final jobs = switch (status) {
        'failed' => failedJobs,
        'partial' => partialJobs,
        _ => openJobs,
      };
      final pageSize = int.tryParse(o.uri.queryParameters['page_size'] ?? '20') ?? 20;
      return ScriptedAdapter.json(200, {
        'data': jobs.take(pageSize).toList(),
        'page': 1,
        'page_size': pageSize,
        'total': jobs.length,
      });
    }
    return ScriptedAdapter.json(404, {'code': 'not_found', 'status': 404});
  }

  int jobRequests() => requests.where((r) => r.uri.path == '/api/v1/publish-jobs').length;
}

Future<({ProviderContainer container, ScriptedAdapter adapter, FakeAccountsRepository accounts})> _pumpHome(
  WidgetTester tester,
  _HomeServer server, {
  List<AccountDto>? accounts,
  List<WorkspaceDto> workspaces = const [],
  String? activeOwner,
  RoleDto role = RoleDto.member,
  FakeMeRepository? prefs,
  _BrandRepo? brand,
  FakeAiRepository? ai,
  Future<List<AiPresetDto>?> Function()? aiPresets,
}) async {
  final adapter = ScriptedAdapter(server.handle);
  final dio = Dio(BaseOptions(baseUrl: 'https://api.test'))..httpClientAdapter = adapter;
  final manager = await signedInManager();
  final accountsRepo = FakeAccountsRepository(accounts ?? [fakeAccount('a1', name: 'Shop')]);
  await pumpApp(
    tester,
    size: const Size(400, 2000),
    clock: () => DateTime.utc(2026, 12, 29, 9),
    workspaces: [ownWorkspace(), ...workspaces],
    aiPresets: aiPresets,
    overrides: [
      sessionManagerProvider.overrideWith((ref) async => manager),
      meProvider.overrideWith((ref) async => fakeMe(StatusDto.active, role: role)),
      if (prefs != null) meRepositoryProvider.overrideWithValue(prefs),
      apiDioProvider.overrideWithValue(dio),
      accountsRepositoryProvider.overrideWithValue(accountsRepo),
      brandProfileRepositoryProvider.overrideWithValue(brand ?? _BrandRepo()),
      if (ai != null) aiRepositoryProvider.overrideWithValue(ai),
      platformsRepositoryProvider.overrideWithValue(FakePlatformsRepository([fakePlatform(name: 'Social One')])),
      if (role == RoleDto.admin)
        usersRepositoryProvider.overrideWithValue(
          FakeUsersRepository([fakeUser('p1', status: StatusDto.pending), fakeUser('a1', role: RoleDto.admin)]),
        ),
    ],
  );
  final container = ProviderScope.containerOf(tester.element(find.byType(ShellScreen)));
  if (activeOwner != null) {
    container.read(activeWorkspaceOwnerIdProvider.notifier).switchTo(activeOwner);
    await tester.pumpAndSettle();
  }
  return (container: container, adapter: adapter, accounts: accountsRepo);
}

String _path(WidgetTester tester) => GoRouter.of(tester.element(find.byType(ShellScreen))).state.uri.toString();

void main() {
  testWidgets('home greets by time of day and warns the only admin as before', (tester) async {
    await _pumpHome(tester, _HomeServer(), role: RoleDto.admin);
    expect(findIsolatedText('Good morning, Ada'), findsOneWidget);
    final overlay = tester.binding.renderViews.first.debugLayer!.find<SystemUiOverlayStyle>(const Offset(200, 1));
    expect(overlay?.statusBarIconBrightness, Brightness.dark);
    expect(find.text('TUESDAY, 29 DECEMBER'), findsOneWidget);
    expect(find.textContaining('only active admin'), findsOneWidget);
    expect(find.text('Review'), findsOneWidget);
  });

  testWidgets('Up next shows the first three open jobs, count, status, time, and opens one', (tester) async {
    final server = _HomeServer(
      openJobs: [
        jobSummaryJson(
          id: 'j1',
          textHead: 'Season two trailer',
          accountIds: ['a1', 'a2'],
          status: 'publishing',
          scheduledAt: '2026-12-29T09:00:00Z',
        ),
        jobSummaryJson(id: 'j2', textHead: '', status: 'scheduled', scheduledAt: '2026-12-29T18:30:00Z'),
        jobSummaryJson(id: 'j3', textHead: 'Studio tour', status: 'scheduled', scheduledAt: '2026-12-30T12:00:00Z'),
        jobSummaryJson(id: 'j4', textHead: 'Fourth', status: 'scheduled', scheduledAt: '2026-12-31T12:00:00Z'),
      ],
    );
    await _pumpHome(tester, server);

    final open = server.requests.firstWhere(
      (r) => r.uri.path == '/api/v1/publish-jobs' && r.uri.queryParameters['phase'] == 'open',
    );
    expect(open.uri.queryParameters['page_size'], '3');
    expect(find.text('Up next'), findsOneWidget);
    expect(find.text('Season two trailer'), findsOneWidget);
    expect(find.text('No text'), findsOneWidget);
    expect(find.text('Studio tour'), findsOneWidget);
    expect(find.text('Fourth'), findsNothing);
    expect(find.text('2 accounts'), findsOneWidget);
    expect(find.text('1 account'), findsNWidgets(2));
    expect(find.text('Publishing'), findsOneWidget);
    expect(find.text('Scheduled'), findsNWidgets(2));
    expect(find.textContaining('09:00'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('home-job-j1')));
    await tester.pumpAndSettle();
    expect(_path(tester), '/home/publish-jobs/j1');

    await tester.pumpWidget(const SizedBox.shrink());
    await _pumpHome(tester, server);
    await tester.tap(find.byKey(const ValueKey('home-see-all')));
    await tester.pumpAndSettle();
    expect(_path(tester), '/home/queue');
  });

  testWidgets('an empty Up next says so and offers New post only to editors', (tester) async {
    final server = _HomeServer();
    await _pumpHome(tester, server);
    expect(find.text('Nothing scheduled yet'), findsOneWidget);
    expect(find.byKey(const ValueKey('home-new-post')), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('home-new-post')));
    await tester.pumpAndSettle();
    expect(_path(tester), '/compose/new');

    await tester.pumpWidget(const SizedBox.shrink());
    await _pumpHome(
      tester,
      server,
      workspaces: [delegatedWorkspace('ownerX', name: 'Owner', level: 'view')],
      activeOwner: 'ownerX',
    );
    expect(find.text('Nothing scheduled yet'), findsOneWidget);
    expect(find.byKey(const ValueKey('home-new-post')), findsNothing);
  });

  testWidgets('Needs you shows broken accounts and the newest three live failed or partial jobs in seven days', (
    tester,
  ) async {
    final server = _HomeServer(
      failedJobs: [
        jobSummaryJson(id: 'f1', textHead: 'Failed one', status: 'failed', scheduledAt: '2026-12-28T10:00:00Z'),
        jobSummaryJson(id: 'f-old', textHead: 'Old failure', status: 'failed', scheduledAt: '2026-12-15T10:00:00Z'),
        jobSummaryJson(
          id: 'f-dry',
          textHead: 'Dry failure',
          status: 'failed',
          dryRun: true,
          scheduledAt: '2026-12-28T11:00:00Z',
        ),
      ],
      partialJobs: [
        jobSummaryJson(id: 'p1', textHead: 'Partial one', status: 'partial', scheduledAt: '2026-12-29T08:00:00Z'),
        jobSummaryJson(id: 'p2', textHead: 'Partial two', status: 'partial', scheduledAt: '2026-12-27T08:00:00Z'),
        jobSummaryJson(id: 'p3', textHead: 'Partial three', status: 'partial', scheduledAt: '2026-12-26T08:00:00Z'),
      ],
    );
    await _pumpHome(
      tester,
      server,
      accounts: [
        fakeAccount('a1', name: 'Fine'),
        fakeAccount('a2', name: 'Reconnect me', status: AccountStatusDto.needsReconnect),
        fakeAccount('a3', name: 'Revoked one', status: AccountStatusDto.revoked),
      ],
    );

    expect(find.text('Needs you'), findsOneWidget);
    expect(find.byKey(const ValueKey('home-account-a2')), findsOneWidget);
    expect(find.byKey(const ValueKey('home-account-a3')), findsOneWidget);
    expect(find.byKey(const ValueKey('home-account-a1')), findsNothing);
    expect(find.text('Needs reconnecting'), findsOneWidget);
    expect(find.text('Revoked'), findsOneWidget);

    expect(find.byKey(const ValueKey('home-needs-job-p1')), findsOneWidget);
    expect(find.byKey(const ValueKey('home-needs-job-f1')), findsOneWidget);
    expect(find.byKey(const ValueKey('home-needs-job-p2')), findsOneWidget);
    expect(find.byKey(const ValueKey('home-needs-job-p3')), findsNothing);
    expect(find.byKey(const ValueKey('home-needs-job-f-old')), findsNothing);
    expect(find.byKey(const ValueKey('home-needs-job-f-dry')), findsNothing);

    final failed = server.requests.firstWhere(
      (r) => r.uri.path == '/api/v1/publish-jobs' && r.uri.queryParameters['status'] == 'failed',
    );
    expect(failed.uri.queryParameters['dry_run'], 'false');
    expect(failed.uri.queryParameters['page_size'], '3');
    expect(failed.uri.queryParameters['phase'], 'finished');
    expect(DateTime.parse(failed.uri.queryParameters['from']!), DateTime.utc(2026, 12, 22));
    expect(
      server.requests.where((r) => r.uri.path == '/api/v1/publish-jobs' && r.uri.queryParameters['status'] == 'failed'),
      hasLength(1),
      reason: 'a rebuild must not key a new request',
    );
    expect(
      server.requests.where(
        (r) => r.uri.path == '/api/v1/publish-jobs' && r.uri.queryParameters['status'] == 'partial',
      ),
      hasLength(1),
    );

    await tester.tap(find.byKey(const ValueKey('home-account-a2')));
    await tester.pumpAndSettle();
    expect(_path(tester), '/profile/accounts/a2');

    GoRouter.of(tester.element(find.byType(ShellScreen))).go('/home');
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('home-needs-job-p1')));
    await tester.pumpAndSettle();
    expect(_path(tester), '/home/publish-jobs/p1');
  });

  testWidgets('Needs you is omitted when there is nothing to do', (tester) async {
    await _pumpHome(tester, _HomeServer(), accounts: [fakeAccount('a1', name: 'Fine')]);
    expect(find.text('Needs you'), findsNothing);
  });

  testWidgets('pull-to-refresh reloads jobs and accounts', (tester) async {
    final server = _HomeServer(openJobs: [jobSummaryJson(id: 'j1')]);
    final (:container, :adapter, :accounts) = await _pumpHome(tester, server);
    final jobRequestsBefore = server.jobRequests();
    final accountCallsBefore = accounts.calls.where((c) => c == 'list').length;
    expect(jobRequestsBefore, greaterThan(0));

    final refresh = tester.state<RefreshIndicatorState>(find.byType(RefreshIndicator)).show();
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    await tester.pumpAndSettle();
    await refresh;

    expect(server.jobRequests(), greaterThan(jobRequestsBefore));
    expect(accounts.calls.where((c) => c == 'list').length, greaterThan(accountCallsBefore));
    expect(container.read(activeWorkspaceOwnerIdProvider), isNull);
  });

  testWidgets('pull-to-refresh reloads the brand profile and AI providers while the checklist shows', (tester) async {
    final brand = _BrandRepo();
    final ai = FakeAiRepository();
    final prefs = FakeMeRepository(fakePreferences('en-US', checklistDismissed: false));
    await _pumpHome(tester, _HomeServer(), prefs: prefs, brand: brand, ai: ai, aiPresets: () async => [aiPreset()]);
    expect(find.text('Finish setting up'), findsOneWidget);
    expect(find.byKey(const ValueKey('setup-checklist-ai')), findsOneWidget);
    final getsBefore = brand.gets;
    final providerCallsBefore = ai.listProvidersCalls.length;
    expect(getsBefore, greaterThan(0));
    expect(providerCallsBefore, greaterThan(0));

    final refresh = tester.state<RefreshIndicatorState>(find.byType(RefreshIndicator)).show();
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    await tester.pumpAndSettle();
    await refresh;

    expect(brand.gets, greaterThan(getsBefore));
    expect(ai.listProvidersCalls.length, greaterThan(providerCallsBefore));
  });

  testWidgets('pull-to-refresh sends no brand profile request when the checklist is dismissed', (tester) async {
    final brand = _BrandRepo();
    final prefs = FakeMeRepository(fakePreferences('en-US', checklistDismissed: true));
    await _pumpHome(tester, _HomeServer(), prefs: prefs, brand: brand);
    expect(find.text('Finish setting up'), findsNothing);
    expect(brand.gets, 0);

    final refresh = tester.state<RefreshIndicatorState>(find.byType(RefreshIndicator)).show();
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    await tester.pumpAndSettle();
    await refresh;

    expect(brand.gets, 0);
  });

  testWidgets('Home renders in RTL', (tester) async {
    tester.view.physicalSize = const Size(400, 1600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final adapter = ScriptedAdapter(
      (o) async => ScriptedAdapter.json(200, {'data': <Object?>[], 'page': 1, 'page_size': 3, 'total': 0}),
    );
    final dio = Dio(BaseOptions(baseUrl: 'https://api.test'))..httpClientAdapter = adapter;
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          apiDioProvider.overrideWithValue(dio),
          accountsRepositoryProvider.overrideWithValue(FakeAccountsRepository([fakeAccount('a1')])),
          platformsRepositoryProvider.overrideWithValue(FakePlatformsRepository([fakePlatform()])),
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
          home: const Directionality(textDirection: TextDirection.rtl, child: HomeScreen()),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Up next'), findsOneWidget);
    expect(find.text('Nothing scheduled yet'), findsOneWidget);
    expect(find.text('Quick links'), findsOneWidget);
  });
}
