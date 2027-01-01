import 'package:intl/intl.dart' show DateFormat;
import 'package:material_ui/material_ui.dart';
import 'package:postit/api/exports.dart';
import 'package:postit/l10n/gen/app_localizations.dart';
import 'package:postit/state/calendar.dart';
import 'package:postit/ui/calendar/calendar_math.dart';
import 'package:postit/ui/format.dart';
import 'package:postit/ui/publishing/delivery_states.dart';
import 'package:postit/ui/theme/tokens.dart';
import 'package:postit/ui/widgets/auto_text.dart';
import 'package:postit/ui/widgets/status_badge.dart';

/// Whether a job status has finished: published, partial, failed, or canceled.
bool isFinishedJob(JobStatus status) =>
    status == JobStatus.published ||
    status == JobStatus.partial ||
    status == JobStatus.failed ||
    status == JobStatus.canceled;

/// One post on the calendar: its status glyph, its time in [zone], and its first line.
/// Draggable by long press only when [canMove] and the job is still scheduled.
class CalendarPostCard extends StatelessWidget {
  const CalendarPostCard({
    super.key,
    required this.entry,
    required this.zone,
    required this.onTap,
    this.canMove = false,
  });

  final CalendarDayItem entry;
  final String zone;
  final VoidCallback onTap;
  final bool canMove;

  @override
  Widget build(BuildContext context) {
    final item = entry.item;
    final body = _CardBody(entry: entry, zone: zone, onTap: onTap, keyed: true);
    if (!canMove || entry.pending || item.status != JobStatus.scheduled) return body;
    return LongPressDraggable<CalendarItemDto>(
      data: item,
      feedback: Material(
        color: Colors.transparent,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 240),
          child: _CardBody(entry: entry, zone: zone, onTap: null, keyed: false),
        ),
      ),
      childWhenDragging: Opacity(opacity: 0.35, child: body),
      child: body,
    );
  }
}

class _CardBody extends StatelessWidget {
  const _CardBody({required this.entry, required this.zone, required this.onTap, required this.keyed});

  final CalendarDayItem entry;
  final String zone;
  final VoidCallback? onTap;
  final bool keyed;

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final tokens = context.tokens;
    final item = entry.item;
    final text = item.textHead.isEmpty ? l.queue_no_text : item.textHead;
    final tone = jobStatusTone(item.status);
    final finished = isFinishedJob(item.status);
    final textColor = finished ? tokens.inkMuted : tokens.ink;
    final glyphColor = item.status == JobStatus.published || item.status == JobStatus.canceled
        ? tokens.inkMuted
        : StatusBadge.colorFor(tokens, tone);
    final tint = parseCampaignColor(item.campaignColor);
    final background = tint == null ? tokens.raised : Color.lerp(tokens.surface, tint, 0.16)!;
    final time = DateFormat(
      'h:mm a',
      Localizations.localeOf(context).languageCode,
    ).format(wallTime(item.scheduledAt, zone));
    final card = CustomPaint(
      foregroundPainter: entry.pending ? _DashedBorderPainter(color: tokens.accent) : null,
      child: Container(
        key: keyed
            ? ValueKey(entry.pending ? 'calendar-post-pending-${item.jobId}' : 'calendar-card-${item.jobId}')
            : null,
        constraints: const BoxConstraints(minHeight: 48),
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
        decoration: BoxDecoration(
          color: background,
          borderRadius: BorderRadius.circular(8),
          border: Border.all(color: entry.pending ? Colors.transparent : tokens.line),
        ),
        child: Row(
          children: [
            ExcludeSemantics(
              child: Text(
                StatusBadge.glyphFor(tone),
                style: TextStyle(color: glyphColor, fontSize: 12, height: 1.2, fontWeight: FontWeight.w600),
              ),
            ),
            const SizedBox(width: 6),
            Text(
              time,
              textDirection: TextDirection.ltr,
              style: TextStyle(
                color: textColor,
                fontFamily: 'JetBrainsMono',
                fontSize: 11,
                fontFeatures: const [FontFeature.tabularFigures()],
              ),
            ),
            const SizedBox(width: 6),
            Expanded(
              child: DefaultTextStyle.merge(
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                child: AutoDirectionText(text, style: TextStyle(color: textColor, fontSize: 13)),
              ),
            ),
          ],
        ),
      ),
    );
    final label = l.calendar_item_label(time, text, jobStatusLabel(context, item.status));
    final Widget interactive = onTap == null
        ? card
        : InkWell(onTap: onTap, borderRadius: BorderRadius.circular(8), child: card);
    return Semantics(
      container: true,
      button: onTap != null,
      label: label,
      excludeSemantics: true,
      onTap: onTap,
      child: interactive,
    );
  }
}

class _DashedBorderPainter extends CustomPainter {
  const _DashedBorderPainter({required this.color});
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.5;
    final rrect = RRect.fromRectAndRadius((Offset.zero & size).deflate(0.75), const Radius.circular(8));
    final path = Path()..addRRect(rrect);
    const dash = 4.0;
    const gap = 3.0;
    for (final metric in path.computeMetrics()) {
      var distance = 0.0;
      while (distance < metric.length) {
        final next = distance + dash;
        canvas.drawPath(metric.extractPath(distance, next.clamp(0.0, metric.length)), paint);
        distance = next + gap;
      }
    }
  }

  @override
  bool shouldRepaint(covariant _DashedBorderPainter oldDelegate) => oldDelegate.color != color;
}
