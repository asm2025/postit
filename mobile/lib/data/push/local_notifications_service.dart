import 'dart:async';
import 'dart:io' show Platform;
import 'dart:ui' show Locale;

import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:postit/data/push/push_payload.dart';
import 'package:postit/l10n/gen/app_localizations.dart';

/// The fixed notification ID of the periodic unread summary, so later polls replace it.
const unreadSummaryNotificationId = 0x7f5a0001;

/// The Android channel every postit notification is posted to.
const notificationsChannelId = 'postit_alerts';

/// The device's local notifications, behind a seam so tests never touch platform channels.
abstract interface class LocalNotificationsGateway {
  Future<void> initialize();

  /// Whether the app may show notifications right now.
  Future<bool> permissionGranted();

  /// Asks the user for notification permission and reports the answer.
  Future<bool> requestPermission();

  /// Shows the notification for one push message; tapping it opens [PushMessagePayload.id].
  Future<void> showPush(PushMessagePayload message);

  /// Shows the one replaceable notification for new unread alerts; tapping it opens Alerts.
  Future<void> showUnreadSummary({required String title, required String body});

  /// The payload of the notification that launched the app, if any.
  Future<String?> getLaunchPayload();

  /// Payloads of notifications tapped while the app runs.
  Stream<String> get taps;
}

class FlutterLocalNotificationsGateway implements LocalNotificationsGateway {
  FlutterLocalNotificationsGateway({FlutterLocalNotificationsPlugin? plugin})
    : _plugin = plugin ?? FlutterLocalNotificationsPlugin();

  final FlutterLocalNotificationsPlugin _plugin;
  final _taps = StreamController<String>.broadcast();
  Future<void>? _initializing;

  @override
  Future<void> initialize() => _initializing ??= _initialize();

  Future<void> _initialize() async {
    try {
      final l = lookupAppLocalizations(const Locale('en'));
      await _plugin.initialize(
        settings: const InitializationSettings(
          android: AndroidInitializationSettings('ic_stat_postit'),
          iOS: DarwinInitializationSettings(
            requestAlertPermission: false,
            requestBadgePermission: false,
            requestSoundPermission: false,
          ),
        ),
        onDidReceiveNotificationResponse: (response) {
          final payload = response.payload;
          if (payload != null && payload.isNotEmpty) _taps.add(payload);
        },
      );
      if (Platform.isAndroid) {
        await _plugin
            .resolvePlatformSpecificImplementation<AndroidFlutterLocalNotificationsPlugin>()
            ?.createNotificationChannel(
              AndroidNotificationChannel(
                notificationsChannelId,
                l.alerts_channel_name,
                description: l.alerts_channel_description,
                importance: Importance.high,
              ),
            );
      }
    } on Object {
      _initializing = null;
      // No platform implementation (tests, unsupported platforms): local notifications stay off.
    }
  }

  NotificationDetails _details() {
    final l = lookupAppLocalizations(const Locale('en'));
    return NotificationDetails(
      android: AndroidNotificationDetails(
        notificationsChannelId,
        l.alerts_channel_name,
        channelDescription: l.alerts_channel_description,
        importance: Importance.high,
        priority: Priority.high,
      ),
      iOS: const DarwinNotificationDetails(presentAlert: true, presentBadge: true, presentSound: true),
    );
  }

  @override
  Future<bool> permissionGranted() async {
    try {
      if (Platform.isAndroid) {
        return await _plugin
                .resolvePlatformSpecificImplementation<AndroidFlutterLocalNotificationsPlugin>()
                ?.areNotificationsEnabled() ??
            false;
      }
      if (Platform.isIOS) {
        final options = await _plugin
            .resolvePlatformSpecificImplementation<IOSFlutterLocalNotificationsPlugin>()
            ?.checkPermissions();
        return options?.isEnabled ?? false;
      }
    } on Object {
      // Treat an unavailable platform as not granted.
    }
    return false;
  }

  @override
  Future<bool> requestPermission() async {
    try {
      if (Platform.isAndroid) {
        return await _plugin
                .resolvePlatformSpecificImplementation<AndroidFlutterLocalNotificationsPlugin>()
                ?.requestNotificationsPermission() ??
            false;
      }
      if (Platform.isIOS) {
        return await _plugin
                .resolvePlatformSpecificImplementation<IOSFlutterLocalNotificationsPlugin>()
                ?.requestPermissions(alert: true, badge: true, sound: true) ??
            false;
      }
    } on Object {
      // Treat an unavailable platform as refused.
    }
    return false;
  }

  @override
  Future<void> showPush(PushMessagePayload message) => _show(
    id: notificationIdForTag(message.tag),
    title: message.title,
    body: message.body,
    payload: encodeTapPayload(OpenNotification(message.id)),
  );

  @override
  Future<void> showUnreadSummary({required String title, required String body}) =>
      _show(id: unreadSummaryNotificationId, title: title, body: body, payload: encodeTapPayload(const OpenAlerts()));

  Future<void> _show({required int id, required String title, required String body, required String payload}) async {
    try {
      await initialize();
      await _plugin.show(id: id, title: title, body: body, notificationDetails: _details(), payload: payload);
    } on Object {
      // Showing a notification must never break the app or the background run.
    }
  }

  @override
  Future<String?> getLaunchPayload() async {
    try {
      await initialize();
      final details = await _plugin.getNotificationAppLaunchDetails();
      if (details?.didNotificationLaunchApp != true) return null;
      return details?.notificationResponse?.payload;
    } on Object {
      return null;
    }
  }

  @override
  Stream<String> get taps => _taps.stream;
}

final localNotificationsProvider = Provider<LocalNotificationsGateway>((ref) => FlutterLocalNotificationsGateway());
