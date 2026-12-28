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
}
