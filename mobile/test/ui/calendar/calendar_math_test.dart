import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:postit/api/exports.dart';
import 'package:postit/state/calendar.dart';
import 'package:postit/ui/calendar/calendar_math.dart';
import 'package:postit/ui/widgets/schedule_input.dart';

import '../../helpers/fake_publishing.dart';

CalendarDayItem _entry(String scheduledAt, {String jobId = 'j1'}) => CalendarDayItem(
  item: CalendarItemDto.fromJson(calendarItemJson(jobId: jobId, scheduledAt: scheduledAt)),
  pending: false,
);

void main() {
  group('viewDays', () {
    test('month view returns the 42 days of the 6-week grid starting on the locale week start', () {
      final sunday = viewDays(CalendarView.month, DateTime.utc(2026, 12, 20), WeekdayDto.sunday);
      expect(sunday, hasLength(42));
      expect(sunday.first, DateTime.utc(2026, 11, 29));
      expect(sunday.last, DateTime.utc(2027, 1, 9));

      final monday = viewDays(CalendarView.month, DateTime.utc(2026, 12, 20), WeekdayDto.monday);
      expect(monday, hasLength(42));
      expect(monday.first, DateTime.utc(2026, 11, 30));
    });

    test('week view returns 7 days from the anchor, starting on the locale week start', () {
      final days = viewDays(CalendarView.week, DateTime.utc(2026, 12, 20), WeekdayDto.sunday);
      expect(days, hasLength(7));
      expect(days.first, DateTime.utc(2026, 12, 20));
      expect(days.last, DateTime.utc(2026, 12, 26));

      expect(
        viewDays(CalendarView.week, DateTime.utc(2026, 12, 30), WeekdayDto.sunday).first,
        DateTime.utc(2026, 12, 27),
      );
      expect(viewDays(CalendarView.week, DateTime.utc(2026, 12, 30), WeekdayDto.sunday).last, DateTime.utc(2027, 1, 2));
      expect(
        viewDays(CalendarView.week, DateTime.utc(2026, 12, 30), WeekdayDto.saturday).first,
        DateTime.utc(2026, 12, 26),
      );
    });

    test('workweek view keeps all seven days, so hidden posts are still loaded', () {
      final days = viewDays(CalendarView.workweek, DateTime.utc(2026, 12, 30), WeekdayDto.sunday);
      expect(days, hasLength(7));
      expect(days.first, DateTime.utc(2026, 12, 27));
      expect(days.last, DateTime.utc(2027, 1, 2));
    });

    test('agenda view returns 30 days from the anchor', () {
      final days = viewDays(CalendarView.agenda, DateTime.utc(2026, 12, 20), WeekdayDto.sunday);
      expect(days, hasLength(30));
      expect(days.first, DateTime.utc(2026, 12, 20));
      expect(days.last, DateTime.utc(2027, 1, 18));
    });
  });

  group('rangeOfDays', () {
    test('a single spring-forward day is 23 hours and a fall-back day is 25 hours', () {
      final spring = rangeOfDays([DateTime.utc(2026, 3, 8)], 'America/New_York');
      expect(spring.from, DateTime.utc(2026, 3, 8, 5));
      expect(spring.to, DateTime.utc(2026, 3, 9, 4));
      expect(spring.to.difference(spring.from), const Duration(hours: 23));

      final fall = rangeOfDays([DateTime.utc(2026, 11, 1)], 'America/New_York');
      expect(fall.from, DateTime.utc(2026, 11, 1, 4));
      expect(fall.to, DateTime.utc(2026, 11, 2, 5));
      expect(fall.to.difference(fall.from), const Duration(hours: 25));
    });

    test('a week across a DST change keeps local midnight endpoints', () {
      final springDays = viewDays(CalendarView.week, DateTime.utc(2026, 3, 8), WeekdayDto.sunday);
      final spring = rangeOfDays(springDays, 'America/New_York');
      expect(spring.from, DateTime.utc(2026, 3, 8, 5));
      expect(spring.to, DateTime.utc(2026, 3, 15, 4));

      final fallDays = viewDays(CalendarView.week, DateTime.utc(2026, 11, 1), WeekdayDto.sunday);
      final fall = rangeOfDays(fallDays, 'America/New_York');
      expect(fall.from, DateTime.utc(2026, 11, 1, 4));
      expect(fall.to, DateTime.utc(2026, 11, 8, 5));
    });
  });

  group('agendaChunkRanges', () {
    test('returns consecutive 30-day chunks, every range at most 62 days', () {
      final chunks = agendaChunkRanges(DateTime.utc(2026, 12, 20), 3, 'America/New_York');
      expect(chunks, hasLength(3));
      expect(chunks[0].from, DateTime.utc(2026, 12, 20, 5));
      expect(chunks[0].to, DateTime.utc(2027, 1, 19, 5));
      expect(chunks[1].from, chunks[0].to);
      expect(chunks[1].to, DateTime.utc(2027, 2, 18, 5));
      expect(chunks[2].from, chunks[1].to);
      expect(chunks[2].to, DateTime.utc(2027, 3, 20, 4));
      for (final chunk in chunks) {
        expect(chunk.to.difference(chunk.from), lessThanOrEqualTo(const Duration(days: 62)));
      }
    });
  });

  group('shiftAnchor', () {
    test('shifts by the view unit and clamps a month step to day 1', () {
      expect(shiftAnchor(CalendarView.month, DateTime.utc(2026, 12, 20), 1), DateTime.utc(2027, 1, 1));
      expect(shiftAnchor(CalendarView.month, DateTime.utc(2026, 3, 31), -1), DateTime.utc(2026, 2, 1));
      expect(shiftAnchor(CalendarView.week, DateTime.utc(2026, 12, 20), -1), DateTime.utc(2026, 12, 13));
      expect(shiftAnchor(CalendarView.workweek, DateTime.utc(2026, 12, 20), -1), DateTime.utc(2026, 12, 13));
      expect(shiftAnchor(CalendarView.agenda, DateTime.utc(2026, 12, 20), 1), DateTime.utc(2027, 1, 19));
    });
  });

  group('periodBounds', () {
    const weekdays = [
      WeekdayDto.monday,
      WeekdayDto.tuesday,
      WeekdayDto.wednesday,
      WeekdayDto.thursday,
      WeekdayDto.friday,
    ];

    test('names the month and agenda periods', () {
      final month = periodBounds(CalendarView.month, DateTime.utc(2026, 12, 20), WeekdayDto.sunday, weekdays);
      expect(month.first, DateTime.utc(2026, 12, 1));
      expect(month.last, DateTime.utc(2026, 12, 31));

      final agenda = periodBounds(CalendarView.agenda, DateTime.utc(2026, 12, 20), WeekdayDto.sunday, weekdays);
      expect(agenda.first, DateTime.utc(2026, 12, 20));
      expect(agenda.last, DateTime.utc(2027, 1, 18));
    });

    test('names the week from its first day, and the work week from its first to last work day', () {
      final week = periodBounds(CalendarView.week, DateTime.utc(2026, 12, 30), WeekdayDto.sunday, weekdays);
      expect(week.first, DateTime.utc(2026, 12, 27));
      expect(week.last, DateTime.utc(2027, 1, 2));

      final workweek = periodBounds(CalendarView.workweek, DateTime.utc(2026, 12, 30), WeekdayDto.sunday, weekdays);
      expect(workweek.first, DateTime.utc(2026, 12, 28));
      expect(workweek.last, DateTime.utc(2027, 1, 1));
    });

    test('a custom first day and work days name the work week', () {
      final bounds = periodBounds(CalendarView.workweek, DateTime.utc(2026, 12, 30), WeekdayDto.saturday, const [
        WeekdayDto.sunday,
        WeekdayDto.friday,
      ]);
      expect(bounds.first, DateTime.utc(2026, 12, 27));
      expect(bounds.last, DateTime.utc(2027, 1, 1));
    });

    test('a single work day names that day, and no work days fall back to the full week', () {
      final single = periodBounds(CalendarView.workweek, DateTime.utc(2026, 12, 30), WeekdayDto.sunday, const [
        WeekdayDto.monday,
      ]);
      // 2026-12-27..2027-01-02 contains Monday 2026-12-28.
      expect(single.first, DateTime.utc(2026, 12, 28));
      expect(single.last, DateTime.utc(2026, 12, 28));

      final empty = periodBounds(CalendarView.workweek, DateTime.utc(2026, 12, 30), WeekdayDto.sunday, const []);
      expect(empty.first, DateTime.utc(2026, 12, 27));
      expect(empty.last, DateTime.utc(2027, 1, 2));
    });
  });

  group('orderedWorkDays', () {
    test('rotates the work days to start at the locale first day', () {
      const weekdays = [
        WeekdayDto.monday,
        WeekdayDto.tuesday,
        WeekdayDto.wednesday,
        WeekdayDto.thursday,
        WeekdayDto.friday,
      ];
      expect(orderedWorkDays(WeekdayDto.sunday, weekdays), weekdays);
      expect(orderedWorkDays(WeekdayDto.saturday, weekdays), weekdays);
      expect(orderedWorkDays(WeekdayDto.monday, weekdays), weekdays);
      expect(orderedWorkDays(WeekdayDto.wednesday, weekdays), const [
        WeekdayDto.wednesday,
        WeekdayDto.thursday,
        WeekdayDto.friday,
        WeekdayDto.monday,
        WeekdayDto.tuesday,
      ]);
      expect(orderedWorkDays(WeekdayDto.saturday, const [WeekdayDto.sunday, WeekdayDto.friday]), const [
        WeekdayDto.sunday,
        WeekdayDto.friday,
      ]);
      expect(
        orderedWorkDays(WeekdayDto.friday, const [WeekdayDto.monday, WeekdayDto.sunday, WeekdayDto.saturday]),
        const [WeekdayDto.saturday, WeekdayDto.sunday, WeekdayDto.monday],
      );
    });
  });

  group('hiddenWorkWeekPosts', () {
    const workDays = [
      WeekdayDto.monday,
      WeekdayDto.tuesday,
      WeekdayDto.wednesday,
      WeekdayDto.thursday,
      WeekdayDto.friday,
    ];

    test('counts posts on the days the work week hides, in the calendar zone', () {
      final days = viewDays(CalendarView.workweek, DateTime.utc(2026, 12, 30), WeekdayDto.sunday);
      final items = [
        _entry('2026-12-27T10:00:00Z'), // Sunday
        _entry('2026-12-29T10:00:00Z'), // Tuesday
        _entry('2026-12-31T10:00:00Z'), // Thursday
        _entry('2027-01-02T10:00:00Z'), // Saturday
        _entry('2027-01-03T10:00:00Z'), // Sunday of the next week
        _entry('2026-12-27T16:00:00Z'), // Monday 1:00 in Tokyo, though Sunday in UTC
      ];
      expect(hiddenWorkWeekPosts(items, days, workDays, 'Asia/Tokyo'), 2);
      expect(hiddenWorkWeekPosts(items, days, workDays, 'UTC'), 3);
    });
  });

  group('dragTargetDay', () {
    test('keeps the wall-clock time in the zone on the target day', () {
      final moved = dragTargetDay(DateTime.utc(2026, 12, 20, 0, 7, 33), DateTime.utc(2026, 12, 22), 'Asia/Tokyo');
      expect(moved, const ScheduleLocal(local: '2026-12-22T09:07:33', zone: 'Asia/Tokyo'));
    });

    test('keeps a wall time the clocks skip or repeat, for the server to validate', () {
      // New York skips 02:00-03:00 on 2027-03-14.
      final gap = dragTargetDay(DateTime.utc(2027, 3, 13, 7, 30), DateTime.utc(2027, 3, 14), 'America/New_York');
      expect(gap, const ScheduleLocal(local: '2027-03-14T02:30:00', zone: 'America/New_York'));

      // New York repeats 01:00-02:00 on 2026-11-01.
      final overlap = dragTargetDay(DateTime.utc(2026, 10, 31, 5, 30), DateTime.utc(2026, 11, 1), 'America/New_York');
      expect(overlap, const ScheduleLocal(local: '2026-11-01T01:30:00', zone: 'America/New_York'));
    });
  });

  group('isPastWallTime', () {
    test('calls a normal time at or before now past', () {
      final now = DateTime.utc(2026, 12, 20, 3, 10); // 12:10 in Tokyo
      expect(isPastWallTime(const ScheduleLocal(local: '2026-12-20T12:10:00', zone: 'Asia/Tokyo'), now), isTrue);
      expect(isPastWallTime(const ScheduleLocal(local: '2026-12-20T12:11:00', zone: 'Asia/Tokyo'), now), isFalse);
    });

    test('an ambiguous fall-back time is past only when all its occurrences are', () {
      const at = ScheduleLocal(local: '2026-11-01T01:30:00', zone: 'America/New_York');
      expect(isPastWallTime(at, DateTime.utc(2026, 11, 1, 5, 29)), isFalse);
      expect(isPastWallTime(at, DateTime.utc(2026, 11, 1, 5, 30)), isFalse);
      expect(isPastWallTime(at, DateTime.utc(2026, 11, 1, 6, 0)), isFalse);
      expect(isPastWallTime(at, DateTime.utc(2026, 11, 1, 6, 30)), isTrue);
    });

    test('a nonexistent gap time is not called past, so the server can refuse it', () {
      const at = ScheduleLocal(local: '2027-03-14T02:30:00', zone: 'America/New_York');
      expect(isPastWallTime(at, DateTime.utc(2027, 3, 13)), isFalse);
      expect(isPastWallTime(at, DateTime.utc(2027, 3, 15)), isFalse);
    });
  });

  group('dropInstant', () {
    test('returns the instant of a normal wall time', () {
      expect(
        dropInstant(const ScheduleLocal(local: '2026-12-20T09:07:33', zone: 'Asia/Tokyo')),
        DateTime.utc(2026, 12, 20, 0, 7, 33),
      );
    });

    test('a wall time the clocks skip lands after the gap', () {
      expect(
        dropInstant(const ScheduleLocal(local: '2027-03-14T02:30:00', zone: 'America/New_York')),
        DateTime.utc(2027, 3, 14, 7, 30),
      );
    });

    test('is null only for malformed text or an unknown zone', () {
      expect(dropInstant(const ScheduleLocal(local: 'not-a-date', zone: 'UTC')), isNull);
      expect(dropInstant(const ScheduleLocal(local: '2026-02-30T12:00:00', zone: 'UTC')), isNull);
      expect(dropInstant(const ScheduleLocal(local: '2026-12-20T12:00:00', zone: 'Mars/Olympus')), isNull);
      expect(dropInstant(const ScheduleLocal(local: '2026-12-20T24:00:00', zone: 'UTC')), isNull);
    });
  });

  group('slotTimeForDay', () {
    test('a future day starts at 09:00 and a past day has no slot', () {
      final now = DateTime.utc(2026, 12, 20, 3, 10); // 12:10 in Tokyo
      expect(slotTimeForDay(DateTime.utc(2026, 12, 21), 'Asia/Tokyo', now), '2026-12-21T09:00');
      expect(slotTimeForDay(DateTime.utc(2026, 12, 19), 'Asia/Tokyo', now), isNull);
    });

    test('today starts at 09:00 before it has passed, then rounds up to the next quarter hour', () {
      final day = DateTime.utc(2026, 12, 20);
      final beforeNine = DateTime.utc(2026, 12, 19, 23, 50); // 08:50 on Dec 20 in Tokyo
      expect(slotTimeForDay(day, 'Asia/Tokyo', beforeNine), '2026-12-20T09:00');
      final atNine = DateTime.utc(2026, 12, 20); // 09:00 exactly
      expect(slotTimeForDay(day, 'Asia/Tokyo', atNine), '2026-12-20T09:15');
      final quarter = DateTime.utc(2026, 12, 20, 3, 15); // 12:15
      expect(slotTimeForDay(day, 'Asia/Tokyo', quarter), '2026-12-20T12:30');
      final offQuarter = DateTime.utc(2026, 12, 20, 3, 10); // 12:10
      expect(slotTimeForDay(day, 'Asia/Tokyo', offQuarter), '2026-12-20T12:15');
    });

    test('returns null at or after 23:45 today', () {
      final day = DateTime.utc(2026, 12, 20);
      expect(slotTimeForDay(day, 'Asia/Tokyo', DateTime.utc(2026, 12, 20, 14, 44)), '2026-12-20T23:45');
      expect(slotTimeForDay(day, 'Asia/Tokyo', DateTime.utc(2026, 12, 20, 14, 45)), isNull);
      expect(slotTimeForDay(day, 'Asia/Tokyo', DateTime.utc(2026, 12, 20, 14, 50)), isNull);
    });
  });

  group('safeCalendarLink', () {
    test('allows only http and https links', () {
      expect(safeCalendarLink('https://example.com/a?b=1'), 'https://example.com/a?b=1');
      expect(safeCalendarLink('http://example.com'), 'http://example.com');
      expect(safeCalendarLink('javascript:alert(1)'), isNull);
      expect(safeCalendarLink('data:text/html,hello'), isNull);
      expect(safeCalendarLink('/relative'), isNull);
      expect(safeCalendarLink(''), isNull);
      expect(safeCalendarLink(null), isNull);
    });
  });

  group('parseCampaignColor', () {
    test('parses #RRGGBB and rejects anything else', () {
      expect(parseCampaignColor('#DF528A'), const Color(0xFFDF528A));
      expect(parseCampaignColor('#ffffff'), const Color(0xFFFFFFFF));
      expect(parseCampaignColor('#000000'), const Color(0xFF000000));
      expect(parseCampaignColor('DF528A'), isNull);
      expect(parseCampaignColor('#FFF'), isNull);
      expect(parseCampaignColor('#DF528AFF'), isNull);
      expect(parseCampaignColor('not a color'), isNull);
      expect(parseCampaignColor(null), isNull);
    });
  });
}
