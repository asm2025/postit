import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:postit/api/exports.dart';
import 'package:postit/state/locale.dart';
import 'package:postit/state/providers.dart';
import 'package:postit/ui/theme/tokens.dart';

import '../../helpers/fake_users.dart';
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
}
