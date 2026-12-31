import 'dart:async';

import 'package:material_ui/material_ui.dart';

/// Completes once the page [context] belongs to is on screen, at once when it already is. Tabs stay
/// mounted while another one is open, so work that ends late must wait here before it navigates or
/// asks something. Never completes when the page goes away first; check `mounted` afterward.
Future<void> untilShown(BuildContext context) {
  final shown = TickerMode.getValuesNotifier(context);
  if (shown.value.enabled) return Future<void>.value();
  final done = Completer<void>();
  void check() {
    if (!shown.value.enabled) return;
    shown.removeListener(check);
    done.complete();
  }

  shown.addListener(check);
  return done.future;
}
