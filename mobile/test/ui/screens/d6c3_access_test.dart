import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:postit/api/exports.dart' show AiPresetDto, BrandProfileDto, StatusDto, WorkspaceDto;
import 'package:postit/state/accounts.dart';
import 'package:postit/state/ai.dart';
import 'package:postit/state/brand_profile.dart';
import 'package:postit/state/platforms.dart';
import 'package:postit/state/providers.dart';
import 'package:postit/state/workspace.dart';
import 'package:postit/ui/screens/setup_wizard_screen.dart';
import 'package:postit/ui/screens/shell_screen.dart';

import '../../helpers/ai_harness.dart';
import '../../helpers/fake_accounts.dart';
import '../../helpers/fake_brand_campaigns.dart';
import '../../helpers/fake_users.dart';
import '../../helpers/fake_workspaces.dart';
import '../../helpers/harness.dart';
import '../../helpers/scripted_adapter.dart';

class _Caller {
  const _Caller(this.name, {required this.workspaces, required this.activeOwner, required this.owner});

  final String name;
  final List<WorkspaceDto> workspaces;
  final String? activeOwner;
  final bool owner;
}

final _callers = [
  _Caller('owner', workspaces: [ownWorkspace()], activeOwner: null, owner: true),
  _Caller(
    'view',
    workspaces: [
      ownWorkspace(),
      delegatedWorkspace('ownerX', name: 'Owner', level: 'view'),
    ],
    activeOwner: 'ownerX',
    owner: false,
  ),
  _Caller(
    'edit',
    workspaces: [
      ownWorkspace(),
      delegatedWorkspace('ownerX', name: 'Owner', level: 'edit'),
    ],
    activeOwner: 'ownerX',
    owner: false,
  ),
  _Caller(
    'publish',
    workspaces: [
      ownWorkspace(),
      delegatedWorkspace('ownerX', name: 'Owner', level: 'publish'),
    ],
    activeOwner: 'ownerX',
    owner: false,
  ),
  _Caller(
    'publish-limited',
    workspaces: [
      ownWorkspace(),
      delegatedWorkspace('ownerX', name: 'Owner', level: 'publish', allAccounts: false, accountIds: ['a1']),
    ],
    activeOwner: 'ownerX',
    owner: false,
  ),
];

class _FixedOwner extends ActiveWorkspaceController {
  _FixedOwner(this.initial);

  final String? initial;

  @override
  String? build() => initial;
}

class _BrandRepo extends FakeBrandProfileRepository {
  int gets = 0;

  @override
  Future<BrandProfileDto> get() {
    gets++;
    return super.get();
  }
}

class _Pumped {
  const _Pumped({required this.brand, required this.ai});

  final _BrandRepo brand;
  final FakeAiRepository ai;
}

Future<ResponseBody> _serve(RequestOptions o) async {
  if (o.method == 'GET' && o.uri.path == '/api/v1/publish-jobs') {
    return ScriptedAdapter.json(200, {'data': <Object?>[], 'page': 1, 'page_size': 20, 'total': 0});
  }
  return ScriptedAdapter.json(404, {'code': 'not_found', 'status': 404});
}

Future<_Pumped> _pumpCaller(
  WidgetTester tester,
  _Caller caller, {
  required bool setupPending,
  required bool autoSetup,
  Future<List<AiPresetDto>?> Function()? aiPresets,
}) async {
  final dio = Dio(BaseOptions(baseUrl: 'https://api.test'))..httpClientAdapter = ScriptedAdapter(_serve);
  final manager = await signedInManager();
  final brand = _BrandRepo();
  final ai = FakeAiRepository();
  final prefs = FakeMeRepository(fakePreferences('en-US', setupPending: setupPending, checklistDismissed: false));
  await pumpApp(
    tester,
    size: const Size(400, 3000),
    clock: () => DateTime.utc(2026, 12, 29, 9),
    autoSetup: autoSetup,
    workspaces: caller.workspaces,
    aiPresets: aiPresets,
    overrides: [
      sessionManagerProvider.overrideWith((ref) async => manager),
      meProvider.overrideWith((ref) async => fakeMe(StatusDto.active)),
      meRepositoryProvider.overrideWithValue(prefs),
      apiDioProvider.overrideWithValue(dio),
      accountsRepositoryProvider.overrideWithValue(FakeAccountsRepository([])),
      platformsRepositoryProvider.overrideWithValue(FakePlatformsRepository([fakePlatform(name: 'Social One')])),
      brandProfileRepositoryProvider.overrideWithValue(brand),
      aiRepositoryProvider.overrideWithValue(ai),
      activeWorkspaceOwnerIdProvider.overrideWith(() => _FixedOwner(caller.activeOwner)),
    ],
  );
  return _Pumped(brand: brand, ai: ai);
}

BuildContext _routeContext(WidgetTester tester) {
  final shell = find.byType(ShellScreen);
  if (shell.evaluate().isNotEmpty) return tester.element(shell);
  return tester.element(find.byType(SetupWizardScreen));
}

String _path(WidgetTester tester) => GoRouter.of(_routeContext(tester)).state.uri.toString();

void _go(WidgetTester tester, String path) => GoRouter.of(_routeContext(tester)).go(path);

void main() {
  for (final caller in _callers) {
    testWidgets('${caller.name}: only the owner is redirected to /setup and can open it', (tester) async {
      await _pumpCaller(tester, caller, setupPending: true, autoSetup: true, aiPresets: () async => null);

      if (caller.owner) {
        expect(_path(tester), '/setup');
        expect(find.byType(SetupWizardScreen), findsOneWidget);

        _go(tester, '/home');
        await tester.pumpAndSettle();
        expect(_path(tester), '/home');
        expect(find.byType(SetupWizardScreen), findsNothing);

        _go(tester, '/setup');
        await tester.pumpAndSettle();
        expect(_path(tester), '/setup');
        expect(find.byType(SetupWizardScreen), findsOneWidget);
      } else {
        expect(_path(tester), '/home');
        expect(find.byType(SetupWizardScreen), findsNothing);

        _go(tester, '/setup');
        await tester.pumpAndSettle();
        expect(_path(tester), '/home');
        expect(find.byType(SetupWizardScreen), findsNothing);
      }
    });

    testWidgets('${caller.name}: only the owner sees the checklist and loads its sources', (tester) async {
      final p = await _pumpCaller(
        tester,
        caller,
        setupPending: false,
        autoSetup: false,
        aiPresets: () async => [aiPreset()],
      );

      expect(_path(tester), '/home');
      if (caller.owner) {
        expect(find.text('Finish setting up'), findsOneWidget);
        expect(find.byKey(const ValueKey('setup-checklist-brand')), findsOneWidget);
        expect(p.brand.gets, greaterThan(0));
        expect(p.ai.listProvidersCalls, isNotEmpty);
      } else {
        expect(find.text('Finish setting up'), findsNothing);
        expect(find.byKey(const ValueKey('setup-checklist-brand')), findsNothing);
        expect(p.brand.gets, 0);
        expect(p.ai.listProvidersCalls, isEmpty);
      }
    });
  }
}
