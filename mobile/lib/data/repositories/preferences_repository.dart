import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Device-local preferences. Every read and write tolerates storage being unavailable.
class PreferencesRepository {
  PreferencesRepository(this._prefs);

  final SharedPreferences? _prefs;

  /// The address picked since the app started, kept for when storage did not take it.
  String? _pickedServerUrl;
  static const _themeKey = 'postit.theme';
  static const _localeKey = 'postit.locale';
  static const _localeUnsavedKey = 'postit.localeUnsaved';
  static const _serverUrlKey = 'postit.serverUrl';
  static const _serverChosenKey = 'postit.serverChosen';

  static Future<PreferencesRepository> open() async {
    try {
      return PreferencesRepository(await SharedPreferences.getInstance());
    } on Object {
      return PreferencesRepository(null);
    }
  }

  ThemeMode get themeMode {
    try {
      return switch (_prefs?.getString(_themeKey)) {
        'light' => ThemeMode.light,
        'dark' => ThemeMode.dark,
        _ => ThemeMode.system,
      };
    } on Object {
      return ThemeMode.system;
    }
  }

  Future<void> setThemeMode(ThemeMode mode) async {
    try {
      await _prefs?.setString(_themeKey, mode.name);
    } on Object {
      // Storage unavailable: the choice lasts until the app closes.
    }
  }

  /// The language tag the user picked on this device (such as `en-US`), if any.
  String? get localeTag {
    try {
      return _prefs?.getString(_localeKey);
    } on Object {
      return null;
    }
  }

  Future<void> setLocaleTag(String tag) async {
    try {
      await _prefs?.setString(_localeKey, tag);
    } on Object {
      // Storage unavailable: the choice lasts until the app closes.
    }
  }

  /// Whether [localeTag] was picked while signed out and still has to be saved to the account.
  bool get localeUnsaved {
    try {
      return _prefs?.getBool(_localeUnsavedKey) ?? false;
    } on Object {
      return false;
    }
  }

  Future<void> setLocaleUnsaved(bool unsaved) async {
    try {
      await _prefs?.setBool(_localeUnsavedKey, unsaved);
    } on Object {
      // Storage unavailable: the flag lasts until the app closes.
    }
  }

  /// A server address the user picked on this device, replacing the build's configured one.
  String? get serverUrl {
    if (_pickedServerUrl case final picked?) return picked;
    try {
      return _prefs?.getString(_serverUrlKey);
    } on Object {
      return null;
    }
  }

  Future<void> setServerUrl(String url) async {
    _pickedServerUrl = url;
    try {
      await _prefs?.setString(_serverUrlKey, url);
    } on Object {
      // Storage unavailable: the choice lasts until the app closes.
    }
  }

  Future<void> clearServerUrl() async {
    _pickedServerUrl = null;
    try {
      await _prefs?.remove(_serverUrlKey);
    } on Object {
      // Storage unavailable: nothing was saved anyway.
    }
  }

  /// Whether the server screen has been completed once on this device.
  bool get serverChosen {
    try {
      return _prefs?.getBool(_serverChosenKey) ?? false;
    } on Object {
      return false;
    }
  }

  Future<void> setServerChosen(bool chosen) async {
    try {
      await _prefs?.setBool(_serverChosenKey, chosen);
    } on Object {
      // Storage unavailable: the choice lasts until the app closes.
    }
  }

  static const _uploadSessionsKey = 'postit.uploadSessions';
  static const _pendingPickKey = 'postit.pendingPick';
  bool _uploadSessionsSet = false;
  String? _uploadSessionsMemory;
  bool _pendingPickSet = false;
  String? _pendingPickMemory;

  /// The persisted resumable upload sessions as JSON, if any.
  String? get uploadSessions {
    if (_uploadSessionsSet) return _uploadSessionsMemory;
    try {
      return _prefs?.getString(_uploadSessionsKey);
    } on Object {
      return null;
    }
  }

  Future<void> setUploadSessions(String? raw) async {
    _uploadSessionsSet = true;
    _uploadSessionsMemory = raw;
    try {
      if (raw == null) {
        await _prefs?.remove(_uploadSessionsKey);
      } else {
        await _prefs?.setString(_uploadSessionsKey, raw);
      }
    } on Object {
      // Storage unavailable: the value lives in memory until the app closes.
    }
  }

  /// The workspace a camera or gallery pick was started in, as JSON, until the picker returns.
  String? get pendingPick {
    if (_pendingPickSet) return _pendingPickMemory;
    try {
      return _prefs?.getString(_pendingPickKey);
    } on Object {
      return null;
    }
  }

  Future<void> setPendingPick(String? raw) async {
    _pendingPickSet = true;
    _pendingPickMemory = raw;
    try {
      if (raw == null) {
        await _prefs?.remove(_pendingPickKey);
      } else {
        await _prefs?.setString(_pendingPickKey, raw);
      }
    } on Object {
      // Storage unavailable: the value lives in memory until the app closes.
    }
  }

  static const _pushEndpointIdKey = 'postit.pushEndpointId';
  static const _pushEndpointServerUrlKey = 'postit.pushEndpointServerUrl';
  static const _unreadPollEtagKey = 'postit.unreadPollEtag';
  static const _foregroundPolledAtKey = 'postit.foregroundPolledAt';
  static const _ntfyHintDismissedKey = 'postit.ntfyHintDismissed';
  static const _notificationPermissionAskedKey = 'postit.notificationPermissionAsked';

  static String? _readString(SharedPreferences? prefs, String key) {
    try {
      return prefs?.getString(key);
    } on Object {
      return null;
    }
  }

  static bool _readBool(SharedPreferences? prefs, String key) {
    try {
      return prefs?.getBool(key) ?? false;
    } on Object {
      return false;
    }
  }

  static Future<void> _writeString(SharedPreferences? prefs, String key, String? value) async {
    try {
      if (value == null) {
        await prefs?.remove(key);
      } else {
        await prefs?.setString(key, value);
      }
    } on Object {
      // Storage unavailable: the value lasts until the app closes.
    }
  }

  static Future<void> _writeBool(SharedPreferences? prefs, String key, bool value) async {
    try {
      await prefs?.setBool(key, value);
    } on Object {
      // Storage unavailable: the flag lasts until the app closes.
    }
  }

  /// The server-assigned ID of this device's push endpoint. Never the endpoint URL or its keys.
  String? get pushEndpointId => _readString(_prefs, _pushEndpointIdKey);

  Future<void> setPushEndpointId(String? id) => _writeString(_prefs, _pushEndpointIdKey, id);

  /// The server [pushEndpointId] belongs to, so another server's device is never deleted.
  String? get pushEndpointServerUrl => _readString(_prefs, _pushEndpointServerUrlKey);

  Future<void> setPushEndpointServerUrl(String? url) => _writeString(_prefs, _pushEndpointServerUrlKey, url);

  /// The `ETag` of the last unread-count answer, for the background poll's `If-None-Match`.
  String? get unreadPollEtag => _readString(_prefs, _unreadPollEtagKey);

  Future<void> setUnreadPollEtag(String? etag) => _writeString(_prefs, _unreadPollEtagKey, etag);

  /// When the open app last polled the unread count; the background run skips while it is fresh.
  DateTime? get foregroundPolledAt {
    try {
      final ms = _prefs?.getInt(_foregroundPolledAtKey);
      if (ms == null) return null;
      return DateTime.fromMillisecondsSinceEpoch(ms, isUtc: true);
    } on Object {
      return null;
    }
  }

  Future<void> setForegroundPolledAt(DateTime? at) async {
    try {
      if (at == null) {
        await _prefs?.remove(_foregroundPolledAtKey);
      } else {
        await _prefs?.setInt(_foregroundPolledAtKey, at.toUtc().millisecondsSinceEpoch);
      }
    } on Object {
      // Storage unavailable: the value lasts until the app closes.
    }
  }

  /// Whether the one-time UnifiedPush hint on Alerts was dismissed.
  bool get ntfyHintDismissed => _readBool(_prefs, _ntfyHintDismissedKey);

  Future<void> setNtfyHintDismissed(bool dismissed) => _writeBool(_prefs, _ntfyHintDismissedKey, dismissed);

  /// Whether the notification permission prompt has been shown once on this device.
  bool get notificationPermissionAsked => _readBool(_prefs, _notificationPermissionAskedKey);

  Future<void> setNotificationPermissionAsked(bool asked) => _writeBool(_prefs, _notificationPermissionAskedKey, asked);
}
