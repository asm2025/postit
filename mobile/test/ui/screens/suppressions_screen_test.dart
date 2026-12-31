import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:postit/api/exports.dart';
import 'package:postit/l10n/gen/app_localizations.dart';
import 'package:postit/state/contacts.dart';
import 'package:postit/state/providers.dart';
import 'package:postit/state/workspace.dart';
import 'package:postit/ui/screens/shell_screen.dart';
import 'package:postit/ui/screens/suppressions_screen.dart';
import 'package:postit/ui/theme/app_theme.dart';

import '../../helpers/contacts_server.dart';
import '../../helpers/fake_contacts.dart';
import '../../helpers/fake_users.dart';
import '../../helpers/fake_workspaces.dart';
import '../../helpers/harness.dart';
import '../../helpers/scripted_adapter.dart';

Future<void> _pumpSuppressions(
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
  await tester.tap(find.byKey(const ValueKey('contacts-nav-suppressions')));
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('only bounced entries offer remove to the owner; others explain why they stay', (tester) async {
    final server = ContactsServer(
      contacts: [contactJson()],
      suppressions: [
        suppressionJson(id: 's1'),
        suppressionJson(id: 's2', reason: 'unsubscribed', email: 'gone@example.com'),
        suppressionJson(id: 's3', reason: 'complained', email: 'spam@example.com'),
        suppressionJson(id: 's4', reason: 'manual', email: 'manual@example.com'),
      ],
    );
    await _pumpSuppressions(tester, server);
    expect(find.byType(SuppressionsScreen), findsOneWidget);

    expect(find.byKey(const ValueKey('suppression-remove-s1')), findsOneWidget);
    expect(find.byKey(const ValueKey('suppression-remove-s2')), findsNothing);
    expect(find.byKey(const ValueKey('suppression-remove-s3')), findsNothing);
    expect(find.byKey(const ValueKey('suppression-remove-s4')), findsNothing);
    expect(find.text('Only the contact can opt back in.'), findsOneWidget);
    expect(find.text('Complaints cannot be removed.'), findsOneWidget);
    expect(find.text('Set the contact back to subscribed to email them again.'), findsOneWidget);
    expect(find.text('bounce@example.com'), findsOneWidget);

    final contactsBefore = server.contactQueries.length;
    await tester.tap(find.byKey(const ValueKey('suppression-remove-s1')));
    await tester.pumpAndSettle();
    expect(find.text('Email this address again?'), findsOneWidget);
    expect(server.deletedSuppressions, isEmpty);
    await tester.tap(find.byKey(const ValueKey('dialog-confirm')));
    await tester.pumpAndSettle();
    expect(server.deletedSuppressions, ['s1']);
    expect(find.byKey(const ValueKey('suppression-remove-s1')), findsNothing);

    // Returning to the contacts page reloads it, so a removed bounce shows the updated status.
    await tester.tap(find.byKey(const ValueKey('contacts-nav-contacts')));
    await tester.pumpAndSettle();
    expect(server.contactQueries.length, greaterThan(contactsBefore));
  });

  testWidgets('an entry without an address shows Address not kept', (tester) async {
    final server = ContactsServer(
      suppressions: [suppressionJson(id: 's5', reason: 'unsubscribed', email: null, contactId: null)],
    );
    await _pumpSuppressions(tester, server);
    expect(find.text('Address not kept'), findsOneWidget);
    expect(find.text('Only the contact can opt back in.'), findsOneWidget);
  });

  testWidgets('suppression_not_removable shows its message on 409', (tester) async {
    final server = ContactsServer(suppressions: [suppressionJson(id: 's1')])
      ..override = (o) async => o.method == 'DELETE' && o.uri.path == '/api/v1/suppressions/s1'
          ? ScriptedAdapter.json(409, {'code': 'suppression_not_removable'})
          : null;
    await _pumpSuppressions(tester, server);
    await tester.tap(find.byKey(const ValueKey('suppression-remove-s1')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('dialog-confirm')));
    await tester.pumpAndSettle();
    expect(find.textContaining('Only a bounced address can be removed'), findsOneWidget);
    expect(find.byKey(const ValueKey('suppressions-error')), findsOneWidget);
  });

  testWidgets('a delegate sees no Remove and is told only the owner can remove it', (tester) async {
    final server = ContactsServer(suppressions: [suppressionJson(id: 's1')]);
    await _pumpSuppressions(
      tester,
      server,
      workspaces: [
        ownWorkspace(),
        delegatedWorkspace('ownerX', name: 'Owner', level: 'publish'),
      ],
      activeOwner: 'ownerX',
    );
    expect(find.text('bounce@example.com'), findsOneWidget);
    expect(find.byKey(const ValueKey('suppression-remove-s1')), findsNothing);
    expect(find.text('Only the workspace owner can remove this.'), findsOneWidget);
  });

  for (final direction in TextDirection.values) {
    testWidgets('suppressions render in ${direction.name} with the address in its own direction', (tester) async {
      final repo = FakeContactsRepository(
        suppressions: [
          SuppressionDto.fromJson({
            'id': 's1',
            'reason': 'bounced',
            'email': 'منى@example.com',
            'contact_id': 'c2',
            'at': '2030-02-01T00:00:00Z',
          }),
        ],
      );
      await tester.pumpWidget(
        ProviderScope(
          overrides: [contactsRepositoryProvider.overrideWithValue(repo)],
          child: MaterialApp(
            locale: const Locale('en'),
            supportedLocales: AppLocalizations.supportedLocales,
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            theme: buildTheme(Brightness.light),
            home: Directionality(textDirection: direction, child: const SuppressionsScreen()),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('منى@example.com'), findsOneWidget);
      expect(tester.widget<Text>(find.text('منى@example.com')).textDirection, TextDirection.rtl);
    });
  }
}
