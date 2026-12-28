import 'package:material_ui/material_ui.dart';
import 'package:postit/ui/theme/tokens.dart';

/// "{count} / {max}" in tabular mono, warning from 90% and danger over the limit, announced to
/// screen readers as it changes.
class TextCounter extends StatelessWidget {
  const TextCounter({super.key, required this.count, required this.max, this.label});

  final int count;
  final int max;
  final String? label;

  @override
  Widget build(BuildContext context) {
    final tokens = context.tokens;
    final color = count > max ? tokens.danger : (max > 0 && count / max >= 0.9 ? tokens.warning : tokens.inkMuted);
    final style = Theme.of(context).textTheme.labelSmall?.copyWith(color: color);
    return Semantics(
      liveRegion: true,
      label: label,
      child: ExcludeSemantics(
        child: Text('$count / $max', style: style, textDirection: TextDirection.ltr),
      ),
    );
  }
}
