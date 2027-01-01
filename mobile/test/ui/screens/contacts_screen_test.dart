import 'dart:async';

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
import 'package:postit/state/validation.dart';
import 'package:postit/state/workspace.dart';
import 'package:postit/ui/screens/contact_detail_screen.dart';
import 'package:postit/ui/screens/contact_lists_screen.dart';
import 'package:postit/ui/screens/contacts_screen.dart';
import 'package:postit/ui/screens/shell_screen.dart';
import 'package:postit/ui/theme/app_theme.dart';
import 'package:postit/ui/widgets/code_point_limit_formatter.dart';
import 'package:postit/ui/widgets/contact_form_sheet.dart';

import '../../helpers/contacts_server.dart';
import '../../helpers/fake_contacts.dart';
import '../../helpers/fake_users.dart';
import '../../helpers/fake_workspaces.dart';
import '../../helpers/harness.dart';
import '../../helpers/isolates.dart';
import '../../helpers/scripted_adapter.dart';

class _Delay {
  _Delay(this.duration, this.callback);
  final Duration duration;
  final void Function() callback;
  bool canceled = false;
}

class _Scheduler {
  final jobs = <_Delay>[];

  ScheduleCancel schedule(Duration duration, void Function() callback) {
    final job = _Delay(duration, callback);
    jobs.add(job);
    return () {
      job.canceled = true;
      jobs.remove(job);
    };
  }

  void fireAll() {
    final run = [...jobs];
    jobs.clear();
    for (final job in run) {
      if (!job.canceled) job.callback();
    }
  }
}

Future<void> _pumpContactsApp(
  WidgetTester tester,
  ContactsServer server, {
  List<WorkspaceDto>? workspaces,
  String? activeOwner,
  _Scheduler? scheduler,
  Size size = const Size(400, 1600),
}) async {
  final adapter = ScriptedAdapter(server.handle);
  final dio = Dio(BaseOptions(baseUrl: 'https://api.test'))..httpClientAdapter = adapter;
  final manager = await signedInManager();
  await pumpApp(
    tester,
    size: size,
    workspaces: workspaces ?? [ownWorkspace()],
    overrides: [
      sessionManagerProvider.overrideWith((ref) async => manager),
      meProvider.overrideWith((ref) async => fakeMe(StatusDto.active)),
      apiDioProvider.overrideWithValue(dio),
      if (scheduler != null) validationSchedulerProvider.overrideWithValue(scheduler.schedule),
    ],
  );
  if (activeOwner != null) {
    final container = ProviderScope.containerOf(tester.element(find.byType(ShellScreen)));
    container.read(activeWorkspaceOwnerIdProvider.notifier).switchTo(activeOwner);
    await tester.pumpAndSettle();
  }
}

void _go(WidgetTester tester, String path) => GoRouter.of(tester.element(find.byType(ShellScreen))).go(path);

String _location(WidgetTester tester) => GoRouter.of(tester.element(find.byType(ShellScreen))).state.uri.toString();

void main() {
  testWidgets('search is debounced 300ms, trimmed, and capped at 100 code points', (tester) async {
    final scheduler = _Scheduler();
    final server = ContactsServer(contacts: [contactJson()]);
    await _pumpContactsApp(tester, server, scheduler: scheduler);
    _go(tester, '/profile/contacts');
    await tester.pumpAndSettle();

    final search = find.byKey(const ValueKey('contacts-search'));
    final field = tester.widget<TextField>(search);
    expect(field.maxLength, isNull);
    expect(field.inputFormatters!, contains(isA<CodePointLimitFormatter>()));

    await tester.enterText(search, ' ada ');
    await tester.pump();
    expect(server.contactQueries.where((q) => q.containsKey('q')), isEmpty);
    expect(scheduler.jobs, hasLength(1));
    expect(scheduler.jobs.single.duration, const Duration(milliseconds: 300));
    scheduler.fireAll();
    await tester.pumpAndSettle();
    expect(server.contactQueries.last['q'], 'ada');

    await tester.enterText(search, 'a' * 120);
    await tester.pump();
    expect(tester.widget<TextField>(search).controller!.text.runes.length, 100);
    expect(server.contactQueries.length, 2);
    scheduler.fireAll();
    await tester.pumpAndSettle();
    expect(server.contactQueries.last['q'], 'a' * 100);
  });

  testWidgets('typing a tag sends one request after 300ms', (tester) async {
    final scheduler = _Scheduler();
    final server = ContactsServer(contacts: [contactJson()]);
    await _pumpContactsApp(tester, server, scheduler: scheduler);
    _go(tester, '/profile/contacts');
    await tester.pumpAndSettle();
    final before = server.contactQueries.length;

    final tag = find.byKey(const ValueKey('contacts-tag-filter'));
    await tester.enterText(tag, 'v');
    await tester.pump();
    await tester.enterText(tag, ' vip ');
    await tester.pump();
    expect(scheduler.jobs, hasLength(1));
    expect(server.contactQueries.length, before);
    scheduler.fireAll();
    await tester.pumpAndSettle();
    expect(server.contactQueries.length, before + 1);
    expect(server.contactQueries.last['tag'], 'vip');
  });

  testWidgets('initialListId filters on open; list header shows name and count and clears', (tester) async {
    final server = ContactsServer(
      contacts: [contactJson(id: 'c1', email: 'ada@example.com')],
      lists: [
        contactListJson(id: 'l1', name: 'Newsletter', members: 3),
        contactListJson(id: 'l2', name: 'Customers'),
      ],
      members: {
        'l1': ['c1'],
      },
    );
    await _pumpContactsApp(tester, server);
    _go(tester, '/profile/contacts?list=l1');
    await tester.pumpAndSettle();

    expect(server.contactQueries.first['list_id'], 'l1');
    expect(findIsolatedText('Members of Newsletter'), findsOneWidget);
    expect(find.text('3 contacts'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('contacts-clear-list')));
    await tester.pumpAndSettle();
    expect(findIsolatedText('Members of Newsletter'), findsNothing);
    expect(server.contactQueries.last.containsKey('list_id'), isFalse);
    expect(_location(tester), '/profile/contacts');
  });

  testWidgets('choosing Any list from the dropdown clears the list query parameter', (tester) async {
    final server = ContactsServer(
      contacts: [contactJson(id: 'c1')],
      lists: [contactListJson(id: 'l1', name: 'Newsletter')],
      members: {
        'l1': ['c1'],
      },
    );
    await _pumpContactsApp(tester, server);
    _go(tester, '/profile/contacts?list=l1');
    await tester.pumpAndSettle();
    expect(_location(tester), '/profile/contacts?list=l1');

    await tester.tap(find.byKey(const ValueKey('contacts-list-filter')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Any list').last);
    await tester.pumpAndSettle();
    expect(_location(tester), '/profile/contacts');
    expect(findIsolatedText('Members of Newsletter'), findsNothing);
    expect(server.contactQueries.last.containsKey('list_id'), isFalse);
  });

  testWidgets('a pending list filter shows a loading state instead of Any list', (tester) async {
    final gate = Completer<ResponseBody>();
    final server = ContactsServer(
      contacts: [contactJson()],
      lists: [contactListJson(id: 'l1', name: 'Newsletter', members: 3)],
      members: {
        'l1': ['c1'],
      },
    );
    server.override = (o) async {
      if (o.method == 'GET' && o.uri.path == '/api/v1/contact-lists') return await gate.future;
      return null;
    };
    await _pumpContactsApp(tester, server);
    _go(tester, '/profile/contacts?list=l1');
    await tester.pump();
    await tester.pump();
    expect(find.text('Loading list…'), findsOneWidget);
    expect(find.text('Any list'), findsNothing);

    gate.complete(
      ScriptedAdapter.json(200, {
        'data': [contactListJson(id: 'l1', name: 'Newsletter', members: 3)],
        'page': 1,
        'page_size': 100,
        'total': 1,
      }),
    );
    await tester.pumpAndSettle();
    expect(find.text('Loading list…'), findsNothing);
    expect(findIsolatedText('Members of Newsletter'), findsOneWidget);
  });

  testWidgets('a lists error with a list filter shows unavailable, surfaces retry, and keeps clear reachable', (
    tester,
  ) async {
    final server = ContactsServer(
      contacts: [contactJson(id: 'c1')],
      lists: [contactListJson(id: 'l1', name: 'Newsletter', members: 3)],
      members: {
        'l1': ['c1'],
      },
    );
    var fail = true;
    server.override = (o) async => fail && o.method == 'GET' && o.uri.path == '/api/v1/contact-lists'
        ? ScriptedAdapter.json(500, {'code': 'internal'})
        : null;
    await _pumpContactsApp(tester, server);
    _go(tester, '/profile/contacts?list=l1');
    await tester.pumpAndSettle();

    expect(find.text('Any list'), findsNothing);
    expect(find.text('List unavailable'), findsWidgets);
    expect(find.byKey(const ValueKey('contacts-list-header')), findsOneWidget);
    expect(find.byKey(const ValueKey('contacts-clear-list')), findsOneWidget);
    expect(find.byKey(const ValueKey('contacts-lists-error')), findsOneWidget);
    expect(find.byKey(const ValueKey('contacts-lists-retry')), findsOneWidget);
    expect(server.contactQueries.last['list_id'], 'l1');

    await tester.ensureVisible(find.byKey(const ValueKey('contacts-clear-list')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('contacts-clear-list')));
    await tester.pumpAndSettle();
    expect(_location(tester), '/profile/contacts');
    expect(server.contactQueries.last.containsKey('list_id'), isFalse);
    expect(find.byKey(const ValueKey('contacts-list-header')), findsNothing);

    _go(tester, '/profile/contacts?list=l1');
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('contacts-list-header')), findsOneWidget);
    fail = false;
    await tester.ensureVisible(find.byKey(const ValueKey('contacts-lists-retry')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('contacts-lists-retry')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('contacts-lists-error')), findsNothing);
    expect(findIsolatedText('Members of Newsletter'), findsOneWidget);
    expect(server.contactQueries.last['list_id'], 'l1');
  });

  testWidgets('list dropdown and status chips filter, and Any status clears', (tester) async {
    final server = ContactsServer(
      contacts: [
        contactJson(id: 'c1', email: 'ada@example.com', status: 'subscribed'),
        contactJson(id: 'c2', email: 'bob@example.com', status: 'bounced'),
      ],
      lists: [
        contactListJson(id: 'l1', name: 'Newsletter'),
        contactListJson(id: 'l2', name: 'Customers'),
      ],
    );
    await _pumpContactsApp(tester, server);
    _go(tester, '/profile/contacts');
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey('contacts-list-filter')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Newsletter').last);
    await tester.pumpAndSettle();
    expect(server.contactQueries.last['list_id'], 'l1');

    await tester.ensureVisible(find.byKey(const ValueKey('contacts-status-bounced')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('contacts-status-bounced')));
    await tester.pumpAndSettle();
    expect(server.contactQueries.last['status'], 'bounced');
    expect(server.contactQueries.last['list_id'], 'l1');

    await tester.ensureVisible(find.byKey(const ValueKey('contacts-status-all')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('contacts-status-all')));
    await tester.pumpAndSettle();
    expect(server.contactQueries.last.containsKey('status'), isFalse);
  });

  testWidgets('a filter on a list that was just deleted clears without an exception', (tester) async {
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
    await _pumpContactsApp(tester, server);
    _go(tester, '/profile/contacts?list=l1');
    await tester.pumpAndSettle();
    expect(findIsolatedText('Members of Newsletter'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('contacts-nav-lists')));
    await tester.pumpAndSettle();
    expect(find.byType(ContactListsScreen), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('contact-list-delete-l1')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('dialog-confirm')));
    await tester.pumpAndSettle();
    expect(server.listDeletes, ['l1']);
    expect(tester.takeException(), isNull);

    _go(tester, '/profile/contacts');
    await tester.pumpAndSettle();
    expect(findIsolatedText('Members of Newsletter'), findsNothing);
    expect(tester.takeException(), isNull);
    expect(server.contactQueries.last.containsKey('list_id'), isFalse);
  });

  testWidgets('tapping lists filters the mounted contacts, a second list, and the same list after clearing', (
    tester,
  ) async {
    final server = ContactsServer(
      contacts: [
        contactJson(id: 'c1', email: 'ada@example.com'),
        contactJson(id: 'c2', email: 'bob@example.com'),
      ],
      lists: [
        contactListJson(id: 'l1', name: 'Newsletter'),
        contactListJson(id: 'l2', name: 'Customers'),
      ],
      members: {
        'l1': ['c1'],
        'l2': ['c2'],
      },
    );
    await _pumpContactsApp(tester, server);
    _go(tester, '/profile/contacts');
    await tester.pumpAndSettle();

    Future<void> tapList(String id, String name) async {
      await tester.tap(find.byKey(const ValueKey('contacts-nav-lists')));
      await tester.pumpAndSettle();
      expect(find.byType(ContactListsScreen), findsOneWidget);
      await tester.tap(find.byKey(ValueKey('contact-list-row-$id')));
      await tester.pumpAndSettle();
      expect(_location(tester), '/profile/contacts?list=$id');
      expect(findIsolatedText('Members of $name'), findsOneWidget);
      expect(server.contactQueries.last['list_id'], id);
    }

    await tapList('l1', 'Newsletter');
    await tapList('l2', 'Customers');

    await tester.ensureVisible(find.byKey(const ValueKey('contacts-clear-list')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('contacts-clear-list')));
    await tester.pumpAndSettle();
    expect(findIsolatedText('Members of Customers'), findsNothing);

    await tapList('l1', 'Newsletter');
  });

  testWidgets('create contact requires consent source, says addresses update, and opens the created contact', (
    tester,
  ) async {
    final server = ContactsServer();
    await _pumpContactsApp(tester, server);
    _go(tester, '/profile/contacts');
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey('contacts-add')));
    await tester.pumpAndSettle();
    expect(find.text('If this address is already a contact, its details are updated'), findsOneWidget);

    await tester.enterText(find.byKey(const ValueKey('contact-email')), 'new@example.com');
    await tester.pump();
    final save = find.byKey(const ValueKey('contact-save'));
    expect(tester.widget<FilledButton>(save).onPressed, isNull);

    await tester.enterText(find.byKey(const ValueKey('contact-consent-source')), 'signup form');
    await tester.pump();
    expect(tester.widget<FilledButton>(save).onPressed, isNotNull);

    await tester.enterText(find.byKey(const ValueKey('contact-first-name')), 'Nia');
    await tester.enterText(find.byKey(const ValueKey('contact-tag-input')), 'vip');
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('contact-add-tag')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('contact-add-field')));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const ValueKey('contact-field-key-0')), 'plan');
    await tester.enterText(find.byKey(const ValueKey('contact-field-value-0')), 'pro');
    await tester.pump();
    await tester.ensureVisible(save);
    await tester.pumpAndSettle();
    await tester.tap(save);
    await tester.pumpAndSettle();

    expect(server.contactCreates, [
      {
        'email': 'new@example.com',
        'consent_source': 'signup form',
        'first_name': 'Nia',
        'tags': ['vip'],
        'fields': {'plan': 'pro'},
      },
    ]);
    expect(_location(tester), '/profile/contacts/new');
    expect(find.byType(ContactDetailScreen), findsOneWidget);
    expect(find.text('new@example.com'), findsOneWidget);
  });

  testWidgets('a typed tag not added with the plus commits on Save', (tester) async {
    final server = ContactsServer();
    await _pumpContactsApp(tester, server);
    _go(tester, '/profile/contacts');
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey('contacts-add')));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const ValueKey('contact-email')), 'new@example.com');
    await tester.enterText(find.byKey(const ValueKey('contact-consent-source')), 'signup form');
    await tester.enterText(find.byKey(const ValueKey('contact-tag-input')), 'typed');
    await tester.pump();
    final save = find.byKey(const ValueKey('contact-save'));
    await tester.ensureVisible(save);
    await tester.pumpAndSettle();
    await tester.tap(save);
    await tester.pumpAndSettle();

    expect(server.contactCreates, [
      {
        'email': 'new@example.com',
        'consent_source': 'signup form',
        'tags': ['typed'],
      },
    ]);
  });

  testWidgets('contact tags split on comma, commit on blur, cap at 100 code points, and dedupe case-insensitively', (
    tester,
  ) async {
    final server = ContactsServer();
    await _pumpContactsApp(tester, server);
    _go(tester, '/profile/contacts');
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('contacts-add')));
    await tester.pumpAndSettle();

    final input = find.byKey(const ValueKey('contact-tag-input'));
    final field = tester.widget<TextField>(input);
    expect(field.maxLength, isNull);
    expect(
      field.inputFormatters!.whereType<CodePointLimitFormatter>().any((f) => f.max == contactSearchMaxChars),
      isTrue,
    );

    await tester.enterText(input, 'one, two, three');
    await tester.pump();
    expect(find.byKey(const ValueKey('contact-tag-one')), findsOneWidget);
    expect(find.byKey(const ValueKey('contact-tag-two')), findsOneWidget);
    expect(find.byKey(const ValueKey('contact-tag-three')), findsNothing);
    expect(tester.widget<TextField>(input).controller!.text, ' three');
    await tester.tap(find.byKey(const ValueKey('contact-add-tag')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('contact-tag-three')), findsOneWidget);

    await tester.enterText(input, 'VIP');
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('contact-add-tag')));
    await tester.pumpAndSettle();
    await tester.enterText(input, 'vip');
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('contact-add-tag')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('contact-tag-VIP')), findsOneWidget);
    expect(find.byKey(const ValueKey('contact-tag-vip')), findsNothing);

    await tester.enterText(input, 'blurred');
    await tester.pump();
    FocusManager.instance.primaryFocus?.unfocus();
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('contact-tag-blurred')), findsOneWidget);

    await tester.enterText(input, 'a' * 120);
    await tester.pump();
    expect(tester.widget<TextField>(input).controller!.text.runes.length, contactSearchMaxChars);
    await tester.tap(find.byKey(const ValueKey('contact-add-tag')));
    await tester.pumpAndSettle();
    expect(find.byKey(ValueKey('contact-tag-${'a' * 100}')), findsOneWidget);
  });

  testWidgets('409 contact_limit_exceeded displays the limit when set', (tester) async {
    final server = ContactsServer()
      ..override = (o) async => o.method == 'POST' && o.uri.path == '/api/v1/contacts'
          ? ScriptedAdapter.json(409, {'code': 'contact_limit_exceeded', 'limit': 2500})
          : null;
    await _pumpContactsApp(tester, server);
    _go(tester, '/profile/contacts');
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey('contacts-add')));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const ValueKey('contact-email')), 'new@example.com');
    await tester.enterText(find.byKey(const ValueKey('contact-consent-source')), 'signup form');
    await tester.pump();
    await tester.ensureVisible(find.byKey(const ValueKey('contact-save')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('contact-save')));
    await tester.pumpAndSettle();

    expect(find.textContaining('contacts limit of 2,500'), findsOneWidget);
  });

  testWidgets('access levels gate adding; no import or export actions exist', (tester) async {
    final callers = [
      ('owner', [ownWorkspace()], null, true),
      ('view', [ownWorkspace(), delegatedWorkspace('ownerX', name: 'Owner', level: 'view')], 'ownerX', false),
      ('edit', [ownWorkspace(), delegatedWorkspace('ownerX', name: 'Owner', level: 'edit')], 'ownerX', true),
      ('publish', [ownWorkspace(), delegatedWorkspace('ownerX', name: 'Owner', level: 'publish')], 'ownerX', true),
      (
        'publish-limited',
        [
          ownWorkspace(),
          delegatedWorkspace('ownerX', name: 'Owner', level: 'publish', allAccounts: false, accountIds: ['a1']),
        ],
        'ownerX',
        true,
      ),
    ];
    for (final (name, workspaces, owner, canEdit) in callers) {
      final server = ContactsServer(contacts: [contactJson()]);
      await _pumpContactsApp(tester, server, workspaces: workspaces, activeOwner: owner);
      _go(tester, '/profile/contacts');
      await tester.pumpAndSettle();
      expect(find.text('ada@example.com'), findsOneWidget, reason: name);
      expect(find.byKey(const ValueKey('contacts-add')), canEdit ? findsOneWidget : findsNothing, reason: '$name add');
      expect(find.text('Import'), findsNothing, reason: '$name import');
      expect(find.textContaining('Export'), findsNothing, reason: '$name export');
      await tester.pumpWidget(const SizedBox.shrink());
    }
  });

  for (final direction in TextDirection.values) {
    testWidgets('contacts screen renders in ${direction.name}', (tester) async {
      final repo = FakeContactsRepository(
        contacts: [
          fakeContact('c1', email: 'منى@example.com', firstName: 'منى', lastName: 'علي', tags: ['عميل']),
        ],
        lists: [fakeContactList('l1')],
      );
      await tester.pumpWidget(
        ProviderScope(
          overrides: [contactsRepositoryProvider.overrideWithValue(repo)],
          child: MaterialApp(
            locale: const Locale('en'),
            supportedLocales: AppLocalizations.supportedLocales,
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            theme: buildTheme(Brightness.light),
            home: Directionality(textDirection: direction, child: const ContactsScreen()),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('منى@example.com'), findsOneWidget);
      expect(find.text('منى علي'), findsOneWidget);
      expect(find.text('عميل'), findsOneWidget);
      expect(tester.widget<Text>(find.text('منى@example.com')).textDirection, TextDirection.rtl);
    });
  }

  for (final direction in TextDirection.values) {
    testWidgets('contact form sheet renders in ${direction.name} with content in its own direction', (tester) async {
      final repo = FakeContactsRepository(
        contacts: [
          fakeContact('c1', email: 'منى@example.com', firstName: 'منى', lastName: 'علي', tags: ['عميل']),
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
            builder: (context, child) => Directionality(textDirection: direction, child: child!),
            home: Builder(
              builder: (context) => Scaffold(
                body: Center(
                  child: FilledButton(
                    key: const ValueKey('open-contact-form'),
                    onPressed: () => showContactFormSheet(
                      context,
                      existing: fakeContact(
                        'c1',
                        email: 'منى@example.com',
                        firstName: 'منى',
                        lastName: 'علي',
                        tags: ['عميل'],
                      ),
                    ),
                    child: const Text('Open'),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('open-contact-form')));
      await tester.pumpAndSettle();
      expect(
        tester.widget<TextField>(find.byKey(const ValueKey('contact-first-name'))).textDirection,
        TextDirection.rtl,
      );
      expect(tester.widget<TextField>(find.byKey(const ValueKey('contact-email'))).textDirection, TextDirection.ltr);
      expect(find.text('عميل'), findsOneWidget);
      expect(tester.widget<Text>(find.text('عميل')).textDirection, TextDirection.rtl);
    });
  }

  testWidgets('Profile and Home link to Contacts', (tester) async {
    final server = ContactsServer(contacts: [contactJson()]);
    await _pumpContactsApp(tester, server);
    _go(tester, '/profile');
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.byKey(const ValueKey('profile-contacts')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('profile-contacts')));
    await tester.pumpAndSettle();
    expect(find.byType(ContactsScreen), findsOneWidget);

    _go(tester, '/home');
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.byKey(const ValueKey('home-link-contacts')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('home-link-contacts')));
    await tester.pumpAndSettle();
    expect(find.byType(ContactsScreen), findsOneWidget);
  });

  testWidgets('tapping a list that was just created filters the contacts by it', (tester) async {
    final server = ContactsServer(
      contacts: [contactJson()],
      lists: [contactListJson(id: 'l1')],
    );
    await _pumpContactsApp(tester, server);
    _go(tester, '/profile/contacts');
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('contacts-nav-lists')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('contact-lists-create')));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const ValueKey('contact-list-name')), 'Fresh');
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('contact-list-save')));
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey('contact-list-row-created1')));
    await tester.pumpAndSettle();
    expect(_location(tester), '/profile/contacts?list=created1');
    expect(findIsolatedText('Members of Fresh'), findsOneWidget);
    expect(server.contactQueries.last['list_id'], 'created1');
  });

  group('a change that finishes after its page or form closed', () {
    /// Holds every request with [method] until the returned gate completes.
    Completer<void> hold(ContactsServer server, String method) {
      final gate = Completer<void>();
      server.override = (o) async {
        if (o.method == method) await gate.future;
        return null;
      };
      return gate;
    }

    Future<void> startCreate(WidgetTester tester) async {
      _go(tester, '/profile/contacts');
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('contacts-add')));
      await tester.pumpAndSettle();
      await tester.enterText(find.byKey(const ValueKey('contact-email')), 'new@example.com');
      await tester.enterText(find.byKey(const ValueKey('contact-consent-source')), 'form');
      await tester.pump();
      await tester.ensureVisible(find.byKey(const ValueKey('contact-save')));
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('contact-save')));
      await tester.pump(const Duration(milliseconds: 50));
    }

    testWidgets('a created contact shows on the list', (tester) async {
      final server = ContactsServer();
      await _pumpContactsApp(tester, server);
      final gate = hold(server, 'POST');
      await startCreate(tester);
      Navigator.of(tester.element(find.byKey(const ValueKey('contact-email')))).pop();
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      expect(find.byKey(const ValueKey('contact-email')), findsNothing);

      gate.complete();
      await tester.pumpAndSettle();
      expect(server.contactCreates, hasLength(1));
      expect(find.text('new@example.com'), findsOneWidget);
    });

    testWidgets('a form still sliding away does not close the page under it', (tester) async {
      final server = ContactsServer();
      await _pumpContactsApp(tester, server);
      final gate = hold(server, 'POST');
      await startCreate(tester);
      Navigator.of(tester.element(find.byKey(const ValueKey('contact-email')))).pop();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 20));
      expect(find.byKey(const ValueKey('contact-email')), findsOneWidget);

      gate.complete();
      await tester.pumpAndSettle();
      expect(_location(tester), '/profile/contacts');
      expect(find.text('new@example.com'), findsOneWidget);
    });

    testWidgets('Back, a tap outside, and a swipe keep the form while it saves, so a failure shows', (tester) async {
      final server = ContactsServer();
      await _pumpContactsApp(tester, server, size: const Size(400, 900));
      final gate = Completer<void>();
      server.override = (o) async {
        if (o.method != 'POST') return null;
        await gate.future;
        return ScriptedAdapter.json(500, {'code': 'internal'});
      };
      await startCreate(tester);
      final email = find.byKey(const ValueKey('contact-email'));
      await tester.binding.handlePopRoute();
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      expect(email, findsOneWidget);
      await tester.tapAt(const Offset(200, 5));
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      expect(email, findsOneWidget);
      await tester.fling(find.text('Tags').first, const Offset(0, 600), 3000);
      await tester.pump(const Duration(seconds: 1));
      await tester.fling(find.text('Tags').first, const Offset(0, 600), 3000);
      await tester.pump(const Duration(seconds: 1));
      expect(email, findsOneWidget);

      gate.complete();
      await tester.pumpAndSettle();
      expect(find.text('new@example.com'), findsOneWidget);
      expect(tester.widget<FilledButton>(find.byKey(const ValueKey('contact-save'))).onPressed, isNotNull);

      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(email, findsNothing);
    });

    testWidgets('Back keeps the list name dialog while it saves, so a failure shows', (tester) async {
      final server = ContactsServer();
      await _pumpContactsApp(tester, server);
      final gate = Completer<void>();
      server.override = (o) async {
        if (o.method != 'POST') return null;
        await gate.future;
        return ScriptedAdapter.json(500, {'code': 'internal'});
      };
      _go(tester, '/profile/contacts/lists');
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('contact-lists-create')));
      await tester.pumpAndSettle();
      await tester.enterText(find.byKey(const ValueKey('contact-list-name')), 'Fresh');
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('contact-list-save')));
      await tester.pump(const Duration(milliseconds: 50));
      await tester.binding.handlePopRoute();
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      expect(find.byKey(const ValueKey('contact-list-name')), findsOneWidget);

      gate.complete();
      await tester.pumpAndSettle();
      expect(find.text('Fresh'), findsOneWidget);
      expect(tester.widget<FilledButton>(find.byKey(const ValueKey('contact-list-save'))).onPressed, isNotNull);
    });

    testWidgets('a contact that fails to save after its page closed says so', (tester) async {
      final server = ContactsServer();
      await _pumpContactsApp(tester, server);
      final gate = Completer<void>();
      server.override = (o) async {
        if (o.method != 'POST') return null;
        await gate.future;
        return ScriptedAdapter.json(500, {'code': 'internal'});
      };
      await startCreate(tester);
      _go(tester, '/profile');
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      expect(find.byKey(const ValueKey('contact-email')), findsNothing);
      expect(find.byType(SnackBar), findsNothing);

      gate.complete();
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      expect(find.byType(SnackBar), findsOneWidget);
    });

    Future<void> tapTab(WidgetTester tester, IconData icon) async {
      await tester.tap(find.descendant(of: find.byType(NavigationBar), matching: find.byIcon(icon)));
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
    }

    testWidgets('a contact created after the user changed tabs opens when they come back', (tester) async {
      final server = ContactsServer();
      await _pumpContactsApp(tester, server);
      final gate = hold(server, 'POST');
      await startCreate(tester);
      await tapTab(tester, LucideIcons.bell);
      final elsewhere = _location(tester);
      expect(elsewhere, isNot(startsWith('/profile')));

      gate.complete();
      await tester.pumpAndSettle();
      expect(server.contactCreates, hasLength(1));
      expect(_location(tester), elsewhere);

      await tapTab(tester, LucideIcons.userRound);
      await tester.pumpAndSettle();
      expect(_location(tester), '/profile/contacts/new');
    });

    testWidgets('a contact deleted after the user changed tabs leaves them there', (tester) async {
      final server = ContactsServer(contacts: [contactJson(id: 'c1')]);
      await _pumpContactsApp(tester, server);
      final gate = hold(server, 'DELETE');
      _go(tester, '/profile/contacts/c1');
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('contact-delete')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('dialog-confirm')));
      await tester.pump(const Duration(milliseconds: 500));
      await tapTab(tester, LucideIcons.bell);
      final elsewhere = _location(tester);
      expect(elsewhere, isNot(startsWith('/profile')));

      gate.complete();
      await tester.pumpAndSettle();
      expect(server.deletedContacts, ['c1']);
      expect(_location(tester), elsewhere);

      await tapTab(tester, LucideIcons.userRound);
      await tester.pumpAndSettle();
      expect(_location(tester), '/profile/contacts');
    });

    testWidgets('a created list shows on the lists page', (tester) async {
      final server = ContactsServer();
      await _pumpContactsApp(tester, server);
      final gate = hold(server, 'POST');
      _go(tester, '/profile/contacts/lists');
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('contact-lists-create')));
      await tester.pumpAndSettle();
      await tester.enterText(find.byKey(const ValueKey('contact-list-name')), 'Fresh');
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('contact-list-save')));
      await tester.pump(const Duration(milliseconds: 50));
      Navigator.of(tester.element(find.byKey(const ValueKey('contact-list-name')))).pop();
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      expect(find.byKey(const ValueKey('contact-list-name')), findsNothing);

      gate.complete();
      await tester.pumpAndSettle();
      expect(find.text('Fresh'), findsOneWidget);
    });

    testWidgets('a name dialog still fading away does not close the page under it', (tester) async {
      final server = ContactsServer();
      await _pumpContactsApp(tester, server);
      final gate = hold(server, 'POST');
      _go(tester, '/profile/contacts/lists');
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('contact-lists-create')));
      await tester.pumpAndSettle();
      await tester.enterText(find.byKey(const ValueKey('contact-list-name')), 'Fresh');
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('contact-list-save')));
      await tester.pump(const Duration(milliseconds: 50));
      Navigator.of(tester.element(find.byKey(const ValueKey('contact-list-name')))).pop();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 20));
      expect(find.byKey(const ValueKey('contact-list-name')), findsOneWidget);

      gate.complete();
      await tester.pumpAndSettle();
      expect(_location(tester), '/profile/contacts/lists');
      expect(find.text('Fresh'), findsOneWidget);
    });

    for (final (name, path, start) in [
      (
        'a deleted list',
        '/profile/contacts/lists',
        (WidgetTester tester) async {
          await tester.tap(find.byKey(const ValueKey('contact-list-delete-l1')));
          await tester.pumpAndSettle();
          await tester.tap(find.byKey(const ValueKey('dialog-confirm')));
        },
      ),
      (
        'a removed membership',
        '/profile/contacts/c1',
        (WidgetTester tester) => tester.tap(find.byKey(const ValueKey('contact-remove-list-l1'))),
      ),
      (
        'a deleted contact',
        '/profile/contacts/c1',
        (WidgetTester tester) async {
          await tester.tap(find.byKey(const ValueKey('contact-delete')));
          await tester.pumpAndSettle();
          await tester.tap(find.byKey(const ValueKey('dialog-confirm')));
        },
      ),
      (
        'a removed bounce',
        '/profile/contacts/suppressions',
        (WidgetTester tester) async {
          await tester.tap(find.byKey(const ValueKey('suppression-remove-s1')));
          await tester.pumpAndSettle();
          await tester.tap(find.byKey(const ValueKey('dialog-confirm')));
        },
      ),
    ]) {
      testWidgets('$name reloads the contacts and their lists', (tester) async {
        final server = ContactsServer(
          contacts: [contactJson(id: 'c1')],
          lists: [contactListJson(id: 'l1')],
          members: {
            'l1': ['c1'],
          },
          suppressions: [suppressionJson(id: 's1')],
        );
        await _pumpContactsApp(tester, server);
        final gate = hold(server, 'DELETE');
        _go(tester, path);
        await tester.pumpAndSettle();
        await start(tester);
        await tester.pump(const Duration(milliseconds: 500));
        _go(tester, '/profile/contacts');
        await tester.pump();
        await tester.pump(const Duration(seconds: 1));
        expect(_location(tester), '/profile/contacts');
        final contactsBefore = server.contactQueries.length;
        final listsBefore = server.allListQueries;

        gate.complete();
        await tester.pumpAndSettle();
        expect(server.contactQueries.length, greaterThan(contactsBefore));
        expect(server.allListQueries, greaterThan(listsBefore));
      });
    }
  });

  testWidgets('a long paste of tags in the contact form keeps every tag', (tester) async {
    final server = ContactsServer();
    await _pumpContactsApp(tester, server);
    _go(tester, '/profile/contacts');
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('contacts-add')));
    await tester.pumpAndSettle();
    final tags = [for (var i = 0; i < 12; i++) 'summer-sale-$i'];
    await tester.enterText(find.byKey(const ValueKey('contact-email')), 'new@example.com');
    await tester.enterText(find.byKey(const ValueKey('contact-consent-source')), 'form');
    await tester.enterText(find.byKey(const ValueKey('contact-tag-input')), tags.join(','));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.byKey(const ValueKey('contact-save')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('contact-save')));
    await tester.pumpAndSettle();
    expect(server.contactCreates.single['tags'], tags);
  });

  testWidgets('a filter on a list created elsewhere is checked again, not cleared', (tester) async {
    final server = ContactsServer(
      contacts: [contactJson(id: 'c1')],
      lists: [contactListJson(id: 'l1')],
    );
    await _pumpContactsApp(tester, server);
    _go(tester, '/profile/contacts');
    await tester.pumpAndSettle();
    server.lists.add(contactListJson(id: 'l9', name: 'Launch'));
    _go(tester, '/profile/contacts?list=l9');
    await tester.pumpAndSettle();
    expect(findIsolatedText('Members of Launch'), findsOneWidget);
    expect(server.contactQueries.last['list_id'], 'l9');
  });

  testWidgets('the contact form stays below the status bar while the keyboard is open', (tester) async {
    tester.view.physicalSize = const Size(400, 800);
    tester.view.devicePixelRatio = 1;
    tester.view.padding = const FakeViewPadding(top: 40);
    tester.view.viewPadding = const FakeViewPadding(top: 40);
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      ProviderScope(
        child: MaterialApp(
          supportedLocales: AppLocalizations.supportedLocales,
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          theme: buildTheme(Brightness.light),
          home: Builder(
            builder: (context) => Scaffold(
              body: FilledButton(onPressed: () => showContactFormSheet(context), child: const Text('Open')),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();
    tester.view.viewInsets = const FakeViewPadding(bottom: 300);
    await tester.pumpAndSettle();

    expect(tester.getTopLeft(find.byType(BottomSheet)).dy, greaterThanOrEqualTo(40));
  });
}
