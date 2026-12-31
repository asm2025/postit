import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:postit/api/exports.dart' show AgentDescriptor, StatusDto, WorkspaceDto;
import 'package:postit/state/accounts.dart';
import 'package:postit/state/brand_profile.dart';
import 'package:postit/state/campaigns.dart';
import 'package:postit/state/email_preview.dart';
import 'package:postit/state/platforms.dart';
import 'package:postit/state/providers.dart';
import 'package:postit/state/workspace.dart';
import 'package:postit/ui/screens/composer_screen.dart';
import 'package:postit/ui/screens/contact_detail_screen.dart';
import 'package:postit/ui/screens/contact_lists_screen.dart';
import 'package:postit/ui/screens/contacts_screen.dart';
import 'package:postit/ui/screens/shell_screen.dart';
import 'package:postit/ui/screens/suppressions_screen.dart';
import 'package:postit/ui/widgets/audience_picker.dart';
import 'package:postit/ui/widgets/email_target_section.dart';
import 'package:postit/ui/widgets/target_picker_sheet.dart';

import '../../helpers/contacts_server.dart';
import '../../helpers/fake_accounts.dart';
import '../../helpers/fake_brand_campaigns.dart';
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
    required this.isOwner,
    required this.isLimited,
  });
  final String name;
  final List<WorkspaceDto> workspaces;
  final String? activeOwner;
  final bool canEdit;
  final bool isOwner;
  final bool isLimited;

  bool get canPreview => canEdit;
  bool get seesAllAccounts => !isLimited;
}

final _callers = [
  _Caller('owner', workspaces: [ownWorkspace()], activeOwner: null, canEdit: true, isOwner: true, isLimited: false),
  _Caller(
    'view',
    workspaces: [
      ownWorkspace(),
      delegatedWorkspace('ownerX', name: 'Owner', level: 'view'),
    ],
    activeOwner: 'ownerX',
    canEdit: false,
    isOwner: false,
    isLimited: false,
  ),
  _Caller(
    'edit',
    workspaces: [
      ownWorkspace(),
      delegatedWorkspace('ownerX', name: 'Owner', level: 'edit'),
    ],
    activeOwner: 'ownerX',
    canEdit: true,
    isOwner: false,
    isLimited: false,
  ),
  _Caller(
    'publish',
    workspaces: [
      ownWorkspace(),
      delegatedWorkspace('ownerX', name: 'Owner', level: 'publish'),
    ],
    activeOwner: 'ownerX',
    canEdit: true,
    isOwner: false,
    isLimited: false,
  ),
  _Caller(
    'publish-limited',
    workspaces: [
      ownWorkspace(),
      delegatedWorkspace('ownerX', name: 'Owner', level: 'publish', allAccounts: false, accountIds: ['a1']),
    ],
    activeOwner: 'ownerX',
    canEdit: true,
    isOwner: false,
    isLimited: true,
  ),
];

AgentDescriptor _mailerPlatform() => AgentDescriptor.fromJson({
  'platform': 'p3',
  'display_name': 'Mailer',
  'brand_color': '#336699',
  'kind': 'direct',
  'connect': {'method': 'credentials', 'schema': <String, Object?>{}},
  'formats': [
    {
      'id': 'html_email',
      'media': {
        'aspect_ratios': <Object?>[],
        'kinds': <Object?>[],
        'max_count': 0,
        'min_count': 0,
        'mime_types': <Object?>[],
        'safe_zones': <Object?>[],
      },
      'text': {'max': 100000, 'measure': 'graphemes', 'required': false},
    },
  ],
  'capabilities': <Object?>[],
  'config_schema_version': 1,
  'quota_buckets': <Object?>[],
  'options_schema': {'type': 'object', 'properties': <String, Object?>{}},
  'guide': {'steps': <Object?>[], 'url': null},
});

Map<String, Object?> _plainDoc() => {
  'subject': 'Spring sale',
  'language': 'en-US',
  'blocks': [
    {'type': 'text', 'text': 'Our sale starts today.'},
  ],
};

Map<String, Object?> _richDoc() => {
  'subject': 'Rich post',
  'language': 'en-US',
  'blocks': [
    {'type': 'heading', 'level': 'h1', 'text': 'Hello'},
    {'type': 'html', 'html': '<p>Hi</p>'},
  ],
};

Map<String, Object?> _override(String account, Map<String, Object?> email) => {
  'account_id': account,
  'patch': {'email': email},
  'options': <String, Object?>{},
  'updated_at': '2026-12-01T10:00:00Z',
};

Map<String, Object?> _postJson(
  String id, {
  required List<String> targets,
  required List<Map<String, Object?>> overrides,
}) => {
  'id': id,
  'kind': 'post',
  'text': 'Saved',
  'tags': <String>[],
  'media': <Object?>[],
  'targets': targets,
  'overrides': overrides,
  'disclose_ai_generated': false,
  'has_live_history': false,
  'status': 'draft',
  'version': 1,
  'created_at': '2026-12-29T09:00:00Z',
  'updated_at': '2026-12-29T09:00:00Z',
  'last_published': <Object?>[],
};

final _posts = {
  'p1': _postJson('p1', targets: ['a1'], overrides: [_override('a1', _plainDoc())]),
  'p2': _postJson('p2', targets: ['a1'], overrides: [_override('a1', _richDoc())]),
  'p3': _postJson('p3', targets: ['a9'], overrides: [_override('a9', _plainDoc())]),
};

Future<ResponseBody> _serve(ContactsServer contacts, RequestOptions o) async {
  final path = o.uri.path;
  if (path == '/api/v1/contacts' ||
      path.startsWith('/api/v1/contacts/') ||
      path == '/api/v1/contact-lists' ||
      path.startsWith('/api/v1/contact-lists/') ||
      path == '/api/v1/suppressions' ||
      path.startsWith('/api/v1/suppressions/')) {
    return contacts.handle(o);
  }
  Map<String, Object?> page() => {'data': <Object?>[], 'page': 1, 'page_size': 20, 'total': 0};
  if (o.method == 'GET' && path == '/api/v1/media') return ScriptedAdapter.json(200, page());
  if (o.method == 'GET' && path == '/api/v1/media/usage') {
    return ScriptedAdapter.json(200, {'quota_bytes': 1000000, 'used_bytes': 0});
  }
  if (o.method == 'GET' && path == '/api/v1/posts') return ScriptedAdapter.json(200, page());
  if (o.method == 'GET' && path.startsWith('/api/v1/posts/')) {
    final id = o.uri.pathSegments[3];
    final post = _posts[id];
    if (post == null) return ScriptedAdapter.json(404, {'code': 'not_found', 'status': 404});
    return ScriptedAdapter.json(
      200,
      post,
      headers: {
        'etag': ['"v1-${id}h"'],
      },
    );
  }
  if (o.method == 'POST' && (path == '/api/v1/posts/validate' || path == '/api/v1/posts/p1/validate')) {
    return ScriptedAdapter.json(200, {'valid': true, 'violations': <Object?>[], 'targets': <Object?>[]});
  }
  if (o.method == 'GET' && path == '/api/v1/publish-jobs') return ScriptedAdapter.json(200, page());
  if (o.method == 'GET' && path == '/api/v1/delegations') return ScriptedAdapter.json(200, page());
  return ScriptedAdapter.json(404, {'code': 'not_found', 'status': 404});
}

Future<({FakeAccountsRepository accounts, ContactsServer contacts})> _pumpCaller(
  WidgetTester tester,
  _Caller caller,
) async {
  final contacts = ContactsServer(
    contacts: [
      contactJson(),
      contactJson(id: 'c2', email: 'bob@example.com', firstName: 'Bob', lastName: 'Builder', tags: const []),
    ],
    lists: [
      contactListJson(id: 'l1', name: 'Newsletter', members: 1),
      contactListJson(id: 'l2', name: 'Customers', members: 0),
    ],
    members: const {
      'l1': ['c1'],
    },
    suppressions: [
      suppressionJson(id: 's1', reason: 'bounced', email: 'bounce@example.com'),
      suppressionJson(id: 's2', reason: 'unsubscribed', email: 'optout@example.com'),
      suppressionJson(id: 's3', reason: 'complained', email: 'spam@example.com'),
      suppressionJson(id: 's4', reason: 'manual', email: 'manual@example.com'),
    ],
  );
  final accounts = [
    fakeAccount('a1', name: 'Newsletter', platform: 'p3'),
    fakeAccount('a9', name: 'Other Mailer', platform: 'p3'),
  ];
  final accountsRepo = FakeAccountsRepository(accounts);
  final dio = Dio(BaseOptions(baseUrl: 'https://api.test'))
    ..httpClientAdapter = ScriptedAdapter((o) => _serve(contacts, o));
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
      accountsRepositoryProvider.overrideWithValue(accountsRepo),
      platformsRepositoryProvider.overrideWithValue(FakePlatformsRepository([_mailerPlatform()])),
      campaignsRepositoryProvider.overrideWithValue(FakeCampaignsRepository([fakeCampaign('c1', name: 'Launch')])),
      brandProfileRepositoryProvider.overrideWithValue(
        FakeBrandProfileRepository(fakeBrandProfile(defaultLanguage: 'en-US')),
      ),
      emailPreviewSchedulerProvider.overrideWithValue((_, _) => () {}),
    ],
  );
  final container = ProviderScope.containerOf(tester.element(find.byType(ShellScreen)));
  if (caller.activeOwner != null) {
    container.read(activeWorkspaceOwnerIdProvider.notifier).switchTo(caller.activeOwner!);
    await tester.pumpAndSettle();
  }
  return (accounts: accountsRepo, contacts: contacts);
}

void _go(WidgetTester tester, String path) {
  GoRouter.of(tester.element(find.byType(ShellScreen))).go(path);
}

final _forbiddenControls = RegExp(r'csv|import|export', caseSensitive: false);

void _expectNoCsvControls(WidgetTester tester, String where) {
  for (final text in tester.widgetList<Text>(find.byType(Text))) {
    final value = text.data ?? text.textSpan?.toPlainText() ?? '';
    expect(_forbiddenControls.hasMatch(value), isFalse, reason: '$where shows "$value"');
  }
  for (final tooltip in tester.widgetList<Tooltip>(find.byType(Tooltip))) {
    final value = tooltip.message ?? '';
    expect(_forbiddenControls.hasMatch(value), isFalse, reason: '$where tooltip "$value"');
  }
  for (final semantics in tester.widgetList<Semantics>(find.byType(Semantics))) {
    final properties = semantics.properties;
    for (final value in [properties.label, properties.value, properties.hint]) {
      if (value == null) continue;
      expect(_forbiddenControls.hasMatch(value), isFalse, reason: '$where semantics "$value"');
    }
  }
  expect(
    find.byWidgetPredicate((widget) {
      final key = widget.key;
      return key is ValueKey<String> && _forbiddenControls.hasMatch(key.value);
    }),
    findsNothing,
    reason: where,
  );
}

void main() {
  for (final caller in _callers) {
    testWidgets('${caller.name} sees exactly the D6c-2 actions its access allows', (tester) async {
      final (:accounts, :contacts) = await _pumpCaller(tester, caller);

      // Contacts list.
      _go(tester, '/profile/contacts');
      await tester.pumpAndSettle();
      expect(find.byType(ContactsScreen), findsOneWidget);
      expect(find.byKey(const ValueKey('contacts-nav-contacts')), findsOneWidget);
      expect(find.byKey(const ValueKey('contacts-nav-lists')), findsOneWidget);
      expect(find.byKey(const ValueKey('contacts-nav-suppressions')), findsOneWidget);
      expect(find.byKey(const ValueKey('contact-row-c1')), findsOneWidget);
      expect(find.byKey(const ValueKey('contacts-add')), caller.canEdit ? findsOneWidget : findsNothing);
      _expectNoCsvControls(tester, '${caller.name} contacts');
      if (caller.canEdit) {
        await tester.tap(find.byKey(const ValueKey('contacts-add')));
        await tester.pumpAndSettle();
        _expectNoCsvControls(tester, '${caller.name} contact form');
        await tester.enterText(find.byKey(const ValueKey('contact-email')), 'grace@example.com');
        await tester.enterText(find.byKey(const ValueKey('contact-consent-source')), 'signup form');
        await tester.pump();
        final save = find.byKey(const ValueKey('contact-save'));
        await tester.ensureVisible(save);
        await tester.pumpAndSettle();
        await tester.tap(save);
        await tester.pumpAndSettle();
        expect(contacts.contactCreates.single['email'], 'grace@example.com');
      }

      // Contact detail: edit, list membership, and delete.
      _go(tester, '/profile/contacts/c1');
      await tester.pumpAndSettle();
      expect(find.byType(ContactDetailScreen), findsOneWidget);
      expect(find.byKey(const ValueKey('contact-list-chip-l1')), findsOneWidget);
      expect(find.byKey(const ValueKey('contact-edit')), caller.canEdit ? findsOneWidget : findsNothing);
      expect(find.byKey(const ValueKey('contact-remove-list-l1')), caller.canEdit ? findsOneWidget : findsNothing);
      expect(find.byKey(const ValueKey('contact-add-list-picker')), caller.canEdit ? findsOneWidget : findsNothing);
      expect(find.byKey(const ValueKey('contact-add-list')), caller.canEdit ? findsOneWidget : findsNothing);
      expect(find.byKey(const ValueKey('contact-delete')), caller.canEdit ? findsOneWidget : findsNothing);
      _expectNoCsvControls(tester, '${caller.name} contact detail');
      if (caller.canEdit) {
        await tester.tap(find.byKey(const ValueKey('contact-edit')));
        await tester.pumpAndSettle();
        _expectNoCsvControls(tester, '${caller.name} edit contact form');
        await tester.enterText(find.byKey(const ValueKey('contact-first-name')), 'Grace');
        await tester.pump();
        final save = find.byKey(const ValueKey('contact-save'));
        await tester.ensureVisible(save);
        await tester.pumpAndSettle();
        await tester.tap(save);
        await tester.pumpAndSettle();
        expect(contacts.contactPatches.single.id, 'c1');
        expect(contacts.contactPatches.single.body['first_name'], 'Grace');

        await tester.tap(find.byKey(const ValueKey('contact-add-list-picker')));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Customers').last);
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('contact-add-list')));
        await tester.pumpAndSettle();
        expect(contacts.added, ['l2:c1']);
        await tester.tap(find.byKey(const ValueKey('contact-remove-list-l1')));
        await tester.pumpAndSettle();
        expect(contacts.removed, ['l1:c1']);

        final delete = find.byKey(const ValueKey('contact-delete'));
        await tester.ensureVisible(delete);
        await tester.pumpAndSettle();
        await tester.tap(delete);
        await tester.pumpAndSettle();
        _expectNoCsvControls(tester, '${caller.name} delete contact confirm');
        await tester.tap(find.byKey(const ValueKey('dialog-confirm')));
        await tester.pumpAndSettle();
        expect(contacts.deletedContacts, ['c1']);
        expect(find.byType(ContactsScreen), findsOneWidget);
        expect(find.byKey(const ValueKey('contact-row-c1')), findsNothing);
      }

      // Contact lists.
      _go(tester, '/profile/contacts/lists');
      await tester.pumpAndSettle();
      expect(find.byType(ContactListsScreen), findsOneWidget);
      expect(find.byKey(const ValueKey('contact-list-row-l1')), findsOneWidget);
      expect(find.byKey(const ValueKey('contact-lists-create')), caller.canEdit ? findsOneWidget : findsNothing);
      expect(find.byKey(const ValueKey('contact-list-rename-l1')), caller.canEdit ? findsOneWidget : findsNothing);
      expect(find.byKey(const ValueKey('contact-list-delete-l1')), caller.canEdit ? findsOneWidget : findsNothing);
      _expectNoCsvControls(tester, '${caller.name} lists');
      if (caller.canEdit) {
        await tester.tap(find.byKey(const ValueKey('contact-lists-create')));
        await tester.pumpAndSettle();
        _expectNoCsvControls(tester, '${caller.name} create list dialog');
        await tester.enterText(find.byKey(const ValueKey('contact-list-name')), 'VIPs');
        await tester.pump();
        await tester.tap(find.byKey(const ValueKey('contact-list-save')));
        await tester.pumpAndSettle();
        expect(contacts.listCreates.single['name'], 'VIPs');

        await tester.tap(find.byKey(const ValueKey('contact-list-rename-l1')));
        await tester.pumpAndSettle();
        _expectNoCsvControls(tester, '${caller.name} rename list dialog');
        await tester.enterText(find.byKey(const ValueKey('contact-list-name')), 'Weekly');
        await tester.pump();
        await tester.tap(find.byKey(const ValueKey('contact-list-save')));
        await tester.pumpAndSettle();
        expect(contacts.listPatches.single.id, 'l1');
        expect(contacts.listPatches.single.body['name'], 'Weekly');

        await tester.tap(find.byKey(const ValueKey('contact-list-delete-created1')));
        await tester.pumpAndSettle();
        _expectNoCsvControls(tester, '${caller.name} delete list confirm');
        await tester.tap(find.byKey(const ValueKey('dialog-confirm')));
        await tester.pumpAndSettle();
        expect(contacts.listDeletes, ['created1']);
      }

      // Suppressions: only the owner can remove a bounced entry; nothing else is removable.
      _go(tester, '/profile/contacts/suppressions');
      await tester.pumpAndSettle();
      expect(find.byType(SuppressionsScreen), findsOneWidget);
      expect(find.byKey(const ValueKey('suppression-row-s1')), findsOneWidget);
      expect(find.byKey(const ValueKey('suppression-remove-s1')), caller.isOwner ? findsOneWidget : findsNothing);
      for (final id in ['s2', 's3', 's4']) {
        expect(find.byKey(ValueKey('suppression-remove-$id')), findsNothing, reason: caller.name);
      }
      expect(find.text('Only the workspace owner can remove this.'), caller.isOwner ? findsNothing : findsOneWidget);
      expect(find.text('Only the contact can opt back in.'), findsOneWidget);
      expect(find.text('Complaints cannot be removed.'), findsOneWidget);
      expect(find.text('Set the contact back to subscribed to email them again.'), findsOneWidget);
      _expectNoCsvControls(tester, '${caller.name} suppressions');
      if (caller.isOwner) {
        await tester.tap(find.byKey(const ValueKey('suppression-remove-s1')));
        await tester.pumpAndSettle();
        _expectNoCsvControls(tester, '${caller.name} remove suppression confirm');
        expect(contacts.deletedSuppressions, isEmpty);
        await tester.tap(find.byKey(const ValueKey('dialog-confirm')));
        await tester.pumpAndSettle();
        expect(contacts.deletedSuppressions, ['s1']);
      }

      // Plain-text email target: audience, editor, preview for edit+, owner-only test send.
      _go(tester, '/compose/p1');
      await tester.pumpAndSettle();
      expect(find.byType(ComposerScreen), findsOneWidget);
      expect(find.byType(EmailTargetSection), findsOneWidget);
      expect(find.byType(AudiencePicker), findsOneWidget);
      expect(find.byKey(const ValueKey('email-target-a1')), findsOneWidget);
      final listTile = tester.widget<CheckboxListTile>(find.byKey(const ValueKey('audience-list-l1')));
      expect(listTile.onChanged != null, caller.canEdit, reason: caller.name);
      final beforeToggle = listTile.value ?? false;
      await tester.tap(find.byKey(const ValueKey('audience-list-l1')));
      await tester.pumpAndSettle();
      expect(
        tester.widget<CheckboxListTile>(find.byKey(const ValueKey('audience-list-l1'))).value,
        caller.canEdit ? !beforeToggle : beforeToggle,
        reason: caller.name,
      );
      if (caller.canEdit) {
        await tester.tap(find.byKey(const ValueKey('audience-list-l1')));
        await tester.pumpAndSettle();
        expect(tester.widget<CheckboxListTile>(find.byKey(const ValueKey('audience-list-l1'))).value, beforeToggle);
      }
      expect(
        tester.widget<TextField>(find.byKey(const ValueKey('audience-tag-input'))).enabled,
        caller.canEdit,
        reason: caller.name,
      );
      expect(find.byKey(const ValueKey('audience-add-tag')), caller.canEdit ? findsOneWidget : findsNothing);
      expect(
        tester.widget<TextField>(find.byKey(const ValueKey('email-subject'))).enabled,
        caller.canEdit,
        reason: caller.name,
      );
      expect(
        tester.widget<TextField>(find.byKey(const ValueKey('email-preheader'))).enabled,
        caller.canEdit,
        reason: caller.name,
      );
      expect(
        tester.widget<TextField>(find.byKey(const ValueKey('email-body'))).enabled,
        caller.canEdit,
        reason: caller.name,
      );
      expect(find.byKey(const ValueKey('email-rich-banner')), findsNothing);
      expect(find.byKey(const ValueKey('email-preview-card')), caller.canPreview ? findsOneWidget : findsNothing);
      expect(
        accounts.previewCalls.where((call) => call.id == 'a1').length,
        caller.canPreview ? 1 : 0,
        reason: caller.name,
      );
      if (caller.canPreview) {
        expect(tester.widget<Text>(find.byKey(const ValueKey('email-preview-text'))).data, 'Text of Spring sale');
      }
      expect(find.byKey(const ValueKey('email-test-send')), caller.isOwner ? findsOneWidget : findsNothing);
      _expectNoCsvControls(tester, '${caller.name} composer');
      if (caller.isOwner) {
        final send = find.byKey(const ValueKey('email-test-send'));
        await tester.ensureVisible(send);
        await tester.pumpAndSettle();
        await tester.tap(send);
        await tester.pumpAndSettle();
        expect(accounts.testCalls.single.id, 'a1');
        expect(accounts.testCalls.single.email.subject, 'Spring sale');
      }

      // Target picker offers only accounts inside the caller's limit.
      if (caller.canEdit) {
        final choose = find.byKey(const ValueKey('composer-choose-targets'));
        await tester.ensureVisible(choose);
        await tester.pumpAndSettle();
        await tester.tap(choose);
        await tester.pumpAndSettle();
        expect(find.byType(TargetPickerSheet), findsOneWidget);
        expect(find.byKey(const ValueKey('target-account-a1')), findsOneWidget);
        expect(
          find.byKey(const ValueKey('target-account-a9')),
          caller.seesAllAccounts ? findsOneWidget : findsNothing,
          reason: caller.name,
        );
        await tester.tap(find.byKey(const ValueKey('target-picker-done')));
        await tester.pumpAndSettle();
      } else {
        expect(find.byKey(const ValueKey('composer-choose-targets')), findsNothing);
      }

      // Web-authored email document: read-only, with preview for edit+ and owner-only test send.
      _go(tester, '/compose/p2');
      await tester.pumpAndSettle();
      expect(find.byType(EmailTargetSection), findsOneWidget);
      expect(find.byKey(const ValueKey('email-rich-banner')), findsOneWidget);
      expect(find.byKey(const ValueKey('email-subject')), findsNothing);
      expect(find.byKey(const ValueKey('email-preheader')), findsNothing);
      expect(find.byKey(const ValueKey('email-body')), findsNothing);
      expect(
        tester.widget<CheckboxListTile>(find.byKey(const ValueKey('audience-list-l1'))).onChanged != null,
        caller.canEdit,
        reason: caller.name,
      );
      expect(find.byKey(const ValueKey('email-preview-card')), caller.canPreview ? findsOneWidget : findsNothing);
      expect(find.byKey(const ValueKey('email-preview-rich-note')), caller.canPreview ? findsOneWidget : findsNothing);
      expect(
        accounts.previewCalls.where((call) => call.id == 'a1').length,
        caller.canPreview ? 2 : 0,
        reason: caller.name,
      );
      if (caller.canPreview) {
        expect(tester.widget<Text>(find.byKey(const ValueKey('email-preview-text'))).data, 'Text of Rich post');
      }
      expect(find.byKey(const ValueKey('email-test-send')), caller.isOwner ? findsOneWidget : findsNothing);
      _expectNoCsvControls(tester, '${caller.name} rich composer');

      // An out-of-scope email account is never offered or previewed.
      _go(tester, '/compose/p3');
      await tester.pumpAndSettle();
      expect(find.byType(ComposerScreen), findsOneWidget);
      expect(find.byKey(const ValueKey('composer-target-a9')), findsOneWidget);
      expect(
        find.descendant(
          of: find.byKey(const ValueKey('composer-target-a9')),
          matching: find.text(caller.seesAllAccounts ? 'Other Mailer' : 'a9'),
        ),
        findsOneWidget,
        reason: caller.name,
      );
      expect(
        find.byKey(const ValueKey('email-target-a9')),
        caller.seesAllAccounts ? findsOneWidget : findsNothing,
        reason: caller.name,
      );
      expect(find.byKey(const ValueKey('target-override-a9')), caller.seesAllAccounts ? findsOneWidget : findsNothing);
      expect(
        accounts.previewCalls.where((call) => call.id == 'a9').length,
        caller.seesAllAccounts && caller.canPreview ? 1 : 0,
        reason: caller.name,
      );
      expect(
        find.byKey(const ValueKey('email-test-send')),
        caller.seesAllAccounts && caller.isOwner ? findsOneWidget : findsNothing,
      );
      _expectNoCsvControls(tester, '${caller.name} out-of-scope composer');

      // view attempted no mutation, and only the owner sent a test email.
      if (!caller.canEdit) {
        expect(contacts.contactCreates, isEmpty, reason: caller.name);
        expect(contacts.contactPatches, isEmpty, reason: caller.name);
        expect(contacts.deletedContacts, isEmpty, reason: caller.name);
        expect(contacts.listCreates, isEmpty, reason: caller.name);
        expect(contacts.listPatches, isEmpty, reason: caller.name);
        expect(contacts.listDeletes, isEmpty, reason: caller.name);
        expect(contacts.added, isEmpty, reason: caller.name);
        expect(contacts.removed, isEmpty, reason: caller.name);
        expect(contacts.deletedSuppressions, isEmpty, reason: caller.name);
      }
      expect(accounts.testCalls, caller.isOwner ? hasLength(1) : isEmpty, reason: caller.name);
    });
  }
}
