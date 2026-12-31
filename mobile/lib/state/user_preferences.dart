import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_timezone/flutter_timezone.dart';
import 'package:postit/api/exports.dart';
import 'package:postit/data/auth/not_signed_in.dart';
import 'package:postit/data/auth/session_manager.dart';
import 'package:postit/data/repositories/me_repository.dart';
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
  Future<void> _lastSave = Future.value();

  @override
  Future<PreferencesDto> build() async {
    final status = ref.watch(sessionStateProvider.select((s) => s.status));
    _adoptionAttempted = false;
    if (status != SessionStatus.signedIn) throw const NotSignedIn();
    return ref.watch(meRepositoryProvider).getPreferences();
  }

  /// Saves one change at a time, in the order they were made: each answer holds every preference,
  /// so an older one arriving late would undo a newer change on screen.
  Future<PreferencesDto> _inOrder(Future<PreferencesDto> Function(MeRepository me) save) {
    final previous = _lastSave;
    final mine = () async {
      await previous;
      final saved = await save(ref.read(meRepositoryProvider));
      state = AsyncData(saved);
      return saved;
    }();
    _lastSave = mine.then((_) {}, onError: (Object _) {});
    return mine;
  }

  Future<PreferencesDto> _save(UpdatePreferences body) => _inOrder((me) => me.updatePreferences(body));

  Future<void> _saveCalendar(Map<String, Object?> body) => _inOrder((me) => me.updateCalendarWeek(body));

  Future<void> updateTimezone(String zone) => _save(UpdatePreferences(timezone: zone));

  Future<void> updateWeekStartsOn(WeekdayDto? day) => _saveCalendar({'week_starts_on': day?.toJson()});

  Future<void> updateWorkDays(List<WeekdayDto>? days) async {
    if (days != null && days.isEmpty) return;
    await _saveCalendar({'work_days': days?.map((day) => day.toJson()).toList()});
  }

  Future<void> updateEmailNotifications(bool on) => _save(UpdatePreferences(emailNotifications: on));

  Future<void> updateCommentDigest(bool on) => _save(UpdatePreferences(commentDigest: on));

  Future<void> updateStoreAiPrompts(bool on) => _save(UpdatePreferences(storeAiPrompts: on));

  Future<void> updateSwitch(NotificationKind kind, {bool? email, bool? push}) => _save(
    UpdatePreferences(
      switches: [KindSwitchUpdate(kind: kind, email: email, push: push)],
    ),
  );

  /// Records that first-run setup is finished. When no zone is saved, the device zone is adopted
  /// once right after, so a fresh user's time zone step stays undone until setup is done.
  Future<void> completeSetup() async {
    final saved = await _save(UpdatePreferences(setupCompleted: true));
    if (ref.mounted && saved.timezone == null) {
      _adoptionAttempted = false;
      await adoptDeviceTimezone();
    }
  }

  Future<void> dismissChecklist() => _save(UpdatePreferences(checklistDismissed: true));

  /// Saves the device zone once while none is saved and setup is finished. A saved zone, UTC
  /// included, is never replaced; a failure is silent and the next sign-in tries again.
  Future<void> adoptDeviceTimezone() async {
    if (_adoptionAttempted) return;
    _adoptionAttempted = true;
    try {
      final current = await future;
      if (current.timezone != null || current.setupCompletedAt == null) return;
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

/// The saved zone (UTC included), else the device's, else UTC. Only loaded preferences count: while
/// another user's load, the ones before them are not theirs.
final zoneProvider = Provider<String>((ref) {
  final saved = switch (ref.watch(userPreferencesProvider)) {
    AsyncData(:final value) => value.timezone,
    _ => null,
  };
  if (saved != null && saved.isNotEmpty) return saved;
  final device = ref.watch(deviceZoneProvider).value;
  if (device != null && device.isNotEmpty) return device;
  return defaultZone;
});
