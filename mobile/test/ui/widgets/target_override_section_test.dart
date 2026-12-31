import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:postit/api/exports.dart';
import 'package:postit/l10n/gen/app_localizations.dart';
import 'package:postit/state/accounts.dart';
import 'package:postit/state/composer_state.dart';
import 'package:postit/state/media.dart';
import 'package:postit/state/workspace.dart';
import 'package:postit/ui/theme/app_theme.dart';
import 'package:postit/ui/widgets/target_override_section.dart';

import '../../helpers/fake_accounts.dart';
import '../../helpers/fake_media.dart';

AgentDescriptor _platform({String kind = 'broadcast', List<Object?>? formats}) => AgentDescriptor.fromJson({
  'platform': 'p1',
  'display_name': 'Social One',
  'brand_color': '#336699',
  'kind': kind,
  'connect': {'method': 'credentials', 'schema': <String, Object?>{}},
  'formats':
      formats ??
      [
        {
          'id': 'text',
          'media': {
            'aspect_ratios': <Object?>[],
            'kinds': <Object?>[],
            'max_count': 0,
            'min_count': 0,
            'mime_types': <Object?>[],
            'safe_zones': <Object?>[],
          },
          'text': {'max': 280, 'measure': 'graphemes', 'required': true},
        },
      ],
  'capabilities': <Object?>[],
  'config_schema_version': 1,
  'quota_buckets': <Object?>[],
  'options_schema': {'type': 'object', 'properties': <String, Object?>{}},
  'guide': {'steps': <Object?>[], 'url': null},
});

AccountDto _account({List<FormatSpec>? formats}) => AccountDto.fromJson({
  'id': 'a1',
  'platform': 'p1',
  'display_name': 'Shop',
  'remote_account_id': 'r1',
  'status': 'active',
  'test_account': false,
  'created_at': '2026-10-01T10:00:00Z',
  'updated_at': '2026-10-01T10:00:00Z',
  'formats': ?formats?.map((f) => f.toJson()).toList(),
});

class _Host extends StatefulWidget {
  const _Host({
    super.key,
    required this.account,
    required this.platform,
    required this.initial,
    this.directContentBuilder,
  });

  final AccountDto account;
  final AgentDescriptor platform;
  final ComposerState initial;
  final Widget Function(AccountDto)? directContentBuilder;

  @override
  State<_Host> createState() => _HostState();
}

class _HostState extends State<_Host> {
  late ComposerState state = widget.initial;

  @override
  Widget build(BuildContext context) => TargetOverrideSection(
    account: widget.account,
    platform: widget.platform,
    state: state,
    directContentBuilder: widget.directContentBuilder,
    onChanged: (override) => setState(() {
      state = reduceComposer(state, SetOverride(widget.account.id, override));
    }),
  );
}

Widget _wrap(
  Widget child, {
  required FakeAccountsRepository accountsRepo,
  FakeMediaRepository? mediaRepo,
  TextDirection direction = TextDirection.ltr,
}) => ProviderScope(
  overrides: [
    accountsRepositoryProvider.overrideWithValue(accountsRepo),
    mediaRepositoryProvider.overrideWithValue(mediaRepo ?? FakeMediaRepository()),
    workspacesProvider.overrideWith((ref) async => <WorkspaceDto>[]),
  ],
  child: MaterialApp(
    locale: const Locale('en'),
    supportedLocales: AppLocalizations.supportedLocales,
    localizationsDelegates: AppLocalizations.localizationsDelegates,
    theme: buildTheme(Brightness.light),
    home: Directionality(
      textDirection: direction,
      child: Scaffold(body: SingleChildScrollView(child: child)),
    ),
  ),
);

ComposerState _state({Map<String, Object?>? patch, Map<String, Object?>? options, List<MediaRef> media = const []}) {
  var state = reduceComposer(emptyComposerState(), SetBase({'text': 'hello', if (media.isNotEmpty) 'media': media}));
  state = reduceComposer(state, const SetTargets(['a1']));
  if (patch != null || options != null) {
    state = reduceComposer(
      state,
      SetOverride('a1', TargetOverride(patch: patch ?? const {}, options: options ?? const {})),
    );
  }
  return state;
}

void main() {
  testWidgets('per-account formats drive the counter', (tester) async {
    final account = _account(
      formats: [
        FormatSpec.fromJson({
          'id': 'text',
          'media': {
            'aspect_ratios': <Object?>[],
            'kinds': <Object?>[],
            'max_count': 0,
            'min_count': 0,
            'mime_types': <Object?>[],
            'safe_zones': <Object?>[],
          },
          'text': {'max': 100, 'measure': 'graphemes', 'required': true},
        }),
      ],
    );
    await tester.pumpWidget(
      _wrap(
        _Host(key: GlobalKey<_HostState>(), account: account, platform: _platform(), initial: _state()),
        accountsRepo: FakeAccountsRepository(const []),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Format: text'), findsOneWidget);

    await tester.tap(find.text('Customize for this account'));
    await tester.pumpAndSettle();
    expect(find.text('5 / 100'), findsOneWidget);
    expect(find.text('5 / 280'), findsNothing);
  });

  testWidgets('changing a schema option keeps non-schema keys and shows consent text', (tester) async {
    final accountsRepo = FakeAccountsRepository(const [])
      ..publishOptionsSchema = OptionsSchema.fromJson({
        'type': 'object',
        'properties': {
          'consent': {
            'type': 'boolean',
            'x-postit-label': {'key': 'p.consent', 'en': 'Consent'},
            'x-postit-consent-text': {'key': 'p.consent_text', 'en': 'Allow posting'},
          },
        },
      });
    final key = GlobalKey<_HostState>();
    await tester.pumpWidget(
      _wrap(
        _Host(
          key: key,
          account: _account(),
          platform: _platform(),
          initial: _state(
            patch: {'text': 'own'},
            options: {
              'lists': ['l1'],
              'tags': ['t1'],
              'consent': false,
            },
          ),
        ),
        accountsRepo: accountsRepo,
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Allow posting'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('schema-input-consent')));
    await tester.pumpAndSettle();
    final options = key.currentState!.state.overrides['a1']!.options;
    expect(options['consent'], isTrue);
    expect(options['lists'], ['l1']);
    expect(options['tags'], ['t1']);
  });

  testWidgets('a direct account shows the placeholder or the content builder', (tester) async {
    final platform = _platform(kind: 'direct');
    await tester.pumpWidget(
      _wrap(
        _Host(account: _account(), platform: platform, initial: _state()),
        accountsRepo: FakeAccountsRepository(const []),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text("This account's content can't be edited in the app yet."), findsOneWidget);
    expect(find.text('Customize for this account'), findsNothing);

    await tester.pumpWidget(
      _wrap(
        _Host(
          account: _account(),
          platform: platform,
          initial: _state(),
          directContentBuilder: (_) => const Text('Custom email editor'),
        ),
        accountsRepo: FakeAccountsRepository(const []),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Custom email editor'), findsOneWidget);
  });

  testWidgets('media subset checkboxes keep the post order and drop the key when all are checked', (tester) async {
    final mediaRepo = FakeMediaRepository(
      items: [
        fakeMedia('m1', filename: 'one.jpg'),
        fakeMedia('m2', filename: 'two.jpg'),
        fakeMedia('m3', filename: 'three.jpg'),
      ],
    );
    final key = GlobalKey<_HostState>();
    await tester.pumpWidget(
      _wrap(
        _Host(
          key: key,
          account: _account(),
          platform: _platform(),
          initial: _state(
            patch: {'text': 'own'},
            media: const [
              (mediaId: 'm1', altText: null),
              (mediaId: 'm2', altText: null),
              (mediaId: 'm3', altText: null),
            ],
          ),
        ),
        accountsRepo: FakeAccountsRepository(const []),
        mediaRepo: mediaRepo,
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey('target-media-a1-m2')));
    await tester.pumpAndSettle();
    expect(key.currentState!.state.overrides['a1']!.patch['media'], ['m1', 'm3']);

    await tester.tap(find.byKey(const ValueKey('target-media-a1-m1')));
    await tester.pumpAndSettle();
    expect(key.currentState!.state.overrides['a1']!.patch['media'], ['m3']);

    await tester.tap(find.byKey(const ValueKey('target-media-a1-m1')));
    await tester.pumpAndSettle();
    expect(key.currentState!.state.overrides['a1']!.patch['media'], ['m1', 'm3']);

    await tester.tap(find.byKey(const ValueKey('target-media-a1-m2')));
    await tester.pumpAndSettle();
    expect(key.currentState!.state.overrides['a1']!.patch.containsKey('media'), isFalse);
  });

  testWidgets('linking customizing copies the shared text, tags, and link; removing the link sends null', (
    tester,
  ) async {
    var initial = reduceComposer(
      emptyComposerState(),
      const SetBase({
        'text': 'hello',
        'tags': ['old'],
        'link': 'https://x.example/',
      }),
    );
    initial = reduceComposer(initial, const SetTargets(['a1']));
    final key = GlobalKey<_HostState>();
    await tester.pumpWidget(
      _wrap(
        _Host(key: key, account: _account(), platform: _platform(), initial: initial),
        accountsRepo: FakeAccountsRepository(const []),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Customize for this account'));
    await tester.pumpAndSettle();
    final patch = key.currentState!.state.overrides['a1']!.patch;
    expect(patch['text'], 'hello');
    expect(patch['tags'], ['old']);
    expect(patch['link'], 'https://x.example/');

    await tester.tap(find.byKey(const ValueKey('target-remove-link-a1')));
    await tester.pumpAndSettle();
    expect(key.currentState!.state.overrides['a1']!.patch.containsKey('link'), isTrue);
    expect(key.currentState!.state.overrides['a1']!.patch['link'], isNull);
  });

  testWidgets('renders in LTR and RTL', (tester) async {
    for (final direction in [TextDirection.ltr, TextDirection.rtl]) {
      await tester.pumpWidget(
        _wrap(
          _Host(account: _account(), platform: _platform(), initial: _state()),
          accountsRepo: FakeAccountsRepository(const []),
          direction: direction,
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Shop'), findsOneWidget);
      expect(find.text('Customize for this account'), findsOneWidget);
    }
  });

  testWidgets('customizing a post with no link leaves the link field usable', (tester) async {
    final key = GlobalKey<_HostState>();
    await tester.pumpWidget(
      _wrap(
        _Host(key: key, account: _account(), platform: _platform(), initial: _state()),
        accountsRepo: FakeAccountsRepository(const []),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Customize for this account'));
    await tester.pumpAndSettle();
    expect(tester.widget<CheckboxListTile>(find.byKey(const ValueKey('target-remove-link-a1'))).value, isFalse);
    final linkField = tester.widget<TextField>(find.byKey(const ValueKey('target-link-a1')));
    expect(linkField.enabled, isTrue);
    expect(key.currentState!.state.overrides['a1']!.patch.containsKey('link'), isFalse);

    await tester.enterText(find.byKey(const ValueKey('target-link-a1')), 'https://x.example/');
    await tester.pump();
    expect(key.currentState!.state.overrides['a1']!.patch['link'], 'https://x.example/');
  });

  testWidgets('removing override media switches the counter to the text-only format', (tester) async {
    final platform = _platform(
      formats: [
        {
          'id': 'text',
          'media': {
            'aspect_ratios': <Object?>[],
            'kinds': <Object?>[],
            'max_count': 0,
            'min_count': 0,
            'mime_types': <Object?>[],
            'safe_zones': <Object?>[],
          },
          'text': {'max': 280, 'measure': 'graphemes', 'required': true},
        },
        {
          'id': 'image',
          'media': {
            'aspect_ratios': <Object?>[],
            'kinds': ['image'],
            'max_count': 1,
            'min_count': 1,
            'mime_types': <Object?>[],
            'safe_zones': <Object?>[],
          },
          'text': {'max': 100, 'measure': 'graphemes', 'required': true},
        },
      ],
    );
    final state = _state(media: const [(mediaId: 'm1', altText: null)]);
    await tester.pumpWidget(
      _wrap(
        _Host(account: _account(), platform: platform, initial: state),
        accountsRepo: FakeAccountsRepository(const []),
        mediaRepo: FakeMediaRepository(items: [fakeMedia('m1')]),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Customize for this account'));
    await tester.pumpAndSettle();
    expect(find.text('5 / 100'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('target-media-a1-m1')));
    await tester.pumpAndSettle();
    expect(find.text('5 / 280'), findsOneWidget);
    expect(find.text('5 / 100'), findsNothing);
  });
}
