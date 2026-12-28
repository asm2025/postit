import 'dart:ui' show Locale, PlatformDispatcher;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/date_symbols.dart';
import 'package:intl/date_symbol_data_local.dart' as intl_data;
import 'package:postit/api/exports.dart';

/// The seven weekdays, Monday first.
final weekdaysMondayFirst = <WeekdayDto>[
  WeekdayDto.monday,
  WeekdayDto.tuesday,
  WeekdayDto.wednesday,
  WeekdayDto.thursday,
  WeekdayDto.friday,
  WeekdayDto.saturday,
  WeekdayDto.sunday,
];

final Map<String, DateSymbols> _intlSymbols = intl_data.dateTimeSymbolMap();

const _fridayStart = {'MV'};
const _saturdayStart = {'AF', 'BH', 'DJ', 'DZ', 'EG', 'IQ', 'IR', 'JO', 'KW', 'LY', 'OM', 'QA', 'SD', 'SY'};
const _sundayStart = {
  'AG',
  'AS',
  'BD',
  'BR',
  'BS',
  'BT',
  'BU',
  'BW',
  'BZ',
  'CA',
  'CO',
  'DM',
  'DO',
  'ET',
  'GT',
  'GU',
  'HK',
  'HN',
  'ID',
  'IL',
  'IN',
  'IS',
  'JM',
  'JP',
  'KE',
  'KH',
  'KR',
  'LA',
  'MH',
  'MM',
  'MO',
  'MT',
  'MX',
  'MZ',
  'NI',
  'NP',
  'PA',
  'PE',
  'PH',
  'PK',
  'PR',
  'PT',
  'PY',
  'RH',
  'SA',
  'SG',
  'SV',
  'TH',
  'TT',
  'TW',
  'UM',
  'US',
  'VE',
  'VI',
  'WS',
  'YD',
  'YE',
  'ZA',
  'ZW',
};
const _weekendThuFri = {'AF'};
const _weekendFri = {'IR'};
const _weekendFriSat = {'BH', 'DZ', 'EG', 'IL', 'IQ', 'JO', 'KW', 'LY', 'OM', 'QA', 'SA', 'SD', 'SY', 'YD', 'YE'};
const _weekendSun = {'IN', 'UG'};

const _fallbackWeek = (
  firstDay: WeekdayDto.sunday,
  workDays: <WeekdayDto>[
    WeekdayDto.monday,
    WeekdayDto.tuesday,
    WeekdayDto.wednesday,
    WeekdayDto.thursday,
    WeekdayDto.friday,
  ],
);

({WeekdayDto firstDay, List<WeekdayDto> workDays}) _fallback() =>
    (firstDay: _fallbackWeek.firstDay, workDays: _fallbackWeek.workDays);

({WeekdayDto firstDay, List<WeekdayDto> workDays}) automaticWeek(Locale locale) {
  final region = (locale.countryCode ?? '').toUpperCase();
  if (region.isNotEmpty) {
    final firstDay = switch (region) {
      _ when _fridayStart.contains(region) => WeekdayDto.friday,
      _ when _saturdayStart.contains(region) => WeekdayDto.saturday,
      _ when _sundayStart.contains(region) => WeekdayDto.sunday,
      _ => WeekdayDto.monday,
    };
    final weekend = switch (region) {
      _ when _weekendThuFri.contains(region) => {'thursday', 'friday'},
      _ when _weekendFri.contains(region) => {'friday'},
      _ when _weekendFriSat.contains(region) => {'friday', 'saturday'},
      _ when _weekendSun.contains(region) => {'sunday'},
      _ => {'saturday', 'sunday'},
    };
    final workDays = [
      for (final day in weekdaysMondayFirst)
        if (!weekend.contains(day.toJson())) day,
    ];
    return (firstDay: firstDay, workDays: workDays);
  }

  final symbols = _intlSymbols[locale.languageCode.toLowerCase()];
  if (symbols == null) return _fallback();
  final firstIndex = symbols.FIRSTDAYOFWEEK;
  if (firstIndex < 0 || firstIndex > 6) return _fallback();
  final weekend = <String>{};
  for (final index in symbols.WEEKENDRANGE) {
    if (index < 0 || index > 6) return _fallback();
    weekend.add(weekdaysMondayFirst[index].toJson());
  }
  if (weekend.isEmpty) return _fallback();
  final workDays = [
    for (final day in weekdaysMondayFirst)
      if (!weekend.contains(day.toJson())) day,
  ];
  if (workDays.isEmpty) return _fallback();
  return (firstDay: weekdaysMondayFirst[firstIndex], workDays: workDays);
}

/// The device language and region, used for the automatic calendar week. Overridden in tests.
final deviceWeekLocaleProvider = Provider<Locale>((ref) {
  final locales = PlatformDispatcher.instance.locales;
  return locales.isNotEmpty ? locales.first : const Locale('en');
});
