import 'dart:ui' show Locale;

import 'package:flutter_test/flutter_test.dart';
import 'package:postit/state/calendar_week.dart';

void main() {
  void expectWeek(Locale locale, {required String firstDay, required List<String> workDays}) {
    final week = automaticWeek(locale);
    expect(week.firstDay.toJson(), firstDay, reason: locale.toString());
    expect(week.workDays.map((d) => d.toJson()).toList(), unorderedEquals(workDays), reason: locale.toString());
  }

  test('en_US starts on Sunday with Monday to Friday', () {
    expectWeek(
      const Locale('en', 'US'),
      firstDay: 'sunday',
      workDays: ['monday', 'tuesday', 'wednesday', 'thursday', 'friday'],
    );
  });

  test('en_GB and en_DE start on Monday with Monday to Friday', () {
    for (final locale in [const Locale('en', 'GB'), const Locale('en', 'DE')]) {
      expectWeek(locale, firstDay: 'monday', workDays: ['monday', 'tuesday', 'wednesday', 'thursday', 'friday']);
    }
  });

  test('en_EG and ar_EG start on Saturday with Sunday to Thursday', () {
    for (final locale in [const Locale('en', 'EG'), const Locale('ar', 'EG')]) {
      expectWeek(locale, firstDay: 'saturday', workDays: ['sunday', 'monday', 'tuesday', 'wednesday', 'thursday']);
    }
  });

  test('en_IN works Monday to Saturday', () {
    expectWeek(
      const Locale('en', 'IN'),
      firstDay: 'sunday',
      workDays: ['monday', 'tuesday', 'wednesday', 'thursday', 'friday', 'saturday'],
    );
  });

  test('de without a region reads its language symbols: Monday to Friday', () {
    expectWeek(
      const Locale('de'),
      firstDay: 'monday',
      workDays: ['monday', 'tuesday', 'wednesday', 'thursday', 'friday'],
    );
  });

  test('an unknown language falls back to Sunday with Monday to Friday', () {
    expectWeek(
      const Locale('xx'),
      firstDay: 'sunday',
      workDays: ['monday', 'tuesday', 'wednesday', 'thursday', 'friday'],
    );
  });
}
