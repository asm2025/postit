# D6 Mobile publishing UI: design

Plan 03 phase D6. Source of truth: `docs/contracts/03. publishing roadmap.md` (Phase D6, the REST surface, "Key flows", "Media", "Notifications and push", "Localization", "Formats and validation"), `docs/contracts/01. vision and architecture.md` (delegation levels, the whole-object rule, engineering standards), and `docs/design/system/` (`README.md`, `tokens.json`, `components/MobileApp/README.md`, `components/MobileApp/preview.html`). This document records how D6 is cut into slices, the decisions every slice shares, the phase-start dependency and client evaluations, and the calls made where the plans leave room. It does not repeat the plans; read those sections first.

Decisions the maintainer confirmed in conversation are marked **(decided)**. Everything else the plans do not state is marked **(call)** and is open to change in review.

## Intent

The backend and web app for R1 are built: REST surface (D3), publishing engine and push (D1), drafter (D2), contacts and email agent (C1, C2), Telegram (C3), Slack and Discord (C4), Bluesky and Mastodon (C5), media (B4), delegation (B6), OAuth (B7), web publishing UI (D4), and web calendar (D5). The Flutter app (`mobile/`) today has only P11's shell: sign-in, Home, Profile, and admin Users, using P7.1 tokens and fonts and a three-tab bar.

D6 turns the mobile shell into the R1 phone app (Android first, iOS from the same code): pick a server, sign in, switch workspaces, connect accounts, upload media from the camera or gallery, write or AI-draft posts, schedule and publish them with explicit confirmation, manage contacts and plain-text email campaigns, reschedule from the calendar, and receive alerts through UnifiedPush or the polling fallback.

**D6 itself changes no backend code.** The calendar redesign (`docs/specs/2026-12-28-calendar-redesign-design.md`) lands before D6a and adds `week_starts_on`, `work_days`, and `device_timezone` to the preferences and makes `timezone` nullable, with the Dart client regenerated; D6 uses them. Every route, DTO, `AgentDescriptor.guide`, `ReturnToAllowlist` (`postit-dev://oauth-done`, `postit-qa://oauth-done`, and `postit://oauth-done` in `backend/crates/oauth/src/return_to.rs`), push VAPID and endpoint route, and `CalendarItemDto.etag` already exists in `backend/`.

## Goals

The D6 bullet list in plan 03, in full, delivered in four slices **(decided)**, matching the D4 pattern (one umbrella spec, one implementation plan per slice written when that slice starts):

| Slice | Contents | Done when |
|---|---|---|
| **D6a Design system, server picker, workspace, notifications, and accounts** | Design-system migration (`tokens.json`, Sora + system sans + JetBrains Mono, `lucide_icons_flutter`, `StatusBadge`, 5-tab `ShellScreen`, Users moved under Profile); D0 open items (device preferred locale list, unknown `StatusDto` and `AccountStatusDto` labels); server picker on first launch / Sign-in / Profile; workspace switcher, `ActAsInterceptor`, `Access` gating; delegations (Granted/Received, raw-map tri-state PATCH); preferences (language, IANA time zone, first day of the week, work days, notification switches); Alerts tab (notifications bell/badge, polled unread count, deep links); platforms catalog + `agentText` + generic `SchemaForm`; Accounts (credentials with guide, OAuth via `app_links` deep-link return, discovery checklist, pending connections, detail, writing style, email DNS check with catalog, target groups, CSV import via `AccountsClient.import2`) | a user picks a server, signs in, switches workspaces, manages delegations, preferences, and alerts, connects accounts by credentials, mock OAuth, and CSV import, and sees only what their delegation level and account limit allow |
| **D6b Media, composer, publish, queue, and history** | `MediaTransferClient` (hand-written streaming Dio client over bearer routes for chunked resumable upload and authenticated media bytes); camera and gallery (`image_picker`, JPEG on iOS) + `file_picker`; media library grid, storage usage, delete blocked on `media_in_use`, privacy cleaning notice; brand profile; campaigns CRUD + filters; drafts list and composer (controlled mode: base text with auto direction, media + alt text, link, tags, target picker, per-target overrides, generic options `SchemaForm`, live counter porting core `TextMeasure` & `post_text`, server validation, `ViolationList` with suggested fixes and `image_will_shrink` notices, opaque `ETag`/`If-Match` with `412` conflict reload); publish bottom sheet (now or scheduled in user's zone with DST handling, native-schedule indicator, dry-run toggle, explicit confirmation, `consent_text`, `smaller_copies`, already-published warning); queue, history, and job detail (adaptive 5s–30s polling, delivery rows with state/parking/`resumes_at`/`tries`/`last_error.message`/remote link/direct-send progress, cancel/reschedule/retry/resolve/agree-smaller-copies); Home "Up next" and "Needs you" lists | a user uploads media (resuming after a simulated disconnect), composes a post, dry-runs it, schedules it, and sees it published on the mock agent as owner and as a `publish` delegate |
| **D6c AI drafting, contacts, email targets, and first-run setup** | `aiAvailableProvider` from `GET /ai/presets` (hides AI UI on `404`); AI providers CRUD (hosted presets first, local when available, custom and opencode paste, memory-only API keys cleared on submit, test, on-demand model list, default toggle), generation history (owner only), `store_ai_prompts` in Preferences; composer AI bottom sheet and random mode (`generation_id`, replace confirmation, "Undo AI draft", repair notes); contacts and lists (view, search `q`, filter, add, edit; lists and membership; suppressions view + remove `bounced` for owner; no CSV import/export); email targets on mobile (plain-text body editor mapped to a single-block `EmailDocument`, or read-only preview of a web-authored `EmailDocument` via `POST /accounts/{id}/email-preview`, audience picker, "Send test email" for owner); first-run setup flow (skippable steps, `setup_completed: true`) and Home checklist (`checklist_dismissed: true`) | a user drafts posts with an AI provider, manages contacts, previews or sends a plain-text email campaign, and completes first-run setup |
| **D6d Calendar, push notifications, polling fallback, and integration tests** | Calendar tab (Agenda default in 30-day chunks under the 62-day cap with "Show more", plus Month, Week, and Work week views using `table_calendar` + custom lists in preference time zone via `timezone`, starting on the user's first day of the week; Work week leaves out the days that are not work days and says how many posts they hold; campaign filter; long-press drag-reschedule and "Move to..." sheet using `CalendarItemDto.etag`, rollback on `409`/`412`, disabled below `publish` or for limited delegates; ignores unknown kinds); Android UnifiedPush (`unifiedpush`, VAPID registration via `GET /push/vapid-public-key` and `POST /me/push-endpoints`, deregister on sign-out / server switch, RFC 8291 decryption, `flutter_local_notifications`, tap deep-link via `GET /notifications/{id}`); polling fallback (`workmanager`, 15-min Android minimum, iOS BGAppRefreshTask, `GET /notifications/unread-count` with ETag, one-time ntfy hint on Android without a distributor); composer golden tests in LTR and RTL; integration test against the dev compose stack with the mock agent (owner + `publish` delegate); D6 verification checklist | D6 exit criteria hold on Android (mock agent, own and delegated) and iOS builds cleanly with the polling fallback |

One plan per slice in `docs/plans/`. This spec covers all four; `docs/plans/2026-12-27-d6a-design-workspace-accounts.md` is the first. D6c is split into three plans: `2026-12-29-d6c1-ai-drafting.md`, then `2026-12-29-d6c2-contacts-email.md` and `2026-12-29-d6c3-first-run-setup.md` in either order.

## Non-goals

- Email block editor (web-only per plan 03 D6).
- Contact CSV import and export (web-only per plan 03 D6).
- Admin screens other than Users, which P11 already built (web-only per plan 03 D6).
- Recurrence editing (E1), inbox and replies (E2), analytics (E3), and media fitting (E4). `fit` and `trim` suggested fixes stay hints until E4.
- APNs or FCM push. Android uses UnifiedPush with the WorkManager polling fallback; iOS uses the polling fallback only.
- Languages other than English. Every string stays in `mobile/lib/l10n/app_en.arb`, and every layout uses directional insets, alignments, and `AutoDirectionText` so a right-to-left language mirrors without layout edits.
- Backend changes.

## Anti-goals

- **Platform-specific code in the app.** No `if (platform == 'telegram')`, no bundled platform logos, no hand-written per-platform forms. Icons, colors, forms, guides, formats, and limits come from `GET /platforms`. A static guard test (`mobile/test/ui/no_platform_ids_test.dart`, mirroring `web/src/features/noPlatformIds.test.ts`) fails when a file under `mobile/lib/` names a platform ID literal.
- **A second validation path.** The live counter informs using the format's `TextMeasure` and `post_text`; the server decides validity.
- **Single-tap live publishing.** Every live publish, retry needing acknowledgment, or destructive action confirms explicitly (a bottom sheet listing the accounts and time for live publishing, matching `docs/design/system/components/MobileApp/README.md`).
- **Secrets on disk or in URLs.** Tokens stay in `SecureSessionStore` only. `connect_id` lives in memory only (never `SharedPreferences`, logs, crash reports, or router paths). AI API keys live in local widget state only and are cleared on submit. Account credentials are sent once and never persisted or logged; the copy `file_picker` makes of an accounts CSV in the app cache is deleted as soon as it is read.
- **Editing generated API files.** `mobile/lib/api/` is owned by `cargo xtask openapi`; where Retrofit cannot express a header, binary stream, or tri-state null, add a small hand-written wrapper outside `mobile/lib/api/`.

## Shared decisions

### 1. Design system alignment

`docs/design/system/` supersedes the P7.1 tokens and fonts currently in `mobile/`.

- **Tokens** (`mobile/lib/ui/theme/tokens.dart`): replace the P7.1 palette with `docs/design/system/tokens.json` light and dark values (`ground`, `surface`, `raised`, `line`, `lineSoft`, `lineStrong`, `ink`, `inkBody`, `inkMuted`, `inkFaint`, `inkLogo`, `signal`, `accent` `#DF528A`, `onAccent`, `accentStrong`, `accentSoft`, `accentLine`, `focus`, `success`, `warning`, `danger`). Preserve WCAG checks in `mobile/test/ui/theme/contrast_test.dart` for the tokens the design system requires to meet 4.5:1 / 3:1 (documenting the two intentional light-theme source exceptions noted in `docs/design/system/README.md`: `onAccent` on `accent` at 3.7:1 kept at 600 weight, and `inkFaint` used only for disabled/footer text).
- **Fonts**: bundle `Sora-Variable.ttf` (with `OFL-Sora.txt`, sourced from `google/fonts` since Flutter does not load `.woff2`) for `displayLarge`, `headlineMedium`, and `headlineSmall` at 600 weight / tight tracking; keep `JetBrainsMono-Variable.ttf` with tabular figures for `metric` and `labelMono` (codes, times, counts, IDs); remove `BricolageGrotesque` and `Onest` from `mobile/pubspec.yaml` and `mobile/assets/fonts/` so body text uses the system font (Roboto on Android, SF Pro on iOS) at 15px, matching `docs/design/system/components/MobileApp/README.md`.
- **Icons**: `lucide_icons_flutter` at 20px, in the label's color. The package ships fixed weights 100 to 600 and no 1.75 stroke, so the app uses the regular weight (call).
- **Status**: `StatusBadge` renders a text glyph and word for every state from `docs/design/system/README.md` (`○` draft/queued, `◇` scheduled, `◆` publishing/running, `●` published/active/succeeded, `▲` partial/needs reconnect/pending approval, `✕` failed/dead, `–` canceled/disconnected/disabled). Color supports the glyph and never stands alone.
- **Navigation** (`ShellScreen`): five tabs matching `MobileApp/preview.html` — **Home** (`/home`), **Calendar** (`/calendar`), **New** (`/compose`), **Alerts** (`/alerts`), and **Profile** (`/profile`). Active tab has an `ink` label and an `accentStrong` icon. At width >= 600px, switch to `NavigationRail`. Move P11's admin **Users** screen under Profile (`/profile/users`, `/profile/users/:id`), visible only to admins with the pending-count badge. Every other screen nests under a tab's root (accounts, target groups, delegations, and preferences under Profile; the job page under Alerts), so Back returns to the tab and the tab bar and workspace banner stay visible. D6a ships placeholders for `/calendar` (replaced in D6d), and `/compose` and `/alerts/publish-jobs/:id` (replaced in D6b).
- **Touch targets and motion**: minimum 48px touch targets; 120ms ease-out hover/switches, 200ms sheets; instant when `MediaQuery.disableAnimationsOf(context)` is true.
- **Logo**: keep the SVG assets and the `#1D1A1C` constant in `mobile/lib/ui/widgets/logo.dart`. It names the ink baked into `postit-f.svg`, which the widget swaps for `tokens.inkLogo`; a different value would match nothing and leave the wordmark dark on dark.

### 2. Dependency evaluations

Every new package was checked against permissive licensing, active maintenance, Flutter/Dart compatibility, and the repository's dependency-name rule:

| Slice | Package | License | Purpose |
|---|---|---|---|
| D6a | `lucide_icons_flutter` | MIT | Lucide icons (20px, regular weight) per design system |
| D6a | `app_links` | Apache-2.0 | Custom-scheme deep links (`{scheme}://oauth-done`) |
| D6a | `file_picker` | MIT | Pick CSV files (account import) and media files (D6b) |
| D6a | `flutter_timezone` | Apache-2.0 | Read the device's IANA time zone name, used and saved while the user has no saved zone |
| D6a | `timezone` | BSD-3-Clause | IANA time zone conversion and DST resolution for schedules and calendar |
| D6b | `image_picker` | Apache-2.0 | Camera and gallery capture (requesting JPEG on iOS) |
| D6b | `characters` | BSD-3-Clause | Already transitive via Flutter; promote to direct dependency for grapheme `TextMeasure` |
| D6b | `unorm_dart` | MIT | Unicode NFC, which the `x_weighted` `TextMeasure` applies before counting; Dart has none built in |
| D6b | `path_provider` | BSD-3-Clause | Already transitive; promote to direct dependency for the folder that holds files being uploaded |
| D6d | `table_calendar` | Apache-2.0 | Month/Week calendar grid with native RTL and locale support |
| D6d | `unifiedpush` | Apache-2.0 | Android UnifiedPush registration, VAPID key, and RFC 8291 decryption |
| D6d | `workmanager` | MIT | Android WorkManager (15-min min) and iOS background fetch polling fallback |
| D6d | `flutter_local_notifications` | BSD-2-Clause | Display decrypted push messages and polling alerts with tap payloads |

**Calendar phase-start check (resolved):** `table_calendar` (Apache-2.0, actively maintained, native RTL via `Directionality` and `intl`) covers the Month and Week grid headers/selection without fighting the theme. Agenda (the mobile default) and Week/Month item cards use custom Flutter lists so 30-day chunking, long-press drag-reschedule, and preference-zone day boundaries stay exact (call).

### 3. Server picker and trust

- **Default**: `AppConfig.apiBaseUrl` (from `--dart-define-from-file=config/<env>.json`).
- **First launch**: before anything else the app shows one screen with that address filled in and a Continue button. It appears until a server is chosen once on the device.
- **Persistence**: `PreferencesRepository` stores an optional override URL (`postit.serverUrl`). `activeServerUrlProvider` returns the override when valid, else `AppConfig.apiBaseUrl`.
- **Validation**: `ServerUrlValidator` requires an `https` scheme, a non-empty host, no userinfo, no query, and no fragment; it strips a trailing slash.
- **Discovery probe**: before committing a new server URL, probe `GET {candidate}/api/v1/auth/config` with a temporary Dio (trusting `devTrust` only when the host matches the dev flavor's configured host) and verify `clientIdFor(config, platform) != null`.
- **Switching servers**: signs out locally and remotely (best effort), clears `SecureSessionStore`, resets active workspace to own, clears in-memory `PendingConnectionHolder`, (in D6b) clears persisted upload sessions, (in D6d) deregisters the UnifiedPush endpoint, saves the new URL, and invalidates `activeServerUrlProvider` (which rebuilds `_publicDioProvider`, `sessionManagerProvider`, and `apiDioProvider`).
- **Development TLS trust**: the dev CA is loaded once at startup, and a Dio uses it only when `kDebugMode && config.env == AppEnv.development && activeServerUrl.host == config.apiBaseUrl.host`, so pointing a dev build at another server never trusts the local dev CA for it (call).

### 4. Workspace, act-as, and cache isolation

- **State**: `activeWorkspaceOwnerIdProvider` holds `String?` in memory (`null` = own workspace). Always resets on sign-out and server switch (call: keeping it in memory avoids launching into another person's workspace after an app restart).
- **One interceptor**: `ActAsInterceptor` on `apiDioProvider` (installed first, before `AuthInterceptor`) reads the workspace once per request and keeps it on the request, so a token refresh or a 401 retry that outlasts a switch still goes to the workspace it started in. It ports `web/src/api/actAs.ts` whole-segment rules:
  - Self/global segments never carry `X-Postit-Act-As`: `me`, `notifications`, `push`, `users`, `admin`, `auth`, `platforms`.
  - Also excluded: `delegations/received` and `ai/presets`.
  - Every other `/api/v1/...` route carries `X-Postit-Act-As: <ownerId>` when acting as another user.
  - A unit test verifies `needsActAs(Uri)` against every operation in `../backend/openapi.json`, taking the expected answer from its `403` description as `web/src/api/actAs.test.ts` does.
- **Ended grants**: a `403 delegation_invalid` response for the workspace still active (one for a workspace already left is ignored) resets `activeWorkspaceOwnerIdProvider` to `null` once and sets a dismissible notice ("You no longer have access to that workspace"), with no retry loop.
- **Cache isolation**: every workspace-scoped Riverpod provider watches `activeWorkspaceOwnerIdProvider`, so switching workspaces automatically disposes old workspace state and ignores late responses from the previous workspace. Pages that make sense in every workspace stay open; a detail page or form goes to Home, in every tab, matching `web/src/workspace/paths.ts`.
- **Access gating**: `workspaceAccessProvider` returns `Access { own, level, atLeast(level), inLimit(accountId) }`, matching `web/src/workspace/useAccess.ts`. Actions the caller cannot perform are hidden; server refusals from races are always shown with their translated error code.

### 5. Deep linking and OAuth account return

Deep links are strictly limited to three purposes:

1. **Sign-in / sign-out** (`flutter_appauth`): `{scheme}://auth/callback` and `{scheme}://auth/logout`.
2. **Account OAuth return** (`app_links`): `{scheme}://oauth-done?result=...&connect_id=...` (already in `backend/crates/oauth/src/return_to.rs`).
3. **Notification taps** (D6d): local notification payload carrying the notification ID, resolved through `GET /notifications/{id}`.

**Android manifest collision fix:** `flutter_appauth` merges `net.openid.appauth.RedirectUriReceiverActivity` with `<data android:scheme="${appAuthRedirectScheme}"/>` (no host), which would intercept `${scheme}://oauth-done` before `MainActivity` sees it. In `mobile/android/app/src/main/AndroidManifest.xml`:

- Declare `net.openid.appauth.RedirectUriReceiverActivity` with `tools:node="replace"` (adding `xmlns:tools="http://schemas.android.com/tools"`), restating `android:exported="true"`, the translucent theme, and the whole intent filter, which the replacement drops, and scope its `<data>` element to `android:scheme="${appAuthRedirectScheme}" android:host="auth"`.
- Add an intent filter on `.MainActivity` with `<data android:scheme="${appAuthRedirectScheme}" android:host="oauth-done"/>`.
- Add `<meta-data android:name="flutter_deeplinking_enabled" android:value="false"/>` on `.MainActivity` (and `<key>FlutterDeepLinkingEnabled</key><false/>` in `mobile/ios/Runner/Info.plist`) so `go_router` does not intercept raw custom-scheme URIs and `app_links` owns them exclusively.

**Handling the return:** Android can kill the app while the browser is open, so a return link is held in memory until the session and `/me` are ready, then handled once. The listener first returns to the user's own workspace, because connecting is owner-only. The callback's `code` values are not `ErrorCode`s; they have their own ARB entries.

**Pending connections and `connect_id`:**

- `PendingConnectionHolder` holds `{ connectId, pendingId, platform, discovered, expiresAt, userId }` strictly in memory. Never persist `connect_id` to `SharedPreferences`, disk, logs, analytics, or router URLs.
- Drop the entry automatically when `DateTime.now().isAfter(expiresAt)`, when `me.id != userId`, on workspace switch, on sign-out, or after confirm/cancel.
- `GET /accounts/pending-connections` renders unfinished credential checks as "Unfinished connection to {platform}, expires in {n} min" with **Cancel** and **Start again**, never **Confirm** (matching plan 03 and D4a).

### 6. Generated Dart client findings and wrappers

Verified directly against `mobile/lib/api/` (generated by `swagger_parser` 2.3.0):

- **B3 account CSV import (`AccountsClient.import2`)**: the current generator emits `contentType: "text/csv"` and parses `202` into `AccountImportDto` (see `mobile/lib/api/accounts/accounts_client.dart`). D6a verifies this with a `ScriptedAdapter` HTTP test and closes the B3 deferred entry.
- **B6 delegation PATCH (`ChangeDelegationRequest`)**: every field carries `@JsonKey(includeIfNull: false)`, so omitting `expiresAt` leaves it unchanged, and clearing `expires_at` cannot be expressed with the generated DTO. `DelegationsRepository.change` sends a raw JSON map through Dio with an explicit `ExpiryPatch` (`keep` omits the key, `clear` sends `'expires_at': null`, `set(dt)` sends UTC RFC 3339). D6a closes the B6 deferred entry.
- **Calendar settings (D6a)**: `UpdatePreferences` carries `@JsonKey(includeIfNull: false)` like every generated request, so it cannot send the `null` that returns `week_starts_on` or `work_days` to automatic. `MeRepository` sends these two as a raw map.
- **Notification payloads (D6a)**: the generated `NotificationDtoPayload.fromJson` throws on delivery, reconnect, and comment payloads, because each also matches `AccountNotice`, and on payloads of kinds added later. `NotificationsRepository` reads raw JSON and decodes the payload by `kind`; a row it cannot read never fails the list. D6d's push and polling use the same decoder.
- **B4 media streaming (D6b)**: the generated `MediaClient` cannot stream raw file bytes with progress or `Content-Range`. D6b adds a small hand-written `MediaTransferClient` on top of Dio using the bearer media routes (`POST /media/uploads`, `HEAD /media/uploads/{id}`, chunked `PUT /media/uploads/{id}`, `POST /media/uploads/{id}/complete`, and authenticated thumbnail bytes; no screen shows a whole file, so nothing reads one into memory).
- **Structured errors (D6a)**: `ApiError` in `mobile/` keeps only the status, code, and detail. D6a adds the problem body's `field`, `violations`, and agent `message`, and the `Retry-After` header, which the credentials form, the DNS check, and the import need.
- **Removed override links (D6b)**: the generated `PostOverride.link` is a plain `String?`, so an override that removes the shared link (`null`) reads the same as one that leaves it alone (absent). `PostsRepository` keeps each override's `patch` as the raw JSON map.
- **ETag / `If-Match` (D6b, D6d)**: generated Retrofit methods return parsed DTOs without response headers. D6b adds a thin helper over Dio that captures the `ETag` response header and passes `If-Match` on `PATCH`/`DELETE`/`PUT`/`POST /posts/{id}/publish` and `PATCH /publish-jobs/{id}`.

### 7. Localization, RTL, and text people write

- **Device preferred list (D0 open item)**: `AppLocale.fromLocales(Iterable<Locale>)` walks `PlatformDispatcher.instance.locales` and returns the first supported language before falling back to `AppLocale.en`.
- **Unknown statuses (D0 open item)**: `statusLabel` in `mobile/lib/ui/labels.dart` handles `StatusDto.deleting` explicitly and maps unknown values to `user_status_unknown`; `accountStatusLabel` handles `AccountStatusDto` with `account_status_unknown`.
- **DNS finding catalog (C1/C2 deferred item)**: D6a adds `dns_*` keys to `mobile/lib/l10n/app_en.arb` covering every `DomainFindingCode` (with two distinct strings for `dkim_unknown`: no selector sent vs lookup failed) and asserts completeness against `../backend/openapi.json` in `mobile/test/ui/l10n_test.dart`.
- **Device time zone (decided)**: a saved zone is the user's choice and is always used, `UTC` included. While none is saved (`null`), the app uses the device's zone and saves it through `device_timezone`, which the server ignores once a zone is saved. The user can change the zone at any time in Preferences. The web follows the same rule.
- **Automatic week (call)**: when `week_starts_on` or `work_days` is null, the app goes by the region of the device's locale, with a small table of CLDR's week data, because `intl` has no symbols for many language and region pairs (`en_EG`, `en_DE`) and falls back to the week of the United States. Without a region it uses `intl`'s symbols for the language, then Sunday with Monday to Friday. The web gets the same answers from the browser.
- **Agent text**: `agentText(Message)` reads the agent's `{ key, en }` default directly (no empty namespace needed while English-only; future languages look up the key first).
- **User content**: display and edit with `AutoDirectionText` / auto-detected direction so mixed-script content reads right regardless of app direction.

## Deferred and verification items

| Deferred entry | File | Slice | Status after D6 |
|---|---|---|---|
| Dart client cannot send CSV import | `docs/plans/2026-10-23-b3-credential-connection-deferred-done.md` | D6a | Resolved (D6a Task 14; `AccountImportScreen` tests verify `AccountsClient.import2` sends `text/csv`) |
| Generated Dart client clears `expires_at` on PATCH | `docs/plans/2026-10-26-b6-delegation-deferred-done.md` | D6a | Resolved (raw-map tri-state `ExpiryPatch`) |
| DNS finding codes catalog (mobile half) | `docs/plans/2026-10-30-c1-c2-contacts-email-agent-deferred.md` | D6a | Resolved (`dns_*` ARB + completeness test) |
| Telegram connection guide (mobile half) | `docs/plans/2026-11-01-c3-telegram-agent-deferred.md` | D6a | Resolved (`connect_credentials_screen` renders `guide`) |
| Device preferred language list & unknown status labels | plan 03 D6 (D0 open items) | D6a | Resolved |
| Generated mobile client cannot send file bytes | `docs/plans/2026-10-26-b4-media-deferred-done.md` | D6b | Resolved (`MediaTransferClient`) |

No other open `docs/plans/*-deferred.md` file has D6 as its trigger. The B3 and B6 files have no other open entries, so D6a renames both to `-deferred-done.md`; the B4 file follows in D6b.

Each slice commits its own `<plan name>-verification.md` with the human checks it leaves. One older check is waiting for D6d: real push through a UnifiedPush distributor (`docs/plans/2026-11-27-consolidated-verification.md`).

## Left to the builder

- Exact screen sub-widget splits and provider file layout under `mobile/lib/`, following the existing `data/`, `state/`, `ui/` layering.
- Whether the `SchemaForm` renders grouped sections or a flat vertical list on wide screens (>= 600px).
- Exact golden test screenshot sizing in D6d.
- Updating `AGENTS.md` "Project state" and `docs/contracts/03. publishing roadmap.md` with "As built (D6)" notes as slices complete.
