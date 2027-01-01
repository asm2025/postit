import 'dart:async';
import 'dart:io' show Platform;
import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:postit/data/push/local_notifications_service.dart';
import 'package:postit/data/push/push_payload.dart';
import 'package:unifiedpush/unifiedpush.dart' as up;

/// The instance ID postit registers with the UnifiedPush distributor.
const unifiedPushInstanceId = 'postit';

class UnifiedPushRegistration {
  const UnifiedPushRegistration({required this.endpoint, required this.p256dh, required this.auth});
  final String endpoint;
  final String p256dh;
  final String auth;
}

enum PushFailure { network, actionRequired, other }

/// UnifiedPush behind a seam so tests never touch the platform channel and iOS never imports
/// platform calls.
abstract interface class UnifiedPushGateway {
  Future<void> initialize({
    required void Function(UnifiedPushRegistration) onNewEndpoint,
    required void Function(Uint8List content, bool decrypted) onMessage,
    required void Function(PushFailure reason) onRegistrationFailed,
    required void Function() onUnregistered,
  });

  Future<List<String>> getDistributors();
  Future<String?> getDistributor();
  Future<void> saveDistributor(String distributor);
  Future<void> register({required String vapid});
  Future<void> unregister();
}

/// Sets the plugin's callbacks; `UnifiedPush.initialize` outside tests.
typedef StartUnifiedPush = Future<bool> Function({
  void Function(up.PushEndpoint endpoint, String instance)? onNewEndpoint,
  void Function(up.FailedReason reason, String instance)? onRegistrationFailed,
  void Function(String instance)? onUnregistered,
  void Function(up.PushMessage message, String instance)? onMessage,
});

/// The real Android UnifiedPush gateway. Every call is a no-op off Android.
///
/// The plugin is started once per app run, and later [initialize] calls only replace the
/// callbacks. Each start adds a native listener that never stops and replays earlier events, so a
/// second start would deliver the previous session's endpoint again and every new event twice.
class AndroidUnifiedPushGateway implements UnifiedPushGateway {
  AndroidUnifiedPushGateway({this._start = up.UnifiedPush.initialize, bool? isAndroid})
    : _isAndroid = isAndroid ?? Platform.isAndroid;

  final StartUnifiedPush _start;
  final bool _isAndroid;
  Future<void>? _started;
  void Function(UnifiedPushRegistration)? _onNewEndpoint;
  void Function(Uint8List content, bool decrypted)? _onMessage;
  void Function(PushFailure reason)? _onRegistrationFailed;
  void Function()? _onUnregistered;

  @override
  Future<void> initialize({
    required void Function(UnifiedPushRegistration) onNewEndpoint,
    required void Function(Uint8List content, bool decrypted) onMessage,
    required void Function(PushFailure reason) onRegistrationFailed,
    required void Function() onUnregistered,
  }) async {
    if (!_isAndroid) return;
    _onNewEndpoint = onNewEndpoint;
    _onMessage = onMessage;
    _onRegistrationFailed = onRegistrationFailed;
    _onUnregistered = onUnregistered;
    final started = _started ??= _startPlugin();
    try {
      await started;
    } on Object {
      // A failed start may be tried again by the next call.
      if (identical(_started, started)) _started = null;
      rethrow;
    }
  }

  Future<void> _startPlugin() => _start(
    onNewEndpoint: (endpoint, _) {
      final keys = endpoint.pubKeySet;
      if (keys == null) return;
      _onNewEndpoint?.call(UnifiedPushRegistration(endpoint: endpoint.url, p256dh: keys.pubKey, auth: keys.auth));
    },
    onMessage: (message, _) => _onMessage?.call(message.content, message.decrypted),
    onRegistrationFailed: (reason, _) => _onRegistrationFailed?.call(switch (reason) {
      up.FailedReason.network => PushFailure.network,
      up.FailedReason.actionRequired => PushFailure.actionRequired,
      _ => PushFailure.other,
    }),
    onUnregistered: (_) => _onUnregistered?.call(),
  );

  @override
  Future<List<String>> getDistributors() async {
    if (!_isAndroid) return const [];
    return up.UnifiedPush.getDistributors();
  }

  @override
  Future<String?> getDistributor() async {
    if (!_isAndroid) return null;
    return up.UnifiedPush.getDistributor();
  }

  @override
  Future<void> saveDistributor(String distributor) async {
    if (!_isAndroid) return;
    await up.UnifiedPush.saveDistributor(distributor);
  }

  @override
  Future<void> register({required String vapid}) async {
    if (!_isAndroid) return;
    await up.UnifiedPush.register(instance: unifiedPushInstanceId, vapid: vapid);
  }

  @override
  Future<void> unregister() async {
    if (!_isAndroid) return;
    await up.UnifiedPush.unregister(unifiedPushInstanceId);
  }
}

/// Shows the local notification for an incoming UnifiedPush message: decrypted and well-formed
/// only. Undecrypted or malformed bytes are dropped without logging.
void showIncomingPush(Uint8List content, bool decrypted, LocalNotificationsGateway notifications) {
  if (!decrypted) return;
  final payload = PushMessagePayload.tryParseBytes(content);
  if (payload == null) return;
  unawaited(notifications.showPush(payload));
}

final unifiedPushProvider = Provider<UnifiedPushGateway>((ref) => AndroidUnifiedPushGateway());
