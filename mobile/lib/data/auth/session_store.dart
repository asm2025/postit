import 'package:flutter_secure_storage/flutter_secure_storage.dart';

/// What survives an app restart: never the access token.
class StoredSession {
  const StoredSession({required this.refreshToken, this.idToken});
  final String refreshToken;
  final String? idToken;
}

abstract interface class SessionStore {
  Future<StoredSession?> read();
  Future<void> write(StoredSession session);
  Future<void> clear();
}

/// Keystore (Android) or Keychain (iOS).
class SecureSessionStore implements SessionStore {
  SecureSessionStore([this._storage = const FlutterSecureStorage()]);

  final FlutterSecureStorage _storage;
  static const _refreshKey = 'postit.refresh_token';
  static const _idKey = 'postit.id_token';

  /// Readable after the first unlock following a reboot, which covers the locked phone when iOS
  /// runs most background refreshes. The default (`unlocked`) is refused while the phone is
  /// locked. Earlier items need no migration: the plugin finds them at their old level while the
  /// phone is unlocked, and every app start saves the refreshed session at this one.
  static const _iOptions = IOSOptions(accessibility: KeychainAccessibility.first_unlock);

  @override
  Future<StoredSession?> read() async {
    final refresh = await _storage.read(key: _refreshKey, iOptions: _iOptions);
    if (refresh == null) return null;
    return StoredSession(
      refreshToken: refresh,
      idToken: await _storage.read(key: _idKey, iOptions: _iOptions),
    );
  }

  @override
  Future<void> write(StoredSession session) async {
    await _storage.write(key: _refreshKey, value: session.refreshToken, iOptions: _iOptions);
    final id = session.idToken;
    if (id == null) {
      await _storage.delete(key: _idKey, iOptions: _iOptions);
    } else {
      await _storage.write(key: _idKey, value: id, iOptions: _iOptions);
    }
  }

  @override
  Future<void> clear() async {
    await _storage.delete(key: _refreshKey, iOptions: _iOptions);
    await _storage.delete(key: _idKey, iOptions: _iOptions);
  }
}
