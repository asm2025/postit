import 'dart:ui' show Color;

import 'package:postit/api/exports.dart';
import 'package:postit/state/calendar.dart';
import 'package:postit/state/user_preferences.dart' show ensureTimeZonesInitialized;
import 'package:postit/ui/format.dart';
import 'package:postit/ui/widgets/schedule_input.dart';
import 'package:timezone/timezone.dart' as tz;

/// The calendar's four views.
enum CalendarView { agenda, month, week, workweek }

const agendaChunkDays = 30;

DateTime _day(DateTime value) => DateTime.utc(value.year, value.month, value.day);

DateTime _addDays(DateTime day, int days) => DateTime.utc(day.year, day.month, day.day + days);

String _two(int value) => value.toString().padLeft(2, '0');

String _ymd(DateTime day) => '${day.year.toString().padLeft(4, '0')}-${_two(day.month)}-${_two(day.day)}';

String _hms(DateTime time) => '${_two(time.hour)}:${_two(time.minute)}:${_two(time.second)}';

/// The weekday of a plain date, Sunday first, matching the web calendar.
int _weekdayIndex(DateTime utcDay) => _day(utcDay).weekday % 7;

int? _weekdayIndexOf(WeekdayDto day) => switch (day.toJson()) {
  'sunday' => 0,
  'monday' => 1,
  'tuesday' => 2,
  'wednesday' => 3,
  'thursday' => 4,
  'friday' => 5,
  'saturday' => 6,
  _ => null,
};

int _weekdayNumberOf(WeekdayDto day) => _weekdayIndexOf(day) ?? 0;

/// The plain UTC calendar date of [instant] in [zone].
DateTime dayInZone(DateTime instant, String zone) {
  final wall = wallTime(instant, zone);
  return DateTime.utc(wall.year, wall.month, wall.day);
}

/// The UTC instant of local midnight at the start of [utcDay] in [zone].
DateTime startOfDayUtc(DateTime utcDay, String zone) => dayBounds(utcDay, zone).start;

/// The `[from, to)` UTC instants of a run of plain UTC days in [zone].
({DateTime from, DateTime to}) rangeOfDays(List<DateTime> utcDays, String zone) {
  final first = _day(utcDays.first);
  final last = _day(utcDays.last);
  return (from: startOfDayUtc(first, zone), to: startOfDayUtc(_addDays(last, 1), zone));
}

/// [chunks] consecutive 30-day agenda ranges in [zone].
List<({DateTime from, DateTime to})> agendaChunkRanges(DateTime anchorUtcDay, int chunks, String zone) {
  final anchor = _day(anchorUtcDay);
  return [
    for (var i = 0; i < chunks; i++)
      rangeOfDays(viewDays(CalendarView.agenda, _addDays(anchor, i * agendaChunkDays), WeekdayDto.sunday), zone),
  ];
}

/// The days a view shows: the 6-week month grid, a week (Work week keeps all
/// seven for loading), or 30 agenda days.
List<DateTime> viewDays(CalendarView view, DateTime anchorUtcDay, WeekdayDto firstDay) {
  final anchor = _day(anchorUtcDay);
  if (view == CalendarView.agenda) {
    return [for (var i = 0; i < agendaChunkDays; i++) _addDays(anchor, i)];
  }
  if (view == CalendarView.week || view == CalendarView.workweek) {
    final offset = (_weekdayIndex(anchor) - _weekdayNumberOf(firstDay) + 7) % 7;
    final start = _addDays(anchor, -offset);
    return [for (var i = 0; i < 7; i++) _addDays(start, i)];
  }
  final first = DateTime.utc(anchor.year, anchor.month, 1);
  final offset = (_weekdayIndex(first) - _weekdayNumberOf(firstDay) + 7) % 7;
  final start = _addDays(first, -offset);
  return [for (var i = 0; i < 42; i++) _addDays(start, i)];
}

/// The anchor after moving [step] view units.
DateTime shiftAnchor(CalendarView view, DateTime anchorUtcDay, int step) {
  final anchor = _day(anchorUtcDay);
  if (view == CalendarView.week || view == CalendarView.workweek) return _addDays(anchor, 7 * step);
  if (view == CalendarView.agenda) return _addDays(anchor, agendaChunkDays * step);
  return DateTime.utc(anchor.year, anchor.month + step, 1);
}

/// The first and last day the toolbar title names: for the work week, its first
/// and last work day.
({DateTime first, DateTime last}) periodBounds(
  CalendarView view,
  DateTime anchorUtcDay,
  WeekdayDto firstDay,
  List<WeekdayDto> workDays,
) {
  final anchor = _day(anchorUtcDay);
  if (view == CalendarView.month) {
    return (first: DateTime.utc(anchor.year, anchor.month, 1), last: DateTime.utc(anchor.year, anchor.month + 1, 0));
  }
  if (view == CalendarView.week || view == CalendarView.workweek) {
    final days = viewDays(view, anchor, firstDay);
    final shown = view == CalendarView.workweek
        ? [
            for (final day in days)
              if (workDays.any((workDay) => _weekdayIndexOf(workDay) == _weekdayIndex(day))) day,
          ]
        : days;
    return (first: shown.isNotEmpty ? shown.first : days.first, last: shown.isNotEmpty ? shown.last : days.last);
  }
  return (first: anchor, last: _addDays(anchor, agendaChunkDays - 1));
}

/// The work days rotated so the week opens on [firstDay].
List<WeekdayDto> orderedWorkDays(WeekdayDto firstDay, List<WeekdayDto> workDays) {
  final start = _weekdayNumberOf(firstDay);
  int offsetOf(WeekdayDto day) {
    final index = _weekdayIndexOf(day);
    return index == null ? 7 : (index - start + 7) % 7;
  }

  final indexed = workDays.asMap().entries.toList()
    ..sort((a, b) {
      final byOffset = offsetOf(a.value).compareTo(offsetOf(b.value));
      return byOffset != 0 ? byOffset : a.key.compareTo(b.key);
    });
  return [for (final entry in indexed) entry.value];
}

/// The posts that fall on a day of the week hidden by the work days.
int hiddenWorkWeekPosts(List<CalendarDayItem> items, List<DateTime> weekDays, List<WeekdayDto> workDays, String zone) {
  final work = {for (final day in workDays) _weekdayIndexOf(day)};
  final hidden = <int>{
    for (final day in weekDays)
      if (!work.contains(_weekdayIndex(day))) _day(day).millisecondsSinceEpoch,
  };
  var count = 0;
  for (final entry in items) {
    if (hidden.contains(dayInZone(entry.item.scheduledAt, zone).millisecondsSinceEpoch)) count += 1;
  }
  return count;
}

/// Moves a post's wall-clock time to [targetUtcDay] in [zone], keeping a time a
/// clock change skips or repeats for the server to validate.
ScheduleLocal dragTargetDay(DateTime scheduledAt, DateTime targetUtcDay, String zone) {
  final wall = wallTime(scheduledAt, zone);
  return ScheduleLocal(local: '${_ymd(targetUtcDay)}T${_hms(wall)}', zone: zone);
}

final _localPattern = RegExp(r'^(\d{4})-(\d{2})-(\d{2})T(\d{2}):(\d{2})(?::(\d{2}))?$');

class _LocalParts {
  const _LocalParts(this.year, this.month, this.day, this.hour, this.minute, this.second);
  final int year;
  final int month;
  final int day;
  final int hour;
  final int minute;
  final int second;
}

_LocalParts? _parseLocal(String local) {
  final m = _localPattern.firstMatch(local);
  if (m == null) return null;
  final year = int.parse(m.group(1)!);
  final month = int.parse(m.group(2)!);
  final day = int.parse(m.group(3)!);
  final hour = int.parse(m.group(4)!);
  final minute = int.parse(m.group(5)!);
  final second = int.parse(m.group(6) ?? '0');
  if (month < 1 || month > 12 || day < 1 || day > 31 || hour > 23 || minute > 59 || second > 59) return null;
  final calendar = DateTime.utc(year, month, day);
  if (calendar.year != year || calendar.month != month || calendar.day != day) return null;
  return _LocalParts(year, month, day, hour, minute, second);
}

/// Every instant a wall-clock time stands for in its zone; empty when the time
/// does not exist or the zone is unknown.
List<DateTime> _wallInstants(ScheduleLocal at) {
  final parts = _parseLocal(at.local);
  if (parts == null) return const [];
  ensureTimeZonesInitialized();
  final tz.Location location;
  try {
    location = tz.getLocation(at.zone);
  } on Object {
    return const [];
  }
  final asUtc = DateTime.utc(parts.year, parts.month, parts.day, parts.hour, parts.minute, parts.second);
  // Offsets in force around the wall time cover both sides of a clock change.
  final offsets = <int>{};
  for (final shift in const [-24, -18, -12, -6, 0, 6, 12, 18, 24]) {
    offsets.add(tz.TZDateTime.from(asUtc.add(Duration(hours: shift)), location).timeZoneOffset.inMilliseconds);
  }
  final wanted = '${_ymd(asUtc)}T${_hms(asUtc)}';
  final found = <DateTime>{};
  for (final offset in offsets) {
    final candidate = asUtc.subtract(Duration(milliseconds: offset));
    final wall = tz.TZDateTime.from(candidate, location);
    if ('${_ymd(wall)}T${_hms(wall)}' == wanted) found.add(candidate);
  }
  return found.toList()..sort();
}

/// Whether a wall time is at or before [now]. An ambiguous time is past only
/// when all its instants are; a nonexistent gap time is not past, so the server
/// reports `schedule_time_nonexistent` instead.
bool isPastWallTime(ScheduleLocal at, DateTime now) {
  final instants = _wallInstants(at);
  if (instants.isEmpty) return false;
  final nowUtc = now.toUtc();
  return instants.every((instant) => !instant.isAfter(nowUtc));
}

/// Where a dropped post is drawn while its move is pending: the instant of
/// [at], or for a skipped wall time the instant after the gap. Null only for
/// malformed text or an unknown zone.
DateTime? dropInstant(ScheduleLocal at) {
  final direct = scheduleInstant(at);
  if (direct != null) return direct;
  final parts = _parseLocal(at.local);
  if (parts == null) return null;
  ensureTimeZonesInitialized();
  final tz.Location location;
  try {
    location = tz.getLocation(at.zone);
  } on Object {
    return null;
  }
  try {
    return tz.TZDateTime(location, parts.year, parts.month, parts.day, parts.hour, parts.minute, parts.second).toUtc();
  } on Object {
    return null;
  }
}

/// The wall time (`YYYY-MM-DDTHH:MM`) a clicked Month day starts a post at:
/// 9:00, or the next quarter hour once 9:00 has passed today, or null when it
/// starts none.
String? slotTimeForDay(DateTime utcDay, String zone, DateTime now) {
  final day = _ymd(utcDay);
  final today = _ymd(dayInZone(now, zone));
  if (day.compareTo(today) < 0) return null;
  if (day.compareTo(today) > 0) return '${day}T09:00';
  final nine = scheduleInstant(ScheduleLocal(local: '${day}T09:00:00', zone: zone));
  if (nine != null && nine.isAfter(now.toUtc())) return '${day}T09:00';
  final wall = wallTime(now, zone);
  final next = ((wall.hour * 60 + wall.minute) ~/ 15 + 1) * 15;
  if (next >= 24 * 60) return null;
  return '${day}T${_two(next ~/ 60)}:${_two(next % 60)}';
}

/// A post's link, only when its scheme is http or https.
String? safeCalendarLink(String? raw) {
  if (raw == null || raw.isEmpty) return null;
  final uri = Uri.tryParse(raw);
  if (uri == null) return null;
  final scheme = uri.scheme.toLowerCase();
  if (scheme != 'http' && scheme != 'https') return null;
  if (uri.host.isEmpty) return null;
  return raw;
}

final _hexColor = RegExp(r'^#([0-9a-fA-F]{6})$');

/// A campaign's `#RRGGBB` color, or null for anything else.
Color? parseCampaignColor(String? hex) {
  if (hex == null) return null;
  final match = _hexColor.firstMatch(hex);
  if (match == null) return null;
  return Color(0xFF000000 | int.parse(match.group(1)!, radix: 16));
}
