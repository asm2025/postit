import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:postit/api/exports.dart';
import 'package:postit/l10n/gen/app_localizations.dart';
import 'package:postit/state/providers.dart';
import 'package:postit/state/publishing.dart';
import 'package:postit/state/user_preferences.dart';
import 'package:postit/ui/format.dart';
import 'package:postit/ui/publishing/delivery_states.dart';
import 'package:postit/ui/widgets/campaign_selector.dart';

const _openStatuses = [JobStatus.scheduled, JobStatus.publishing];
const _finishedStatuses = [JobStatus.published, JobStatus.partial, JobStatus.failed, JobStatus.canceled];

/// The queue and history filters: status, campaign, real or test runs, dates, and the one-post chip.
class JobFiltersBar extends ConsumerWidget {
  const JobFiltersBar({super.key, required this.query, required this.onChanged});

  final PublishJobsQuery query;
  final ValueChanged<PublishJobsQuery> onChanged;

  /// The day picked, as the picker gives it: a calendar date with no zone. It opens on [current]'s
  /// day, or today, in the zone the list shows times in.
  Future<DateTime?> _pickDay(BuildContext context, WidgetRef ref, DateTime? current) async {
    final shown = wallTime(current ?? ref.read(clockProvider)(), ref.read(zoneProvider));
    final first = DateTime(2020);
    final last = DateTime(2100, 12, 31);
    var initial = DateTime(shown.year, shown.month, shown.day);
    if (initial.isBefore(first)) initial = first;
    if (initial.isAfter(last)) initial = last;
    return showDatePicker(context: context, initialDate: initial, firstDate: first, lastDate: last);
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l = AppLocalizations.of(context);
    final text = Theme.of(context).textTheme;
    final zone = ref.watch(zoneProvider);
    final statuses = query.phase == JobPhaseDto.open ? _openStatuses : _finishedStatuses;
    JobStatus? selectedStatus;
    for (final status in statuses) {
      if (status == query.status) selectedStatus = status;
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Wrap(
          spacing: 12,
          runSpacing: 8,
          crossAxisAlignment: WrapCrossAlignment.end,
          children: [
            Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(l.job_filter_status, style: text.labelSmall),
                DropdownButton<String>(
                  key: const ValueKey('job-filter-status'),
                  value: selectedStatus?.toJson() ?? '',
                  underline: const SizedBox.shrink(),
                  items: [
                    DropdownMenuItem(value: '', child: Text(l.job_filter_any_status)),
                    for (final status in statuses)
                      DropdownMenuItem(value: status.toJson(), child: Text(jobStatusLabel(context, status))),
                  ],
                  onChanged: (value) {
                    if (value == null) return;
                    if (value.isEmpty) {
                      onChanged(query.copyWith(clearStatus: true));
                    } else {
                      onChanged(query.copyWith(status: JobStatus.fromJson(value)));
                    }
                  },
                ),
              ],
            ),
            Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(l.job_filter_runs, style: text.labelSmall),
                DropdownButton<String>(
                  key: const ValueKey('job-filter-runs'),
                  value: query.dryRun == null ? '' : (query.dryRun! ? 'only' : 'none'),
                  underline: const SizedBox.shrink(),
                  items: [
                    DropdownMenuItem(value: '', child: Text(l.job_filter_any_runs)),
                    DropdownMenuItem(value: 'only', child: Text(l.job_filter_only_tests)),
                    DropdownMenuItem(value: 'none', child: Text(l.job_filter_no_tests)),
                  ],
                  onChanged: (value) {
                    if (value == null) return;
                    switch (value) {
                      case 'only':
                        onChanged(query.copyWith(dryRun: true));
                      case 'none':
                        onChanged(query.copyWith(dryRun: false));
                      default:
                        onChanged(query.copyWith(clearDryRun: true));
                    }
                  },
                ),
              ],
            ),
            SizedBox(
              width: 180,
              child: CampaignSelector(
                value: query.campaignId,
                onChanged: (id) => id == null
                    ? onChanged(query.copyWith(clearCampaign: true))
                    : onChanged(query.copyWith(campaignId: id)),
              ),
            ),
            Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(l.job_filter_from, style: text.labelSmall),
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    OutlinedButton(
                      key: const ValueKey('job-filter-from'),
                      style: OutlinedButton.styleFrom(minimumSize: const Size(0, 48)),
                      onPressed: () async {
                        final picked = await _pickDay(context, ref, query.from);
                        if (picked != null) onChanged(query.copyWith(from: dayBounds(picked, zone).start));
                      },
                      child: Text(query.from == null ? '—' : formatDate(context, query.from!, zone: zone)),
                    ),
                    if (query.from != null)
                      IconButton(
                        key: const ValueKey('job-filter-from-clear'),
                        tooltip: l.job_filter_clear,
                        icon: const Icon(LucideIcons.x, size: 18),
                        onPressed: () => onChanged(query.copyWith(clearFrom: true)),
                      ),
                  ],
                ),
              ],
            ),
            Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(l.job_filter_to, style: text.labelSmall),
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    OutlinedButton(
                      key: const ValueKey('job-filter-to'),
                      style: OutlinedButton.styleFrom(minimumSize: const Size(0, 48)),
                      onPressed: () async {
                        final picked = await _pickDay(context, ref, query.to);
                        if (picked != null) onChanged(query.copyWith(to: dayBounds(picked, zone).end));
                      },
                      child: Text(query.to == null ? '—' : formatDate(context, query.to!, zone: zone)),
                    ),
                    if (query.to != null)
                      IconButton(
                        key: const ValueKey('job-filter-to-clear'),
                        tooltip: l.job_filter_clear,
                        icon: const Icon(LucideIcons.x, size: 18),
                        onPressed: () => onChanged(query.copyWith(clearTo: true)),
                      ),
                  ],
                ),
              ],
            ),
          ],
        ),
        if (query.postId != null) ...[
          const SizedBox(height: 8),
          Align(
            alignment: AlignmentDirectional.centerStart,
            child: InputChip(
              key: const ValueKey('job-filter-post-chip'),
              label: Text(l.job_filter_post),
              onDeleted: () => onChanged(query.copyWith(clearPost: true)),
              deleteButtonTooltipMessage: l.job_filter_clear_post,
            ),
          ),
        ],
      ],
    );
  }
}
