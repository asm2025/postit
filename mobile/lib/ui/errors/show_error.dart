import 'package:material_ui/material_ui.dart';
import 'package:postit/ui/errors/messages.dart';

/// Says briefly that an action failed, for actions with no place of their own to show an error.
/// Takes the messenger, not a page's context, so it still works after the page is gone.
void showError(ScaffoldMessengerState messenger, Object error) {
  if (!messenger.mounted) return;
  messenger
    ..hideCurrentSnackBar()
    ..showSnackBar(SnackBar(content: Text(messageFor(messenger.context, error))));
}
