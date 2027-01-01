import 'dart:async';
import 'dart:typed_data';

import 'package:postit/api/exports.dart' show PushEndpointCreated, PushPlatformDto;
import 'package:postit/data/push/local_notifications_service.dart';
import 'package:postit/data/push/polling_scheduler.dart';
import 'package:postit/data/push/push_payload.dart';
import 'package:postit/data/push/unified_push_service.dart';
import 'package:postit/data/repositories/push_repository.dart';

/// In-memory push repository for tests. A null [vapidKey] answers as a server with push off.
class FakePushRepository implements PushRepository {
  FakePushRepository({this.vapidKey, this.createdId = 'endpoint-1', this.log});

  String? vapidKey;
  String createdId;

  /// Optional shared event log, for asserting call order across fakes.
  final List<String>? log;

  Object? vapidError;
  Object? registerError;
  Object? deleteError;

  /// When set, `registerEndpoint` waits on this before answering.
  Completer<void>? registerGate;

  /// When set, `deleteEndpoint` waits on this forever (for the timeout test).
  Completer<void>? deleteNever;

  int vapidCalls = 0;
  int registerCalls = 0;
  int deleteCalls = 0;
  String? lastEndpoint;
  String? lastP256dh;
  String? lastAuth;
  PushPlatformDto? lastPlatform;
  String? lastDeviceLabel;
  final deletedIds = <String>[];

  @override
  Future<String?> vapidPublicKey() async {
    vapidCalls++;
    log?.add('push.vapid');
    if (vapidError case final error?) throw error;
    return vapidKey;
  }

  @override
  Future<PushEndpointCreated> registerEndpoint({
    required String endpoint,
    required String p256dh,
    required String auth,
    required PushPlatformDto platform,
    required String deviceLabel,
  }) async {
    registerCalls++;
    log?.add('push.register');
    lastEndpoint = endpoint;
    lastP256dh = p256dh;
    lastAuth = auth;
    lastPlatform = platform;
    lastDeviceLabel = deviceLabel;
    if (registerGate case final gate?) await gate.future;
    if (registerError case final error?) throw error;
    return PushEndpointCreated(id: createdId);
  }

  @override
  Future<void> deleteEndpoint(String id) async {
    deleteCalls++;
    deletedIds.add(id);
    log?.add('push.delete');
    if (deleteNever case final gate?) await gate.future;
    if (deleteError case final error?) throw error;
  }
}

/// In-memory local notifications gateway. Defaults to notifications allowed so existing tests
/// never show the Alerts card or ask for permission.
class FakeLocalNotifications implements LocalNotificationsGateway {
  FakeLocalNotifications({this.granted = true, this.requestResult = true, this.log, this.launchPayload});

  bool granted;
  bool requestResult;
  final List<String>? log;
  String? launchPayload;
  int initializeCalls = 0;
  int permissionGrantedCalls = 0;
  int requestPermissionCalls = 0;
  final shown = <PushMessagePayload>[];
  final summaries = <({String title, String body})>[];
  final _taps = StreamController<String>.broadcast();

  @override
  Future<void> initialize() async {
    initializeCalls++;
    log?.add('local.initialize');
  }

  @override
  Future<bool> permissionGranted() async {
    permissionGrantedCalls++;
    log?.add('local.permissionGranted');
    return granted;
  }

  @override
  Future<bool> requestPermission() async {
    requestPermissionCalls++;
    log?.add('local.requestPermission');
    granted = requestResult;
    return granted;
  }

  @override
  Future<void> showPush(PushMessagePayload message) async {
    shown.add(message);
    log?.add('local.showPush');
  }

  @override
  Future<void> showUnreadSummary({required String title, required String body}) async {
    summaries.add((title: title, body: body));
    log?.add('local.showUnreadSummary');
  }

  @override
  Future<String?> getLaunchPayload() async {
    log?.add('local.getLaunchPayload');
    return launchPayload;
  }

  @override
  Stream<String> get taps => _taps.stream;

  void emitTap(String payload) => _taps.add(payload);

  Future<void> close() => _taps.close();
}

/// In-memory UnifiedPush gateway. Tests trigger the callbacks with the `emit*` helpers.
class FakeUnifiedPushGateway implements UnifiedPushGateway {
  FakeUnifiedPushGateway({List<String>? distributors, this.currentDistributor, this.log})
    : distributors = distributors ?? ['org.unifiedpush.distributor.nopush'];

  List<String> distributors;
  String? currentDistributor;
  final List<String>? log;
  final calls = <String>[];
  bool initialized = false;
  final savedDistributors = <String>[];
  final registeredVapids = <String>[];
  int unregisterCalls = 0;

  /// When set, `unregister` waits on this before answering.
  Completer<void>? unregisterGate;

  void Function(UnifiedPushRegistration)? _onNewEndpoint;
  void Function(Uint8List content, bool decrypted)? _onMessage;
  void Function(PushFailure)? _onRegistrationFailed;
  void Function()? _onUnregistered;

  @override
  Future<void> initialize({
    required void Function(UnifiedPushRegistration) onNewEndpoint,
    required void Function(Uint8List content, bool decrypted) onMessage,
    required void Function(PushFailure reason) onRegistrationFailed,
    required void Function() onUnregistered,
  }) async {
    initialized = true;
    calls.add('initialize');
    log?.add('push.initialize');
    _onNewEndpoint = onNewEndpoint;
    _onMessage = onMessage;
    _onRegistrationFailed = onRegistrationFailed;
    _onUnregistered = onUnregistered;
  }

  @override
  Future<List<String>> getDistributors() async {
    calls.add('getDistributors');
    log?.add('push.getDistributors');
    return distributors;
  }

  @override
  Future<String?> getDistributor() async {
    calls.add('getDistributor');
    log?.add('push.getDistributor');
    return currentDistributor;
  }

  @override
  Future<void> saveDistributor(String distributor) async {
    calls.add('saveDistributor');
    log?.add('push.saveDistributor');
    savedDistributors.add(distributor);
    currentDistributor = distributor;
  }

  @override
  Future<void> register({required String vapid}) async {
    calls.add('register');
    log?.add('push.register-gateway');
    registeredVapids.add(vapid);
  }

  @override
  Future<void> unregister() async {
    calls.add('unregister');
    log?.add('push.unregister');
    if (unregisterGate case final gate?) await gate.future;
    unregisterCalls++;
  }

  void emitEndpoint(UnifiedPushRegistration registration) => _onNewEndpoint?.call(registration);

  void emitMessage(Uint8List content, bool decrypted) => _onMessage?.call(content, decrypted);

  void emitRegistrationFailed(PushFailure reason) => _onRegistrationFailed?.call(reason);

  void emitUnregistered() => _onUnregistered?.call();
}

/// In-memory polling scheduler gateway that records every call.
class FakePollingScheduler implements PollingSchedulerGateway {
  FakePollingScheduler({this.log});

  final List<String>? log;
  final calls = <String>[];
  int initializeCalls = 0;
  int enableCalls = 0;
  int disableCalls = 0;

  @override
  Future<void> initialize() async {
    initializeCalls++;
    calls.add('initialize');
    log?.add('polling.initialize');
  }

  @override
  Future<void> enable() async {
    enableCalls++;
    calls.add('enable');
    log?.add('polling.enable');
  }

  @override
  Future<void> disable() async {
    disableCalls++;
    calls.add('disable');
    log?.add('polling.disable');
  }
}
