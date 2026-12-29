import 'package:flutter_test/flutter_test.dart';
import 'package:postit/ui/format.dart';

void main() {
  test('dayBounds covers the named day in the zone', () {
    final day = DateTime(2026, 12, 29);
    expect(dayBounds(day, 'UTC'), (start: DateTime.utc(2026, 12, 29), end: DateTime.utc(2026, 12, 29, 23, 59, 59)));
    expect(dayBounds(day, 'Asia/Tokyo'), (
      start: DateTime.utc(2026, 12, 28, 15),
      end: DateTime.utc(2026, 12, 29, 14, 59, 59),
    ));
  });

  test('dayBounds crosses a month end', () {
    expect(dayBounds(DateTime(2026, 12, 31), 'UTC').end, DateTime.utc(2026, 12, 31, 23, 59, 59));
  });

  test('a day whose midnight a clock change skips starts when the clocks land', () {
    // Cairo goes from 23:59:59 on April 23 to 01:00 on April 24.
    expect(dayBounds(DateTime(2026, 4, 23), 'Africa/Cairo').end, DateTime.utc(2026, 4, 23, 21, 59, 59));
    expect(dayBounds(DateTime(2026, 4, 24), 'Africa/Cairo'), (
      start: DateTime.utc(2026, 4, 23, 22),
      end: DateTime.utc(2026, 4, 24, 20, 59, 59),
    ));
  });
}
