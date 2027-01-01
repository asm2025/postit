import 'package:dio/dio.dart';
import 'package:postit/api/exports.dart' show AuthConfigDto;
import 'package:postit/data/auth/session_store.dart';
import 'package:postit/data/config/app_config.dart';
import 'package:postit/data/config/server_url.dart';
import 'package:postit/data/http/etag.dart';
import 'package:postit/data/push/local_notifications_service.dart';
import 'package:postit/data/repositories/preferences_repository.dart';
import 'package:postit/l10n/gen/app_localizations.dart';
import 'package:postit/state/providers.dart' show MobilePlatform, clientIdFor;

final _unreadEtagPattern = RegExp(r'^W/"(\d+)-([^"]+)"$');

/// Reads the unread-count `ETag` `W/"<count>-<newest unread id or 0>"`. [newest] is null when
/// there is no unread notification; the result is null for any other shape.
({int count, String? newest})? parseUnreadEtag(String? etag) {
  if (etag == null) return null;
  final match = _unreadEtagPattern.firstMatch(etag.trim());
  if (match == null) return null;
  final count = int.tryParse(match.group(1)!);
  if (count == null) return null;
  final newest = match.group(2)!;
  return (count: count, newest: newest == '0' ? null : newest);
}

/// Builds the plain Dio used for one URL, trusting the dev CA only where it applies.
typedef PollDioFactory = Dio Function(Uri url);

/// One background unread poll for the signed-in user, in its own isolate. It refreshes with the
/// shared rotating refresh token, checks the unread count with `If-None-Match`, and shows one
/// local notification only when a newer unread notification arrived.
class UnreadPollRunner {
  UnreadPollRunner({
    required this._preferences,
    required this._store,
    required this._notifications,
    required this._config,
    required this._platform,
    required this._dioFor,
    required AppLocalizations localizations,
    this._clock = DateTime.now,
  }) : _l = localizations;

  /// The open app polls the unread count every 60 seconds; a background run this soon after
  /// would only fight it over the rotating refresh token.
  static const foregroundSkip = Duration(minutes: 2);

  final PreferencesRepository _preferences;
  final SessionStore _store;
  final LocalNotificationsGateway _notifications;
  final AppConfig _config;
  final MobilePlatform _platform;
  final PollDioFactory _dioFor;
  final AppLocalizations _l;
  final DateTime Function() _clock;

  /// Runs one poll. Returns true even on failure so WorkManager keeps the periodic task alive,
  /// and never clears [SessionStore]: the foreground session manager owns session expiry.
  Future<bool> run() async {
    try {
      await _run();
    } on Object {
      // Network and auth failures keep the schedule alive and the session untouched.
    }
    return true;
  }

  Future<void> _run() async {
    final polledAt = _preferences.foregroundPolledAt;
    if (polledAt != null && _clock().toUtc().difference(polledAt) < foregroundSkip) return;
    final session = await _readSession();
    if (session == null) return;

    final api = _dioFor(_baseUrl());
    final authResponse = await api.get<Object?>('/api/v1/auth/config');
    final authJson = authResponse.data;
    if (authJson is! Map) return;
    final AuthConfigDto auth;
    try {
      auth = AuthConfigDto.fromJson(Map<String, Object?>.from(authJson));
    } on Object {
      return;
    }
    final clientId = clientIdFor(auth, _platform);
    if (clientId == null) return;

    final refreshed = await _refreshAccessToken(auth, clientId, session);
    if (refreshed == null) return;
    final accessToken = refreshed.accessToken;
    if (!await _sessionStillCurrent(refreshed.refreshToken)) return;

    final previousTag = _preferences.unreadPollEtag;
    final response = await api.get<Object?>(
      '/api/v1/notifications/unread-count',
      options: Options(
        headers: {
          'Authorization': 'Bearer $accessToken',
          if (previousTag != null && previousTag.isNotEmpty) 'If-None-Match': previousTag,
        },
        validateStatus: (status) => status == 200 || status == 304,
      ),
    );
    if (response.statusCode == 304) return;
    if (response.statusCode != 200) return;
    final data = response.data;
    final count = data is Map ? _countOf(data['count']) : null;
    if (count == null) return;

    final etag = readEtag(response);
    if (!await _sessionStillCurrent(refreshed.refreshToken)) return;
    await _preferences.setUnreadPollEtag(etag);
    if (_shouldNotify(previousTag, etag, count) && await _sessionStillCurrent(refreshed.refreshToken)) {
      await _notifications.showUnreadSummary(title: _l.push_unread_title, body: _l.push_unread_body(count));
    }
  }

  Future<bool> _sessionStillCurrent(String refreshToken) async {
    final current = await _readSession();
    return current != null && current.refreshToken == refreshToken;
  }

  /// Refreshes the access token with the OIDC refresh grant. A rotated refresh token is written
  /// back only while the store still holds the token this run started with; if the user signed
  /// out or the app refreshed meanwhile, nothing is written and the poll stops.
  Future<({String accessToken, String refreshToken})?> _refreshAccessToken(
    AuthConfigDto auth,
    String clientId,
    StoredSession session,
  ) async {
    var issuer = auth.issuer.trim();
    while (issuer.endsWith('/')) {
      issuer = issuer.substring(0, issuer.length - 1);
    }
    final discovery = await _dioFor(Uri.parse(issuer)).get<Object?>('$issuer/.well-known/openid-configuration');
    final discoveryJson = discovery.data;
    if (discoveryJson is! Map) return null;
    final tokenEndpoint = discoveryJson['token_endpoint'];
    if (tokenEndpoint is! String || tokenEndpoint.isEmpty) return null;
    final tokenUri = Uri.tryParse(tokenEndpoint);
    if (tokenUri == null) return null;

    final response = await _dioFor(tokenUri).post<Object?>(
      tokenEndpoint,
      data: {'grant_type': 'refresh_token', 'client_id': clientId, 'refresh_token': session.refreshToken},
      options: Options(contentType: Headers.formUrlEncodedContentType),
    );
    final data = response.data;
    if (data is! Map) return null;
    final accessToken = data['access_token'];
    if (accessToken is! String || accessToken.isEmpty) return null;

    final rotated = data['refresh_token'];
    var expectedRefreshToken = session.refreshToken;
    if (rotated is String && rotated.isNotEmpty) {
      final current = await _readSession();
      if (current == null || current.refreshToken != session.refreshToken) return null;
      final responseId = data['id_token'];
      final updated = StoredSession(
        refreshToken: rotated,
        idToken: responseId is String && responseId.isNotEmpty ? responseId : session.idToken,
      );
      await _store.write(updated);
      expectedRefreshToken = rotated;
    }
    return (accessToken: accessToken, refreshToken: expectedRefreshToken);
  }

  Future<StoredSession?> _readSession() async {
    try {
      return await _store.read();
    } on Object {
      return null;
    }
  }

  Uri _baseUrl() {
    final raw = _preferences.serverUrl;
    if (raw != null) {
      try {
        return validateServerUrl(raw);
      } on FormatException {
        // Fall back to the server the build was configured with.
      }
    }
    return _config.apiBaseUrl;
  }

  /// Notifies for a newer newest unread ID (UUIDv7, so text order is time order; no previous
  /// unread is smaller). Tags that cannot be read fall back to comparing counts.
  bool _shouldNotify(String? previousTag, String? nextTag, int count) {
    if (previousTag == null || previousTag.isEmpty) return false;
    final previous = parseUnreadEtag(previousTag);
    final next = parseUnreadEtag(nextTag);
    if (previous == null || next == null) return count > (previous?.count ?? 0);
    final newest = next.newest;
    if (newest == null) return false;
    final known = previous.newest;
    return known == null || newest.compareTo(known) > 0;
  }

  static int? _countOf(Object? value) {
    if (value is int) return value;
    if (value is num && value == value.toInt()) return value.toInt();
    return null;
  }
}
