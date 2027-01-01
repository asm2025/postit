# D6d verification (human checks)

Human checks for `docs/plans/2026-12-31-d6d-calendar-push-tests.md`. An agent cannot run these because they need an Android device or emulator, the development compose stack, a real UnifiedPush distributor, and a person judging layout, gestures, and notifications.

- [ ] **Calendar views, time zone, drag-reschedule, and access on a device/emulator.** Walk Agenda (30-day "Show more"), Month, Week, and Work week (with hidden-posts banner and "Show full week") in light and dark on a phone and at >= 600px, LTR and RTL, with a non-UTC saved time zone; verify long-press drag-reschedule and Move to… (including rollback on conflict), starting a post from a future slot, and read-only enforcement for `view`, `edit`, and limited `publish` delegates.
  - Why an agent cannot do it: needs a device or emulator, a running development stack, signed-in users with the five access levels, and visual/gesture judgment.
  - Trigger: before merging D6d.

- [ ] **Real UnifiedPush delivery on Android.** Carries the D6 trigger from `docs/plans/2026-11-27-consolidated-verification.md`, "Real push services and UnifiedPush distributors": install a UnifiedPush distributor such as ntfy on an Android device/emulator (including LAN with `push.allow_private_endpoints` if self-hosted), sign in, verify endpoint registration, trigger a notification, confirm the RFC 8291 decrypted local notification appears with the postit icon in each of three states (app open, app swiped away from recents, and process ended with `adb shell am kill`) and tapping it opens the target job or account (switching workspace when delegated), confirm sign-out and server switch delete the endpoint, and confirm `410` cleanup. Mark the Android UnifiedPush half of the consolidated verification entry resolved when done.
  - Why an agent cannot do it: needs a real UnifiedPush distributor, a reachable push server, and hands-on notification taps on a device.
  - Trigger: before merging D6d (or at G1 if no distributor test host is at hand).

- [ ] **Android without a distributor.** On Android with no distributor installed, confirm the one-time ntfy hint appears once on Alerts and stays gone after "Got it", and confirm the WorkManager periodic poll fires a local notification when unread count rises; leave the app in the background past several polls and an access-token expiry, reopen it, and confirm the user is still signed in; refuse the notification permission and confirm the Alerts card.
  - Why an agent cannot do it: needs a real Android device past real WorkManager intervals and an actual notification permission prompt.
  - Trigger: before merging D6d.

- [ ] **Dev-stack integration test.** Run `flutter test integration_test/d6_publishing_test.dart --flavor development --dart-define-from-file=config/development.json` against the dev compose stack (`./compose.ps1 up` + `cargo dev`) on an Android emulator, exercising owner and `publish` delegate flows end to end.
  - Why an agent cannot do it: needs a running development compose stack, a clean dev database, browser sign-ins to Zitadel, and an Android emulator.
  - Trigger: before merging D6d.
