import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:postit/l10n/gen/app_localizations.dart';
import 'package:postit/ui/errors/messages.dart';

/// A load that failed: what went wrong, and a button to try again, off while a new try runs.
class LoadError extends StatelessWidget {
  const LoadError({super.key, required this.state, required this.onRetry, this.message});

  /// The failed load; its error is what is shown.
  final AsyncValue<Object?> state;
  final VoidCallback onRetry;

  /// Shown instead of the error's own message.
  final String? message;

  @override
  Widget build(BuildContext context) => Center(
    child: Padding(
      padding: const EdgeInsets.all(24),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(message ?? messageFor(context, state.error!), textAlign: TextAlign.center),
          const SizedBox(height: 12),
          OutlinedButton(
            key: const ValueKey('load-error-retry'),
            onPressed: state.isLoading ? null : onRetry,
            child: Text(AppLocalizations.of(context).action_retry),
          ),
        ],
      ),
    ),
  );
}
