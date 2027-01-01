import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:postit/api/exports.dart';
import 'package:postit/l10n/gen/app_localizations.dart';
import 'package:postit/state/media.dart';
import 'package:postit/state/media_uploads.dart';
import 'package:postit/state/workspace.dart';
import 'package:postit/ui/widgets/load_error.dart';
import 'package:postit/ui/widgets/media_thumb.dart';

/// The four ways to add media. Hidden below `edit` access.
Future<void> showMediaUploadMenu(BuildContext context) => showModalBottomSheet<void>(
  context: context,
  builder: (sheetContext) => Consumer(
    builder: (context, ref, _) {
      final l = AppLocalizations.of(context);
      Future<void> run(Future<void> Function() action) async {
        Navigator.of(sheetContext).pop();
        await action();
      }

      return SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              key: const ValueKey('media-upload-camera-photo'),
              leading: const Icon(LucideIcons.camera, size: 20),
              title: Text(l.media_upload_camera_photo),
              onTap: () => run(ref.read(uploadQueueProvider.notifier).pickCameraPhoto),
            ),
            ListTile(
              key: const ValueKey('media-upload-camera-video'),
              leading: const Icon(LucideIcons.video, size: 20),
              title: Text(l.media_upload_camera_video),
              onTap: () => run(ref.read(uploadQueueProvider.notifier).pickCameraVideo),
            ),
            ListTile(
              key: const ValueKey('media-upload-gallery'),
              leading: const Icon(LucideIcons.images, size: 20),
              title: Text(l.media_upload_gallery),
              onTap: () => run(ref.read(uploadQueueProvider.notifier).pickGallery),
            ),
            ListTile(
              key: const ValueKey('media-upload-file'),
              leading: const Icon(LucideIcons.fileUp, size: 20),
              title: Text(l.media_upload_file),
              onTap: () => run(ref.read(uploadQueueProvider.notifier).pickFiles),
            ),
          ],
        ),
      );
    },
  ),
);

/// Picks ready media from the workspace library. Returns the chosen IDs in selection order,
/// or null when dismissed.
Future<List<String>?> showMediaPickerSheet(
  BuildContext context, {
  required List<String> selected,
  List<MediaKindDto>? kinds,
}) => showModalBottomSheet<List<String>>(
  context: context,
  isScrollControlled: true,
  useSafeArea: true,
  builder: (_) => _MediaPickerSheet(selected: selected, kinds: kinds),
);

class _MediaPickerSheet extends ConsumerStatefulWidget {
  const _MediaPickerSheet({required this.selected, this.kinds});
  final List<String> selected;
  final List<MediaKindDto>? kinds;

  @override
  ConsumerState<_MediaPickerSheet> createState() => _MediaPickerSheetState();
}

class _MediaPickerSheetState extends ConsumerState<_MediaPickerSheet> {
  late final List<String> _selected = [...widget.selected];

  void _toggle(String id) {
    setState(() {
      if (!_selected.remove(id)) _selected.add(id);
    });
  }

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final text = Theme.of(context).textTheme;
    final access = ref.watch(workspaceAccessProvider);
    final canEdit = access.atLeast(DelegatedLevel.edit);
    final list = ref.watch(mediaListProvider);
    final items = list.value?.items ?? const <MediaDto>[];
    final visible = [
      for (final media in items)
        if (media.status == MediaStatusDto.ready && (widget.kinds == null || widget.kinds!.contains(media.kind))) media,
    ];
    return SafeArea(
      top: false,
      child: ConstrainedBox(
        constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(context).height * 0.85),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Expanded(child: Text(l.media_picker_title, style: text.headlineSmall)),
                  if (canEdit)
                    TextButton.icon(
                      key: const ValueKey('media-picker-upload'),
                      onPressed: () => showMediaUploadMenu(context),
                      icon: const Icon(LucideIcons.upload, size: 20),
                      label: Text(l.media_upload),
                    ),
                  FilledButton(
                    key: const ValueKey('media-picker-done'),
                    onPressed: () => Navigator.of(context).pop(List<String>.unmodifiable(_selected)),
                    child: Text(l.media_picker_done),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              Flexible(
                child: switch (list) {
                  AsyncError() => LoadError(state: list, onRetry: () => ref.invalidate(mediaListProvider)),
                  AsyncLoading() when items.isEmpty => const Center(child: CircularProgressIndicator()),
                  _ when visible.isEmpty => Center(
                    child: Text(l.media_empty, style: text.bodySmall, textAlign: TextAlign.center),
                  ),
                  _ => LayoutBuilder(
                    builder: (context, constraints) {
                      final columns = constraints.maxWidth >= 600 ? 4 : 2;
                      final width = (constraints.maxWidth - 12 * (columns - 1)) / columns;
                      final label = text.bodySmall!;
                      final line = MediaQuery.textScalerOf(context).scale(label.fontSize!) * label.height!;
                      return GridView.builder(
                        shrinkWrap: true,
                        gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                          crossAxisCount: columns,
                          crossAxisSpacing: 12,
                          mainAxisSpacing: 12,
                          // Square thumbnail, filename gap and two lines even at larger text sizes.
                          mainAxisExtent: width + 4 + 2 * line.ceil(),
                        ),
                        itemCount: visible.length,
                        itemBuilder: (context, index) {
                          final media = visible[index];
                          return MediaThumb(
                            key: ValueKey('media-pick-${media.id}'),
                            media: media,
                            selected: _selected.contains(media.id),
                            onTap: () => _toggle(media.id),
                          );
                        },
                      );
                    },
                  ),
                },
              ),
            ],
          ),
        ),
      ),
    );
  }
}
