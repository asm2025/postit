import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:postit/api/exports.dart' hide AspectRatio;
import 'package:postit/l10n/gen/app_localizations.dart';
import 'package:postit/state/media.dart';
import 'package:postit/ui/theme/tokens.dart';
import 'package:postit/ui/widgets/auto_text.dart';
import 'package:postit/ui/widgets/status_badge.dart';

/// `mm:ss` for a duration in milliseconds.
String mediaDuration(int milliseconds) {
  final totalSeconds = milliseconds ~/ 1000;
  final minutes = totalSeconds ~/ 60;
  final seconds = totalSeconds % 60;
  return '${minutes.toString().padLeft(2, '0')}:${seconds.toString().padLeft(2, '0')}';
}

/// A media tile: authenticated thumbnail or a kind icon, status overlay, video duration, and
/// filename in the user's own direction.
class MediaThumb extends ConsumerWidget {
  const MediaThumb({super.key, required this.media, this.size, this.selected = false, this.onTap});

  final MediaDto media;
  final double? size;
  final bool selected;
  final VoidCallback? onTap;

  (PostitStatusTone, String)? _statusBadge(AppLocalizations l) => switch (media.status) {
    MediaStatusDto.uploading => (PostitStatusTone.draft, l.media_status_uploading),
    MediaStatusDto.processing => (PostitStatusTone.publishing, l.media_status_processing),
    MediaStatusDto.failed => (PostitStatusTone.danger, l.media_status_failed),
    _ => null,
  };

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l = AppLocalizations.of(context);
    final tokens = context.tokens;
    final text = Theme.of(context).textTheme;
    final isVideo = media.kind == MediaKindDto.video;
    final fallback = Icon(isVideo ? LucideIcons.film : LucideIcons.image, size: 28, color: tokens.inkMuted);

    Widget image = fallback;
    if (media.hasThumbnail) {
      final bytes = ref.watch(mediaThumbnailBytesProvider(media.id)).value;
      if (bytes != null && bytes.isNotEmpty) {
        image = Image.memory(bytes, fit: BoxFit.cover, gaplessPlayback: true, errorBuilder: (_, _, _) => fallback);
      }
    }

    final badge = _statusBadge(l);
    final surface = Stack(
      fit: StackFit.expand,
      children: [
        ColoredBox(color: tokens.raised),
        Center(child: image),
        if (badge != null)
          PositionedDirectional(
            top: 4,
            start: 4,
            end: 4,
            child: Align(
              alignment: AlignmentDirectional.centerStart,
              child: DecoratedBox(
                decoration: BoxDecoration(
                  color: tokens.surface,
                  borderRadius: BorderRadius.circular(4),
                  border: Border.all(color: tokens.line),
                ),
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 2),
                  child: StatusBadge(tone: badge.$1, label: badge.$2),
                ),
              ),
            ),
          ),
        if (isVideo && media.durationMs != null)
          PositionedDirectional(
            bottom: 4,
            end: 4,
            child: DecoratedBox(
              decoration: BoxDecoration(
                color: Colors.black.withValues(alpha: 0.72),
                borderRadius: BorderRadius.circular(4),
              ),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 1),
                child: Text(mediaDuration(media.durationMs!), style: text.labelSmall?.copyWith(color: Colors.white)),
              ),
            ),
          ),
      ],
    );

    final box = size == null
        ? AspectRatio(aspectRatio: 1, child: surface)
        : SizedBox(key: ValueKey('media-thumb-box-${media.id}'), width: size, height: size, child: surface);
    final framed = ClipRRect(
      borderRadius: BorderRadius.circular(8),
      child: size == null ? KeyedSubtree(key: ValueKey('media-thumb-box-${media.id}'), child: box) : box,
    );
    final filename = media.originalFilename;
    final tile = Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Container(
          key: selected ? ValueKey('media-thumb-selected-${media.id}') : null,
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(8),
            border: selected ? Border.all(color: tokens.accentStrong, width: 2) : null,
          ),
          child: framed,
        ),
        if (filename != null && filename.isNotEmpty) ...[
          const SizedBox(height: 4),
          DefaultTextStyle.merge(
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            child: AutoDirectionText(filename, style: text.bodySmall),
          ),
        ],
      ],
    );
    final sized = size == null ? tile : SizedBox(width: size, child: tile);
    if (onTap == null) return sized;
    return InkWell(onTap: onTap, borderRadius: BorderRadius.circular(8), child: sized);
  }
}
