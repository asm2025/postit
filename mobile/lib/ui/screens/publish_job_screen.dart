import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:postit/api/exports.dart';
import 'package:postit/data/http/api_error.dart';
import 'package:postit/l10n/gen/app_localizations.dart';
import 'package:postit/state/delegations.dart';
import 'package:postit/state/platforms.dart';
import 'package:postit/state/providers.dart';
import 'package:postit/state/publishing.dart';
import 'package:postit/state/user_preferences.dart';
import 'package:postit/state/workspace.dart';
import 'package:postit/ui/compose/leave_guard.dart';
import 'package:postit/ui/errors/messages.dart';
import 'package:postit/ui/format.dart';
import 'package:postit/ui/publishing/created_by.dart';
import 'package:postit/ui/publishing/delivery_states.dart';
import 'package:postit/ui/theme/tokens.dart';
import 'package:postit/ui/widgets/auto_text.dart';
import 'package:postit/ui/widgets/confirm_dialog.dart';
import 'package:postit/ui/widgets/delivery_row.dart';
import 'package:postit/ui/widgets/load_error.dart';
import 'package:postit/ui/widgets/reschedule_sheet.dart';
import 'package:postit/ui/widgets/status_badge.dart';

/// One publish job: when, by whom, and each delivery with what can be done about it.
class PublishJobScreen extends ConsumerStatefulWidget {
  const PublishJobScreen({super.key, required this.id});
  final String id;

  @override
  ConsumerState<PublishJobScreen> createState() => _PublishJobScreenState();
}

class _PublishJobScreenState extends ConsumerState<PublishJobScreen> {
  List<String> _lines = const [];
  String? _problem;

  Future<void> _refreshJob() => ref.read(publishJobProvider(widget.id).notifier).refresh();

  Future<void> _cancelJob(PublishJobDto job) async {
    final l = AppLocalizations.of(context);
    final ok = await confirmAction(
      context,
      title: l.cancel_job_title,
      body: l.cancel_job_body,
      confirmText: l.cancel_job_confirm,
    );
    if (!ok || !mounted) return;
    try {
      final report = await ref.read(publishingRepositoryProvider).cancelJob(widget.id);
      await _refreshJob();
      if (!mounted) return;
      setState(() {
        _problem = null;
        _lines = cancelSummaryLines(context, report, job.deliveries);
      });
    } on Object catch (e) {
      if (e is ApiError) await _refreshJob();
      if (mounted) setState(() => _problem = messageFor(context, e));
    }
  }

  Future<void> _openReschedule() async {
    final l = AppLocalizations.of(context);
    await showRescheduleSheet(
      context,
      jobId: widget.id,
      onMoved: (outcome) {
        if (!mounted) return;
        setState(() {
          _problem = null;
          _lines = outcome.failed.isNotEmpty ? [l.reschedule_held(outcome.failed.length)] : const [];
        });
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final text = Theme.of(context).textTheme;
    final tokens = context.tokens;
    final jobAsync = ref.watch(publishJobProvider(widget.id));
    final access = ref.watch(workspaceAccessProvider);
    final activeOwner = ref.watch(activeWorkspaceOwnerIdProvider);
    final accounts = ref.watch(jobAccountsProvider).value ?? const <AccountDto>[];
    final platforms = ref.watch(platformsProvider).value ?? const <AgentDescriptor>[];
    final zone = ref.watch(zoneProvider);
    final me = ref.watch(meProvider).value;
    final workspaces = ref.watch(workspacesProvider).value ?? const <WorkspaceDto>[];
    final canAct = ref.watch(canActOnJobProvider);
    final granted = access.own
        ? (ref.watch(delegationsProvider(false)).value?.items ?? const <DelegationDto>[])
        : const <DelegationDto>[];

    String? ownerId;
    String? ownerName;
    if (access.own) {
      ownerId = me?.id;
      ownerName = me?.displayName;
    } else {
      for (final workspace in workspaces) {
        if (!workspace.own && workspace.owner.id == activeOwner) {
          ownerId = workspace.owner.id;
          ownerName = workspace.owner.displayName;
          break;
        }
      }
    }

    return Scaffold(
      appBar: AppBar(title: Text(l.queue_job_title)),
      body: switch (jobAsync) {
        AsyncError(:final error) => LoadError(
          state: jobAsync,
          onRetry: _refreshJob,
          message: error is ApiError && error.status == 404 ? l.queue_job_not_found : null,
        ),
        AsyncData(:final value) => Builder(
          builder: (context) {
            final job = value.job;
            final deliveries = job.deliveries;
            final head = job.textHead.isEmpty ? l.queue_no_text : job.textHead;
            final who = createdByLabel(
              context,
              job.createdBy,
              meId: me?.id,
              ownerId: ownerId,
              ownerName: ownerName,
              granted: granted,
            );
            return SingleChildScrollView(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Align(
                    alignment: AlignmentDirectional.centerStart,
                    child: TextButton(
                      key: const ValueKey('job-post-link'),
                      style: TextButton.styleFrom(padding: EdgeInsets.zero),
                      onPressed: () => openComposerAt(context, ref, '/compose/${job.postId}'),
                      child: AutoDirectionText(head, style: text.titleLarge),
                    ),
                  ),
                  const SizedBox(height: 4),
                  Wrap(
                    spacing: 8,
                    runSpacing: 4,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      StatusBadge(tone: jobStatusTone(job.status), label: jobStatusLabel(context, job.status)),
                      if (job.dryRun) _badge(context, l.queue_job_test),
                      if (job.nativeSchedule) _badge(context, l.queue_job_native),
                    ],
                  ),
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 6,
                    runSpacing: 2,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      Text(l.queue_job_scheduled_for, style: text.bodySmall),
                      Text(formatDateTime(context, job.scheduledAt, zone: zone), style: text.bodySmall),
                    ],
                  ),
                  const SizedBox(height: 4),
                  Wrap(
                    spacing: 6,
                    runSpacing: 2,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      Text(l.queue_job_created_by, style: text.bodySmall),
                      AutoDirectionText(who, style: text.bodySmall),
                    ],
                  ),
                  if (canAct && (job.status == JobStatus.scheduled || job.status == JobStatus.publishing)) ...[
                    const SizedBox(height: 12),
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: [
                        if (job.status == JobStatus.scheduled)
                          OutlinedButton(
                            key: const ValueKey('job-reschedule'),
                            onPressed: _openReschedule,
                            child: Text(l.reschedule_button),
                          ),
                        OutlinedButton(
                          key: const ValueKey('job-cancel'),
                          onPressed: () => _cancelJob(job),
                          child: Text(l.cancel_job_button),
                        ),
                      ],
                    ),
                  ],
                  if (_lines.isNotEmpty)
                    Container(
                      key: const ValueKey('job-cancel-lines'),
                      margin: const EdgeInsets.only(top: 12),
                      padding: const EdgeInsets.all(12),
                      decoration: BoxDecoration(
                        color: tokens.raised,
                        borderRadius: BorderRadius.circular(8),
                        border: Border.all(color: tokens.line),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [for (final line in _lines) Text(line, style: text.bodySmall)],
                      ),
                    ),
                  if (_problem case final problem?)
                    Padding(
                      padding: const EdgeInsets.only(top: 12),
                      child: Text(
                        problem,
                        key: const ValueKey('job-problem-message'),
                        style: text.bodySmall?.copyWith(color: tokens.danger),
                      ),
                    ),
                  const SizedBox(height: 16),
                  Text(l.queue_job_deliveries, style: text.titleMedium),
                  const SizedBox(height: 8),
                  if (deliveries.isEmpty)
                    Text(l.queue_job_no_deliveries, style: text.bodySmall)
                  else
                    for (final delivery in deliveries)
                      DeliveryRow(
                        delivery: delivery,
                        deliveries: deliveries,
                        account: () {
                          for (final account in accounts) {
                            if (account.id == delivery.accountId) return account;
                          }
                          return null;
                        }(),
                        platform: () {
                          AccountDto? account;
                          for (final candidate in accounts) {
                            if (candidate.id == delivery.accountId) {
                              account = candidate;
                              break;
                            }
                          }
                          if (account == null) return null;
                          for (final candidate in platforms) {
                            if (candidate.platform.toJson() == account.platform) return candidate;
                          }
                          return null;
                        }(),
                        zone: zone,
                        canAct: canAct,
                        onCancelReport: (report) {
                          if (!mounted) return;
                          setState(() {
                            _problem = null;
                            _lines = cancelSummaryLines(context, report, deliveries);
                          });
                        },
                        refreshJob: _refreshJob,
                      ),
                ],
              ),
            );
          },
        ),
        _ => const Center(child: CircularProgressIndicator()),
      },
    );
  }

  Widget _badge(BuildContext context, String label) {
    final tokens = context.tokens;
    return DecoratedBox(
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(4),
        border: Border.all(color: tokens.lineStrong),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
        child: Text(label, style: Theme.of(context).textTheme.labelSmall),
      ),
    );
  }
}
