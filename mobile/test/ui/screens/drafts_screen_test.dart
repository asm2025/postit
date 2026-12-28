import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:postit/api/exports.dart' show StatusDto, WorkspaceDto;
import 'package:postit/l10n/gen/app_localizations.dart';
import 'package:postit/state/user_preferences.dart';
import 'package:postit/state/providers.dart';
import 'package:postit/state/workspace.dart';
import 'package:postit/ui/screens/drafts_screen.dart';
import 'package:postit/ui/screens/shell_screen.dart';
import 'package:postit/ui/theme/app_theme.dart';

import '../../helpers/fake_users.dart';
import '../../helpers/fake_workspaces.dart';
import '../../helpers/harness.dart';
import '../../helpers/scripted_adapter.dart';

Map<String, Object?> _summary(String id, {String text = 'Hello', String status = 'draft'}) => {
  'id': id,
  'kind': 'post',
  'text': text,
  'tags': <String>[],
  'disclose_ai_generated': false,
  'has_live_history': false,
  'status': status,
  'version': 1,
  'created_at': '2026-12-01T10:00:00Z',
  'updated_at': '2026-12-01T11:00:00Z',
};

ScriptedAdapter _adapter() => ScriptedAdapter((o) async {
  if (o.uri.path == '/api/v1/posts' && o.method == 'GET') {
    return ScriptedAdapter.json(200, {
      'data': [_summary('p1', text: 'First line\nsecond'), _summary('p2', text: '')],
      'page': int.tryParse(o.uri.queryParameters['page'] ?? '1') ?? 1,
      'page_size': int.tryParse(o.uri.queryParameters['page_size'] ?? '20') ?? 20,
      'total': 2,
    });
  }
  if (o.uri.path == '/api/v1/campaigns' && o.method == 'GET') {
    return ScriptedAdapter.json(200, {'data': <Object?>[], 'page': 1, 'page_size': 100, 'total': 0});
  }
  return ScriptedAdapter.json(404, {'code': 'not_found', 'status': 404});
});

Future<ProviderContainer> _openDrafts(
  WidgetTester tester,
  ScriptedAdapter adapter, {
  List<WorkspaceDto> workspaces = const [],
  String? activeOwner,
}) async {
  final dio = Dio(BaseOptions(baseUrl: 'https://api.test'))..httpClientAdapter = adapter;
  final manager = await signedInManager();
  await pumpApp(
    tester,
    size: const Size(400, 900),
    workspaces: [ownWorkspace(), ...workspaces],
    overrides: [
      sessionManagerProvider.overrideWith((ref) async => manager),
      meProvider.overrideWith((ref) async => fakeMe(StatusDto.active)),
      apiDioProvider.overrideWithValue(dio),
    ],
  );
  final container = ProviderScope.containerOf(tester.element(find.byType(ShellScreen)));
  if (activeOwner != null) {
    container.read(activeWorkspaceOwnerIdProvider.notifier).switchTo(activeOwner);
    await tester.pumpAndSettle();
  }
  await tester.tap(find.descendant(of: find.byType(NavigationBar), matching: find.text('New')));
  await tester.pumpAndSettle();
  return container;
}

void main() {
  testWidgets('defaults to the draft filter with kind=post and shows rows with fallback text', (tester) async {
    final adapter = _adapter();
    await _openDrafts(tester, adapter);

    final postsRequests = adapter.requests.where((r) => r.uri.path == '/api/v1/posts').toList();
    expect(postsRequests, isNotEmpty);
    final query = postsRequests.last.uri.queryParameters;
    expect(query['status'], 'draft');
    expect(query['kind'], 'post');
    expect(query.containsKey('campaign_id'), isFalse);

    expect(find.text('First line'), findsOneWidget);
    expect(find.text('second'), findsNothing);
    expect(find.text('No text'), findsOneWidget);
    expect(find.byKey(const ValueKey('drafts-new-post')), findsOneWidget);
    expect(find.byKey(const ValueKey('drafts-filter-draft')), findsOneWidget);
    expect(find.byKey(const ValueKey('drafts-filter-all')), findsOneWidget);
  });

  testWidgets('a status chip changes the filter request', (tester) async {
    final adapter = _adapter();
    await _openDrafts(tester, adapter);

    await tester.tap(find.byKey(const ValueKey('drafts-filter-scheduled')));
    await tester.pumpAndSettle();
    final query = adapter.requests.last.uri.queryParameters;
    expect(query['status'], 'scheduled');
    expect(query['kind'], 'post');

    await tester.ensureVisible(find.byKey(const ValueKey('drafts-filter-all')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('drafts-filter-all')));
    await tester.pumpAndSettle();
    final allQuery = adapter.requests.last.uri.queryParameters;
    expect(allQuery.containsKey('status'), isFalse);
    expect(allQuery['kind'], 'post');
  });

  testWidgets('view delegates see no New post button', (tester) async {
    final adapter = _adapter();
    await _openDrafts(
      tester,
      adapter,
      workspaces: [delegatedWorkspace('ownerX', name: 'Owner', level: 'view')],
      activeOwner: 'ownerX',
    );
    expect(find.byKey(const ValueKey('drafts-new-post')), findsNothing);
    expect(find.byKey(const ValueKey('draft-post-p1')), findsOneWidget);
  });

  testWidgets('tapping a post opens /compose/:id and New post opens /compose/new', (tester) async {
    final adapter = _adapter();
    await _openDrafts(tester, adapter);
    String path() => GoRouter.of(tester.element(find.byType(ShellScreen))).state.uri.path;

    await tester.tap(find.byKey(const ValueKey('draft-post-p1')));
    await tester.pumpAndSettle();
    expect(path(), '/compose/p1');

    await tester.tap(find.descendant(of: find.byType(NavigationBar), matching: find.text('New')));
    await tester.pumpAndSettle();
    expect(path(), '/compose');

    await tester.tap(find.byKey(const ValueKey('drafts-new-post')));
    await tester.pumpAndSettle();
    expect(path(), '/compose/new');
  });

  testWidgets('renders in RTL', (tester) async {
    final adapter = _adapter();
    final dio = Dio(BaseOptions(baseUrl: 'https://api.test'))..httpClientAdapter = adapter;
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          apiDioProvider.overrideWithValue(dio),
          workspacesProvider.overrideWith((ref) async => [ownWorkspace()]),
          clockProvider.overrideWithValue(() => DateTime(2026, 12, 10, 9)),
          zoneProvider.overrideWithValue('UTC'),
        ],
        child: MaterialApp(
          locale: const Locale('en'),
          supportedLocales: AppLocalizations.supportedLocales,
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          theme: buildTheme(Brightness.light),
          home: const Directionality(textDirection: TextDirection.rtl, child: DraftsScreen()),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('First line'), findsOneWidget);
    expect(find.byKey(const ValueKey('drafts-new-post')), findsOneWidget);
  });
}
