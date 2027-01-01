import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:postit/api/exports.dart';
import 'package:postit/data/http/api_error.dart';
import 'package:postit/l10n/gen/app_localizations.dart';
import 'package:postit/state/platforms.dart';
import 'package:postit/state/providers.dart';
import 'package:postit/state/publishing.dart';
import 'package:postit/state/user_preferences.dart';
import 'package:postit/ui/errors/messages.dart';
import 'package:postit/ui/format.dart';
import 'package:postit/ui/theme/tokens.dart';
import 'package:postit/ui/widgets/schedule_input.dart';
import 'package:postit/ui/widgets/violation_list.dart';

Future<void> showRescheduleSheet(
  BuildContext context, {
  required String jobId,
  required void Function(RescheduleOutcomeDto outcome) onMoved,
  String? initialEtag,
  DateTime? initialScheduledAt,
  ScheduleValue? initialAt,
  List<Violation> initialViolations = const [],
}) => showModalBottomSheet<void>(
  context: context,
  isScrollControlled: true,
  useSafeArea: true,
  builder: (_) => _RescheduleSheet(
    jobId: jobId,
    onMoved: onMoved,
    initialEtag: initialEtag,
    initialScheduledAt: initialScheduledAt,
    initialAt: initialAt,
    initialViolations: initialViolations,
  ),
);

class _RescheduleSheet extends ConsumerStatefulWidget {
  const _RescheduleSheet({
    required this.jobId,
    required this.onMoved,
    this.initialEtag,
    this.initialScheduledAt,
    this.initialAt,
    this.initialViolations = const [],
  });
  final String jobId;
  final void Function(RescheduleOutcomeDto outcome) onMoved;
  final String? initialEtag;
  final DateTime? initialScheduledAt;
  final ScheduleValue? initialAt;
  final List<Violation> initialViolations;

  @override
  ConsumerState<_RescheduleSheet> createState() => _RescheduleSheetState();
}

class _RescheduleSheetState extends ConsumerState<_RescheduleSheet> {
  ScheduleValue? _at;
  List<Violation> _violations = const [];
  Object? _problem;
  bool _busy = false;

  /// The tag the sheet opened with, replaced only after the server refuses it: sending one a
  /// background poll brought in would overwrite another person's change without a conflict.
  String? _etag;

  String? _latestEtag() => ref.read(publishJobProvider(widget.jobId)).value?.etag;

  @override
  void initState() {
    super.initState();
    _etag = widget.initialEtag ?? _latestEtag();
    _at = widget.initialAt;
    _violations = widget.initialViolations;
  }

  Future<void> _submit([ScheduleValue? picked]) async {
    final value = picked ?? _at;
    if (value == null) return;
    setState(() {
      _busy = true;
      _problem = null;
      _violations = const [];
    });
    try {
      final outcome = await ref
          .read(publishingRepositoryProvider)
          .reschedule(widget.jobId, at: toScheduleInput(value), etag: _etag ?? '');
      if (!mounted) return;
      Navigator.of(context).pop();
      widget.onMoved(outcome);
      unawaited(ref.read(publishJobProvider(widget.jobId).notifier).refresh());
    } on ApiError catch (e) {
      await ref.read(publishJobProvider(widget.jobId).notifier).refresh();
      if (!mounted) return;
      if (e.status == 412) _etag = _latestEtag();
      if (e.code == 'validation_failed' && e.violations.isNotEmpty) {
        setState(() {
          _busy = false;
          _violations = e.violations;
        });
      } else {
        setState(() {
          _busy = false;
          _problem = e;
        });
      }
    } on Object catch (e) {
      if (mounted) {
        setState(() {
          _busy = false;
          _problem = e;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final text = Theme.of(context).textTheme;
    final tokens = context.tokens;
    final tag = ref.watch(publishJobProvider(widget.jobId)).value;
    final job = tag?.job;
    final scheduledAt = job?.scheduledAt ?? widget.initialScheduledAt;
    final zone = ref.watch(zoneProvider);
    final now = ref.watch(clockProvider)();
    final accounts = ref.watch(jobAccountsProvider).value ?? const <AccountDto>[];
    final platforms = ref.watch(platformsProvider).value ?? const <AgentDescriptor>[];
    final ambiguous = [
      for (final violation in _violations)
        if (violation.code == ViolationCode.scheduleTimeAmbiguous) violation,
    ];
    return SafeArea(
      top: false,
      child: Padding(
        padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(20, 16, 20, 20),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(l.reschedule_title, style: text.headlineSmall),
              if (scheduledAt != null) ...[
                const SizedBox(height: 4),
                Text(
                  '${l.queue_job_scheduled_for}: ${formatDateTime(context, scheduledAt, zone: zone)}',
                  style: text.bodySmall,
                ),
              ],
              const SizedBox(height: 12),
              ScheduleInputWidget(value: _at, onChange: (value) => setState(() => _at = value), zone: zone, min: now),
              for (var i = 0; i < ambiguous.length; i++)
                Builder(
                  builder: (context) {
                    final params = ambiguous[i].params?.additionalProperties ?? const <String, Object?>{};
                    final local = '${params['local'] ?? ''}';
                    final offsets = [
                      for (final key in ['earliest_offset', 'latest_offset'])
                        if (params[key] is String) params[key]! as String,
                    ];
                    return Padding(
                      padding: const EdgeInsets.only(top: 8),
                      child: Wrap(
                        spacing: 8,
                        runSpacing: 4,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          Text(l.reschedule_ambiguous, style: text.bodySmall),
                          for (final offset in offsets)
                            OutlinedButton(
                              key: ValueKey('reschedule-ambiguous-$i-$offset'),
                              onPressed: _busy
                                  ? null
                                  : () {
                                      final picked = resolveAmbiguous(local, offset);
                                      setState(() => _at = picked);
                                      _submit(picked);
                                    },
                              child: Text(offset),
                            ),
                        ],
                      ),
                    );
                  },
                ),
              if (_violations.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: ViolationList(violations: _violations, accounts: accounts, platforms: platforms),
                ),
              if (_problem case final problem?)
                Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: Text(
                    messageFor(context, problem),
                    key: const ValueKey('reschedule-error'),
                    style: text.bodySmall?.copyWith(color: tokens.danger),
                  ),
                ),
              const SizedBox(height: 16),
              Wrap(
                alignment: WrapAlignment.end,
                spacing: 8,
                runSpacing: 8,
                children: [
                  TextButton(
                    key: const ValueKey('reschedule-cancel'),
                    onPressed: _busy ? null : () => Navigator.of(context).pop(),
                    child: Text(l.action_cancel),
                  ),
                  FilledButton(
                    key: const ValueKey('reschedule-submit'),
                    onPressed: _busy || _at == null ? null : _submit,
                    child: Text(l.reschedule_confirm),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}
