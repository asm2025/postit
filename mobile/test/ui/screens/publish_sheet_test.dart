import 'dart:async';
import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:postit/api/exports.dart' show AgentDescriptor, OptionsSchema, StatusDto, WorkspaceDto;
import 'package:postit/l10n/gen/app_localizations.dart';
import 'package:postit/state/accounts.dart';
import 'package:postit/state/platforms.dart';
import 'package:postit/state/providers.dart';
import 'package:postit/state/user_preferences.dart';
import 'package:postit/state/workspace.dart';
import 'package:postit/ui/screens/composer_screen.dart';
import 'package:postit/ui/screens/shell_screen.dart';
import 'package:postit/ui/theme/app_theme.dart';

import '../../helpers/fake_accounts.dart';
import '../../helpers/fake_users.dart';
import '../../helpers/fake_workspaces.dart';
import '../../helpers/harness.dart';
import '../../helpers/scripted_adapter.dart';

Map<String, Object?> _postJson({
  List<String> targets = const ['a1'],
  int version = 1,
  List<Map<String, Object?>> overrides = const [],
  List<Map<String, Object?>> lastPublished = const [],
}) => {
  'id': 'p1',
  'kind': 'post',
  'text': 'Hello',
  'tags': <String>[],
  'media': <Object?>[],
  'targets': targets,
  'overrides': overrides,
  'disclose_ai_generated': false,
  'has_live_history': false,
  'status': 'draft',
  'version': version,
  'created_at': '2026-12-29T09:00:00Z',
  'updated_at': '2026-12-29T09:00:00Z',
  'last_published': lastPublished,
};

Map<String, Object?> _jobJson({
  String id = 'j1',
  String status = 'scheduled',
  bool dryRun = false,
  String scheduledAt = '2026-12-30T10:00:00Z',
  String createdAt = '2026-12-29T09:00:00Z',
}) => {
  'id': id,
  'post_id': 'p1',
  'post_version': 1,
  'status': status,
  'scheduled_at': scheduledAt,
  'created_at': createdAt,
  'dry_run': dryRun,
  'native_schedule': false,
  'account_ids': ['a1'],
  'text_head': 'Hello',
  'version': 1,
  'deliveries': <Object?>[],
};

ResponseBody _json(int status, Object? body) => ScriptedAdapter.json(status, body);

ResponseBody _postResponse(_PublishServer server) => ResponseBody.fromString(
  jsonEncode({...server.post, 'version': server.version}),
  200,
  headers: {
    Headers.contentTypeHeader: ['application/json'],
    'etag': [server.etag],
  },
);

Map<String, Object?> _validation({
  bool valid = true,
  List<Object?> violations = const [],
  List<Object?> targets = const [],
}) => {'valid': valid, 'violations': violations, 'targets': targets};

Map<String, Object?> _noticeTarget({String? mediaId = 'm1'}) => {
  'account_id': 'a1',
  'format': 'text',
  'violations': <Object?>[],
  'notices': [
    {
      'code': 'image_will_shrink',
      'path': 'media[0]',
      'params': {'media_id': ?mediaId, 'bytes': 2000000, 'max_bytes': 1000000},
    },
  ],
};

class _PublishServer {
  _PublishServer({Map<String, Object?>? post}) : post = post ?? _postJson();
  final Map<String, Object?> post;
  int version = 1;
  bool conflictNextPublish = false;
  final requests = <RequestOptions>[];
  Future<ResponseBody> Function(RequestOptions options)? onValidate;
  Future<ResponseBody> Function(RequestOptions options)? onPublish;

  String get etag => '"v$version-p1h"';

  late final ScriptedAdapter adapter = ScriptedAdapter(handle);

  Future<ResponseBody> handle(RequestOptions o) async {
    requests.add(o);
    final path = o.uri.path;
    if (o.method == 'GET' && path == '/api/v1/posts/p1') return _postResponse(this);
    if (o.method == 'POST' && path == '/api/v1/posts/p1/validate') {
      return onValidate?.call(o) ?? _json(200, _validation());
    }
    if (o.method == 'POST' && path == '/api/v1/posts/p1/publish') {
      if (conflictNextPublish) {
        conflictNextPublish = false;
        version++;
        post['version'] = version;
        post['text'] = 'Theirs';
        return _json(412, {'code': 'version_conflict', 'status': 412});
      }
      return onPublish?.call(o) ?? _json(201, _jobJson());
    }
    if (o.method == 'GET' && path == '/api/v1/campaigns') {
      return _json(200, {'data': <Object?>[], 'page': 1, 'page_size': 100, 'total': 0});
    }
    return _json(404, {'code': 'not_found', 'status': 404});
  }

  Dio dio() => Dio(BaseOptions(baseUrl: 'https://api.test'))..httpClientAdapter = adapter;
}

AgentDescriptor _platform({
  String id = 'p1',
  String name = 'Social One',
  List<String> capabilities = const [],
  Map<String, Object?>? nativeSchedule,
}) => AgentDescriptor.fromJson({
  'platform': id,
  'display_name': name,
  'brand_color': '#336699',
  'kind': 'broadcast',
  'connect': {'method': 'credentials', 'schema': <String, Object?>{}},
  'formats': [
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
  'capabilities': capabilities,
  'config_schema_version': 1,
  'quota_buckets': <Object?>[],
  'options_schema': {'type': 'object', 'properties': <String, Object?>{}},
  'guide': {'steps': <Object?>[], 'url': null},
  'native_schedule': ?nativeSchedule,
});

Future<({ProviderContainer container, _PublishServer server})> _pumpPublish(
  WidgetTester tester,
  _PublishServer server, {
  List<WorkspaceDto> workspaces = const [],
  String? activeOwner,
  FakeAccountsRepository? accountsRepo,
  List<AgentDescriptor>? platforms,
  DateTime? clock,
}) async {
  final manager = await signedInManager();
  final accounts = accountsRepo ?? FakeAccountsRepository([fakeAccount('a1', name: 'Shop')]);
  await pumpApp(
    tester,
    size: const Size(400, 1800),
    workspaces: [ownWorkspace(), ...workspaces],
    clock: clock == null ? null : () => clock,
    overrides: [
      sessionManagerProvider.overrideWith((ref) async => manager),
      meProvider.overrideWith((ref) async => fakeMe(StatusDto.active)),
      apiDioProvider.overrideWithValue(server.dio()),
      accountsRepositoryProvider.overrideWithValue(accounts),
      platformsRepositoryProvider.overrideWithValue(FakePlatformsRepository(platforms ?? [_platform()])),
    ],
  );
  final container = ProviderScope.containerOf(tester.element(find.byType(ShellScreen)));
  if (activeOwner != null) {
    container.read(activeWorkspaceOwnerIdProvider.notifier).switchTo(activeOwner);
    await tester.pumpAndSettle();
  }
  GoRouter.of(tester.element(find.byType(ShellScreen))).go('/compose/p1');
  await tester.pumpAndSettle();
  return (container: container, server: server);
}

Future<void> _openSheet(WidgetTester tester) async {
  await tester.ensureVisible(find.byKey(const ValueKey('composer-publish')));
  await tester.pumpAndSettle();
  await tester.tap(find.byKey(const ValueKey('composer-publish')));
  await tester.pumpAndSettle();
}

String _path(WidgetTester tester) => GoRouter.of(tester.element(find.byType(ShellScreen))).state.uri.toString();

bool _submitEnabled(WidgetTester tester) =>
    tester.widget<FilledButton>(find.byKey(const ValueKey('publish-submit'))).onPressed != null;

bool _confirmValue(WidgetTester tester) =>
    tester.widget<CheckboxListTile>(find.byKey(const ValueKey('publish-confirm'))).value ?? false;

Future<void> _pickSchedule(WidgetTester tester, String hour, String minute) async {
  await tester.tap(find.byKey(const ValueKey('schedule-date')));
  await tester.pumpAndSettle();
  await tester.tap(find.descendant(of: find.byType(Dialog), matching: find.text('OK')));
  await tester.pumpAndSettle();
  await tester.tap(find.byKey(const ValueKey('schedule-time')));
  await tester.pumpAndSettle();
  final fields = find.descendant(of: find.byType(Dialog), matching: find.byType(TextField));
  await tester.enterText(fields.at(0), hour);
  await tester.enterText(fields.at(1), minute);
  await tester.tap(find.descendant(of: find.byType(Dialog), matching: find.text('OK')));
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('live publish needs the tick and resets it when targets or dry run change', (tester) async {
    final server = _PublishServer(post: _postJson(targets: ['a1', 'a2']));
    await _pumpPublish(
      tester,
      server,
      accountsRepo: FakeAccountsRepository([fakeAccount('a1', name: 'Shop'), fakeAccount('a2', name: 'Blog')]),
    );
    await _openSheet(tester);

    expect(find.text('Publish this post'), findsOneWidget);
    expect(_submitEnabled(tester), isFalse);
    await tester.tap(find.byKey(const ValueKey('publish-confirm')));
    await tester.pump();
    expect(_submitEnabled(tester), isTrue);

    await tester.tap(find.byKey(const ValueKey('publish-target-a2')));
    await tester.pump();
    expect(_confirmValue(tester), isFalse);
    expect(_submitEnabled(tester), isFalse);

    await tester.tap(find.byKey(const ValueKey('publish-target-a2')));
    await tester.pump();
    expect(_confirmValue(tester), isFalse, reason: 'changing targets back asks again');
    expect(_submitEnabled(tester), isFalse);

    await tester.tap(find.byKey(const ValueKey('publish-confirm')));
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('publish-dry-run')));
    await tester.pump();
    expect(find.byKey(const ValueKey('publish-confirm')), findsNothing);
    expect(find.text('Run a test'), findsOneWidget);
    expect(_submitEnabled(tester), isTrue);

    await tester.tap(find.byKey(const ValueKey('publish-dry-run')));
    await tester.pump();
    expect(_confirmValue(tester), isFalse);
    expect(_submitEnabled(tester), isFalse);
  });

  testWidgets('a change disables submit until its check answers, and an older answer never enables it', (tester) async {
    final server = _PublishServer(post: _postJson(targets: ['a1', 'a2', 'a3']));
    var calls = 0;
    final second = Completer<ResponseBody>();
    final third = Completer<ResponseBody>();
    server.onValidate = (o) {
      calls++;
      if (calls == 1) return Future.value(_json(200, _validation()));
      if (calls == 2) return second.future;
      if (calls == 3) return third.future;
      return Future.value(_json(200, _validation()));
    };
    await _pumpPublish(
      tester,
      server,
      accountsRepo: FakeAccountsRepository([
        fakeAccount('a1', name: 'Shop'),
        fakeAccount('a2', name: 'Blog'),
        fakeAccount('a3', name: 'News'),
      ]),
    );
    await _openSheet(tester);
    await tester.tap(find.byKey(const ValueKey('publish-confirm')));
    await tester.pump();
    expect(_submitEnabled(tester), isTrue);

    await tester.tap(find.byKey(const ValueKey('publish-target-a3')));
    await tester.pump();
    expect(_submitEnabled(tester), isFalse);
    await tester.pump(const Duration(milliseconds: 800));
    await tester.pump();
    expect(calls, 2);
    expect(_submitEnabled(tester), isFalse);

    await tester.tap(find.byKey(const ValueKey('publish-target-a2')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 800));
    await tester.pump();
    expect(calls, 3);
    expect(_submitEnabled(tester), isFalse);

    second.complete(_json(200, _validation()));
    await tester.pump();
    await tester.pump();
    expect(_submitEnabled(tester), isFalse, reason: 'the older answer is dropped');

    third.complete(_json(200, _validation()));
    await tester.pump();
    await tester.pump();
    await tester.pumpAndSettle();
    // The current request is answered now; the tick was reset when the targets changed.
    expect(_confirmValue(tester), isFalse);
    await tester.tap(find.byKey(const ValueKey('publish-confirm')));
    await tester.pump();
    expect(_submitEnabled(tester), isTrue);
  });

  testWidgets('an edit delegate is locked to dry runs', (tester) async {
    final server = _PublishServer();
    await _pumpPublish(
      tester,
      server,
      workspaces: [delegatedWorkspace('ownerX', name: 'Owner', level: 'edit')],
      activeOwner: 'ownerX',
    );
    await _openSheet(tester);

    final dry = tester.widget<SwitchListTile>(find.byKey(const ValueKey('publish-dry-run')));
    expect(dry.value, isTrue);
    expect(dry.onChanged, isNull);
    expect(find.text('You can test posts; publishing needs the publish level.'), findsOneWidget);
    expect(find.text('Run a test'), findsOneWidget);
    expect(find.byKey(const ValueKey('publish-confirm')), findsNothing);
    expect(_submitEnabled(tester), isTrue);
  });

  testWidgets('summary names an already-published version and shows agreed consent text', (tester) async {
    final accountsRepo = FakeAccountsRepository([fakeAccount('a1', name: 'Shop')])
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
    final server = _PublishServer(
      post: _postJson(
        version: 1,
        overrides: [
          {
            'account_id': 'a1',
            'patch': {},
            'options': {'consent': true},
            'updated_at': '2026-12-29T09:00:00Z',
          },
        ],
        lastPublished: [
          {'account_id': 'a1', 'post_version': 1, 'published_at': '2026-12-20T10:00:00Z'},
        ],
      ),
    );
    await _pumpPublish(tester, server, accountsRepo: accountsRepo);
    await _openSheet(tester);

    expect(find.text('Agreed for Shop: Allow posting'), findsOneWidget);
    expect(find.text('This version already went to Shop on Dec 20, 2026.'), findsOneWidget);
  });

  testWidgets('image notices populate smaller_copies and a 201 shows the status banner linking the job', (
    tester,
  ) async {
    final server = _PublishServer();
    server.onValidate = (o) async => _json(200, _validation(valid: true, targets: [_noticeTarget()]));
    Map<String, Object?>? publishBody;
    server.onPublish = (o) async {
      publishBody = Map<String, Object?>.from(o.data as Map);
      return _json(201, _jobJson());
    };
    await _pumpPublish(tester, server, clock: DateTime.utc(2026, 12, 29, 9));
    await _openSheet(tester);

    expect(
      find.text(
        'Photo 1 is 2 MB. Social One accepts up to 1 MB, so a smaller copy will be sent. '
        'The photo in your library is not changed.',
      ),
      findsOneWidget,
    );
    await tester.tap(find.byKey(const ValueKey('publish-confirm')));
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('publish-submit')));
    await tester.pumpAndSettle();

    expect(publishBody!['targets'], ['a1']);
    expect(publishBody!['confirm'], isTrue);
    expect(publishBody!['smaller_copies'], [
      {'account_id': 'a1', 'media_id': 'm1'},
    ]);
    expect(find.text('Publish this post'), findsNothing);
    expect(find.byKey(const ValueKey('composer-status-notice')), findsOneWidget);
    expect(find.textContaining('Scheduled for'), findsOneWidget);
    expect(find.byKey(const ValueKey('composer-status-job-link')), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('composer-status-job-link')));
    await tester.pumpAndSettle();
    expect(_path(tester), '/home/publish-jobs/j1');
  });

  testWidgets('409 smaller_copies_not_confirmed adopts the check notices and clears the tick', (tester) async {
    final server = _PublishServer();
    var publishes = 0;
    server.onPublish = (o) async {
      publishes++;
      if (publishes == 1) {
        return _json(409, {
          'code': 'smaller_copies_not_confirmed',
          'status': 409,
          'check': _validation(valid: true, targets: [_noticeTarget()]),
        });
      }
      return _json(201, _jobJson(status: 'published', scheduledAt: '2026-12-29T09:00:00Z'));
    };
    await _pumpPublish(tester, server, clock: DateTime.utc(2026, 12, 29, 9));
    await _openSheet(tester);
    await tester.tap(find.byKey(const ValueKey('publish-confirm')));
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('publish-submit')));
    await tester.pumpAndSettle();

    expect(find.textContaining('Photo 1 is 2 MB.'), findsOneWidget);
    expect(_confirmValue(tester), isFalse);
    expect(_submitEnabled(tester), isFalse);

    await tester.tap(find.byKey(const ValueKey('publish-confirm')));
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('publish-submit')));
    await tester.pumpAndSettle();
    final sent = server.requests.where((r) => r.uri.path == '/api/v1/posts/p1/publish').last;
    expect((sent.data as Map)['smaller_copies'], [
      {'account_id': 'a1', 'media_id': 'm1'},
    ]);
  });

  testWidgets('schedule_time_ambiguous offers both offsets and resends the exact instant', (tester) async {
    final server = _PublishServer();
    var calls = 0;
    server.onValidate = (o) async {
      calls++;
      if (calls == 2) {
        return _json(
          200,
          _validation(
            valid: false,
            violations: [
              {
                'code': 'schedule_time_ambiguous',
                'params': {
                  'local': '2026-12-29T02:30:00',
                  'zone': 'UTC',
                  'earliest_offset': '+02:00',
                  'latest_offset': '+03:00',
                },
              },
            ],
          ),
        );
      }
      return _json(200, _validation());
    };
    await _pumpPublish(tester, server, clock: DateTime.utc(2026, 12, 29, 9));
    await _openSheet(tester);
    await tester.tap(find.text('Later'));
    await tester.pumpAndSettle();
    await _pickSchedule(tester, '02', '30');
    await tester.pump(const Duration(milliseconds: 800));
    await tester.pumpAndSettle();

    expect(calls, 2);
    expect(find.text('Which one did you mean?'), findsOneWidget);
    expect(find.byKey(const ValueKey('publish-ambiguous-0-+02:00')), findsOneWidget);
    expect(find.byKey(const ValueKey('publish-ambiguous-0-+03:00')), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('publish-ambiguous-0-+02:00')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 800));
    await tester.pumpAndSettle();
    expect(calls, 3);
    final lastValidate = server.requests.where((r) => r.uri.path == '/api/v1/posts/p1/validate').last;
    final body = lastValidate.data as Map;
    expect(body['at'], '2026-12-29T00:30:00.000Z');
  });

  testWidgets('native scheduling shows held vs sent per lead window', (tester) async {
    final server = _PublishServer(post: _postJson(targets: ['a1', 'a2']));
    await _pumpPublish(
      tester,
      server,
      clock: DateTime.utc(2026, 12, 29, 9),
      accountsRepo: FakeAccountsRepository([
        fakeAccount('a1', name: 'Shop', platform: 'p1'),
        fakeAccount('a2', name: 'Blog', platform: 'p2'),
      ]),
      platforms: [
        _platform(
          id: 'p1',
          name: 'One',
          capabilities: const ['native_scheduler'],
          nativeSchedule: {'min_lead_secs': 60, 'max_lead_secs': 7200},
        ),
        _platform(
          id: 'p2',
          name: 'Two',
          capabilities: const ['native_scheduler'],
          nativeSchedule: {'min_lead_secs': 1, 'max_lead_secs': 60},
        ),
      ],
    );
    await _openSheet(tester);
    await tester.tap(find.text('Later'));
    await tester.pumpAndSettle();
    await _pickSchedule(tester, '10', '00');
    await tester.tap(find.byKey(const ValueKey('publish-native')));
    await tester.pumpAndSettle();
    expect(find.text('Held by One'), findsOneWidget);
    expect(find.text('Sent by postit at that time'), findsOneWidget);
  });

  testWidgets('412 version_conflict reloads the post, clears the tick, and shows the message', (tester) async {
    final server = _PublishServer()..conflictNextPublish = true;
    await _pumpPublish(tester, server);
    await _openSheet(tester);
    await tester.tap(find.byKey(const ValueKey('publish-confirm')));
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('publish-submit')));
    await tester.pumpAndSettle();

    expect(find.text('This post changed elsewhere. Check it again before publishing.'), findsOneWidget);
    expect(_confirmValue(tester), isFalse);
    expect(_submitEnabled(tester), isFalse);
    final gets = server.requests.where((r) => r.method == 'GET' && r.uri.path == '/api/v1/posts/p1').length;
    expect(gets, greaterThanOrEqualTo(2));
  });

  testWidgets('409 post_locked shows a link to the queue', (tester) async {
    final server = _PublishServer();
    server.onPublish = (o) async => _json(409, {'code': 'post_locked', 'status': 409});
    await _pumpPublish(tester, server);
    await _openSheet(tester);
    await tester.tap(find.byKey(const ValueKey('publish-confirm')));
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('publish-submit')));
    await tester.pumpAndSettle();

    expect(find.text('This post is still publishing. Finish or cancel that run first.'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('publish-locked-link')));
    await tester.pumpAndSettle();
    expect(_path(tester), '/home/queue?post=p1');
  });

  testWidgets('the sheet renders in RTL', (tester) async {
    final server = _PublishServer();
    tester.view.physicalSize = const Size(800, 1600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          apiDioProvider.overrideWithValue(server.dio()),
          accountsRepositoryProvider.overrideWithValue(FakeAccountsRepository([fakeAccount('a1', name: 'Shop')])),
          platformsRepositoryProvider.overrideWithValue(FakePlatformsRepository([_platform()])),
          workspacesProvider.overrideWith((ref) async => [ownWorkspace()]),
          clockProvider.overrideWithValue(() => DateTime.utc(2026, 12, 29, 9)),
          zoneProvider.overrideWithValue('UTC'),
        ],
        child: MaterialApp(
          locale: const Locale('en'),
          supportedLocales: AppLocalizations.supportedLocales,
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          theme: buildTheme(Brightness.light),
          home: const Directionality(
            textDirection: TextDirection.rtl,
            child: ComposerScreen(postId: 'p1'),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.byKey(const ValueKey('composer-publish')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('composer-publish')));
    await tester.pumpAndSettle();
    expect(find.text('Publish this post'), findsOneWidget);
  });
}
