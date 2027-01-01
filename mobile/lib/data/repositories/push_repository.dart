import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:postit/api/exports.dart';
import 'package:postit/data/http/api_call.dart';
import 'package:postit/data/http/api_error.dart';
import 'package:postit/state/providers.dart';

/// The caller's own push devices and the deployment's VAPID key.
class PushRepository {
  PushRepository(Dio dio) : _client = PushClient(dio);

  final PushClient _client;

  /// The VAPID public key to subscribe with, or null when push is off on the server
  /// (`404 push_disabled`). Other failures rethrow.
  Future<String?> vapidPublicKey() async {
    try {
      final key = await apiCall(() => _client.getVapidPublicKey());
      return key.key;
    } on ApiError catch (e) {
      if (e.status == 404 || e.code == 'push_disabled') return null;
      rethrow;
    }
  }

  Future<PushEndpointCreated> registerEndpoint({
    required String endpoint,
    required String p256dh,
    required String auth,
    required PushPlatformDto platform,
    required String deviceLabel,
  }) => apiCall(
    () => _client.registerPushEndpoint(
      body: RegisterPushEndpointRequest(
        endpoint: endpoint,
        p256dh: p256dh,
        auth: auth,
        platform: platform,
        deviceLabel: deviceLabel,
      ),
    ),
  );

  /// Removes the device. A 404 means it is already gone, which is success.
  Future<void> deleteEndpoint(String id) async {
    try {
      await apiCall(() => _client.deletePushEndpoint(id: id));
    } on ApiError catch (e) {
      if (e.status == 404) return;
      rethrow;
    }
  }
}

final pushRepositoryProvider = Provider<PushRepository>((ref) => PushRepository(ref.watch(apiDioProvider)));
