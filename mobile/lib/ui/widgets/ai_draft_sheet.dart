import 'dart:async';

import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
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
import 'package:postit/ui/ai/ai_languages.dart';
import 'package:postit/ui/compose/fixes.dart';
import 'package:postit/ui/compose/text_measure.dart';
import 'package:postit/ui/format.dart';
import 'package:postit/ui/theme/tokens.dart';
import 'package:postit/ui/until_shown.dart';
import 'package:postit/ui/widgets/auto_text.dart';
import 'package:postit/ui/widgets/confirm_dialog.dart';
import 'package:postit/ui/widgets/load_error.dart';
import 'package:postit/ui/widgets/violation_list.dart';

/// What to tell someone who cannot write because no provider is set up: the owner can fix it, a
/// delegate cannot.
class AiProviderRequired extends StatelessWidget {
  const AiProviderRequired({super.key, required this.own, this.onAdd});

  final bool own;
  final VoidCallback? onAdd;

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final text = Theme.of(context).textTheme;
    if (!own) return Text(l.ai_panel_required_delegate, style: text.bodyMedium);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(l.ai_panel_required_owner_help, style: text.bodyMedium),
        const SizedBox(height: 8),
        FilledButton(
          key: const ValueKey('ai-required-add-provider'),
          onPressed: onAdd ?? () => context.go('/profile/ai/new'),
          child: Text(l.ai_panel_required_owner),
        ),
      ],
    );
  }
}

/// Drafts variants for several targets from one prompt, over the open composer session. Closing the
/// sheet does not stop a generation: its draft still lands in the composer behind it, and a failure
/// stays on [AiDraftChoices.run] for the composer to show.
Future<void> showAiDraftSheet(
  BuildContext context, {
  required Object composerToken,
  required AiDraftChoices choices,
  required void Function(GenerationDto) onApplied,
  VoidCallback? onGenerateStart,
}) =>
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (sheetContext) => Padding(
        padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(sheetContext).bottom),
        child: SafeArea(
          top: false,
          child: ConstrainedBox(
            constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(sheetContext).height * 0.9),
            child: _AiDraftSheet(
              host: context,
              composerToken: composerToken,
              choices: choices,
              onApplied: onApplied,
              onGenerateStart: onGenerateStart,
              onAddProvider: () {
                Navigator.of(sheetContext).pop();
                if (context.mounted) context.go('/profile/ai/new');
              },
            ),
          ),
        ),
      ),
    ).whenComplete(() {
      // Whoever closed the sheet has read its error.
      if (choices.run.value.error != null) choices.run.value = const AiDraftRun();
    });

/// Generates, asks before replacing, and applies. It belongs to the composer ([host]), not to the
/// sheet. The result is dropped when that composer, or the draft it was asked for, is gone.
Future<void> _runDraft(
  BuildContext host, {
  required Object composerToken,
  required ValueNotifier<AiDraftRun> run,
  required GenerateRequestDto request,
  required void Function(GenerationDto) onApplied,
}) async {
  final container = ProviderScope.containerOf(host, listen: false);
  final composer = composerSessionProvider(composerToken);
  final startLoads = container.read(composer).loadCount;
  var applied = run.value.applied;
  Object? error;
  // Only asked while the composer is mounted and still on this post, so the session is alive.
  bool stale() => run.value.retired || container.read(composer).loadCount != startLoads;
  List<String> stillTargeted() {
    final targets = container.read(composer).state.targets;
    return [
      for (final id in request.targets)
        if (targets.contains(id)) id,
    ];
  }

  run.value = AiDraftRun(pending: true, applied: applied);
  try {
    final GenerationDto result;
    try {
      result = await container.read(aiRepositoryProvider).generate(request);
    } on Object catch (e) {
      error = e;
      // The provider was deleted elsewhere: show the ones there are now.
      if (isProviderRequired(e)) container.invalidate(aiProvidersProvider);
      return;
    } finally {
      // Every attempt that reached the provider is a history row, failed ones included.
      container.invalidate(aiGenerationsProvider);
    }
    if (!host.mounted || stale()) return;
    if (wouldReplaceDraft(container.read(composer).state, stillTargeted())) {
      // Never ask over another tab.
      await untilShown(host);
      if (!host.mounted || stale()) return;
      if (!await _confirmReplace(host, container, container.read(composer).state, stillTargeted())) return;
      if (!host.mounted || stale()) return;
    }
    container.read(composer.notifier).dispatch(ApplyDraft(result.draft, result.generationId, stillTargeted()));
    onApplied(result);
    applied++;
  } finally {
    if (!run.value.retired) run.value = AiDraftRun(error: error, applied: applied);
  }
}

Future<bool> _confirmReplace(
  BuildContext context,
  ProviderContainer container,
  ComposerState state,
  List<String> replaced,
) {
  final l = AppLocalizations.of(context);
  final accounts = container.read(accountsProvider).value?.items ?? const <AccountDto>[];
  String nameOf(String id) {
    for (final account in accounts) {
      if (account.id == id) return account.displayName;
    }
    return id;
  }

  final kept = [
    for (final id in state.targets)
      if (!replaced.contains(id)) id,
  ];
  final body = kept.isEmpty
      ? l.ai_panel_replace_body
      : '${l.ai_panel_replace_body} ${l.ai_panel_replace_kept(kept.map((id) => isolate(nameOf(id))).join(', '))}';
  return confirmAction(
    context,
    title: l.ai_panel_replace_title(replaced.length),
    body: body,
    confirmText: l.ai_panel_replace_confirm,
    destructive: false,
  );
}

class _AiDraftSheet extends ConsumerStatefulWidget {
  const _AiDraftSheet({
    required this.host,
    required this.composerToken,
    required this.choices,
    required this.onApplied,
    required this.onAddProvider,
    this.onGenerateStart,
  });

  /// The composer's own context, which outlives the sheet.
  final BuildContext host;
  final Object composerToken;
  final AiDraftChoices choices;
  final void Function(GenerationDto) onApplied;
  final VoidCallback onAddProvider;
  final VoidCallback? onGenerateStart;

  @override
  ConsumerState<_AiDraftSheet> createState() => _AiDraftSheetState();
}

class _AiDraftSheetState extends ConsumerState<_AiDraftSheet> {
  late final TextEditingController _prompt;
  String? _showAllFor;
  late int _applied;

  bool get _pending => widget.choices.run.value.pending;
  Object? get _error => widget.choices.run.value.error;

  @override
  void initState() {
    super.initState();
    _prompt = TextEditingController(text: widget.choices.prompt);
    _applied = widget.choices.run.value.applied;
    widget.choices.run.addListener(_onRun);
  }

  void _onRun() {
    if (!mounted) return;
    setState(() {});
    final AiDraftRun(:applied, :retired) = widget.choices.run.value;
    if (applied <= _applied && !retired) return;
    _applied = applied;
    // A sheet the user is already closing must not close the page under it too.
    if (ModalRoute.of(context)?.isCurrent == true) Navigator.of(context).pop();
  }

  @override
  void dispose() {
    widget.choices.run.removeListener(_onRun);
    _prompt.dispose();
    super.dispose();
  }

  void _generate({
    required AiProviderDto provider,
    required List<String> sent,
    required List<String> mediaIds,
    required String model,
  }) {
    if (_pending) return;
    final link = ref.read(composerSessionProvider(widget.composerToken)).state.base.link;
    final problem = checkGenerateRequest(
      prompt: widget.choices.prompt,
      targets: sent,
      mediaIds: mediaIds,
      link: link,
      providerId: provider.id,
      model: model,
    );
    if (problem != null) return;
    final request = buildGenerateRequest(
      prompt: widget.choices.prompt,
      targets: sent,
      language: widget.choices.language,
      mediaIds: mediaIds,
      link: link,
      providerId: provider.id,
      model: model,
    );
    widget.onGenerateStart?.call();
    unawaited(
      _runDraft(
        widget.host,
        composerToken: widget.composerToken,
        run: widget.choices.run,
        request: request,
        onApplied: widget.onApplied,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final text = Theme.of(context).textTheme;
    final session = ref.watch(composerSessionProvider(widget.composerToken));
    final providers = ref.watch(aiProvidersProvider);
    final providersError = providers.hasError ? providers.error : null;
    final list = providers.value ?? const <AiProviderDto>[];
    final required = (providers.value != null && list.isEmpty) || isProviderRequired(providersError);
    ref.listen(aiProvidersProvider, (previous, next) {
      final added = previous?.value?.isEmpty == true && next.value?.isNotEmpty == true;
      if (added && isProviderRequired(_error)) widget.choices.run.value = AiDraftRun(applied: _applied);
    });

    final Widget body;
    if (providers.isLoading && providers.value == null) {
      body = const Padding(
        padding: EdgeInsets.all(32),
        child: Center(child: CircularProgressIndicator()),
      );
    } else if (providersError != null && !required) {
      body = LoadError(state: providers, onRetry: () => ref.invalidate(aiProvidersProvider));
    } else if (required) {
      body = Padding(
        padding: const EdgeInsets.symmetric(vertical: 8),
        child: AiProviderRequired(own: ref.watch(workspaceAccessProvider).own, onAdd: widget.onAddProvider),
      );
    } else {
      body = _form(context, l, text, session, list);
    }

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsetsDirectional.fromSTEB(16, 12, 8, 0),
          child: Row(
            children: [
              Expanded(child: Text(l.ai_panel_title, style: text.headlineSmall)),
              IconButton(
                key: const ValueKey('ai-sheet-close'),
                tooltip: l.action_close,
                onPressed: () => Navigator.of(context).pop(),
                icon: const Icon(LucideIcons.x, size: 20),
              ),
            ],
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
          child: Text(l.ai_panel_intro, style: text.bodySmall),
        ),
        Flexible(
          child: SingleChildScrollView(padding: const EdgeInsets.fromLTRB(16, 0, 16, 16), child: body),
        ),
      ],
    );
  }

  Widget _form(
    BuildContext context,
    AppLocalizations l,
    TextTheme text,
    ComposerSession session,
    List<AiProviderDto> list,
  ) {
    final tokens = context.tokens;
    final state = session.state;
    final controller = ref.read(composerSessionProvider(widget.composerToken).notifier);
    final accounts = ref.watch(accountsProvider).value?.items ?? const <AccountDto>[];

    AiProviderDto? provider;
    for (final candidate in list) {
      if (candidate.id == widget.choices.providerId) {
        provider = candidate;
        break;
      }
    }
    if (provider == null) {
      for (final candidate in list) {
        if (candidate.isDefault) {
          provider = candidate;
          break;
        }
      }
    }
    provider ??= list.firstOrNull;

    String targetName(String id) {
      for (final account in accounts) {
        if (account.id == id) return account.displayName;
      }
      return id;
    }

    final visibleIds = {for (final account in accounts) account.id};
    final visibleTargets = [
      for (final id in state.targets)
        if (visibleIds.contains(id)) id,
    ];
    final sent = [
      for (final id in visibleTargets)
        if (widget.choices.isTargetSelected(id)) id,
    ];
    final mediaIds = <String>[];
    final mediaRows = <Widget>[];
    for (final media in state.base.media) {
      final item = ref.watch(mediaItemProvider(media.mediaId)).value;
      final ready = item?.status == MediaStatusDto.ready;
      final selected = ready && widget.choices.isMediaSelected(media.mediaId);
      if (selected) mediaIds.add(media.mediaId);
      mediaRows.add(
        CheckboxListTile(
          key: ValueKey('ai-media-${media.mediaId}'),
          value: selected,
          dense: true,
          contentPadding: EdgeInsets.zero,
          controlAffinity: ListTileControlAffinity.leading,
          onChanged: ready && !_pending
              ? (on) => setState(() => widget.choices.setMediaSelected(media.mediaId, on ?? false))
              : null,
          title: Row(
            children: [
              Expanded(child: AutoDirectionText(item?.originalFilename ?? media.mediaId)),
              if (!ready)
                Padding(
                  padding: const EdgeInsetsDirectional.only(start: 8),
                  child: Text(l.ai_panel_media_not_ready, style: text.bodySmall),
                ),
            ],
          ),
        ),
      );
    }

    final String effectiveModel;
    final bool listing;
    AsyncValue<AiModelListDto>? live;
    if (provider != null) {
      effectiveModel = widget.choices.modelFor(provider.id) ?? provider.defaultModel ?? '';
      listing = provider.listsModels && (_showAllFor == provider.id || provider.models.isEmpty);
      if (listing) live = ref.watch(aiModelsProvider(provider.id));
    } else {
      effectiveModel = '';
      listing = false;
    }
    final models = live?.value?.models ?? provider?.models ?? const <AiModelDto>[];
    final ordered = orderedModels(models);
    AiModelDto? selectedModel;
    for (final model in models) {
      if (model.id == effectiveModel) {
        selectedModel = model;
        break;
      }
    }

    final problem = checkGenerateRequest(
      prompt: widget.choices.prompt,
      targets: sent,
      mediaIds: mediaIds,
      link: state.base.link,
      providerId: provider?.id,
      model: effectiveModel,
    );
    final nothingToPick = models.isEmpty && !(live?.isLoading ?? false);
    final String? problemLine;
    if (problem is AiNoModel && nothingToPick && provider != null) {
      problemLine = l.ai_panel_problem_no_default_model(isolate(provider.name));
    } else if (problem != null) {
      problemLine = aiRequestProblemText(context, problem);
    } else {
      problemLine = null;
    }
    final promptCount = measureText(widget.choices.prompt, TextMeasure.codePoints);

    final hasDefault = provider != null && provider.defaultModel != null && provider.defaultModel!.isNotEmpty;
    final picked = provider == null ? null : widget.choices.modelFor(provider.id);
    final String selectedValue;
    if (hasDefault) {
      selectedValue = picked == null || picked == provider.defaultModel ? aiProviderDefaultModel : picked;
    } else {
      selectedValue = picked ?? '';
    }
    final pickedMissing =
        picked != null &&
        picked.isNotEmpty &&
        !models.any((model) => model.id == picked) &&
        picked != provider?.defaultModel;

    final error = _error;
    final refused = error is ApiError && error.code == 'validation_failed' && error.violations.isNotEmpty
        ? error.violations
        : null;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(l.ai_panel_prompt, style: text.titleSmall),
        const SizedBox(height: 4),
        TextField(
          key: const ValueKey('ai-sheet-prompt'),
          controller: _prompt,
          enabled: !_pending,
          minLines: 3,
          maxLines: 6,
          textDirection: contentDirection(_prompt.text),
          onChanged: (value) {
            setState(() => widget.choices.prompt = value);
          },
          decoration: const InputDecoration(),
        ),
        Padding(
          padding: const EdgeInsets.only(top: 4),
          child: Row(
            children: [
              Expanded(child: Text(l.ai_panel_prompt_help, style: text.bodySmall)),
              Text(
                l.ai_panel_counter(formatNumber(context, promptCount), formatNumber(context, aiPromptMaxChars)),
                key: const ValueKey('ai-sheet-counter'),
                style: text.labelSmall?.copyWith(
                  color: promptCount > aiPromptMaxChars ? tokens.danger : tokens.inkMuted,
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 12),
        Text(l.ai_panel_targets, style: text.titleSmall),
        if (visibleTargets.isEmpty)
          Text(l.ai_panel_no_targets, style: text.bodySmall)
        else
          for (final id in visibleTargets)
            CheckboxListTile(
              key: ValueKey('ai-target-$id'),
              value: widget.choices.isTargetSelected(id),
              dense: true,
              contentPadding: EdgeInsets.zero,
              controlAffinity: ListTileControlAffinity.leading,
              onChanged: _pending ? null : (on) => setState(() => widget.choices.setTargetSelected(id, on ?? false)),
              title: AutoDirectionText(targetName(id)),
            ),
        const SizedBox(height: 8),
        InputDecorator(
          decoration: InputDecoration(labelText: l.ai_panel_language),
          child: DropdownButtonHideUnderline(
            child: DropdownButton<String>(
              key: const ValueKey('ai-sheet-language'),
              value: widget.choices.language,
              isExpanded: true,
              items: [
                DropdownMenuItem(value: '', child: Text(l.ai_panel_auto)),
                for (final tag in generationLanguages)
                  DropdownMenuItem(value: tag, child: Text(generationLanguageLabel(tag))),
              ],
              onChanged: _pending ? null : (value) => setState(() => widget.choices.language = value ?? ''),
            ),
          ),
        ),
        if (widget.choices.language.isEmpty)
          Padding(
            padding: const EdgeInsets.only(top: 4),
            child: Text(l.ai_panel_auto_help, style: text.bodySmall),
          ),
        const SizedBox(height: 12),
        Text(l.ai_panel_media, style: text.titleSmall),
        if (mediaRows.isEmpty) Text(l.ai_panel_no_media, style: text.bodySmall) else ...mediaRows,
        const SizedBox(height: 12),
        if (provider != null) ...[
          InputDecorator(
            decoration: InputDecoration(labelText: l.ai_panel_provider),
            child: DropdownButtonHideUnderline(
              child: DropdownButton<String>(
                key: const ValueKey('ai-sheet-provider'),
                value: provider.id,
                isExpanded: true,
                items: [
                  for (final candidate in list)
                    DropdownMenuItem(value: candidate.id, child: AutoDirectionText(candidate.name)),
                ],
                onChanged: _pending ? null : (value) => setState(() => widget.choices.providerId = value),
              ),
            ),
          ),
          const SizedBox(height: 12),
          InputDecorator(
            decoration: InputDecoration(labelText: l.ai_panel_model),
            child: DropdownButtonHideUnderline(
              child: DropdownButton<String>(
                key: const ValueKey('ai-sheet-model'),
                value: selectedValue,
                isExpanded: true,
                items: [
                  if (hasDefault)
                    DropdownMenuItem(value: aiProviderDefaultModel, child: Text(l.ai_panel_model_default))
                  else
                    DropdownMenuItem(value: '', child: Text(l.ai_panel_model_choose)),
                  for (final model in ordered)
                    DropdownMenuItem(
                      value: model.id,
                      child: Text(
                        model.kind == AiModelKindDto.text ? model.id : '${model.id} (${l.ai_models_other})',
                        textDirection: TextDirection.ltr,
                      ),
                    ),
                  if (pickedMissing)
                    DropdownMenuItem(
                      value: picked,
                      child: Text(picked, textDirection: TextDirection.ltr),
                    ),
                ],
                onChanged: _pending
                    ? null
                    : (value) {
                        if (value == null) return;
                        setState(() {
                          if (value == aiProviderDefaultModel || value.isEmpty) {
                            widget.choices.setModel(provider!.id, null);
                          } else {
                            widget.choices.setModel(provider!.id, value);
                          }
                        });
                      },
              ),
            ),
          ),
          if (live?.isLoading == true)
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: Text(l.ai_panel_loading_models, style: text.bodySmall),
            )
          else if (provider.listsModels && (!listing || live?.hasError == true))
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: Align(
                alignment: AlignmentDirectional.centerStart,
                child: OutlinedButton(
                  key: const ValueKey('ai-sheet-show-models'),
                  onPressed: () {
                    if (live?.hasError == true) ref.invalidate(aiModelsProvider(provider!.id));
                    setState(() => _showAllFor = provider!.id);
                  },
                  child: Text(l.ai_panel_show_all_models),
                ),
              ),
            ),
          if (live?.hasError == true)
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: AiErrorBanner(error: live?.error),
            ),
          if (effectiveModel.isNotEmpty && selectedModel != null && selectedModel.kind != AiModelKindDto.text)
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: Text(l.ai_models_other_warning, style: text.bodySmall?.copyWith(color: tokens.warning)),
            ),
          if (mediaIds.isNotEmpty && selectedModel?.images == false)
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: Text(l.ai_panel_ignores_images, style: text.bodySmall?.copyWith(color: tokens.inkMuted)),
            ),
        ],
        const SizedBox(height: 16),
        Align(
          alignment: AlignmentDirectional.centerStart,
          child: FilledButton(
            key: const ValueKey('ai-generate'),
            onPressed: provider == null || problem != null || _pending
                ? null
                : () => _generate(provider: provider!, sent: sent, mediaIds: mediaIds, model: effectiveModel),
            child: Text(_pending ? l.ai_panel_generating : l.ai_panel_generate),
          ),
        ),
        if (problemLine != null && !_pending)
          Padding(
            padding: const EdgeInsets.only(top: 6),
            child: Text(problemLine, key: const ValueKey('ai-sheet-problem'), style: text.bodySmall),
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
