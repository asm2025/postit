import 'dart:async';
import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter/services.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:postit/api/exports.dart'
    show AccountDto, AgentDescriptor, AiPresetDto, FormatSpec, StatusDto, WorkspaceDto;
import 'package:postit/data/http/api_error.dart';
import 'package:postit/l10n/gen/app_localizations.dart';
import 'package:postit/state/accounts.dart';
import 'package:postit/state/ai.dart';
import 'package:postit/state/composer.dart';
import 'package:postit/state/composer_state.dart';
import 'package:postit/state/open_composer.dart';
import 'package:postit/state/media.dart';
import 'package:postit/state/platforms.dart';
import 'package:postit/state/providers.dart';
import 'package:postit/state/workspace.dart';
import 'package:postit/ui/ai/ai_failures.dart';
import 'package:postit/ui/screens/composer_screen.dart';
import 'package:postit/ui/screens/shell_screen.dart';
import 'package:postit/ui/theme/app_theme.dart';
import 'package:postit/ui/widgets/email_target_section.dart';
import 'package:postit/ui/widgets/text_counter.dart';
import 'package:postit/ui/widgets/unsaved_conflict_card.dart';

import '../../helpers/ai_harness.dart';
import '../../helpers/fake_accounts.dart';
import '../../helpers/fake_media.dart';
import '../../helpers/fake_users.dart';
import '../../helpers/fake_workspaces.dart';
import '../../helpers/harness.dart';
import '../../helpers/scripted_adapter.dart';

Map<String, Object?> _mediaJson(String id) => {
  'id': id,
  'kind': 'image',
  'status': 'ready',
  'bytes': 1000,
  'animated': false,
  'has_thumbnail': false,
  'created_at': '2026-12-01T10:00:00Z',
};

Map<String, Object?> _overrideJson(String account, Map<String, Object?> patch, Map<String, Object?> options) => {
  'account_id': account,
  'patch': patch,
  'options': options,
  'updated_at': '2026-12-01T10:00:00Z',
};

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

class _PostsServer {
  final posts = <String, Map<String, Object?>>{};
  final versions = <String, int>{};
  final requests = <RequestOptions>[];
  bool locked = false;
  bool conflictNextPatch = false;

  /// Holds every PATCH until it completes.
  Completer<void>? patchGate;
  final failPuts = <String, int>{};

  String _etag(String id) => '"v${versions[id]}-${id}h"';

  ResponseBody _json(int status, Object? body, {String? id}) => ResponseBody.fromString(
    jsonEncode(body),
    status,
    headers: {
      Headers.contentTypeHeader: ['application/json'],
      if (id != null) 'etag': [_etag(id)],
    },
  );

  void addPost(
    String id, {
    String text = 'Saved',
    List<String> tags = const [],
    String? link,
    String? campaignId,
    bool disclose = false,
    bool hasLiveHistory = false,
    String status = 'draft',
    List<Map<String, Object?>> media = const [],
    List<String> targets = const ['a1'],
    List<Map<String, Object?>> overrides = const [],
  }) {
    versions[id] = 1;
    posts[id] = {
      'id': id,
      'kind': 'post',
      'text': text,
      'tags': tags,
      'link': ?link,
      'campaign_id': ?campaignId,
      'disclose_ai_generated': disclose,
      'has_live_history': hasLiveHistory,
      'status': status,
      'version': 1,
      'created_at': '2026-12-01T10:00:00Z',
      'updated_at': '2026-12-01T11:00:00Z',
      'last_published': <Object?>[],
      'media': media,
      'targets': targets,
      'overrides': overrides,
    };
  }

  void bump(String id) {
    versions[id] = (versions[id] ?? 1) + 1;
    posts[id]!['version'] = versions[id];
  }

  late final ScriptedAdapter adapter = ScriptedAdapter(handle);

  Future<ResponseBody> handle(RequestOptions o) async {
    requests.add(o);
    final path = o.uri.path;
    final method = o.method;
    if (method == 'PATCH') await patchGate?.future;
    if (method == 'GET' && path == '/api/v1/posts') {
      return _json(200, {'data': posts.values.toList(), 'page': 1, 'page_size': 20, 'total': posts.length});
    }
    if (method == 'GET' && path.startsWith('/api/v1/posts/')) {
      final id = path.split('/').last;
      final post = posts[id];
      if (post == null) return _json(404, {'code': 'not_found', 'status': 404});
      return _json(200, {...post, 'version': versions[id]}, id: id);
    }
    if (method == 'POST' && path == '/api/v1/posts') {
      final body = Map<String, Object?>.from(o.data as Map);
      const id = 'p9';
      versions[id] = 1;
      final media = [...(body['media'] as List? ?? const [])];
      posts[id] = {
        'id': id,
        'kind': 'post',
        'text': body['text'] ?? '',
        'tags': body['tags'] ?? <String>[],
        'link': body['link'],
        'campaign_id': body['campaign_id'],
        'disclose_ai_generated': body['disclose_ai_generated'] ?? false,
        'has_live_history': false,
        'status': 'draft',
        'version': 1,
        'created_at': '2026-12-01T10:00:00Z',
        'updated_at': '2026-12-01T11:00:00Z',
        'last_published': <Object?>[],
        'media': media,
        'targets': body['targets'] ?? <String>[],
        'overrides': <Object?>[],
      };
      return _json(201, posts[id], id: id);
    }
    if (path.startsWith('/api/v1/posts/') && path.contains('/overrides/')) {
      final parts = path.split('/');
      final id = parts[4];
      final account = parts[6];
      final post = posts[id];
      if (post == null) return _json(404, {'code': 'not_found', 'status': 404});
      if (method == 'PUT') {
        if (locked) return _json(409, {'code': 'post_locked', 'status': 409});
        if (o.headers['If-Match'] != _etag(id)) return _json(412, {'code': 'version_conflict', 'status': 412});
        if ((failPuts[account] ?? 0) > 0) {
          failPuts[account] = failPuts[account]! - 1;
          throw DioException(requestOptions: o, type: DioExceptionType.connectionError);
        }
        final body = Map<String, Object?>.from(o.data as Map);
        final overrides = [
          for (final entry in (post['overrides'] as List).cast<Map<String, Object?>>())
            if (entry['account_id'] != account) Map<String, Object?>.from(entry),
          _overrideJson(
            account,
            Map<String, Object?>.from(body['patch'] as Map),
            Map<String, Object?>.from(body['options'] as Map),
          ),
        ];
        post['overrides'] = overrides;
        bump(id);
        return _json(200, posts[id], id: id);
      }
      if (method == 'DELETE') {
        if (locked) return _json(409, {'code': 'post_locked', 'status': 409});
        if (o.headers['If-Match'] != _etag(id)) return _json(412, {'code': 'version_conflict', 'status': 412});
        final before = (post['overrides'] as List).length;
        post['overrides'] = [
          for (final entry in (post['overrides'] as List).cast<Map<String, Object?>>())
            if (entry['account_id'] != account) Map<String, Object?>.from(entry),
        ];
        if ((post['overrides'] as List).length == before) {
          return _json(404, {'code': 'not_found', 'status': 404});
        }
        bump(id);
        return _json(200, posts[id], id: id);
      }
    }
    if (path.startsWith('/api/v1/posts/') && method == 'PATCH') {
      final id = path.split('/').last;
      final post = posts[id];
      if (post == null) return _json(404, {'code': 'not_found', 'status': 404});
      if (locked) return _json(409, {'code': 'post_locked', 'status': 409});
      if (conflictNextPatch) {
        conflictNextPatch = false;
        post['text'] = 'Theirs';
        bump(id);
        return _json(412, {'code': 'version_conflict', 'status': 412});
      }
      if (o.headers['If-Match'] != _etag(id)) return _json(412, {'code': 'version_conflict', 'status': 412});
      final body = Map<String, Object?>.from(o.data as Map);
      for (final key in ['text', 'link', 'tags', 'media', 'disclose_ai_generated', 'campaign_id', 'targets']) {
        if (body.containsKey(key)) post[key] = body[key];
      }
      bump(id);
      return _json(200, posts[id], id: id);
    }
    if (path.startsWith('/api/v1/posts/') && method == 'DELETE') {
      final id = path.split('/').last;
      if (o.headers['If-Match'] != _etag(id)) return _json(412, {'code': 'version_conflict', 'status': 412});
      posts.remove(id);
      return ResponseBody.fromString('', 204);
    }
    if (method == 'GET' && path.startsWith('/api/v1/media/')) {
      final id = path.split('/')[4];
      if (path.endsWith('/thumbnail')) return _json(404, {'code': 'not_found', 'status': 404});
      return _json(200, _mediaJson(id));
    }
    if (method == 'GET' && path == '/api/v1/accounts') {
      return _json(200, {'data': <Object?>[], 'page': 1, 'page_size': 20, 'total': 0});
    }
    if (method == 'GET' && path == '/api/v1/campaigns') {
      return _json(200, {'data': <Object?>[], 'page': 1, 'page_size': 100, 'total': 0});
    }
    if (method == 'GET' && path == '/api/v1/platforms') {
      return _json(200, <Object?>[]);
    }
    return _json(404, {'code': 'not_found', 'status': 404});
  }

  Dio dio() => Dio(BaseOptions(baseUrl: 'https://api.test'))..httpClientAdapter = adapter;
}

ProviderContainer _controllerContainer(_PostsServer server) {
  final container = ProviderContainer(
    retry: (retryCount, error) => null,
    overrides: [
      apiDioProvider.overrideWithValue(server.dio()),
      workspacesProvider.overrideWith((ref) async => [ownWorkspace(), delegatedWorkspace('ownerA', name: 'Ada Owner')]),
    ],
  );
  addTearDown(container.dispose);
  return container;
}

({ProviderContainer container, ComposerSessionController controller}) _controllerFor(
  _PostsServer server,
  Object token,
) {
  final container = _controllerContainer(server);
  final sub = container.listen(composerSessionProvider(token), (_, _) {});
  addTearDown(sub.close);
  return (container: container, controller: container.read(composerSessionProvider(token).notifier));
}

Future<({ProviderContainer container, _PostsServer server})> _pumpComposer(
  WidgetTester tester,
  _PostsServer server, {
  String location = '/compose/new',
  List<WorkspaceDto> workspaces = const [],
  String? activeOwner,
  Size size = const Size(400, 1600),
  List<AccountDto>? accounts,
  List<AgentDescriptor>? platforms,
  Future<List<AiPresetDto>?> Function()? aiPresets,
  List<Override> overrides = const [],
}) async {
  final manager = await signedInManager();
  await pumpApp(
    tester,
    size: size,
    workspaces: [ownWorkspace(), ...workspaces],
    aiPresets: aiPresets,
    overrides: [
      sessionManagerProvider.overrideWith((ref) async => manager),
      meProvider.overrideWith((ref) async => fakeMe(StatusDto.active)),
      apiDioProvider.overrideWithValue(server.dio()),
      if (accounts != null) accountsRepositoryProvider.overrideWithValue(FakeAccountsRepository(accounts)),
      if (platforms != null) platformsRepositoryProvider.overrideWithValue(FakePlatformsRepository(platforms)),
      ...overrides,
    ],
  );
  final container = ProviderScope.containerOf(tester.element(find.byType(ShellScreen)));
  if (activeOwner != null) {
    container.read(activeWorkspaceOwnerIdProvider.notifier).switchTo(activeOwner);
    await tester.pumpAndSettle();
  }
  GoRouter.of(tester.element(find.byType(ShellScreen))).go(location);
  await tester.pumpAndSettle();
  return (container: container, server: server);
}

String _path(WidgetTester tester) => GoRouter.of(tester.element(find.byType(ShellScreen))).state.uri.toString();

void main() {
  group('save steps (controller)', () {
    test('first save creates the post and resumes with only the override after one failed', () async {
      final server = _PostsServer();
      server.failPuts['a1'] = 1;
      final (container: _, :controller) = _controllerFor(server, Object());
      String? created;
      controller.onCreated = (id) => created = id;
      await controller.load('new');
      controller.dispatch(const SetBase({'text': 'Hello'}));
      controller.dispatch(const SetTargets(['a1']));
      controller.dispatch(const SetOverride('a1', TargetOverride(patch: {'text': 'Own'}, options: {'board': 'b'})));

      final first = await controller.save();
      expect(first, isFalse);
      expect(controller.state.state.postId, 'p9');
      expect(created, 'p9');
      expect(controller.state.saveError, isA<ApiError>());
      expect(controller.state.state.etag, '"v1-p9h"');

      final putsBefore = server.requests.where((r) => r.method == 'PUT').length;
      expect(putsBefore, 1);

      final second = await controller.save();
      expect(second, isTrue);
      expect(controller.state.saving, isFalse);
      expect(isComposerDirty(controller.state.state), isFalse);
      expect(server.requests.last.method, 'PUT');
      expect(
        server.requests.where((r) => r.method == 'PATCH'),
        isEmpty,
        reason: 'the base was already saved in the first save',
      );
      expect(server.requests.where((r) => r.method == 'PUT').length, 2);
    });

    test('a changed override sends PUT after PATCH with the newer opaque ETag and options top-level', () async {
      final server = _PostsServer();
      server.addPost('p1', text: 'Saved', targets: ['a1']);
      final (container: _, :controller) = _controllerFor(server, Object());
      await controller.load('p1');
      controller.dispatch(const SetBase({'text': 'Changed'}));
      controller.dispatch(const SetOverride('a1', TargetOverride(patch: {'text': 'Own'}, options: {'board': 'b'})));

      expect(await controller.save(), isTrue);
      final writes = server.requests.where((r) => r.method == 'PATCH' || r.method == 'PUT').toList();
      expect(writes.map((r) => r.method), ['PATCH', 'PUT']);
      final patch = writes[0];
      expect(patch.headers['If-Match'], '"v1-p1h"');
      final put = writes[1];
      expect(put.headers['If-Match'], '"v2-p1h"');
      final body = put.data as Map;
      expect(body.keys.toSet(), {'patch', 'options'});
      expect(body['patch'], {'text': 'Own'});
      expect(body['options'], {'board': 'b'});
    });

    test(
      '412 version_conflict reloads the server version, keeps the snapshot, and reapply sends the new ETag',
      () async {
        final server = _PostsServer();
        server.addPost('p1', text: 'Saved');
        final (container: _, :controller) = _controllerFor(server, Object());
        await controller.load('p1');
        controller.dispatch(const SetBase({'text': 'Mine'}));
        server.conflictNextPatch = true;

        expect(await controller.save(), isFalse);
        expect(controller.state.conflict, isNotNull);
        expect(controller.state.conflict!.basePatch, {'text': 'Mine'});
        expect(controller.state.state.base.text, 'Theirs');
        expect(controller.state.state.etag, '"v2-p1h"');

        controller.reapplyConflict();
        expect(controller.state.conflict, isNull);
        expect(controller.state.state.base.text, 'Mine');
        expect(await controller.save(), isTrue);
        final lastPatch = server.requests.where((r) => r.method == 'PATCH').last;
        expect(lastPatch.headers['If-Match'], '"v2-p1h"');
        expect(server.posts['p1']!['text'], 'Mine');
      },
    );

    test('409 post_locked records the locked post', () async {
      final server = _PostsServer();
      server.addPost('p1', text: 'Saved');
      server.locked = true;
      final (container: _, :controller) = _controllerFor(server, Object());
      await controller.load('p1');
      controller.dispatch(const SetBase({'text': 'Mine'}));

      expect(await controller.save(), isFalse);
      expect(controller.state.lockedPostId, 'p1');
      expect(controller.state.saveError, isNull);
    });
  });

  group('composer screen', () {
    testWidgets('returning to Drafts shows newly saved posts and edits without pulling to refresh', (tester) async {
      await _pumpComposer(tester, _PostsServer(), location: '/compose');
      await tester.tap(find.byKey(const ValueKey('drafts-new-post')));
      await tester.pumpAndSettle();

      for (final text in ['First draft', 'Edited draft']) {
        await tester.enterText(find.byKey(const ValueKey('composer-text')), text);
        await tester.pump();
        await tester.tap(find.byKey(const ValueKey('composer-save')));
        await tester.pumpAndSettle();
        await tester.tap(find.descendant(of: find.byType(NavigationBar), matching: find.text('New')));
        await tester.pumpAndSettle();

        expect(_path(tester), '/compose');
        await tester.tap(find.text(text));
        await tester.pumpAndSettle();
        expect(_path(tester), '/compose/p9');
      }
    });

    testWidgets('first save creates the post, moves to /compose/:id, and keeps state and focus', (tester) async {
      final server = _PostsServer();
      await _pumpComposer(tester, server);
      await tester.enterText(find.byKey(const ValueKey('composer-text')), 'Hello');
      await tester.pump();
      expect(_path(tester), '/compose/new');

      await tester.tap(find.byKey(const ValueKey('composer-save')));
      await tester.pumpAndSettle();

      expect(_path(tester), '/compose/p9');
      expect(server.posts['p9']!['text'], 'Hello');
      expect(find.byKey(const ValueKey('composer-text')), findsOneWidget);
      expect(find.text('Hello'), findsOneWidget);
      final editable = tester.widget<EditableText>(
        find.descendant(of: find.byKey(const ValueKey('composer-text')), matching: find.byType(EditableText)),
      );
      expect(editable.focusNode.hasFocus, isTrue);
    });

    testWidgets('going from /compose/a to /compose/b shows b and never saves a into b', (tester) async {
      final server = _PostsServer();
      server.addPost('a', text: 'AAA');
      server.addPost('b', text: 'BBB');
      await _pumpComposer(tester, server, location: '/compose/a');
      expect(find.text('AAA'), findsOneWidget);

      await tester.enterText(find.byKey(const ValueKey('composer-text')), 'edited A');
      await tester.pump();
      GoRouter.of(tester.element(find.byType(ShellScreen))).go('/compose/b');
      await tester.pumpAndSettle();

      expect(find.text('BBB'), findsOneWidget);
      expect(find.text('edited A'), findsNothing);
      expect(server.posts['b']!['text'], 'BBB');
      expect(server.requests.where((r) => r.method == 'PATCH' || r.method == 'PUT'), isEmpty);
    });

    testWidgets('next save sends PATCH with If-Match from the ETag header', (tester) async {
      final server = _PostsServer();
      server.addPost('p1', text: 'Saved');
      await _pumpComposer(tester, server, location: '/compose/p1');
      await tester.enterText(find.byKey(const ValueKey('composer-text')), 'Changed');
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('composer-save')));
      await tester.pumpAndSettle();

      final patch = server.requests.singleWhere((r) => r.method == 'PATCH');
      expect(patch.headers['If-Match'], '"v1-p1h"');
      expect(server.posts['p1']!['text'], 'Changed');
    });

    testWidgets('412 shows the conflict card and Reapply + Save sends the new ETag', (tester) async {
      final server = _PostsServer();
      server.addPost('p1', text: 'Saved');
      await _pumpComposer(tester, server, location: '/compose/p1');
      await tester.enterText(find.byKey(const ValueKey('composer-text')), 'Mine');
      await tester.pump();
      server.conflictNextPatch = true;
      await tester.tap(find.byKey(const ValueKey('composer-save')));
      await tester.pumpAndSettle();

      expect(find.byKey(const ValueKey('unsaved-conflict-card')), findsOneWidget);
      expect(find.text('Your unsaved changes'), findsOneWidget);
      expect(find.text('Shared post'), findsOneWidget);
      expect(find.text('Theirs'), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('conflict-reapply')));
      await tester.pumpAndSettle();
      expect(find.text('Mine'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('composer-save')));
      await tester.pumpAndSettle();
      final lastPatch = server.requests.where((r) => r.method == 'PATCH').last;
      expect(lastPatch.headers['If-Match'], '"v2-p1h"');
      expect(server.posts['p1']!['text'], 'Mine');
    });

    testWidgets('409 post_locked shows the link to the queue', (tester) async {
      final server = _PostsServer();
      server.addPost('p1', text: 'Saved');
      server.locked = true;
      await _pumpComposer(tester, server, location: '/compose/p1');
      await tester.enterText(find.byKey(const ValueKey('composer-text')), 'Mine');
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('composer-save')));
      await tester.pumpAndSettle();

      expect(find.byKey(const ValueKey('composer-locked-banner')), findsOneWidget);
      expect(find.byKey(const ValueKey('composer-locked-link')), findsOneWidget);
      expect(find.text('See it in the queue'), findsOneWidget);
    });

    testWidgets('back navigation asks when dirty and Cancel keeps the edit', (tester) async {
      final server = _PostsServer();
      server.addPost('p1', text: 'Saved');
      await _pumpComposer(tester, server, location: '/compose/p1');
      await tester.enterText(find.byKey(const ValueKey('composer-text')), 'Changed');
      await tester.pump();

      await tester.tap(find.byType(BackButton));
      await tester.pumpAndSettle();
      expect(find.text('Discard unsaved changes?'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('dialog-cancel')));
      await tester.pumpAndSettle();
      expect(_path(tester), '/compose/p1');
      expect(find.text('Changed'), findsOneWidget);

      await tester.tap(find.byType(BackButton));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('dialog-confirm')));
      await tester.pumpAndSettle();
      expect(_path(tester), '/compose');
    });

    testWidgets('switching workspace when dirty asks first', (tester) async {
      final server = _PostsServer();
      server.addPost('p1', text: 'Saved');
      final (:container, server: _) = await _pumpComposer(
        tester,
        server,
        location: '/compose/p1',
        workspaces: [delegatedWorkspace('ownerA', name: 'Ada Owner', level: 'edit')],
        activeOwner: 'ownerA',
      );
      await tester.enterText(find.byKey(const ValueKey('composer-text')), 'Changed');
      await tester.pump();

      await tester.tap(find.text('Return to my workspace'));
      await tester.pumpAndSettle();
      expect(find.text('Discard unsaved changes?'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('dialog-cancel')));
      await tester.pumpAndSettle();
      expect(container.read(activeWorkspaceOwnerIdProvider), 'ownerA');
    });

    testWidgets('a forced switch keeps the shared post for that workspace and post only', (tester) async {
      final server = _PostsServer();
      server.addPost('p1', text: 'Saved p1');
      server.addPost('p2', text: 'Saved p2');
      final (container: container, server: _) = await _pumpComposer(
        tester,
        server,
        location: '/compose/p1',
        workspaces: [delegatedWorkspace('ownerA', name: 'Ada Owner', level: 'edit')],
        activeOwner: 'ownerA',
      );
      await tester.enterText(find.byKey(const ValueKey('composer-text')), 'Mine');
      await tester.pump();

      container.read(activeWorkspaceOwnerIdProvider.notifier).resetToOwn();
      await tester.pumpAndSettle();
      container.read(activeWorkspaceOwnerIdProvider.notifier).switchTo('ownerA');
      await tester.pumpAndSettle();

      GoRouter.of(tester.element(find.byType(ShellScreen))).go('/compose/p2');
      await tester.pumpAndSettle();
      expect(find.text('Saved p2'), findsOneWidget);
      expect(find.byKey(const ValueKey('unsaved-conflict-card')), findsNothing);

      GoRouter.of(tester.element(find.byType(ShellScreen))).go('/compose/p1');
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('unsaved-conflict-card')), findsOneWidget);
      expect(find.text('Your unsaved changes'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('conflict-reapply')));
      await tester.pumpAndSettle();
      expect(find.text('Mine'), findsOneWidget);
    });

    testWidgets('Delete needs publish when the post has live history, even as a draft', (tester) async {
      for (final (level, visible) in [(null, true), ('edit', false), ('publish', true)]) {
        final server = _PostsServer();
        server.addPost('p1', text: 'Saved', hasLiveHistory: true, status: 'draft');
        final workspaces = level == null
            ? const <WorkspaceDto>[]
            : [delegatedWorkspace('ownerA', name: 'Ada Owner', level: level)];
        await _pumpComposer(
          tester,
          server,
          location: '/compose/p1',
          workspaces: workspaces,
          activeOwner: level == null ? null : 'ownerA',
        );
        expect(
          find.byKey(const ValueKey('composer-delete')),
          visible ? findsOneWidget : findsNothing,
          reason: '$level',
        );
        await tester.pumpWidget(const SizedBox.shrink());
      }
    });

    testWidgets('view level is read-only and hides mutating controls', (tester) async {
      final server = _PostsServer();
      server.addPost(
        'p1',
        text: 'Saved',
        tags: ['t'],
        media: [
          {'media_id': 'm1', 'position': 0, 'alt_text': null},
        ],
      );
      await _pumpComposer(
        tester,
        server,
        location: '/compose/p1',
        workspaces: [delegatedWorkspace('ownerA', name: 'Ada Owner', level: 'view')],
        activeOwner: 'ownerA',
      );
      expect(tester.widget<TextField>(find.byKey(const ValueKey('composer-text'))).enabled, isFalse);
      expect(tester.widget<TextField>(find.byKey(const ValueKey('composer-link'))).enabled, isFalse);
      expect(find.byKey(const ValueKey('composer-save')), findsNothing);
      expect(find.byKey(const ValueKey('composer-delete')), findsNothing);
      expect(find.byKey(const ValueKey('composer-add-tag')), findsNothing);
      expect(find.byKey(const ValueKey('composer-add-media')), findsNothing);
      expect(find.byKey(const ValueKey('composer-media-up-m1')), findsNothing);
    });

    testWidgets('media reorder and alt text persist on save', (tester) async {
      final server = _PostsServer();
      server.addPost(
        'p1',
        text: 'Saved',
        media: [
          {'media_id': 'm1', 'position': 0, 'alt_text': 'cat'},
          {'media_id': 'm2', 'position': 1, 'alt_text': null},
        ],
      );
      await _pumpComposer(tester, server, location: '/compose/p1');
      await tester.enterText(find.byKey(const ValueKey('composer-media-alt-m2')), 'dog');
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('composer-media-up-m2')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('composer-save')));
      await tester.pumpAndSettle();

      final patch = server.requests.singleWhere((r) => r.method == 'PATCH');
      final body = patch.data as Map;
      expect(body['media'], [
        {'media_id': 'm2', 'position': 0, 'alt_text': 'dog'},
        {'media_id': 'm1', 'position': 1, 'alt_text': 'cat'},
      ]);
    });

    testWidgets('renders in RTL', (tester) async {
      final server = _PostsServer();
      final dio = server.dio();
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            apiDioProvider.overrideWithValue(dio),
            workspacesProvider.overrideWith((ref) async => [ownWorkspace()]),
          ],
          child: MaterialApp(
            locale: const Locale('en'),
            supportedLocales: AppLocalizations.supportedLocales,
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            theme: buildTheme(Brightness.light),
            home: const Directionality(textDirection: TextDirection.rtl, child: ComposerScreen()),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('composer-text')), findsOneWidget);
      expect(find.byKey(const ValueKey('composer-save')), findsOneWidget);
    });

    testWidgets('a stored email with an unknown block type shows the load error with retry and sends no write', (
      tester,
    ) async {
      final server = _PostsServer();
      server.addPost(
        'p1',
        text: 'Saved',
        targets: ['a3'],
        overrides: [
          {
            'account_id': 'a3',
            'patch': {
              'email': {
                'subject': 'Mystery',
                'language': 'en-US',
                'blocks': [
                  {'type': 'video', 'url': 'https://example.com/v.mp4'},
                ],
              },
            },
            'options': <String, Object?>{},
            'updated_at': '2026-12-01T10:00:00Z',
          },
        ],
      );
      await _pumpComposer(
        tester,
        server,
        location: '/compose/p1',
        accounts: [fakeAccount('a3', name: 'Newsletter', platform: 'p3')],
        platforms: [fakePlatform(id: 'p3', name: 'Mailer')],
      );

      expect(find.byKey(const ValueKey('load-error-retry')), findsOneWidget);
      expect(find.text('Something went wrong. Try again.'), findsOneWidget);
      expect(server.requests.where((r) => r.method != 'GET'), isEmpty);

      final getsBefore = server.requests.where((r) => r.method == 'GET' && r.uri.path == '/api/v1/posts/p1').length;
      await tester.tap(find.byKey(const ValueKey('load-error-retry')));
      await tester.pumpAndSettle();
      expect(
        server.requests.where((r) => r.method == 'GET' && r.uri.path == '/api/v1/posts/p1').length,
        getsBefore + 1,
      );
      expect(server.requests.where((r) => r.method != 'GET'), isEmpty);
      expect(find.byKey(const ValueKey('load-error-retry')), findsOneWidget);
    });

    group('an account connected elsewhere after the accounts were loaded', () {
      Future<FakeAccountsRepository> openDraft(
        WidgetTester tester,
        void Function(FakeAccountsRepository) before,
      ) async {
        final server = _PostsServer()..addPost('p1', targets: ['a1', 'a3']);
        final (:container, server: _) = await _pumpComposer(
          tester,
          server,
          location: '/compose',
          size: const Size(400, 2400),
          accounts: [fakeAccount('a1', name: 'Shop')],
          platforms: [fakePlatform(), _mailerPlatform()],
        );
        final repo = container.read(accountsRepositoryProvider) as FakeAccountsRepository;
        before(repo);
        repo.calls.clear();
        GoRouter.of(tester.element(find.byType(ShellScreen))).go('/compose/p1');
        await tester.pumpAndSettle();
        return repo;
      }

      testWidgets('shows its name and email editor in a draft that targets it', (tester) async {
        final repo = await openDraft(
          tester,
          (repo) => repo.accounts.add(fakeAccount('a3', name: 'Newsletter', platform: 'p3')),
        );

        expect(find.widgetWithText(InputChip, 'Newsletter'), findsOneWidget);
        expect(find.byType(EmailTargetSection), findsOneWidget);
        expect(repo.calls.where((call) => call == 'list'), hasLength(1));
      });

      testWidgets('is asked about once when it is really gone', (tester) async {
        final repo = await openDraft(tester, (_) {});

        expect(find.widgetWithText(InputChip, 'a3'), findsOneWidget);
        expect(repo.calls.where((call) => call == 'list'), hasLength(1));
      });

      testWidgets('can be loaded with Retry when the second look fails', (tester) async {
        final repo = await openDraft(tester, (repo) {
          repo.accounts.add(fakeAccount('a3', name: 'Newsletter', platform: 'p3'));
          repo.failWith = const ApiError(500, 'internal');
        });
        expect(find.widgetWithText(InputChip, 'Shop'), findsOneWidget);
        expect(find.byType(EmailTargetSection), findsNothing);
        expect(repo.calls.where((call) => call == 'list'), hasLength(1));

        repo.failWith = null;
        await tester.tap(find.byKey(const ValueKey('load-error-retry')));
        await tester.pumpAndSettle();
        expect(find.byType(EmailTargetSection), findsOneWidget);
        expect(find.byKey(const ValueKey('load-error-retry')), findsNothing);
      });
    });

    testWidgets('a direct email target renders EmailTargetSection through directContentBuilder', (tester) async {
      final server = _PostsServer();
      server.addPost('p1', text: 'Saved', targets: ['a3']);
      await _pumpComposer(
        tester,
        server,
        location: '/compose/p1',
        size: const Size(400, 2400),
        accounts: [fakeAccount('a3', name: 'Newsletter', platform: 'p3')],
        platforms: [_mailerPlatform()],
      );

      expect(find.byType(EmailTargetSection), findsOneWidget);
      expect(find.text('Audience'), findsOneWidget);
      expect(find.byKey(const ValueKey('email-subject')), findsOneWidget);
      expect(find.text('Write the email to see its preview.'), findsOneWidget);
      expect(find.text('Customize for this account'), findsNothing);
    });

    for (final (button, label) in [('composer-publish', 'Publish'), ('composer-save', 'Save')]) {
      testWidgets('an audience tag still in its field is saved by $label', (tester) async {
        final server = _PostsServer();
        server.addPost(
          'p1',
          text: 'Saved',
          targets: ['a3'],
          overrides: [
            _overrideJson('a3', const {}, {
              'lists': ['l1'],
            }),
          ],
        );
        await _pumpComposer(
          tester,
          server,
          location: '/compose/p1',
          size: const Size(400, 3000),
          accounts: [fakeAccount('a3', name: 'Newsletter', platform: 'p3')],
          platforms: [_mailerPlatform()],
        );
        await tester.enterText(find.byKey(const ValueKey('composer-text')), 'Changed');
        await tester.pump();
        await tester.enterText(find.byKey(const ValueKey('audience-tag-input')), 'vip');
        await tester.pump();
        await tester.tap(find.byKey(ValueKey(button)));
        await tester.pumpAndSettle();

        final puts = server.requests.where((r) => r.method == 'PUT').toList();
        expect(puts, hasLength(1));
        expect(((puts.single.data as Map)['options'] as Map)['tags'], ['vip']);
      });
    }
  });

  group('a tag still in its field on a saved post', () {
    Future<_PostsServer> open(WidgetTester tester) async {
      final server = _PostsServer();
      server.addPost(
        'p1',
        text: 'Saved',
        targets: ['a3'],
        overrides: [
          _overrideJson('a3', const {}, {
            'lists': ['l1'],
          }),
        ],
      );
      await _pumpComposer(
        tester,
        server,
        location: '/compose/p1',
        size: const Size(400, 3000),
        accounts: [fakeAccount('a3', name: 'Newsletter', platform: 'p3')],
        platforms: [_mailerPlatform()],
      );
      return server;
    }

    FilledButton save(WidgetTester tester) => tester.widget(find.byKey(const ValueKey('composer-save')));

    testWidgets('an audience tag alone can be saved', (tester) async {
      final server = await open(tester);
      expect(save(tester).onPressed, isNull);
      await tester.enterText(find.byKey(const ValueKey('audience-tag-input')), 'vip');
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('composer-save')));
      await tester.pumpAndSettle();
      final put = server.requests.singleWhere((r) => r.method == 'PUT');
      expect(((put.data as Map)['options'] as Map)['tags'], ['vip']);
      expect(save(tester).onPressed, isNull);
    });

    testWidgets('a post tag alone can be saved', (tester) async {
      final server = await open(tester);
      await tester.enterText(find.byKey(const ValueKey('composer-tag-input')), 'spring');
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('composer-save')));
      await tester.pumpAndSettle();
      final patch = server.requests.singleWhere((r) => r.method == 'PATCH');
      expect((patch.data as Map)['tags'], ['spring']);
      expect(save(tester).onPressed, isNull);
    });

    for (final field in ['audience-tag-input', 'composer-tag-input']) {
      testWidgets('text in $field counts as a change until it is cleared, and leaving with it asks', (tester) async {
        await open(tester);
        await tester.enterText(find.byKey(ValueKey(field)), 'vip');
        await tester.pump();
        expect(save(tester).onPressed, isNotNull);
        await tester.enterText(find.byKey(ValueKey(field)), '');
        await tester.pump();
        expect(save(tester).onPressed, isNull);

        await tester.enterText(find.byKey(ValueKey(field)), 'vip');
        await tester.pump();
        await tester.tap(find.byType(BackButton));
        await tester.pumpAndSettle();
        expect(find.text('Discard unsaved changes?'), findsOneWidget);
        await tester.tap(find.byKey(const ValueKey('dialog-cancel')));
        await tester.pumpAndSettle();
        expect(_path(tester), '/compose/p1');
      });
    }

    testWidgets('it no longer counts once the composer closed', (tester) async {
      await open(tester);
      await tester.enterText(find.byKey(const ValueKey('audience-tag-input')), 'vip');
      await tester.pump();
      final container = ProviderScope.containerOf(tester.element(find.byType(ShellScreen)));
      expect(container.read(openComposerProvider).isDirty, isTrue);
      GoRouter.of(tester.element(find.byType(ShellScreen))).go('/compose');
      await tester.pumpAndSettle();
      expect(container.read(openComposerProvider).isDirty, isFalse);
      expect(tester.takeException(), isNull);
    });
  });

  testWidgets('UnsavedConflictCard names the shared post and changed override accounts', (tester) async {
    final accounts = [fakeAccount('a1', name: 'Shop')];
    final snapshot = UnsavedSnapshot(
      basePatch: const {'text': 'mine'},
      targets: null,
      overrides: const {
        'a1': TargetOverride(patch: {'text': 'own'}, options: {}),
      },
      removed: const [],
      generationId: null,
    );
    await tester.pumpWidget(
      MaterialApp(
        locale: const Locale('en'),
        supportedLocales: AppLocalizations.supportedLocales,
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        theme: buildTheme(Brightness.light),
        home: Scaffold(
          body: UnsavedConflictCard(snapshot: snapshot, accounts: accounts, onReapply: () {}, onDismiss: () {}),
        ),
      ),
    );
    expect(find.text('Your unsaved changes'), findsOneWidget);
    expect(find.text('Shared post'), findsOneWidget);
    expect(find.text('Account: Shop'), findsOneWidget);
    expect(find.text('Changed: Post text'), findsNWidgets(2));
    expect(find.text('Reapply my changes'), findsOneWidget);
    expect(find.text('Copy text'), findsOneWidget);
  });

  testWidgets('a formatted option selects the composer counter format', (tester) async {
    final account = AccountDto.fromJson({
      'id': 'a1',
      'platform': 'p1',
      'display_name': 'Shop',
      'remote_account_id': 'r1',
      'status': 'active',
      'test_account': false,
      'created_at': '2026-10-01T10:00:00Z',
      'updated_at': '2026-10-01T10:00:00Z',
      'formats': [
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
          'text': {'max': 280, 'measure': 'graphemes', 'required': true},
        }).toJson(),
        FormatSpec.fromJson({
          'id': 'image',
          'selected_by': {'option': 'kind', 'value': 'pic'},
          'media': {
            'aspect_ratios': <Object?>[],
            'kinds': <Object?>[],
            'max_count': 0,
            'min_count': 0,
            'mime_types': <Object?>[],
            'safe_zones': <Object?>[],
          },
          'text': {'max': 100, 'measure': 'graphemes', 'required': true},
        }).toJson(),
      ],
    });
    final server = _PostsServer();
    server.addPost(
      'p1',
      text: 'Hello',
      targets: const ['a1'],
      overrides: const [
        {
          'account_id': 'a1',
          'patch': <String, Object?>{},
          'options': {'kind': 'pic'},
          'updated_at': '2026-12-01T10:00:00Z',
        },
      ],
    );
    await _pumpComposer(tester, server, location: '/compose/p1', accounts: [account], platforms: [fakePlatform()]);
    expect(find.byWidgetPredicate((w) => w is TextCounter && w.max == 100), findsWidgets);
    expect(find.byWidgetPredicate((w) => w is TextCounter && w.max == 280), findsNothing);
  });

  testWidgets('Copy on the unsaved card copies the shared and override texts', (tester) async {
    String? copied;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') {
        copied = (call.arguments as Map)['text'] as String?;
      }
      return null;
    });
    addTearDown(() => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, null));
    final snapshot = UnsavedSnapshot(
      basePatch: const {'text': 'mine', 'link': 'https://x.example/'},
      targets: null,
      overrides: const {
        'a1': TargetOverride(patch: {'text': 'own'}, options: {'kind': 'pic'}),
      },
      removed: const [],
      generationId: null,
    );
    await tester.pumpWidget(
      MaterialApp(
        locale: const Locale('en'),
        supportedLocales: AppLocalizations.supportedLocales,
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        theme: buildTheme(Brightness.light),
        home: Scaffold(
          body: UnsavedConflictCard(
            snapshot: snapshot,
            accounts: [fakeAccount('a1', name: 'Shop')],
            onReapply: () {},
            onDismiss: () {},
          ),
        ),
      ),
    );
    expect(find.text('Changed: Post text, Link'), findsOneWidget);
    expect(find.text('Changed: Post text, Options'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('conflict-copy')));
    await tester.pump();
    expect(copied, 'mine\n\nown');
  });

  group('AI drafting and random mode', () {
    const done = "The draft is filled in. Read each account's text before you publish.";
    const violation = 'The text is 301 characters; this platform allows 280.';

    Future<void> pickComposerTargets(WidgetTester tester, List<String> ids) async {
      await tester.ensureVisible(find.byKey(const ValueKey('composer-choose-targets')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('composer-choose-targets')));
      await tester.pumpAndSettle();
      for (final id in ids) {
        await tester.tap(find.byKey(ValueKey('target-account-$id')));
        await tester.pumpAndSettle();
      }
      await tester.tap(find.byKey(const ValueKey('target-picker-done')));
      await tester.pumpAndSettle();
    }

    Future<void> pickRandomTargets(WidgetTester tester, List<String> ids) async {
      await tester.ensureVisible(find.byKey(const ValueKey('random-choose-targets')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('random-choose-targets')));
      await tester.pumpAndSettle();
      for (final id in ids) {
        await tester.tap(find.byKey(ValueKey('target-account-$id')));
        await tester.pumpAndSettle();
      }
      await tester.tap(find.byKey(const ValueKey('target-picker-done')));
      await tester.pumpAndSettle();
    }

    Future<void> openSheetAndGenerate(
      WidgetTester tester, {
      String prompt = 'Spring sale',
      bool confirm = false,
    }) async {
      await tester.ensureVisible(find.byKey(const ValueKey('composer-ai-draft')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('composer-ai-draft')));
      await tester.pumpAndSettle();
      await tester.enterText(find.byKey(const ValueKey('ai-sheet-prompt')), prompt);
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('ai-generate')));
      await tester.pumpAndSettle();
      if (confirm) {
        await tester.tap(find.byKey(const ValueKey('dialog-confirm')));
        await tester.pumpAndSettle();
      }
    }

    String composerText(WidgetTester tester) => tester
        .widget<EditableText>(
          find.descendant(of: find.byKey(const ValueKey('composer-text')), matching: find.byType(EditableText)),
        )
        .controller
        .text;

    List<Override> aiOverrides(FakeAiRepository repo) => [aiRepositoryProvider.overrideWithValue(repo)];

    testWidgets('generation_id is sent on create and on the first PATCH after generating, not again', (tester) async {
      final server = _PostsServer();
      final repo = FakeAiRepository(providers: [aiOwnerProvider()])
        ..generationResult = aiGenerationResult(text: 'AI first', generationId: 'g1');
      await _pumpComposer(
        tester,
        server,
        size: const Size(400, 3000),
        accounts: [fakeAccount('a1', name: 'Shop')],
        platforms: [fakePlatform()],
        aiPresets: () async => [aiPreset()],
        overrides: aiOverrides(repo),
      );
      await pickComposerTargets(tester, ['a1']);
      await openSheetAndGenerate(tester);
      expect(find.text(done), findsOneWidget);
      await tester.ensureVisible(find.byKey(const ValueKey('composer-save')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('composer-save')));
      await tester.pumpAndSettle();
      final create = server.requests.singleWhere((r) => r.method == 'POST' && r.uri.path == '/api/v1/posts');
      expect(Map<String, Object?>.from(create.data as Map)['generation_id'], 'g1');

      await tester.pumpWidget(const SizedBox.shrink());
      final saved = _PostsServer()..addPost('p1', text: 'Saved', targets: const ['a1']);
      await _pumpComposer(
        tester,
        saved,
        location: '/compose/p1',
        size: const Size(400, 3000),
        accounts: [fakeAccount('a1', name: 'Shop')],
        platforms: [fakePlatform()],
        aiPresets: () async => [aiPreset()],
        overrides: aiOverrides(repo),
      );
      await openSheetAndGenerate(tester, confirm: true);
      await tester.ensureVisible(find.byKey(const ValueKey('composer-save')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('composer-save')));
      await tester.pumpAndSettle();
      var patches = saved.requests.where((r) => r.method == 'PATCH').toList();
      expect(Map<String, Object?>.from(patches.first.data as Map)['generation_id'], 'g1');

      await tester.enterText(find.byKey(const ValueKey('composer-text')), 'Second edit');
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('composer-save')));
      await tester.pumpAndSettle();
      patches = saved.requests.where((r) => r.method == 'PATCH').toList();
      expect(patches, hasLength(2));
      expect(Map<String, Object?>.from(patches.last.data as Map).containsKey('generation_id'), isFalse);
    });

    testWidgets('Undo restores the pre-generation state even after a save', (tester) async {
      final server = _PostsServer();
      final repo = FakeAiRepository(providers: [aiOwnerProvider()])
        ..generationResult = aiGenerationResult(text: 'AI first');
      await _pumpComposer(
        tester,
        server,
        size: const Size(400, 3000),
        accounts: [fakeAccount('a1', name: 'Shop')],
        platforms: [fakePlatform()],
        aiPresets: () async => [aiPreset()],
        overrides: aiOverrides(repo),
      );
      await pickComposerTargets(tester, ['a1']);
      await tester.enterText(find.byKey(const ValueKey('composer-text')), 'My own words');
      await tester.pump();
      await openSheetAndGenerate(tester, confirm: true);
      expect(composerText(tester), 'AI first');
      expect(find.byKey(const ValueKey('composer-ai-undo')), findsOneWidget);

      await tester.ensureVisible(find.byKey(const ValueKey('composer-save')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('composer-save')));
      await tester.pumpAndSettle();
      expect(server.posts['p9']!['text'], 'AI first');
      expect(find.byKey(const ValueKey('composer-ai-undo')), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('composer-ai-undo')));
      await tester.pumpAndSettle();
      expect(composerText(tester), 'My own words');
      expect(find.byKey(const ValueKey('composer-ai-undo')), findsNothing);
      expect(find.byKey(const ValueKey('composer-ai-result')), findsNothing);
    });

    testWidgets('Undo clears on edit and on a reload', (tester) async {
      final server = _PostsServer()..addPost('p1', text: 'Saved', targets: const ['a1']);
      final repo = FakeAiRepository(providers: [aiOwnerProvider()])
        ..generationResult = aiGenerationResult(text: 'AI first');
      await _pumpComposer(
        tester,
        server,
        location: '/compose/p1',
        size: const Size(400, 3000),
        accounts: [fakeAccount('a1', name: 'Shop')],
        platforms: [fakePlatform()],
        aiPresets: () async => [aiPreset()],
        overrides: aiOverrides(repo),
      );
      await openSheetAndGenerate(tester, confirm: true);
      expect(find.byKey(const ValueKey('composer-ai-undo')), findsOneWidget);
      await tester.enterText(find.byKey(const ValueKey('composer-text')), 'Edited');
      await tester.pump();
      expect(find.byKey(const ValueKey('composer-ai-undo')), findsNothing);

      await tester.pumpWidget(const SizedBox.shrink());
      final reloadServer = _PostsServer()..addPost('p1', text: 'Saved', targets: const ['a1']);
      await _pumpComposer(
        tester,
        reloadServer,
        location: '/compose/p1',
        size: const Size(400, 3000),
        accounts: [fakeAccount('a1', name: 'Shop')],
        platforms: [fakePlatform()],
        aiPresets: () async => [aiPreset()],
        overrides: aiOverrides(repo),
      );
      await openSheetAndGenerate(tester, confirm: true);
      expect(find.byKey(const ValueKey('composer-ai-undo')), findsOneWidget);
      reloadServer.conflictNextPatch = true;
      await tester.ensureVisible(find.byKey(const ValueKey('composer-save')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('composer-save')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('composer-ai-undo')), findsNothing);
      expect(find.byKey(const ValueKey('composer-ai-result')), findsNothing);
    });

    testWidgets('?mode=ai survives the first save', (tester) async {
      final server = _PostsServer();
      final repo = FakeAiRepository(providers: [aiOwnerProvider()]);
      await _pumpComposer(
        tester,
        server,
        location: '/compose/new?mode=ai',
        size: const Size(400, 3000),
        accounts: [fakeAccount('a1', name: 'Shop')],
        platforms: [fakePlatform()],
        aiPresets: () async => [aiPreset()],
        overrides: aiOverrides(repo),
      );
      expect(find.byKey(const ValueKey('random-prompt')), findsOneWidget);
      await pickRandomTargets(tester, ['a1']);
      await tester.ensureVisible(find.byKey(const ValueKey('composer-save')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('composer-save')));
      await tester.pumpAndSettle();
      expect(_path(tester), '/compose/p9?mode=ai');
      expect(find.byKey(const ValueKey('random-prompt')), findsOneWidget);
      expect(server.posts['p9']!['targets'], ['a1']);
    });

    testWidgets('switching to random mode asks once, and Generate does not ask again', (tester) async {
      final server = _PostsServer();
      final repo = FakeAiRepository(providers: [aiOwnerProvider()])
        ..generationResult = aiGenerationResult(text: 'AI first');
      await _pumpComposer(
        tester,
        server,
        size: const Size(400, 3000),
        accounts: [fakeAccount('a1', name: 'Shop')],
        platforms: [fakePlatform()],
        aiPresets: () async => [aiPreset()],
        overrides: aiOverrides(repo),
      );
      await tester.enterText(find.byKey(const ValueKey('composer-text')), 'my own words');
      await tester.pump();
      await tester.tap(find.text('Let AI write it'));
      await tester.pumpAndSettle();
      expect(find.text('Let AI write it?'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('dialog-cancel')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('composer-text')), findsOneWidget);
      expect(find.byKey(const ValueKey('random-prompt')), findsNothing);

      await tester.tap(find.text('Let AI write it'));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('dialog-confirm')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('random-prompt')), findsOneWidget);
      expect(find.byKey(const ValueKey('composer-text')), findsNothing);

      await pickRandomTargets(tester, ['a1']);
      await tester.enterText(find.byKey(const ValueKey('random-prompt')), 'Spring sale');
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('random-generate')));
      await tester.pumpAndSettle();
      expect(find.byType(AlertDialog), findsNothing);
      expect(find.byKey(const ValueKey('composer-text')), findsOneWidget);
      expect(composerText(tester), 'AI first');
      expect(find.text(done), findsOneWidget);
      expect(find.byKey(const ValueKey('composer-ai-undo')), findsOneWidget);

      await tester.ensureVisible(find.byKey(const ValueKey('composer-ai-draft')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('composer-ai-draft')));
      await tester.pumpAndSettle();
      final prompt = tester.widget<EditableText>(
        find.descendant(of: find.byKey(const ValueKey('ai-sheet-prompt')), matching: find.byType(EditableText)),
      );
      expect(prompt.controller.text, 'Spring sale');
      await tester.tap(find.byKey(const ValueKey('ai-sheet-close')));
      await tester.pumpAndSettle();
    });

    testWidgets('switching asks about saved text, account overrides, and email documents, but not empty picks', (
      tester,
    ) async {
      final server = _PostsServer()
        ..addPost('p1', text: 'saved words', targets: const ['a1'])
        ..addPost(
          'p2',
          text: '',
          targets: const ['a1'],
          overrides: const [
            {
              'account_id': 'a1',
              'patch': {'text': 'Own words'},
              'options': <String, Object?>{},
              'updated_at': '2026-12-01T10:00:00Z',
            },
          ],
        )
        ..addPost(
          'p3',
          text: '',
          targets: const ['a1'],
          overrides: const [
            {
              'account_id': 'a1',
              'patch': {
                'email': {'subject': 'Hello', 'preheader': '', 'language': 'en-US', 'blocks': <Object?>[]},
              },
              'options': <String, Object?>{},
              'updated_at': '2026-12-01T10:00:00Z',
            },
          ],
        )
        ..addPost(
          'p4',
          text: '',
          targets: const ['a1'],
          media: const [
            {'media_id': 'm1', 'position': 0, 'alt_text': null},
          ],
        );
      final repo = FakeAiRepository(providers: [aiOwnerProvider()]);
      for (final location in ['/compose/p1', '/compose/p2', '/compose/p3']) {
        await _pumpComposer(
          tester,
          server,
          location: location,
          size: const Size(400, 2400),
          accounts: [fakeAccount('a1', name: 'Shop')],
          platforms: [fakePlatform()],
          aiPresets: () async => [aiPreset()],
          overrides: aiOverrides(repo),
        );
        await tester.tap(find.text('Let AI write it'));
        await tester.pumpAndSettle();
        expect(find.text('Let AI write it?'), findsOneWidget, reason: location);
        await tester.tap(find.byKey(const ValueKey('dialog-cancel')));
        await tester.pumpAndSettle();
        await tester.pumpWidget(const SizedBox.shrink());
      }

      await _pumpComposer(
        tester,
        server,
        location: '/compose/p4',
        size: const Size(400, 2400),
        accounts: [fakeAccount('a1', name: 'Shop')],
        platforms: [fakePlatform()],
        aiPresets: () async => [aiPreset()],
        overrides: aiOverrides(repo),
      );
      await tester.tap(find.text('Let AI write it'));
      await tester.pumpAndSettle();
      expect(find.byType(AlertDialog), findsNothing);
      expect(find.byKey(const ValueKey('random-prompt')), findsOneWidget);
    });

    testWidgets('the switch is hidden without providers or AI, and mode=ai is ignored without AI', (tester) async {
      final server = _PostsServer();
      final repo = FakeAiRepository();
      await _pumpComposer(
        tester,
        server,
        size: const Size(400, 3000),
        aiPresets: () async => [aiPreset()],
        overrides: aiOverrides(repo),
      );
      expect(find.byKey(const ValueKey('composer-ai-draft')), findsOneWidget);
      expect(find.text('Let AI write it'), findsNothing);
      expect(find.byKey(const ValueKey('random-prompt')), findsNothing);

      await tester.pumpWidget(const SizedBox.shrink());
      final noAiRepo = FakeAiRepository();
      await _pumpComposer(
        tester,
        _PostsServer(),
        location: '/compose/new?mode=ai',
        size: const Size(400, 3000),
        aiPresets: () async => null,
        overrides: aiOverrides(noAiRepo),
      );
      expect(find.byKey(const ValueKey('composer-text')), findsOneWidget);
      expect(find.byKey(const ValueKey('random-prompt')), findsNothing);
      expect(find.byKey(const ValueKey('composer-ai-draft')), findsNothing);
      expect(find.text('Let AI write it'), findsNothing);
      expect(noAiRepo.listProvidersCalls, isEmpty);
    });

    testWidgets('mode=ai without providers says so and Back keeps the draft', (tester) async {
      final server = _PostsServer()..addPost('p1', text: 'Keep me', targets: const ['a1']);
      final repo = FakeAiRepository();
      await _pumpComposer(
        tester,
        server,
        location: '/compose/p1?mode=ai',
        size: const Size(400, 3000),
        accounts: [fakeAccount('a1', name: 'Shop')],
        platforms: [fakePlatform()],
        aiPresets: () async => [aiPreset()],
        overrides: aiOverrides(repo),
      );
      expect(find.text('No AI provider is set up yet.'), findsOneWidget);
      expect(find.byKey(const ValueKey('random-back')), findsOneWidget);
      expect(find.text('Write it myself'), findsNothing);
      await tester.tap(find.byKey(const ValueKey('random-back')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('composer-text')), findsOneWidget);
      expect(composerText(tester), 'Keep me');
      expect(find.byKey(const ValueKey('random-prompt')), findsNothing);
    });

    testWidgets('mode=ai with a failed providers request keeps the switch and offers retry', (tester) async {
      final repo = FakeAiRepository(providers: [aiOwnerProvider()])
        ..listProvidersError = const ApiError(500, 'internal');
      await _pumpComposer(
        tester,
        _PostsServer(),
        location: '/compose/new?mode=ai',
        size: const Size(400, 3000),
        aiPresets: () async => [aiPreset()],
        overrides: aiOverrides(repo),
      );
      expect(find.byKey(const ValueKey('load-error-retry')), findsOneWidget);
      expect(find.text('Write it myself'), findsOneWidget);
      expect(find.text('Let AI write it'), findsOneWidget);
      repo.listProvidersError = null;
      await tester.tap(find.byKey(const ValueKey('load-error-retry')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('random-prompt')), findsOneWidget);
      await tester.tap(find.text('Write it myself'));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('composer-text')), findsOneWidget);
    });

    testWidgets('mode=ai enters once presets that were still loading answer', (tester) async {
      final completer = Completer<List<AiPresetDto>?>();
      final repo = FakeAiRepository(providers: [aiOwnerProvider()]);
      await _pumpComposer(
        tester,
        _PostsServer(),
        location: '/compose/new?mode=ai',
        size: const Size(400, 3000),
        aiPresets: () => completer.future,
        overrides: aiOverrides(repo),
      );
      expect(find.byKey(const ValueKey('composer-text')), findsOneWidget);
      expect(find.byKey(const ValueKey('random-prompt')), findsNothing);
      completer.complete([aiPreset()]);
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('random-prompt')), findsOneWidget);
      expect(find.byKey(const ValueKey('composer-text')), findsNothing);
      expect(repo.listProvidersCalls, isNotEmpty);
    });

    testWidgets('the result card shows violations, fixes, notes, and usage, and Hide keeps the rest', (tester) async {
      final server = _PostsServer()..addPost('p1', text: 'Saved', targets: const ['a1']);
      final repo = FakeAiRepository(providers: [aiOwnerProvider()])
        ..generationResult = aiGenerationResult(
          text: 'AI first',
          violations: {
            'a1': [
              {
                'code': 'text_too_long',
                'path': 'text',
                'params': {'actual': 301, 'max': 280},
                'fix': {'type': 'shorten_text', 'max': 280},
              },
            ],
          },
          notes: [
            {'key': 'ai.repaired_text', 'en': 'One text was shortened to fit.'},
          ],
          inputTokens: 120,
          outputTokens: 80,
        );
      await _pumpComposer(
        tester,
        server,
        location: '/compose/p1',
        size: const Size(400, 3000),
        accounts: [fakeAccount('a1', name: 'Shop')],
        platforms: [fakePlatform()],
        aiPresets: () async => [aiPreset()],
        overrides: aiOverrides(repo),
      );
      await openSheetAndGenerate(tester, confirm: true);
      expect(find.byKey(const ValueKey('composer-ai-result')), findsOneWidget);
      expect(find.text(done), findsOneWidget);
      expect(find.text('Fix these before you publish'), findsOneWidget);
      expect(find.textContaining(violation), findsOneWidget);
      expect(find.text('Shorten the text to 280'), findsOneWidget);
      expect(find.text('One text was shortened to fit.'), findsOneWidget);
      expect(find.text('120 in, 80 out tokens'), findsOneWidget);

      await tester.ensureVisible(find.byKey(const ValueKey('composer-ai-hide-violations')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('composer-ai-hide-violations')));
      await tester.pumpAndSettle();
      expect(find.textContaining(violation), findsNothing);
      expect(find.text('Shorten the text to 280'), findsNothing);
      expect(find.byKey(const ValueKey('composer-ai-hide-violations')), findsNothing);
      expect(find.text(done), findsOneWidget);
      expect(find.text('One text was shortened to fit.'), findsOneWidget);
      expect(find.text('120 in, 80 out tokens'), findsOneWidget);
      expect(find.byKey(const ValueKey('composer-ai-undo')), findsOneWidget);

      await tester.ensureVisible(find.text('Let AI write it'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Let AI write it'));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('dialog-confirm')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('random-prompt')), findsOneWidget);
      expect(find.byKey(const ValueKey('composer-ai-result')), findsNothing);

      await tester.tap(find.text('Write it myself'));
      await tester.pumpAndSettle();
      expect(find.text(done), findsNothing);
      expect(find.text('One text was shortened to fit.'), findsNothing);
      expect(find.text('120 in, 80 out tokens'), findsNothing);
    });

    testWidgets('the result card goes away on a reload', (tester) async {
      final server = _PostsServer()..addPost('p1', text: 'Saved', targets: const ['a1']);
      final repo = FakeAiRepository(providers: [aiOwnerProvider()])
        ..generationResult = aiGenerationResult(text: 'AI first');
      await _pumpComposer(
        tester,
        server,
        location: '/compose/p1',
        size: const Size(400, 3000),
        accounts: [fakeAccount('a1', name: 'Shop')],
        platforms: [fakePlatform()],
        aiPresets: () async => [aiPreset()],
        overrides: aiOverrides(repo),
      );
      await openSheetAndGenerate(tester, confirm: true);
      expect(find.byKey(const ValueKey('composer-ai-result')), findsOneWidget);
      server.conflictNextPatch = true;
      await tester.ensureVisible(find.byKey(const ValueKey('composer-save')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('composer-save')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('composer-ai-result')), findsNothing);
    });

    testWidgets('a view delegate gets no AI controls and no providers request', (tester) async {
      final server = _PostsServer()..addPost('p1', text: 'Saved', targets: const ['a1']);
      final repo = FakeAiRepository(providers: [aiOwnerProvider()]);
      await _pumpComposer(
        tester,
        server,
        location: '/compose/p1?mode=ai',
        workspaces: [delegatedWorkspace('ownerA', name: 'Ada Owner', level: 'view')],
        activeOwner: 'ownerA',
        size: const Size(400, 3000),
        accounts: [fakeAccount('a1', name: 'Shop')],
        platforms: [fakePlatform()],
        aiPresets: () async => [aiPreset()],
        overrides: aiOverrides(repo),
      );
      expect(tester.widget<TextField>(find.byKey(const ValueKey('composer-text'))).enabled, isFalse);
      expect(find.byKey(const ValueKey('composer-ai-draft')), findsNothing);
      expect(find.byKey(const ValueKey('random-prompt')), findsNothing);
      expect(find.text('Let AI write it'), findsNothing);
      expect(repo.listProvidersCalls, isEmpty);
    });

    testWidgets('a generation that answers after a conflict is dropped and the server version stays', (tester) async {
      final server = _PostsServer()..addPost('p1', text: '', targets: const []);
      final repo = FakeAiRepository(providers: [aiOwnerProvider()])
        ..generationResult = aiGenerationResult(text: 'AI first')
        ..generateGate = Completer<void>();
      await _pumpComposer(
        tester,
        server,
        location: '/compose/p1?mode=ai',
        size: const Size(400, 3000),
        accounts: [fakeAccount('a1', name: 'Shop')],
        platforms: [fakePlatform()],
        aiPresets: () async => [aiPreset()],
        overrides: aiOverrides(repo),
      );
      await pickRandomTargets(tester, ['a1']);
      await tester.enterText(find.byKey(const ValueKey('random-prompt')), 'Spring sale');
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('random-generate')));
      await tester.pump();
      server.conflictNextPatch = true;
      await tester.ensureVisible(find.byKey(const ValueKey('composer-save')));
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('composer-save')));
      await tester.pumpAndSettle();
      expect(server.posts['p1']!['text'], 'Theirs');
      repo.generateGate!.complete();
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('composer-ai-result')), findsNothing);
      await tester.tap(find.text('Write it myself'));
      await tester.pumpAndSettle();
      expect(composerText(tester), 'Theirs');
    });

    testWidgets('a sheet left open closes when another post opens, and its draft is dropped', (tester) async {
      final server = _PostsServer()
        ..addPost('p1', text: '', targets: const ['a1'])
        ..addPost('p2', text: 'Second', targets: const ['a1']);
      final repo = FakeAiRepository(providers: [aiOwnerProvider()])
        ..generationResult = aiGenerationResult(text: 'AI first')
        ..generateGate = Completer<void>();
      await _pumpComposer(
        tester,
        server,
        location: '/compose/p1',
        size: const Size(400, 3000),
        accounts: [fakeAccount('a1', name: 'Shop')],
        platforms: [fakePlatform()],
        aiPresets: () async => [aiPreset()],
        overrides: aiOverrides(repo),
      );
      await openSheetAndGenerate(tester);
      expect(repo.generateCalls, hasLength(1));
      GoRouter.of(tester.element(find.byKey(const ValueKey('composer-text')))).go('/compose/p2');
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('ai-sheet-prompt')), findsNothing);
      expect(composerText(tester), 'Second');

      repo.generateGate!.complete();
      await tester.pumpAndSettle();
      expect(composerText(tester), 'Second');
      expect(find.byKey(const ValueKey('composer-ai-result')), findsNothing);
      expect(find.byKey(const ValueKey('dialog-confirm')), findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets('a generation that fails after its sheet closed says why, and holds Publish meanwhile', (tester) async {
      final server = _PostsServer()..addPost('p1', text: 'Saved', targets: const ['a1']);
      final repo = FakeAiRepository(providers: [aiOwnerProvider()])
        ..generateError = const ApiError(408, 'request_timeout')
        ..generateGate = Completer<void>();
      await _pumpComposer(
        tester,
        server,
        location: '/compose/p1',
        size: const Size(400, 3000),
        accounts: [fakeAccount('a1', name: 'Shop')],
        platforms: [fakePlatform()],
        aiPresets: () async => [aiPreset()],
        overrides: aiOverrides(repo),
      );
      await openSheetAndGenerate(tester);
      await tester.tap(find.byKey(const ValueKey('ai-sheet-close')));
      await tester.pumpAndSettle();
      OutlinedButton publish() => tester.widget<OutlinedButton>(find.byKey(const ValueKey('composer-publish')));
      expect(publish().onPressed, isNull);
      expect(find.byType(AiErrorBanner), findsNothing);

      repo.generateGate!.complete();
      await tester.pumpAndSettle();
      expect(find.byType(AiErrorBanner), findsOneWidget);
      expect(publish().onPressed, isNotNull);
      expect(composerText(tester), 'Saved');
    });

    testWidgets('random mode picks targets and media into the first save, and Undo keeps them', (tester) async {
      final server = _PostsServer();
      final repo = FakeAiRepository(providers: [aiOwnerProvider()])
        ..generationResult = aiGenerationResult(text: 'AI first', generationId: 'g1');
      await _pumpComposer(
        tester,
        server,
        location: '/compose/new?mode=ai',
        size: const Size(400, 3000),
        accounts: [fakeAccount('a1', name: 'Shop')],
        platforms: [fakePlatform()],
        aiPresets: () async => [aiPreset()],
        overrides: [
          ...aiOverrides(repo),
          mediaRepositoryProvider.overrideWithValue(
            FakeMediaRepository(items: [fakeMedia('m1', filename: 'photo.jpg')]),
          ),
        ],
      );
      await pickRandomTargets(tester, ['a1']);
      await tester.ensureVisible(find.byKey(const ValueKey('random-add-media')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('random-add-media')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('media-pick-m1')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('media-picker-done')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('random-media-m1')), findsOneWidget);

      await tester.enterText(find.byKey(const ValueKey('random-prompt')), 'Spring sale');
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('random-generate')));
      await tester.pumpAndSettle();
      expect(composerText(tester), 'AI first');

      await tester.ensureVisible(find.byKey(const ValueKey('composer-save')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('composer-save')));
      await tester.pumpAndSettle();
      final create = server.requests.singleWhere((r) => r.method == 'POST' && r.uri.path == '/api/v1/posts');
      final body = Map<String, Object?>.from(create.data as Map);
      expect(body['targets'], ['a1']);
      expect(body['text'], 'AI first');
      expect(body['generation_id'], 'g1');
      final media = (body['media'] as List).cast<Map<String, Object?>>();
      expect(media.single['media_id'], 'm1');
      expect(server.posts['p9']!['text'], 'AI first');

      await tester.ensureVisible(find.byKey(const ValueKey('composer-ai-undo')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('composer-ai-undo')));
      await tester.pumpAndSettle();
      expect(composerText(tester), isEmpty);
      expect(find.byKey(const ValueKey('composer-media-row-m1')), findsOneWidget);
      expect(find.byKey(const ValueKey('composer-target-a1')), findsOneWidget);
    });

    testWidgets('random mode holds Publish and the mode switch while it generates', (tester) async {
      final server = _PostsServer()..addPost('p1', text: '', targets: const ['a1']);
      final repo = FakeAiRepository(providers: [aiOwnerProvider()])
        ..generationResult = aiGenerationResult(text: 'AI first')
        ..generateGate = Completer<void>();
      await _pumpComposer(
        tester,
        server,
        location: '/compose/p1?mode=ai',
        size: const Size(400, 3000),
        accounts: [fakeAccount('a1', name: 'Shop')],
        platforms: [fakePlatform()],
        aiPresets: () async => [aiPreset()],
        overrides: aiOverrides(repo),
      );
      OutlinedButton publish() => tester.widget<OutlinedButton>(find.byKey(const ValueKey('composer-publish')));
      SegmentedButton<bool> modes() => tester.widget<SegmentedButton<bool>>(
        find.ancestor(of: find.text('Write it myself'), matching: find.byType(SegmentedButton<bool>)),
      );
      expect(publish().onPressed, isNotNull);

      await tester.enterText(find.byKey(const ValueKey('random-prompt')), 'Spring sale');
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('random-generate')));
      await tester.pump();
      expect(publish().onPressed, isNull);
      expect(modes().onSelectionChanged, isNull);

      repo.generateGate!.complete();
      await tester.pumpAndSettle();
      expect(composerText(tester), 'AI first');
      expect(publish().onPressed, isNotNull);
      expect(modes().onSelectionChanged, isNotNull);
    });

    testWidgets('a generation started while Publish saves keeps the publish sheet closed', (tester) async {
      final server = _PostsServer()..addPost('p1', text: '', targets: const ['a1']);
      final repo = FakeAiRepository(providers: [aiOwnerProvider()])
        ..generationResult = aiGenerationResult(text: 'AI first')
        ..generateGate = Completer<void>();
      await _pumpComposer(
        tester,
        server,
        location: '/compose/p1',
        size: const Size(400, 3000),
        accounts: [fakeAccount('a1', name: 'Shop')],
        platforms: [fakePlatform()],
        aiPresets: () async => [aiPreset()],
        overrides: aiOverrides(repo),
      );
      await tester.enterText(find.byKey(const ValueKey('composer-link')), 'https://example.com');
      await tester.pump();
      await tester.tap(find.text('Let AI write it'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byKey(const ValueKey('random-prompt')), 'Spring sale');
      await tester.pump();
      server.patchGate = Completer<void>();
      await tester.tap(find.byKey(const ValueKey('composer-publish')));
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('random-generate')));
      await tester.pump();

      server.patchGate!.complete();
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      expect(server.requests.where((r) => r.method == 'PATCH'), hasLength(1));
      expect(find.byType(BottomSheet), findsNothing);

      repo.generateGate!.complete();
      await tester.pumpAndSettle();
      expect(composerText(tester), 'AI first');
    });

    testWidgets('a failed random generation frees Publish and shows its error once', (tester) async {
      final server = _PostsServer()..addPost('p1', text: '', targets: const ['a1']);
      final repo = FakeAiRepository(providers: [aiOwnerProvider()])
        ..generateError = const ApiError(408, 'request_timeout')
        ..generateGate = Completer<void>();
      await _pumpComposer(
        tester,
        server,
        location: '/compose/p1?mode=ai',
        size: const Size(400, 3000),
        accounts: [fakeAccount('a1', name: 'Shop')],
        platforms: [fakePlatform()],
        aiPresets: () async => [aiPreset()],
        overrides: aiOverrides(repo),
      );
      await tester.enterText(find.byKey(const ValueKey('random-prompt')), 'Spring sale');
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('random-generate')));
      await tester.pump();
      OutlinedButton publish() => tester.widget<OutlinedButton>(find.byKey(const ValueKey('composer-publish')));
      expect(publish().onPressed, isNull);

      repo.generateGate!.complete();
      await tester.pumpAndSettle();
      expect(publish().onPressed, isNotNull);
      expect(find.byType(AiErrorBanner), findsOneWidget);
    });

    testWidgets('a random draft for one post never lands on the post opened meanwhile', (tester) async {
      final server = _PostsServer()
        ..addPost('p1', text: '', targets: const ['a1'])
        ..addPost('p2', text: 'Second', targets: const ['a1']);
      final repo = FakeAiRepository(providers: [aiOwnerProvider()])
        ..generationResult = aiGenerationResult(text: 'AI first')
        ..generateGate = Completer<void>();
      await _pumpComposer(
        tester,
        server,
        location: '/compose/p1?mode=ai',
        size: const Size(400, 3000),
        accounts: [fakeAccount('a1', name: 'Shop')],
        platforms: [fakePlatform()],
        aiPresets: () async => [aiPreset()],
        overrides: aiOverrides(repo),
      );
      await tester.enterText(find.byKey(const ValueKey('random-prompt')), 'Spring sale');
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('random-generate')));
      await tester.pump();
      GoRouter.of(tester.element(find.byKey(const ValueKey('random-prompt')))).go('/compose/p2?mode=ai');
      await tester.pumpAndSettle();
      expect(
        tester.widget<OutlinedButton>(find.byKey(const ValueKey('composer-publish'))).onPressed,
        isNotNull,
        reason: 'the other post has no generation running',
      );

      repo.generateGate!.complete();
      await tester.pumpAndSettle();
      await tester.tap(find.text('Write it myself'));
      await tester.pumpAndSettle();
      expect(composerText(tester), 'Second');
      expect(find.byKey(const ValueKey('composer-ai-result')), findsNothing);
      expect(tester.takeException(), isNull);
    });
  });
}
