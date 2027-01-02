import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:material_ui/material_ui.dart';
import 'package:postit/api/exports.dart';
import 'package:postit/data/http/api_error.dart';
import 'package:postit/l10n/gen/app_localizations.dart';
import 'package:postit/state/contacts.dart';
import 'package:postit/state/workspace.dart';
import 'package:postit/ui/theme/app_theme.dart';
import 'package:postit/ui/widgets/audience_picker.dart';
import 'package:postit/ui/widgets/auto_text.dart';
import 'package:postit/ui/widgets/code_point_limit_formatter.dart';

import '../../helpers/fake_contacts.dart';

class _Host extends StatefulWidget {
  const _Host({
    super.key,
    this.tags = const [],
    this.options = const {},
    this.editable = true,
    this.violations = const [],
  });

  final List<String> tags;
  final Map<String, Object?> options;
  final bool editable;
  final List<Violation> violations;

  @override
  State<_Host> createState() => _HostState();
}

class _HostState extends State<_Host> {
  late Map<String, Object?> options = Map<String, Object?>.from(widget.options);
  final changes = <({List<String> lists, List<String> tags})>[];

  List<String> _strings(String key) {
    final raw = options[key];
    if (raw is List) return raw.cast<String>().toList();
    return const [];
  }

  @override
  Widget build(BuildContext context) => AudiencePicker(
    selectedListIds: _strings('lists'),
    tags: _strings('tags'),
    editable: widget.editable,
    violations: widget.violations,
    onChanged: (lists, tags) {
      setState(() {
        changes.add((lists: lists, tags: tags));
        final next = Map<String, Object?>.from(options);
        if (lists.isEmpty) {
          next.remove('lists');
        } else {
          next['lists'] = lists;
        }
        if (tags.isEmpty) {
          next.remove('tags');
        } else {
          next['tags'] = tags;
        }
        options = next;
      });
    },
  );
}

class _Setup {
  _Setup({required this.hostKey, required this.router, required this.contacts});
  final GlobalKey<_HostState> hostKey;
  final GoRouter router;
  final FakeContactsRepository contacts;
}

Future<_Setup> _pump(
  WidgetTester tester, {
  List<String> selected = const [],
  List<String> tags = const [],
  Map<String, Object?> options = const {},
  bool editable = true,
  List<Violation> violations = const [],
  List<ContactListDto>? contactLists,
  TextDirection direction = TextDirection.ltr,
  bool popBlocked = false,
  VoidCallback? onPopBlocked,
  FakeContactsRepository? repository,
}) async {
  final contacts =
      repository ??
      FakeContactsRepository(
        lists:
            contactLists ??
            [
              fakeContactList('l1', name: 'Newsletter', members: 3),
              fakeContactList('l2', name: 'Customers', members: 12),
            ],
      );
  final hostKey = GlobalKey<_HostState>();
  final router = GoRouter(
    initialLocation: '/compose',
    routes: [
      GoRoute(
        path: '/compose',
        builder: (_, _) => Scaffold(
          body: PopScope(
            canPop: !popBlocked,
            onPopInvokedWithResult: (didPop, _) {
              if (!didPop) onPopBlocked?.call();
            },
            child: SingleChildScrollView(
              child: _Host(
                key: hostKey,
                tags: tags,
                options: {...options, if (selected.isNotEmpty) 'lists': selected, if (tags.isNotEmpty) 'tags': tags},
                editable: editable,
                violations: violations,
              ),
            ),
          ),
        ),
      ),
      GoRoute(
        path: '/profile/contacts/lists',
        builder: (_, _) => const Scaffold(body: Text('Lists page')),
      ),
    ],
  );
  addTearDown(router.dispose);
  await tester.pumpWidget(
    ProviderScope(
      retry: (retryCount, error) => null,
      overrides: [
        contactsRepositoryProvider.overrideWithValue(contacts),
        workspacesProvider.overrideWith((ref) async => <WorkspaceDto>[]),
      ],
      child: MaterialApp.router(
        locale: const Locale('en'),
        supportedLocales: AppLocalizations.supportedLocales,
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        theme: buildTheme(Brightness.light),
        routerConfig: router,
        builder: (context, child) => Directionality(textDirection: direction, child: child ?? const SizedBox()),
      ),
    ),
  );
  await tester.pumpAndSettle();
  return _Setup(hostKey: hostKey, router: router, contacts: contacts);
}

class _FlakyContactsRepository extends FakeContactsRepository {
  _FlakyContactsRepository({super.lists});
  bool failing = true;

  @override
  Future<List<ContactListDto>> allContactLists() async {
    if (failing) throw const ApiError(500, 'internal');
    return super.allContactLists();
  }
}

void main() {
  testWidgets('lists show member counts and selecting lists and tags preserves open_tracking', (tester) async {
    final setup = await _pump(tester, options: const {'open_tracking': false});

    expect(find.text('Audience'), findsOneWidget);
    expect(find.text('Contact lists'), findsOneWidget);
    expect(find.text('3 contacts'), findsOneWidget);
    expect(find.text('12 contacts'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('audience-list-l2')));
    await tester.pumpAndSettle();
    expect(setup.hostKey.currentState!.options['lists'], ['l2']);

    await tester.enterText(find.byKey(const ValueKey('audience-tag-input')), 'vip');
    await tester.tap(find.byKey(const ValueKey('audience-add-tag')));
    await tester.pumpAndSettle();

    expect(setup.hostKey.currentState!.options, {
      'open_tracking': false,
      'lists': ['l2'],
      'tags': ['vip'],
    });
    expect(find.text('vip'), findsOneWidget);
    expect(find.text('#vip'), findsNothing);
    expect(find.byTooltip('Remove ${isolate('vip')}'), findsOneWidget);

    // Removing the tag drops the key, and unticking the list drops its key too.
    await tester.tap(
      find.descendant(of: find.byKey(const ValueKey('audience-tag-vip')), matching: find.byIcon(LucideIcons.x)),
    );
    await tester.pumpAndSettle();
    expect(setup.hostKey.currentState!.options, {
      'open_tracking': false,
      'lists': ['l2'],
    });

    await tester.tap(find.byKey(const ValueKey('audience-list-l2')));
    await tester.pumpAndSettle();
    expect(setup.hostKey.currentState!.options, {'open_tracking': false});
  });

  testWidgets('tags are plain strings: spaces and a leading # are kept; comma, Enter, and blur commit', (tester) async {
    final setup = await _pump(tester);
    final field = find.byKey(const ValueKey('audience-tag-input'));
    expect(tester.widget<TextField>(field).inputFormatters, contains(isA<CodePointLimitFormatter>()));

    await tester.enterText(field, 'vip night');
    await tester.tap(find.byKey(const ValueKey('audience-add-tag')));
    await tester.pumpAndSettle();
    expect(setup.hostKey.currentState!.options['tags'], ['vip night']);
    expect(find.text('vip night'), findsOneWidget);
    expect(find.text('#vip night'), findsNothing);

    // Dedupe is case-insensitive, and the stored tag stays as typed.
    await tester.enterText(field, 'VIP NIGHT');
    await tester.tap(find.byKey(const ValueKey('audience-add-tag')));
    await tester.pumpAndSettle();
    expect(setup.hostKey.currentState!.options['tags'], ['vip night']);

    await tester.enterText(field, '#launch');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();
    expect(setup.hostKey.currentState!.options['tags'], ['vip night', '#launch']);
    expect(find.text('#launch'), findsOneWidget);

    // A comma commits what comes before it; the rest stays in the field until Enter or blur.
    await tester.enterText(field, 'one, two');
    await tester.pump();
    expect(setup.hostKey.currentState!.options['tags'], ['vip night', '#launch', 'one']);
    expect(tester.widget<TextField>(field).controller!.text, ' two');
    FocusManager.instance.primaryFocus?.unfocus();
    await tester.pumpAndSettle();
    expect(setup.hostKey.currentState!.options['tags'], ['vip night', '#launch', 'one', 'two']);

    await tester.enterText(field, 'a' * 120);
    await tester.pump();
    expect(tester.widget<TextField>(field).controller!.text.runes.length, contactSearchMaxChars);
  });

  testWidgets('shows the violations about the audience beside the inputs, not other violations', (tester) async {
    await _pump(
      tester,
      violations: [
        Violation.fromJson({
          'code': 'option_required',
          'path': 'options.lists',
          'params': {'name': 'lists'},
        }),
        Violation.fromJson({
          'code': 'option_required',
          'path': 'options.tags',
          'params': {'name': 'tags'},
        }),
        Violation.fromJson({'code': 'text_required', 'path': 'text'}),
      ],
    );

    expect(find.text('Choose at least one contact list.'), findsOneWidget);
    expect(find.textContaining('tags is required'), findsOneWidget);
    expect(find.textContaining('Write some text for this post'), findsNothing);
  });

  testWidgets('empty lists link opens the lists page without a discard prompt', (tester) async {
    var blocked = false;
    final setup = await _pump(tester, contactLists: const [], popBlocked: true, onPopBlocked: () => blocked = true);
    expect(find.text('Create a contact list first'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('audience-create-list')));
    await tester.pumpAndSettle();
    expect(setup.router.state.uri.path, '/profile/contacts/lists');
    expect(find.text('Lists page'), findsOneWidget);
    expect(blocked, isFalse);
  });

  testWidgets('empty lists read-only says there are none and offers no link', (tester) async {
    await _pump(tester, contactLists: const [], editable: false);
    expect(find.text('There are no contact lists yet.'), findsOneWidget);
    expect(find.byKey(const ValueKey('audience-create-list')), findsNothing);
  });

  testWidgets('view access is read-only', (tester) async {
    final setup = await _pump(tester, selected: const ['l1'], tags: const ['vip'], editable: false);

    final l1 = tester.widget<CheckboxListTile>(find.byKey(const ValueKey('audience-list-l1')));
    expect(l1.value, isTrue);
    expect(l1.onChanged, isNull);
    final l2 = tester.widget<CheckboxListTile>(find.byKey(const ValueKey('audience-list-l2')));
    expect(l2.onChanged, isNull);

    final tagField = tester.widget<TextField>(find.byKey(const ValueKey('audience-tag-input')));
    expect(tagField.enabled, isFalse);
    expect(find.byKey(const ValueKey('audience-add-tag')), findsNothing);
    expect(find.byIcon(LucideIcons.x), findsNothing);
    expect(setup.hostKey.currentState!.changes, isEmpty);
  });

  testWidgets('renders and edits in LTR and RTL', (tester) async {
    for (final direction in [TextDirection.ltr, TextDirection.rtl]) {
      final setup = await _pump(tester, direction: direction, tags: const ['vip']);
      expect(Directionality.of(tester.element(find.byType(AudiencePicker))), direction);
      expect(find.text('Customers'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('audience-list-l1')));
      await tester.pumpAndSettle();
      expect(setup.hostKey.currentState!.options['lists'], ['l1']);

      await tester.enterText(find.byKey(const ValueKey('audience-tag-input')), 'new');
      await tester.tap(find.byKey(const ValueKey('audience-add-tag')));
      await tester.pumpAndSettle();
      expect(setup.hostKey.currentState!.options['tags'], ['vip', 'new']);
    }
  });

  testWidgets('lists that failed to load offer Retry', (tester) async {
    final contacts = _FlakyContactsRepository(lists: [fakeContactList('l1', name: 'Newsletter', members: 3)]);
    await _pump(tester, repository: contacts, selected: const ['l1']);
    expect(find.byKey(const ValueKey('audience-list-l1')), findsNothing);
    expect(find.text('Deleted list'), findsNothing);

    contacts.failing = false;
    await tester.tap(find.byKey(const ValueKey('audience-lists-retry')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('audience-list-l1')), findsOneWidget);
    expect(find.byKey(const ValueKey('audience-lists-retry')), findsNothing);
  });

  testWidgets('a selected list that was deleted is shown and can be taken off', (tester) async {
    final setup = await _pump(tester, selected: const ['gone', 'l1']);
    final row = find.byKey(const ValueKey('audience-list-gone'));
    expect(tester.widget<CheckboxListTile>(row).value, isTrue);
    expect(find.descendant(of: row, matching: find.text('Deleted list')), findsOneWidget);
    expect(find.textContaining('nobody gets the email through it'), findsOneWidget);

    await tester.tap(row);
    await tester.pumpAndSettle();
    expect(setup.hostKey.currentState!.options['lists'], ['l1']);
    expect(row, findsNothing);
  });

  testWidgets('a deleted list shows even when no contact lists are left', (tester) async {
    final setup = await _pump(tester, contactLists: const [], selected: const ['gone']);
    expect(find.byKey(const ValueKey('audience-create-list')), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('audience-list-gone')));
    await tester.pumpAndSettle();
    expect(setup.hostKey.currentState!.options.containsKey('lists'), isFalse);
  });

  testWidgets('a deleted list is read-only at view access', (tester) async {
    await _pump(tester, selected: const ['gone'], editable: false);
    final row = tester.widget<CheckboxListTile>(find.byKey(const ValueKey('audience-list-gone')));
    expect(row.value, isTrue);
    expect(row.onChanged, isNull);
  });

  testWidgets('a list created elsewhere after the lists loaded is fetched, not called deleted', (tester) async {
    final setup = await _pump(tester);
    setup.contacts.lists.add(fakeContactList('l3', name: 'Launch', members: 5));
    final host = setup.hostKey.currentState!;
    // ignore: invalid_use_of_protected_member
    host.setState(
      () => host.options = {
        'lists': ['l3'],
      },
    );
    await tester.pump();
    expect(find.text('Deleted list'), findsNothing);
    await tester.pumpAndSettle();
    expect(find.text('Deleted list'), findsNothing);
    expect(find.text('Launch'), findsOneWidget);
    expect(tester.widget<CheckboxListTile>(find.byKey(const ValueKey('audience-list-l3'))).value, isTrue);
  });

  testWidgets('an unknown list whose check failed offers Retry instead of saying it was deleted', (tester) async {
    final contacts = _FlakyContactsRepository(lists: [fakeContactList('l1', name: 'Newsletter', members: 3)])
      ..failing = false;
    final setup = await _pump(tester, repository: contacts);
    contacts
      ..failing = true
      ..lists.add(fakeContactList('l3', name: 'Launch', members: 5));
    final host = setup.hostKey.currentState!;
    // ignore: invalid_use_of_protected_member
    host.setState(
      () => host.options = {
        'lists': ['l3'],
      },
    );
    await tester.pumpAndSettle();
    expect(find.text('Deleted list'), findsNothing);
    expect(find.text('Newsletter'), findsOneWidget);

    contacts.failing = false;
    await tester.tap(find.byKey(const ValueKey('audience-lists-retry')));
    await tester.pumpAndSettle();
    expect(find.text('Launch'), findsOneWidget);
    expect(find.byKey(const ValueKey('audience-lists-retry')), findsNothing);
  });

  testWidgets('a long paste of tags keeps every tag', (tester) async {
    final setup = await _pump(tester);
    final tags = [for (var i = 0; i < 12; i++) 'summer-sale-$i'];
    await tester.enterText(find.byKey(const ValueKey('audience-tag-input')), tags.join(','));
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('audience-add-tag')));
    await tester.pumpAndSettle();
    expect(setup.hostKey.currentState!.options['tags'], tags);
  });
}
