import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:postit/api/exports.dart';
import 'package:postit/l10n/gen/app_localizations.dart';
import 'package:postit/state/campaigns.dart';
import 'package:postit/state/composer.dart';
import 'package:postit/state/providers.dart';
import 'package:postit/state/user_preferences.dart';
import 'package:postit/state/workspace.dart';
import 'package:postit/ui/compose/leave_guard.dart';
import 'package:postit/ui/format.dart';
import 'package:postit/ui/labels.dart';
import 'package:postit/ui/widgets/auto_text.dart';
import 'package:postit/ui/widgets/campaign_selector.dart';
import 'package:postit/ui/widgets/color_swatch_picker.dart';
import 'package:postit/ui/widgets/load_error.dart';
import 'package:postit/ui/widgets/status_badge.dart';

/// The New tab's root: posts filtered by status and campaign, with the way into the composer.
class DraftsScreen extends ConsumerStatefulWidget {
  const DraftsScreen({super.key});

  @override
  ConsumerState<DraftsScreen> createState() => _DraftsScreenState();
}

class _DraftsScreenState extends ConsumerState<DraftsScreen> {
  final _scroll = ScrollController();

  @override
  void initState() {
    super.initState();
    _scroll.addListener(() {
      if (_scroll.position.extentAfter < 300) ref.read(postsListProvider.notifier).loadMore();
    });
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  Future<void> _refresh() async {
    ref.invalidate(allActiveCampaignsProvider);
    await ref.read(postsListProvider.notifier).refresh();
  }

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final text = Theme.of(context).textTheme;
    final access = ref.watch(workspaceAccessProvider);
    final canEdit = access.atLeast(DelegatedLevel.edit);
    final list = ref.watch(postsListProvider);
    final campaigns = ref.watch(allActiveCampaignsProvider).value ?? const <CampaignDto>[];
    final now = ref.watch(clockProvider)();
    final zone = ref.watch(zoneProvider);
    final campaignById = {for (final campaign in campaigns) campaign.id: campaign};
    final selectedStatus = list.value?.status ?? PostStatusDto.draft;
    final selectedCampaign = list.value?.campaignId;
    const filters = <PostStatusDto?>[
      PostStatusDto.draft,
      PostStatusDto.scheduled,
      PostStatusDto.publishing,
      PostStatusDto.published,
      PostStatusDto.partial,
      PostStatusDto.failed,
      null,
    ];

    return Scaffold(
      appBar: AppBar(title: Text(l.drafts_title)),
      floatingActionButton: canEdit
          ? FloatingActionButton.extended(
              key: const ValueKey('drafts-new-post'),
              onPressed: () => openComposerAt(context, ref, '/compose/new'),
              icon: const Icon(LucideIcons.plus, size: 20),
              label: Text(l.drafts_new_post),
            )
          : null,
      body: Column(
        children: [
          SizedBox(
            height: 56,
            child: SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              child: Row(
                children: [
                  for (final status in filters) ...[
                    ChoiceChip(
                      key: ValueKey('drafts-filter-${status?.toJson() ?? 'all'}'),
                      label: Text(status == null ? l.drafts_status_all : postStatusLabel(context, status)),
                      selected: status == selectedStatus,
                      onSelected: (_) => ref.read(postsListProvider.notifier).setStatus(status),
                    ),
                    const SizedBox(width: 8),
                  ],
                ],
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
            child: CampaignSelector(
              value: selectedCampaign,
              onChanged: (campaign) => ref.read(postsListProvider.notifier).setCampaign(campaign),
            ),
          ),
          Expanded(
            child: switch (list) {
              AsyncError() => LoadError(state: list, onRetry: () => ref.invalidate(postsListProvider)),
              AsyncData(:final value) => RefreshIndicator(
                onRefresh: _refresh,
                child: value.items.isEmpty
                    ? ListView(
                        physics: const AlwaysScrollableScrollPhysics(),
                        children: [
                          Padding(
                            padding: const EdgeInsets.all(32),
                            child: Center(child: Text(l.drafts_empty, style: text.bodySmall)),
                          ),
                        ],
                      )
                    : ListView.builder(
                        controller: _scroll,
                        physics: const AlwaysScrollableScrollPhysics(),
                        itemCount: value.items.length + (value.items.length < value.total ? 1 : 0),
                        itemBuilder: (context, index) {
                          if (index >= value.items.length) {
                            return const Padding(
                              padding: EdgeInsets.all(16),
                              child: Center(child: CircularProgressIndicator()),
                            );
                          }
                          final post = value.items[index];
                          final lines = post.text.split('\n');
                          final firstLine = lines.first.trim();
                          final headline = firstLine.isEmpty ? l.drafts_no_text : firstLine;
                          final campaign = post.campaignId == null ? null : campaignById[post.campaignId];
                          final swatch = campaignColor(campaign?.color);
                          return Card(
                            key: ValueKey('draft-post-${post.id}'),
                            margin: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                            child: ListTile(
                              title: AutoDirectionText(headline, style: text.bodyLarge),
                              subtitle: Padding(
                                padding: const EdgeInsets.only(top: 4),
                                child: Wrap(
                                  spacing: 8,
                                  runSpacing: 4,
                                  crossAxisAlignment: WrapCrossAlignment.center,
                                  children: [
                                    StatusBadge(
                                      tone: postStatusTone(post.status),
                                      label: postStatusLabel(context, post.status),
                                    ),
                                    if (swatch != null)
                                      Container(
                                        key: ValueKey('draft-campaign-swatch-${post.id}'),
                                        width: 10,
                                        height: 10,
                                        decoration: BoxDecoration(color: swatch, shape: BoxShape.circle),
                                      ),
                                    Text(
                                      formatRelative(context, post.updatedAt, now: now, zone: zone),
                                      style: text.labelSmall,
                                    ),
                                  ],
                                ),
                              ),
                              onTap: () => openComposerAt(context, ref, '/compose/${post.id}'),
                            ),
                          );
                        },
                      ),
              ),
              _ => const Center(child: CircularProgressIndicator()),
            },
          ),
        ],
      ),
    );
  }
}
