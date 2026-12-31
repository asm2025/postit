import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:postit/api/exports.dart';
import 'package:postit/data/http/api_error.dart';
import 'package:postit/data/repositories/ai_repository.dart';
import 'package:postit/l10n/gen/app_localizations.dart';
import 'package:postit/state/accounts.dart';
import 'package:postit/state/ai.dart';
import 'package:postit/state/composer.dart';
import 'package:postit/state/composer_state.dart';
import 'package:postit/state/media.dart';
import 'package:postit/state/workspace.dart';
import 'package:postit/ui/ai/ai_failures.dart';
import 'package:postit/ui/ai/ai_generate_helpers.dart';
import 'package:postit/ui/compose/fixes.dart';
import 'package:postit/ui/compose/text_measure.dart';
import 'package:postit/ui/format.dart';
import 'package:postit/ui/theme/tokens.dart';
import 'package:postit/ui/widgets/ai_draft_sheet.dart';
import 'package:postit/ui/widgets/auto_text.dart';
import 'package:postit/ui/widgets/load_error.dart';
import 'package:postit/ui/widgets/media_picker_sheet.dart';
import 'package:postit/ui/widgets/target_picker_sheet.dart';
import 'package:postit/ui/widgets/violation_list.dart';

/// Random mode: describe the post, choose the accounts and files, and let AI write everything.
/// It edits the same draft as the editor and never asks before replacing (the switch here asked).
class AiRandomModeView extends ConsumerStatefulWidget {
  const AiRandomModeView({
    super.key,
    required this.composerToken,
    required this.choices,
    required this.onGenerated,
    required this.onBack,
  });

  final Object composerToken;
  final AiDraftChoices choices;
  final void Function(GenerationDto) onGenerated;
  final VoidCallback onBack;

  @override
  ConsumerState<AiRandomModeView> createState() => _AiRandomModeViewState();
}

class _AiRandomModeViewState extends ConsumerState<AiRandomModeView> {
  late final TextEditingController _prompt;
  Object? _error;

  /// Kept on the shared run, so the composer holds Publish and the mode switch meanwhile.
  bool get _pending => widget.choices.run.value.pending;

  @override
  void initState() {
    super.initState();
    _prompt = TextEditingController(text: widget.choices.prompt);
  }

  @override
  void dispose() {
    _prompt.dispose();
    super.dispose();
  }

  Future<void> _chooseTargets(ComposerSessionController controller, List<String> current) async {
    final picked = await showTargetPickerSheet(context, selected: current);
    if (picked == null || !mounted) return;
    for (final id in picked) {
      widget.choices.setTargetSelected(id, true);
    }
    controller.dispatch(SetTargets(picked));
  }

  Future<void> _addMedia(ComposerSessionController controller) async {
    final current = ref.read(composerSessionProvider(widget.composerToken)).state.base.media;
    final picked = await showMediaPickerSheet(context, selected: [for (final media in current) media.mediaId]);
    if (picked == null || !mounted) return;
    final existing = {for (final media in current) media.mediaId: media.altText};
    for (final id in picked) {
      widget.choices.setMediaSelected(id, true);
    }
    controller.dispatch(
      SetBase({
        'media': [for (final id in picked) (mediaId: id, altText: existing[id])],
      }),
    );
  }

  Future<void> _generate({
    required AiProviderDto provider,
    required List<String> sent,
    required List<String> mediaIds,
  }) async {
    if (_pending) return;
    final sessionBefore = ref.read(composerSessionProvider(widget.composerToken));
    final model = provider.defaultModel ?? '';
    final problem = checkGenerateRequest(
      prompt: widget.choices.prompt,
      targets: sent,
      mediaIds: mediaIds,
      link: sessionBefore.state.base.link,
      providerId: provider.id,
      model: model,
    );
    if (problem != null) return;
    final startLoads = sessionBefore.loadCount;
    final container = ProviderScope.containerOf(context, listen: false);
    final request = buildGenerateRequest(
      prompt: widget.choices.prompt,
      targets: sent,
      language: null,
      mediaIds: mediaIds,
      link: sessionBefore.state.base.link,
      providerId: provider.id,
      model: model,
    );
    final run = widget.choices.run;
    run.value = AiDraftRun(pending: true, applied: run.value.applied);
    setState(() => _error = null);
    GenerationDto? result;
    try {
      result = await ref.read(aiRepositoryProvider).generate(request);
    } on Object catch (e) {
      // The provider was deleted elsewhere: show the ones there are now.
      if (isProviderRequired(e)) container.invalidate(aiProvidersProvider);
      if (mounted) setState(() => _error = e);
    } finally {
      container.invalidate(aiGenerationsProvider);
      // Released even when this view is gone, or Publish would stay off.
      if (!run.value.retired) run.value = AiDraftRun(applied: run.value.applied);
    }
    if (!mounted) return;
    setState(() {});
    if (result == null) return;
    final now = ref.read(composerSessionProvider(widget.composerToken));
    if (now.loadCount != startLoads) return;
    final still = [
      for (final id in sent)
        if (now.state.targets.contains(id)) id,
    ];
    ref
        .read(composerSessionProvider(widget.composerToken).notifier)
        .dispatch(ApplyDraft(result.draft, result.generationId, still));
    widget.onGenerated(result);
  }

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final text = Theme.of(context).textTheme;
    final providers = ref.watch(aiProvidersProvider);
    final session = ref.watch(composerSessionProvider(widget.composerToken));
    final state = session.state;
    final controller = ref.read(composerSessionProvider(widget.composerToken).notifier);
    final access = ref.watch(workspaceAccessProvider);
    final providersError = providers.hasError ? providers.error : null;
    final list = providers.value ?? const <AiProviderDto>[];
    final required = (providers.value != null && list.isEmpty) || isProviderRequired(providersError);
    ref.listen(aiProvidersProvider, (previous, next) {
      final added = previous?.value?.isEmpty == true && next.value?.isNotEmpty == true;
      if (added && isProviderRequired(_error)) setState(() => _error = null);
    });

    if (providers.isLoading && providers.value == null) {
      return const Padding(
        padding: EdgeInsets.all(32),
        child: Center(child: CircularProgressIndicator()),
      );
    }
    if (providersError != null && !required) {
      return LoadError(state: providers, onRetry: () => ref.invalidate(aiProvidersProvider));
    }
    if (required) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          AiProviderRequired(own: access.own),
          const SizedBox(height: 12),
          OutlinedButton(
            key: const ValueKey('random-back'),
            onPressed: widget.onBack,
            child: Text(l.composer_mode_back),
          ),
        ],
      );
    }

    AiProviderDto? provider;
    for (final candidate in list) {
      if (candidate.isDefault) {
        provider = candidate;
        break;
      }
    }
    provider ??= list.firstOrNull;
    final accounts = ref.watch(accountsProvider).value?.items ?? const <AccountDto>[];
    String nameOf(String id) {
      for (final account in accounts) {
        if (account.id == id) return account.displayName;
      }
      return id;
    }

    final readyIds = <String>[];
    final mediaRows = <Widget>[];
    for (final media in state.base.media) {
      final item = ref.watch(mediaItemProvider(media.mediaId)).value;
      final ready = item?.status == MediaStatusDto.ready;
      if (ready) readyIds.add(media.mediaId);
      final name = item?.originalFilename ?? media.mediaId;
      mediaRows.add(
        Padding(
          key: ValueKey('random-media-${media.mediaId}'),
          padding: const EdgeInsets.symmetric(vertical: 4),
          child: Row(
            children: [
              Expanded(child: AutoDirectionText(name)),
              TextButton(
                key: ValueKey('random-remove-media-${media.mediaId}'),
                onPressed: _pending
                    ? null
                    : () => controller.dispatch(
                        SetBase({
                          'media': [
                            for (final other in state.base.media)
                              if (other.mediaId != media.mediaId) other,
                          ],
                        }),
                      ),
                child: Text(l.composer_mode_remove_media(isolate(name))),
              ),
            ],
          ),
        ),
      );
    }

    final visibleIds = {for (final account in accounts) account.id};
    final sent = [
      for (final id in state.targets)
        if (visibleIds.contains(id)) id,
    ];
    final model = provider?.defaultModel ?? '';
    final problem = checkGenerateRequest(
      prompt: widget.choices.prompt,
      targets: sent,
      mediaIds: readyIds,
      link: state.base.link,
      providerId: provider?.id,
      model: model,
    );
    final String? problemLine;
    if (problem is AiNoModel && provider != null) {
      problemLine = l.ai_panel_problem_no_default_model(isolate(provider.name));
    } else if (problem != null) {
      problemLine = aiRequestProblemText(context, problem);
    } else {
      problemLine = null;
    }
    final promptCount = measureText(widget.choices.prompt, TextMeasure.codePoints);
    final tokens = context.tokens;
    final error = _error;
    final refused = error is ApiError && error.code == 'validation_failed' && error.violations.isNotEmpty
        ? error.violations
        : null;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(l.composer_mode_intro, style: text.bodySmall),
        const SizedBox(height: 12),
        Text(l.ai_panel_prompt, style: text.titleSmall),
        const SizedBox(height: 4),
        TextField(
          key: const ValueKey('random-prompt'),
          controller: _prompt,
          enabled: !_pending,
          minLines: 4,
          maxLines: 8,
          textDirection: contentDirection(_prompt.text),
          onChanged: (value) => setState(() => widget.choices.prompt = value),
          decoration: const InputDecoration(),
        ),
        Padding(
          padding: const EdgeInsets.only(top: 4),
          child: Row(
            children: [
              Expanded(child: Text(l.ai_panel_prompt_help, style: text.bodySmall)),
              Text(
                l.ai_panel_counter(formatNumber(context, promptCount), formatNumber(context, aiPromptMaxChars)),
                style: text.labelSmall?.copyWith(
                  color: promptCount > aiPromptMaxChars ? tokens.danger : tokens.inkMuted,
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 12),
        Text(l.ai_panel_targets, style: text.titleSmall),
        if (sent.isEmpty)
          Text(l.composer_no_targets, style: text.bodySmall)
        else
          Wrap(
            spacing: 8,
            runSpacing: 4,
            children: [
              for (final id in sent) Chip(key: ValueKey('random-target-$id'), label: AutoDirectionText(nameOf(id))),
            ],
          ),
        const SizedBox(height: 8),
        Align(
          alignment: AlignmentDirectional.centerStart,
          child: OutlinedButton(
            key: const ValueKey('random-choose-targets'),
            // All targets, not only the ones shown: the picker keeps what it does not list.
            onPressed: _pending ? null : () => _chooseTargets(controller, state.targets),
            child: Text(l.composer_choose_targets),
          ),
        ),
        const SizedBox(height: 12),
        Text(l.composer_mode_media, style: text.titleSmall),
        if (mediaRows.isEmpty) Text(l.ai_panel_no_media, style: text.bodySmall) else ...mediaRows,
        const SizedBox(height: 8),
        Align(
          alignment: AlignmentDirectional.centerStart,
          child: OutlinedButton(
            key: const ValueKey('random-add-media'),
            onPressed: _pending ? null : () => _addMedia(controller),
            child: Text(l.composer_mode_add_media),
          ),
        ),
        const SizedBox(height: 16),
        Align(
          alignment: AlignmentDirectional.centerStart,
          child: FilledButton(
            key: const ValueKey('random-generate'),
            onPressed: provider == null || problem != null || _pending
                ? null
                : () => _generate(provider: provider!, sent: sent, mediaIds: readyIds),
            child: Text(_pending ? l.ai_panel_generating : l.ai_panel_generate),
          ),
        ),
        if (problemLine != null && !_pending)
          Padding(
            padding: const EdgeInsets.only(top: 6),
            child: Text(problemLine, key: const ValueKey('random-problem'), style: text.bodySmall),
          ),
        if (error != null) ...[
          const SizedBox(height: 8),
          if (refused != null)
            ViolationList(
              violations: refused,
              accounts: accounts,
              platforms: const [],
              onFix: (accountId, violation) {
                if (accountId == null) return;
                final outcome = applyViolationFix(state, accountId, violation);
                final action = outcome.action;
                if (action != null) controller.dispatch(action);
              },
            )
          else
            AiErrorBanner(error: error),
        ],
      ],
    );
  }
}
