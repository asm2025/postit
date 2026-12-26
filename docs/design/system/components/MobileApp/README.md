The Flutter app on Android and iOS: sign in, Home, and the publish confirmation.

**The consumer provides:** the same data as the web views, for the signed-in user's own features only. There are no admin screens on mobile.

- Titles use `heading-1`, list titles and buttons 15px, touch targets at least 48px (`pi-btn--lg`).
- Five tabs: Home, Calendar, New, Alerts, Profile. The active tab has an `ink` label and an `accent-strong` icon.
- Home leads with what is next, then what needs the user.
- Confirm a live publish in a bottom sheet that lists the accounts. Never publish from a single tap.
- Bundle Sora and JetBrains Mono as assets. Body text uses the system font (SF Pro on iOS, Roboto on Android).
