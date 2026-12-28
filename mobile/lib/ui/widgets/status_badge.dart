import 'package:material_ui/material_ui.dart';
import 'package:postit/ui/theme/tokens.dart';

/// The design system's status vocabulary: color supports the glyph and word, never alone.
enum PostitStatusTone { draft, scheduled, publishing, success, warning, danger, muted }

class StatusBadge extends StatelessWidget {
  const StatusBadge({super.key, required this.tone, required this.label});

  final PostitStatusTone tone;
  final String label;

  static String glyphFor(PostitStatusTone tone) => switch (tone) {
    PostitStatusTone.draft => '○',
    PostitStatusTone.scheduled => '◇',
    PostitStatusTone.publishing => '◆',
    PostitStatusTone.success => '●',
    PostitStatusTone.warning => '▲',
    PostitStatusTone.danger => '✕',
    PostitStatusTone.muted => '–',
  };

  static Color colorFor(PostitTokens t, PostitStatusTone tone) => switch (tone) {
    PostitStatusTone.draft || PostitStatusTone.muted => t.inkMuted,
    PostitStatusTone.scheduled => t.inkBody,
    PostitStatusTone.publishing => t.accentStrong,
    PostitStatusTone.success => t.success,
    PostitStatusTone.warning => t.warning,
    PostitStatusTone.danger => t.danger,
  };

  @override
  Widget build(BuildContext context) {
    final color = colorFor(context.tokens, tone);
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        ExcludeSemantics(
          child: Text(
            glyphFor(tone),
            style: TextStyle(color: color, fontSize: 13, height: 20 / 13, fontWeight: FontWeight.w600),
          ),
        ),
        const SizedBox(width: 4),
        Flexible(
          child: Text(label, style: Theme.of(context).textTheme.labelMedium?.copyWith(color: color)),
        ),
      ],
    );
  }
}
