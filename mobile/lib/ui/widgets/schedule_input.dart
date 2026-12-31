import 'package:material_ui/material_ui.dart';
import 'package:postit/api/exports.dart';
import 'package:postit/l10n/gen/app_localizations.dart';
import 'package:postit/state/user_preferences.dart' show ensureTimeZonesInitialized;
import 'package:postit/ui/format.dart';
import 'package:timezone/timezone.dart' as tz;

/// A time to publish at: a wall-clock time in a zone, or an exact instant (once an ambiguous
/// time is resolved).
sealed class ScheduleValue {
  const ScheduleValue();
}

final class ScheduleLocal extends ScheduleValue {
  const ScheduleLocal({required this.local, required this.zone});
  final String local;
  final String zone;

  @override
  bool operator ==(Object other) => other is ScheduleLocal && other.local == local && other.zone == zone;

  @override
  int get hashCode => Object.hash(local, zone);

  @override
  String toString() => 'ScheduleLocal($local, $zone)';
}

final class ScheduleInstant extends ScheduleValue {
  const ScheduleInstant(this.rfc3339);
  final String rfc3339;

  @override
  bool operator ==(Object other) => other is ScheduleInstant && other.rfc3339 == rfc3339;

  @override
  int get hashCode => rfc3339.hashCode;

  @override
  String toString() => 'ScheduleInstant($rfc3339)';
}

String _withSeconds(String local) => RegExp(r'T\d{2}:\d{2}$').hasMatch(local) ? '$local:00' : local;

/// The request's `at`: a local time with its zone, or an RFC 3339 string.
ScheduleInput toScheduleInput(ScheduleValue value) => switch (value) {
  ScheduleLocal(:final local, :final zone) => ScheduleInputObject(local: _withSeconds(local), zone: zone),
  ScheduleInstant(:final rfc3339) => ScheduleInputString(DateTime.parse(rfc3339).toUtc()),
};

/// The instant for a time that happens twice when the clocks go back, once the user picked an
/// offset (`±HH:MM`, from the violation's `earliest_offset` or `latest_offset`).
ScheduleValue resolveAmbiguous(String local, String offset) => ScheduleInstant('${_withSeconds(local)}$offset');

final _localPattern = RegExp(r'^(\d{4})-(\d{2})-(\d{2})T(\d{2}):(\d{2})(?::(\d{2}))?$');

/// The fields of a local wall-clock time (`YYYY-MM-DDTHH:MM[:SS]`).
class WallTimeParts {
  const WallTimeParts(this.year, this.month, this.day, this.hour, this.minute, this.second);
  final int year;
  final int month;
  final int day;
  final int hour;
  final int minute;
  final int second;
}

/// Parses `YYYY-MM-DDTHH:MM[:SS]` into its fields, or null when the text is not
/// one or names a day that does not exist.
WallTimeParts? parseWallTime(String local) {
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
  return WallTimeParts(year, month, day, hour, minute, second);
}

/// The moment a value stands for, in UTC, or null when it is not a complete time or its local
/// wall-clock time does not exist in the zone.
DateTime? scheduleInstant(ScheduleValue? value) {
  if (value == null) return null;
  if (value is ScheduleInstant) {
    final parsed = DateTime.tryParse(value.rfc3339);
    return parsed?.toUtc();
  }
  if (value is! ScheduleLocal) return null;
  final parts = parseWallTime(value.local);
  if (parts == null) return null;
  ensureTimeZonesInitialized();
  final tz.Location location;
  try {
    location = tz.getLocation(value.zone);
  } on Object {
    return null;
  }
  try {
    final local = tz.TZDateTime(location, parts.year, parts.month, parts.day, parts.hour, parts.minute, parts.second);
    final back = tz.TZDateTime.from(local.toUtc(), location);
    if (back.year != parts.year ||
        back.month != parts.month ||
        back.day != parts.day ||
        back.hour != parts.hour ||
        back.minute != parts.minute ||
        back.second != parts.second) {
      return null;
    }
    return local.toUtc();
  } on Object {
    return null;
  }
}

String _two(int n) => n.toString().padLeft(2, '0');

/// A 48px date picker and time picker in [zone], with the zone named beside the time.
class ScheduleInputWidget extends StatefulWidget {
  const ScheduleInputWidget({super.key, required this.value, required this.onChange, required this.zone, this.min});

  final ScheduleValue? value;
  final ValueChanged<ScheduleValue?> onChange;
  final String zone;
  final DateTime? min;

  @override
  State<ScheduleInputWidget> createState() => _ScheduleInputWidgetState();
}

class _ScheduleInputWidgetState extends State<ScheduleInputWidget> {
  String _date = '';
  String _time = '';

  @override
  void initState() {
    super.initState();
    _syncFromValue();
  }

  @override
  void didUpdateWidget(covariant ScheduleInputWidget oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.value != oldWidget.value && widget.value != null) _syncFromValue();
  }

  void _syncFromValue() {
    final value = widget.value;
    if (value == null) {
      _date = '';
      _time = '';
      return;
    }
    if (value is ScheduleLocal) {
      final local = _withSeconds(value.local);
      _date = local.substring(0, 10);
      _time = local.substring(11, 16);
      return;
    }
    if (value is ScheduleInstant) {
      final parsed = DateTime.tryParse(value.rfc3339);
      if (parsed == null) {
        _date = '';
        _time = '';
        return;
      }
      final wall = wallTime(parsed, widget.zone);
      _date = '${wall.year.toString().padLeft(4, '0')}-${_two(wall.month)}-${_two(wall.day)}';
      _time = '${_two(wall.hour)}:${_two(wall.minute)}';
    }
  }

  DateTime _firstDate() {
    final min = widget.min;
    if (min == null) return DateTime(2020);
    final wall = wallTime(min, widget.zone);
    return DateTime(wall.year, wall.month, wall.day);
  }

  Future<void> _pickDate() async {
    final first = _firstDate();
    var initial = DateTime.tryParse(_date) ?? first;
    if (initial.isBefore(first)) initial = first;
    final picked = await showDatePicker(
      context: context,
      initialDate: initial,
      firstDate: first,
      lastDate: DateTime(2100, 12, 31),
    );
    if (picked == null || !mounted) return;
    setState(() => _date = '${picked.year.toString().padLeft(4, '0')}-${_two(picked.month)}-${_two(picked.day)}');
    _emit();
  }

  Future<void> _pickTime() async {
    final parts = _time.split(':');
    final initial = TimeOfDay(
      hour: parts.length == 2 ? int.tryParse(parts[0]) ?? 9 : 9,
      minute: parts.length == 2 ? int.tryParse(parts[1]) ?? 0 : 0,
    );
    final picked = await showTimePicker(
      context: context,
      initialTime: initial,
      initialEntryMode: TimePickerEntryMode.input,
    );
    if (picked == null || !mounted) return;
    setState(() => _time = '${_two(picked.hour)}:${_two(picked.minute)}');
    _emit();
  }

  void _emit() {
    if (_date.isNotEmpty && _time.isNotEmpty) {
      widget.onChange(ScheduleLocal(local: '${_date}T$_time:00', zone: widget.zone));
    } else {
      widget.onChange(null);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final text = Theme.of(context).textTheme;
    final parsedDate = DateTime.tryParse(_date);
    final dateLabel = parsedDate == null ? '—' : formatDate(context, parsedDate, pattern: 'MMM d, y');
    final timeStyle = text.bodyMedium?.copyWith(
      fontFamily: 'JetBrainsMono',
      fontFeatures: const [FontFeature.tabularFigures()],
    );
    return Wrap(
      spacing: 12,
      runSpacing: 8,
      crossAxisAlignment: WrapCrossAlignment.end,
      children: [
        Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(l.schedule_date, style: text.labelSmall),
            const SizedBox(height: 4),
            OutlinedButton(
              key: const ValueKey('schedule-date'),
              style: OutlinedButton.styleFrom(minimumSize: const Size(132, 48)),
              onPressed: _pickDate,
              child: Text(dateLabel),
            ),
          ],
        ),
        Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(l.schedule_time, style: text.labelSmall),
            const SizedBox(height: 4),
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                OutlinedButton(
                  key: const ValueKey('schedule-time'),
                  style: OutlinedButton.styleFrom(minimumSize: const Size(96, 48)),
                  onPressed: _pickTime,
                  child: Text(_time.isEmpty ? '—' : _time, style: timeStyle, textDirection: TextDirection.ltr),
                ),
                const SizedBox(width: 8),
                Flexible(
                  child: Text(
                    l.schedule_zone_label(widget.zone),
                    key: const ValueKey('schedule-zone'),
                    style: text.labelSmall,
                  ),
                ),
              ],
            ),
          ],
        ),
      ],
    );
  }
}
