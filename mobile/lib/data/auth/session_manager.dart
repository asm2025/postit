import 'package:flutter/foundation.dart';
import 'package:postit/data/auth/auth_client.dart';
import 'package:postit/data/auth/not_signed_in.dart';
import 'package:postit/data/auth/session_store.dart';

enum SessionStatus { loading, signedOut, signedIn }

/// Where the session stands; [notice] explains a sign-out the user did not ask for.
@immutable
class SessionState {
  const SessionState._(this.status, [this.notice]);
  const SessionState.loading() : this._(SessionStatus.loading);
  const SessionState.signedOut([String? notice]) : this._(SessionStatus.signedOut, notice);
  const SessionState.signedIn() : this._(SessionStatus.signedIn);

  final SessionStatus status;
  final String? notice;

  @override
  bool operator ==(Object other) => other is SessionState && other.status == status && other.notice == notice;

  @override
  int get hashCode => Object.hash(status, notice);

  @override
  String toString() => 'SessionState($status, $notice)';
}

const sessionExpiredNotice = 'Your session expired. Sign in again.';

typedef RevokeToken = Future<void> Function(String refreshToken);
typedef SessionRetryWait = Future<void> Function(Duration duration);

/// Owns the tokens: the access token in memory, the refresh and ID tokens in [SessionStore].
/// The background unread poll refreshes with the same rotating refresh token in its own isolate,
/// so the store, not memory, is authoritative when the two may have raced.
class SessionManager {
  SessionManager({
    required this._client,
    required this._store,
    required this._revoke,
    this._now = DateTime.now,
    SessionRetryWait? wait,
  }) : _wait = wait ?? _sleep;

  static Future<void> _sleep(Duration duration) => Future<void>.delayed(duration);

  final AuthClient _client;
  final SessionStore _store;
  final RevokeToken _revoke;
  final DateTime Function() _now;
  final SessionRetryWait _wait;

  final ValueNotifier<SessionState> state = ValueNotifier(const SessionState.loading());

  /// Refresh this long before expiry, so a request never leaves with a dying token.
  static const refreshMargin = Duration(seconds: 60);

  /// How long a rejected refresh waits between store re-reads, so a background run that rotated
  /// the token has time to save it. The three waits add up to 2 seconds.
  static const refreshRetryDelays = [
    Duration(milliseconds: 500),
    Duration(milliseconds: 500),
    Duration(milliseconds: 1000),
  ];

  String? _accessToken;
  DateTime? _expiresAt;
  String? _refreshToken;
  String? _idToken;
  Future<String>? _refreshing;

  /// The latest sign-out, its remote steps included. It never fails.
  Future<void>? _signingOut;

  /// Bumped by every wipe. A sign-in or refresh that started under an older generation
  /// finished after a sign-out, so its tokens are discarded instead of reviving the session.
  int _generation = 0;

  /// Resumes a stored session, or settles on signed out without a notice. Throws
  /// [AuthUnavailable], keeping the stored session, when the provider cannot be reached.
  Future<void> restore() async {
    final generation = _generation;
    final StoredSession? stored;
    try {
      stored = await _store.read();
    } on Object {
      // A Keystore error may be transient: sign out for now, but leave the stored session
      // for the next launch instead of destroying a refresh token that may still be valid.
      state.value = const SessionState.signedOut();
      return;
    }
    if (generation != _generation) return;
    if (stored == null) {
      await _wipe();
      state.value = const SessionState.signedOut();
      return;
    }
    _refreshToken = stored.refreshToken;
    _idToken = stored.idToken;
    try {
      final next = await _refreshWithRotation(
        generation,
        stored.refreshToken,
        onUsed: (used) {
          if (generation == _generation) _refreshToken = used;
        },
      );
      if (generation != _generation) return;
      await _apply(next);
    } on _RefreshRejected {
      if (generation != _generation) return;
      await _wipe();
      state.value = const SessionState.signedOut();
    } on AuthUnavailable {
      if (generation == _generation) {
        _refreshToken = null;
        _idToken = null;
      }
      rethrow;
    } on NotSignedIn {
      // A sign-out during the restore wins.
    }
  }

  /// Opens the browser sign-in. Throws [AuthCanceled], [AuthFailed], or [AuthUnavailable],
  /// or [NotSignedIn] if a sign-out raced it.
  ///
  /// Waits for a sign-out that is still ending the provider's session. The two share one browser
  /// slot: a sign-in that got in first would leave that session alive, and the next sign-in would
  /// return the same user without asking for a password.
  Future<void> signIn() async {
    await _signingOut;
    await _apply(await _client.signIn());
  }

  /// A usable access token, refreshed first when it is close to expiry.
  Future<String> accessToken() async {
    final token = _accessToken;
    final expiresAt = _expiresAt;
    if (token == null || expiresAt == null) throw const NotSignedIn();
    if (!_now().isBefore(expiresAt.subtract(refreshMargin))) return refresh();
    return token;
  }

  /// One refresh shared by every caller. A rejection expires the session and throws
  /// [NotSignedIn]; an unreachable provider throws [AuthUnavailable] and keeps the session.
  Future<String> refresh() => _refreshing ??= _refreshOnce().whenComplete(() => _refreshing = null);

  Future<String> _refreshOnce() async {
    final generation = _generation;
    final stored = await _readStored();
    if (generation != _generation) throw const NotSignedIn();
    var refreshToken = _refreshToken;
    final storedToken = stored?.refreshToken;
    if (storedToken != null && storedToken != refreshToken) {
      refreshToken = storedToken;
      _idToken = stored?.idToken ?? _idToken;
    }
    if (refreshToken == null) {
      if (generation == _generation) await expire();
      throw const NotSignedIn();
    }
    final TokenSet next;
    try {
      next = await _refreshWithRotation(
        generation,
        refreshToken,
        onUsed: (used) {
          if (generation == _generation) _refreshToken = used;
        },
      );
    } on _RefreshRejected {
      // Only expire the session this refresh belonged to, never a newer one.
      if (generation == _generation) await expire();
      throw const NotSignedIn();
    }
    if (generation != _generation) throw const NotSignedIn();
    await _apply(next);
    return next.accessToken;
  }

  /// Refreshes with [refreshToken]. When the provider rejects it, re-reads the store at once and
  /// then after each of [refreshRetryDelays] for a token another run rotated in, and refreshes
  /// once with any other token it finds. A provider rejection after that throws
  /// [_RefreshRejected]; a sign-out during the waits throws [NotSignedIn].
  Future<TokenSet> _refreshWithRotation(
    int generation,
    String refreshToken, {
    void Function(String used)? onUsed,
  }) async {
    if (generation != _generation) throw const NotSignedIn();
    var token = refreshToken;
    final tried = <String>{refreshToken};
    var retried = 0;
    while (true) {
      try {
        final next = await _client.refresh(token);
        onUsed?.call(token);
        return next;
      } on AuthUnavailable {
        rethrow;
      } on Object {
        // Rejected: the store may already hold (or soon hold) a token rotated elsewhere.
      }
      var next = await _newerStoredToken(generation, tried);
      while (next == null && retried < refreshRetryDelays.length) {
        await _wait(refreshRetryDelays[retried]);
        retried++;
        if (generation != _generation) throw const NotSignedIn();
        next = await _newerStoredToken(generation, tried);
      }
      if (next == null) throw const _RefreshRejected();
      tried.add(next);
      token = next;
    }
  }

  Future<String?> _newerStoredToken(int generation, Set<String> tried) async {
    final stored = await _readStored();
    if (generation != _generation) throw const NotSignedIn();
    final candidate = stored?.refreshToken;
    return candidate != null && !tried.contains(candidate) ? candidate : null;
  }

  Future<StoredSession?> _readStored() async {
    try {
      return await _store.read();
    } on Object {
      // An unreadable store falls back to the token held in memory.
      return null;
    }
  }

  /// Ends the session locally with the "expired" notice.
  Future<void> expire() async {
    if (state.value.status == SessionStatus.signedOut) return;
    await _wipe();
    state.value = const SessionState.signedOut(sessionExpiredNotice);
  }

  /// Ends the session locally first, then revokes the refresh token and ends the IdP session.
  /// Clearing first means a process killed during the browser step, or a refresh that finishes
  /// meanwhile, can never bring the session back; the remote steps are best effort.
  Future<void> signOut() => _signingOut = Future.wait([?_signingOut, _endSession()]);

  Future<void> _endSession() async {
    _generation++;
    final memoryRefresh = _refreshToken;
    final memoryId = _idToken;
    _clearMemory();
    var refreshToken = memoryRefresh;
    var idToken = memoryId;
    try {
      // The store may hold a token the background run rotated in since the last refresh.
      final stored = await _store.read();
      if (stored != null) {
        refreshToken = stored.refreshToken;
        idToken = stored.idToken ?? idToken;
      }
    } on Object {
      // Fall back to the tokens held in memory.
    }
    try {
      await _store.clear();
    } on Object {
      // Nothing more to do.
    }
    state.value = const SessionState.signedOut();
    try {
      if (refreshToken != null) await _revoke(refreshToken);
    } on Object {
      // Best effort: the refresh token still expires at the IdP.
    }
    try {
      if (idToken != null) await _client.endSession(idToken);
    } on Object {
      // Canceled or unreachable: the local sign-out already happened.
    }
  }

  /// Saves [tokens] and signs in, unless a sign-out happened meanwhile: then the save is
  /// undone and [NotSignedIn] is thrown.
  Future<void> _apply(TokenSet tokens) async {
    final generation = _generation;
    final refreshToken = tokens.refreshToken ?? _refreshToken;
    final idToken = tokens.idToken ?? _idToken;
    if (refreshToken != null) {
      try {
        await _store.write(StoredSession(refreshToken: refreshToken, idToken: idToken));
      } on Object {
        // Storage unavailable: the session lasts until the app closes.
      }
    }
    if (generation != _generation) {
      try {
        await _store.clear();
      } on Object {
        // Nothing more to do.
      }
      throw const NotSignedIn();
    }
    _accessToken = tokens.accessToken;
    _expiresAt = tokens.expiresAt;
    _refreshToken = refreshToken;
    _idToken = idToken;
    state.value = const SessionState.signedIn();
  }

  void _clearMemory() {
    _accessToken = null;
    _expiresAt = null;
    _refreshToken = null;
    _idToken = null;
  }

  Future<void> _wipe() async {
    _generation++;
    _clearMemory();
    try {
      await _store.clear();
    } on Object {
      // Nothing more to do; the next restore reads nothing usable either way.
    }
  }

  void dispose() => state.dispose();
}

/// The provider rejected every refresh token this run tried.
class _RefreshRejected implements Exception {
  const _RefreshRejected();
}
