import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_timezone/flutter_timezone.dart';
import 'package:postit/api/exports.dart';
import 'package:postit/state/providers.dart';
import 'package:timezone/data/latest_all.dart' as tz_data;
import 'package:timezone/timezone.dart' as tz;

const defaultZone = 'UTC';

bool _timeZonesInitialized = false;

/// Loads the full IANA database (`latest_all`, including older names clients may send).
void ensureTimeZonesInitialized() {
  if (_timeZonesInitialized) return;
  tz_data.initializeTimeZones();
  _timeZonesInitialized = true;
}

Future<String?> _readDeviceZone() async {
  ensureTimeZonesInitialized();
  try {
    final info = await FlutterTimezone.getLocalTimezone();
    final id = info.identifier;
    if (id.isEmpty || !tz.timeZoneDatabase.locations.containsKey(id)) return null;
    return id;
  } on Object {
    return null;
  }
}

/// The device's IANA zone, or null when it names none the database knows. Overridden in tests.
final deviceZoneProvider = FutureProvider<String?>((ref) => _readDeviceZone());

class UserPreferencesNotifier extends AsyncNotifier<PreferencesDto> {
  bool _adoptionAttempted = false;

  @override
  Future<PreferencesDto> build() {
    _adoptionAttempted = false;
    return ref.watch(meRepositoryProvider).getPreferences();
  }

  Future<PreferencesDto> _current() async {
    final loaded = state.value;
    if (loaded != null) return loaded;
    return ref.read(userPreferencesProvider.future);
  }

  Future<void> _save(UpdatePreferences body) async {
    final saved = await ref.read(meRepositoryProvider).updatePreferences(body);
    state = AsyncData(saved);
  }

  Future<void> _saveCalendar(Map<String, Object?> body) async {
    final saved = await ref.read(meRepositoryProvider).updateCalendarWeek(body);
    state = AsyncData(saved);
  }

  Future<void> updateTimezone(String zone) => _save(UpdatePreferences(timezone: zone));

  Future<void> updateWeekStartsOn(WeekdayDto? day) => _saveCalendar({'week_starts_on': day?.toJson()});

  Future<void> updateWorkDays(List<WeekdayDto>? days) async {
    if (days != null && days.isEmpty) return;
    await _saveCalendar({'work_days': days?.map((day) => day.toJson()).toList()});
  }

  Future<void> updateEmailNotifications(bool on) => _save(UpdatePreferences(emailNotifications: on));

  Future<void> updateCommentDigest(bool on) => _save(UpdatePreferences(commentDigest: on));

  Future<void> updateSwitch(NotificationKind kind, {bool? email, bool? push}) => _save(
    UpdatePreferences(
      switches: [KindSwitchUpdate(kind: kind, email: email, push: push)],
    ),
  );

  /// Saves the device zone once while none is saved. A saved zone, UTC included, is never replaced;
  /// a failure is silent and the next sign-in tries again.
  Future<void> adoptDeviceTimezone() async {
    if (_adoptionAttempted) return;
    _adoptionAttempted = true;
    try {
      final current = await _current();
      if (current.timezone != null) return;
      final device = await ref.read(deviceZoneProvider.future);
      if (device == null || device.isEmpty) return;
      await _save(UpdatePreferences(deviceTimezone: device));
    } on Object {
      // Silent: the device zone stays in use, and nothing is shown.
    }
  }
}

final userPreferencesProvider = AsyncNotifierProvider<UserPreferencesNotifier, PreferencesDto>(
  UserPreferencesNotifier.new,
);

/// The saved zone (UTC included), else the device's, else UTC.
final zoneProvider = Provider<String>((ref) {
  final saved = ref.watch(userPreferencesProvider).value?.timezone;
  if (saved != null && saved.isNotEmpty) return saved;
  final device = ref.watch(deviceZoneProvider).value;
  if (device != null && device.isNotEmpty) return device;
  return defaultZone;
});
