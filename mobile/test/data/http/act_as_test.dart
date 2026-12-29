import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:postit/data/auth/auth_client.dart';
import 'package:postit/data/auth/session_manager.dart';
import 'package:postit/data/http/act_as.dart';
import 'package:postit/data/http/auth_interceptor.dart';
import 'package:postit/data/http/dio_factory.dart';

import '../../helpers/fakes.dart';
import '../../helpers/scripted_adapter.dart';

Future<SessionManager> signedIn() async {
  final session = SessionManager(client: FakeAuthClient(), store: MemoryStore(), revoke: (_) async {});
  await session.signIn();
  return session;
}

void main() {
  group('needsActAs', () {
    const table = <String, bool>{
      '/api/v1/accounts': true,
      '/api/v1/media': true,
      '/api/v1/media/uploads/x': true,
      '/api/v1/posts': true,
      '/api/v1/delegations': true,
      '/api/v1/target-groups': true,
      '/api/v1/ai/generate': true,
      '/api/v1/ai/providers': true,
      '/api/v1/me': false,
      '/api/v1/me/workspaces': false,
      '/api/v1/notifications': false,
      '/api/v1/notifications/unread-count': false,
      '/api/v1/push': false,
      '/api/v1/push/vapid-public-key': false,
      '/api/v1/users': false,
      '/api/v1/users/x': false,
      '/api/v1/users/lookup?email=a': false,
      '/api/v1/admin': false,
      '/api/v1/admin/platforms': false,
      '/api/v1/auth': false,
      '/api/v1/auth/config': false,
      '/api/v1/platforms': false,
      '/api/v1/platforms/x/icon': false,
      '/api/v1/delegations/received': false,
      '/api/v1/delegations/received/x': false,
      '/api/v1/ai/presets': false,
      '/api/v1/meta': true,
      '/api/v1/usersettings': true,
      '/config.json': false,
    };

    for (final MapEntry(key: path, value: expected) in table.entries) {
      test('$path -> $expected', () {
        expect(needsActAs(Uri.parse('https://api.test$path')), expected);
      });
    }
  });

  group('against backend/openapi.json', () {
    late Map<String, Object?> spec;

    setUpAll(() {
      spec = jsonDecode(File('../backend/openapi.json').readAsStringSync()) as Map<String, Object?>;
    });

    const methods = ['get', 'post', 'put', 'patch', 'delete'];
    const workspaceIndependent = [r'^/api/v1/platforms(/|$)', r'^/api/v1/ai/presets$'];

    List<({String method, String path, String description})> operations() {
      final paths = spec['paths'] as Map<String, Object?>;
      return [
        for (final MapEntry(key: path, value: methodsMap) in paths.entries)
          for (final method in methods)
            if ((methodsMap as Map<String, Object?>)[method] case final Map<String, Object?> op)
              (
                method: method.toUpperCase(),
                path: path,
                description:
                    (((op['responses'] as Map<String, Object?>?)?['403'] as Map<String, Object?>?)?['description']
                        as String?) ??
                    '',
              ),
      ];
    }

    Uri urlFor(String path) => Uri.parse('https://api.test${path.replaceAll(RegExp(r'\{[^}]+\}'), 'x')}');

    test('never sends the header to a route that refuses it', () {
      final wrong = operations().where((op) {
        final text = op.description;
        final refuses = text.contains('does not accept it') || text.contains('`owner_only` (`X-Postit-Act-As` sent');
        return refuses && needsActAs(urlFor(op.path));
      });
      expect(wrong.map((op) => '${op.method} ${op.path}'), isEmpty);
    });

    test('always sends the header to a workspace route', () {
      final wrong = operations().where((op) {
        final text = op.description;
        return text.contains('delegation_invalid') &&
            !workspaceIndependent.any((pattern) => RegExp(pattern).hasMatch(op.path)) &&
            !needsActAs(urlFor(op.path));
      });
      expect(wrong.map((op) => '${op.method} ${op.path}'), isEmpty);
    });
  });

  group('ActAsInterceptor', () {
    Dio dioWith(
      ScriptedAdapter adapter,
      SessionManager session, {
      required String? Function() owner,
      void Function()? onDelegationInvalid,
    }) {
      final dio = createDio(Uri.parse('https://api.test'))..httpClientAdapter = adapter;
      dio.interceptors
        ..add(ActAsInterceptor(owner: owner, onDelegationInvalid: onDelegationInvalid ?? () {}))
        ..add(AuthInterceptor(session, dio));
      return dio;
    }

    test('a request started in A whose token refresh finishes after a switch to B goes out as A', () async {
      final gate = Completer<TokenSet>();
      final client = FakeAuthClient();
      client.onSignIn = () async => tokens('first', expiresAt: DateTime(2030, 1, 1, 12, 0, 30));
      client.onRefresh = (_) => gate.future;
      final session = SessionManager(
        client: client,
        store: MemoryStore(),
        revoke: (_) async {},
        now: () => DateTime(2030, 1, 1, 12),
      );
      await session.signIn();
      var owner = 'A';
      final adapter = ScriptedAdapter((o) async => ScriptedAdapter.json(200, {'ok': true}));
      final dio = dioWith(adapter, session, owner: () => owner);

      final request = dio.get<Object?>('/api/v1/accounts');
      while (client.refreshedWith.isEmpty) {
        await Future<void>.delayed(Duration.zero);
      }
      owner = 'B';
      gate.complete(tokens('refreshed'));
      await request;

      expect(adapter.requests.single.headers['X-Postit-Act-As'], 'A');
    });

    test('a 401 retry after a switch to B still goes out as A', () async {
      final gate = Completer<TokenSet>();
      final client = FakeAuthClient()..onRefresh = (_) => gate.future;
      final session = SessionManager(client: client, store: MemoryStore(), revoke: (_) async {});
      await session.signIn();
      var owner = 'A';
      final adapter = ScriptedAdapter(
        (o) async => o.headers['Authorization'] == 'Bearer access-signin'
            ? ScriptedAdapter.json(401, {'code': 'unauthenticated'})
            : ScriptedAdapter.json(200, {'ok': true}),
      );
      final dio = dioWith(adapter, session, owner: () => owner);

      final request = dio.get<Object?>('/api/v1/accounts');
      while (client.refreshedWith.isEmpty) {
        await Future<void>.delayed(Duration.zero);
      }
      owner = 'B';
      gate.complete(tokens('refreshed'));
      await request;

      expect(adapter.requests, hasLength(2));
      expect(adapter.requests.map((r) => r.headers['X-Postit-Act-As']), ['A', 'A']);
    });

    test('a request started in the own workspace retries with no header after a switch to B', () async {
      final gate = Completer<TokenSet>();
      final client = FakeAuthClient()..onRefresh = (_) => gate.future;
      final session = SessionManager(client: client, store: MemoryStore(), revoke: (_) async {});
      await session.signIn();
      String? owner;
      final adapter = ScriptedAdapter(
        (o) async => o.headers['Authorization'] == 'Bearer access-signin'
            ? ScriptedAdapter.json(401, {'code': 'unauthenticated'})
            : ScriptedAdapter.json(200, {'ok': true}),
      );
      final dio = dioWith(adapter, session, owner: () => owner);

      final request = dio.get<Object?>('/api/v1/accounts');
      while (client.refreshedWith.isEmpty) {
        await Future<void>.delayed(Duration.zero);
      }
      owner = 'B';
      gate.complete(tokens('refreshed'));
      await request;

      expect(adapter.requests, hasLength(2));
      expect(adapter.requests.last.headers.containsKey('X-Postit-Act-As'), isFalse);
    });

    test('a late delegation_invalid from A does not leave B', () async {
      final session = await signedIn();
      var owner = 'A';
      var invalidCalls = 0;
      final adapter = ScriptedAdapter((o) async {
        owner = 'B';
        return ScriptedAdapter.json(403, {'code': 'delegation_invalid'});
      });
      final dio = dioWith(adapter, session, owner: () => owner, onDelegationInvalid: () => invalidCalls++);

      await expectLater(dio.get<Object?>('/api/v1/accounts'), throwsA(isA<DioException>()));
      expect(invalidCalls, 0);
    });

    test('a delegation_invalid while A is still active reports it', () async {
      final session = await signedIn();
      var invalidCalls = 0;
      final adapter = ScriptedAdapter((o) async => ScriptedAdapter.json(403, {'code': 'delegation_invalid'}));
      final dio = dioWith(adapter, session, owner: () => 'A', onDelegationInvalid: () => invalidCalls++);

      await expectLater(dio.get<Object?>('/api/v1/accounts'), throwsA(isA<DioException>()));
      expect(invalidCalls, 1);
      expect(adapter.requests.single.headers['X-Postit-Act-As'], 'A');
    });

    test('a pinned request ignores the active workspace', () async {
      final session = await signedIn();
      final adapter = ScriptedAdapter((o) async => ScriptedAdapter.json(200, {'ok': true}));
      final dio = dioWith(adapter, session, owner: () => 'B');

      await dio.get<Object?>('/api/v1/media/m-1', options: Options(extra: pinnedWorkspace('A')));
      expect(adapter.requests.last.headers['X-Postit-Act-As'], 'A');

      // Pinned to the user's own workspace, even while B is active: no header.
      await dio.get<Object?>('/api/v1/media/m-1', options: Options(extra: pinnedWorkspace(null)));
      expect(adapter.requests.last.headers.containsKey('X-Postit-Act-As'), isFalse);
    });

    test('a late delegation_invalid on a pinned request of the active workspace still reports it', () async {
      final session = await signedIn();
      var invalidCalls = 0;
      final adapter = ScriptedAdapter((o) async => ScriptedAdapter.json(403, {'code': 'delegation_invalid'}));
      final dio = dioWith(adapter, session, owner: () => 'A', onDelegationInvalid: () => invalidCalls++);

      await expectLater(
        dio.get<Object?>('/api/v1/media/m-1', options: Options(extra: pinnedWorkspace('A'))),
        throwsA(isA<DioException>()),
      );
      expect(invalidCalls, 1);
    });
  });

  test('needsActAs also matches a server that lives under a path', () {
    expect(needsActAs(Uri.parse('https://host.test/base/api/v1/target-groups')), isTrue);
    expect(needsActAs(Uri.parse('https://host.test/base/api/v1/me')), isFalse);
    expect(needsActAs(Uri.parse('https://host.test/base/api/v1/delegations/received')), isFalse);
  });
}
