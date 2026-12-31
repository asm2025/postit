import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:material_ui/material_ui.dart';
import 'package:postit/api/exports.dart';
import 'package:postit/l10n/gen/app_localizations.dart';
import 'package:postit/ui/ai/ai_failures.dart';
import 'package:postit/ui/theme/tokens.dart';
import 'package:postit/ui/widgets/auto_text.dart';

/// A provider's models: the ones that look like writing models first, then the rest under a
/// warning. Nothing is hidden, because `kind` is only a guess from the ID.
class AiModelList extends StatelessWidget {
  const AiModelList({super.key, required this.list, this.selectedModelId, this.onSelect});

  final AiModelListDto list;
  final String? selectedModelId;
  final ValueChanged<String>? onSelect;

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final text = Theme.of(context).textTheme;
    final tokens = context.tokens;
    final writing = [
      for (final model in list.models)
        if (model.kind == AiModelKindDto.text) model,
    ];
    final other = [
      for (final model in list.models)
        if (model.kind != AiModelKindDto.text) model,
    ];
    final selectedIsOther = selectedModelId != null && other.any((model) => model.id == selectedModelId);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (list.remoteError case final remoteError?) ...[
          Text(
            '${failureText(context, remoteError)} ${l.ai_models_remote_error}',
            style: text.bodyMedium?.copyWith(color: tokens.danger),
          ),
          if (list.remoteMessage case final message? when message.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Wrap(
                spacing: 4,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  Text(l.ai_provider_said, style: text.bodySmall?.copyWith(color: tokens.inkMuted)),
                  AutoDirectionText('“$message”', style: text.bodySmall?.copyWith(color: tokens.inkMuted)),
                ],
              ),
            ),
          const SizedBox(height: 8),
        ],
        if (list.models.isEmpty)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 12),
            child: Text(l.ai_models_none, style: text.bodySmall),
          ),
        if (writing.isNotEmpty) _section(context, l.ai_models_text, writing),
        if (other.isNotEmpty) ...[
          if (writing.isNotEmpty) const SizedBox(height: 12),
          _section(context, l.ai_models_other, other),
        ],
        if (selectedIsOther)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Text(l.ai_models_other_warning, style: text.bodySmall?.copyWith(color: tokens.warning)),
          ),
      ],
    );
  }

  Widget _section(BuildContext context, String title, List<AiModelDto> models) {
    final l = AppLocalizations.of(context);
    final text = Theme.of(context).textTheme;
    final tokens = context.tokens;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(title, style: text.titleSmall),
        const SizedBox(height: 4),
        Card(
          margin: EdgeInsets.zero,
          child: Column(
            children: [
              for (var i = 0; i < models.length; i++) ...[
                if (i > 0) const Divider(height: 1),
                _row(context, l, text, tokens, models[i]),
              ],
            ],
          ),
        ),
      ],
    );
  }

  Widget _row(BuildContext context, AppLocalizations l, TextTheme text, PostitTokens tokens, AiModelDto model) {
    final selected = model.id == selectedModelId;
    final source = switch (model.source) {
      AiModelSourceDtoKnown(value: AiModelSourceDtoValue.config) => l.ai_models_source_config,
      AiModelSourceDtoKnown(value: AiModelSourceDtoValue.remote) => l.ai_models_source_remote,
      AiModelSourceDtoKnown(value: AiModelSourceDtoValue.both) => l.ai_models_source_both,
      _ => model.source.toJson(),
    };
    return InkWell(
      key: ValueKey('ai-model-${model.id}'),
      onTap: onSelect == null ? null : () => onSelect!(model.id),
      borderRadius: BorderRadius.circular(12),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
        child: Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    model.id,
                    textDirection: TextDirection.ltr,
                    style: text.bodyMedium?.copyWith(fontFamily: 'JetBrainsMono'),
                  ),
                  const SizedBox(height: 2),
                  Wrap(
                    spacing: 8,
                    children: [
                      Text(source, style: text.bodySmall?.copyWith(color: tokens.inkMuted)),
                      Text(
                        model.images ? l.ai_models_images : l.ai_models_no_images,
                        style: text.bodySmall?.copyWith(color: tokens.inkMuted),
                      ),
                    ],
                  ),
                ],
              ),
            ),
            if (selected) Icon(LucideIcons.check, size: 20, color: tokens.accentStrong),
          ],
        ),
      ),
    );
  }
}
