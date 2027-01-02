import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:postit/api/exports.dart';
import 'package:postit/l10n/gen/app_localizations.dart';
import 'package:postit/state/accounts.dart';
import 'package:postit/state/ai.dart';
import 'package:postit/state/brand_profile.dart';
import 'package:postit/state/platforms.dart';
import 'package:postit/state/providers.dart';
import 'package:postit/state/publishing.dart';
import 'package:postit/state/user_preferences.dart';
import 'package:postit/state/workspace.dart';
import 'package:postit/ui/compose/leave_guard.dart';
import 'package:postit/ui/format.dart';
import 'package:postit/ui/labels.dart';
import 'package:postit/ui/publishing/delivery_states.dart';
import 'package:postit/ui/theme/tokens.dart';
import 'package:postit/ui/widgets/auto_text.dart';
import 'package:postit/ui/widgets/forward_chevron.dart';
import 'package:postit/ui/widgets/label_text.dart';
import 'package:postit/ui/widgets/platform_badge.dart';
import 'package:postit/ui/widgets/setup_checklist_card.dart';
import 'package:postit/ui/widgets/status_badge.dart';
import 'package:postit/ui/widgets/workspace_switcher.dart';

String greetingFor(AppLocalizations l, DateTime now, String name) => now.hour < 12
    ? l.home_greeting_morning(name)
    : now.hour < 18
    ? l.home_greeting_afternoon(name)
    : l.home_greeting_evening(name);

Future<void> _safely(Future<Object?> future) async {
  try {
    await future;
  } on Object {
    // A failed reload keeps the screen usable; the section shows what it has.
  }
}

class HomeScreen extends ConsumerWidget {
  const HomeScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l = AppLocalizations.of(context);
    final me = ref.watch(meProvider).value;
    if (me == null) return const SizedBox.shrink();
    final now = ref.watch(clockProvider)();
    final zone = ref.watch(zoneProvider);
    final localNow = wallTime(now, zone);
    final isAdmin = me.role == RoleDto.admin;
    final text = Theme.of(context).textTheme;
    final tokens = context.tokens;
    final firstName = me.displayName.split(' ').first;
    final access = ref.watch(workspaceAccessProvider);
    final canEdit = access.atLeast(DelegatedLevel.edit);
    final accounts = ref.watch(accountsProvider).value?.items ?? const <AccountDto>[];
    final platforms = ref.watch(platformsProvider).value ?? const <AgentDescriptor>[];

    const upNextQuery = PublishJobsQuery(phase: JobPhaseDto.open, pageSize: 3);
    final utcNow = now.toUtc();
    final cutoff = DateTime.utc(utcNow.year, utcNow.month, utcNow.day).subtract(const Duration(days: 7));
    final failedQuery = PublishJobsQuery(
      phase: JobPhaseDto.finished,
      status: JobStatus.failed,
      dryRun: false,
      from: cutoff,
      pageSize: 3,
    );
    final partialQuery = PublishJobsQuery(
      phase: JobPhaseDto.finished,
      status: JobStatus.partial,
      dryRun: false,
      from: cutoff,
      pageSize: 3,
    );
    final upNextAsync = ref.watch(publishJobsProvider(upNextQuery));
    final failedAsync = ref.watch(publishJobsProvider(failedQuery));
    final partialAsync = ref.watch(publishJobsProvider(partialQuery));

    AgentDescriptor? platformFor(AccountDto account) {
      for (final platform in platforms) {
        if (platform.platform.toJson() == account.platform) return platform;
      }
      return null;
    }

    final upNext = upNextAsync.value?.items ?? const <PublishJobSummaryDto>[];
    final needsAccounts = [
      for (final account in accounts)
        if (account.status == AccountStatusDto.needsReconnect || account.status == AccountStatusDto.revoked) account,
    ];
    final needsJobs = [
      for (final job in [...?failedAsync.value?.items, ...?partialAsync.value?.items])
        if (!job.dryRun &&
            (job.status == JobStatus.failed || job.status == JobStatus.partial) &&
            !job.scheduledAt.isBefore(cutoff))
          job,
    ]..sort((a, b) => b.scheduledAt.compareTo(a.scheduledAt));
    final newestNeeds = needsJobs.take(3).toList();

    return Scaffold(
      body: SafeArea(
        child: RefreshIndicator(
          onRefresh: () async {
            ref
              ..invalidate(meProvider)
              ..invalidate(workspacesProvider)
              ..invalidate(pendingCountProvider)
              ..invalidate(activeAdminCountProvider)
              ..invalidate(accountsProvider)
              ..invalidate(brandProfileProvider)
              ..invalidate(aiProvidersProvider);
            retryFailedAiPresets(ref);
            for (final query in [upNextQuery, failedQuery, partialQuery]) {
              ref.invalidate(publishJobsProvider(query));
            }
            await Future.wait([
              _safely(ref.read(accountsProvider.future)),
              for (final query in [upNextQuery, failedQuery, partialQuery])
                _safely(ref.read(publishJobsProvider(query).future)),
            ]);
          },
          child: ListView(
            physics: const AlwaysScrollableScrollPhysics(),
            padding: const EdgeInsets.all(16),
            children: [
              LabelText(formatDate(context, now, pattern: 'EEEE, d MMMM', zone: zone)),
              const SizedBox(height: 4),
              Text(greetingFor(l, localNow, isolate(firstName)), style: text.headlineMedium),
              const SizedBox(height: 8),
              const WorkspaceSwitcher(),
              const SizedBox(height: 8),
              if (isAdmin && ref.watch(activeAdminCountProvider).value == 1)
                Card(
                  color: tokens.surface,
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(12),
                    side: BorderSide(color: tokens.warning),
                  ),
                  child: ListTile(
                    leading: Icon(LucideIcons.triangleAlert, size: 20, color: tokens.warning),
                    title: Text(l.home_admin_warning, style: TextStyle(color: tokens.ink)),
                  ),
                ),
              if (isAdmin) ...[
                const SizedBox(height: 8),
                Card(
                  child: Padding(
                    padding: const EdgeInsets.all(16),
                    child: Row(
                      children: [
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              LabelText(l.home_queue_title),
                              Text(
                                formatNumber(context, ref.watch(pendingCountProvider).value ?? 0),
                                style: text.displaySmall,
                              ),
                              Text(l.home_queue_waiting, style: text.bodySmall),
                            ],
                          ),
                        ),
                        FilledButton(onPressed: () => context.go('/profile/users'), child: Text(l.home_queue_review)),
                      ],
                    ),
                  ),
                ),
              ],
              const SizedBox(height: 16),
              const SetupChecklistCard(),
              Row(
                children: [
                  Expanded(child: Text(l.home_up_next, style: text.titleMedium)),
                  TextButton(
                    key: const ValueKey('home-see-all'),
                    onPressed: () => context.go('/home/queue'),
                    child: Text(l.home_see_all),
                  ),
                ],
              ),
              if (upNextAsync.isLoading && !upNextAsync.hasValue)
                const Padding(
                  padding: EdgeInsets.symmetric(vertical: 16),
                  child: Center(child: CircularProgressIndicator()),
                )
              else if (upNext.isEmpty)
                Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(l.home_up_next_empty, style: text.bodySmall),
                    if (canEdit) ...[
                      const SizedBox(height: 8),
                      FilledButton(
                        key: const ValueKey('home-new-post'),
                        onPressed: () => openComposerAt(context, ref, '/compose/new'),
                        child: Text(l.drafts_new_post),
                      ),
                    ],
                  ],
                )
              else
                Card(
                  child: Column(
                    children: [
                      for (var i = 0; i < upNext.length; i++) ...[
                        if (i > 0) const Divider(height: 1),
                        ListTile(
                          key: ValueKey('home-job-${upNext[i].id}'),
                          title: AutoDirectionText(
                            upNext[i].textHead.isEmpty ? l.queue_no_text : upNext[i].textHead,
                            style: text.titleSmall,
                          ),
                          subtitle: Text(l.home_account_count(upNext[i].accountIds.length)),
                          trailing: Column(
                            mainAxisAlignment: MainAxisAlignment.center,
                            crossAxisAlignment: CrossAxisAlignment.end,
                            children: [
                              StatusBadge(
                                tone: jobStatusTone(upNext[i].status),
                                label: jobStatusLabel(context, upNext[i].status),
                              ),
                              const SizedBox(height: 2),
                              Text(formatDateTime(context, upNext[i].scheduledAt, zone: zone), style: text.labelSmall),
                            ],
                          ),
                          onTap: () => context.go('/home/publish-jobs/${upNext[i].id}'),
                        ),
                      ],
                    ],
                  ),
                ),
              if (needsAccounts.isNotEmpty || newestNeeds.isNotEmpty) ...[
                const SizedBox(height: 16),
                Text(l.home_needs_you, style: text.titleMedium),
                const SizedBox(height: 4),
                Card(
                  child: Column(
                    children: [
                      for (var i = 0; i < needsAccounts.length; i++) ...[
                        if (i > 0) const Divider(height: 1),
                        Builder(
                          builder: (context) {
                            final account = needsAccounts[i];
                            final platform = platformFor(account);
                            return ListTile(
                              key: ValueKey('home-account-${account.id}'),
                              leading: platform == null
                                  ? null
                                  : PlatformBadge(platform: platform, size: 20, showName: false),
                              title: AutoDirectionText(account.displayName, style: text.titleSmall),
                              subtitle: platform == null ? null : Text(platform.displayName),
                              trailing: StatusBadge(
                                tone: accountStatusTone(account.status),
                                label: accountStatusLabel(context, account.status),
                              ),
                              onTap: () => context.go('/profile/accounts/${account.id}'),
                            );
                          },
                        ),
                      ],
                      for (var i = 0; i < newestNeeds.length; i++) ...[
                        if (needsAccounts.isNotEmpty || i > 0) const Divider(height: 1),
                        Builder(
                          builder: (context) {
                            final job = newestNeeds[i];
                            return ListTile(
                              key: ValueKey('home-needs-job-${job.id}'),
                              title: AutoDirectionText(
                                job.textHead.isEmpty ? l.queue_no_text : job.textHead,
                                style: text.titleSmall,
                              ),
                              subtitle: Text(l.home_account_count(job.accountIds.length)),
                              trailing: Column(
                                mainAxisAlignment: MainAxisAlignment.center,
                                crossAxisAlignment: CrossAxisAlignment.end,
                                children: [
                                  StatusBadge(
                                    tone: jobStatusTone(job.status),
                                    label: jobStatusLabel(context, job.status),
                                  ),
                                  const SizedBox(height: 2),
                                  Text(formatDateTime(context, job.scheduledAt, zone: zone), style: text.labelSmall),
                                ],
                              ),
                              onTap: () => context.go('/home/publish-jobs/${job.id}'),
                            );
                          },
                        ),
                      ],
                    ],
                  ),
                ),
              ],
              const SizedBox(height: 16),
              Text(l.home_quick_links, style: text.titleMedium),
              const SizedBox(height: 4),
              Card(
                child: Column(
                  children: [
                    for (final (i, link) in [
                      (const ValueKey('home-link-queue'), LucideIcons.clock, l.queue_title, '/home/queue'),
                      (const ValueKey('home-link-history'), LucideIcons.history, l.history_title, '/home/history'),
                      (const ValueKey('home-link-media'), LucideIcons.image, l.media_title, '/profile/media'),
                      (
                        const ValueKey('home-link-campaigns'),
                        LucideIcons.megaphone,
                        l.campaigns_title,
                        '/profile/campaigns',
                      ),
                      (const ValueKey('home-link-brand'), LucideIcons.palette, l.brand_title, '/profile/brand'),
                      (const ValueKey('home-link-accounts'), LucideIcons.atSign, l.accounts_title, '/profile/accounts'),
                      (
                        const ValueKey('home-link-contacts'),
                        LucideIcons.contactRound,
                        l.contacts_title,
                        '/profile/contacts',
                      ),
                      if (ref.watch(aiAvailableProvider) == true && canEdit)
                        (const ValueKey('home-link-ai'), LucideIcons.sparkles, l.ai_providers_title, '/profile/ai'),
                      (
                        const ValueKey('home-link-target-groups'),
                        LucideIcons.tags,
                        l.accounts_groups,
                        '/profile/target-groups',
                      ),
                    ].indexed) ...[
                      if (i > 0) const Divider(height: 1),
                      ListTile(
                        key: link.$1,
                        leading: Icon(link.$2, size: 20),
                        title: Text(link.$3),
                        trailing: const ForwardChevron(),
                        onTap: () => context.go(link.$4),
                      ),
                    ],
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
