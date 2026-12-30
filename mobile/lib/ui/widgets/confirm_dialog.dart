import 'package:material_ui/material_ui.dart';
import 'package:postit/l10n/gen/app_localizations.dart';
import 'package:postit/ui/theme/tokens.dart';

/// Asks before a destructive action. Returns true only when confirmed.
Future<bool> confirmAction(
  BuildContext context, {
  required String title,
  required String body,
  required String confirmText,
  bool destructive = true,
}) async {
  final result = await showDialog<bool>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: Text(title),
      content: Text(body),
      actions: [
        TextButton(
          key: const ValueKey('dialog-cancel'),
          onPressed: () => Navigator.of(ctx).pop(false),
          child: Text(AppLocalizations.of(ctx).action_cancel),
        ),
        FilledButton(
          key: const ValueKey('dialog-confirm'),
          style: destructive ? FilledButton.styleFrom(backgroundColor: ctx.tokens.danger) : null,
          onPressed: () => Navigator.of(ctx).pop(true),
          child: Text(confirmText),
        ),
      ],
    ),
  );
  return result ?? false;
}
