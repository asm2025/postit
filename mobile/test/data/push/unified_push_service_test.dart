import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:postit/data/push/unified_push_service.dart';
import 'package:unifiedpush/unifiedpush.dart' as up;

/// Behaves like the Android plugin: every start adds a listener that gets all earlier events again.
class _ReplayingPlugin {
  final _events = <String>[];
  final _listeners = <void Function(String)>[];
  int starts = 0;
  Object? failNextStart;

  Future<bool> start({
    void Function(up.PushEndpoint endpoint, String instance)? onNewEndpoint,
    void Function(up.FailedReason reason, String instance)? onRegistrationFailed,
    void Function(String instance)? onUnregistered,
    void Function(up.PushMessage message, String instance)? onMessage,
  }) async {
    starts++;
    if (failNextStart case final error?) {
      failNextStart = null;
      throw error;
    }
    void listener(String event) =>
        onMessage?.call(up.PushMessage(Uint8List.fromList(event.codeUnits), true), unifiedPushInstanceId);
    _listeners.add(listener);
    _events.forEach(listener);
    return true;
  }

  void emit(String event) {
    _events.add(event);
    for (final listener in _listeners) {
      listener(event);
    }
  }
}

void main() {
  Future<void> listen(AndroidUnifiedPushGateway gateway, List<String> received) => gateway.initialize(
    onNewEndpoint: (_) {},
    onMessage: (content, _) => received.add(String.fromCharCodes(content)),
    onRegistrationFailed: (_) {},
    onUnregistered: () {},
  );

  test('a second sign-in gets new events once and none from the previous session', () async {
    final plugin = _ReplayingPlugin();
    final gateway = AndroidUnifiedPushGateway(start: plugin.start, isAndroid: true);
    final first = <String>[];
    final second = <String>[];

    await listen(gateway, first);
    plugin.emit('old');
    await listen(gateway, second);
    plugin.emit('new');

    expect(plugin.starts, 1);
    expect(first, ['old']);
    expect(second, ['new']);
  });

  test('a failed start is tried again', () async {
    final plugin = _ReplayingPlugin()..failNextStart = StateError('no engine');
    final gateway = AndroidUnifiedPushGateway(start: plugin.start, isAndroid: true);
    final received = <String>[];

    await expectLater(listen(gateway, received), throwsStateError);
    await listen(gateway, received);
    plugin.emit('new');

    expect(plugin.starts, 2);
    expect(received, ['new']);
  });
}
