import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:postit/api/exports.dart';
import 'package:postit/l10n/gen/app_localizations.dart';
import 'package:postit/state/composer_state.dart';
import 'package:postit/state/media.dart';
import 'package:postit/state/publish_options.dart';
import 'package:postit/state/workspace.dart';
import 'package:postit/ui/compose/formats.dart';
import 'package:postit/ui/compose/text_measure.dart';
import 'package:postit/ui/theme/tokens.dart';
import 'package:postit/ui/widgets/auto_text.dart';
import 'package:postit/ui/widgets/platform_badge.dart';
import 'package:postit/ui/widgets/schema_form.dart';
import 'package:postit/ui/widgets/schema_parser.dart';
import 'package:postit/ui/widgets/text_counter.dart';

const _empty = TargetOverride(patch: {}, options: {});

/// One target's controls: the shared post or its own text, link, tags, and media subset, plus
/// the generic publish options its agent accepts. A direct target shows its own content
/// builder instead of the broadcast fields.
class TargetOverrideSection extends ConsumerStatefulWidget {
  const TargetOverrideSection({
    super.key,
    required this.account,
    required this.platform,
    required this.state,
    required this.onChanged,
    this.directContentBuilder,
  });

  final AccountDto account;
  final AgentDescriptor platform;
  final ComposerState state;
  final void Function(TargetOverride?) onChanged;
  final Widget Function(AccountDto)? directContentBuilder;

  @override
  ConsumerState<TargetOverrideSection> createState() => _TargetOverrideSectionState();
}

class _TargetOverrideSectionState extends ConsumerState<TargetOverrideSection> {
  late final TextEditingController _text;
  late final TextEditingController _link;
  final _tagInput = TextEditingController();

  String get _id => widget.account.id;

  TargetOverride? _own() => widget.state.overrides[_id];

  TargetOverride get _ownOrEmpty => _own() ?? _empty;

  String _effectiveText() {
    final own = _own();
    final value = own?.patch['text'];
    return value is String ? value : widget.state.base.text;
  }

  bool _removesLink() {
    final own = _own();
    return own != null && own.patch.containsKey('link') && own.patch['link'] == null && widget.state.base.link != null;
  }

  String _effectiveLink() {
    final own = _own();
    if (own != null && own.patch.containsKey('link')) {
      final value = own.patch['link'];
      return value is String ? value : '';
    }
    return widget.state.base.link ?? '';
  }

  List<String> _effectiveTags() {
    final own = _own();
    final raw = own?.patch['tags'];
    if (raw is List) return raw.cast<String>().toList();
    return [...widget.state.base.tags];
  }

  List<String> _effectiveMediaIds() {
    final own = _own();
    final raw = own?.patch['media'];
    if (raw is List) return raw.cast<String>().toList();
    return [for (final media in widget.state.base.media) media.mediaId];
  }

  @override
  void initState() {
    super.initState();
    _text = TextEditingController(text: _effectiveText());
    _link = TextEditingController(text: _effectiveLink());
  }

  @override
  void didUpdateWidget(covariant TargetOverrideSection oldWidget) {
    super.didUpdateWidget(oldWidget);
    final text = _effectiveText();
    if (text != _text.text) _text.text = text;
    final link = _effectiveLink();
    if (link != _link.text) _link.text = link;
  }

  @override
  void dispose() {
    _text.dispose();
    _link.dispose();
    _tagInput.dispose();
    super.dispose();
  }

  void _set(TargetOverride next) {
    if (next.patch.isEmpty && next.options.isEmpty) {
      widget.onChanged(null);
    } else {
      widget.onChanged(next);
    }
  }

  void _setPatch(Map<String, Object?> patch) {
    final own = _ownOrEmpty;
    _set(TargetOverride(patch: patch, options: {...own.options}));
  }

  void _setOptions(List<SchemaFieldSpec> fields, Map<String, Object?> values) {
    final own = _ownOrEmpty;
    final submitted = submittedValues(fields, values);
    final names = {for (final field in fields) field.name};
    final kept = {
      for (final entry in own.options.entries)
        if (!names.contains(entry.key)) entry.key: entry.value,
    };
    _set(TargetOverride(patch: {...own.patch}, options: {...kept, ...submitted}));
  }

  void _chooseMode(bool own) {
    final current = _ownOrEmpty;
    if (own) {
      _setPatch({
        ...current.patch,
        'text': widget.state.base.text,
        'tags': [...widget.state.base.tags],
        if (widget.state.base.link != null) 'link': widget.state.base.link,
      });
    } else {
      _set(TargetOverride(patch: {}, options: {...current.options}));
    }
  }

  void _addTags() {
    final tags = _effectiveTags();
    final lowered = tags.map((tag) => tag.toLowerCase()).toSet();
    for (final part in _tagInput.text.split(RegExp(r'[,\s]+'))) {
      final tag = part.replaceFirst(RegExp(r'^#+'), '').trim();
      if (tag.isEmpty) continue;
      if (lowered.add(tag.toLowerCase())) tags.add(tag);
    }
    _tagInput.clear();
    _setPatch({..._ownOrEmpty.patch, 'tags': tags});
  }

  void _removeTag(int index) {
    final tags = _effectiveTags()..removeAt(index);
    _setPatch({..._ownOrEmpty.patch, 'tags': tags});
  }

  void _toggleMedia(String mediaId, bool on) {
    final current = _effectiveMediaIds();
    final wanted = on ? {...current, mediaId} : current.where((id) => id != mediaId).toSet();
    final subset = [
      for (final media in widget.state.base.media)
        if (wanted.contains(media.mediaId)) media.mediaId,
    ];
    final patch = {..._ownOrEmpty.patch}..remove('media');
    if (subset.length != widget.state.base.media.length) patch['media'] = subset;
    _setPatch(patch);
  }

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final text = Theme.of(context).textTheme;
    final tokens = context.tokens;
    final editable = ref.watch(workspaceAccessProvider).atLeast(DelegatedLevel.edit);
    final own = _own();
    final ownOrEmpty = _ownOrEmpty;
    final hasOwn = own != null && own.patch.isNotEmpty;
    final mediaKinds = <MediaKind>[];
    final mediaNames = <String, String>{};
    final effectiveMedia = _effectiveMediaIds().toSet();
    for (final media in widget.state.base.media) {
      final item = ref.watch(mediaItemProvider(media.mediaId)).value;
      if (item != null) {
        mediaNames[media.mediaId] = item.originalFilename ?? media.mediaId;
        if (effectiveMedia.contains(media.mediaId)) {
          if (item.kind == MediaKindDto.image) mediaKinds.add(MediaKind.image);
          if (item.kind == MediaKindDto.video) mediaKinds.add(MediaKind.video);
        }
      } else {
        mediaNames[media.mediaId] = media.mediaId;
      }
    }
    final format = selectedFormat(effectiveFormats(widget.account, widget.platform), ownOrEmpty.options, mediaKinds);
    final schema = ref.watch(publishOptionsProvider(_id)).value;
    final fields = schema == null ? const <SchemaFieldSpec>[] : parseSchema(schema.additionalProperties);
    final isDirect = widget.platform.kind == AgentKind.direct;

    int? counterCount;
    if (format != null) {
      final effectiveLink = ownOrEmpty.patch.containsKey('link')
          ? ownOrEmpty.patch['link'] as String?
          : widget.state.base.link;
      final effectiveTags = _effectiveTags();
      final counted = countedText(
        text: ownOrEmpty.patch['text'] is String ? ownOrEmpty.patch['text']! as String : widget.state.base.text,
        link: effectiveLink,
        tags: effectiveTags,
        includesLinkAndTags: format.text.includesLinkAndTags ?? false,
      );
      counterCount = measureText(counted, format.text.measure);
    }

    return Column(
      key: ValueKey('target-section-$_id'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            PlatformBadge(platform: widget.platform, size: 20, showName: false),
            const SizedBox(width: 8),
            Expanded(child: AutoDirectionText(widget.account.displayName, style: text.titleMedium)),
          ],
        ),
        if (format != null)
          Padding(
            padding: const EdgeInsets.only(top: 2),
            child: Text(l.target_format_hint(format.id.toJson()), style: text.bodySmall),
          ),
        const SizedBox(height: 8),
        if (isDirect)
          widget.directContentBuilder?.call(widget.account) ?? Text(l.target_direct_placeholder, style: text.bodySmall)
        else ...[
          SegmentedButton<bool>(
            key: ValueKey('target-mode-$_id'),
            segments: [
              ButtonSegment(value: false, label: Text(l.target_shared)),
              ButtonSegment(value: true, label: Text(l.target_own)),
            ],
            selected: {hasOwn},
            onSelectionChanged: editable ? (selection) => _chooseMode(selection.first) : null,
          ),
          if (hasOwn) ...[
            const SizedBox(height: 12),
            TextField(
              key: ValueKey('target-text-$_id'),
              controller: _text,
              enabled: editable,
              minLines: 3,
              maxLines: 8,
              textDirection: contentDirection(_text.text),
              decoration: InputDecoration(labelText: l.composer_text_label),
              onChanged: editable ? (value) => _setPatch({..._ownOrEmpty.patch, 'text': value}) : null,
            ),
            if (format != null && counterCount != null)
              Padding(
                padding: const EdgeInsets.only(top: 4),
                child: Align(
                  alignment: AlignmentDirectional.centerEnd,
                  child: TextCounter(count: counterCount, max: format.text.max, label: l.composer_counter_label),
                ),
              ),
            const SizedBox(height: 8),
            CheckboxListTile(
              key: ValueKey('target-remove-link-$_id'),
              contentPadding: EdgeInsets.zero,
              controlAffinity: ListTileControlAffinity.leading,
              title: Text(l.target_remove_link),
              value: _removesLink(),
              onChanged: editable
                  ? (on) {
                      final patch = {..._ownOrEmpty.patch};
                      if (on ?? false) {
                        patch['link'] = null;
                      } else {
                        patch.remove('link');
                      }
                      _setPatch(patch);
                    }
                  : null,
            ),
            TextField(
              key: ValueKey('target-link-$_id'),
              controller: _link,
              enabled: editable && !_removesLink(),
              textDirection: TextDirection.ltr,
              decoration: InputDecoration(labelText: l.composer_link_label),
              onChanged: editable && !_removesLink()
                  ? (value) {
                      final patch = {..._ownOrEmpty.patch};
                      if (value.trim().isEmpty) {
                        patch.remove('link');
                      } else {
                        patch['link'] = value.trim();
                      }
                      _setPatch(patch);
                    }
                  : null,
            ),
            const SizedBox(height: 8),
            Text(l.composer_tags_label, style: text.labelMedium),
            const SizedBox(height: 4),
            if (_effectiveTags().isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(bottom: 6),
                child: Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    for (var i = 0; i < _effectiveTags().length; i++)
                      InputChip(
                        key: ValueKey('target-tag-$_id-${_effectiveTags()[i]}'),
                        label: AutoDirectionText('#${_effectiveTags()[i]}'),
                        deleteIcon: editable ? const Icon(LucideIcons.x, size: 16) : null,
                        onDeleted: editable ? () => _removeTag(i) : null,
                      ),
                  ],
                ),
              ),
            Row(
              children: [
                Expanded(
                  child: TextField(
                    key: ValueKey('target-tag-input-$_id'),
                    controller: _tagInput,
                    enabled: editable,
                    textDirection: contentDirection(_tagInput.text),
                    decoration: InputDecoration(labelText: l.composer_tags_label),
                    onChanged: (_) => setState(() {}),
                    onSubmitted: editable ? (_) => _addTags() : null,
                  ),
                ),
                if (editable)
                  IconButton(
                    key: ValueKey('target-add-tag-$_id'),
                    tooltip: l.composer_add_tag,
                    icon: const Icon(LucideIcons.plus, size: 20),
                    onPressed: _addTags,
                  ),
              ],
            ),
            if (widget.state.base.media.isNotEmpty) ...[
              const SizedBox(height: 8),
              Text(l.target_files, style: text.labelMedium),
              for (final media in widget.state.base.media)
                CheckboxListTile(
                  key: ValueKey('target-media-$_id-${media.mediaId}'),
                  contentPadding: EdgeInsets.zero,
                  controlAffinity: ListTileControlAffinity.leading,
                  title: AutoDirectionText(mediaNames[media.mediaId] ?? media.mediaId),
                  value: _effectiveMediaIds().contains(media.mediaId),
                  onChanged: editable ? (on) => _toggleMedia(media.mediaId, on ?? false) : null,
                ),
            ],
          ],
        ],
        if (fields.isNotEmpty) ...[
          const SizedBox(height: 12),
          Text(l.target_options_title, style: text.titleSmall),
          const SizedBox(height: 8),
          SchemaForm(
            fields: fields,
            values: {...ownOrEmpty.options},
            enabled: editable,
            onChanged: (values) => _setOptions(fields, values),
          ),
        ],
        const SizedBox(height: 8),
        Divider(color: tokens.line, height: 1),
      ],
    );
  }
}
