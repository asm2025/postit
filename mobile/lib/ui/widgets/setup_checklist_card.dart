import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:postit/api/exports.dart';
import 'package:postit/l10n/gen/app_localizations.dart';
import 'package:postit/state/setup.dart';
import 'package:postit/state/user_preferences.dart';
import 'package:postit/state/workspace.dart';
import 'package:postit/ui/errors/messages.dart';
import 'package:postit/ui/theme/tokens.dart';

String _itemLabel(AppLocalizations l, SetupStepId id) => switch (id) {
  SetupStepId.language => l.setup_checklist_language,
  SetupStepId.brand => l.setup_checklist_brand,
  SetupStepId.account => l.setup_checklist_account,
  SetupStepId.ai => l.setup_checklist_ai,
};

/// The first-run items still open, for the owner's own workspace. Hidden when all are done, when
/// dismissed, and while anything it needs is loading or failed; Home stays usable either way.
/// It checks the access and preferences first and watches [setupDataProvider] only when the card
/// can show, so a delegated workspace or a dismissed checklist loads no brand or AI data.
class SetupChecklistCard extends ConsumerStatefulWidget {
  const SetupChecklistCard({super.key});

  @override
  ConsumerState<SetupChecklistCard> createState() => _SetupChecklistCardState();
}

class _SetupChecklistCardState extends ConsumerState<SetupChecklistCard> {
  bool _saving = false;
  String? _error;

  /// Hides the card and drops a stale Dismiss error so it never returns with the card.
  Widget _hidden() {
    if (_error != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _error != null) setState(() => _error = null);
      });
    }
    return const SizedBox.shrink();
  }

  Future<void> _dismiss() async {
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      await ref.read(userPreferencesProvider.notifier).dismissChecklist();
      if (mounted) {
        setState(() {
          _saving = false;
          _error = null;
        });
      }
    } on Object catch (e) {
      if (!mounted) return;
      setState(() {
        _saving = false;
        _error = messageFor(context, e);
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final access = ref.watch(workspaceAccessProvider);
    if (!access.own) return _hidden();
    final prefs = ref.watch(userPreferencesProvider);
    if (prefs is! AsyncData<PreferencesDto> || prefs.value.checklistDismissed) {
      return _hidden();
    }
    final data = ref.watch(setupDataProvider);
    if (data is! AsyncData<SetupData>) return _hidden();
    final open = [
      for (final item in data.value.items)
        if (!item.done) item,
    ];
    if (open.isEmpty) return _hidden();

    final l = AppLocalizations.of(context);
    final text = Theme.of(context).textTheme;
    final tokens = context.tokens;
    final chevron = Directionality.of(context) == TextDirection.rtl
        ? LucideIcons.chevronLeft
        : LucideIcons.chevronRight;
    return Padding(
      padding: const EdgeInsets.only(bottom: 16),
      child: Card(
        key: const ValueKey('setup-checklist'),
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(l.setup_checklist_title, style: text.titleMedium),
              const SizedBox(height: 4),
              for (final item in open)
                ListTile(
                  key: ValueKey('setup-checklist-${item.id.name}'),
                  contentPadding: EdgeInsets.zero,
                  leading: Icon(LucideIcons.circle, size: 20, color: tokens.inkMuted),
                  title: Text(_itemLabel(l, item.id)),
                  trailing: Icon(chevron, size: 20),
                  onTap: () => context.go(item.route),
                ),
              if (_error case final error?) ...[
                const SizedBox(height: 8),
                Text(
                  error,
                  key: const ValueKey('setup-checklist-error'),
                  style: text.bodySmall?.copyWith(color: tokens.danger),
                ),
              ],
              const SizedBox(height: 8),
              Align(
                alignment: AlignmentDirectional.centerStart,
                child: OutlinedButton(
                  key: const ValueKey('setup-checklist-dismiss'),
                  onPressed: _saving ? null : _dismiss,
                  child: Text(l.setup_checklist_dismiss),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
