import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:postit/api/exports.dart';
import 'package:postit/data/http/api_error.dart';
import 'package:postit/data/http/etag.dart';
import 'package:postit/l10n/gen/app_localizations.dart';
import 'package:postit/state/campaigns.dart';
import 'package:postit/state/workspace.dart';
import 'package:postit/ui/errors/messages.dart';
import 'package:postit/ui/errors/show_error.dart';
import 'package:postit/ui/format.dart';
import 'package:postit/ui/theme/tokens.dart';
import 'package:postit/ui/widgets/auto_text.dart';
import 'package:postit/ui/widgets/color_swatch_picker.dart';
import 'package:postit/ui/widgets/confirm_dialog.dart';
import 'package:postit/ui/widgets/load_error.dart';
import 'package:postit/ui/widgets/status_badge.dart';

String _day(BuildContext context, String iso) =>
    formatDate(context, DateTime.parse('${iso}T00:00:00Z'), pattern: 'MMM d, y', zone: 'UTC');

String _rangeText(BuildContext context, CampaignDto campaign) {
  final l = AppLocalizations.of(context);
  final from = campaign.startsOn;
  final until = campaign.endsOn;
  if (from != null && until != null) return l.campaigns_dates(_day(context, from), _day(context, until));
  if (from != null) return l.campaigns_from(_day(context, from));
  if (until != null) return l.campaigns_until(_day(context, until));
  return l.campaigns_no_dates;
}

/// Campaigns group posts; anyone with access reads them, editing needs `edit`.
class CampaignsScreen extends ConsumerStatefulWidget {
  const CampaignsScreen({super.key});

  @override
  ConsumerState<CampaignsScreen> createState() => _CampaignsScreenState();
}

class _CampaignsScreenState extends ConsumerState<CampaignsScreen> {
  Future<void> _reload() async {
    ref.invalidate(allActiveCampaignsProvider);
    await ref.read(campaignsProvider.notifier).refresh();
  }

  Future<void> _openSheet([CampaignDto? campaign]) async {
    final changed = await showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (_) => _CampaignSheet(campaign: campaign),
    );
    if (changed == true && mounted) await _reload();
  }

  Future<void> _toggleArchive(CampaignDto campaign) async {
    try {
      await ref
          .read(campaignsRepositoryProvider)
          .patch(campaign.id, archived: PatchField<bool>.set(!campaign.archived));
      if (mounted) {
        await _reload();
      }
    } on Object catch (e) {
      if (mounted) showError(ScaffoldMessenger.of(context), e);
    }
  }

  Future<void> _delete(CampaignDto campaign) async {
    final l = AppLocalizations.of(context);
    final ok = await confirmAction(
      context,
      title: l.campaigns_delete_title,
      body: l.campaigns_delete_body,
      confirmText: l.action_delete,
    );
    if (!ok || !mounted) return;
    try {
      await ref.read(campaignsRepositoryProvider).delete(campaign.id);
      if (mounted) await _reload();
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
    final state = ref.watch(campaignsProvider);
    return Scaffold(
      appBar: AppBar(title: Text(l.campaigns_title)),
      body: switch (state) {
        AsyncError() => LoadError(state: state, onRetry: () => ref.invalidate(campaignsProvider)),
        AsyncData(:final value) => RefreshIndicator(
          onRefresh: _reload,
          child: ListView(
            physics: const AlwaysScrollableScrollPhysics(),
            padding: const EdgeInsets.all(16),
            children: [
              Text(l.campaigns_intro, style: text.bodySmall),
              const SizedBox(height: 8),
              SwitchListTile(
                key: const ValueKey('campaigns-show-archived'),
                contentPadding: EdgeInsets.zero,
                title: Text(l.campaigns_show_archived),
                value: value.includeArchived,
                onChanged: (on) => ref.read(campaignsProvider.notifier).setIncludeArchived(on),
              ),
              if (canEdit)
                Align(
                  alignment: AlignmentDirectional.centerStart,
                  child: FilledButton(
                    key: const ValueKey('campaigns-create'),
                    onPressed: () => _openSheet(),
                    child: Text(l.campaigns_create),
                  ),
                ),
              const SizedBox(height: 8),
              if (value.items.isEmpty)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 24),
                  child: Center(child: Text(l.campaigns_empty, style: text.bodySmall)),
                ),
              for (final campaign in value.items)
                Card(
                  key: ValueKey('campaign-card-${campaign.id}'),
                  margin: const EdgeInsets.only(bottom: 8),
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(12, 10, 8, 4),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Row(
                          children: [
                            if (campaignColor(campaign.color) case final color?) ...[
                              Container(
                                key: ValueKey('campaign-color-dot-${campaign.id}'),
                                width: 14,
                                height: 14,
                                decoration: BoxDecoration(color: color, shape: BoxShape.circle),
                              ),
                              const SizedBox(width: 8),
                            ],
                            Expanded(child: AutoDirectionText(campaign.name, style: text.titleMedium)),
                            if (campaign.archived)
                              StatusBadge(tone: PostitStatusTone.muted, label: l.campaigns_archived_badge),
                          ],
                        ),
                        const SizedBox(height: 4),
                        Text(_rangeText(context, campaign), style: text.bodySmall),
                        if (canEdit)
                          Wrap(
                            spacing: 4,
                            children: [
                              TextButton(
                                key: ValueKey('campaign-edit-${campaign.id}'),
                                onPressed: () => _openSheet(campaign),
                                child: Text(l.action_edit),
                              ),
                              TextButton(
                                key: ValueKey('campaign-archive-${campaign.id}'),
                                onPressed: () => _toggleArchive(campaign),
                                child: Text(campaign.archived ? l.campaigns_restore : l.campaigns_archive),
                              ),
                              TextButton(
                                key: ValueKey('campaign-delete-${campaign.id}'),
                                style: TextButton.styleFrom(foregroundColor: tokens.danger),
                                onPressed: () => _delete(campaign),
                                child: Text(l.action_delete),
                              ),
                            ],
                          ),
                      ],
                    ),
                  ),
                ),
            ],
          ),
        ),
        _ => const Center(child: CircularProgressIndicator()),
      },
    );
  }
}

class _CampaignSheet extends ConsumerStatefulWidget {
  const _CampaignSheet({this.campaign});
  final CampaignDto? campaign;

  @override
  ConsumerState<_CampaignSheet> createState() => _CampaignSheetState();
}

class _CampaignSheetState extends ConsumerState<_CampaignSheet> {
  late final TextEditingController _name;
  String? _starts;
  String? _ends;
  String? _color;
  bool _saving = false;
  String? _error;
  String? _endsError;

  @override
  void initState() {
    super.initState();
    final campaign = widget.campaign;
    _name = TextEditingController(text: campaign?.name ?? '');
    _starts = campaign?.startsOn;
    _ends = campaign?.endsOn;
    _color = campaign?.color;
  }

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  Future<String?> _pickDate(String? current, DateTime? initial) async {
    final first = DateTime(2020);
    final last = DateTime(2100, 12, 31);
    var shown = DateTime.tryParse(current ?? '') ?? initial ?? DateTime.now();
    if (shown.isBefore(first)) shown = first;
    if (shown.isAfter(last)) shown = last;
    final picked = await showDatePicker(context: context, initialDate: shown, firstDate: first, lastDate: last);
    if (picked == null) return null;
    return '${picked.year.toString().padLeft(4, '0')}-${picked.month.toString().padLeft(2, '0')}-${picked.day.toString().padLeft(2, '0')}';
  }

  PatchField<String> _diff(String? next, String? previous) {
    if (next == previous) return const PatchField<String>.keep();
    if (next == null) return const PatchField<String>.clear();
    return PatchField<String>.set(next);
  }

  Future<void> _save() async {
    final l = AppLocalizations.of(context);
    final repo = ref.read(campaignsRepositoryProvider);
    final name = _name.text.trim();
    if (name.isEmpty) return;
    setState(() {
      _saving = true;
      _error = null;
      _endsError = null;
    });
    try {
      final existing = widget.campaign;
      if (existing == null) {
        await repo.create(name: name, startsOn: _starts, endsOn: _ends, color: _color);
      } else {
        final namePatch = _diff(name, existing.name);
        final startsPatch = _diff(_starts, existing.startsOn);
        final endsPatch = _diff(_ends, existing.endsOn);
        final colorPatch = _diff(_color, existing.color);
        if (namePatch is PatchFieldKeep<String> &&
            startsPatch is PatchFieldKeep<String> &&
            endsPatch is PatchFieldKeep<String> &&
            colorPatch is PatchFieldKeep<String>) {
          if (mounted) Navigator.of(context).pop(true);
          return;
        }
        await repo.patch(existing.id, name: namePatch, startsOn: startsPatch, endsOn: endsPatch, color: colorPatch);
      }
      if (mounted) Navigator.of(context).pop(true);
    } on ApiError catch (e) {
      if (!mounted) return;
      setState(() {
        _saving = false;
        if (e.field == 'ends_on') {
          _endsError = l.campaigns_end_before_start;
        } else {
          _error = messageFor(context, e);
        }
      });
    } on Object catch (e) {
      if (!mounted) return;
      setState(() {
        _saving = false;
        _error = messageFor(context, e);
      });
    }
  }

  Widget _dateField({
    required String label,
    required String? value,
    required Key key,
    required Key clearKey,
    required VoidCallback onPick,
    required VoidCallback onClear,
    String? error,
    Key? errorKey,
  }) {
    final l = AppLocalizations.of(context);
    final text = Theme.of(context).textTheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(label, style: text.labelSmall),
        const SizedBox(height: 4),
        Wrap(
          crossAxisAlignment: WrapCrossAlignment.center,
          spacing: 4,
          children: [
            OutlinedButton(
              key: key,
              style: OutlinedButton.styleFrom(minimumSize: const Size(140, 48)),
              onPressed: onPick,
              child: Text(value == null ? '—' : _day(context, value)),
            ),
            if (value != null) TextButton(key: clearKey, onPressed: onClear, child: Text(l.campaigns_clear_date)),
          ],
        ),
        if (error != null)
          Padding(
            padding: const EdgeInsets.only(top: 4),
            child: Text(
              error,
              key: errorKey,
              style: text.bodySmall?.copyWith(color: context.tokens.danger),
            ),
          ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final text = Theme.of(context).textTheme;
    final tokens = context.tokens;
    return Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
      child: SafeArea(
        top: false,
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(20, 16, 20, 20),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                widget.campaign == null ? l.campaigns_dialog_create_title : l.campaigns_dialog_edit_title,
                style: text.headlineSmall,
              ),
              const SizedBox(height: 16),
              TextField(
                key: const ValueKey('campaign-name-field'),
                controller: _name,
                maxLength: 100,
                textDirection: contentDirection(_name.text),
                decoration: InputDecoration(labelText: l.campaigns_dialog_name),
                onChanged: (_) => setState(() {}),
              ),
              const SizedBox(height: 8),
              _dateField(
                label: l.campaigns_dialog_starts,
                value: _starts,
                key: const ValueKey('campaign-starts'),
                clearKey: const ValueKey('campaign-starts-clear'),
                onPick: () async {
                  final picked = await _pickDate(_starts, null);
                  if (picked != null && mounted) setState(() => _starts = picked);
                },
                onClear: () => setState(() => _starts = null),
              ),
              const SizedBox(height: 8),
              _dateField(
                label: l.campaigns_dialog_ends,
                value: _ends,
                key: const ValueKey('campaign-ends'),
                clearKey: const ValueKey('campaign-ends-clear'),
                onPick: () async {
                  final picked = await _pickDate(_ends, _starts == null ? null : DateTime.tryParse(_starts!));
                  if (picked != null && mounted) {
                    setState(() {
                      _ends = picked;
                      _endsError = null;
                    });
                  }
                },
                onClear: () => setState(() {
                  _ends = null;
                  _endsError = null;
                }),
                error: _endsError,
                errorKey: const ValueKey('campaign-ends-error'),
              ),
              const SizedBox(height: 12),
              Text(l.campaigns_dialog_color, style: text.labelSmall),
              const SizedBox(height: 4),
              ColorSwatchPicker(value: _color, onChanged: (value) => setState(() => _color = value)),
              if (_error case final error?)
                Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: Text(error, style: text.bodySmall?.copyWith(color: tokens.danger)),
                ),
              const SizedBox(height: 16),
              Row(
                mainAxisAlignment: MainAxisAlignment.end,
                children: [
                  TextButton(
                    key: const ValueKey('campaign-cancel'),
                    onPressed: _saving ? null : () => Navigator.of(context).pop(false),
                    child: Text(l.action_cancel),
                  ),
                  const SizedBox(width: 8),
                  FilledButton(
                    key: const ValueKey('campaign-save'),
                    onPressed: _saving || _name.text.trim().isEmpty ? null : _save,
                    child: Text(l.action_save),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}
