# D6a verification (human checks)

Checks only a person can do, because they need a real Android or iOS device or emulator, a browser, and a
person to judge the screens. Each entry says why an agent cannot do it and when it is due.

## 1. Android OAuth connect and return, including a cold start

- **Item:** on an Android device or emulator, with the development stack up and the app installed
  (`flutter run --flavor development --dart-define-from-file=config/development.json`), connect the mock
  OAuth account and return to the checklist, once normally and once after force-stopping the app while the
  browser is open; sign in and out still work, with no app chooser. The `oauth-done` link must reach the
  app directly, the `auth/callback` link must reach the sign-in flow directly, and the returned connection
  must land on the checklist in your own workspace even after the cold start.
- **Why an agent cannot do it:** it needs an Android device or emulator, a browser, and Android's real
  intent routing and process death; the widget tests fake the deep-link stream and never exercise the
  merged manifest or the browser handoff.
- **Trigger:** before merging D6a.

## 2. First-launch server screen and switching hosts

- **Item:** on a fresh install, the server screen appears once; switch to a second host and back. The app
  must reload that server's sign-in configuration, sign out when the host changes, and return to the
  server screen only when the stored choice is cleared.
- **Why an agent cannot do it:** it needs a second deployed host and a clean install; tests cover the
  probe, sign-out, and preference paths against fakes.
- **Trigger:** when a second host exists (plan 03 G1 at the latest).

## 3. Walk every D6a screen in light and dark, on a phone and wide

- **Item:** look at every D6a screen (server screen, shell tabs, Home, Alerts, Profile, Preferences,
  Delegations, Accounts, account detail, writing style, target groups, Connect, credentials guide and
  checklist, DNS check, CSV import, and the sign-in and status screens) in light and dark on a phone and
  at 600px or wider. Check text contrast, touch targets, overflow, and right-to-left mirroring of the
  layout.
- **Why an agent cannot do it:** it needs a person to judge the visual result on a real device or
  emulator at both widths and in both themes; the widget tests check behavior and keys, not appearance.
- **Trigger:** before merging D6a.

## 4. iOS sign-in and OAuth return

- **Item:** on an iOS device or simulator, sign in and return from the mock OAuth sign-in through the
  app's `oauth-done` link; the checklist appears and sign-in still works with no chooser.
- **Why an agent cannot do it:** it needs macOS with Xcode and an iOS device or simulator; the shared
  Dart listener and the iOS `Info.plist` flag are covered by tests and review only.
- **Trigger:** when a Mac is available, D6d at the latest.
