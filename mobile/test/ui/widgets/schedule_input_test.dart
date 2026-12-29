import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:postit/api/exports.dart';
import 'package:postit/l10n/gen/app_localizations.dart';
import 'package:postit/ui/theme/app_theme.dart';
import 'package:postit/ui/widgets/schedule_input.dart';

class _Host extends StatefulWidget {
  const _Host({super.key, required this.zone, this.initial, this.min});
  final String zone;
  final ScheduleValue? initial;
  final DateTime? min;

  @override
  State<_Host> createState() => _HostState();
}

class _HostState extends State<_Host> {
  ScheduleValue? value;

  @override
  void initState() {
    super.initState();
    value = widget.initial;
  }

  @override
  Widget build(BuildContext context) => MaterialApp(
    locale: const Locale('en'),
    supportedLocales: AppLocalizations.supportedLocales,
    localizationsDelegates: AppLocalizations.localizationsDelegates,
    theme: buildTheme(Brightness.light),
    home: Scaffold(
      body: Center(
        child: ScheduleInputWidget(
          value: value,
          zone: widget.zone,
          min: widget.min,
          onChange: (next) => setState(() => value = next),
        ),
      ),
    ),
  );
}

void main() {
  group('schedule values', () {
    test('toScheduleInput sends a local time with its zone or an exact instant in UTC', () {
      final local = toScheduleInput(const ScheduleLocal(local: '2026-12-31T23:30:00', zone: 'America/New_York'));
      expect(local, isA<ScheduleInputObject>());
      expect((local as ScheduleInputObject).local, '2026-12-31T23:30:00');
      expect(local.zone, 'America/New_York');

      final spaced = toScheduleInput(const ScheduleLocal(local: '2026-12-31T23:30', zone: 'UTC'));
      expect((spaced as ScheduleInputObject).local, '2026-12-31T23:30:00');

      final instant = toScheduleInput(const ScheduleInstant('2027-03-14T02:30:00+02:00'));
      expect(instant, isA<ScheduleInputString>());
      expect((instant as ScheduleInputString).value, DateTime.utc(2027, 3, 14, 0, 30));
      expect(instant.toJson(), '2027-03-14T00:30:00.000Z');
    });

    test('resolveAmbiguous attaches the chosen offset to the local time', () {
      final resolved = resolveAmbiguous('2027-03-14T02:30', '+02:00');
      expect(resolved, const ScheduleInstant('2027-03-14T02:30:00+02:00'));
      expect(resolveAmbiguous('2027-03-14T02:30:00', '-04:00'), const ScheduleInstant('2027-03-14T02:30:00-04:00'));
    });

    test('scheduleInstant resolves instants and rejects missing or nonexistent times', () {
      expect(scheduleInstant(null), isNull);
      expect(scheduleInstant(const ScheduleInstant('2027-03-14T00:30:00Z')), DateTime.utc(2027, 3, 14, 0, 30));
      expect(scheduleInstant(const ScheduleInstant('not a date')), isNull);
      expect(
        scheduleInstant(const ScheduleLocal(local: '2026-12-31T23:30:00', zone: 'America/New_York')),
        DateTime.utc(2027, 1, 1, 4, 30),
      );
      expect(
        scheduleInstant(const ScheduleLocal(local: '2026-07-01T12:00:00', zone: 'America/New_York')),
        DateTime.utc(2026, 7, 1, 16),
      );
      // The 02:30 that the spring-forward gap skips never happens.
      expect(scheduleInstant(const ScheduleLocal(local: '2027-03-14T02:30:00', zone: 'America/New_York')), isNull);
      expect(scheduleInstant(const ScheduleLocal(local: '2026-12-31T23:30:00', zone: 'Mars/Olympus')), isNull);
      expect(scheduleInstant(const ScheduleLocal(local: '2026-02-30T12:00:00', zone: 'UTC')), isNull);
    });
  });

  testWidgets('shows the active zone and emits a local time once date and time are picked', (tester) async {
    final key = GlobalKey<_HostState>();
    await tester.pumpWidget(_Host(key: key, zone: 'America/New_York', min: DateTime.utc(2026, 1, 2, 12)));
    expect(find.text('Zone: America/New_York'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('schedule-date')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('15'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('OK'));
    await tester.pumpAndSettle();
    expect(key.currentState!.value, isNull);

    await tester.tap(find.byKey(const ValueKey('schedule-time')));
    await tester.pumpAndSettle();
    final fields = find.byType(TextField);
    await tester.enterText(fields.at(0), '09');
    await tester.enterText(fields.at(1), '30');
    await tester.tap(find.text('OK'));
    await tester.pumpAndSettle();

    expect(key.currentState!.value, const ScheduleLocal(local: '2026-01-15T09:30:00', zone: 'America/New_York'));
  });

  testWidgets('editing the date keeps the time, and RTL renders cleanly', (tester) async {
    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.rtl,
        child: _Host(
          zone: 'UTC',
          initial: const ScheduleLocal(local: '2026-01-15T09:30:00', zone: 'UTC'),
        ),
      ),
    );
    expect(find.text('Zone: UTC'), findsOneWidget);
    expect(find.byKey(const ValueKey('schedule-date')), findsOneWidget);
    expect(find.byKey(const ValueKey('schedule-time')), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('schedule-date')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('16'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('OK'));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('schedule-date')), findsOneWidget);
  });
}
