import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:postit/api/exports.dart';
import 'package:postit/l10n/gen/app_localizations.dart';
import 'package:postit/state/contacts.dart';
import 'package:postit/state/providers.dart';
import 'package:postit/state/user_preferences.dart';
import 'package:postit/state/workspace.dart';
import 'package:postit/ui/screens/contact_detail_screen.dart';
import 'package:postit/ui/screens/contacts_screen.dart';
import 'package:postit/ui/screens/shell_screen.dart';
import 'package:postit/ui/theme/app_theme.dart';
import 'package:postit/ui/widgets/code_point_limit_formatter.dart';

import '../../helpers/contacts_server.dart';
import '../../helpers/fake_contacts.dart';
import '../../helpers/fake_users.dart';
import '../../helpers/fake_workspaces.dart';
import '../../helpers/harness.dart';
import '../../helpers/scripted_adapter.dart';

Future<void> _pumpDetail(
  WidgetTester tester,
  ContactsServer server, {
  String path = '/profile/contacts/c1',
  List<WorkspaceDto>? workspaces,
  String? activeOwner,
  String zone = 'UTC',
}) async {
  final adapter = ScriptedAdapter(server.handle);
  final dio = Dio(BaseOptions(baseUrl: 'https://api.test'))..httpClientAdapter = adapter;
  final manager = await signedInManager();
  await pumpApp(
    tester,
    size: const Size(400, 1800),
    workspaces: workspaces ?? [ownWorkspace()],
    zone: zone,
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
  GoRouter.of(tester.element(find.byType(ShellScreen))).go(path);
  await tester.pumpAndSettle();
}

void _go(WidgetTester tester, String path) => GoRouter.of(tester.element(find.byType(ShellScreen))).go(path);

String _location(WidgetTester tester) => GoRouter.of(tester.element(find.byType(ShellScreen))).state.uri.toString();

Future<void> _openEdit(WidgetTester tester) async {
  await tester.tap(find.byKey(const ValueKey('contact-edit')));
  await tester.pumpAndSettle();
}

Future<void> _save(WidgetTester tester) async {
  final save = find.byKey(const ValueKey('contact-save'));
  await tester.ensureVisible(save);
  await tester.pumpAndSettle();
  await tester.tap(save);
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('shows the contact facts and its lists from GET /contacts/:id/lists', (tester) async {
    final server = ContactsServer(
      contacts: [
        contactJson(id: 'c1', fields: {'plan': 'gold'}),
      ],
      lists: [
        contactListJson(id: 'l1', name: 'Newsletter'),
        contactListJson(id: 'l2', name: 'Customers'),
      ],
      members: {
        'l1': ['c1'],
      },
    );
    await _pumpDetail(tester, server, zone: 'Asia/Tokyo');

    expect(server.listsOfCalls, contains('c1'));
    expect(find.text('ada@example.com'), findsOneWidget);
    expect(find.text('Ada Lovelace'), findsOneWidget);
    expect(find.text('en-US'), findsOneWidget);
    expect(find.text('signup form'), findsOneWidget);
    expect(find.text('vip'), findsOneWidget);
    expect(find.text('plan'), findsOneWidget);
    expect(find.text('gold'), findsOneWidget);
    expect(find.text('Subscribed'), findsOneWidget);
    expect(find.text('Jan 1, 2030 09:00'), findsWidgets);
    expect(find.text('Newsletter'), findsOneWidget);
    expect(find.byKey(const ValueKey('contact-remove-list-l1')), findsOneWidget);
    expect(find.byKey(const ValueKey('contact-remove-list-l2')), findsNothing);
  });

  testWidgets('adds and removes list membership', (tester) async {
    final server = ContactsServer(
      contacts: [contactJson(id: 'c1')],
      lists: [
        contactListJson(id: 'l1', name: 'Newsletter'),
        contactListJson(id: 'l2', name: 'Customers'),
      ],
      members: {
        'l1': ['c1'],
      },
    );
    await _pumpDetail(tester, server);

    await tester.tap(find.byKey(const ValueKey('contact-add-list-picker')));
    await tester.pumpAndSettle();
    expect(find.text('Customers'), findsWidgets);
    await tester.tap(find.text('Customers').last);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('contact-add-list')));
    await tester.pumpAndSettle();
    expect(server.added, ['l2:c1']);
    expect(find.byKey(const ValueKey('contact-remove-list-l2')), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('contact-remove-list-l1')));
    await tester.pumpAndSettle();
    expect(server.removed, ['l1:c1']);
    expect(find.byKey(const ValueKey('contact-remove-list-l1')), findsNothing);
  });

  testWidgets('edit clears first_name sending an explicit null', (tester) async {
    final server = ContactsServer(contacts: [contactJson(id: 'c1')]);
    await _pumpDetail(tester, server);
    await _openEdit(tester);
    await tester.enterText(find.byKey(const ValueKey('contact-first-name')), '');
    await tester.pump();
    await _save(tester);

    expect(server.contactPatches.single.body, {'first_name': null});
    expect(server.contactPatches.single.body.containsKey('first_name'), isTrue);
    expect(find.text('Lovelace'), findsOneWidget);
  });

  testWidgets('email is read-only when editing and the hint is gone', (tester) async {
    final server = ContactsServer(contacts: [contactJson(id: 'c1')]);
    await _pumpDetail(tester, server);
    await _openEdit(tester);

    final email = tester.widget<TextField>(find.byKey(const ValueKey('contact-email')));
    expect(email.readOnly, isTrue);
    expect(email.controller!.text, 'ada@example.com');
    expect(find.text('If this address is already a contact, its details are updated'), findsNothing);
  });

  testWidgets('setting unsubscribed shows the warning and patches status', (tester) async {
    final server = ContactsServer(contacts: [contactJson(id: 'c1')]);
    await _pumpDetail(tester, server);
    await _openEdit(tester);
    expect(find.text('postit will not email this address again until you set it back to subscribed'), findsNothing);

    await tester.tap(find.byKey(const ValueKey('contact-status-picker')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Unsubscribed').last);
    await tester.pumpAndSettle();
    expect(find.text('postit will not email this address again until you set it back to subscribed'), findsOneWidget);
    await _save(tester);
    expect(server.contactPatches.single.body, {'status': 'unsubscribed'});
  });

  testWidgets('a delegate subscribing an owner-unsubscribed contact sees owner_only', (tester) async {
    final server =
        ContactsServer(
            contacts: [contactJson(id: 'c1', status: 'unsubscribed')],
          )
          ..override = (o) async => o.method == 'PATCH' && o.uri.path == '/api/v1/contacts/c1'
              ? ScriptedAdapter.json(403, {'code': 'owner_only'})
              : null;
    await _pumpDetail(
      tester,
      server,
      workspaces: [
        ownWorkspace(),
        delegatedWorkspace('ownerX', name: 'Owner', level: 'edit'),
      ],
      activeOwner: 'ownerX',
    );
    await _openEdit(tester);
    await tester.tap(find.byKey(const ValueKey('contact-status-picker')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Subscribed').last);
    await tester.pumpAndSettle();
    await _save(tester);
    expect(find.text('Only the owner can subscribe a contact the owner unsubscribed.'), findsOneWidget);
  });

  testWidgets('names and custom field values are capped at 256 code points', (tester) async {
    final server = ContactsServer(
      contacts: [
        contactJson(id: 'c1', fields: {'bio': 'hi'}),
      ],
    );
    await _pumpDetail(tester, server);
    await _openEdit(tester);

    for (final key in ['contact-first-name', 'contact-last-name', 'contact-field-value-0']) {
      final field = tester.widget<TextField>(find.byKey(ValueKey(key)));
      expect(field.maxLength, isNull, reason: key);
      expect(
        field.inputFormatters!.whereType<CodePointLimitFormatter>().any((f) => f.max == mergeValueMaxChars),
        isTrue,
        reason: key,
      );
    }
    await tester.enterText(find.byKey(const ValueKey('contact-first-name')), 'a' * 300);
    await tester.enterText(find.byKey(const ValueKey('contact-last-name')), 'b' * 300);
    await tester.enterText(find.byKey(const ValueKey('contact-field-value-0')), 'c' * 300);
    await tester.pump();
    expect(
      tester.widget<TextField>(find.byKey(const ValueKey('contact-first-name'))).controller!.text.runes.length,
      256,
    );
    expect(
      tester.widget<TextField>(find.byKey(const ValueKey('contact-last-name'))).controller!.text.runes.length,
      256,
    );
    expect(
      tester.widget<TextField>(find.byKey(const ValueKey('contact-field-value-0'))).controller!.text.runes.length,
      256,
    );
  });

  for (final status in ['bounced', 'complained']) {
    testWidgets('a $status contact has no status picker and saves a name without status', (tester) async {
      final server = ContactsServer(
        contacts: [contactJson(id: 'c1', status: status)],
      );
      await _pumpDetail(tester, server);
      await _openEdit(tester);

      expect(find.byKey(const ValueKey('contact-status-picker')), findsNothing);
      expect(find.text("The mail system set this status, so it can't be changed here."), findsOneWidget);
      await tester.enterText(find.byKey(const ValueKey('contact-last-name')), 'King');
      await tester.pump();
      await _save(tester);

      expect(server.contactPatches.single.body, {'last_name': 'King'});
      expect(server.contactPatches.single.body.containsKey('status'), isFalse);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }

  testWidgets('changing only a name sends neither fields nor status', (tester) async {
    final server = ContactsServer(
      contacts: [
        contactJson(id: 'c1', fields: {'plan': 'pro'}),
      ],
    );
    await _pumpDetail(tester, server);
    await _openEdit(tester);
    await tester.enterText(find.byKey(const ValueKey('contact-first-name')), 'Grace');
    await tester.pump();
    await _save(tester);

    expect(server.contactPatches.single.body, {'first_name': 'Grace'});
  });

  testWidgets('numeric and object custom fields keep their JSON types when another row changes', (tester) async {
    final fields = <String, Object?>{
      'tier': 2,
      'meta': {'a': 1},
      'plan': 'pro',
    };
    final server = ContactsServer(
      contacts: [contactJson(id: 'c1', fields: fields)],
    );
    await _pumpDetail(tester, server);
    expect(find.text('2'), findsOneWidget);
    expect(find.text('{"a":1}'), findsOneWidget);
    expect(find.text('pro'), findsOneWidget);

    await _openEdit(tester);
    expect(tester.widget<TextField>(find.byKey(const ValueKey('contact-field-value-1'))).controller!.text, '{"a":1}');
    await tester.enterText(find.byKey(const ValueKey('contact-field-value-2')), 'gold');
    await tester.pump();
    await _save(tester);

    final sent = server.contactPatches.single.body['fields'] as Map<String, Object?>;
    expect(sent, {
      'tier': 2,
      'meta': {'a': 1},
      'plan': 'gold',
    });
    expect(sent['tier'], isA<int>());
    expect(sent['meta'], isA<Map<String, Object?>>());
    expect(server.contacts.single['fields'], {
      'tier': 2,
      'meta': {'a': 1},
      'plan': 'gold',
    });
  });

  for (final zone in ['America/Los_Angeles', 'Pacific/Kiritimati']) {
    testWidgets('a consent day picked in $zone is sent as UTC midnight and shown again as that day', (tester) async {
      final server = ContactsServer(contacts: [contactJson(id: 'c1')]);
      await _pumpDetail(tester, server, zone: zone);
      await _openEdit(tester);
      expect(find.text('2030-01-01'), findsOneWidget);

      await tester.ensureVisible(find.byKey(const ValueKey('contact-consent-date')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('contact-consent-date')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('15'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('OK'));
      await tester.pumpAndSettle();
      expect(find.text('2030-01-15'), findsOneWidget);

      await _save(tester);
      expect(server.contactPatches.single.body['consent_at'], '2030-01-15T00:00:00.000Z');

      await _openEdit(tester);
      expect(find.text('2030-01-15'), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }

  testWidgets('a 422 on the email field marks the email input; an unknown field shows as form error', (tester) async {
    final server = ContactsServer(contacts: [contactJson(id: 'c1')])
      ..override = (o) async => o.method == 'PATCH' && o.uri.path == '/api/v1/contacts/c1'
          ? ScriptedAdapter.json(422, {'code': 'validation_failed', 'field': 'email'})
          : null;
    await _pumpDetail(tester, server);
    await _openEdit(tester);
    await tester.enterText(find.byKey(const ValueKey('contact-last-name')), 'King');
    await tester.pump();
    await _save(tester);

    final email = tester.widget<TextField>(find.byKey(const ValueKey('contact-email')));
    expect(email.decoration?.errorText, isNotNull);
    expect(find.text(email.decoration!.errorText!), findsOneWidget);
    expect(find.byKey(const ValueKey('contact-form-error')), findsNothing);

    server.override = (o) async => o.method == 'PATCH' && o.uri.path == '/api/v1/contacts/c1'
        ? ScriptedAdapter.json(422, {'code': 'validation_failed', 'field': 'mystery'})
        : null;
    await _save(tester);
    expect(find.byKey(const ValueKey('contact-form-error')), findsOneWidget);
    expect(find.text('The request was not valid.'), findsOneWidget);
  });

  testWidgets('a missing contact shows not found with a link to the list', (tester) async {
    final server = ContactsServer();
    await _pumpDetail(tester, server, path: '/profile/contacts/missing');
    expect(server.contactGets, contains('missing'));
    expect(find.text("This contact doesn't exist."), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('contact-back-to-list')));
    await tester.pumpAndSettle();
    expect(_location(tester), '/profile/contacts');
    expect(find.byType(ContactsScreen), findsOneWidget);
  });

  testWidgets('a saved edit shows on the contacts list without a pull to refresh', (tester) async {
    final server = ContactsServer(contacts: [contactJson(id: 'c1')]);
    final adapter = ScriptedAdapter(server.handle);
    final dio = Dio(BaseOptions(baseUrl: 'https://api.test'))..httpClientAdapter = adapter;
    final manager = await signedInManager();
    await pumpApp(
      tester,
      size: const Size(400, 1800),
      workspaces: [ownWorkspace()],
      overrides: [
        sessionManagerProvider.overrideWith((ref) async => manager),
        meProvider.overrideWith((ref) async => fakeMe(StatusDto.active)),
        apiDioProvider.overrideWithValue(dio),
      ],
    );
    _go(tester, '/profile/contacts');
    await tester.pumpAndSettle();
    expect(find.text('Ada Lovelace'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('contact-row-c1')));
    await tester.pumpAndSettle();
    await _openEdit(tester);
    await tester.enterText(find.byKey(const ValueKey('contact-last-name')), 'King');
    await tester.pump();
    final listed = server.contactQueries.length;
    await _save(tester);
    expect(server.contactPatches.single.body, {'last_name': 'King'});

    _go(tester, '/profile/contacts');
    await tester.pumpAndSettle();
    expect(server.contactQueries.length, greaterThan(listed));
    expect(find.text('Ada King'), findsOneWidget);
  });

  testWidgets('delete confirms, returns to the list without the contact, and sends no further GET for it', (
    tester,
  ) async {
    final server = ContactsServer(
      contacts: [
        contactJson(id: 'c1'),
        contactJson(id: 'c2', email: 'bob@example.com'),
      ],
    );
    final adapter = ScriptedAdapter(server.handle);
    final dio = Dio(BaseOptions(baseUrl: 'https://api.test'))..httpClientAdapter = adapter;
    final manager = await signedInManager();
    await pumpApp(
      tester,
      size: const Size(400, 1800),
      workspaces: [ownWorkspace()],
      overrides: [
        sessionManagerProvider.overrideWith((ref) async => manager),
        meProvider.overrideWith((ref) async => fakeMe(StatusDto.active)),
        apiDioProvider.overrideWithValue(dio),
      ],
    );
    _go(tester, '/profile/contacts');
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('contact-row-c1')));
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey('contact-delete')));
    await tester.pumpAndSettle();
    expect(find.text('Delete this contact?'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('dialog-cancel')));
    await tester.pumpAndSettle();
    expect(server.deletedContacts, isEmpty);

    final getsBefore = server.contactGets.where((id) => id == 'c1').length;
    await tester.tap(find.byKey(const ValueKey('contact-delete')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('dialog-confirm')));
    await tester.pumpAndSettle();

    expect(server.deletedContacts, ['c1']);
    expect(_location(tester), '/profile/contacts');
    expect(find.byKey(const ValueKey('contact-row-c1')), findsNothing);
    expect(find.byKey(const ValueKey('contact-row-c2')), findsOneWidget);
    expect(server.contactGets.where((id) => id == 'c1').length, getsBefore);
  });

  testWidgets('view level is read-only', (tester) async {
    final server = ContactsServer(
      contacts: [contactJson(id: 'c1')],
      lists: [contactListJson(id: 'l1', name: 'Newsletter')],
      members: {
        'l1': ['c1'],
      },
    );
    await _pumpDetail(
      tester,
      server,
      workspaces: [
        ownWorkspace(),
        delegatedWorkspace('ownerX', name: 'Owner', level: 'view'),
      ],
      activeOwner: 'ownerX',
    );

    expect(find.text('ada@example.com'), findsOneWidget);
    expect(find.text('Newsletter'), findsOneWidget);
    expect(find.byKey(const ValueKey('contact-edit')), findsNothing);
    expect(find.byKey(const ValueKey('contact-delete')), findsNothing);
    expect(find.byKey(const ValueKey('contact-remove-list-l1')), findsNothing);
    expect(find.byKey(const ValueKey('contact-add-list-picker')), findsNothing);
    expect(find.byKey(const ValueKey('contact-add-list')), findsNothing);
  });

  testWidgets('lists errors show retry and recover', (tester) async {
    final server = ContactsServer(
      contacts: [contactJson(id: 'c1')],
      lists: [contactListJson(id: 'l1', name: 'Newsletter')],
      members: {
        'l1': ['c1'],
      },
    );
    var fail = true;
    server.override = (o) async => fail && o.method == 'GET' && o.uri.path == '/api/v1/contacts/c1/lists'
        ? ScriptedAdapter.json(500, {'code': 'internal'})
        : null;
    await _pumpDetail(tester, server);
    expect(find.byKey(const ValueKey('contact-lists-error')), findsOneWidget);
    expect(find.byKey(const ValueKey('contact-remove-list-l1')), findsNothing);

    fail = false;
    await tester.tap(find.byKey(const ValueKey('contact-lists-retry')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('contact-remove-list-l1')), findsOneWidget);
  });

  testWidgets('an all-lists error shows retry for the picker and recovers', (tester) async {
    final server = ContactsServer(
      contacts: [contactJson(id: 'c1')],
      lists: [
        contactListJson(id: 'l1', name: 'Newsletter'),
        contactListJson(id: 'l2', name: 'Customers'),
      ],
      members: {
        'l1': ['c1'],
      },
    );
    var fail = true;
    server.override = (o) async => fail && o.method == 'GET' && o.uri.path == '/api/v1/contact-lists'
        ? ScriptedAdapter.json(500, {'code': 'internal'})
        : null;
    await _pumpDetail(tester, server);
    expect(find.byKey(const ValueKey('contact-all-lists-error')), findsOneWidget);
    expect(find.byKey(const ValueKey('contact-add-list-picker')), findsNothing);

    fail = false;
    await tester.tap(find.byKey(const ValueKey('contact-all-lists-retry')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('contact-add-list-picker')), findsOneWidget);
  });

  testWidgets('whitespace around an untouched custom field key keeps its original JSON type', (tester) async {
    final server = ContactsServer(
      contacts: [
        contactJson(id: 'c1', fields: {'tier': 2, 'plan': 'pro'}),
      ],
    );
    await _pumpDetail(tester, server);
    await _openEdit(tester);
    await tester.enterText(find.byKey(const ValueKey('contact-field-key-0')), ' tier ');
    await tester.enterText(find.byKey(const ValueKey('contact-field-value-1')), 'gold');
    await tester.pump();
    await _save(tester);

    final sent = server.contactPatches.single.body['fields'] as Map<String, Object?>;
    expect(sent['tier'], 2);
    expect(sent['tier'], isA<int>());
    expect(sent['plan'], 'gold');
  });

  testWidgets('a long list name wraps without overflow and Remove stays tappable in LTR and RTL', (tester) async {
    final longName = 'L' * 100;
    tester.view.physicalSize = const Size(360, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    for (final direction in TextDirection.values) {
      final repo = FakeContactsRepository(
        contacts: [fakeContact('c1')],
        lists: [fakeContactList('l1', name: longName, members: 1)],
        members: {
          'l1': ['c1'],
        },
      );
      await tester.pumpWidget(
        ProviderScope(
          overrides: [contactsRepositoryProvider.overrideWithValue(repo), zoneProvider.overrideWithValue('UTC')],
          child: MaterialApp(
            locale: const Locale('en'),
            supportedLocales: AppLocalizations.supportedLocales,
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            theme: buildTheme(Brightness.light),
            builder: (context, child) => Directionality(textDirection: direction, child: child!),
            home: const ContactDetailScreen(id: 'c1'),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull, reason: direction.name);
      final remove = find.byKey(const ValueKey('contact-remove-list-l1'));
      expect(remove, findsOneWidget, reason: direction.name);
      await tester.ensureVisible(remove);
      await tester.pumpAndSettle();
      await tester.tap(remove);
      await tester.pumpAndSettle();
      expect(repo.removedMembers, ['l1:c1'], reason: direction.name);
      expect(tester.takeException(), isNull, reason: direction.name);
    }
  });

  for (final direction in TextDirection.values) {
    testWidgets('contact detail renders in ${direction.name} with content in its own direction', (tester) async {
      final repo = FakeContactsRepository(
        contacts: [
          fakeContact('c1', email: 'منى@example.com', firstName: 'منى', lastName: 'علي', tags: ['عميل']),
        ],
      );
      await tester.pumpWidget(
        ProviderScope(
          overrides: [contactsRepositoryProvider.overrideWithValue(repo), zoneProvider.overrideWithValue('UTC')],
          child: MaterialApp(
            locale: const Locale('en'),
            supportedLocales: AppLocalizations.supportedLocales,
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            theme: buildTheme(Brightness.light),
            builder: (context, child) => Directionality(textDirection: direction, child: child!),
            home: const ContactDetailScreen(id: 'c1'),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('منى@example.com'), findsOneWidget);
      expect(find.text('منى علي'), findsOneWidget);
      expect(find.text('عميل'), findsOneWidget);
      expect(tester.widget<Text>(find.text('منى@example.com')).textDirection, TextDirection.rtl);
      expect(tester.widget<Text>(find.text('منى علي')).textDirection, TextDirection.rtl);
      expect(tester.widget<Text>(find.text('عميل')).textDirection, TextDirection.rtl);
    });
  }
}
