# D6d verification deferred

The iOS check that needs a Mac, deferred on 2026-12-31 because no Mac is available. It blocks no merge; CI's `cli-macos` job compiles the iOS code.

## 1. iOS notifications and background polling

- **Item:** on an iPhone or simulator, the notification permission prompt appears once after setup; background fetch (`BGAppRefreshTask`) polls the unread count and shows a notification, with the phone locked too and after the app is relaunched; tapping it opens Alerts; a user signed in before the update stays signed in.
- **Why an agent cannot do it:** it needs macOS with Xcode and an iOS device or simulator; the Dart listener, `BGAppRefreshTask` identifier, `first_unlock` keychain accessibility, and workmanager registration are covered by tests and review only.
- **Trigger:** when a Mac with Xcode is available.
