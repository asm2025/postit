import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:postit/api/exports.dart'
    show AccountDto, AiPresetDto, MeDto, PreferencesDto, StatusDto, UpdatePreferences, WorkspaceDto;
import 'package:postit/data/repositories/me_repository.dart';
import 'package:postit/state/accounts.dart';
import 'package:postit/state/ai.dart';
import 'package:postit/state/platforms.dart';
import 'package:postit/state/providers.dart';
import 'package:postit/state/workspace.dart';
import 'package:postit/ui/screens/ai_add_provider_screen.dart';
import 'package:postit/ui/screens/ai_history_screen.dart';
import 'package:postit/ui/screens/ai_provider_detail_screen.dart';
import 'package:postit/ui/screens/ai_providers_screen.dart';
import 'package:postit/ui/screens/composer_screen.dart';
import 'package:postit/ui/screens/shell_screen.dart';

import '../../helpers/ai_harness.dart';
import '../../helpers/fake_accounts.dart';
import '../../helpers/fake_users.dart';
import '../../helpers/fake_workspaces.dart';
import '../../helpers/harness.dart';
import '../../helpers/scripted_adapter.dart';

class _Caller {
  const _Caller(
    this.name, {
    required this.workspaces,
    required this.activeOwner,
    required this.canEdit,
    required this.allAccounts,
  });
  final String name;
  final List<WorkspaceDto> workspaces;
  final String? activeOwner;
  final bool canEdit;
  final bool allAccounts;

  bool get own => activeOwner == null;
  bool get canSeeProvidersList => canEdit;
}

Map<String, Object?> _postJson() => {
  'id': 'p1',
  'kind': 'post',
  'text': 'Hello',
  'tags': <String>[],
  'media': <Object?>[],
  'targets': ['a1'],
  'overrides': <Object?>[],
  'disclose_ai_generated': false,
  'has_live_history': false,
  'status': 'draft',
  'version': 1,
  'created_at': '2026-12-29T09:00:00Z',
  'updated_at': '2026-12-29T09:00:00Z',
  'last_published': <Object?>[],
};

final _callers = [
  _Caller('owner', workspaces: [ownWorkspace()], activeOwner: null, canEdit: true, allAccounts: true),
  _Caller(
    'view',
    workspaces: [
      ownWorkspace(),
      delegatedWorkspace('ownerX', name: 'Owner', level: 'view'),
    ],
    activeOwner: 'ownerX',
    canEdit: false,
    allAccounts: false,
  ),
  _Caller(
    'edit',
    workspaces: [
      ownWorkspace(),
      delegatedWorkspace('ownerX', name: 'Owner', level: 'edit'),
    ],
    activeOwner: 'ownerX',
    canEdit: true,
    allAccounts: true,
  ),
  _Caller(
    'publish',
    workspaces: [
      ownWorkspace(),
      delegatedWorkspace('ownerX', name: 'Owner', level: 'publish'),
    ],
    activeOwner: 'ownerX',
    canEdit: true,
    allAccounts: true,
  ),
  _Caller(
    'publish-limited',
    workspaces: [
      ownWorkspace(),
      delegatedWorkspace('ownerX', name: 'Owner', level: 'publish', allAccounts: false, accountIds: ['a1']),
    ],
    activeOwner: 'ownerX',
    canEdit: true,
    allAccounts: false,
  ),
];

class _MeRepo implements MeRepository {
  @override
  Future<MeDto> get() async => fakeMe(StatusDto.active);
  @override
  Future<PreferencesDto> getPreferences() async => fakePreferences('en-US', timezone: 'UTC');
  @override
  Future<PreferencesDto> updatePreferences(UpdatePreferences body) => throw UnimplementedError();
  @override
  Future<PreferencesDto> updateCalendarWeek(Map<String, Object?> body) => throw UnimplementedError();
  @override
  Future<void> delete(String displayName) => throw UnimplementedError();
  @override
  Future<PreferencesDto> putPreferences(String locale) => throw UnimplementedError();
}

Future<ResponseBody> _serve(RequestOptions o) async {
  final path = o.uri.path;
  Map<String, Object?> page() => {'data': <Object?>[], 'page': 1, 'page_size': 20, 'total': 0};
  if (o.method == 'GET' && path == '/api/v1/media') return ScriptedAdapter.json(200, page());
  if (o.method == 'GET' && path == '/api/v1/media/usage') {
    return ScriptedAdapter.json(200, {'quota_bytes': 1000000, 'used_bytes': 0});
  }
  if (o.method == 'GET' && path == '/api/v1/posts') return ScriptedAdapter.json(200, page());
  if (o.method == 'GET' && path == '/api/v1/posts/p1') {
    return ScriptedAdapter.json(
      200,
      _postJson(),
      headers: {
        'etag': ['"v1-p1h"'],
      },
    );
  }
  if (o.method == 'GET' && path == '/api/v1/target-groups') return ScriptedAdapter.json(200, page());
  if (o.method == 'GET' && path == '/api/v1/delegations') return ScriptedAdapter.json(200, page());
  if (o.method == 'GET' && path == '/api/v1/campaigns') return ScriptedAdapter.json(200, page());
  if (o.method == 'GET' && path == '/api/v1/platforms') return ScriptedAdapter.json(200, <Object?>[]);
  return ScriptedAdapter.json(404, {'code': 'not_found', 'status': 404});
}

Future<({ProviderContainer container, FakeAiRepository repo})> _pumpCaller(
  WidgetTester tester,
  _Caller caller,
  List<AccountDto> accounts, {
  required Future<List<AiPresetDto>?> Function()? aiPresets,
}) async {
  final dio = Dio(BaseOptions(baseUrl: 'https://api.test'))..httpClientAdapter = ScriptedAdapter(_serve);
  final repo = FakeAiRepository(
    providers: [caller.own ? aiOwnerProvider(id: 'p1', name: 'My AI') : aiDelegateProvider(id: 'p1', name: 'Owner AI')],
  );
  final manager = await signedInManager();
  await pumpApp(
    tester,
    size: const Size(400, 4000),
    workspaces: caller.workspaces,
    aiPresets: aiPresets,
    overrides: [
      sessionManagerProvider.overrideWith((ref) async => manager),
      meProvider.overrideWith((ref) async => fakeMe(StatusDto.active)),
      meRepositoryProvider.overrideWithValue(_MeRepo()),
      apiDioProvider.overrideWithValue(dio),
      aiRepositoryProvider.overrideWithValue(repo),
      accountsRepositoryProvider.overrideWithValue(FakeAccountsRepository(accounts)),
      platformsRepositoryProvider.overrideWithValue(FakePlatformsRepository([fakePlatform(name: 'Social One')])),
    ],
  );
  final container = ProviderScope.containerOf(tester.element(find.byType(ShellScreen)));
  if (caller.activeOwner != null) {
    container.read(activeWorkspaceOwnerIdProvider.notifier).switchTo(caller.activeOwner!);
    await tester.pumpAndSettle();
  }
  return (container: container, repo: repo);
}

void _go(WidgetTester tester, String path) {
  GoRouter.of(tester.element(find.byType(ShellScreen))).go(path);
}

String _path(WidgetTester tester) => GoRouter.of(tester.element(find.byType(ShellScreen))).state.uri.toString();

void main() {
  for (final caller in _callers) {
    testWidgets('${caller.name} sees exactly the D6c-1 access it is allowed', (tester) async {
      final accounts = [
        fakeAccount('a1', name: 'Shop', platform: 'p1'),
        fakeAccount('a2', name: 'Cafe', platform: 'p1'),
      ];
      final (:container, :repo) = await _pumpCaller(tester, caller, accounts, aiPresets: () async => [aiPreset()]);

      // Profile and Home links: owner, edit, publish, and the limited delegate see them; view does not.
      _go(tester, '/profile');
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('profile-ai')),
        caller.canSeeProvidersList ? findsOneWidget : findsNothing,
        reason: '${caller.name} profile link',
      );
      _go(tester, '/home');
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('home-link-ai')),
        caller.canSeeProvidersList ? findsOneWidget : findsNothing,
        reason: '${caller.name} home link',
      );

      // AI providers list.
      _go(tester, '/profile/ai');
      await tester.pumpAndSettle();
      expect(find.byType(AiProvidersScreen), findsOneWidget);
      if (caller.own) {
        expect(find.byKey(const ValueKey('ai-add-provider')), findsOneWidget);
        expect(find.byKey(const ValueKey('ai-history')), findsOneWidget);
        expect(find.text('My AI'), findsOneWidget);
        expect(find.text('Stored'), findsOneWidget);
      } else if (caller.canEdit) {
        expect(find.byKey(const ValueKey('ai-add-provider')), findsNothing);
        expect(find.byKey(const ValueKey('ai-history')), findsNothing);
        expect(find.text('Owner AI'), findsOneWidget);
        expect(find.text('The workspace owner manages these providers.'), findsOneWidget);
      } else {
        expect(find.text("You need edit access to see this workspace's AI providers."), findsOneWidget);
        expect(find.byKey(const ValueKey('ai-add-provider')), findsNothing);
        expect(repo.listProvidersCalls, isEmpty);
      }

      // Owner-only routes redirect every delegate to the list.
      for (final (route, ownerScreen) in [
        ('/profile/ai/new', AiAddProviderScreen),
        ('/profile/ai/history', AiHistoryScreen),
        ('/profile/ai/p1', AiProviderDetailScreen),
      ]) {
        _go(tester, route);
        await tester.pumpAndSettle();
        if (caller.own) {
          expect(find.byType(ownerScreen), findsOneWidget, reason: route);
        } else {
          expect(_path(tester), '/profile/ai', reason: '${caller.name} $route');
          expect(find.byType(AiProvidersScreen), findsOneWidget);
        }
      }

      // store_ai_prompts is a self preference every caller sees while AI is available.
      _go(tester, '/profile/preferences');
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('store-ai-prompts')), findsOneWidget, reason: caller.name);

      // Composer AI sheet and random mode: edit and above only.
      _go(tester, '/compose/p1');
      await tester.pumpAndSettle();
      expect(find.byType(ComposerScreen), findsOneWidget);
      expect(
        find.byKey(const ValueKey('composer-ai-draft')),
        caller.canEdit ? findsOneWidget : findsNothing,
        reason: '${caller.name} Draft with AI',
      );
      if (caller.canEdit) {
        await tester.ensureVisible(find.byKey(const ValueKey('composer-ai-draft')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('composer-ai-draft')));
        await tester.pumpAndSettle();
        expect(find.byKey(const ValueKey('ai-sheet-prompt')), findsOneWidget);
        await tester.tap(find.byKey(const ValueKey('ai-sheet-close')));
        await tester.pumpAndSettle();
      }

      _go(tester, '/compose/p1?mode=ai');
      await tester.pumpAndSettle();
      if (caller.canEdit) {
        expect(find.byKey(const ValueKey('random-prompt')), findsOneWidget, reason: caller.name);
        // The limited delegate is offered only the accounts inside their limit.
        await tester.ensureVisible(find.byKey(const ValueKey('random-choose-targets')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('random-choose-targets')));
        await tester.pumpAndSettle();
        expect(find.byKey(const ValueKey('target-account-a1')), findsOneWidget);
        expect(
          find.byKey(const ValueKey('target-account-a2')),
          caller.allAccounts ? findsOneWidget : findsNothing,
          reason: caller.name,
        );
        await tester.tap(find.byKey(const ValueKey('target-picker-done')));
        await tester.pumpAndSettle();
      } else {
        expect(find.byKey(const ValueKey('random-prompt')), findsNothing);
        expect(find.byKey(const ValueKey('composer-text')), findsOneWidget);
        expect(tester.widget<TextField>(find.byKey(const ValueKey('composer-text'))).enabled, isFalse);
        expect(repo.listProvidersCalls, isEmpty);
      }
    });

    testWidgets('${caller.name} sees no AI UI when the presets answer 404', (tester) async {
      final accounts = [
        fakeAccount('a1', name: 'Shop', platform: 'p1'),
        fakeAccount('a2', name: 'Cafe', platform: 'p1'),
      ];
      final (:container, :repo) = await _pumpCaller(tester, caller, accounts, aiPresets: () async => null);
      expect(container.read(aiAvailableProvider), isFalse);

      _go(tester, '/profile');
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('profile-ai')), findsNothing);
      _go(tester, '/home');
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('home-link-ai')), findsNothing);
      _go(tester, '/profile/preferences');
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('store-ai-prompts')), findsNothing);
      _go(tester, '/compose/new?mode=ai');
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('composer-text')), findsOneWidget);
      expect(find.byKey(const ValueKey('random-prompt')), findsNothing);
      expect(find.byKey(const ValueKey('composer-ai-draft')), findsNothing);
      expect(find.text('Let AI write it'), findsNothing);
      _go(tester, '/profile/ai');
      await tester.pumpAndSettle();
      expect(find.text('AI drafting is not available on this server.'), findsOneWidget);
      _go(tester, '/profile/ai/new');
      await tester.pumpAndSettle();
      expect(find.text('AI drafting is not available on this server.'), findsOneWidget);
      expect(repo.listProvidersCalls, isEmpty);
    });
  }
}
