import 'dart:async';

import 'package:dio/dio.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:postit/state/workspace.dart';
import 'package:postit/api/exports.dart';
import 'package:postit/data/http/api_error.dart';
import 'package:postit/data/repositories/publishing_repository.dart';
import 'package:postit/state/accounts.dart';
import 'package:postit/state/calendar_week.dart';
import 'package:postit/state/campaigns.dart';
import 'package:postit/state/locale.dart';
import 'package:postit/state/platforms.dart';
import 'package:postit/state/providers.dart';
import 'package:postit/state/publishing.dart';
import 'package:postit/ui/screens/home_screen.dart';
import 'package:postit/ui/theme/tokens.dart';

import '../../helpers/ai_harness.dart';
import '../../helpers/fake_accounts.dart';
import '../../helpers/fake_brand_campaigns.dart';
import '../../helpers/fake_users.dart';
import '../../helpers/fake_workspaces.dart';
import '../../helpers/harness.dart';
import '../../helpers/isolates.dart';

void main() {
  Future<void> pumpShell(WidgetTester tester, {RoleDto role = RoleDto.member, Size size = const Size(400, 800)}) async {
    final manager = await signedInManager();
    final users = FakeUsersRepository([fakeUser('p1', status: StatusDto.pending), fakeUser('a1', role: RoleDto.admin)]);
    await pumpApp(
      tester,
      size: size,
      overrides: [
        sessionManagerProvider.overrideWith((ref) async => manager),
        meProvider.overrideWith((ref) async => fakeMe(StatusDto.active, role: role)),
        usersRepositoryProvider.overrideWithValue(users),
        meRepositoryProvider.overrideWithValue(FakeMeRepository(fakePreferences('en-US', timezone: 'UTC'))),
        deviceWeekLocaleProvider.overrideWithValue(const Locale('en', 'US')),
        accountsRepositoryProvider.overrideWithValue(FakeAccountsRepository(const [])),
        platformsRepositoryProvider.overrideWithValue(FakePlatformsRepository(const [])),
        campaignsRepositoryProvider.overrideWithValue(FakeCampaignsRepository(const [])),
        publishingRepositoryProvider.overrideWithValue(_EmptyPublishingRepository()),
        publishSchedulerProvider.overrideWithValue((duration, callback) => () {}),
      ],
    );
  }

  Color? textColor(WidgetTester tester, Finder text) => tester.widget<Text>(text).style?.color;

  testWidgets('members get five tabs in order with Lucide icons', (tester) async {
    await pumpShell(tester);
    expect(find.byType(NavigationBar), findsOneWidget);
    final destinations = tester.widgetList<NavigationDestination>(find.byType(NavigationDestination)).toList();
    expect(destinations.map((d) => d.label), ['Home', 'Calendar', 'New', 'Alerts', 'Profile']);
    expect(find.text('Users'), findsNothing);

    for (final icon in [
      LucideIcons.house,
      LucideIcons.calendar,
      LucideIcons.plus,
      LucideIcons.bell,
      LucideIcons.userRound,
    ]) {
      final widget = tester.widget<Icon>(find.byIcon(icon));
      expect(widget.size, 20);
    }

    expect(tester.widget<Icon>(find.byIcon(LucideIcons.house)).color, PostitTokens.light.accentStrong);
    expect(tester.widget<Icon>(find.byIcon(LucideIcons.calendar)).color, PostitTokens.light.inkMuted);
    final bar = find.byType(NavigationBar);
    expect(textColor(tester, find.descendant(of: bar, matching: find.text('Home'))), PostitTokens.light.ink);
    expect(textColor(tester, find.descendant(of: bar, matching: find.text('Calendar'))), PostitTokens.light.inkMuted);

    await tester.tap(find.descendant(of: bar, matching: find.text('Calendar')));
    await tester.pumpAndSettle();
    expect(tester.widget<Icon>(find.byIcon(LucideIcons.calendar)).color, PostitTokens.light.accentStrong);
    expect(textColor(tester, find.descendant(of: bar, matching: find.text('Calendar'))), PostitTokens.light.ink);
    expect(tester.widget<Icon>(find.byIcon(LucideIcons.house)).color, PostitTokens.light.inkMuted);
  });

  testWidgets('wide screens use a navigation rail with the five tabs', (tester) async {
    await pumpShell(tester, size: const Size(900, 700));
    expect(find.byType(NavigationRail), findsOneWidget);
    expect(find.byType(NavigationBar), findsNothing);
    final rail = tester.widget<NavigationRail>(find.byType(NavigationRail));
    expect(rail.destinations.length, 5);
    expect(rail.destinations.map((d) => (d.label as Text).data).toList(), [
      'Home',
      'Calendar',
      'New',
      'Alerts',
      'Profile',
    ]);
    expect(tester.widget<Icon>(find.byIcon(LucideIcons.house)).color, PostitTokens.light.accentStrong);
  });

  for (final size in const [Size(400, 800), Size(900, 700)]) {
    testWidgets('a page makes room for the keyboard only once at $size', (tester) async {
      await pumpShell(tester, size: size);
      tester.view.padding = const FakeViewPadding(top: 24, bottom: 20);
      tester.view.viewInsets = const FakeViewPadding(bottom: 300);
      await tester.pumpAndSettle();

      // The shell has already moved up, so a page or sheet that read the keyboard again would
      // leave a gap as tall as the keyboard above it.
      final page = find.byType(HomeScreen);
      expect(tester.getBottomLeft(page).dy, size.height - 300);
      expect(MediaQuery.viewInsetsOf(tester.element(page)).bottom, 0);
      expect(MediaQuery.paddingOf(tester.element(page)).top, 24);
    });
  }

  testWidgets('a page leaves the gesture area to the navigation bar', (tester) async {
    await pumpShell(tester);
    tester.view.padding = const FakeViewPadding(top: 24, bottom: 20);
    await tester.pumpAndSettle();
    expect(MediaQuery.paddingOf(tester.element(find.byType(HomeScreen))).bottom, 0);
  });

  testWidgets('home greets by time of day and warns the only admin', (tester) async {
    await pumpShell(tester, role: RoleDto.admin);
    expect(findIsolatedText('Good morning, Ada'), findsOneWidget);
    expect(find.textContaining('only active admin'), findsOneWidget);
    expect(find.text('Review'), findsOneWidget);
  });

  Future<void> greeting(WidgetTester tester, String name, AppLocale locale) async {
    final manager = await signedInManager();
    final me = MeDto.fromJson({...fakeMe(StatusDto.active).toJson(), 'display_name': name});
    await pumpApp(
      tester,
      overrides: [
        deviceLocaleProvider.overrideWithValue(locale),
        sessionManagerProvider.overrideWith((ref) async => manager),
        meProvider.overrideWith((ref) async => me),
      ],
    );
  }

  testWidgets('a right-to-left name in an English sentence is isolated', (tester) async {
    await greeting(tester, 'דנה', AppLocale.en);
    expect(find.text('Good morning, \u2068דנה\u2069'), findsOneWidget);
  });

  for (final size in [const Size(400, 800), const Size(900, 700)]) {
    testWidgets('the workspace banner stays below the status bar at $size', (tester) async {
      tester.view.padding = const FakeViewPadding(top: 40);
      final manager = await signedInManager();
      await pumpApp(
        tester,
        size: size,
        workspaces: [
          ownWorkspace(),
          delegatedWorkspace('ownerA', name: 'Olive'),
        ],
        overrides: [
          sessionManagerProvider.overrideWith((ref) async => manager),
          meProvider.overrideWith((ref) async => fakeMe(StatusDto.active)),
        ],
      );
      double topPadding() => MediaQuery.paddingOf(tester.element(find.byType(Scaffold).last)).top;
      expect(topPadding(), 40);

      final container = ProviderScope.containerOf(tester.element(find.byType(Scaffold).last));
      container.read(activeWorkspaceOwnerIdProvider.notifier).switchTo('ownerA');
      await tester.pumpAndSettle();

      expect(tester.getTopLeft(find.textContaining('You are working in')).dy, greaterThanOrEqualTo(40));
      expect(topPadding(), 0, reason: 'the page below must not add the status bar again');
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }

  testWidgets('returning to the app picks up workspaces granted meanwhile', (tester) async {
    final manager = await signedInManager();
    final workspaces = [ownWorkspace()];
    await pumpApp(
      tester,
      workspaces: workspaces,
      overrides: [
        sessionManagerProvider.overrideWith((ref) async => manager),
        meProvider.overrideWith((ref) async => fakeMe(StatusDto.active)),
      ],
    );
    expect(find.byType(DropdownButton<String>), findsNothing);

    workspaces.add(delegatedWorkspace('ownerA', name: 'Olive'));
    for (final state in [
      AppLifecycleState.inactive,
      AppLifecycleState.hidden,
      AppLifecycleState.paused,
      AppLifecycleState.hidden,
      AppLifecycleState.inactive,
      AppLifecycleState.resumed,
    ]) {
      tester.binding.handleAppLifecycleStateChanged(state);
    }
    await tester.pumpAndSettle();
    expect(find.byType(DropdownButton<String>), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('a failed preset request is sent again on resume and on Home refresh, a good one is not', (tester) async {
    final manager = await signedInManager();
    var calls = 0;
    var failing = true;
    await pumpApp(
      tester,
      workspaces: [ownWorkspace()],
      aiPresets: () async {
        calls++;
        if (failing) throw const ApiError(500, 'internal');
        return [aiPreset()];
      },
      overrides: [
        sessionManagerProvider.overrideWith((ref) async => manager),
        meProvider.overrideWith((ref) async => fakeMe(StatusDto.active)),
        accountsProvider.overrideWith(_NoAccounts.new),
      ],
    );
    final link = find.byKey(const ValueKey('home-link-ai'), skipOffstage: false);
    expect(calls, 1);
    expect(link, findsNothing);

    Future<void> resume() async {
      for (final state in [AppLifecycleState.inactive, AppLifecycleState.resumed]) {
        tester.binding.handleAppLifecycleStateChanged(state);
      }
      await tester.pumpAndSettle();
    }

    await resume();
    expect(calls, 2);

    failing = false;
    unawaited(tester.widget<RefreshIndicator>(find.byType(RefreshIndicator)).onRefresh());
    await tester.pumpAndSettle();
    expect(calls, 3);
    await resume();
    expect(calls, 3);
    await tester.pumpWidget(const SizedBox.shrink());
  });
}

class _NoAccounts extends AccountsNotifier {
  @override
  Future<AccountsState> build() async => const AccountsState(items: [], includeDisconnected: false);
}

class _EmptyPublishingRepository extends PublishingRepository {
  _EmptyPublishingRepository() : super(Dio(BaseOptions(baseUrl: 'https://api.test')));

  @override
  Future<List<CalendarItemDto>> getCalendar({required DateTime from, required DateTime to}) async => const [];
}
