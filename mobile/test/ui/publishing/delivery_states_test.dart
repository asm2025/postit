import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:postit/api/exports.dart';
import 'package:postit/l10n/gen/app_localizations.dart';
import 'package:postit/ui/publishing/delivery_states.dart';
import 'package:postit/ui/widgets/status_badge.dart';

DeliveryDto _delivery(
  String id, {
  DeliveryStateDto state = DeliveryStateDto.pending,
  ParkReason? parkedReason,
  List<PostNotice> smallerCopies = const [],
  DateTime? resumesAt,
  DateTime? remotePublishAt,
}) => DeliveryDto.fromJson({
  'id': id,
  'job_id': 'j1',
  'account_id': 'a1',
  'post_id': 'p1',
  'state': state.toJson(),
  'operation': 'publish',
  'tries': 1,
  'attempt_count': 0,
  'smaller_copies': [for (final notice in smallerCopies) notice.toJson()],
  'parked_reason': ?parkedReason?.toJson(),
  'resumes_at': ?resumesAt?.toIso8601String(),
  'remote_publish_at': ?remotePublishAt?.toIso8601String(),
});

PostNotice _notice(String mediaId) => PostNotice.fromJson({
  'code': 'image_will_shrink',
  'path': 'media[0]',
  'params': {'media_id': mediaId, 'bytes': 2000000, 'max_bytes': 1000000},
});

void main() {
  test('every delivery state maps to its terminal flag, tone, and label', () {
    final expectedTerminal = {
      DeliveryStateDto.pending: false,
      DeliveryStateDto.claimed: false,
      DeliveryStateDto.inFlight: false,
      DeliveryStateDto.processing: false,
      DeliveryStateDto.outcomeUnknown: false,
      DeliveryStateDto.parked: false,
      DeliveryStateDto.published: true,
      DeliveryStateDto.failed: true,
      DeliveryStateDto.deadLetter: true,
      DeliveryStateDto.canceled: true,
      DeliveryStateDto.simulated: true,
    };
    for (final value in DeliveryStateDtoValue.values) {
      final state = DeliveryStateDto.fromJson(value.value);
      expect(isTerminalDelivery(state), expectedTerminal[state], reason: value.value);
    }
    expect(deliveryStateTone(DeliveryStateDto.published), PostitStatusTone.success);
    expect(deliveryStateTone(DeliveryStateDto.failed), PostitStatusTone.danger);
    expect(deliveryStateTone(DeliveryStateDto.parked), PostitStatusTone.warning);
    expect(deliveryStateTone(DeliveryStateDto.inFlight), PostitStatusTone.publishing);
    expect(deliveryStateTone(DeliveryStateDto.canceled), PostitStatusTone.muted);
  });

  testWidgets('delivery states, job statuses, park reasons, and error classes all have labels', (tester) async {
    late BuildContext context;
    await tester.pumpWidget(
      MaterialApp(
        locale: const Locale('en'),
        supportedLocales: AppLocalizations.supportedLocales,
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        home: Builder(
          builder: (ctx) {
            context = ctx;
            return const SizedBox();
          },
        ),
      ),
    );
    for (final value in DeliveryStateDtoValue.values) {
      expect(deliveryStateLabel(context, DeliveryStateDto.fromJson(value.value)), isNotEmpty, reason: value.value);
    }
    for (final value in JobStatusValue.values) {
      final status = JobStatus.fromJson(value.value);
      expect(jobStatusLabel(context, status), isNotEmpty, reason: value.value);
      expect(jobStatusTone(status), isA<PostitStatusTone>());
    }
    for (final value in ParkReasonValue.values) {
      expect(parkReasonLabel(context, ParkReason.fromJson(value.value)), isNotEmpty, reason: value.value);
    }
    for (final errorClass in [
      'retryable',
      'retry_after',
      'permanent',
      'needs_reconnect',
      'quota_exceeded',
      'ambiguous',
      'canceled',
      'future_class',
    ]) {
      expect(errorClassLabel(context, errorClass), isNotEmpty, reason: errorClass);
    }
  });

  testWidgets(
    'actionsForDelivery covers smaller_copy_not_agreed, outcome_unresolvable, pending with copies, and dead_letter',
    (tester) async {
      final smallerParked = actionsForDelivery(
        _delivery(
          'd1',
          state: DeliveryStateDto.parked,
          parkedReason: ParkReason.smallerCopyNotAgreed,
          smallerCopies: [_notice('m1')],
        ),
      );
      expect(smallerParked.agree, isTrue);
      expect(smallerParked.retry, isFalse);
      expect(smallerParked.cancel, isTrue);
      expect(smallerParked.resolve, isFalse);
      expect(smallerParked.acknowledgeUnknown, isFalse);

      final unresolvable = actionsForDelivery(
        _delivery('d2', state: DeliveryStateDto.parked, parkedReason: ParkReason.outcomeUnresolvable),
      );
      expect(unresolvable.resolve, isTrue);
      expect(unresolvable.acknowledgeUnknown, isTrue);
      expect(unresolvable.retry, isTrue);
      expect(unresolvable.cancel, isTrue);
      expect(unresolvable.agree, isFalse);

      final pendingCopies = actionsForDelivery(
        _delivery('d3', state: DeliveryStateDto.pending, smallerCopies: [_notice('m1')]),
      );
      expect(pendingCopies.agree, isTrue);
      expect(pendingCopies.cancel, isTrue);
      expect(pendingCopies.retry, isFalse);

      final dead = actionsForDelivery(_delivery('d4', state: DeliveryStateDto.deadLetter));
      expect(dead.retry, isTrue);
      expect(dead.resolve, isTrue);
      expect(dead.acknowledgeUnknown, isFalse);
      expect(dead.cancel, isFalse);

      final outcomeUnknown = actionsForDelivery(_delivery('d5', state: DeliveryStateDto.outcomeUnknown));
      expect(outcomeUnknown.cancel, isFalse);
      expect(outcomeUnknown.retry, isTrue);
      expect(outcomeUnknown.resolve, isTrue);
      expect(outcomeUnknown.acknowledgeUnknown, isTrue);

      final quota = actionsForDelivery(
        _delivery('d6', state: DeliveryStateDto.parked, parkedReason: ParkReason.quotaExceeded),
      );
      expect(quota.retry, isTrue);
      expect(quota.cancel, isTrue);
      expect(quota.resolve, isFalse);
    },
  );

  testWidgets('parkHintFor shows the resume time or waits-for-owner hint', (tester) async {
    late BuildContext context;
    await tester.pumpWidget(
      MaterialApp(
        locale: const Locale('en'),
        supportedLocales: AppLocalizations.supportedLocales,
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        home: Builder(
          builder: (ctx) {
            context = ctx;
            return const SizedBox();
          },
        ),
      ),
    );
    final resumes = parkHintFor(
      context,
      _delivery(
        'd1',
        state: DeliveryStateDto.parked,
        parkedReason: ParkReason.quotaExceeded,
        resumesAt: DateTime.utc(2026, 12, 30, 10),
      ),
      zone: 'UTC',
    );
    expect(resumes, contains('It resumes at'));
    expect(resumes, contains('Dec 30, 2026 10:00'));

    final waits = parkHintFor(
      context,
      _delivery('d2', state: DeliveryStateDto.parked, parkedReason: ParkReason.quotaExceeded),
      zone: 'UTC',
    );
    expect(waits, contains('waits for you'));
  });

  testWidgets('cancelSummaryLines explains each uncancelable delivery', (tester) async {
    late BuildContext context;
    await tester.pumpWidget(
      MaterialApp(
        locale: const Locale('en'),
        supportedLocales: AppLocalizations.supportedLocales,
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        home: Builder(
          builder: (ctx) {
            context = ctx;
            return const SizedBox();
          },
        ),
      ),
    );
    final deliveries = [
      _delivery('c1', state: DeliveryStateDto.pending),
      _delivery('u1', state: DeliveryStateDto.outcomeUnknown),
      _delivery('p1', state: DeliveryStateDto.processing),
      _delivery('h1', state: DeliveryStateDto.processing, remotePublishAt: DateTime.utc(2026, 12, 30, 10)),
      _delivery('f1', state: DeliveryStateDto.published),
    ];
    final report = CancelReportDto.fromJson({
      'canceled': ['c1'],
      'requested': ['c2'],
      'not_cancelable': ['u1', 'p1', 'h1', 'f1'],
    });
    final lines = cancelSummaryLines(context, report, deliveries);
    expect(lines, [
      '1 canceled.',
      '1 will stop at its next safe point and may still go out.',
      'Its outcome is unknown: mark what happened instead.',
      'A platform is still processing it.',
      'The platform holds it, and postit could not take it back.',
      'It already finished, so it cannot be canceled.',
    ]);
  });
}
