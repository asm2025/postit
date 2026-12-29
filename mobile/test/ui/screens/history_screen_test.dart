import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:postit/api/exports.dart' show StatusDto;
import 'package:postit/l10n/gen/app_localizations.dart';
import 'package:postit/state/accounts.dart';
import 'package:postit/state/campaigns.dart';
import 'package:postit/state/platforms.dart';
import 'package:postit/state/providers.dart';
import 'package:postit/state/user_preferences.dart';
import 'package:postit/state/workspace.dart';
import 'package:postit/ui/screens/history_screen.dart';
import 'package:postit/ui/screens/shell_screen.dart';
import 'package:postit/ui/theme/app_theme.dart';

import '../../helpers/fake_accounts.dart';
import '../../helpers/fake_brand_campaigns.dart';
import '../../helpers/fake_publishing.dart';
import '../../helpers/fake_users.dart';
import '../../helpers/fake_workspaces.dart';
import '../../helpers/harness.dart';
import '../../helpers/scripted_adapter.dart';

Future<ScriptedAdapter> _pumpHistory(WidgetTester tester, {required List<Map<String, Object?>> summaries}) async {
  final adapter = ScriptedAdapter((o) async {
    if (o.uri.path == '/api/v1/publish-jobs' && o.method == 'GET') {
      return ScriptedAdapter.json(200, {'data': summaries, 'page': 1, 'page_size': 20, 'total': summaries.length});
    }
    return ScriptedAdapter.json(404, {'code': 'not_found', 'status': 404});
  });
  final dio = Dio(BaseOptions(baseUrl: 'https://api.test'))..httpClientAdapter = adapter;
  final manager = await signedInManager();
  await pumpApp(
    tester,
    size: const Size(400, 1200),
    workspaces: [ownWorkspace()],
    overrides: [
      sessionManagerProvider.overrideWith((ref) async => manager),
      meProvider.overrideWith((ref) async => fakeMe(StatusDto.active)),
      apiDioProvider.overrideWithValue(dio),
      accountsRepositoryProvider.overrideWithValue(FakeAccountsRepository([fakeAccount('a1', name: 'Shop')])),
      platformsRepositoryProvider.overrideWithValue(FakePlatformsRepository([fakePlatform(name: 'Social One')])),
      campaignsRepositoryProvider.overrideWithValue(FakeCampaignsRepository()),
    ],
  );
  GoRouter.of(tester.element(find.byType(ShellScreen))).go('/home/history');
  await tester.pumpAndSettle();
  return adapter;
}

void main() {
  testWidgets('history lists finished jobs and its status filter only offers finished statuses', (tester) async {
    final adapter = await _pumpHistory(
      tester,
      summaries: [
        jobSummaryJson(id: 'j1', textHead: 'Published one', status: 'published'),
        jobSummaryJson(id: 'j2', textHead: 'Partly one', status: 'partial'),
      ],
    );

    final first = adapter.requests.firstWhere(
      (r) =>
          r.uri.path == '/api/v1/publish-jobs' &&
          r.uri.queryParameters['phase'] == 'finished' &&
          r.uri.queryParameters['page_size'] == '20',
    );
    expect(first.uri.path, '/api/v1/publish-jobs');
    expect(first.uri.queryParameters['phase'], 'finished');
    expect(find.text('History'), findsOneWidget);
    expect(find.text('Posts that have gone out, or stopped.'), findsOneWidget);
    expect(find.text('Published one'), findsOneWidget);
    expect(find.text('Partly one'), findsOneWidget);
    expect(find.byKey(const ValueKey('queue-new-post')), findsNothing);

    await tester.tap(find.byKey(const ValueKey('job-filter-status')));
    await tester.pumpAndSettle();
    expect(find.text('Partly published'), findsWidgets);
    expect(find.text('Publishing'), findsNothing);
    await tester.tap(find.text('Published').last);
    await tester.pumpAndSettle();
    expect(
      adapter.requests
          .lastWhere((r) => r.uri.path == '/api/v1/publish-jobs' && r.uri.queryParameters['page_size'] == '20')
          .uri
          .queryParameters['status'],
      'published',
    );
    expect(
      adapter.requests
          .lastWhere((r) => r.uri.path == '/api/v1/publish-jobs' && r.uri.queryParameters['page_size'] == '20')
          .uri
          .queryParameters['phase'],
      'finished',
    );
  });

  testWidgets('the empty history says nothing has gone out', (tester) async {
    await _pumpHistory(tester, summaries: const []);
    expect(find.text('Nothing has gone out yet.'), findsOneWidget);
    expect(find.byKey(const ValueKey('queue-new-post')), findsNothing);
  });

  testWidgets('history renders in RTL', (tester) async {
    tester.view.physicalSize = const Size(400, 1200);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final adapter = ScriptedAdapter(
      (o) async => ScriptedAdapter.json(200, {
        'data': [jobSummaryJson(id: 'j1', textHead: 'Done', status: 'published')],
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
          builder: (_, _) => const Directionality(textDirection: TextDirection.rtl, child: HistoryScreen()),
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
    expect(find.text('History'), findsOneWidget);
    expect(find.byKey(const ValueKey('job-row-j1')), findsOneWidget);
  });
}
