import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:postit/l10n/gen/app_localizations.dart';
import 'package:postit/state/open_composer.dart';
import 'package:postit/state/workspace.dart';
import 'package:postit/ui/widgets/confirm_dialog.dart';

/// Whether leaving the open composer may go on: true when nothing is dirty or the user
/// confirms losing the unsaved changes.
Future<bool> confirmLeaveComposer(BuildContext context, WidgetRef ref) async {
  if (!ref.read(openComposerProvider).isDirty) return true;
  final l = AppLocalizations.of(context);
  return confirmAction(
    context,
    title: l.composer_discard_title,
    body: l.composer_discard_body,
    confirmText: l.composer_discard_confirm,
  );
}

String? _postIdOf(String location) {
  final path = Uri.parse(location).path;
  if (path == '/compose/new') return null;
  if (path.startsWith('/compose/')) return path.substring('/compose/'.length);
  return null;
}

bool _isComposerLocation(String location) {
  final path = Uri.parse(location).path;
  return path == '/compose/new' || path.startsWith('/compose/');
}

/// Opens a composer route from anywhere: asks first when the open composer is dirty, unless
/// that same post (or a new post) is already open in the New tab, in which case it only shows
/// it. The only place that navigates to `/compose/...` outside the composer itself.
Future<void> openComposerAt(BuildContext context, WidgetRef ref, String location) async {
  if (_isComposerLocation(location) && ref.read(openComposerProvider).showsPost(_postIdOf(location))) {
    context.go(location);
    return;
  }
  if (!await confirmLeaveComposer(context, ref)) return;
  if (!context.mounted) return;
  ref.read(openComposerProvider).forget();
  context.go(location);
}

/// Switches workspace after guarding unsaved composer work. The caller chose to discard when
/// asked, so the open composer and its kept draft are forgotten before the switch.
Future<void> switchWorkspace(BuildContext context, WidgetRef ref, String? ownerId, {String? location}) async {
  if (!await confirmLeaveComposer(context, ref)) return;
  if (!context.mounted) return;
  ref.read(openComposerProvider).forget();
  if (location != null) ref.read(workspaceSwitchTargetProvider).location = location;
  ref.read(activeWorkspaceOwnerIdProvider.notifier).switchTo(ownerId);
}
