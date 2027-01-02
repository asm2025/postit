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
- **Partial check 2026-12-28.** Built the development debug APK and installed it on a temporary Pixel_API_35 emulator. Android reported exactly one activity for each link. `postit-dev://oauth-done` resolved to postit's MainActivity and `postit-dev://auth/callback` to AppAuth's RedirectUriReceiverActivity. All 396 Flutter tests passed. Intent resolution alone does not establish that the connected account opens on the checklist.

- **Blocked 2026-12-28.** Chrome returned directly to the signed-in admin dashboard without a chooser. From Home → Accounts and Profile → Accounts, the app showed “Can't reach postit. Check your connection and try again.” Retry gave the same result. The API logged successful platform and notification requests but no matching Android `GET /api/v1/accounts`. Connect was inaccessible, so both normal and cold-start mock OAuth returns remain open. Profile → Sign out returned to Sign in to postit.

- **Resolved 2026-12-28 on Pixel_API_35.** Rebuilt the development debug APK with the provider-container fix and ran the three real-provider regression tests successfully. Android found exactly one handler per link. Sign-in returned from Chrome to the admin dashboard. Approving Mock OAuth opened “Choose the accounts to connect” with `@oauth` checked in the same process (3525). Canceled that pending connection and started a fresh one. With Chrome on the approval page, force-stopped postit and verified the process was gone. Approve launched a new process (8130) and opened the same checklist in the admin's own workspace without another sign-in. Neither flow showed a chooser. Both OAuth callbacks returned HTTP 303 and both checklist fetches returned 200. Confirm connected one account, left Active as Mock OAuth in development. Profile → Sign out returned to Sign in to postit.

## 2. First-launch server screen and switching hosts

- **Item:** on a fresh install, the server screen appears once; switch to a second host and back. The app
  must reload that server's sign-in configuration, sign out when the host changes, and return to the
  server screen only when the stored choice is cleared.
- **Why an agent cannot do it:** it needs a second deployed host and a clean install; tests cover the
  probe, sign-out, and preference paths against fakes.
- **Trigger:** when a second host exists (plan 03 G1 at the latest).
- **Partial check 2026-12-28.** After clearing postit's app data in the disposable emulator, the first launch showed Choose your server with `https://postit.local:44310`. Continue reached Sign in to postit, and Sign in opened the development Login V2 page in a Chrome custom tab. No second deployment was available.

- **Relaunch passed 2026-12-28.** After signing out, force-stopping postit and launching it again, Sign in to postit appeared directly. The server choice survived the restart.

## 3. Walk every D6a screen in light and dark, on a phone and wide

- **Item:** look at every D6a screen (server screen, shell tabs, Home, Alerts, Profile, Preferences,
  Delegations, Accounts, account detail, writing style, target groups, Connect, credentials guide and
  checklist, DNS check, CSV import, and the sign-in and status screens) in light and dark on a phone and
  at 600px or wider. Check text contrast, touch targets, overflow, and right-to-left mirroring of the
  layout.
- **Why an agent cannot do it:** it needs a person to judge the visual result on a real device or
  emulator at both widths and in both themes; the widget tests check behavior and keys, not appearance.
- **Trigger:** before merging D6a.

- **Partial check 2026-12-28.** Sampled the light and dark layouts at about 411 and 640 logical pixels wide on Pixel_API_35. Profile fit in both themes at both widths. The bottom tabs changed to a side rail at the wide size. Also inspected the server and sign-in flow, Home, Alerts, Preferences and the list screens. The emulator reported several Android service timeouts during startup, including one app timeout. The clean launch eventually completed.
- **Finding.** Target groups and Delegations → Granted showed the same connection error as Accounts. Delegations → Received showed the empty state and the API logged HTTP 200. The failing routes all take the workspace branch of `ActAsInterceptor`, which reads the active owner even in the user's own workspace. Check that read first when debugging. The cause is unconfirmed. Recheck the blocked account screens, the full width and theme matrix, contrast, touch targets and RTL after the list issue is resolved.
- **Finding fixed in code 2026-12-28, device recheck open.** The cause was a provider cycle. `apiDioProvider` read the active workspace through its own `ref`, while the active workspace listens to the workspace list, which loads through that same client. Riverpod refused the read, the request was never sent, and the app showed the failure as a connection error. The handling of `forbidden` and `delegation_invalid` answers failed the same way. The callbacks now go through the provider container, and `mobile/test/state/api_dio_graph_test.dart` covers all three cases without overriding the workspace or `/me` providers. Items 1 and 3 can now be rechecked on a device with a build that has this fix.

- **Flutter layout check 2026-12-28.** Temporary widget fixtures exercised the five tabs, Preferences, Delegations, Target groups, Accounts, account detail with DNS and writing style, CSV import, Connect, the credentials guide and the checklist. Inspected 112 renders across 360 and 640 logical pixels, light and dark themes and both text directions. The rail and tabs, checklist actions and form controls mirrored. No layout exceptions or Flutter Android tap-target warnings. Separate fixtures covered the server, sign-in and status screens. These checks used test data and forced directionality because the app ships English only.
- **Contrast finding.** Flutter measured 3.68:1 for white text on light-theme pink primary buttons, including Connect and New group. The theme colors `#FFFFFF` and `#DF528A` confirm the result below the design system's 4.5:1 minimum. Flutter also flagged small rendered labels including Name in postit and DKIM selector. The nominal muted text and ground colors measure 4.55:1 in light and 7.63:1 in dark, so the small-label warnings need visual review.

- **Device recheck 2026-12-28.** The provider-cycle failure is resolved. Accounts, Target groups and Delegations → Granted all loaded and returned HTTP 200, as did Received, account detail and writing style. Checked the server, startup, sign-in, Home, Alerts, Profile, Preferences, Delegations, Accounts, Target groups, Connect, Telegram guide, mock checklist, account detail, writing style and CSV picker/import screen on the rebuilt APK. Sampled light and dark at about 411 and 640 logical pixels. The full combinations above were tested in Flutter. DNS, unavailable and pending states and forced RTL still need on-device review. No credentials were submitted to external platforms and no CSV was imported. Android services timed out during boot. The successful disposable Pixel session needed a host route to `10.0.2.2` on its Wi-Fi interface.
- **Visual finding, still open.** Connect an account displays two copies of each platform icon on the Pixel at both widths. In `connect_platform_screen.dart`, the tile's leading widget draws the icon and its title draws the icon again with the platform name. Review this and the contrast finding before closing item 3.
- **Visual finding fixed in code 2026-12-28, device recheck open.** Each Connect tile now draws the icon once, with the name as its title, and a screen reader hears the name once. `mobile/test/ui/screens/connect_credentials_test.dart` covers it.
- **Contrast finding needs no change.** White on light `accent` at 3.7:1 is a known exception in `docs/design/system/README.md`, kept from the email templates, and `mobile/test/ui/theme/contrast_test.dart` holds it there. The buttons meet its conditions: 15px labels at weight 600. The small-label warnings still need the visual review noted above.
- **Follow-up device verification 2026-12-28 on `Pixel_API_35` (rebuilt APK from `cfdf2c3a`, 400/400 Flutter tests passing).**
  - **Connect single-icon fix passed** in light and dark at both phone (~411 dp) and wide (`640 dp`, side rail): every platform card shows exactly one icon, no overflow, clean text and buttons.
  - **DNS check passed** in light and dark at both phone and wide: connected a temporary local SMTP account (`DNS Check Test`, `localhost:25`, encryption None) through the app, ran **Check my domain**, and inspected the rendered **SPF** (`Missing`), **DKIM** (`Not checked`), and **DMARC** (`Missing`) cards. Disconnected in the app and deleted the temporary `disconnected` row from Postgres (back to the original 8 active accounts).
  - **Small-label contrast review:** muted monospace labels (`Name in postit` on light phone; `DKIM selector (optional)` and writing-style labels in light and dark, phone and wide) are visually legible with no clipping.
  - **Pending and Unavailable screens passed** by temporarily toggling `admin@postit.com`'s Postgres status (leaving Zitadel untouched): `PendingScreen` (**Waiting for approval**) verified in light and dark, phone and wide; `UnavailableScreen` (**Account unavailable**) verified in dark phone, dark wide, and light wide (light phone timed out on splash before transitioning to dark; `StatusLayout` itself is verified in light phone via `PendingScreen`). Restored `admin@postit.com` to `active` and verified.
  - **Forced RTL (`debug.force_rtl 1`):** Flutter's English-only `MaterialApp` stayed LTR on `Home`, as expected because only `en` is shipped. Reset `debug.force_rtl`, density, size, and night mode afterwards.
  - **Minor visual notes observed (not fixed here):** status bar icons on light **Home** were white-on-light right after returning from Login V2 (and on reload), though dark on **Accounts**, **Connect**, and **Pending**; `"https://"` wrapped onto its own line on **Profile**'s Server card.

- **Device recheck 2026-12-31.** On the rebuilt development APK at about 411 dp in light mode, Target groups and Delegations → Granted loaded their empty states without a connection error. Home had dark status icons. The Profile server card still wrapped the address after `https://`, with the full host and port visible on the second line.

- **Partial Android recheck 2027-01-02 (`432efbdd`).** The isolated Android 15 test app rendered Home, Profile, Accounts, account detail with Writing style, Connect and Delegations at 390 × 820 in light LTR and forced RTL. Connect showed one icon. At 640 × 820 in light RTL the rail was on the right, and the account and CSV import screens fit. In forced RTL the English greeting put the name before the greeting. Check again with translated copy when available. The sample server returned 404 for Alerts, Preferences and the first Target groups run, so those captures cover only error states.
- **Still open.** The graphics thread crashed during dark mode. The software-rendered retry stopped on an Android focus timeout, and a standalone relaunch stayed on the splash screen. The full device walkthrough and switching between two deployed servers remain open. The separate Flutter widget checks passed, including server selection, status screens and credentials.

## 4. iOS sign-in and OAuth return

**Deferred 2026-12-31** at the maintainer's request, because no Mac is available. The
[check](2026-12-27-d6a-design-workspace-accounts-verification-deferred.md) is in the deferred file.
