import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:postit/api/exports.dart'
    show AccountDto, AgentDescriptor, CalendarItemDto, CampaignDto, MediaDto, StatusDto, WorkspaceDto;
import 'package:postit/state/accounts.dart';
import 'package:postit/state/calendar_week.dart';
import 'package:postit/state/campaigns.dart';
import 'package:postit/state/media.dart';
import 'package:postit/state/platforms.dart';
import 'package:postit/state/providers.dart';
import 'package:postit/state/publishing.dart';
import 'package:postit/state/workspace.dart';
import 'package:postit/ui/screens/calendar_screen.dart';
import 'package:postit/ui/screens/shell_screen.dart';
import 'package:postit/ui/widgets/calendar_post_details_sheet.dart';

import '../../helpers/fake_accounts.dart';
import '../../helpers/fake_brand_campaigns.dart';
import '../../helpers/fake_media.dart';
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
    required this.canActJob,
  });
  final String name;
  final List<WorkspaceDto> workspaces;
  final String? activeOwner;
  final bool canEdit;
  final bool canActJob;
}

final _callers = [
  _Caller('owner', workspaces: [ownWorkspace()], activeOwner: null, canEdit: true, canActJob: true),
  _Caller(
    'view',
    workspaces: [
      ownWorkspace(),
      delegatedWorkspace('ownerX', name: 'Owner', level: 'view'),
    ],
    activeOwner: 'ownerX',
    canEdit: false,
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
    canActJob: false,
  ),
];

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

Future<ResponseBody> _serve(RequestOptions o) async {
  final path = o.uri.path;
  if (o.method == 'GET' && path == '/api/v1/calendar') {
    return ScriptedAdapter.json(200, {
      'items': [
        calendarItemJson(
          jobId: 'j1',
          postId: 'p1',
          scheduledAt: '2027-01-05T12:00:00Z',
          textHead: 'Scheduled post',
          campaignId: 'c1',
          etag: '"v1"',
          accountIds: const ['a1'],
        ),
      ],
    });
  }
  if (o.method == 'GET' && path == '/api/v1/posts/p1') {
    return ScriptedAdapter.json(
      200,
      _postJson(),
      headers: {
        'etag': ['"v1-p1h"'],
      },
    );
  }
  if (o.method == 'GET' && path == '/api/v1/publish-jobs') {
    return ScriptedAdapter.json(200, {'data': <Object?>[], 'page': 1, 'page_size': 20, 'total': 0});
  }
  return ScriptedAdapter.json(404, {'code': 'not_found', 'status': 404});
}

Future<void> _pumpCaller(
  WidgetTester tester,
  _Caller caller, {
  List<AccountDto>? accounts,
  List<AgentDescriptor>? platforms,
  List<CampaignDto>? campaigns,
  List<MediaDto>? media,
}) async {
  final dio = Dio(BaseOptions(baseUrl: 'https://api.test'))..httpClientAdapter = ScriptedAdapter(_serve);
  final manager = await signedInManager();
  final meRepo = FakeMeRepository(fakePreferences('en-US', timezone: 'UTC'));
  await pumpApp(
    tester,
    size: const Size(400, 1200),
    zone: null,
    clock: () => DateTime.utc(2027, 1, 5, 8),
    workspaces: caller.workspaces,
    overrides: [
      sessionManagerProvider.overrideWith((ref) async => manager),
      meProvider.overrideWith((ref) async => fakeMe(StatusDto.active)),
      meRepositoryProvider.overrideWithValue(meRepo),
      deviceWeekLocaleProvider.overrideWithValue(const Locale('en', 'US')),
      apiDioProvider.overrideWithValue(dio),
      accountsRepositoryProvider.overrideWithValue(
        FakeAccountsRepository(accounts ?? [fakeAccount('a1', name: 'Shop')]),
      ),
      platformsRepositoryProvider.overrideWithValue(FakePlatformsRepository(platforms ?? [fakePlatform()])),
      campaignsRepositoryProvider.overrideWithValue(
        FakeCampaignsRepository(campaigns ?? [fakeCampaign('c1', name: 'Launch')]),
      ),
      mediaRepositoryProvider.overrideWithValue(FakeMediaRepository(items: media ?? [])),
      publishSchedulerProvider.overrideWithValue((duration, callback) => () {}),
    ],
  );
  final container = ProviderScope.containerOf(tester.element(find.byType(ShellScreen)));
  if (caller.activeOwner != null) {
    container.read(activeWorkspaceOwnerIdProvider.notifier).switchTo(caller.activeOwner!);
    await tester.pumpAndSettle();
  }
  GoRouter.of(tester.element(find.byType(ShellScreen))).go('/calendar');
  await tester.pumpAndSettle();
}

String _path(WidgetTester tester) => GoRouter.of(tester.element(find.byType(ShellScreen))).state.uri.toString();

void main() {
  for (final caller in _callers) {
    testWidgets('${caller.name} sees exactly the D6d calendar actions its access allows', (tester) async {
      await _pumpCaller(tester, caller);
      expect(find.byType(CalendarScreen), findsOneWidget);
      // Switch to Month so a card and drop targets are visible together.
      await tester.tap(find.byKey(const ValueKey('calendar-view-month')));
      await tester.pumpAndSettle();

      expect(find.byKey(const ValueKey('calendar-post-j1')), findsOneWidget);
      expect(
        find.byType(LongPressDraggable<CalendarItemDto>),
        caller.canActJob ? findsOneWidget : findsNothing,
        reason: '${caller.name} drag',
      );
      expect(
        find.byType(DragTarget<CalendarItemDto>),
        caller.canActJob ? findsWidgets : findsNothing,
        reason: '${caller.name} drop targets',
      );
      expect(
        find.byKey(const ValueKey('calendar-slot-2027-01-05')),
        caller.canEdit ? findsOneWidget : findsNothing,
        reason: '${caller.name} slot compose',
      );

      await tester.tap(find.byKey(const ValueKey('calendar-post-j1')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('calendar-open-job')), findsOneWidget);
      expect(
        find.byKey(const ValueKey('calendar-move-to')),
        caller.canActJob ? findsOneWidget : findsNothing,
        reason: '${caller.name} Move to…',
      );
      final sheetTop = tester.getTopLeft(find.byType(CalendarPostDetailsSheet)).dy;
      await tester.tapAt(Offset(20, sheetTop / 2));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('calendar-open-job')), findsNothing);

      if (caller.canEdit) {
        await tester.tap(find.byKey(const ValueKey('calendar-slot-2027-01-05')));
        await tester.pumpAndSettle();
        expect(_path(tester), '/compose/new?at=2027-01-05T09:00', reason: caller.name);
      }
    });
  }
}
