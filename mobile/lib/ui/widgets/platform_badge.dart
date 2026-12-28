import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:postit/api/exports.dart';
import 'package:postit/state/platforms.dart';
import 'package:postit/ui/theme/tokens.dart';
import 'package:postit/ui/widgets/auto_text.dart';

/// A platform's icon and name. The first letter on its brand color stands in while the icon loads
/// or is missing; no platform logos are bundled.
class PlatformBadge extends ConsumerWidget {
  const PlatformBadge({super.key, required this.platform, this.size = 28, this.showName = true});

  final AgentDescriptor platform;
  final double size;
  final bool showName;

  Color _brandColor(BuildContext context) {
    final raw = platform.brandColor.replaceFirst('#', '');
    if (raw.length == 6) {
      final value = int.tryParse(raw, radix: 16);
      if (value != null) return Color(0xFF000000 | value);
    }
    return context.tokens.raised;
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final id = platform.platform.toJson() as String;
    final icon = ref.watch(platformIconProvider(id)).value;
    final fallback = Container(
      width: size,
      height: size,
      alignment: Alignment.center,
      color: _brandColor(context),
      child: Text(
        platform.displayName.characters.isEmpty ? '' : platform.displayName.characters.first.toUpperCase(),
        style: TextStyle(color: Colors.white, fontWeight: FontWeight.w700, fontSize: size * 0.45),
      ),
    );
    final box = ClipRRect(
      borderRadius: BorderRadius.circular(size * 0.22),
      child: SizedBox.square(
        dimension: size,
        child: icon != null ? Image.memory(icon, fit: BoxFit.cover, gaplessPlayback: true) : fallback,
      ),
    );
    return Semantics(
      label: platform.displayName,
      child: ExcludeSemantics(
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            box,
            if (showName) ...[const SizedBox(width: 8), Flexible(child: AutoDirectionText(platform.displayName))],
          ],
        ),
      ),
    );
  }
}
