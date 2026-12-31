import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:material_ui/material_ui.dart';
import 'package:postit/api/exports.dart';
import 'package:postit/l10n/gen/app_localizations.dart';
import 'package:postit/state/composer.dart';
import 'package:postit/state/contacts.dart';
import 'package:postit/ui/errors/messages.dart';
import 'package:postit/ui/format.dart';
import 'package:postit/ui/theme/tokens.dart';
import 'package:postit/ui/widgets/auto_text.dart';
import 'package:postit/ui/widgets/code_point_limit_formatter.dart';
import 'package:postit/ui/widgets/violation_list.dart';

/// Who a direct target sends to: one or more of the workspace's contact lists, narrowed by tags if
/// wanted. The audience is the `options.lists` and `options.tags` keys of the target's override;
/// an empty audience key says nothing and is omitted.
class AudiencePicker extends ConsumerStatefulWidget {
  const AudiencePicker({
    super.key,
    this.composerToken,
    required this.selectedListIds,
    required this.tags,
    required this.editable,
    this.violations = const [],
    required this.onChanged,
  });

  /// The composer session whose save also commits a tag still in the input.
  final Object? composerToken;

  final List<String> selectedListIds;
  final List<String> tags;
  final bool editable;
  final List<Violation> violations;
  final void Function(List<String> lists, List<String> tags) onChanged;

  @override
  ConsumerState<AudiencePicker> createState() => _AudiencePickerState();
}

class _AudiencePickerState extends ConsumerState<AudiencePicker> {
  final _tagInput = TextEditingController();
  final _tagFocus = FocusNode();
  void Function()? _untrackDraft;

  /// Unknown lists the server was asked about again. Only these can be called deleted.
  final _checkedLists = <String>{};

  @override
  void initState() {
    super.initState();
    _tagFocus.addListener(_onTagFocusChanged);
    _trackDraft();
  }

  @override
  void didUpdateWidget(covariant AudiencePicker oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.composerToken != oldWidget.composerToken) _trackDraft();
  }

  void _trackDraft() {
    _untrackDraft?.call();
    final token = widget.composerToken;
    _untrackDraft = token == null
        ? null
        : ref
              .read(composerSessionProvider(token).notifier)
              .trackPendingInput(hasText: () => _tagInput.text.trim().isNotEmpty, commit: _commitDraft);
  }

  void _draftChanged() {
    final token = widget.composerToken;
    if (token != null) ref.read(composerSessionProvider(token).notifier).pendingInputChanged();
    if (mounted) setState(() {});
  }

  /// Loads the lists once more for selected ones they lack: a list made elsewhere, such as on the
  /// web, is newer than the lists loaded here.
  void _checkLists(Set<String> ids) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _checkedLists.containsAll(ids)) return;
      _checkedLists.addAll(ids);
      ref.invalidate(allContactListsProvider);
    });
  }

  @override
  void dispose() {
    _untrackDraft?.call();
    _tagFocus.removeListener(_onTagFocusChanged);
    _tagFocus.dispose();
    _tagInput.dispose();
    super.dispose();
  }

  void _toggleList(String id, bool on) {
    final next = on
        ? (widget.selectedListIds.contains(id) ? [...widget.selectedListIds] : [...widget.selectedListIds, id])
        : [
            for (final list in widget.selectedListIds)
              if (list != id) list,
          ];
    widget.onChanged(next, [...widget.tags]);
  }

  /// Commits [rawTags] as contact tags: trimmed, kept verbatim (`#` and spaces included), deduped
  /// case-insensitively.
  void _commitTags(Iterable<String> rawTags) {
    final tags = [...widget.tags];
    final lowered = tags.map((tag) => tag.toLowerCase()).toSet();
    var added = false;
    for (final raw in rawTags) {
      final tag = raw.trim();
      if (tag.isEmpty) continue;
      if (lowered.add(tag.toLowerCase())) {
        tags.add(tag);
        added = true;
      }
    }
    if (added) widget.onChanged([...widget.selectedListIds], tags);
  }

  void _commitDraft() {
    final text = _tagInput.text;
    if (text.trim().isNotEmpty) _commitTags([text]);
    _tagInput.clear();
    _draftChanged();
  }

  void _onTagChanged(String value) {
    final parts = value.split(',');
    if (parts.length > 1) {
      final rest = parts.removeLast();
      _commitTags(parts);
      _tagInput.value = TextEditingValue(
        text: rest,
        selection: TextSelection.collapsed(offset: rest.length),
      );
    }
    _draftChanged();
  }

  void _onTagFocusChanged() {
    if (!_tagFocus.hasFocus) _commitDraft();
  }

  void _removeTag(int index) {
    final tags = [...widget.tags]..removeAt(index);
    widget.onChanged([...widget.selectedListIds], tags);
  }

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final text = Theme.of(context).textTheme;
    final tokens = context.tokens;
    final lists = ref.watch(allContactListsProvider);
    final known = {for (final list in lists.value ?? const <ContactListDto>[]) list.id};
    final unknown = {
      for (final id in widget.selectedListIds)
        if (!known.contains(id)) id,
    };
    // Only a settled answer to a second look can say a list is gone.
    final settled = !lists.isLoading && !lists.hasError;
    if (settled && !_checkedLists.containsAll(unknown)) _checkLists(unknown);
    final deleted = settled ? unknown.intersection(_checkedLists) : const <String>{};
    final problems = [
      for (final violation in widget.violations)
        if (violation.path == 'options.lists' || violation.path == 'options.tags') violation,
    ];

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(l.audience_title, style: text.titleSmall),
        const SizedBox(height: 4),
        Semantics(
          label: '${l.audience_lists} ${l.audience_required}',
          child: ExcludeSemantics(
            child: Wrap(
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                Text(l.audience_lists, style: text.labelMedium),
                Text(' *', style: text.labelMedium?.copyWith(color: tokens.danger)),
              ],
            ),
          ),
        ),
        const SizedBox(height: 2),
        Text(l.audience_lists_help, style: text.bodySmall),
        const SizedBox(height: 4),
        for (final id in deleted)
          CheckboxListTile(
            key: ValueKey('audience-list-$id'),
            contentPadding: EdgeInsets.zero,
            controlAffinity: ListTileControlAffinity.leading,
            value: true,
            onChanged: widget.editable ? (_) => _toggleList(id, false) : null,
            title: Text(l.audience_deleted_list),
            subtitle: Text(l.audience_deleted_list_help, style: text.bodySmall?.copyWith(color: tokens.danger)),
          ),
        if (lists.hasError && (lists.value == null || unknown.isNotEmpty)) ...[
          Text(messageFor(context, lists.error!), style: text.bodySmall?.copyWith(color: tokens.danger)),
          Align(
            alignment: AlignmentDirectional.centerStart,
            child: TextButton(
              key: const ValueKey('audience-lists-retry'),
              onPressed: lists.isLoading ? null : () => ref.invalidate(allContactListsProvider),
              child: Text(l.action_retry),
            ),
          ),
        ],
        if (lists.value case final items?)
          if (items.isEmpty)
            Align(
              alignment: AlignmentDirectional.centerStart,
              child: widget.editable
                  ? OutlinedButton(
                      key: const ValueKey('audience-create-list'),
                      style: OutlinedButton.styleFrom(minimumSize: const Size(0, 48)),
                      onPressed: () => context.go('/profile/contacts/lists'),
                      child: Text(l.audience_no_lists),
                    )
                  : Text(l.audience_no_lists_read_only, style: text.bodySmall),
            )
          else
            Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                for (final list in items)
                  CheckboxListTile(
                    key: ValueKey('audience-list-${list.id}'),
                    contentPadding: EdgeInsets.zero,
                    controlAffinity: ListTileControlAffinity.leading,
                    value: widget.selectedListIds.contains(list.id),
                    onChanged: widget.editable ? (on) => _toggleList(list.id, on ?? false) : null,
                    title: AutoDirectionText(list.name),
                    subtitle: Text(l.audience_members(list.members, formatNumber(context, list.members))),
                  ),
              ],
            ),
        const SizedBox(height: 12),
        Text(l.audience_tags, style: text.labelMedium),
        const SizedBox(height: 4),
        if (widget.tags.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(bottom: 6),
            child: Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (var i = 0; i < widget.tags.length; i++)
                  InputChip(
                    key: ValueKey('audience-tag-${widget.tags[i]}'),
                    label: AutoDirectionText(widget.tags[i]),
                    deleteIcon: widget.editable ? const Icon(LucideIcons.x, size: 16) : null,
                    deleteButtonTooltipMessage: l.audience_remove_tag(isolate(widget.tags[i])),
                    onDeleted: widget.editable ? () => _removeTag(i) : null,
                  ),
              ],
            ),
          ),
        Row(
          children: [
            Expanded(
              child: TextField(
                key: const ValueKey('audience-tag-input'),
                controller: _tagInput,
                focusNode: _tagFocus,
                enabled: widget.editable,
                textDirection: contentDirection(_tagInput.text),
                inputFormatters: [CodePointLimitFormatter(contactSearchMaxChars, perTag: true)],
                decoration: InputDecoration(hintText: l.audience_add_tag),
                onChanged: widget.editable ? _onTagChanged : null,
                onSubmitted: widget.editable ? (_) => _commitDraft() : null,
              ),
            ),
            if (widget.editable)
              IconButton(
                key: const ValueKey('audience-add-tag'),
                tooltip: l.audience_add_tag,
                icon: const Icon(LucideIcons.plus, size: 20),
                onPressed: _commitDraft,
              ),
          ],
        ),
        const SizedBox(height: 4),
        Text(l.audience_tags_help, style: text.bodySmall),
        if (problems.isNotEmpty) ...[
          const SizedBox(height: 8),
          ViolationList(violations: problems, accounts: const [], platforms: const []),
        ],
      ],
    );
  }
}
