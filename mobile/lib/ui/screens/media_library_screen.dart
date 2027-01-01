import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:postit/api/exports.dart';
import 'package:postit/l10n/gen/app_localizations.dart';
import 'package:postit/state/media.dart';
import 'package:postit/state/media_uploads.dart';
import 'package:postit/state/workspace.dart';
import 'package:postit/ui/errors/messages.dart';
import 'package:postit/ui/errors/show_error.dart';
import 'package:postit/ui/format.dart';
import 'package:postit/ui/theme/tokens.dart';
import 'package:postit/ui/widgets/auto_text.dart';
import 'package:postit/ui/widgets/confirm_dialog.dart';
import 'package:postit/ui/widgets/load_error.dart';
import 'package:postit/ui/widgets/media_picker_sheet.dart';
import 'package:postit/ui/widgets/media_thumb.dart';
import 'package:postit/ui/widgets/upload_progress_list.dart';

/// The workspace media library: cleaning notice, storage usage, upload queue, and a grid.
class MediaLibraryScreen extends ConsumerStatefulWidget {
  const MediaLibraryScreen({super.key});

  @override
  ConsumerState<MediaLibraryScreen> createState() => _MediaLibraryScreenState();
}

class _MediaLibraryScreenState extends ConsumerState<MediaLibraryScreen> {
  final _scroll = ScrollController();

  @override
  void initState() {
    super.initState();
    _scroll.addListener(_onScroll);
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  void _onScroll() {
    if (!_scroll.hasClients) return;
    if (_scroll.position.pixels >= _scroll.position.maxScrollExtent - 200) {
      ref.read(mediaListProvider.notifier).loadMore();
    }
  }

  Future<void> _refresh() async {
    ref.invalidate(mediaUsageProvider);
    await ref.read(mediaListProvider.notifier).refresh();
  }

  Future<void> _deleteOrphan(MediaDto media) async {
    final l = AppLocalizations.of(context);
    final ok = await confirmAction(
      context,
      title: l.media_delete_title,
      body: l.media_delete_body,
      confirmText: l.action_delete,
    );
    if (!ok || !mounted) return;
    try {
      await ref.read(mediaRepositoryProvider).delete(media.id);
      ref.invalidate(mediaListProvider);
      ref.invalidate(mediaUsageProvider);
    } on Object catch (e) {
      if (mounted) showError(ScaffoldMessenger.of(context), e);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final text = Theme.of(context).textTheme;
    final tokens = context.tokens;
    final access = ref.watch(workspaceAccessProvider);
    final canEdit = access.atLeast(DelegatedLevel.edit);
    final list = ref.watch(mediaListProvider);
    final usage = ref.watch(mediaUsageProvider).value;
    final queue = ref.watch(uploadQueueProvider);

    return Scaffold(
      appBar: AppBar(title: Text(l.media_title)),
      body: LayoutBuilder(
        builder: (context, constraints) {
          final columns = constraints.maxWidth >= 600 ? 4 : 2;
          return RefreshIndicator(
            onRefresh: _refresh,
            child: CustomScrollView(
              controller: _scroll,
              physics: const AlwaysScrollableScrollPhysics(),
              slivers: [
                SliverPadding(
                  padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
                  sliver: SliverToBoxAdapter(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        DecoratedBox(
                          key: const ValueKey('media-cleaning-notice'),
                          decoration: BoxDecoration(
                            color: tokens.surface,
                            borderRadius: BorderRadius.circular(8),
                            border: Border.all(color: tokens.line),
                          ),
                          child: Padding(
                            padding: const EdgeInsets.all(12),
                            child: Row(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Icon(LucideIcons.shieldCheck, size: 20, color: tokens.inkMuted),
                                const SizedBox(width: 8),
                                Expanded(child: Text(l.media_cleaning_notice, style: text.bodySmall)),
                              ],
                            ),
                          ),
                        ),
                        if (usage != null) ...[
                          const SizedBox(height: 12),
                          Row(children: [Expanded(child: quotaText(context, usage, text))]),
                          const SizedBox(height: 4),
                          LinearProgressIndicator(
                            value: usage.quotaBytes == 0
                                ? 0
                                : (usage.usedBytes / usage.quotaBytes).clamp(0, 1).toDouble(),
                          ),
                        ],
                        if (canEdit) ...[
                          const SizedBox(height: 12),
                          Align(
                            alignment: AlignmentDirectional.centerStart,
                            child: FilledButton.icon(
                              key: const ValueKey('media-upload'),
                              onPressed: () => showMediaUploadMenu(context),
                              icon: const Icon(LucideIcons.upload, size: 20),
                              label: Text(l.media_upload),
                            ),
                          ),
                        ],
                        if (queue.isNotEmpty) ...[const SizedBox(height: 12), UploadProgressList(items: queue)],
                        const SizedBox(height: 12),
                      ],
                    ),
                  ),
                ),
                switch (list) {
                  AsyncError() => SliverFillRemaining(
                    hasScrollBody: false,
                    child: LoadError(state: list, onRetry: () => ref.invalidate(mediaListProvider)),
                  ),
                  AsyncLoading() when (list.value?.items.isEmpty ?? true) => const SliverFillRemaining(
                    hasScrollBody: false,
                    child: Center(child: CircularProgressIndicator()),
                  ),
                  AsyncData(:final value) => SliverPadding(
                    padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
                    sliver: value.items.isEmpty
                        ? SliverToBoxAdapter(
                            child: Padding(
                              padding: const EdgeInsets.symmetric(vertical: 32),
                              child: Center(child: Text(l.media_empty, style: text.bodySmall)),
                            ),
                          )
                        : SliverGrid(
                            gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                              crossAxisCount: columns,
                              crossAxisSpacing: 12,
                              mainAxisSpacing: 12,
                              childAspectRatio: 0.62,
                            ),
                            delegate: SliverChildBuilderDelegate((context, index) {
                              final media = value.items[index];
                              final inQueue = queue.any((item) => item.sessionId == media.id);
                              final orphan = media.status == MediaStatusDto.uploading && !inQueue;
                              if (orphan) {
                                return Column(
                                  key: ValueKey('media-tile-${media.id}'),
                                  crossAxisAlignment: CrossAxisAlignment.stretch,
                                  children: [
                                    MediaThumb(media: media),
                                    if (canEdit)
                                      TextButton(
                                        key: ValueKey('media-delete-orphan-${media.id}'),
                                        onPressed: () => _deleteOrphan(media),
                                        child: Text(l.action_delete),
                                      ),
                                  ],
                                );
                              }
                              return MediaThumb(
                                key: ValueKey('media-tile-${media.id}'),
                                media: media,
                                onTap: () => showModalBottomSheet<void>(
                                  context: context,
                                  isScrollControlled: true,
                                  useSafeArea: true,
                                  builder: (_) => _MediaDetailSheet(media: media),
                                ),
                              );
                            }, childCount: value.items.length),
                          ),
                  ),
                  _ => const SliverToBoxAdapter(child: SizedBox.shrink()),
                },
                if (list.value case final data? when data.items.length < data.total)
                  const SliverToBoxAdapter(
                    child: Padding(
                      padding: EdgeInsets.all(16),
                      child: Center(child: CircularProgressIndicator()),
                    ),
                  ),
              ],
            ),
          );
        },
      ),
    );
  }

  Widget quotaText(BuildContext context, MediaUsageDto usage, TextTheme text) {
    final l = AppLocalizations.of(context);
    if (usage.quotaBytes == 0) {
      return Wrap(
        spacing: 8,
        children: [
          Text(formatBytes(usage.usedBytes), style: text.labelSmall),
          Text(l.media_usage_unlimited, style: text.labelSmall),
        ],
      );
    }
    return Text(l.media_usage_of(formatBytes(usage.usedBytes), formatBytes(usage.quotaBytes)), style: text.labelSmall);
  }
}

class _MediaDetailSheet extends ConsumerStatefulWidget {
  const _MediaDetailSheet({required this.media});
  final MediaDto media;

  @override
  ConsumerState<_MediaDetailSheet> createState() => _MediaDetailSheetState();
}

class _MediaDetailSheetState extends ConsumerState<_MediaDetailSheet> {
  String? _error;
  bool _busy = false;

  Future<void> _delete() async {
    final l = AppLocalizations.of(context);
    final ok = await confirmAction(
      context,
      title: l.media_delete_title,
      body: l.media_delete_body,
      confirmText: l.action_delete,
    );
    if (!ok || !mounted) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await ref.read(mediaRepositoryProvider).delete(widget.media.id);
      ref.invalidate(mediaListProvider);
      ref.invalidate(mediaUsageProvider);
      if (mounted) Navigator.of(context).pop();
    } on Object catch (e) {
      if (mounted) {
        setState(() {
          _busy = false;
          _error = messageFor(context, e);
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final text = Theme.of(context).textTheme;
    final tokens = context.tokens;
    final access = ref.watch(workspaceAccessProvider);
    final canEdit = access.atLeast(DelegatedLevel.edit);
    final media = widget.media;
    final kind = switch (media.kind) {
      MediaKindDto.image => l.media_kind_image,
      MediaKindDto.video => l.media_kind_video,
      _ => l.media_kind_other,
    };
    final filename = media.originalFilename;
    Widget fact(String label, Widget value) => Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(width: 110, child: Text(label, style: text.bodySmall)),
          Expanded(child: value),
        ],
      ),
    );
    return SafeArea(
      top: false,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(20, 16, 20, 20),
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(l.media_detail_title, style: text.headlineSmall),
              const SizedBox(height: 12),
              fact(l.media_fact_kind, Text(kind, style: text.bodyMedium)),
              fact(l.media_fact_size, Text(formatBytes(media.bytes), style: text.bodyMedium)),
              if (media.width != null && media.height != null)
                fact(
                  l.media_fact_dimensions,
                  Text(l.media_dimensions('${media.width}', '${media.height}'), style: text.bodyMedium),
                ),
              if (media.durationMs != null)
                fact(l.media_fact_duration, Text(mediaDuration(media.durationMs!), style: text.bodyMedium)),
              if (filename != null && filename.isNotEmpty)
                fact(l.media_fact_filename, AutoDirectionText(filename, style: text.bodyMedium)),
              fact(l.media_fact_created, Text(formatDate(context, media.createdAt), style: text.bodyMedium)),
              if (_error case final error?) ...[
                const SizedBox(height: 8),
                Text(
                  error,
                  key: const ValueKey('media-detail-error'),
                  style: text.bodySmall?.copyWith(color: tokens.danger),
                ),
              ],
              if (canEdit) ...[
                const SizedBox(height: 12),
                OutlinedButton(
                  key: const ValueKey('media-detail-delete'),
                  style: OutlinedButton.styleFrom(foregroundColor: tokens.danger),
                  onPressed: _busy ? null : _delete,
                  child: Text(l.action_delete),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}
