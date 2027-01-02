import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:postit/data/auth/auth_client.dart';
import 'package:postit/data/auth/not_signed_in.dart';
import 'package:postit/data/auth/session_manager.dart';
import 'package:postit/data/auth/session_store.dart';

import '../../helpers/fakes.dart';

void main() {
  late FakeAuthClient client;
  late MemoryStore store;
  late List<String> revoked;
  var now = DateTime(2030, 1, 1, 12);

  SessionManager manager({Future<void> Function(String)? revoke, Future<void> Function(Duration)? wait}) =>
      SessionManager(
        client: client,
        store: store,
        revoke: revoke ?? (rt) async => revoked.add(rt),
        now: () => now,
        wait: wait ?? (_) async {},
      );

  setUp(() {
    client = FakeAuthClient();
    store = MemoryStore();
    revoked = [];
    now = DateTime(2030, 1, 1, 12);
  });

  test('restore with nothing stored is signed out without a notice', () async {
    final m = manager();
    await m.restore();
    expect(m.state.value, const SessionState.signedOut());
    expect(client.refreshCalls, 0);
  });

  test('restore refreshes the stored token and signs in', () async {
    store.value = const StoredSession(refreshToken: 'stored', idToken: 'id-stored');
    final m = manager();
    await m.restore();
    expect(client.refreshedWith, ['stored']);
    expect(m.state.value, const SessionState.signedIn());
    expect(await m.accessToken(), 'access-refreshed');
  });

  test('restore persists a rotated refresh token', () async {
    store.value = const StoredSession(refreshToken: 'old');
    client.onRefresh = (_) async => tokens('r', refreshToken: 'rotated');
    await manager().restore();
    expect(store.value?.refreshToken, 'rotated');
  });

  test('a refresh during the session persists the rotated refresh token', () async {
    final m = manager();
    await m.restore();
    await m.signIn();
    client.onRefresh = (_) async => tokens('mid', refreshToken: 'rotated-mid');
    await m.refresh();
    expect(store.value?.refreshToken, 'rotated-mid');
    expect(client.refreshedWith.last, isNot('rotated-mid'));
  });

  test('a refresh without a new refresh token keeps the old one', () async {
    store.value = const StoredSession(refreshToken: 'old');
    client.onRefresh = (_) async => tokens('r', noRefresh: true);
    await manager().restore();
    expect(store.value?.refreshToken, 'old');
  });

  test('restore that fails to refresh is signed out silently and clears the store', () async {
    store.value = const StoredSession(refreshToken: 'revoked');
    client.onRefresh = (_) async => throw const AuthFailed('invalid_grant');
    final m = manager();
    await m.restore();
    expect(m.state.value, const SessionState.signedOut());
    expect(store.value, isNull);
  });

  test('restore that cannot reach the provider keeps the stored session and fails', () async {
    store.value = const StoredSession(refreshToken: 'stored', idToken: 'id-stored');
    client.onRefresh = (_) async => throw const AuthUnavailable();
    final m = manager();
    await expectLater(m.restore(), throwsA(isA<AuthUnavailable>()));
    expect(store.value?.refreshToken, 'stored');
    // A retry (the error screen rebuilds the manager) restores normally.
    client.onRefresh = (_) async => tokens('later');
    final again = manager();
    await again.restore();
    expect(again.state.value, const SessionState.signedIn());
  });

  test('unreadable store means signed out', () async {
    store.failReads = true;
    final m = manager();
    await m.restore();
    expect(m.state.value.status, SessionStatus.signedOut);
  });

  test('an unreadable store keeps the session it holds for the next launch', () async {
    // A transient Keystore error must not destroy a refresh token that may still be valid.
    store.value = const StoredSession(refreshToken: 'kept');
    store.failReads = true;
    final m = manager();
    await m.restore();
    expect(m.state.value.status, SessionStatus.signedOut);
    expect(store.value?.refreshToken, 'kept');
  });

  test('sign-in stores the refresh token and signs in', () async {
    final m = manager();
    await m.restore();
    await m.signIn();
    expect(m.state.value, const SessionState.signedIn());
    expect(store.value?.refreshToken, 'refresh-signin');
    expect(store.value?.idToken, 'id-signin');
  });

  test('canceled sign-in stays signed out', () async {
    client.onSignIn = () async => throw const AuthCanceled();
    final m = manager();
    await m.restore();
    await expectLater(m.signIn(), throwsA(isA<AuthCanceled>()));
    expect(m.state.value, const SessionState.signedOut());
  });

  test('concurrent refreshes share one call', () async {
    final m = manager();
    await m.signIn();
    final gate = Completer<TokenSet>();
    client.onRefresh = (_) => gate.future;
    final all = Future.wait([m.refresh(), m.refresh(), m.refresh()]);
    gate.complete(tokens('shared'));
    expect(await all, ['access-shared', 'access-shared', 'access-shared']);
    expect(client.refreshCalls, 1);
  });

  test('the access token is refreshed within 60 seconds of expiry', () async {
    client.onSignIn = () async => tokens('a', expiresAt: now.add(const Duration(seconds: 30)));
    final m = manager();
    await m.signIn();
    expect(await m.accessToken(), 'access-refreshed');
    expect(client.refreshCalls, 1);
  });

  test('a fresh access token is used as is', () async {
    client.onSignIn = () async => tokens('a', expiresAt: now.add(const Duration(minutes: 10)));
    final m = manager();
    await m.signIn();
    expect(await m.accessToken(), 'access-a');
    expect(client.refreshCalls, 0);
  });

  test('a failed refresh expires the session with a notice', () async {
    final m = manager();
    await m.signIn();
    client.onRefresh = (_) async => throw const AuthFailed('invalid_grant');
    await expectLater(m.refresh(), throwsA(isA<NotSignedIn>()));
    expect(m.state.value, const SessionState.signedOut(sessionExpiredNotice));
    expect(store.value, isNull);
  });

  test('a refresh that cannot reach the provider keeps the session', () async {
    final m = manager();
    await m.signIn();
    client.onRefresh = (_) async => throw const AuthUnavailable();
    await expectLater(m.refresh(), throwsA(isA<AuthUnavailable>()));
    expect(m.state.value, const SessionState.signedIn());
    expect(store.value?.refreshToken, 'refresh-signin');
    client.onRefresh = (_) async => tokens('back');
    expect(await m.refresh(), 'access-back');
  });

  test('signing out during a refresh does not bring the session back', () async {
    final m = manager();
    await m.signIn();
    final gate = Completer<TokenSet>();
    client.onRefresh = (_) => gate.future;
    final inFlight = m.refresh();
    await Future<void>.delayed(Duration.zero); // the refresh is now waiting on the provider
    await m.signOut();
    gate.complete(tokens('late', refreshToken: 'late-refresh'));
    await expectLater(inFlight, throwsA(isA<NotSignedIn>()));
    expect(m.state.value, const SessionState.signedOut());
    expect(store.value, isNull);
    await expectLater(m.accessToken(), throwsA(isA<NotSignedIn>()));
  });

  test('a session saved while signing out is cleared again', () async {
    final writing = Completer<void>();
    final slow = _SlowStore(writing.future);
    final m = SessionManager(client: client, store: slow, revoke: (_) async {}, now: () => now, wait: (_) async {});
    final signingIn = m.signIn();
    await Future<void>.delayed(Duration.zero); // signIn is now blocked in the store write
    await m.signOut();
    writing.complete();
    await expectLater(signingIn, throwsA(isA<NotSignedIn>()));
    expect(slow.value, isNull);
    expect(m.state.value, const SessionState.signedOut());
  });

  test('accessToken without a session throws NotSignedIn', () async {
    final m = manager();
    await m.restore();
    await expectLater(m.accessToken(), throwsA(isA<NotSignedIn>()));
  });

  test('sign-out revokes, ends the session and clears', () async {
    final m = manager();
    await m.signIn();
    await m.signOut();
    expect(revoked, ['refresh-signin']);
    expect(client.endedSessions, ['id-signin']);
    expect(store.value, isNull);
    expect(m.state.value, const SessionState.signedOut());
  });

  group('sharing the refresh token with the background run', () {
    test('a token rotated in the store by a background run is used by the next refresh', () async {
      final m = manager();
      await m.signIn();
      store.value = const StoredSession(refreshToken: 'rotated-by-background', idToken: 'id-background');
      client.onRefresh = (rt) async => tokens('next', refreshToken: 'rotated-again');

      expect(await m.refresh(), 'access-next');
      expect(client.refreshedWith, ['rotated-by-background']);
      expect(store.value?.refreshToken, 'rotated-again');
    });

    test('an empty store falls back to the refresh token in memory', () async {
      final m = manager();
      await m.signIn();
      store.value = null;
      client.onRefresh = (rt) async => tokens('memory');

      expect(await m.refresh(), 'access-memory');
      expect(client.refreshedWith, ['refresh-signin']);
    });

    test('an unreadable store falls back to the refresh token in memory', () async {
      final m = manager();
      await m.signIn();
      store.failReads = true;
      client.onRefresh = (rt) async => tokens('memory');

      expect(await m.refresh(), 'access-memory');
      expect(client.refreshedWith, ['refresh-signin']);
      expect(m.state.value, const SessionState.signedIn());
    });

    test('a rejected refresh finds the new token in the store at once and keeps the session', () async {
      final m = manager();
      await m.signIn();
      client.onRefresh = (rt) async {
        if (rt == 'refresh-signin') {
          // The background run saved its rotation just before the provider answered.
          store.value = const StoredSession(refreshToken: 'background-token', idToken: 'id-background');
          throw const AuthFailed('invalid_grant');
        }
        return tokens('after-race', refreshToken: 'rotated-after');
      };

      expect(await m.refresh(), 'access-after-race');
      expect(client.refreshedWith, ['refresh-signin', 'background-token']);
      expect(m.state.value, const SessionState.signedIn());
      expect(store.value?.refreshToken, 'rotated-after');
    });

    test('a rejected refresh finds a token written during the re-reads and keeps the session', () async {
      var waits = 0;
      final m = manager(
        wait: (_) async {
          waits++;
          if (waits == 2) store.value = const StoredSession(refreshToken: 'background-token');
        },
      );
      await m.signIn();
      client.onRefresh = (rt) async {
        if (rt == 'refresh-signin') throw const AuthFailed('invalid_grant');
        return tokens('after-wait', refreshToken: 'rotated-after');
      };

      expect(await m.refresh(), 'access-after-wait');
      expect(waits, 2);
      expect(client.refreshedWith, ['refresh-signin', 'background-token']);
      expect(m.state.value, const SessionState.signedIn());
      expect(store.value?.refreshToken, 'rotated-after');
    });

    test('a rejected refresh with nothing newer in the store still expires the session', () async {
      final m = manager();
      await m.signIn();
      client.onRefresh = (_) async => throw const AuthFailed('invalid_grant');

      await expectLater(m.refresh(), throwsA(isA<NotSignedIn>()));
      expect(client.refreshedWith, ['refresh-signin']);
      expect(m.state.value, const SessionState.signedOut(sessionExpiredNotice));
      expect(store.value, isNull);
    });

    test('restore survives the same rotation race', () async {
      store.value = const StoredSession(refreshToken: 'stale', idToken: 'id-stale');
      var waits = 0;
      final m = manager(
        wait: (_) async {
          waits++;
          if (waits == 1) store.value = const StoredSession(refreshToken: 'fresh', idToken: 'id-fresh');
        },
      );
      client.onRefresh = (rt) async {
        if (rt == 'stale') throw const AuthFailed('invalid_grant');
        return tokens('restored', refreshToken: 'fresh-next');
      };

      await m.restore();
      expect(waits, 1);
      expect(client.refreshedWith, ['stale', 'fresh']);
      expect(m.state.value, const SessionState.signedIn());
      expect(store.value?.refreshToken, 'fresh-next');
    });

    test('a sign-out during the re-reads stays signed out', () async {
      late SessionManager m;
      m = manager(
        wait: (_) async {
          store.value = const StoredSession(refreshToken: 'background-token');
          await m.signOut();
        },
      );
      await m.signIn();
      client.onRefresh = (_) async => throw const AuthFailed('invalid_grant');

      await expectLater(m.refresh(), throwsA(isA<NotSignedIn>()));
      expect(m.state.value, const SessionState.signedOut());
      expect(store.value, isNull);
      expect(client.refreshedWith, ['refresh-signin']);
      expect(revoked, ['background-token']);
    });

    test('sign-out revokes the token the store holds', () async {
      final m = manager();
      await m.signIn();
      store.value = const StoredSession(refreshToken: 'background-current', idToken: 'id-background');

      await m.signOut();
      expect(revoked, ['background-current']);
      expect(client.endedSessions, ['id-background']);
      expect(store.value, isNull);
    });
  });

  test('sign-out clears even when revocation fails and the browser step is canceled', () async {
    final m = manager(revoke: (_) async => throw StateError('offline'));
    client.onEndSession = (_) async => throw const AuthCanceled();
    await m.signIn();
    await m.signOut();
    expect(store.value, isNull);
    expect(m.state.value, const SessionState.signedOut());
    await expectLater(m.accessToken(), throwsA(isA<NotSignedIn>()));
  });

  test('sign-out clears local state before the remote steps finish', () async {
    final gate = Completer<void>();
    final m = manager(revoke: (_) => gate.future);
    await m.signIn();
    final done = m.signOut();
    await Future<void>.delayed(Duration.zero);
    // The revoke is still pending: a killed process now must not find a usable session.
    expect(store.value, isNull);
    expect(m.state.value, const SessionState.signedOut());
    gate.complete();
    await done;
    expect(revoked, isEmpty);
    expect(client.endedSessions, ['id-signin']);
  });

  test('a sign-in asked for during a sign-out waits until the provider session has ended', () async {
    final revoking = Completer<void>();
    final ending = Completer<void>();
    final m = manager(revoke: (_) => revoking.future);
    await m.signIn();
    client.onEndSession = (_) => ending.future;
    final signingOut = m.signOut();
    await Future<void>.delayed(Duration.zero);
    // A second sign-out has nothing left to end, and must not let the sign-in through early.
    final again = m.signOut();
    final signingIn = m.signIn();
    await Future<void>.delayed(Duration.zero);
    expect(client.signInCalls, 1);

    revoking.complete();
    await Future<void>.delayed(Duration.zero);
    expect(client.endedSessions, ['id-signin']);
    expect(client.signInCalls, 1);

    ending.complete();
    await Future.wait([signingOut, again, signingIn]);
    expect(client.signInCalls, 2);
    expect(m.state.value, const SessionState.signedIn());
  });

  test('a sign-out whose browser step fails still lets the waiting sign-in through', () async {
    final ending = Completer<void>();
    final m = manager();
    await m.signIn();
    client.onEndSession = (_) => ending.future;
    final signingOut = m.signOut();
    final signingIn = m.signIn();
    await Future<void>.delayed(Duration.zero);
    ending.completeError(const AuthCanceled());
    await Future.wait([signingOut, signingIn]);
    expect(m.state.value, const SessionState.signedIn());
  });
}

/// A store whose writes wait for [_gate], to hold a save open while the user signs out.
class _SlowStore extends MemoryStore {
  _SlowStore(this._gate);
  final Future<void> _gate;

  @override
  Future<void> write(StoredSession session) async {
    await _gate;
    value = session;
  }
}
