# D6a verification deferred

The maintainer deferred entry 4 of the [D6a verification checklist](2026-12-27-d6a-design-workspace-accounts-verification.md) on 2026-12-31,
because no Mac is available. It blocks no merge.

## 4. iOS sign-in and OAuth return

- **Item:** on an iOS device or simulator, sign in and return from the mock OAuth sign-in through the
  app's `oauth-done` link; the checklist appears and sign-in still works with no chooser.
- **Why an agent cannot do it:** it needs macOS with Xcode and an iOS device or simulator; the shared
  Dart listener and the iOS `Info.plist` flag are covered by tests and review only.
- **Trigger:** when a Mac with Xcode is available.
