import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:postit/l10n/gen/app_localizations.dart';
import 'package:postit/state/ai.dart';
import 'package:postit/ui/widgets/load_error.dart';

/// The shared gate for every `/profile/ai*` screen: a spinner while the preset catalog loads, a
/// retry on any other failure, the unavailable message on a server without AI (`404`), and the
/// screen once AI is known to be available.
class AiGate extends ConsumerWidget {
  const AiGate({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final presets = ref.watch(aiPresetsProvider);
    if (presets case AsyncData(:final value)) {
      return value == null ? const _Unavailable() : child;
    }
    if (presets is AsyncError) {
      return LoadError(state: presets, onRetry: () => ref.invalidate(aiPresetsProvider));
    }
    return const Center(child: CircularProgressIndicator());
  }
}

class _Unavailable extends StatelessWidget {
  const _Unavailable();

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(l.ai_not_available, textAlign: TextAlign.center),
            const SizedBox(height: 12),
            OutlinedButton(onPressed: () => context.go('/home'), child: Text(l.ai_home)),
          ],
        ),
      ),
    );
  }
}
