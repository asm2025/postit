import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:postit/api/exports.dart' show PreferencesDto, PushEndpointCreated, PushPlatformDto, StatusDto;
import 'package:postit/data/auth/session_manager.dart';
import 'package:postit/data/http/api_error.dart';
import 'package:postit/data/push/local_notifications_service.dart';
import 'package:postit/data/push/polling_scheduler.dart';
import 'package:postit/data/push/unified_push_service.dart';
import 'package:postit/data/repositories/push_repository.dart';
import 'package:postit/state/gate.dart';
import 'package:postit/state/providers.dart';
import 'package:postit/state/publishing.dart' show PublishCancel, appForegroundProvider, publishSchedulerProvider;
import 'package:postit/state/server.dart' show serverChosenProvider;
import 'package:postit/state/user_preferences.dart';

enum PushMode { inactive, unifiedPush, pollingFallback, disabled }

/// Where push stands for the signed-in active user.
class PushState {
  const PushState({required this.mode, this.serverPushEnabled = false, this.hasDistributor = false, this.endpointId});

  const PushState.inactive() : this(mode: PushMode.inactive);

  final PushMode mode;

  /// Whether the server has push keys and the device may register.
  final bool serverPushEnabled;

  /// Only ever what `getDistributors()` last answered; false where nobody asks (iOS, or push off).
  final bool hasDistributor;

  /// The server-assigned endpoint ID, when registered.
  final String? endpointId;

  @override
  bool operator ==(Object other) =>
      other is PushState &&
      other.mode == mode &&
      other.serverPushEnabled == serverPushEnabled &&
      other.hasDistributor == hasDistributor &&
      other.endpointId == endpointId;

  @override
  int get hashCode => Object.hash(mode, serverPushEnabled, hasDistributor, endpointId);

  @override
  String toString() =>
      'PushState($mode, serverPushEnabled: $serverPushEnabled, hasDistributor: $hasDistributor, '
      'endpointId: $endpointId)';
}

/// Stops background polling, removes the device from the server before tokens are wiped, and
/// unregisters UnifiedPush. Best effort: a failing or hung server never holds up sign-out or a
/// server switch.
Future<void> deregisterPushAndStop(Ref ref, {required bool deleteRemote}) async {
  // Everything is read before the first wait: a forced sign-out rebuilds the provider behind [ref]
  // meanwhile, and a read after that throws and would leave the device registered.
  final prefs = ref.read(preferencesProvider);
  final scheduler = ref.read(pollingSchedulerProvider);
  final serverUrl = ref.read(activeServerUrlProvider).toString();
  final unifiedPush = ref.read(platformProvider) == MobilePlatform.android ? ref.read(unifiedPushProvider) : null;
  PushRepository? repository;
  if (deleteRemote) {
    try {
      repository = ref.read(pushRepositoryProvider);
    } on Object {
      // No session to call the server with.
    }
  }
  try {
    await scheduler.disable();
  } on Object {
    // Polling is best effort.
  }
  final endpointId = prefs.pushEndpointId;
  final endpointServer = prefs.pushEndpointServerUrl;
  if (repository != null && endpointId != null && endpointServer == serverUrl) {
    try {
      await repository.deleteEndpoint(endpointId).timeout(const Duration(seconds: 3));
    } on Object {
      // Best effort: a down or hung server never holds up sign-out or a switch away from it.
    }
  }
  if (unifiedPush != null) {
    try {
      await unifiedPush.unregister();
    } on Object {
      // Best effort.
    }
  }
  await prefs.setPushEndpointId(null);
  await prefs.setPushEndpointServerUrl(null);
  await prefs.setUnreadPollEtag(null);
}

/// Whether a failed server call may work later: not reached, rate limited, or a server error.
bool _isTemporary(Object error) =>
    error is ApiError && (error.status == 0 || error.status == 429 || error.status >= 500);

/// Registers the device for push and keeps the push state current for the signed-in active user.
class PushController extends Notifier<PushState> {
  int _generation = 0;
  bool _active = false;
  bool _deregistered = false;
  bool _pollingEnabled = false;
  String? _vapid;
  bool _retryPending = false;
  Duration? _retryDelay;
  PublishCancel? _cancelRetry;
  String? _activeKey;
  PushState _current = const PushState.inactive();

  @override
  PushState build() {
    ref.onDispose(_cancelRetryTimer);
    final status = ref.watch(sessionStateProvider.select((s) => s.status));
    // Select only the account status, not the whole AsyncValue: a `/me` refresh keeps the
    // previous status active and must not restart registration or reset the push state.
    final meStatus = ref.watch(meProvider.select((me) => me.value?.status));
    final platform = ref.watch(platformProvider);
    final serverUrl = ref.watch(activeServerUrlProvider);
    ref.listen<bool>(appForegroundProvider, (previous, next) {
      if (previous == false && next) _retryOnForeground();
    });
    final active = status == SessionStatus.signedIn && meStatus == StatusDto.active;
    if (active) {
      final key = '$serverUrl|${platform.name}';
      if (_active && _activeKey == key) return _current;
      _active = true;
      _activeKey = key;
      _deregistered = false;
      final gen = ++_generation;
      _cancelRetryTimer();
      _current = const PushState.inactive();
      unawaited(_activate(gen, platform));
      return _current;
    }
    // A session rejected at app start was never active here, but the last run may have left the
    // device registered. A sign-out asked for already cleaned up, and this does nothing then.
    if (_active || status == SessionStatus.signedOut) unawaited(deregisterAndStop(deleteRemote: false));
    _current = const PushState.inactive();
    return _current;
  }

  void _setState(PushState next) {
    _current = next;
    if (ref.mounted) state = next;
  }

  bool _still(int gen) => gen == _generation && ref.mounted;

  void _cancelRetryTimer() {
    _cancelRetry?.call();
    _cancelRetry = null;
  }

  Future<void> _activate(int gen, MobilePlatform platform) async {
    final notifications = ref.read(localNotificationsProvider);
    try {
      await notifications.initialize();
    } on Object {
      // Local notifications unavailable: push registration still runs.
    }
    if (!_still(gen)) return;
    if (platform == MobilePlatform.ios) {
      await _fallBack(gen, serverPushEnabled: false);
      return;
    }
    final String? vapid;
    try {
      vapid = await ref.read(pushRepositoryProvider).vapidPublicKey();
    } on Object catch (e) {
      if (!_still(gen)) return;
      await _fallBack(gen, serverPushEnabled: false, retry: _isTemporary(e));
      return;
    }
    if (!_still(gen)) return;
    _retryPending = false;
    if (vapid == null) {
      // `404 push_disabled`: skip UnifiedPush entirely, still allow polling fallback.
      await _fallBack(gen, serverPushEnabled: false);
      return;
    }
    _vapid = vapid;
    final gateway = ref.read(unifiedPushProvider);
    try {
      await gateway.initialize(
        onNewEndpoint: (registration) => unawaited(_onNewEndpoint(gen, registration)),
        onMessage: (content, decrypted) => showIncomingPush(content, decrypted, ref.read(localNotificationsProvider)),
        onRegistrationFailed: (reason) => unawaited(_onRegistrationFailed(gen, reason)),
        onUnregistered: () => unawaited(_onUnregistered(gen)),
      );
    } on Object {
      if (!_still(gen)) return;
      await _fallBack(gen, serverPushEnabled: true);
      return;
    }
    if (!_still(gen)) return;
    List<String> distributors;
    try {
      distributors = await gateway.getDistributors();
    } on Object {
      distributors = const [];
    }
    if (!_still(gen)) return;
    if (distributors.isEmpty) {
      _setState(const PushState(mode: PushMode.pollingFallback, serverPushEnabled: true, hasDistributor: false));
      await _enablePolling();
      return;
    }
    String? current;
    try {
      current = await gateway.getDistributor();
    } on Object {
      current = null;
    }
    if (!_still(gen)) return;
    final chosen = current != null && distributors.contains(current) ? current : distributors.first;
    _retryDelay = null;
    try {
      await gateway.saveDistributor(chosen);
      await gateway.register(vapid: vapid);
    } on Object {
      if (!_still(gen)) return;
      await _fallBack(gen, serverPushEnabled: true);
    }
  }

  /// Enters (or stays in) polling fallback. Clears any stored endpoint when asked, re-asks for
  /// distributors when the server has push, starts polling, and schedules a [retry] for a
  /// temporary failure.
  Future<void> _fallBack(
    int gen, {
    required bool serverPushEnabled,
    bool retry = false,
    bool clearEndpoint = false,
  }) async {
    if (clearEndpoint) await _clearStoredEndpoint();
    if (!_still(gen)) return;
    var hasDistributor = false;
    if (serverPushEnabled) {
      try {
        hasDistributor = (await ref.read(unifiedPushProvider).getDistributors()).isNotEmpty;
      } on Object {
        hasDistributor = false;
      }
    }
    if (!_still(gen)) return;
    _setState(
      PushState(mode: PushMode.pollingFallback, serverPushEnabled: serverPushEnabled, hasDistributor: hasDistributor),
    );
    await _enablePolling();
    if (!_still(gen)) return;
    if (retry) {
      _retryPending = true;
      _scheduleRetry(gen);
    } else {
      _retryPending = false;
      _retryDelay = null;
      _cancelRetryTimer();
    }
  }

  Future<void> _clearStoredEndpoint() async {
    final prefs = ref.read(preferencesProvider);
    await prefs.setPushEndpointId(null);
    await prefs.setPushEndpointServerUrl(null);
  }

  Future<void> _enablePolling() async {
    if (_pollingEnabled) return;
    _pollingEnabled = true;
    try {
      await ref.read(pollingSchedulerProvider).enable();
    } on Object {
      _pollingEnabled = false;
    }
  }

  Future<void> _stopPolling() async {
    _pollingEnabled = false;
    try {
      await ref.read(pollingSchedulerProvider).disable();
    } on Object {
      // Polling cleanup is best effort.
    }
  }

  Future<void> _onNewEndpoint(int gen, UnifiedPushRegistration registration) async {
    if (!_still(gen)) return;
    final serverUrl = ref.read(activeServerUrlProvider).toString();
    final PushEndpointCreated created;
    try {
      created = await ref
          .read(pushRepositoryProvider)
          .registerEndpoint(
            endpoint: registration.endpoint,
            p256dh: registration.p256dh,
            auth: registration.auth,
            platform: PushPlatformDto.android,
            deviceLabel: 'Android',
          );
    } on Object catch (e) {
      if (!_still(gen)) return;
      final disabled = e is ApiError && (e.status == 404 || e.code == 'push_disabled');
      await _fallBack(gen, serverPushEnabled: !disabled, retry: !disabled && _isTemporary(e), clearEndpoint: true);
      return;
    }
    if (!_still(gen)) {
      // Created after sign-out or a server switch.
      await _deleteEndpoint(created.id);
      return;
    }
    final prefs = ref.read(preferencesProvider);
    // The distributor may give this device a new endpoint; its old row would otherwise stay.
    final replaced = prefs.pushEndpointServerUrl == serverUrl ? prefs.pushEndpointId : null;
    if (replaced != null && replaced != created.id) unawaited(_deleteEndpoint(replaced));
    await prefs.setPushEndpointId(created.id);
    await prefs.setPushEndpointServerUrl(serverUrl);
    if (!_still(gen)) return;
    _retryPending = false;
    _retryDelay = null;
    _cancelRetryTimer();
    await _stopPolling();
    if (!_still(gen)) return;
    _setState(
      PushState(mode: PushMode.unifiedPush, serverPushEnabled: true, hasDistributor: true, endpointId: created.id),
    );
  }

  /// Best effort: the server also drops an endpoint its push service reports gone.
  Future<void> _deleteEndpoint(String id) async {
    try {
      await ref.read(pushRepositoryProvider).deleteEndpoint(id);
    } on Object {
      // Nothing more to do.
    }
  }

  Future<void> _onRegistrationFailed(int gen, PushFailure reason) async {
    if (!_still(gen)) return;
    await _fallBack(gen, serverPushEnabled: true, retry: reason == PushFailure.network, clearEndpoint: true);
  }

  Future<void> _onUnregistered(int gen) async {
    if (!_still(gen)) return;
    await _fallBack(gen, serverPushEnabled: true, clearEndpoint: true);
  }

  void _scheduleRetry(int gen) {
    _cancelRetryTimer();
    final delay = _retryDelay ?? const Duration(minutes: 1);
    final doubled = delay * 2;
    _retryDelay = doubled > const Duration(minutes: 30) ? const Duration(minutes: 30) : doubled;
    final scheduler = ref.read(publishSchedulerProvider);
    _cancelRetry = scheduler(delay, () {
      _cancelRetry = null;
      if (!_still(gen)) return;
      unawaited(_retryRegistration(gen));
    });
  }

  Future<void> _retryRegistration(int gen) async {
    if (!_still(gen)) return;
    final vapid = _vapid;
    if (vapid == null) {
      // The server never answered with its key, so registration has not started yet.
      await _activate(gen, ref.read(platformProvider));
      return;
    }
    try {
      await ref.read(unifiedPushProvider).register(vapid: vapid);
    } on Object {
      if (!_still(gen)) return;
      _retryPending = true;
      _scheduleRetry(gen);
    }
  }

  void _retryOnForeground() {
    if (!_retryPending || !_active) return;
    final gen = _generation;
    _cancelRetryTimer();
    if (!_still(gen)) return;
    unawaited(_retryRegistration(gen));
  }

  /// Stops polling first, deletes the device when [deleteRemote] is set and it belongs to the
  /// current server, unregisters UnifiedPush on Android, and clears stored push state. Safe to
  /// call twice.
  Future<void> deregisterAndStop({required bool deleteRemote}) async {
    if (_deregistered) return;
    _deregistered = true;
    _active = false;
    _activeKey = null;
    final gen = ++_generation;
    _cancelRetryTimer();
    _retryPending = false;
    _retryDelay = null;
    _vapid = null;
    _pollingEnabled = false;
    if (!ref.mounted) return;
    await deregisterPushAndStop(ref, deleteRemote: deleteRemote);
    if (!_still(gen)) return;
    _setState(const PushState.inactive());
  }
}

final pushControllerProvider = NotifierProvider<PushController, PushState>(PushController.new);

/// The one sign-out path: push cleanup first, while the access token still works, then the
/// session manager's sign-out. Takes a [Ref] because the server switcher has no WidgetRef.
class SignOutController {
  SignOutController(this._ref);
  final Ref _ref;

  Future<void> signOut({bool deleteRemote = true}) async {
    try {
      if (_ref.read(pushControllerProvider.exists)) {
        await _ref.read(pushControllerProvider.notifier).deregisterAndStop(deleteRemote: deleteRemote);
      } else {
        await deregisterPushAndStop(_ref, deleteRemote: deleteRemote);
      }
    } on Object {
      // Push cleanup is best effort; sign-out still goes on.
    }
    final manager = _ref.read(sessionManagerProvider).value;
    if (manager != null) await manager.signOut();
  }
}

final signOutControllerProvider = Provider<SignOutController>(SignOutController.new);

class NotificationPermissionState {
  const NotificationPermissionState({required this.granted, required this.asked});
  final bool granted;

  /// Whether the one-time prompt has been shown on this device.
  final bool asked;

  @override
  bool operator ==(Object other) =>
      other is NotificationPermissionState && other.granted == granted && other.asked == asked;

  @override
  int get hashCode => Object.hash(granted, asked);
}

/// Asks for the notification permission once, when the shell first shows for a finished setup,
/// and keeps [granted] current when the app returns to the foreground.
class NotificationPermissionController extends Notifier<NotificationPermissionState> {
  bool _asking = false;

  @override
  NotificationPermissionState build() {
    final prefs = ref.watch(preferencesProvider);
    final asked = prefs.notificationPermissionAsked;
    ref.listen<bool>(appForegroundProvider, (previous, next) {
      if (next && previous != true) unawaited(_refreshGranted());
    });
    if (asked) unawaited(_refreshGranted());
    return NotificationPermissionState(granted: false, asked: asked);
  }

  bool get granted => state.granted;
  bool get asked => state.asked;

  Future<void> _refreshGranted() async {
    if (_asking) return;
    try {
      final granted = await ref.read(localNotificationsProvider).permissionGranted();
      if (!ref.mounted) return;
      final asked = state.asked || ref.read(preferencesProvider).notificationPermissionAsked;
      state = NotificationPermissionState(granted: granted, asked: asked);
    } on Object {
      // Keep the last known answer.
    }
  }

  /// Does nothing once the prompt has been asked on this device.
  Future<bool> askOnce() async {
    final prefs = ref.read(preferencesProvider);
    if (state.asked || prefs.notificationPermissionAsked) return state.granted;
    if (_asking) return state.granted;
    _asking = true;
    try {
      final local = ref.read(localNotificationsProvider);
      try {
        await local.initialize();
      } on Object {
        // Registration still runs even without local notifications.
      }
      var granted = false;
      try {
        granted = await local.permissionGranted();
      } on Object {
        granted = false;
      }
      // Stored before asking: Android can recreate the activity while the prompt is open, and the
      // restarted app would otherwise ask again. Alerts still offers "Turn on".
      await prefs.setNotificationPermissionAsked(true);
      if (!granted) {
        try {
          granted = await local.requestPermission();
        } on Object {
          granted = false;
        }
      }
      if (!ref.mounted) return granted;
      state = NotificationPermissionState(granted: granted, asked: true);
      return granted;
    } finally {
      _asking = false;
    }
  }

  /// Asks again from the Alerts card's "Turn on" button.
  Future<bool> requestPermission() async {
    final local = ref.read(localNotificationsProvider);
    var granted = false;
    try {
      granted = await local.requestPermission();
    } on Object {
      granted = false;
    }
    if (ref.mounted) {
      final asked = state.asked || ref.read(preferencesProvider).notificationPermissionAsked;
      state = NotificationPermissionState(granted: granted, asked: asked);
    }
    return granted;
  }
}

final notificationPermissionProvider = NotifierProvider<NotificationPermissionController, NotificationPermissionState>(
  NotificationPermissionController.new,
);

/// Whether the shell is showing for an active user whose first-run setup is finished, so the
/// notification permission prompt may be asked now.
final notificationPromptReadyProvider = Provider<bool>((ref) {
  final target = gateTarget(
    startup: ref.watch(sessionManagerProvider),
    session: ref.watch(sessionStateProvider),
    me: ref.watch(meProvider),
    serverChosen: ref.watch(serverChosenProvider),
  );
  if (target != GateTarget.shell) return false;
  final prefs = ref.watch(userPreferencesProvider);
  return prefs is AsyncData<PreferencesDto> && prefs.value.setupCompletedAt != null;
});
