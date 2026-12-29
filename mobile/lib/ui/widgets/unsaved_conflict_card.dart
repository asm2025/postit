import 'package:flutter/services.dart' show Clipboard, ClipboardData;
import 'package:material_ui/material_ui.dart';
import 'package:postit/api/exports.dart';
import 'package:postit/l10n/gen/app_localizations.dart';
import 'package:postit/state/composer_state.dart';
import 'package:postit/ui/theme/tokens.dart';

/// Shows the unsaved work a reload kept (a conflict, or a draft kept across a forced workspace
/// switch), naming the shared post and any changed override accounts.
class UnsavedConflictCard extends StatelessWidget {
  const UnsavedConflictCard({
    super.key,
    required this.snapshot,
    required this.accounts,
    required this.onReapply,
    required this.onDismiss,
  });

  final UnsavedSnapshot snapshot;
  final List<AccountDto> accounts;
  final VoidCallback onReapply;
  final VoidCallback onDismiss;

  String _accountName(String id) {
    for (final account in accounts) {
      if (account.id == id) return account.displayName;
    }
    return id;
  }

  String _fieldLabels(BuildContext context, Iterable<String> keys) {
    final l = AppLocalizations.of(context);
    return [
      for (final key in keys)
        switch (key) {
          'text' => l.composer_text_label,
          'link' => l.composer_link_label,
          'tags' => l.composer_tags_label,
          'media' => l.composer_media_label,
          'campaign_id' => l.campaigns_select_label,
          'disclose_ai_generated' => l.composer_disclose_ai,
          'targets' => l.composer_targets_label,
          'options' => l.target_options_title,
          _ => key,
        },
    ].join(', ');
  }

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final text = Theme.of(context).textTheme;
    final tokens = context.tokens;
    final copied = <String>[];
    if (snapshot.basePatch['text'] case final String value when value.isNotEmpty) copied.add(value);
    for (final override in snapshot.overrides.values) {
      if (override.patch['text'] case final String value when value.isNotEmpty) copied.add(value);
    }
    final copyText = copied.join('\n\n');
    final accountIds = <String>{...snapshot.overrides.keys, ...snapshot.removed}.toList();
    return Card(
      key: const ValueKey('unsaved-conflict-card'),
      margin: const EdgeInsets.only(bottom: 12),
      color: tokens.accentSoft,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: BorderSide(color: tokens.accentLine),
      ),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 10, 12, 6),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(l.composer_conflict_title, style: text.titleSmall),
            const SizedBox(height: 4),
            if (snapshot.basePatch.isNotEmpty) ...[
              Text(l.composer_conflict_shared, style: text.bodySmall),
              Text(l.composer_conflict_fields(_fieldLabels(context, snapshot.basePatch.keys)), style: text.bodySmall),
            ],
            for (final accountId in accountIds) ...[
              Padding(
                padding: const EdgeInsets.only(top: 2),
                child: Text(l.composer_conflict_account(_accountName(accountId)), style: text.bodySmall),
              ),
              if (snapshot.overrides[accountId] case final override?)
                Text(
                  l.composer_conflict_fields(
                    _fieldLabels(context, [...override.patch.keys, if (override.options.isNotEmpty) 'options']),
                  ),
                  style: text.bodySmall,
                ),
            ],
            const SizedBox(height: 4),
            Wrap(
              spacing: 4,
              children: [
                TextButton(
                  key: const ValueKey('conflict-reapply'),
                  onPressed: onReapply,
                  child: Text(l.composer_conflict_reapply),
                ),
                TextButton(
                  key: const ValueKey('conflict-copy'),
                  onPressed: () => Clipboard.setData(ClipboardData(text: copyText)),
                  child: Text(l.composer_conflict_copy),
                ),
                TextButton(
                  key: const ValueKey('conflict-dismiss'),
                  onPressed: onDismiss,
                  child: Text(l.composer_conflict_dismiss),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
