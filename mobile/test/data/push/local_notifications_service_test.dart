import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:postit/data/push/local_notifications_service.dart';

class _FakePlugin implements FlutterLocalNotificationsPlugin {
  int initializeCalls = 0;

  @override
  Future<bool?> initialize({
    required InitializationSettings settings,
    DidReceiveNotificationResponseCallback? onDidReceiveNotificationResponse,
    DidReceiveBackgroundNotificationResponseCallback? onDidReceiveBackgroundNotificationResponse,
  }) async {
    initializeCalls++;
    if (initializeCalls == 1) throw StateError('initialization failed');
    return true;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  test('a failed initialize is not cached and a later call retries', () async {
    final plugin = _FakePlugin();
    final gateway = FlutterLocalNotificationsGateway(plugin: plugin);
    await gateway.initialize();
    expect(plugin.initializeCalls, 1);
    await gateway.initialize();
    expect(plugin.initializeCalls, 2);
    await gateway.initialize();
    expect(plugin.initializeCalls, 2);
  });
}
