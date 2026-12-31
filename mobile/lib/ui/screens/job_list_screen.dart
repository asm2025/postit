import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:postit/api/exports.dart';
import 'package:postit/l10n/gen/app_localizations.dart';
import 'package:postit/state/platforms.dart';
import 'package:postit/state/publishing.dart';
import 'package:postit/state/user_preferences.dart';
import 'package:postit/state/workspace.dart';
import 'package:postit/ui/compose/leave_guard.dart';
import 'package:postit/ui/format.dart';
import 'package:postit/ui/publishing/delivery_states.dart';
import 'package:postit/ui/theme/tokens.dart';
import 'package:postit/ui/widgets/auto_text.dart';
import 'package:postit/ui/widgets/color_swatch_picker.dart';
import 'package:postit/ui/widgets/job_filters_bar.dart';
import 'package:postit/ui/widgets/load_error.dart';
import 'package:postit/ui/widgets/platform_badge.dart';
import 'package:postit/ui/widgets/status_badge.dart';

/// The queue (open jobs) and history (finished jobs): the same filters and row layout.
class JobListScreen extends ConsumerStatefulWidget {
  const JobListScreen({super.key, required this.phase});
  final JobPhaseDto phase;

  @override
  ConsumerState<JobListScreen> createState() => _JobListScreenState();
}

class _JobListScreenState extends ConsumerState<JobListScreen> {
  final _scroll = ScrollController();
  late PublishJobsQuery _query = PublishJobsQuery(phase: widget.phase);
  String? _urlPost;

  bool get _isOpen => widget.phase == JobPhaseDto.open;
  String get _path => _isOpen ? '/home/queue' : '/home/history';

  @override
  void initState() {
    super.initState();
    _scroll.addListener(() {
      if (_scroll.position.extentAfter < 300) ref.read(publishJobsProvider(_query).notifier).loadMore();
    });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final post = GoRouterState.of(context).uri.queryParameters['post'];
    if (post != _urlPost) {
      _urlPost = post;
      _query = post == null ? _query.copyWith(clearPost: true) : _query.copyWith(postId: post);
    }
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  void _onFilterChanged(PublishJobsQuery next) {
    setState(() => _query = next);
    if (next.postId == null && _urlPost != null) {
      _urlPost = null;
      GoRouter.of(context).go(_path);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final text = Theme.of(context).textTheme;
    final zone = ref.watch(zoneProvider);
    final list = ref.watch(publishJobsProvider(_query));
    final accounts = ref.watch(jobAccountsProvider).value ?? const <AccountDto>[];
    final platforms = ref.watch(platformsProvider).value ?? const <AgentDescriptor>[];
    final campaigns = ref.watch(jobCampaignsProvider).value ?? const <CampaignDto>[];
    final canEdit = ref.watch(workspaceAccessProvider).atLeast(DelegatedLevel.edit);

    Widget content() {
      if (list.hasError && !list.hasValue) {
        return LoadError(state: list, onRetry: () => ref.invalidate(publishJobsProvider(_query)));
      }
      if (!list.hasValue) {
        return const Padding(
          padding: EdgeInsets.symmetric(vertical: 32),
          child: Center(child: CircularProgressIndicator()),
        );
      }
      final data = list.requireValue;
      if (data.items.isEmpty) {
        if (!_isOpen) return Text(l.history_empty, style: text.bodySmall);
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(l.queue_empty, style: text.bodySmall),
            if (canEdit) ...[
              const SizedBox(height: 12),
              FilledButton(
                key: const ValueKey('queue-new-post'),
                onPressed: () => openComposerAt(context, ref, '/compose/new'),
                child: Text(l.drafts_new_post),
              ),
            ],
          ],
        );
      }
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (final job in data.items)
            _JobRow(job: job, accounts: accounts, platforms: platforms, campaigns: campaigns, zone: zone),
          if (data.items.length < data.total)
            const Padding(
              padding: EdgeInsets.all(16),
              child: Center(child: CircularProgressIndicator()),
            ),
        ],
      );
    }

    return Scaffold(
      appBar: AppBar(title: Text(_isOpen ? l.queue_title : l.history_title)),
      body: RefreshIndicator(
        onRefresh: () async {
          ref
            ..invalidate(jobAccountsProvider)
            ..invalidate(publishJobsProvider(_query));
          await ref.read(publishJobsProvider(_query).future);
        },
        child: ListView(
          controller: _scroll,
          physics: const AlwaysScrollableScrollPhysics(),
          padding: const EdgeInsets.all(16),
          children: [
            Text(_isOpen ? l.queue_intro : l.history_intro, style: text.bodySmall),
            const SizedBox(height: 12),
            JobFiltersBar(query: _query, onChanged: _onFilterChanged),
            const SizedBox(height: 12),
            content(),
          ],
        ),
      ),
    );
  }
}

class _JobRow extends StatelessWidget {
  const _JobRow({
    required this.job,
    required this.accounts,
    required this.platforms,
    required this.campaigns,
    required this.zone,
  });

  final PublishJobSummaryDto job;
  final List<AccountDto> accounts;
  final List<AgentDescriptor> platforms;
  final List<CampaignDto> campaigns;
  final String zone;

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final text = Theme.of(context).textTheme;
    final tokens = context.tokens;
    CampaignDto? campaign;
    for (final candidate in campaigns) {
      if (candidate.id == job.campaignId) {
        campaign = candidate;
        break;
      }
    }
    final swatch = campaignColor(campaign?.color);
    final head = job.textHead.isEmpty ? l.queue_no_text : job.textHead;
    return Card(
      key: ValueKey('job-row-${job.id}'),
      margin: const EdgeInsets.only(bottom: 8),
      child: InkWell(
        borderRadius: BorderRadius.circular(12),
        onTap: () => GoRouter.of(context).go('/home/publish-jobs/${job.id}'),
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Expanded(child: AutoDirectionText(head, style: text.titleMedium)),
                  if (job.dryRun) ...[
                    const SizedBox(width: 8),
                    DecoratedBox(
                      decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(4),
                        border: Border.all(color: tokens.lineStrong),
                      ),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                        child: Text(l.queue_test_run, style: text.labelSmall),
                      ),
                    ),
                  ],
                ],
              ),
              const SizedBox(height: 6),
              Wrap(
                spacing: 8,
                runSpacing: 4,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  for (final accountId in job.accountIds)
                    Builder(
                      builder: (context) {
                        AccountDto? account;
                        for (final candidate in accounts) {
                          if (candidate.id == accountId) {
                            account = candidate;
                            break;
                          }
                        }
                        AgentDescriptor? platform;
                        if (account != null) {
                          for (final candidate in platforms) {
                            if (candidate.platform.toJson() == account.platform) {
                              platform = candidate;
                              break;
                            }
                          }
                        }
                        if (platform == null) return const SizedBox.shrink();
                        return Tooltip(
                          message: account?.displayName ?? accountId,
                          child: PlatformBadge(platform: platform, size: 20, showName: false),
                        );
                      },
                    ),
                  StatusBadge(tone: jobStatusTone(job.status), label: jobStatusLabel(context, job.status)),
                  Text(formatDateTime(context, job.scheduledAt, zone: zone), style: text.bodySmall),
                  if (swatch != null)
                    Container(
                      key: ValueKey('job-campaign-swatch-${job.id}'),
                      width: 10,
                      height: 10,
                      decoration: BoxDecoration(color: swatch, shape: BoxShape.circle),
                    ),
                  if (campaign != null) AutoDirectionText(campaign.name, style: text.bodySmall),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}
