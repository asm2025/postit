import 'dart:async';

import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:postit/api/exports.dart';
import 'package:postit/l10n/gen/app_localizations.dart';
import 'package:postit/state/accounts.dart';
import 'package:postit/state/ai.dart';
import 'package:postit/state/composer.dart';
import 'package:postit/state/composer_state.dart';
import 'package:postit/state/media.dart';
import 'package:postit/state/open_composer.dart';
import 'package:postit/state/user_preferences.dart';
import 'package:postit/state/platforms.dart';
import 'package:postit/state/validation.dart';
import 'package:postit/state/workspace.dart';
import 'package:postit/ui/compose/fixes.dart';
import 'package:postit/ui/compose/formats.dart';
import 'package:postit/ui/compose/leave_guard.dart';
import 'package:postit/ui/compose/text_measure.dart';
import 'package:postit/ui/ai/ai_failures.dart';
import 'package:postit/ui/ai/ai_generate_helpers.dart';
import 'package:postit/ui/errors/messages.dart';
import 'package:postit/ui/format.dart';
import 'package:postit/ui/i18n/agent_text.dart';
import 'package:postit/ui/theme/tokens.dart';
import 'package:postit/ui/widgets/ai_draft_sheet.dart';
import 'package:postit/ui/widgets/ai_random_mode.dart';
import 'package:postit/ui/widgets/auto_text.dart';
import 'package:postit/ui/widgets/campaign_selector.dart';
import 'package:postit/ui/widgets/confirm_dialog.dart';
import 'package:postit/ui/widgets/email_target_section.dart';
import 'package:postit/ui/widgets/load_error.dart';
import 'package:postit/ui/widgets/media_picker_sheet.dart';
import 'package:postit/ui/widgets/media_thumb.dart';
import 'package:postit/ui/widgets/notice_list.dart';
import 'package:postit/ui/widgets/schedule_input.dart';
import 'package:postit/ui/widgets/target_override_section.dart';
import 'package:postit/ui/widgets/target_picker_sheet.dart';
import 'package:postit/ui/widgets/text_counter.dart';
import 'package:postit/ui/widgets/violation_list.dart';
import 'package:postit/ui/screens/publish_sheet.dart';
import 'package:postit/ui/widgets/unsaved_conflict_card.dart';

List<({int count, int max})> _countersFor(
  ComposerState state,
  List<AccountDto> accounts,
  List<AgentDescriptor> platforms,
  List<MediaKind> mediaKinds,
) {
  final seen = <String>{};
  final counters = <({int count, int max})>[];
  for (final targetId in state.targets) {
    AccountDto? account;
    for (final candidate in accounts) {
      if (candidate.id == targetId) {
        account = candidate;
        break;
      }
    }
    if (account == null) continue;
    AgentDescriptor? platform;
    for (final candidate in platforms) {
      if (candidate.platform.toJson() == account.platform) {
        platform = candidate;
        break;
      }
    }
    if (platform == null) continue;
    final options = state.overrides[targetId]?.options ?? const <String, Object?>{};
    final format = selectedFormat(effectiveFormats(account, platform), options, mediaKinds);
    if (format == null) continue;
    final rules = format.text;
    final counted = countedText(
      text: state.base.text,
      link: state.base.link,
      tags: state.base.tags,
      includesLinkAndTags: rules.includesLinkAndTags ?? false,
    );
    final count = measureText(counted, rules.measure);
    final key = '${rules.max}-${rules.measure.toJson()}-${rules.includesLinkAndTags ?? false}';
    if (seen.add(key)) counters.add((count: count, max: rules.max));
  }
  counters.sort((a, b) => (a.max - a.count).compareTo(b.max - b.count));
  return counters;
}

/// The post editor: the shared post on the left of the screen's column, save steps, conflict
/// recovery, and the leave guard.
class ComposerScreen extends ConsumerStatefulWidget {
  const ComposerScreen({super.key, this.postId, this.initialMode, this.initialSchedule});

  /// The post being edited; null for a post not saved yet.
  final String? postId;

  /// The session's mode from the route (`?mode=ai`), until the user picks one.
  final String? initialMode;

  /// The local slot time from the route (`?at=YYYY-MM-DDTHH:MM`) for the publish sheet.
  final String? initialSchedule;

  @override
  ConsumerState<ComposerScreen> createState() => _ComposerScreenState();
}

class _ComposerScreenState extends ConsumerState<ComposerScreen> {
  late Object _token;
  bool _openingPublish = false;
  bool? _randomChoice;
  late AiDraftChoices _aiChoices;
  bool _aiSheetOpen = false;
  GenerationDto? _aiResult;
  bool _hideAiViolations = false;
  int _aiResultLoads = 0;
  String? _initialSchedule;

  /// Unknown targets the accounts were already loaded again for, in this session.
  final _checkedTargets = <String>{};

  @override
  void initState() {
    super.initState();
    _token = Object();
    _aiChoices = _newAiChoices();
    _initialSchedule = widget.initialSchedule;
    refreshAiProvidersOnOpen(ref);
    _start();
  }

  @override
  void dispose() {
    _aiChoices.run.removeListener(_onAiRun);
    super.dispose();
  }

  AiDraftChoices _newAiChoices() => AiDraftChoices()..run.addListener(_onAiRun);

  void _onAiRun() {
    if (mounted) setState(() {});
  }

  void _start() {
    final token = _token;
    final postId = widget.postId ?? 'new';
    Future.microtask(() {
      if (!mounted || !identical(token, _token)) return;
      final controller = ref.read(composerSessionProvider(token).notifier);
      controller.onCreated = (id) {
        if (!mounted) return;
        final router = GoRouter.of(context);
        final random = _randomActive();
        final target = Uri(path: '/compose/$id', queryParameters: random ? {'mode': 'ai'} : null).toString();
        if (router.state.uri.toString() != target) router.go(target);
      };
      controller.load(postId);
    });
  }

  @override
  void didUpdateWidget(covariant ComposerScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    var firstSaveMove = false;
    var tokenChanged = false;
    if (widget.postId != oldWidget.postId) {
      final sessionPostId = ref.read(composerSessionProvider(_token)).state.postId;
      // The first save moving /compose/new to /compose/<id> is the same session.
      firstSaveMove = oldWidget.postId == null && widget.postId == sessionPostId;
      if (widget.postId != sessionPostId) {
        _token = Object();
        _checkedTargets.clear();
        _start();
        tokenChanged = true;
      }
    }
    if (widget.initialMode != oldWidget.initialMode || (widget.postId != oldWidget.postId && !firstSaveMove)) {
      _randomChoice = null;
    }
    if (tokenChanged || (widget.postId != oldWidget.postId && !firstSaveMove)) {
      final old = _aiChoices.run..removeListener(_onAiRun);
      // A sheet still open on the old post closes, after this frame's build.
      WidgetsBinding.instance.addPostFrameCallback((_) => old.value = const AiDraftRun(retired: true));
      _aiChoices = _newAiChoices();
      _aiResult = null;
      _hideAiViolations = false;
    }
    if (tokenChanged) _initialSchedule = null;
    if (widget.initialSchedule != null && widget.initialSchedule != oldWidget.initialSchedule) {
      _initialSchedule = widget.initialSchedule;
    }
  }

  /// Loads the accounts once more for targets they lack: an account connected elsewhere, such as on
  /// the web, is newer than the accounts loaded here, and without it the target has no editor.
  void _checkTargets(Set<String> unknown) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _checkedTargets.containsAll(unknown)) return;
      _checkedTargets.addAll(unknown);
      ref.invalidate(accountsProvider);
    });
  }

  bool _randomActive() {
    final aiAvailable = ref.read(aiAvailableProvider) == true;
    final canEdit = ref.read(workspaceAccessProvider).atLeast(DelegatedLevel.edit);
    return aiAvailable && canEdit && (_randomChoice ?? widget.initialMode == 'ai');
  }

  Future<void> _toggleRandom(bool on) async {
    if (!on) {
      setState(() => _randomChoice = false);
      return;
    }
    final state = ref.read(composerSessionProvider(_token)).state;
    final hasText = state.base.text.trim().isNotEmpty || wouldReplaceDraft(state, state.targets);
    // The fields leave the screen in random mode, and their text would go with them.
    ref.read(composerSessionProvider(_token).notifier).commitPendingInputs();
    if (hasText) {
      final l = AppLocalizations.of(context);
      final ok = await confirmAction(
        context,
        title: l.composer_mode_switch_title,
        body: l.composer_mode_switch_body,
        confirmText: l.composer_mode_switch_confirm,
        destructive: false,
      );
      if (!ok || !mounted) return;
    }
    setState(() {
      _randomChoice = true;
      _aiResult = null;
      _hideAiViolations = false;
    });
  }

  Future<void> _openAiSheet() async {
    _aiSheetOpen = true;
    await showAiDraftSheet(
      context,
      composerToken: _token,
      choices: _aiChoices,
      onGenerateStart: () {
        if (!mounted) return;
        setState(() {
          _aiResult = null;
          _hideAiViolations = false;
        });
      },
      onApplied: (result) {
        if (!mounted) return;
        final loads = ref.read(composerSessionProvider(_token)).loadCount;
        setState(() {
          _aiResult = result;
          _hideAiViolations = false;
          _aiResultLoads = loads;
        });
      },
    );
    if (mounted) setState(() => _aiSheetOpen = false);
  }

  void _onRandomGenerated(GenerationDto result) {
    if (!mounted) return;
    final loads = ref.read(composerSessionProvider(_token)).loadCount;
    setState(() {
      _randomChoice = false;
      _aiResult = result;
      _hideAiViolations = false;
      _aiResultLoads = loads;
    });
  }

  void _undoAiDraft(ComposerSessionController controller) {
    controller.dispatch(const UndoDraft());
    setState(() {
      _aiResult = null;
      _hideAiViolations = false;
    });
  }

  Widget _modeSwitch(AppLocalizations l, bool randomActive) => Padding(
    padding: const EdgeInsets.only(bottom: 12),
    child: Align(
      alignment: AlignmentDirectional.centerStart,
      child: SegmentedButton<bool>(
        showSelectedIcon: false,
        segments: [
          ButtonSegment(value: false, label: Text(l.composer_mode_manual)),
          ButtonSegment(value: true, label: Text(l.composer_mode_ai)),
        ],
        selected: {randomActive},
        onSelectionChanged: _aiChoices.run.value.pending ? null : (selection) => _toggleRandom(selection.first),
      ),
    ),
  );

  Widget _aiResultCard(
    BuildContext context,
    AppLocalizations l,
    ComposerSession session,
    ComposerSessionController controller,
    List<AccountDto> accounts,
    List<AgentDescriptor> platforms,
    GenerationDto? result,
  ) {
    final text = Theme.of(context).textTheme;
    final reports = <TargetReportDto>[];
    if (result != null) {
      for (final entry in result.violations.entries) {
        if (entry.value.isNotEmpty) {
          reports.add(TargetReportDto(accountId: entry.key, violations: entry.value));
        }
      }
    }
    final usage = result?.usage;
    return Card(
      key: const ValueKey('composer-ai-result'),
      margin: EdgeInsets.zero,
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (result != null) Text(l.ai_panel_done, style: text.bodyMedium),
            if (result != null && reports.isNotEmpty && !_hideAiViolations) ...[
              const SizedBox(height: 8),
              Text(l.ai_panel_problems, style: text.titleSmall),
              const SizedBox(height: 4),
              ViolationList(
                violations: const [],
                targets: reports,
                accounts: accounts,
                platforms: platforms,
                onFix: (accountId, violation) {
                  final outcome = applyViolationFix(session.state, accountId, violation);
                  final action = outcome.action;
                  if (action != null) controller.dispatch(action);
                },
              ),
              Align(
                alignment: AlignmentDirectional.centerStart,
                child: TextButton(
                  key: const ValueKey('composer-ai-hide-violations'),
                  onPressed: () => setState(() => _hideAiViolations = true),
                  child: Text(l.ai_panel_hide_problems),
                ),
              ),
            ],
            if (result != null && result.notes.isNotEmpty) ...[
              const SizedBox(height: 8),
              Text(l.ai_panel_notes, style: text.titleSmall),
              for (final note in result.notes)
                Padding(
                  padding: const EdgeInsets.only(top: 2),
                  child: Text(agentText(note), style: text.bodySmall),
                ),
            ],
            if (usage != null)
              Padding(
                padding: const EdgeInsets.only(top: 6),
                child: Text(
                  l.ai_panel_usage(formatNumber(context, usage.inputTokens), formatNumber(context, usage.outputTokens)),
                  style: text.bodySmall,
                ),
              ),
            if (session.state.beforeDraft != null)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Align(
                  alignment: AlignmentDirectional.centerStart,
                  child: OutlinedButton(
                    key: const ValueKey('composer-ai-undo'),
                    onPressed: () => _undoAiDraft(controller),
                    child: Text(l.ai_panel_undo),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }

  Future<void> _delete(ComposerSessionController controller, String postId) async {
    final l = AppLocalizations.of(context);
    final ok = await confirmAction(
      context,
      title: l.composer_delete_title,
      body: l.composer_delete_body,
      confirmText: l.action_delete,
    );
    if (!ok || !mounted) return;
    final deleted = await controller.deletePost();
    if (deleted && mounted) {
      ref.read(openComposerProvider).forget();
      GoRouter.of(context).go('/compose');
    }
  }

  Future<void> _chooseTargets(ComposerSession session, ComposerSessionController controller) async {
    final picked = await showTargetPickerSheet(context, selected: session.state.targets);
    if (picked == null || !mounted) return;
    controller.dispatch(SetTargets(picked));
  }

  Future<void> _publish(ComposerSessionController controller) async {
    if (_openingPublish) return;
    _openingPublish = true;
    try {
      controller.commitPendingInputs();
      final current = ref.read(composerSessionProvider(_token)).state;
      if (current.postId == null || isComposerDirty(current)) {
        final saved = await controller.save();
        if (!saved || isComposerDirty(ref.read(composerSessionProvider(_token)).state)) return;
      }
      // The user can start an AI draft while the save runs, and it would land under the open sheet.
      if (!mounted || _aiSheetOpen || _aiChoices.run.value.pending) return;
      final slot = _initialSchedule;
      final zone = ref.read(zoneProvider);
      await showPublishSheet(
        context,
        controller: controller,
        initialAt: slot == null ? null : ScheduleLocal(local: slot, zone: zone),
        onPublished: (job) {
          _initialSchedule = null;
          if (!mounted) return;
          final l = AppLocalizations.of(context);
          final zone = ref.read(zoneProvider);
          final String notice;
          if (job.dryRun) {
            notice = l.publish_outcome_dry;
          } else if (job.status == JobStatus.scheduled ||
              job.scheduledAt.difference(job.createdAt) > const Duration(minutes: 1)) {
            notice = l.publish_outcome_scheduled(
              formatDate(context, job.scheduledAt, pattern: 'MMM d, y HH:mm', zone: zone),
            );
          } else {
            notice = l.publish_outcome_now;
          }
          controller.setStatusNotice((text: notice, jobId: job.id));
          unawaited(controller.reload());
        },
      );
    } finally {
      _openingPublish = false;
    }
  }

  Future<void> _openLockedQueue(String postId) async {
    if (!await confirmLeaveComposer(context, ref) || !mounted) return;
    ref.read(openComposerProvider).forget();
    if (!mounted) return;
    GoRouter.of(context).go('/home/queue?post=$postId');
  }

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final text = Theme.of(context).textTheme;
    final tokens = context.tokens;
    final session = ref.watch(composerSessionProvider(_token));
    final controller = ref.read(composerSessionProvider(_token).notifier);
    final validation = ref.watch(validationProvider(_token));
    final validationController = ref.read(validationProvider(_token).notifier);
    final access = ref.watch(workspaceAccessProvider);
    final canEdit = access.atLeast(DelegatedLevel.edit);
    final accountsState = ref.watch(accountsProvider);
    final accounts = accountsState.value?.items ?? const <AccountDto>[];
    final unknownTargets = session.state.targets.toSet().difference({for (final account in accounts) account.id});
    if (!accountsState.isLoading && !accountsState.hasError && !_checkedTargets.containsAll(unknownTargets)) {
      _checkTargets(unknownTargets);
    }
    final platforms = ref.watch(platformsProvider).value ?? const <AgentDescriptor>[];
    final mediaKinds = <MediaKind>[];
    for (final media in session.state.base.media) {
      final item = ref.watch(mediaItemProvider(media.mediaId)).value;
      if (item?.kind == MediaKindDto.image) mediaKinds.add(MediaKind.image);
      if (item?.kind == MediaKindDto.video) mediaKinds.add(MediaKind.video);
    }
    final counters = _countersFor(session.state, accounts, platforms, mediaKinds);
    final dirty = isComposerDirty(session.state) || session.pendingInput;
    final postId = session.state.postId;
    final aiAvailable = ref.watch(aiAvailableProvider) == true;
    final canUseAi = aiAvailable && canEdit;
    final providers = canUseAi ? ref.watch(aiProvidersProvider) : null;
    final providerList = providers?.value ?? const <AiProviderDto>[];
    final randomActive = canUseAi && (_randomChoice ?? widget.initialMode == 'ai');
    final showModeSwitch = canUseAi && (providerList.isNotEmpty || (randomActive && providers?.hasError == true));
    final GenerationDto? aiResult = (_aiResult != null && _aiResultLoads == session.loadCount) ? _aiResult : null;
    final aiRun = _aiChoices.run.value;
    final canDelete =
        postId != null &&
        (session.state.hasLiveHistory ? access.atLeast(DelegatedLevel.publish) : access.atLeast(DelegatedLevel.edit));
    return PopScope(
      canPop: !dirty,
      onPopInvokedWithResult: (didPop, _) async {
        if (didPop) return;
        if (!await confirmLeaveComposer(context, ref)) return;
        if (!context.mounted) return;
        ref.read(openComposerProvider).forget();
        GoRouter.of(context).go('/compose');
      },
      child: Scaffold(
        appBar: AppBar(title: Text(postId == null ? l.composer_title_new : l.composer_title_edit)),
        body: switch ((session.loading, session.loadError)) {
          (true, _) => const Center(child: CircularProgressIndicator()),
          (_, final error?) => LoadError(
            state: AsyncError<Object?>(error, StackTrace.empty),
            onRetry: () => controller.load(widget.postId ?? 'new'),
          ),
          _ => SingleChildScrollView(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (session.lockedPostId case final locked?)
                  Card(
                    key: const ValueKey('composer-locked-banner'),
                    margin: const EdgeInsets.only(bottom: 12),
                    child: Padding(
                      padding: const EdgeInsets.fromLTRB(12, 10, 12, 4),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(l.composer_locked, style: text.bodyMedium),
                          Align(
                            alignment: AlignmentDirectional.centerStart,
                            child: TextButton(
                              key: const ValueKey('composer-locked-link'),
                              onPressed: () => _openLockedQueue(locked),
                              child: Text(l.composer_locked_link),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                if (session.conflict case final conflict?)
                  UnsavedConflictCard(
                    snapshot: conflict,
                    accounts: accounts,
                    onReapply: controller.reapplyConflict,
                    onDismiss: controller.clearConflict,
                  ),
                if (session.statusNotice case final notice?)
                  Card(
                    key: const ValueKey('composer-status-notice'),
                    margin: const EdgeInsets.only(bottom: 12),
                    child: Padding(
                      padding: const EdgeInsets.fromLTRB(12, 10, 12, 4),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(notice.text, style: text.bodyMedium),
                          if (notice.jobId case final jobId?)
                            Align(
                              alignment: AlignmentDirectional.centerStart,
                              child: TextButton(
                                key: const ValueKey('composer-status-job-link'),
                                onPressed: () => GoRouter.of(context).go('/home/publish-jobs/$jobId'),
                                child: Text(l.publish_outcome_view),
                              ),
                            ),
                        ],
                      ),
                    ),
                  ),
                if (showModeSwitch) _modeSwitch(l, randomActive),
                if (randomActive)
                  AiRandomModeView(
                    // Another post starts afresh: its prompt, error, and running draft are its own.
                    key: ObjectKey(_aiChoices),
                    composerToken: _token,
                    choices: _aiChoices,
                    onGenerated: _onRandomGenerated,
                    onBack: () => setState(() => _randomChoice = false),
                  )
                else ...[
                  if (aiAvailable && canEdit) ...[
                    Align(
                      alignment: AlignmentDirectional.centerStart,
                      child: OutlinedButton.icon(
                        key: const ValueKey('composer-ai-draft'),
                        onPressed: _openAiSheet,
                        icon: const Icon(LucideIcons.sparkles, size: 20),
                        label: Text(aiRun.pending ? l.ai_panel_generating : l.ai_panel_open),
                      ),
                    ),
                    // A generation that failed after its sheet was closed.
                    if (aiRun.error != null && !_aiSheetOpen) ...[
                      const SizedBox(height: 8),
                      AiErrorBanner(error: aiRun.error),
                    ],
                    if (aiResult != null || session.state.beforeDraft != null) ...[
                      const SizedBox(height: 8),
                      _aiResultCard(context, l, session, controller, accounts, platforms, aiResult),
                    ],
                    const SizedBox(height: 12),
                  ],
                  _SharedPostEditor(state: session.state, canEdit: canEdit, counters: counters, controller: controller),
                  const SizedBox(height: 16),
                  Row(
                    children: [
                      Expanded(child: Text(l.composer_targets_label, style: text.titleMedium)),
                      if (canEdit)
                        TextButton(
                          key: const ValueKey('composer-choose-targets'),
                          onPressed: () => _chooseTargets(session, controller),
                          child: Text(l.composer_choose_targets),
                        ),
                    ],
                  ),
                  if (session.state.targets.isEmpty)
                    Text(l.composer_no_targets, style: text.bodySmall)
                  else
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: [
                        for (final targetId in session.state.targets)
                          InputChip(
                            key: ValueKey('composer-target-$targetId'),
                            label: AutoDirectionText(
                              accounts.where((account) => account.id == targetId).firstOrNull?.displayName ?? targetId,
                            ),
                            deleteIcon: canEdit ? const Icon(LucideIcons.x, size: 16) : null,
                            onDeleted: canEdit
                                ? () => controller.dispatch(
                                    SetTargets([
                                      for (final id in session.state.targets)
                                        if (id != targetId) id,
                                    ]),
                                  )
                                : null,
                          ),
                      ],
                    ),
                  if (accountsState.hasError && unknownTargets.isNotEmpty)
                    LoadError(state: accountsState, onRetry: () => ref.invalidate(accountsProvider)),
                  for (final targetId in session.state.targets)
                    if (accounts.where((account) => account.id == targetId).firstOrNull case final account?)
                      if (platforms.where((platform) => platform.platform.toJson() == account.platform).firstOrNull
                          case final platform?)
                        Padding(
                          padding: const EdgeInsets.only(top: 8),
                          child: TargetOverrideSection(
                            key: ValueKey('target-override-$targetId'),
                            account: account,
                            platform: platform,
                            state: session.state,
                            directContentBuilder: platform.kind == AgentKind.direct
                                ? (targetAccount) => EmailTargetSection(
                                    composerToken: _token,
                                    account: targetAccount,
                                    platform: platform,
                                    state: session.state,
                                    violations: [
                                      for (final report in validation.result?.targets ?? const <TargetReportDto>[])
                                        if (report.accountId == targetId) ...report.violations,
                                    ],
                                    onChanged: (override) => controller.dispatch(SetOverride(targetId, override)),
                                  )
                                : null,
                            onChanged: (override) => controller.dispatch(SetOverride(targetId, override)),
                          ),
                        ),
                  const SizedBox(height: 8),
                  Row(
                    children: [
                      OutlinedButton.icon(
                        key: const ValueKey('composer-check'),
                        onPressed: validation.checking
                            ? null
                            : () async {
                                await validationController.check();
                              },
                        icon: const Icon(LucideIcons.shieldCheck, size: 20),
                        label: Text(l.composer_check),
                      ),
                      if (validation.pausedSeconds > 0) ...[
                        const SizedBox(width: 8),
                        Flexible(
                          child: Text(
                            l.composer_paused(validation.pausedSeconds),
                            key: const ValueKey('composer-validation-paused'),
                            style: text.bodySmall?.copyWith(color: tokens.warning),
                          ),
                        ),
                      ],
                    ],
                  ),
                  if (validation.error case final error?)
                    Padding(
                      padding: const EdgeInsets.only(top: 8),
                      child: Text(messageFor(context, error), style: text.bodySmall?.copyWith(color: tokens.danger)),
                    ),
                  if (validation.result case final result?) ...[
                    const SizedBox(height: 8),
                    if (result.valid &&
                        result.violations.isEmpty &&
                        result.targets.every((target) => target.violations.isEmpty))
                      Text(l.composer_valid, key: const ValueKey('composer-valid'), style: text.bodySmall),
                    ViolationList(
                      violations: result.violations,
                      targets: result.targets,
                      accounts: accounts,
                      platforms: platforms,
                      onFix: canEdit
                          ? (accountId, violation) {
                              final outcome = applyViolationFix(session.state, accountId, violation);
                              final action = outcome.action;
                              if (action != null) controller.dispatch(action);
                            }
                          : null,
                    ),
                    NoticeList(targets: result.targets, accounts: accounts, platforms: platforms),
                  ],
                ],
                if (session.saveError case final error?)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 8),
                    child: Text(
                      messageFor(context, error),
                      key: const ValueKey('composer-save-error'),
                      style: text.bodySmall?.copyWith(color: tokens.danger),
                    ),
                  ),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    if (canEdit)
                      FilledButton(
                        key: const ValueKey('composer-save'),
                        onPressed: (!dirty || session.saving || session.loading) ? null : controller.save,
                        child: Text(l.composer_save_draft),
                      ),
                    if (canEdit && session.state.targets.isNotEmpty)
                      OutlinedButton(
                        key: const ValueKey('composer-publish'),
                        // A draft still being written would land under the open publish sheet.
                        onPressed: session.saving || session.loading || aiRun.pending
                            ? null
                            : () => _publish(controller),
                        child: Text(
                          session.state.postId == null || dirty ? l.publish_save_and_publish : l.publish_button,
                        ),
                      ),
                    if (canDelete)
                      TextButton(
                        key: const ValueKey('composer-delete'),
                        style: TextButton.styleFrom(foregroundColor: tokens.danger),
                        onPressed: () => _delete(controller, postId),
                        child: Text(l.action_delete),
                      ),
                  ],
                ),
              ],
            ),
          ),
        },
      ),
    );
  }
}

class _SharedPostEditor extends StatefulWidget {
  const _SharedPostEditor({
    required this.state,
    required this.canEdit,
    required this.counters,
    required this.controller,
  });

  final ComposerState state;
  final bool canEdit;
  final List<({int count, int max})> counters;
  final ComposerSessionController controller;

  @override
  State<_SharedPostEditor> createState() => _SharedPostEditorState();
}

class _SharedPostEditorState extends State<_SharedPostEditor> {
  late final TextEditingController _text;
  late final TextEditingController _link;
  final _tagInput = TextEditingController();
  late void Function() _untrackTags;

  void _trackTags() => _untrackTags = widget.controller.trackPendingInput(
    hasText: () => _tagInput.text.trim().isNotEmpty,
    commit: _addTags,
  );

  @override
  void initState() {
    super.initState();
    _trackTags();
    _text = TextEditingController(text: widget.state.base.text);
    _link = TextEditingController(text: widget.state.base.link ?? '');
  }

  @override
  void didUpdateWidget(covariant _SharedPostEditor oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.controller != oldWidget.controller) {
      _untrackTags();
      _trackTags();
    }
    if (widget.state.base.text != _text.text) _text.text = widget.state.base.text;
    final link = widget.state.base.link ?? '';
    if (link != _link.text) _link.text = link;
  }

  @override
  void dispose() {
    _untrackTags();
    _text.dispose();
    _link.dispose();
    _tagInput.dispose();
    super.dispose();
  }

  void _addTags() {
    final current = [...widget.state.base.tags];
    final lowered = current.map((tag) => tag.toLowerCase()).toSet();
    for (final part in _tagInput.text.split(RegExp(r'[,\s]+'))) {
      final tag = part.replaceFirst(RegExp(r'^#+'), '').trim();
      if (tag.isEmpty) continue;
      if (lowered.add(tag.toLowerCase())) current.add(tag);
    }
    _tagInput.clear();
    widget.controller.dispatch(SetBase({'tags': current}));
    widget.controller.pendingInputChanged();
  }

  void _removeTag(int index) {
    final tags = [...widget.state.base.tags]..removeAt(index);
    widget.controller.dispatch(SetBase({'tags': tags}));
  }

  void _moveMedia(int from, int to) {
    final media = [...widget.state.base.media];
    final item = media.removeAt(from);
    media.insert(to, item);
    widget.controller.dispatch(SetBase({'media': media}));
  }

  void _removeMedia(int index) {
    final media = [...widget.state.base.media]..removeAt(index);
    widget.controller.dispatch(SetBase({'media': media}));
  }

  void _changeAlt(int index, String? altText) {
    final media = [...widget.state.base.media];
    media[index] = (mediaId: media[index].mediaId, altText: altText);
    widget.controller.dispatch(SetBase({'media': media}));
  }

  Future<void> _addMedia() async {
    final selected = await showMediaPickerSheet(
      context,
      selected: [for (final media in widget.state.base.media) media.mediaId],
    );
    if (selected == null || !mounted) return;
    final existing = {for (final media in widget.state.base.media) media.mediaId: media.altText};
    widget.controller.dispatch(
      SetBase({
        'media': [for (final id in selected) (mediaId: id, altText: existing[id])],
      }),
    );
  }

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final text = Theme.of(context).textTheme;
    final state = widget.state;
    final canEdit = widget.canEdit;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        TextField(
          key: const ValueKey('composer-text'),
          controller: _text,
          enabled: canEdit,
          minLines: 4,
          maxLines: 10,
          textDirection: contentDirection(_text.text),
          decoration: InputDecoration(labelText: l.composer_text_label),
          onChanged: canEdit ? (value) => widget.controller.dispatch(SetBase({'text': value})) : null,
        ),
        if (widget.counters.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(top: 6),
            child: Wrap(
              alignment: WrapAlignment.end,
              spacing: 12,
              runSpacing: 4,
              children: [
                for (final counter in widget.counters)
                  TextCounter(count: counter.count, max: counter.max, label: l.composer_counter_label),
              ],
            ),
          ),
        const SizedBox(height: 12),
        TextField(
          key: const ValueKey('composer-link'),
          controller: _link,
          enabled: canEdit,
          textDirection: TextDirection.ltr,
          decoration: InputDecoration(labelText: l.composer_link_label),
          onChanged: canEdit
              ? (value) => widget.controller.dispatch(SetBase({'link': value.trim().isEmpty ? null : value.trim()}))
              : null,
        ),
        const SizedBox(height: 12),
        Text(l.composer_tags_label, style: text.labelMedium),
        const SizedBox(height: 4),
        if (state.base.tags.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (var i = 0; i < state.base.tags.length; i++)
                  InputChip(
                    key: ValueKey('composer-tag-${state.base.tags[i]}'),
                    label: AutoDirectionText('#${state.base.tags[i]}'),
                    deleteIcon: canEdit ? const Icon(LucideIcons.x, size: 16) : null,
                    onDeleted: canEdit ? () => _removeTag(i) : null,
                  ),
              ],
            ),
          ),
        Row(
          children: [
            Expanded(
              child: TextField(
                key: const ValueKey('composer-tag-input'),
                controller: _tagInput,
                enabled: canEdit,
                textDirection: contentDirection(_tagInput.text),
                decoration: InputDecoration(labelText: l.composer_tags_label),
                onChanged: (_) {
                  widget.controller.pendingInputChanged();
                  setState(() {});
                },
                onSubmitted: canEdit ? (_) => _addTags() : null,
              ),
            ),
            if (canEdit)
              IconButton(
                key: const ValueKey('composer-add-tag'),
                tooltip: l.composer_add_tag,
                icon: const Icon(LucideIcons.plus, size: 20),
                onPressed: _addTags,
              ),
          ],
        ),
        const SizedBox(height: 16),
        Text(l.composer_media_label, style: text.labelMedium),
        const SizedBox(height: 4),
        for (var i = 0; i < state.base.media.length; i++)
          _MediaAttachmentRow(
            key: ValueKey('composer-media-row-${state.base.media[i].mediaId}'),
            mediaId: state.base.media[i].mediaId,
            altText: state.base.media[i].altText,
            canEdit: canEdit,
            onAltChanged: (value) => _changeAlt(i, value),
            onUp: canEdit && i > 0 ? () => _moveMedia(i, i - 1) : null,
            onDown: canEdit && i < state.base.media.length - 1 ? () => _moveMedia(i, i + 1) : null,
            onRemove: canEdit ? () => _removeMedia(i) : null,
          ),
        if (canEdit) ...[
          const SizedBox(height: 4),
          Align(
            alignment: AlignmentDirectional.centerStart,
            child: OutlinedButton.icon(
              key: const ValueKey('composer-add-media'),
              onPressed: _addMedia,
              icon: const Icon(LucideIcons.imagePlus, size: 20),
              label: Text(l.composer_add_media),
            ),
          ),
        ],
        const SizedBox(height: 8),
        SwitchListTile(
          key: const ValueKey('composer-disclose-ai'),
          contentPadding: EdgeInsets.zero,
          title: Text(l.composer_disclose_ai),
          value: state.base.discloseAiGenerated,
          onChanged: canEdit ? (value) => widget.controller.dispatch(SetBase({'disclose_ai_generated': value})) : null,
        ),
        const SizedBox(height: 8),
        CampaignSelector(
          value: state.base.campaignId,
          enabled: canEdit,
          onChanged: (value) => widget.controller.dispatch(SetBase({'campaign_id': value})),
        ),
      ],
    );
  }
}

class _MediaAttachmentRow extends ConsumerStatefulWidget {
  const _MediaAttachmentRow({
    super.key,
    required this.mediaId,
    required this.altText,
    required this.canEdit,
    required this.onAltChanged,
    required this.onUp,
    required this.onDown,
    required this.onRemove,
  });

  final String mediaId;
  final String? altText;
  final bool canEdit;
  final ValueChanged<String?> onAltChanged;
  final VoidCallback? onUp;
  final VoidCallback? onDown;
  final VoidCallback? onRemove;

  @override
  ConsumerState<_MediaAttachmentRow> createState() => _MediaAttachmentRowState();
}

class _MediaAttachmentRowState extends ConsumerState<_MediaAttachmentRow> {
  late final TextEditingController _alt;

  @override
  void initState() {
    super.initState();
    _alt = TextEditingController(text: widget.altText ?? '');
  }

  @override
  void didUpdateWidget(covariant _MediaAttachmentRow oldWidget) {
    super.didUpdateWidget(oldWidget);
    final alt = widget.altText ?? '';
    if (alt != _alt.text) _alt.text = alt;
  }

  @override
  void dispose() {
    _alt.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final tokens = context.tokens;
    final media = ref.watch(mediaItemProvider(widget.mediaId)).value;
    return Padding(
      key: ValueKey('composer-media-item-${widget.mediaId}'),
      padding: const EdgeInsets.only(bottom: 8),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (media != null)
            MediaThumb(media: media, size: 72)
          else
            SizedBox(
              width: 72,
              height: 72,
              child: ColoredBox(
                color: tokens.raised,
                child: Icon(LucideIcons.image, size: 24, color: tokens.inkMuted),
              ),
            ),
          const SizedBox(width: 12),
          Expanded(
            child: TextField(
              key: ValueKey('composer-media-alt-${widget.mediaId}'),
              controller: _alt,
              enabled: widget.canEdit,
              textDirection: contentDirection(_alt.text),
              decoration: InputDecoration(labelText: l.composer_media_alt),
              onChanged: widget.canEdit ? (value) => widget.onAltChanged(value.isEmpty ? null : value) : null,
            ),
          ),
          if (widget.canEdit)
            Column(
              children: [
                IconButton(
                  key: ValueKey('composer-media-up-${widget.mediaId}'),
                  tooltip: l.composer_media_up,
                  icon: const Icon(LucideIcons.arrowUp, size: 20),
                  onPressed: widget.onUp,
                ),
                IconButton(
                  key: ValueKey('composer-media-remove-${widget.mediaId}'),
                  tooltip: l.composer_media_remove,
                  icon: const Icon(LucideIcons.trash2, size: 20),
                  onPressed: widget.onRemove,
                ),
              ],
            ),
          if (widget.canEdit)
            IconButton(
              key: ValueKey('composer-media-down-${widget.mediaId}'),
              tooltip: l.composer_media_down,
              icon: const Icon(LucideIcons.arrowDown, size: 20),
              onPressed: widget.onDown,
            ),
        ],
      ),
    );
  }
}
