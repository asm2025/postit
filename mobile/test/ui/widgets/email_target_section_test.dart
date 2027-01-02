import 'dart:async';
import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:material_ui/material_ui.dart';
import 'package:postit/api/exports.dart';
import 'package:postit/data/http/api_error.dart';
import 'package:postit/l10n/gen/app_localizations.dart';
import 'package:postit/state/accounts.dart';
import 'package:postit/state/brand_profile.dart';
import 'package:postit/state/composer_state.dart';
import 'package:postit/state/contacts.dart';
import 'package:postit/state/email_preview.dart';
import 'package:postit/state/providers.dart';
import 'package:postit/state/validation.dart';
import 'package:postit/state/workspace.dart';
import 'package:postit/ui/theme/app_theme.dart';
import 'package:postit/ui/widgets/email_target_section.dart';

import '../../helpers/fake_accounts.dart';
import '../../helpers/fake_brand_campaigns.dart';
import '../../helpers/fake_contacts.dart';

class _Job {
  _Job(this.wait, this.callback);
  final Duration wait;
  final void Function() callback;
  bool canceled = false;
}

class _Scheduler {
  final jobs = <_Job>[];

  ScheduleCancel schedule(Duration wait, void Function() callback) {
    final job = _Job(wait, callback);
    jobs.add(job);
    return () {
      job.canceled = true;
      jobs.remove(job);
    };
  }

  void runLast() {
    final job = jobs.removeLast();
    expect(job.canceled, isFalse);
    job.callback();
  }
}

class _Host extends StatefulWidget {
  const _Host({super.key, required this.token, required this.initial, required this.account, required this.platform});

  final Object token;
  final ComposerState initial;
  final AccountDto account;
  final AgentDescriptor platform;

  @override
  State<_Host> createState() => _HostState();
}

class _HostState extends State<_Host> {
  late ComposerState state = widget.initial;
  final changes = <TargetOverride?>[];

  @override
  Widget build(BuildContext context) => SingleChildScrollView(
    child: EmailTargetSection(
      composerToken: widget.token,
      account: widget.account,
      platform: widget.platform,
      state: state,
      onChanged: (override) {
        changes.add(override);
        setState(() {
          state = reduceComposer(state, SetOverride(widget.account.id, override));
        });
      },
    ),
  );
}

class _Setup {
  _Setup({
    required this.hostKey,
    required this.router,
    required this.accounts,
    required this.scheduler,
    required this.contacts,
  });

  final GlobalKey<_HostState> hostKey;
  final GoRouter router;
  final FakeAccountsRepository accounts;
  final _Scheduler scheduler;
  final FakeContactsRepository contacts;
}

Map<String, Object?> _format(String id) => {
  'id': id,
  'media': {
    'aspect_ratios': <Object?>[],
    'kinds': <Object?>[],
    'max_count': 0,
    'min_count': 0,
    'mime_types': <Object?>[],
    'safe_zones': <Object?>[],
  },
  'text': {'max': 100000, 'measure': 'graphemes', 'required': false},
};

AgentDescriptor _platform({String id = 'p3', String name = 'Mailer', bool email = true, String kind = 'direct'}) =>
    AgentDescriptor.fromJson({
      'platform': id,
      'display_name': name,
      'brand_color': '#336699',
      'kind': kind,
      'connect': {'method': 'credentials', 'schema': <String, Object?>{}},
      'formats': [if (email) _format('html_email') else _format('text')],
      'capabilities': <Object?>[],
      'config_schema_version': 1,
      'quota_buckets': <Object?>[],
      'options_schema': {'type': 'object', 'properties': <String, Object?>{}},
      'guide': {'steps': <Object?>[], 'url': null},
    });

AccountDto _account({
  String id = 'a3',
  String name = 'Newsletter',
  String platform = 'p3',
  List<Map<String, Object?>>? formats,
}) => AccountDto.fromJson({
  'id': id,
  'platform': platform,
  'display_name': name,
  'remote_account_id': 'r-$id',
  'status': 'active',
  'test_account': false,
  'created_at': '2026-10-01T10:00:00Z',
  'updated_at': '2026-10-01T10:00:00Z',
  'formats': ?formats,
});

Map<String, Object?> _docJson({
  String subject = 'Spring sale',
  String? preheader,
  String language = 'en-US',
  List<Object?> blocks = const [
    {'type': 'text', 'text': 'Our sale starts today.'},
  ],
}) => {'subject': subject, 'preheader': ?preheader, 'language': language, 'blocks': blocks};

ComposerState _savedState({
  List<String> targets = const ['a3'],
  bool withOverride = false,
  Map<String, Object?> patch = const {},
  Map<String, Object?> options = const {},
}) {
  const base = BaseFields(
    text: 'Shared',
    link: null,
    tags: [],
    media: [],
    discloseAiGenerated: false,
    campaignId: null,
  );
  final overrides = withOverride ? {'a3': TargetOverride(patch: patch, options: options)} : <String, TargetOverride>{};
  return ComposerState(
    postId: 'p1',
    etag: '"v1-p1h"',
    version: 1,
    status: PostStatusDto.draft,
    hasLiveHistory: false,
    base: base,
    targets: targets,
    overrides: overrides,
    generationId: null,
    beforeDraft: null,
    saved: SavedContent(
      base: base,
      targets: targets,
      overrides: {
        for (final entry in overrides.entries)
          entry.key: TargetOverride(patch: {...entry.value.patch}, options: {...entry.value.options}),
      },
      generationId: null,
    ),
    lastPublished: const [],
  );
}

Violation _violation(String code, {String? path, Map<String, Object?>? params}) =>
    Violation.fromJson({'code': code, 'path': ?path, 'params': ?params});

ApiError _apiError(
  int status,
  String code, {
  String? detail,
  List<Violation> violations = const [],
  Duration? retryAfter,
  String? reason,
}) => ApiError(status, code, detail, null, violations, null, retryAfter, null, null, null, reason);

Future<_Setup> _pump(
  WidgetTester tester, {
  required ComposerState initial,
  AgentDescriptor? platform,
  AccountDto? account,
  FakeAccountsRepository? accounts,
  FakeContactsRepository? contacts,
  BrandProfileDto? brand,
  Access access = const Access.own(),
  TextDirection direction = TextDirection.ltr,
  Size size = const Size(400, 1600),
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final accountDto = account ?? _account();
  final platformDto = platform ?? _platform();
  final accountsRepo = accounts ?? FakeAccountsRepository([accountDto]);
  final contactsRepo =
      contacts ??
      FakeContactsRepository(
        lists: [
          fakeContactList('l1', name: 'Newsletter', members: 3),
          fakeContactList('l2', name: 'Customers', members: 12),
        ],
      );
  final brandRepo = FakeBrandProfileRepository(brand ?? fakeBrandProfile());
  final scheduler = _Scheduler();
  final token = Object();
  final hostKey = GlobalKey<_HostState>();
  final router = GoRouter(
    initialLocation: '/compose',
    routes: [
      GoRoute(
        path: '/compose',
        builder: (_, _) => Scaffold(
          body: _Host(key: hostKey, token: token, initial: initial, account: accountDto, platform: platformDto),
        ),
      ),
      GoRoute(
        path: '/profile/accounts/:id',
        builder: (_, state) => Scaffold(body: Text('Account ${state.pathParameters['id']}')),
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
        accountsRepositoryProvider.overrideWithValue(accountsRepo),
        contactsRepositoryProvider.overrideWithValue(contactsRepo),
        brandProfileRepositoryProvider.overrideWithValue(brandRepo),
        workspaceAccessProvider.overrideWithValue(access),
        emailPreviewSchedulerProvider.overrideWithValue(scheduler.schedule),
        clockProvider.overrideWithValue(() => DateTime.utc(2026, 12, 31, 12)),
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
  return _Setup(hostKey: hostKey, router: router, accounts: accountsRepo, scheduler: scheduler, contacts: contactsRepo);
}

Future<void> _editAndFire(WidgetTester tester, _Setup setup, {String subject = 'Changed'}) async {
  await tester.enterText(find.byKey(const ValueKey('email-subject')), subject);
  await tester.pump();
  expect(setup.scheduler.jobs, isNotEmpty);
  setup.scheduler.runLast();
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('opening an untouched email target does not dirty the composer or request a preview', (tester) async {
    final setup = await _pump(tester, initial: _savedState(targets: ['a3']));

    expect(setup.hostKey.currentState!.changes, isEmpty);
    expect(isComposerDirty(setup.hostKey.currentState!.state), isFalse);
    expect(setup.accounts.previewCalls, isEmpty);
    expect(setup.scheduler.jobs, isEmpty);
    expect(find.text('Write the email to see its preview.'), findsOneWidget);
    final send = find.byKey(const ValueKey('email-test-send'));
    expect(send, findsOneWidget);
    expect(tester.widget<OutlinedButton>(send).onPressed, isNull);
  });

  testWidgets('ticking and unticking a list and adding and removing a tag leave the composer clean', (tester) async {
    final setup = await _pump(tester, initial: _savedState(targets: ['a3']));
    expect(isComposerDirty(setup.hostKey.currentState!.state), isFalse);

    await tester.tap(find.byKey(const ValueKey('audience-list-l1')));
    await tester.pumpAndSettle();
    expect(setup.hostKey.currentState!.state.overrides['a3']!.options['lists'], ['l1']);
    expect(isComposerDirty(setup.hostKey.currentState!.state), isTrue);
    expect(setup.accounts.previewCalls, isEmpty);
    expect(setup.scheduler.jobs, isEmpty);

    await tester.tap(find.byKey(const ValueKey('audience-list-l1')));
    await tester.pumpAndSettle();
    expect(setup.hostKey.currentState!.state.overrides, isEmpty);
    expect(setup.hostKey.currentState!.changes.last, isNull);
    expect(isComposerDirty(setup.hostKey.currentState!.state), isFalse);

    await tester.enterText(find.byKey(const ValueKey('audience-tag-input')), 'vip');
    await tester.tap(find.byKey(const ValueKey('audience-add-tag')));
    await tester.pumpAndSettle();
    expect(setup.hostKey.currentState!.state.overrides['a3']!.options['tags'], ['vip']);
    expect(isComposerDirty(setup.hostKey.currentState!.state), isTrue);

    await tester.tap(
      find.descendant(of: find.byKey(const ValueKey('audience-tag-vip')), matching: find.byIcon(LucideIcons.x)),
    );
    await tester.pumpAndSettle();
    expect(setup.hostKey.currentState!.state.overrides, isEmpty);
    expect(setup.hostKey.currentState!.changes.last, isNull);
    expect(isComposerDirty(setup.hostKey.currentState!.state), isFalse);
  });

  testWidgets('audience tags keep spaces and a leading # verbatim', (tester) async {
    final setup = await _pump(tester, initial: _savedState(targets: ['a3']));
    await tester.enterText(find.byKey(const ValueKey('audience-tag-input')), 'summer sale');
    await tester.tap(find.byKey(const ValueKey('audience-add-tag')));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const ValueKey('audience-tag-input')), '#launch');
    await tester.tap(find.byKey(const ValueKey('audience-add-tag')));
    await tester.pumpAndSettle();

    expect(setup.hostKey.currentState!.state.overrides['a3']!.options['tags'], ['summer sale', '#launch']);
    expect(find.text('summer sale'), findsOneWidget);
    expect(find.text('#launch'), findsOneWidget);
    expect(find.text('#summer sale'), findsNothing);
  });

  testWidgets('audience changes preserve the document and the other options', (tester) async {
    final doc = _docJson();
    final setup = await _pump(
      tester,
      initial: _savedState(
        withOverride: true,
        patch: {'email': doc},
        options: const {'open_tracking': false, 'board': 'b'},
      ),
    );
    expect(setup.hostKey.currentState!.changes, isEmpty);

    await tester.tap(find.byKey(const ValueKey('audience-list-l2')));
    await tester.pumpAndSettle();
    final own = setup.hostKey.currentState!.state.overrides['a3']!;
    expect(own.options, {
      'open_tracking': false,
      'board': 'b',
      'lists': ['l2'],
    });
    expect(jsonEncode(own.patch['email']), jsonEncode(doc));

    await tester.tap(find.byKey(const ValueKey('audience-list-l2')));
    await tester.pumpAndSettle();
    expect(setup.hostKey.currentState!.state.overrides['a3']!.options, {'open_tracking': false, 'board': 'b'});
    expect(isComposerDirty(setup.hostKey.currentState!.state), isFalse);
  });

  testWidgets('editing subject, preheader, and body writes a single-block EmailDocument', (tester) async {
    final semantics = tester.ensureSemantics();
    final setup = await _pump(tester, initial: _savedState(targets: ['a3']));
    expect(find.bySemanticsLabel('Subject (required)'), findsOneWidget);

    await tester.enterText(find.byKey(const ValueKey('email-subject')), 'Hello');
    await tester.pump();
    var doc = setup.hostKey.currentState!.state.overrides['a3']!.patch['email'] as Map<String, Object?>;
    expect(doc['subject'], 'Hello');
    expect(doc['language'], 'en-US');
    expect(doc['blocks'], isEmpty);
    expect(doc.containsKey('preheader'), isFalse);

    await tester.enterText(find.byKey(const ValueKey('email-body')), 'First line\n\nSecond');
    await tester.pump();
    doc = setup.hostKey.currentState!.state.overrides['a3']!.patch['email'] as Map<String, Object?>;
    expect(doc['subject'], 'Hello');
    expect(doc['blocks'], [
      {'type': 'text', 'text': 'First line\n\nSecond'},
    ]);

    await tester.enterText(find.byKey(const ValueKey('email-preheader')), 'Preview ');
    await tester.pump();
    doc = setup.hostKey.currentState!.state.overrides['a3']!.patch['email'] as Map<String, Object?>;
    expect(doc['preheader'], 'Preview ');
    expect(isComposerDirty(setup.hostKey.currentState!.state), isTrue);
    semantics.dispose();
  });

  testWidgets('typing the first characters of a new email previews once, 600 ms after the last change', (tester) async {
    final setup = await _pump(tester, initial: _savedState(targets: ['a3']));
    expect(setup.accounts.previewCalls, isEmpty);

    await tester.enterText(find.byKey(const ValueKey('email-subject')), 'S');
    await tester.pump();
    expect(setup.scheduler.jobs, hasLength(1));
    expect(setup.scheduler.jobs.single.wait, const Duration(milliseconds: 600));
    expect(setup.accounts.previewCalls, isEmpty);

    await tester.enterText(find.byKey(const ValueKey('email-subject')), 'Sp');
    await tester.pump();
    expect(setup.scheduler.jobs, hasLength(1));
    expect(setup.accounts.previewCalls, isEmpty);

    setup.scheduler.runLast();
    await tester.pumpAndSettle();
    expect(setup.accounts.previewCalls, hasLength(1));
    expect(setup.accounts.previewCalls.single.email.subject, 'Sp');
    expect(setup.accounts.previewCalls.single.options, isEmpty);
  });

  testWidgets('an email already on the post is previewed at once', (tester) async {
    final doc = _docJson(
      subject: 'Saved',
      blocks: const [
        {'type': 'text', 'text': 'Body'},
      ],
    );
    final setup = await _pump(tester, initial: _savedState(withOverride: true, patch: {'email': doc}));

    expect(setup.accounts.previewCalls, hasLength(1));
    expect(setup.accounts.previewCalls.single.email.subject, 'Saved');
    expect(setup.scheduler.jobs, isEmpty);
    expect(find.text('Text of Saved'), findsOneWidget);
    expect(setup.hostKey.currentState!.changes, isEmpty);
    expect(isComposerDirty(setup.hostKey.currentState!.state), isFalse);
  });

  testWidgets('the preview shows the server subject, preheader, text, and violations', (tester) async {
    final accounts = FakeAccountsRepository([_account()])
      ..previewAnswer = (_, _, _) => EmailPreviewDto(
        subject: 'Server subject',
        preheader: 'Server preview text',
        html: '<p>x</p>',
        text: 'Server text',
        violations: [
          _violation('option_required', path: 'options.lists', params: const {'name': 'lists'}),
        ],
      );
    await _pump(
      tester,
      initial: _savedState(
        withOverride: true,
        patch: {'email': _docJson(subject: 'Draft', preheader: 'Draft preview')},
      ),
      accounts: accounts,
    );

    expect(tester.widget<Text>(find.byKey(const ValueKey('email-preview-subject'))).data, 'Server subject');
    expect(tester.widget<Text>(find.byKey(const ValueKey('email-preview-preheader'))).data, 'Server preview text');
    expect(tester.widget<Text>(find.byKey(const ValueKey('email-preview-text'))).data, 'Server text');
    expect(find.text('Choose at least one contact list.'), findsOneWidget);
  });

  testWidgets('a web-authored rich document is read-only with the server preview', (tester) async {
    final doc = _docJson(
      blocks: const [
        {'type': 'heading', 'level': 'h1', 'text': 'Hello'},
        {'type': 'image', 'asset': 'm1', 'alt': 'A cat'},
        {'type': 'html', 'html': '<p>Hi</p>'},
      ],
    );
    final setup = await _pump(tester, initial: _savedState(withOverride: true, patch: {'email': doc}));

    expect(find.textContaining('layout blocks'), findsOneWidget);
    expect(find.textContaining('Recipients get the full HTML layout'), findsOneWidget);
    expect(find.byKey(const ValueKey('email-subject')), findsNothing);
    expect(find.byKey(const ValueKey('email-body')), findsNothing);
    expect(setup.accounts.previewCalls, hasLength(1));
    expect(setup.accounts.previewCalls.single.email.blocks, hasLength(3));
    expect(find.text('Text of Spring sale'), findsOneWidget);
    expect(setup.hostKey.currentState!.changes, isEmpty);
    expect(jsonEncode(setup.hostKey.currentState!.state.overrides['a3']!.patch['email']), jsonEncode(doc));
    expect(find.byKey(const ValueKey('email-test-send')), findsOneWidget);
  });

  testWidgets('an unreadable stored email shows a notice and keeps its raw JSON on an audience change', (tester) async {
    final raw = {
      'subject': 'Mystery',
      'language': 'en-US',
      'blocks': [
        {'type': 'video', 'url': 'https://example.com/v.mp4'},
      ],
    };
    final setup = await _pump(tester, initial: _savedState(withOverride: true, patch: {'email': raw}));

    expect(find.textContaining('needs a newer version'), findsOneWidget);
    expect(find.byKey(const ValueKey('email-subject')), findsNothing);
    expect(find.byKey(const ValueKey('email-body')), findsNothing);
    expect(find.byKey(const ValueKey('email-preview-card')), findsNothing);
    expect(find.byKey(const ValueKey('email-test-send')), findsNothing);
    expect(setup.accounts.previewCalls, isEmpty);

    await tester.tap(find.byKey(const ValueKey('audience-list-l1')));
    await tester.pumpAndSettle();
    final own = setup.hostKey.currentState!.state.overrides['a3']!;
    expect(own.options['lists'], ['l1']);
    expect(own.patch['email'], raw);
  });

  testWidgets('an AI-drafted multi-text-block document stays editable and saves one block once edited', (tester) async {
    final doc = _docJson(
      subject: 'AI post',
      blocks: const [
        {'type': 'text', 'text': 'Para 1'},
        {'type': 'text', 'text': 'Para 2'},
      ],
    );
    final setup = await _pump(tester, initial: _savedState(withOverride: true, patch: {'email': doc}));

    expect(setup.accounts.previewCalls, hasLength(1));
    expect(setup.hostKey.currentState!.changes, isEmpty);
    expect(tester.widget<TextField>(find.byKey(const ValueKey('email-subject'))).controller!.text, 'AI post');
    expect(tester.widget<TextField>(find.byKey(const ValueKey('email-body'))).controller!.text, 'Para 1\n\nPara 2');

    await tester.enterText(find.byKey(const ValueKey('email-body')), 'Para 1\n\nPara 2\nMore');
    await tester.pump();
    final saved = setup.hostKey.currentState!.state.overrides['a3']!.patch['email'] as Map<String, Object?>;
    expect(saved['subject'], 'AI post');
    expect(saved['language'], 'en-US');
    expect(saved['blocks'], [
      {'type': 'text', 'text': 'Para 1\n\nPara 2\nMore'},
    ]);
  });

  testWidgets('the preview follows the document language inside an RTL app', (tester) async {
    final doc = _docJson(subject: 'English subject');
    await _pump(
      tester,
      initial: _savedState(withOverride: true, patch: {'email': doc}),
      direction: TextDirection.rtl,
    );

    final directionality = tester.widget<Directionality>(
      find
          .ancestor(of: find.byKey(const ValueKey('email-preview-subject')), matching: find.byType(Directionality))
          .first,
    );
    expect(directionality.textDirection, TextDirection.ltr);
    expect(find.text('English subject'), findsWidgets);
    expect(find.text('Text of English subject'), findsOneWidget);
  });

  testWidgets('the editable text fields follow the content direction', (tester) async {
    final doc = _docJson(subject: 'مرحبا');
    await _pump(tester, initial: _savedState(withOverride: true, patch: {'email': doc}));
    expect(tester.widget<TextField>(find.byKey(const ValueKey('email-subject'))).textDirection, TextDirection.rtl);
  });

  testWidgets('a preview 422 with renderer violations keeps the last preview dimmed and lists them', (tester) async {
    final setup = await _pump(tester, initial: _savedState(withOverride: true, patch: {'email': _docJson()}));
    expect(find.text('Text of Spring sale'), findsOneWidget);
    setup.accounts.previewError = _apiError(
      422,
      'validation_failed',
      violations: [_violation('email_merge_tag_invalid', path: 'email.blocks[1].text')],
    );

    await _editAndFire(tester, setup);

    expect(find.textContaining('last preview that worked'), findsOneWidget);
    expect(find.textContaining('Email block 2:'), findsOneWidget);
    expect(find.textContaining('merge tag'), findsOneWidget);
    final content = tester.widget<Opacity>(find.byKey(const ValueKey('email-preview-content')));
    expect(content.opacity, 0.5);
    expect(find.text('Text of Spring sale'), findsOneWidget);
  });

  testWidgets('a preview 429 keeps the last preview and says how long it waits', (tester) async {
    final setup = await _pump(tester, initial: _savedState(withOverride: true, patch: {'email': _docJson()}));
    setup.accounts.previewError = _apiError(429, 'rate_limited', retryAfter: const Duration(seconds: 7));

    await _editAndFire(tester, setup);

    expect(find.text('Preview paused for 7 s'), findsOneWidget);
    expect(find.text('Text of Spring sale'), findsOneWidget);
    expect(tester.widget<Opacity>(find.byKey(const ValueKey('email-preview-content'))).opacity, 1.0);
    expect(setup.scheduler.jobs, hasLength(1));
    expect(setup.scheduler.jobs.single.wait, const Duration(seconds: 7));
  });

  testWidgets('a preview 422 account_disconnected says the account is disconnected', (tester) async {
    final setup = await _pump(tester, initial: _savedState(withOverride: true, patch: {'email': _docJson()}));
    setup.accounts.previewError = _apiError(422, 'validation_failed', reason: 'account_disconnected');

    await _editAndFire(tester, setup);

    expect(find.text('This account is disconnected. Reconnect it to see the preview.'), findsOneWidget);
    expect(find.text('The preview could not be built.'), findsNothing);
    expect(find.text('The request was not valid.'), findsOneWidget);
    expect(tester.widget<Opacity>(find.byKey(const ValueKey('email-preview-content'))).opacity, 1.0);
  });

  testWidgets('a preview 422 without violations or reason says the preview is unavailable', (tester) async {
    final setup = await _pump(tester, initial: _savedState(withOverride: true, patch: {'email': _docJson()}));
    setup.accounts.previewError = _apiError(422, 'validation_failed');

    await _editAndFire(tester, setup);

    expect(find.text('The preview could not be built.'), findsOneWidget);
    expect(find.text('This account is disconnected. Reconnect it to see the preview.'), findsNothing);
    expect(find.text('The request was not valid.'), findsOneWidget);
    expect(tester.widget<Opacity>(find.byKey(const ValueKey('email-preview-content'))).opacity, 1.0);
  });

  testWidgets('a preview 503 leaves the last preview undimmed', (tester) async {
    final setup = await _pump(tester, initial: _savedState(withOverride: true, patch: {'email': _docJson()}));
    setup.accounts.previewError = _apiError(503, 'platform_unavailable');

    await _editAndFire(tester, setup);

    expect(find.text("This platform isn't available right now. Try again later."), findsOneWidget);
    expect(find.text('Text of Spring sale'), findsOneWidget);
    expect(tester.widget<Opacity>(find.byKey(const ValueKey('email-preview-content'))).opacity, 1.0);
  });

  testWidgets('a failed preview of a read-only email can be tried again', (tester) async {
    final accounts = FakeAccountsRepository([_account()])..previewError = _apiError(503, 'platform_unavailable');
    final setup = await _pump(
      tester,
      accounts: accounts,
      initial: _savedState(
        withOverride: true,
        patch: {
          'email': _docJson(
            blocks: const [
              {'type': 'heading', 'level': 'h1', 'text': 'Hello'},
              {'type': 'text', 'text': 'Our sale starts today.'},
            ],
          ),
        },
      ),
    );
    expect(find.byKey(const ValueKey('email-preview-error')), findsOneWidget);
    final sent = setup.accounts.previewCalls.length;

    accounts.previewError = null;
    await tester.tap(find.byKey(const ValueKey('email-preview-retry')));
    await tester.pumpAndSettle();
    expect(setup.accounts.previewCalls.length, sent + 1);
    expect(find.text('Text of Spring sale'), findsOneWidget);
    expect(find.byKey(const ValueKey('email-preview-error')), findsNothing);
    expect(find.byKey(const ValueKey('email-preview-retry')), findsNothing);
  });

  testWidgets('view access makes the fields read-only and hides the preview and test send', (tester) async {
    await _pump(
      tester,
      initial: _savedState(withOverride: true, patch: {'email': _docJson()}),
      access: Access.delegated(DelegatedLevel.view, allAccounts: true, accountIds: const []),
    );

    expect(tester.widget<TextField>(find.byKey(const ValueKey('email-subject'))).enabled, isFalse);
    expect(tester.widget<TextField>(find.byKey(const ValueKey('email-body'))).enabled, isFalse);
    expect(tester.widget<CheckboxListTile>(find.byKey(const ValueKey('audience-list-l1'))).onChanged, isNull);
    expect(find.byKey(const ValueKey('email-preview-card')), findsNothing);
    expect(find.byKey(const ValueKey('email-test-send')), findsNothing);
  });

  testWidgets('a publish delegate can edit the email, see the preview, and pick the audience but cannot test send', (
    tester,
  ) async {
    final setup = await _pump(
      tester,
      initial: _savedState(withOverride: true, patch: {'email': _docJson()}),
      access: Access.delegated(DelegatedLevel.publish, allAccounts: false, accountIds: const ['a3']),
    );

    expect(tester.widget<TextField>(find.byKey(const ValueKey('email-subject'))).enabled, isTrue);
    expect(tester.widget<CheckboxListTile>(find.byKey(const ValueKey('audience-list-l1'))).onChanged, isNotNull);
    expect(find.byKey(const ValueKey('email-preview-card')), findsOneWidget);
    expect(setup.accounts.previewCalls, hasLength(1));
    expect(find.byKey(const ValueKey('email-test-send')), findsNothing);

    await tester.enterText(find.byKey(const ValueKey('email-subject')), 'Delegate edit');
    await tester.pump();
    final saved = setup.hostKey.currentState!.state.overrides['a3']!.patch['email'] as Map<String, Object?>;
    expect(saved['subject'], 'Delegate edit');
  });

  testWidgets('test send is owner-only', (tester) async {
    final setup = await _pump(
      tester,
      initial: _savedState(withOverride: true, patch: {'email': _docJson()}),
      access: Access.delegated(DelegatedLevel.edit, allAccounts: true, accountIds: const []),
    );
    expect(find.byKey(const ValueKey('email-test-send')), findsNothing);
    expect(setup.accounts.testCalls, isEmpty);
  });

  testWidgets('editing the email clears a previous test send result or error', (tester) async {
    final accounts = FakeAccountsRepository([_account()]);
    await _pump(
      tester,
      initial: _savedState(withOverride: true, patch: {'email': _docJson()}),
      accounts: accounts,
    );

    await tester.tap(find.byKey(const ValueKey('email-test-send')));
    await tester.pumpAndSettle();
    expect(find.text('Sent to your verified email address.'), findsOneWidget);
    await tester.enterText(find.byKey(const ValueKey('email-subject')), 'Changed');
    await tester.pump();
    expect(find.text('Sent to your verified email address.'), findsNothing);

    accounts.testError = _apiError(409, 'email_address_missing');
    await tester.tap(find.byKey(const ValueKey('email-test-send')));
    await tester.pumpAndSettle();
    expect(find.text('Verify your email address in your profile first.'), findsOneWidget);
    await tester.enterText(find.byKey(const ValueKey('email-body')), 'New body');
    await tester.pump();
    expect(find.text('Verify your email address in your profile first.'), findsNothing);
  });

  testWidgets('test send guards a double tap and sends the current document', (tester) async {
    final gate = Completer<void>();
    final accounts = FakeAccountsRepository([_account()])..testGate = gate;
    await _pump(
      tester,
      initial: _savedState(withOverride: true, patch: {'email': _docJson()}),
      accounts: accounts,
    );

    await tester.tap(find.byKey(const ValueKey('email-test-send')));
    await tester.pump();
    expect(accounts.testCalls, hasLength(1));
    expect(find.text('Sending a test email…'), findsOneWidget);
    expect(tester.widget<OutlinedButton>(find.byKey(const ValueKey('email-test-send'))).onPressed, isNull);

    await tester.tap(find.byKey(const ValueKey('email-test-send')), warnIfMissed: false);
    await tester.pump();
    expect(accounts.testCalls, hasLength(1));

    gate.complete();
    await tester.pumpAndSettle();
    expect(find.text('Sent to your verified email address.'), findsOneWidget);
    expect(accounts.testCalls.single.id, 'a3');
    expect(accounts.testCalls.single.email.subject, 'Spring sale');
  });

  final errorCases = <({String name, ApiError error, String text})>[
    (
      name: 'email_address_missing',
      error: _apiError(409, 'email_address_missing'),
      text: 'Verify your email address in your profile first.',
    ),
    (
      name: 'live_publish_disabled',
      error: _apiError(409, 'live_publish_disabled'),
      text: 'Live sending is off for this deployment.',
    ),
    (
      name: 'test_send_refused',
      error: _apiError(409, 'test_send_refused', detail: 'recipient_refused'),
      text: 'Reason: recipient_refused',
    ),
    (
      name: 'platform_disabled',
      error: _apiError(409, 'platform_disabled'),
      text: 'An admin has switched this platform off.',
    ),
    (
      name: 'platform_unavailable',
      error: _apiError(503, 'platform_unavailable'),
      text: "This platform isn't available right now. Try again later.",
    ),
    (
      name: 'request_timeout',
      error: _apiError(408, 'request_timeout'),
      text: 'The mail server took too long. Try again in a moment.',
    ),
    (
      name: 'rate_limited wait',
      error: _apiError(429, 'rate_limited', retryAfter: const Duration(seconds: 42)),
      text: 'Too many tries. Try again in 42 s.',
    ),
    (
      name: 'rate_limited without Retry-After',
      error: _apiError(429, 'rate_limited'),
      text: 'Too many requests. Wait a moment and try again.',
    ),
    (
      name: 'credentials_invalid',
      error: _apiError(422, 'credentials_invalid'),
      text: "The mail server refused this account's sign-in. Check the account's settings.",
    ),
  ];
  for (final testCase in errorCases) {
    testWidgets('test send shows ${testCase.name}', (tester) async {
      final accounts = FakeAccountsRepository([_account()])..testError = testCase.error;
      await _pump(
        tester,
        initial: _savedState(withOverride: true, patch: {'email': _docJson()}),
        accounts: accounts,
      );

      await tester.tap(find.byKey(const ValueKey('email-test-send')));
      await tester.pumpAndSettle();

      expect(find.textContaining(testCase.text), findsOneWidget);
      expect(tester.widget<OutlinedButton>(find.byKey(const ValueKey('email-test-send'))).onPressed, isNotNull);
    });
  }

  testWidgets('test send validation_failed lists the violations', (tester) async {
    final accounts = FakeAccountsRepository([_account()])
      ..testError = _apiError(
        422,
        'validation_failed',
        violations: [_violation('email_merge_tag_invalid', path: 'email.blocks[1].text')],
      );
    await _pump(
      tester,
      initial: _savedState(withOverride: true, patch: {'email': _docJson()}),
      accounts: accounts,
    );

    await tester.tap(find.byKey(const ValueKey('email-test-send')));
    await tester.pumpAndSettle();

    expect(find.textContaining('Email block 2:'), findsOneWidget);
    expect(find.textContaining('merge tag'), findsOneWidget);
    expect(find.text('The request was not valid.'), findsNothing);
  });

  testWidgets('credentials_invalid links to the account settings', (tester) async {
    final accounts = FakeAccountsRepository([_account()])..testError = _apiError(422, 'credentials_invalid');
    final setup = await _pump(
      tester,
      initial: _savedState(withOverride: true, patch: {'email': _docJson()}),
      accounts: accounts,
    );

    await tester.tap(find.byKey(const ValueKey('email-test-send')));
    await tester.pumpAndSettle();

    final link = find.byKey(const ValueKey('email-test-open-account'));
    expect(link, findsOneWidget);
    expect(find.text('Open the account'), findsOneWidget);
    await tester.tap(link);
    await tester.pumpAndSettle();
    expect(setup.router.state.uri.path, '/profile/accounts/a3');
    expect(find.text('Account a3'), findsOneWidget);
  });

  testWidgets('a direct platform without html_email shows the audience picker and the placeholder', (tester) async {
    await _pump(
      tester,
      initial: _savedState(targets: ['a3']),
      platform: _platform(email: false),
    );

    expect(find.text('Audience'), findsOneWidget);
    final placeholder = find.text("This account's content can't be edited in the app yet.");
    expect(placeholder, findsOneWidget);
    expect(tester.getTopLeft(placeholder).dy, greaterThan(tester.getTopLeft(find.text('Audience')).dy));
    expect(find.byKey(const ValueKey('email-subject')), findsNothing);
    expect(find.byKey(const ValueKey('email-preview-card')), findsNothing);
    expect(find.byKey(const ValueKey('email-test-send')), findsNothing);
  });

  testWidgets('an account format declaring html_email enables the editor', (tester) async {
    await _pump(
      tester,
      initial: _savedState(targets: ['a3']),
      platform: _platform(email: false),
      account: _account(formats: [_format('html_email')]),
    );
    expect(find.byKey(const ValueKey('email-subject')), findsOneWidget);
  });
}
