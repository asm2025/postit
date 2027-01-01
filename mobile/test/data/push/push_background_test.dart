import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:postit/data/push/push_background.dart';
import 'package:postit/data/push/unified_push_service.dart';
import 'package:postit/ui/app.dart';

import 'package:postit/main.dart' as app;

import '../../helpers/fake_push.dart';

class _NoHttpOverrides extends HttpOverrides {
  @override
  HttpClient createHttpClient(SecurityContext? context) => throw StateError('no HTTP in the push background run');
}

Uint8List _message({String id = 'n1', String tag = 'job1'}) => Uint8List.fromList(
  utf8.encode(
    jsonEncode({
      'id': id,
      'kind': 'delivery_failed',
      'title': 'Post failed',
      'body': 'Your post could not be published.',
      'tag': tag,
    }),
  ),
);

Future<void> _settle([int turns = 10]) async {
  for (var i = 0; i < turns; i++) {
    await Future<void>.delayed(Duration.zero);
  }
}

void main() {
  test('a decrypted message shows one notification with no session and no HTTP call', () async {
    final previous = HttpOverrides.current;
    HttpOverrides.global = _NoHttpOverrides();
    addTearDown(() => HttpOverrides.global = previous);
    final log = <String>[];
    final notifications = FakeLocalNotifications(log: log);
    final push = FakeUnifiedPushGateway(log: log);
    final polling = FakePollingScheduler(log: log);

    await runPushBackground(notifications: notifications, push: push, polling: polling);

    expect(notifications.initializeCalls, 1);
    expect(push.initialized, isTrue);
    expect(log.indexOf('local.initialize'), lessThan(log.indexOf('push.initialize')));
    expect(notifications.requestPermissionCalls, 0);
    expect(notifications.permissionGrantedCalls, 0);

    push.emitMessage(_message(), true);
    await _settle();

    expect(notifications.shown, hasLength(1));
    final shown = notifications.shown.single;
    expect(shown.id, 'n1');
    expect(shown.kind.toJson(), 'delivery_failed');
    expect(shown.title, 'Post failed');
    expect(shown.body, 'Your post could not be published.');
    expect(shown.tag, 'job1');
  });

  test('undecrypted or malformed bytes show nothing', () async {
    final notifications = FakeLocalNotifications();
    final push = FakeUnifiedPushGateway();
    final polling = FakePollingScheduler();
    await runPushBackground(notifications: notifications, push: push, polling: polling);

    push.emitMessage(_message(), false);
    push.emitMessage(Uint8List.fromList(utf8.encode('not json')), true);
    push.emitMessage(Uint8List.fromList([0xff, 0x00]), true);
    push.emitMessage(Uint8List.fromList(utf8.encode(jsonEncode({'id': 'n1', 'kind': 'delivery_failed'}))), true);
    await _settle();

    expect(notifications.shown, isEmpty);
  });

  test('onUnregistered, onRegistrationFailed, and onNewEndpoint enable polling', () async {
    final notifications = FakeLocalNotifications();
    final push = FakeUnifiedPushGateway();
    final polling = FakePollingScheduler();
    await runPushBackground(notifications: notifications, push: push, polling: polling);

    push.emitUnregistered();
    await _settle();
    expect(polling.enableCalls, 1);

    push.emitRegistrationFailed(PushFailure.network);
    await _settle();
    expect(polling.enableCalls, 2);

    push.emitEndpoint(const UnifiedPushRegistration(endpoint: 'e', p256dh: 'p', auth: 'a'));
    await _settle();
    expect(polling.enableCalls, 3);
    expect(notifications.requestPermissionCalls, 0);
  });

  testWidgets('main with the background argument never builds PostitApp', (tester) async {
    await app.main([unifiedPushBackgroundArg]);
    await tester.pump();
    expect(find.byType(PostitApp), findsNothing);
  });
}
