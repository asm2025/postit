import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:postit/api/exports.dart' show MeDto;
import 'package:postit/data/auth/session_manager.dart';
import 'package:postit/data/deep_links/oauth_return_listener.dart';
import 'package:postit/data/push/notification_tap_listener.dart';
import 'package:postit/l10n/gen/app_localizations.dart';
import 'package:postit/state/locale.dart';
import 'package:postit/state/media_uploads.dart';
import 'package:postit/state/open_composer.dart';
import 'package:postit/state/providers.dart';
import 'package:postit/state/push.dart';
import 'package:postit/state/theme.dart';
import 'package:postit/state/workspace.dart';
import 'package:postit/ui/router.dart';
import 'package:postit/ui/theme/app_theme.dart';

class PostitApp extends ConsumerWidget {
  const PostitApp({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    // Keeps the upload queue alive in every tab, so an upload goes on and a workspace switch
    // stops it whichever tab is showing.
    ref.listen(uploadQueueProvider, (_, _) {});
    // Keeps push registration and polling running for the signed-in user.
    ref.listen(pushControllerProvider, (_, _) {});
    // The notification permission is asked once, the first time the shell shows after setup.
    if (ref.watch(notificationPromptReadyProvider)) {
      unawaited(ref.read(notificationPermissionProvider.notifier).askOnce());
    }
    // After sign-in the saved language wins over the device's.
    ref.listen(sessionStateProvider.select((s) => s.status), (previous, status) {
      if (status == SessionStatus.signedIn) ref.read(localeProvider.notifier).syncFromServer();
      if (previous == SessionStatus.signedIn && status != SessionStatus.signedIn) {
        ref.read(activeWorkspaceOwnerIdProvider.notifier).resetToOwn();
        ref.read(openComposerProvider).forget();
        ref.read(workspaceNoticeProvider.notifier).dismiss();
        // A forced sign-out still stops polling, unregisters UnifiedPush, and clears local push
        // state; a sign-out asked for already did this while its token was valid.
        unawaited(ref.read(pushControllerProvider.notifier).deregisterAndStop(deleteRemote: false));
        final session = ref.read(sessionStateProvider);
        if (session.notice == null) {
          unawaited(ref.read(uploadQueueProvider.notifier).clearAll());
        } else {
          ref.read(uploadQueueProvider.notifier).stallAll();
        }
      }
    });
    void restoreUploads(MeDto? me) {
      if (me != null) unawaited(ref.read(uploadQueueProvider.notifier).restore(me.id));
    }

    ref.listen(meProvider, (previous, next) => restoreUploads(next.value));
    final currentMe = ref.read(meProvider).value;
    if (currentMe != null) {
      Future.microtask(() {
        if (context.mounted) restoreUploads(ref.read(meProvider).value);
      });
    }
    return NotificationTapListener(
      child: OAuthReturnListener(
        links: ref.watch(oauthLinksProvider),
        child: MaterialApp.router(
          title: 'postit',
          // Screens without an AppBar still need an overlay matching the active app theme.
          builder: (context, child) => AnnotatedRegion<SystemUiOverlayStyle>(
            value: Theme.of(context).brightness == Brightness.dark
                ? SystemUiOverlayStyle.light
                : SystemUiOverlayStyle.dark,
            child: child!,
          ),
          debugShowCheckedModeBanner: false,
          theme: buildTheme(Brightness.light),
          darkTheme: buildTheme(Brightness.dark),
          themeMode: ref.watch(themeModeProvider),
          themeAnimationDuration: Duration.zero,
          locale: ref.watch(localeProvider).flutterLocale,
          supportedLocales: AppLocalizations.supportedLocales,
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          routerConfig: ref.watch(routerProvider),
        ),
      ),
    );
  }
}
