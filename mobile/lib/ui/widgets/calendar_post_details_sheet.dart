import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:material_ui/material_ui.dart';
import 'package:postit/api/exports.dart';
import 'package:postit/l10n/gen/app_localizations.dart';
import 'package:postit/state/calendar.dart';
import 'package:postit/state/media.dart';
import 'package:postit/state/platforms.dart';
import 'package:postit/state/publishing.dart';
import 'package:postit/ui/calendar/calendar_math.dart';
import 'package:postit/ui/errors/messages.dart';
import 'package:postit/ui/format.dart';
import 'package:postit/ui/publishing/delivery_states.dart';
import 'package:postit/ui/theme/tokens.dart';
import 'package:postit/ui/widgets/auto_text.dart';
import 'package:postit/ui/widgets/media_thumb.dart';
import 'package:postit/ui/widgets/platform_badge.dart';
import 'package:postit/ui/widgets/status_badge.dart';
import 'package:url_launcher/url_launcher.dart';

/// What the enlarged post asks its calendar to do after it closes.
enum CalendarDetailsAction { openJob, move }

/// The enlarged calendar post: its time and status, whole text once loaded, media, link,
/// accounts, campaign, and its actions. Pops with the chosen [CalendarDetailsAction].
class CalendarPostDetailsSheet extends ConsumerWidget {
  const CalendarPostDetailsSheet({super.key, required this.item, required this.zone, required this.canMove});

  final CalendarItemDto item;
  final String zone;
  final bool canMove;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l = AppLocalizations.of(context);
    final tokens = context.tokens;
    final text = Theme.of(context).textTheme;
    final postAsync = ref.watch(calendarPostProvider(item.postId));
    final accounts = ref.watch(jobAccountsProvider).value ?? const <AccountDto>[];
    final platforms = ref.watch(platformsProvider).value ?? const <AgentDescriptor>[];
    final campaigns = ref.watch(jobCampaignsProvider).value ?? const <CampaignDto>[];
    String? campaignName;
    for (final campaign in campaigns) {
      if (campaign.id == item.campaignId) {
        campaignName = campaign.name;
        break;
      }
    }
    final post = postAsync.value;
    final head = item.textHead.isEmpty ? l.queue_no_text : item.textHead;
    final body = post == null ? head : (post.text.isEmpty ? l.queue_no_text : post.text);
    final link = post == null ? null : safeCalendarLink(post.link);
    final media = post?.media ?? const <PostMediaDto>[];
    final canMoveTo = canMove && item.status == JobStatus.scheduled;

    AgentDescriptor? platformFor(AccountDto account) {
      for (final platform in platforms) {
        if (platform.platform.toJson() == account.platform) return platform;
      }
      return null;
    }

    return SafeArea(
      top: false,
      child: Semantics(
        label: l.calendar_details_label,
        child: Padding(
          padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Flexible(
                child: SingleChildScrollView(
                  padding: const EdgeInsets.fromLTRB(20, 16, 20, 20),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Row(
                        children: [
                          Expanded(
                            child: Text(
                              formatDateTime(context, item.scheduledAt, zone: zone),
                              key: const ValueKey('calendar-details-time'),
                              style: text.titleMedium?.copyWith(
                                fontFamily: 'JetBrainsMono',
                                fontFeatures: const [FontFeature.tabularFigures()],
                              ),
                            ),
                          ),
                          StatusBadge(tone: jobStatusTone(item.status), label: jobStatusLabel(context, item.status)),
                        ],
                      ),
                      const SizedBox(height: 12),
                      AutoDirectionText(body, key: const ValueKey('calendar-details-text')),
                      if (postAsync.isLoading)
                        Padding(
                          padding: const EdgeInsets.only(top: 6),
                          child: Text(
                            l.calendar_details_loading,
                            key: const ValueKey('calendar-details-loading'),
                            style: text.bodySmall?.copyWith(color: tokens.inkMuted),
                          ),
                        ),
                      if (postAsync.hasError && !postAsync.isLoading)
                        Padding(
                          padding: const EdgeInsets.only(top: 6),
                          child: Text(
                            messageFor(context, postAsync.error!),
                            style: text.bodySmall?.copyWith(color: tokens.danger),
                          ),
                        ),
                      if (post != null && post.overrides.isNotEmpty)
                        Padding(
                          padding: const EdgeInsets.only(top: 6),
                          child: Text(
                            l.calendar_details_own_versions,
                            style: text.bodySmall?.copyWith(color: tokens.inkMuted),
                          ),
                        ),
                      if (link != null)
                        Padding(
                          padding: const EdgeInsets.only(top: 8),
                          child: Align(
                            alignment: AlignmentDirectional.centerStart,
                            child: TextButton(
                              key: const ValueKey('calendar-details-link'),
                              style: TextButton.styleFrom(padding: EdgeInsets.zero),
                              onPressed: () => launchUrl(Uri.parse(link), mode: LaunchMode.externalApplication),
                              child: Text(link, textDirection: TextDirection.ltr),
                            ),
                          ),
                        ),
                      if (media.isNotEmpty) ...[
                        const SizedBox(height: 8),
                        Wrap(
                          spacing: 8,
                          runSpacing: 8,
                          children: [for (final file in media) _DetailMedia(mediaId: file.mediaId)],
                        ),
                      ],
                      if (item.accountIds.isNotEmpty) ...[
                        const SizedBox(height: 12),
                        Text(l.calendar_details_accounts, style: text.labelMedium?.copyWith(color: tokens.inkMuted)),
                        const SizedBox(height: 4),
                        Wrap(
                          spacing: 12,
                          runSpacing: 6,
                          children: [
                            for (final id in item.accountIds)
                              Builder(
                                builder: (context) {
                                  AccountDto? account;
                                  for (final candidate in accounts) {
                                    if (candidate.id == id) {
                                      account = candidate;
                                      break;
                                    }
                                  }
                                  final platform = account == null ? null : platformFor(account);
                                  return Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      if (platform != null) ...[
                                        PlatformBadge(platform: platform, size: 20, showName: false),
                                        const SizedBox(width: 6),
                                      ],
                                      AutoDirectionText(account?.displayName ?? id, style: text.bodyMedium),
                                    ],
                                  );
                                },
                              ),
                          ],
                        ),
                      ],
                      if (campaignName != null) ...[
                        const SizedBox(height: 12),
                        Row(
                          children: [
                            Text(
                              '${l.calendar_details_campaign}: ',
                              style: text.bodySmall?.copyWith(color: tokens.inkMuted),
                            ),
                            Flexible(child: AutoDirectionText(campaignName, style: text.bodyMedium)),
                          ],
                        ),
                      ],
                      const SizedBox(height: 16),
                      Wrap(
                        alignment: WrapAlignment.end,
                        spacing: 8,
                        runSpacing: 8,
                        children: [
                          OutlinedButton(
                            key: const ValueKey('calendar-open-job'),
                            onPressed: () => Navigator.of(context).pop(CalendarDetailsAction.openJob),
                            child: Text(l.calendar_open_job),
                          ),
                          if (canMoveTo)
                            FilledButton(
                              key: const ValueKey('calendar-move-to'),
                              onPressed: () => Navigator.of(context).pop(CalendarDetailsAction.move),
                              child: Text(l.calendar_move_to),
                            ),
                        ],
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _DetailMedia extends ConsumerWidget {
  const _DetailMedia({required this.mediaId});
  final String mediaId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final media = ref.watch(mediaItemProvider(mediaId)).value;
    if (media == null) {
      final tokens = context.tokens;
      return SizedBox(
        width: 72,
        height: 72,
        child: ColoredBox(
          color: tokens.raised,
          child: Icon(LucideIcons.image, size: 24, color: tokens.inkMuted),
        ),
      );
    }
    return MediaThumb(media: media, size: 72);
  }
}
