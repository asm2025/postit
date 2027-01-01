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

/// The real Android UnifiedPush gateway. Every call is a no-op off Android.
class AndroidUnifiedPushGateway implements UnifiedPushGateway {
  @override
  Future<void> initialize({
    required void Function(UnifiedPushRegistration) onNewEndpoint,
    required void Function(Uint8List content, bool decrypted) onMessage,
    required void Function(PushFailure reason) onRegistrationFailed,
    required void Function() onUnregistered,
  }) async {
    if (!Platform.isAndroid) return;
    await up.UnifiedPush.initialize(
      onNewEndpoint: (endpoint, _) {
        final keys = endpoint.pubKeySet;
        if (keys == null) return;
        onNewEndpoint(UnifiedPushRegistration(endpoint: endpoint.url, p256dh: keys.pubKey, auth: keys.auth));
      },
      onMessage: (message, _) => onMessage(message.content, message.decrypted),
      onRegistrationFailed: (reason, _) => onRegistrationFailed(switch (reason) {
        up.FailedReason.network => PushFailure.network,
        up.FailedReason.actionRequired => PushFailure.actionRequired,
        _ => PushFailure.other,
      }),
      onUnregistered: (_) => onUnregistered(),
    );
  }

  @override
  Future<List<String>> getDistributors() async {
    if (!Platform.isAndroid) return const [];
    return up.UnifiedPush.getDistributors();
  }

  @override
  Future<String?> getDistributor() async {
    if (!Platform.isAndroid) return null;
    return up.UnifiedPush.getDistributor();
  }

  @override
  Future<void> saveDistributor(String distributor) async {
    if (!Platform.isAndroid) return;
    await up.UnifiedPush.saveDistributor(distributor);
  }

  @override
  Future<void> register({required String vapid}) async {
    if (!Platform.isAndroid) return;
    await up.UnifiedPush.register(instance: unifiedPushInstanceId, vapid: vapid);
  }

  @override
  Future<void> unregister() async {
    if (!Platform.isAndroid) return;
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
