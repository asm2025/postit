import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:material_ui/material_ui.dart';
import 'package:postit/api/exports.dart';
import 'package:postit/l10n/gen/app_localizations.dart';
import 'package:postit/state/contacts.dart';
import 'package:postit/state/providers.dart';
import 'package:postit/state/workspace.dart';
import 'package:postit/ui/screens/contact_lists_screen.dart';
import 'package:postit/ui/screens/shell_screen.dart';
import 'package:postit/ui/theme/app_theme.dart';

import '../../helpers/contacts_server.dart';
import '../../helpers/fake_contacts.dart';
import '../../helpers/fake_users.dart';
import '../../helpers/fake_workspaces.dart';
import '../../helpers/harness.dart';
import '../../helpers/isolates.dart';
import '../../helpers/scripted_adapter.dart';

Future<void> _pumpListsApp(
  WidgetTester tester,
  ContactsServer server, {
  List<WorkspaceDto>? workspaces,
  String? activeOwner,
}) async {
  final adapter = ScriptedAdapter(server.handle);
  final dio = Dio(BaseOptions(baseUrl: 'https://api.test'))..httpClientAdapter = adapter;
  final manager = await signedInManager();
  await pumpApp(
    tester,
    size: const Size(400, 1400),
    workspaces: workspaces ?? [ownWorkspace()],
    overrides: [
      sessionManagerProvider.overrideWith((ref) async => manager),
      meProvider.overrideWith((ref) async => fakeMe(StatusDto.active)),
      apiDioProvider.overrideWithValue(dio),
    ],
  );
  if (activeOwner != null) {
    final container = ProviderScope.containerOf(tester.element(find.byType(ShellScreen)));
    container.read(activeWorkspaceOwnerIdProvider.notifier).switchTo(activeOwner);
    await tester.pumpAndSettle();
  }
  GoRouter.of(tester.element(find.byType(ShellScreen))).go('/profile/contacts');
  await tester.pumpAndSettle();
  await tester.tap(find.byKey(const ValueKey('contacts-nav-lists')));
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('create, rename, and delete each reload an already loaded allContactListsProvider', (tester) async {
    final server = ContactsServer(
      lists: [contactListJson(id: 'l1', name: 'Newsletter', members: 3)],
    );
    await _pumpListsApp(tester, server);
    expect(find.byType(ContactListsScreen), findsOneWidget);
    expect(find.text('3 contacts'), findsOneWidget);
    expect(server.allListQueries, greaterThan(0));
    // A listener outside the offstage contacts page keeps the provider active while lists is on top.
    final container = ProviderScope.containerOf(tester.element(find.byType(ShellScreen)));
    final sub = container.listen(allContactListsProvider, (_, _) {});
    addTearDown(sub.close);
    var allBefore = server.allListQueries;

    await tester.tap(find.byKey(const ValueKey('contact-lists-create')));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const ValueKey('contact-list-name')), 'Customers');
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('contact-list-save')));
    await tester.pumpAndSettle();
    expect(server.listCreates, [
      {'name': 'Customers'},
    ]);
    expect(server.allListQueries, greaterThan(allBefore));
    expect(find.text('Customers'), findsOneWidget);
    allBefore = server.allListQueries;

    await tester.tap(find.byKey(const ValueKey('contact-list-rename-l1')));
    await tester.pumpAndSettle();
    expect(tester.widget<TextField>(find.byKey(const ValueKey('contact-list-name'))).controller!.text, 'Newsletter');
    await tester.enterText(find.byKey(const ValueKey('contact-list-name')), 'Weekly');
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('contact-list-save')));
    await tester.pumpAndSettle();
    expect(server.listPatches.single.id, 'l1');
    expect(server.listPatches.single.body, {'name': 'Weekly'});
    expect(server.allListQueries, greaterThan(allBefore));
    expect(find.text('Weekly'), findsOneWidget);
    allBefore = server.allListQueries;

    await tester.tap(find.byKey(const ValueKey('contact-list-delete-l1')));
    await tester.pumpAndSettle();
    expect(find.textContaining('Contacts stay; they just leave the list.'), findsOneWidget);
    expect(server.listDeletes, isEmpty);
    await tester.tap(find.byKey(const ValueKey('dialog-confirm')));
    await tester.pumpAndSettle();
    expect(server.listDeletes, ['l1']);
    expect(server.allListQueries, greaterThan(allBefore));
    expect(find.text('Weekly'), findsNothing);
  });

  testWidgets('tapping a list opens the contacts filtered by it', (tester) async {
    final server = ContactsServer(
      contacts: [contactJson(id: 'c1')],
      lists: [contactListJson(id: 'l1', name: 'Newsletter', members: 3)],
      members: {
        'l1': ['c1'],
      },
    );
    await _pumpListsApp(tester, server);
    await tester.tap(find.byKey(const ValueKey('contact-list-row-l1')));
    await tester.pumpAndSettle();
    expect(GoRouter.of(tester.element(find.byType(ShellScreen))).state.uri.toString(), '/profile/contacts?list=l1');
    expect(findIsolatedText('Members of Newsletter'), findsOneWidget);
  });

  testWidgets('view level is read-only', (tester) async {
    final server = ContactsServer(
      lists: [contactListJson(id: 'l1', name: 'Newsletter')],
    );
    await _pumpListsApp(
      tester,
      server,
      workspaces: [
        ownWorkspace(),
        delegatedWorkspace('ownerX', name: 'Owner', level: 'view'),
      ],
      activeOwner: 'ownerX',
    );
    expect(find.text('Newsletter'), findsOneWidget);
    expect(find.byKey(const ValueKey('contact-lists-create')), findsNothing);
    expect(find.byKey(const ValueKey('contact-list-rename-l1')), findsNothing);
    expect(find.byKey(const ValueKey('contact-list-delete-l1')), findsNothing);
  });

  for (final direction in TextDirection.values) {
    testWidgets('contact lists render in ${direction.name} with the list name in its own direction', (tester) async {
      final repo = FakeContactsRepository(lists: [fakeContactList('l1', name: 'النشرة', members: 2)]);
      await tester.pumpWidget(
        ProviderScope(
          overrides: [contactsRepositoryProvider.overrideWithValue(repo)],
          child: MaterialApp(
            locale: const Locale('en'),
            supportedLocales: AppLocalizations.supportedLocales,
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            theme: buildTheme(Brightness.light),
            home: Directionality(textDirection: direction, child: const ContactListsScreen()),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('النشرة'), findsOneWidget);
      expect(tester.widget<Text>(find.text('النشرة')).textDirection, TextDirection.rtl);
      expect(find.text('2 contacts'), findsOneWidget);
      final onward = direction == TextDirection.rtl ? LucideIcons.chevronLeft : LucideIcons.chevronRight;
      expect(find.byIcon(onward), findsOneWidget);
    });
  }
}
