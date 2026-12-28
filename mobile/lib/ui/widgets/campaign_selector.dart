import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:postit/api/exports.dart';
import 'package:postit/l10n/gen/app_localizations.dart';
import 'package:postit/state/campaigns.dart';
import 'package:postit/ui/widgets/auto_text.dart';

const _none = '__none__';

/// A dropdown over the workspace's active campaigns, plus the current archived campaign when it
/// is selected.
class CampaignSelector extends ConsumerWidget {
  const CampaignSelector({
    super.key,
    required this.value,
    required this.onChanged,
    this.allowNone = true,
    this.enabled = true,
  });

  final String? value;
  final ValueChanged<String?> onChanged;
  final bool allowNone;
  final bool enabled;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l = AppLocalizations.of(context);
    final active = ref.watch(allActiveCampaignsProvider).value ?? const <CampaignDto>[];
    final options = [...active];
    if (value != null && !options.any((c) => c.id == value)) {
      final extra = ref.watch(campaignByIdProvider(value!)).value;
      if (extra != null) options.add(extra);
    }
    final known = value == null || options.any((c) => c.id == value);
    final selected = known ? (value ?? (allowNone ? _none : null)) : (allowNone ? _none : null);
    return InputDecorator(
      decoration: InputDecoration(
        labelText: l.campaigns_select_label,
        contentPadding: const EdgeInsetsDirectional.fromSTEB(12, 4, 8, 4),
      ),
      child: DropdownButton<String>(
        key: const ValueKey('campaign-selector'),
        value: selected,
        isExpanded: true,
        underline: const SizedBox.shrink(),
        hint: Text(l.campaigns_select_label),
        items: [
          if (allowNone) DropdownMenuItem(value: _none, child: Text(l.campaigns_select_none)),
          for (final campaign in options)
            DropdownMenuItem(
              value: campaign.id,
              child: AutoDirectionText(campaign.name, style: Theme.of(context).textTheme.bodyMedium),
            ),
        ],
        onChanged: enabled
            ? (next) {
                if (next == null) return;
                onChanged(next == _none ? null : next);
              }
            : null,
      ),
    );
  }
}
