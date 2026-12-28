import 'dart:math' as math;

import 'package:flutter/widgets.dart';
import 'package:intl/intl.dart';
import 'package:postit/l10n/gen/app_localizations.dart';
import 'package:postit/state/user_preferences.dart' show ensureTimeZonesInitialized;
import 'package:timezone/timezone.dart' as tz;

String _tag(BuildContext context) => Localizations.localeOf(context).languageCode;

String formatNumber(BuildContext context, num value) => NumberFormat.decimalPattern(_tag(context)).format(value);

/// [value] as wall-clock time in [zone], or the device zone when [zone] is null or unknown.
DateTime wallTime(DateTime value, String? zone) {
  if (zone == null) return value.toLocal();
  ensureTimeZonesInitialized();
  try {
    return tz.TZDateTime.from(value.toUtc(), tz.getLocation(zone));
  } on Object {
    return value.toLocal();
  }
}

/// [pattern] is an intl skeleton or pattern; the default is a medium date. Shown in [zone], or
/// the device time zone when none is given.
String formatDate(BuildContext context, DateTime value, {String? pattern, String? zone}) {
  final tag = _tag(context);
  final format = pattern == null ? DateFormat.yMMMd(tag) : DateFormat(pattern, tag);
  return format.format(wallTime(value, zone));
}

/// "in 10 min" for future times; "just now", "5 minutes ago", "3 days ago" for past times, and
/// older than a week falls back to the date.
String formatRelative(BuildContext context, DateTime value, {DateTime? now, String? zone}) {
  final l = AppLocalizations.of(context);
  final current = now ?? DateTime.now();
  if (value.isAfter(current)) {
    final minutes = (value.difference(current).inSeconds / 60).ceil();
    return l.relative_in_minutes(math.max(1, minutes));
  }
  final diff = current.difference(value);
  final seconds = diff.inSeconds;
  if (seconds < 60) return l.relative_just_now;
  final text = switch (seconds) {
    < 3600 => l.relative_minutes_ago((seconds / 60).round()),
    < 86400 => l.relative_hours_ago((seconds / 3600).round()),
    < 7 * 86400 => l.relative_days_ago((seconds / 86400).round()),
    _ => formatDate(context, value, zone: zone),
  };
  return text;
}
