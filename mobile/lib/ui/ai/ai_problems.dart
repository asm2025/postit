import 'package:material_ui/material_ui.dart';
import 'package:postit/data/http/api_error.dart';
import 'package:postit/l10n/gen/app_localizations.dart';
import 'package:postit/ui/errors/messages.dart';
import 'package:postit/ui/errors/violations.dart';
import 'package:postit/ui/theme/tokens.dart';
import 'package:postit/ui/widgets/auto_text.dart';

/// Why a provider request was refused: each `validation_failed` violation at its path, the
/// `preset` either-or problem, or the error's own message.
class AiProblemList extends StatelessWidget {
  const AiProblemList({super.key, this.error, this.title});

  final Object? error;
  final String? title;

  @override
  Widget build(BuildContext context) {
    final error = this.error;
    if (error == null) return const SizedBox.shrink();
    final l = AppLocalizations.of(context);
    final tokens = context.tokens;
    final text = Theme.of(context).textTheme;
    final style = text.bodyMedium?.copyWith(color: tokens.danger);
    if (error is ApiError && error.code == 'validation_failed') {
      if (error.violations.isNotEmpty) {
        return Semantics(
          liveRegion: true,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(title ?? l.ai_add_problems, style: style?.copyWith(fontWeight: FontWeight.w600)),
              const SizedBox(height: 4),
              for (final violation in error.violations)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 2),
                  child: Wrap(
                    spacing: 6,
                    runSpacing: 2,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      if (violation.path case final path? when path.isNotEmpty)
                        Text(
                          path,
                          textDirection: TextDirection.ltr,
                          style: text.labelSmall?.copyWith(fontFamily: 'JetBrainsMono', color: tokens.inkBody),
                        ),
                      AutoDirectionText(violationMessage(context, violation), style: style),
                    ],
                  ),
                ),
            ],
          ),
        );
      }
      if (error.field == 'preset') {
        return Semantics(liveRegion: true, child: Text(l.ai_add_either_or, style: style));
      }
    }
    return Text(messageFor(context, error), style: style);
  }
}
