import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:postit/api/exports.dart' show AccountDto, StatusDto, WorkspaceDto;
import 'package:postit/state/accounts.dart';
import 'package:postit/state/brand_profile.dart';
import 'package:postit/state/campaigns.dart';
import 'package:postit/state/platforms.dart';
import 'package:postit/state/providers.dart';
import 'package:postit/state/workspace.dart';
import 'package:postit/ui/screens/brand_profile_screen.dart';
import 'package:postit/ui/screens/campaigns_screen.dart';
import 'package:postit/ui/screens/composer_screen.dart';
import 'package:postit/ui/screens/drafts_screen.dart';
import 'package:postit/ui/screens/history_screen.dart';
import 'package:postit/ui/screens/media_library_screen.dart';
import 'package:postit/ui/screens/publish_job_screen.dart';
import 'package:postit/ui/screens/queue_screen.dart';
import 'package:postit/ui/screens/shell_screen.dart';

import '../../helpers/fake_accounts.dart';
import '../../helpers/fake_brand_campaigns.dart';
import '../../helpers/fake_publishing.dart';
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
    required this.canLive,
    required this.canActJob,
  });
  final String name;
  final List<WorkspaceDto> workspaces;
  final String? activeOwner;
  final bool canEdit;
  final bool canLive;
  final bool canActJob;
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
  _Caller('owner', workspaces: [ownWorkspace()], activeOwner: null, canEdit: true, canLive: true, canActJob: true),
  _Caller(
    'view',
    workspaces: [
      ownWorkspace(),
      delegatedWorkspace('ownerX', name: 'Owner', level: 'view'),
    ],
    activeOwner: 'ownerX',
    canEdit: false,
    canLive: false,
    canActJob: false,
  ),
  _Caller(
    'edit',
    workspaces: [
      ownWorkspace(),
      delegatedWorkspace('ownerX', name: 'Owner', level: 'edit'),
    ],
    activeOwner: 'ownerX',
    canEdit: true,
    canLive: false,
    canActJob: false,
  ),
  _Caller(
    'publish',
    workspaces: [
      ownWorkspace(),
      delegatedWorkspace('ownerX', name: 'Owner', level: 'publish'),
    ],
    activeOwner: 'ownerX',
    canEdit: true,
    canLive: true,
    canActJob: true,
  ),
  _Caller(
    'publish-limited',
    workspaces: [
      ownWorkspace(),
      delegatedWorkspace('ownerX', name: 'Owner', level: 'publish', allAccounts: false, accountIds: ['a1']),
    ],
    activeOwner: 'ownerX',
    canEdit: true,
    canLive: true,
    canActJob: false,
  ),
];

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
  if (o.method == 'POST' && (path == '/api/v1/posts/validate' || path == '/api/v1/posts/p1/validate')) {
    return ScriptedAdapter.json(200, {'valid': true, 'violations': <Object?>[], 'targets': <Object?>[]});
  }
  if (o.method == 'GET' && path == '/api/v1/publish-jobs') return ScriptedAdapter.json(200, page());
  if (o.method == 'GET' && path == '/api/v1/publish-jobs/j1') {
    return ScriptedAdapter.json(
      200,
      jobJson(
        deliveries: [deliveryJson(id: 'd1', accountId: 'a1')],
      ),
      headers: {
        'etag': ['"v1-j1h"'],
      },
    );
  }
  if (o.method == 'GET' && path == '/api/v1/delegations') return ScriptedAdapter.json(200, page());
  return ScriptedAdapter.json(404, {'code': 'not_found', 'status': 404});
}

Future<ProviderContainer> _pumpCaller(WidgetTester tester, _Caller caller, List<AccountDto> accounts) async {
  final dio = Dio(BaseOptions(baseUrl: 'https://api.test'))..httpClientAdapter = ScriptedAdapter(_serve);
  final manager = await signedInManager();
  await pumpApp(
    tester,
    size: const Size(400, 3000),
    clock: () => DateTime.utc(2026, 12, 29, 9),
    workspaces: caller.workspaces,
    overrides: [
      sessionManagerProvider.overrideWith((ref) async => manager),
      meProvider.overrideWith((ref) async => fakeMe(StatusDto.active)),
      apiDioProvider.overrideWithValue(dio),
      accountsRepositoryProvider.overrideWithValue(FakeAccountsRepository(accounts)),
      platformsRepositoryProvider.overrideWithValue(FakePlatformsRepository([fakePlatform(name: 'Social One')])),
      campaignsRepositoryProvider.overrideWithValue(FakeCampaignsRepository([fakeCampaign('c1', name: 'Launch')])),
      brandProfileRepositoryProvider.overrideWithValue(FakeBrandProfileRepository()),
    ],
  );
  final container = ProviderScope.containerOf(tester.element(find.byType(ShellScreen)));
  if (caller.activeOwner != null) {
    container.read(activeWorkspaceOwnerIdProvider.notifier).switchTo(caller.activeOwner!);
    await tester.pumpAndSettle();
  }
  return container;
}

void _go(WidgetTester tester, String path) {
  GoRouter.of(tester.element(find.byType(ShellScreen))).go(path);
}

String _path(WidgetTester tester) => GoRouter.of(tester.element(find.byType(ShellScreen))).state.uri.toString();

void main() {
  for (final caller in _callers) {
    testWidgets('${caller.name} sees exactly the D6b actions its access allows', (tester) async {
      final accounts = [fakeAccount('a1', name: 'Shop', platform: 'p1')];
      await _pumpCaller(tester, caller, accounts);

      // Media library.
      _go(tester, '/profile/media');
      await tester.pumpAndSettle();
      expect(find.byType(MediaLibraryScreen), findsOneWidget);
      expect(find.byKey(const ValueKey('media-upload')), caller.canEdit ? findsOneWidget : findsNothing);

      // Brand profile.
      _go(tester, '/profile/brand');
      await tester.pumpAndSettle();
      expect(find.byType(BrandProfileScreen), findsOneWidget);
      expect(find.byKey(const ValueKey('brand-save')), caller.canEdit ? findsOneWidget : findsNothing);

      // Campaigns.
      _go(tester, '/profile/campaigns');
      await tester.pumpAndSettle();
      expect(find.byType(CampaignsScreen), findsOneWidget);
      expect(find.byKey(const ValueKey('campaigns-create')), caller.canEdit ? findsOneWidget : findsNothing);

      // Drafts.
      _go(tester, '/compose');
      await tester.pumpAndSettle();
      expect(find.byType(DraftsScreen), findsOneWidget);
      expect(find.byKey(const ValueKey('drafts-new-post')), caller.canEdit ? findsOneWidget : findsNothing);

      // Composer.
      _go(tester, '/compose/p1');
      await tester.pumpAndSettle();
      expect(find.byType(ComposerScreen), findsOneWidget);
      final textField = tester.widget<TextField>(find.byKey(const ValueKey('composer-text')));
      expect(textField.enabled, caller.canEdit);
      expect(find.byKey(const ValueKey('composer-save')), caller.canEdit ? findsOneWidget : findsNothing);
      expect(find.byKey(const ValueKey('composer-publish')), caller.canEdit ? findsOneWidget : findsNothing);

      // Publish sheet (opened from the composer).
      if (caller.canEdit) {
        await tester.ensureVisible(find.byKey(const ValueKey('composer-publish')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('composer-publish')));
        await tester.pumpAndSettle();
        expect(find.byKey(const ValueKey('publish-submit')), findsOneWidget, reason: caller.name);
        final dry = tester.widget<SwitchListTile>(find.byKey(const ValueKey('publish-dry-run')));
        expect(dry.onChanged != null, caller.canLive, reason: caller.name);
        await tester.ensureVisible(find.byKey(const ValueKey('publish-cancel')));
        await tester.tap(find.byKey(const ValueKey('publish-cancel')));
        await tester.pumpAndSettle();
      }

      // Queue.
      _go(tester, '/home/queue');
      await tester.pumpAndSettle();
      expect(find.byType(QueueScreen), findsOneWidget);
      expect(find.byKey(const ValueKey('queue-new-post')), caller.canEdit ? findsOneWidget : findsNothing);

      // History.
      _go(tester, '/home/history');
      await tester.pumpAndSettle();
      expect(find.byType(HistoryScreen), findsOneWidget);
      expect(find.text('Nothing has gone out yet.'), findsOneWidget);

      // Job detail.
      _go(tester, '/home/publish-jobs/j1');
      await tester.pumpAndSettle();
      expect(find.byType(PublishJobScreen), findsOneWidget);
      expect(find.byKey(const ValueKey('job-reschedule')), caller.canActJob ? findsOneWidget : findsNothing);
      expect(find.byKey(const ValueKey('job-cancel')), caller.canActJob ? findsOneWidget : findsNothing);
      expect(find.byKey(const ValueKey('delivery-cancel-d1')), caller.canActJob ? findsOneWidget : findsNothing);
      expect(_path(tester), '/home/publish-jobs/j1');
    });
  }
}
