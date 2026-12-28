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

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final text = Theme.of(context).textTheme;
    final tokens = context.tokens;
    final copyText = snapshot.basePatch['text'] is String ? snapshot.basePatch['text']! as String : '';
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
            if (snapshot.basePatch.isNotEmpty) Text(l.composer_conflict_shared, style: text.bodySmall),
            for (final accountId in accountIds)
              Padding(
                padding: const EdgeInsets.only(top: 2),
                child: Text(l.composer_conflict_account(_accountName(accountId)), style: text.bodySmall),
              ),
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
