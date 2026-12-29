import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:postit/l10n/gen/app_localizations.dart';
import 'package:postit/state/media_uploads.dart';
import 'package:postit/state/workspace.dart';
import 'package:postit/ui/errors/messages.dart';
import 'package:postit/ui/format.dart';
import 'package:postit/ui/theme/tokens.dart';
import 'package:postit/ui/widgets/auto_text.dart';
import 'package:postit/ui/widgets/status_badge.dart';

/// One row per upload: progress, filename, state, Retry, and Cancel.
class UploadProgressList extends ConsumerWidget {
  const UploadProgressList({super.key, required this.items});

  final List<UploadItem> items;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (items.isEmpty) return const SizedBox.shrink();
    final l = AppLocalizations.of(context);
    final activeOwner = ref.watch(activeWorkspaceOwnerIdProvider);
    final tokens = context.tokens;
    final text = Theme.of(context).textTheme;

    (PostitStatusTone, String) stateBadge(UploadItemState state) => switch (state) {
      UploadItemState.queued => (PostitStatusTone.draft, l.media_upload_queued),
      UploadItemState.uploading => (PostitStatusTone.publishing, l.media_status_uploading),
      UploadItemState.stalled => (PostitStatusTone.warning, l.media_upload_stalled),
      UploadItemState.failed => (PostitStatusTone.danger, l.media_upload_failed),
      UploadItemState.done => (PostitStatusTone.success, l.media_upload_done),
    };

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final item in items)
          Padding(
            key: ValueKey('upload-item-${item.id}'),
            padding: const EdgeInsets.only(bottom: 8),
            child: DecoratedBox(
              decoration: BoxDecoration(
                color: tokens.surface,
                borderRadius: BorderRadius.circular(8),
                border: Border.all(color: tokens.line),
              ),
              child: Padding(
                padding: const EdgeInsets.fromLTRB(12, 8, 8, 8),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Row(
                      children: [
                        Expanded(child: AutoDirectionText(item.fileName, style: text.titleSmall)),
                        const SizedBox(width: 8),
                        StatusBadge(tone: stateBadge(item.state).$1, label: stateBadge(item.state).$2),
                      ],
                    ),
                    const SizedBox(height: 6),
                    LinearProgressIndicator(
                      value: item.totalBytes == 0 ? null : (item.sentBytes / item.totalBytes).clamp(0, 1).toDouble(),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      '${formatBytes(item.sentBytes)} / ${formatBytes(item.totalBytes)}',
                      style: text.labelSmall,
                      textDirection: TextDirection.ltr,
                    ),
                    if (item.error case final error?
                        when item.state == UploadItemState.failed || item.state == UploadItemState.stalled)
                      Padding(
                        padding: const EdgeInsets.only(top: 4),
                        child: Text(messageFor(context, error), style: text.bodySmall?.copyWith(color: tokens.danger)),
                      ),
                    if (item.state == UploadItemState.done)
                      Align(
                        alignment: AlignmentDirectional.centerEnd,
                        child: TextButton(
                          key: ValueKey('upload-dismiss-${item.id}'),
                          onPressed: () => ref.read(uploadQueueProvider.notifier).dismissDone(item.id),
                          child: Text(l.media_upload_dismiss),
                        ),
                      )
                    else
                      Row(
                        mainAxisAlignment: MainAxisAlignment.end,
                        children: [
                          if (item.state == UploadItemState.stalled || item.state == UploadItemState.failed)
                            Tooltip(
                              message: item.ownerId == activeOwner ? '' : l.media_upload_retry_other_workspace,
                              child: TextButton(
                                key: ValueKey('upload-retry-${item.id}'),
                                onPressed: item.ownerId == activeOwner
                                    ? () => ref.read(uploadQueueProvider.notifier).retry(item.id)
                                    : null,
                                child: Text(l.action_retry),
                              ),
                            ),
                          TextButton(
                            key: ValueKey('upload-cancel-${item.id}'),
                            onPressed: () => ref.read(uploadQueueProvider.notifier).cancel(item.id),
                            child: Text(l.action_cancel),
                          ),
                        ],
                      ),
                  ],
                ),
              ),
            ),
          ),
      ],
    );
  }
}
