# D6a Design system, server picker, workspace, notifications, and accounts Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** The first D6 slice: align `mobile/` with `docs/design/system/` (tokens, Sora + system sans + JetBrains Mono, Lucide icons, `StatusBadge`, 5-tab shell), close the D0 open items, add the server picker, add workspace switching with `ActAsInterceptor` and `Access` gating, build Preferences, Alerts (notifications), Delegations, Platforms + generic `SchemaForm`, and Accounts (credentials with guide, OAuth deep-link return, discovery checklist, pending connections, detail, writing style, email DNS check with catalog, target groups, and CSV import).

**Prerequisite:** `docs/plans/2026-12-28-calendar-redesign.md` is merged. It adds `week_starts_on`, `work_days`, and `device_timezone` to the preferences, makes `timezone` nullable (`null` means never chosen), and regenerates `mobile/lib/api/`; Task 6 uses all four.

**Architecture:** All work lives inside `mobile/` with zero backend changes. Follow the existing `data/` -> `state/` -> `ui/` layers: thin repositories over `mobile/lib/api/` (plus raw-map wrappers for the tri-state delegation `PATCH` and the week settings, and a hand-written decoder for notifications), Riverpod providers scoped by `activeWorkspaceOwnerIdProvider`, and UI built on `PostitTokens`, `StatusBadge`, `SchemaForm`, and `AutoDirectionText`. Every workspace route goes through `ActAsInterceptor`; deep links are strictly limited to sign-in (`flutter_appauth` on `host="auth"`) and account OAuth return (`app_links` on `host="oauth-done"`).

**Tech Stack:** Flutter 3.50.1, Dart ^3.14.0, Riverpod 3, go_router 18, Dio 5, `flutter_appauth`, `flutter_secure_storage`, `shared_preferences`, `url_launcher`, `intl`, `lucide_icons_flutter`, `app_links`, `file_picker`, `flutter_timezone`, `timezone`.

**Spec:** `docs/specs/2026-12-27-d6-mobile-publishing-ui-design.md` (read with `docs/contracts/03. publishing roadmap.md` Phase D6 and `docs/design/system/README.md`, `tokens.json`, `components/MobileApp/README.md`).

## Global Constraints

- US English in code, ARB keys, copy, docs, and commits.
- Run Flutter commands from `mobile/` in PowerShell:
  - `flutter gen-l10n` after editing `mobile/lib/l10n/app_en.arb`
  - `dart format --output=none --set-exit-if-changed lib/main.dart lib/data lib/state lib/ui test integration_test`
  - `flutter analyze`
  - `flutter test <paths>` for the files a task names, plus every existing test file that covers a file the task changed. Any task that edits `app_en.arb` also runs `test/ui/l10n_test.dart`. No task runs the whole suite; it runs at most once, in "Finishing the branch".
- Never edit `mobile/lib/api/` by hand.
- No platform ID literal (`telegram`, `email`, `slack`, `discord`, `bluesky`, `mastodon`, `tiktok`, `youtube`, `linkedin`, `facebook`, `instagram`, `threads`, `x`) in `mobile/lib/` outside tests; guarded by `mobile/test/ui/no_platform_ids_test.dart` from Task 9 on. `email` and `x` are also ordinary words, so the guard refuses them only where they name a platform.
- No secrets (tokens, credentials, `connect_id`) in `SharedPreferences`, files, logs, crash reports, or route paths. `connect_id` lives in memory only. A picked accounts CSV holds credentials: its cached copy is deleted as soon as it is read (Task 14).
- Every screen that shows workspace data sits inside a shell branch, so the tab bar and `WorkspaceBanner` stay visible (Task 3).
- Test direction-sensitive widgets and screens in both `TextDirection.ltr` and `TextDirection.rtl`, and gate-sensitive screens across all access levels (`owner`, `view`, `edit`, `publish`, limited account scope).
- Commit trailer: `Co-Authored-By: <model that did the work> <noreply@anthropic.com>`.

## Review Focus

1. **Android deep-link routing:** `postit-dev://auth/callback` must route to `net.openid.appauth.RedirectUriReceiverActivity` (`flutter_appauth`) while `postit-dev://oauth-done` routes to `.MainActivity` (`app_links`), with no chooser dialog and no `connect_id` persisted to disk or router history. A return that starts the app cold, or arrives while acting for someone else, still ends on the checklist in the user's own workspace. (Task 12)
2. **Server switch isolation:** switching servers signs out, clears `SecureSessionStore`, wipes active workspace and pending `connect_id`, restricts `devTrust` to the development flavor's configured host, and reloads `/api/v1/auth/config` before accepting the new URL. (Task 4)
3. **Act-as accuracy and workspace isolation:** `needsActAs(Uri)` matches whole path segments and is checked against every path in `../backend/openapi.json`; a request keeps the workspace it started in through a token refresh and a 401 retry; switching workspace disposes old workspace providers so late responses never leak; `403 delegation_invalid` returns to own workspace once without a retry loop, and one from a workspace already left is ignored. (Task 5)
4. **Delegation PATCH tri-state `expires_at`:** omitting leaves `expires_at` unchanged, setting sends UTC RFC 3339, and clearing sends explicit JSON `"expires_at": null`. (Task 8)
5. **Pending connections safety:** `connect_id` is memory-only and dropped on expiry, user change, workspace switch, confirm, cancel, or sign-out; `GET /accounts/pending-connections` offers only **Cancel** and **Start again**, never **Confirm**; a credential check with no discovered accounts has no `pending_id` to cancel. (Task 11)
6. **DNS finding catalog and `dkim_unknown`:** `mobile/test/ui/l10n_test.dart` verifies every `DomainFindingCode` in `../backend/openapi.json` has a non-empty ARB entry and non-generic message, and `dkim_unknown` renders distinct text for "no selector sent" vs "lookup failed". (Task 13)
7. **Credentials in a picked CSV:** the file picker copies the file into the app cache; the copy is gone after success, refusal, a read error, and leaving the screen. (Task 14)
8. **Notification payloads:** the generated `NotificationDtoPayload.fromJson` throws on every delivery, reconnect, and comment payload, and on kinds added later, and one such row would fail the whole list. The repository never calls it. (Task 7)
9. **A chosen time zone, `UTC` included, is never replaced or hidden by the app.** Only `null` follows the device. The user can change it at any time in Preferences. (Task 6)

## Deferred items pulled in

- `docs/plans/2026-10-23-b3-credential-connection-deferred-done.md` — CSV import `text/csv` header (Task 14; the last open entry, so mark it resolved and `git mv` the file to `2026-10-23-b3-credential-connection-deferred-done.md`).
- `docs/plans/2026-10-26-b6-delegation-deferred-done.md` — tri-state `expires_at` on `PATCH /delegations/{id}` (Task 8; the last open entry, so mark it resolved and `git mv` the file to `2026-10-26-b6-delegation-deferred-done.md`).
- `docs/plans/2026-10-30-c1-c2-contacts-email-agent-deferred.md` — DNS finding codes catalog, mobile half (Task 13; mark resolved; other entries stay open, so the file keeps its name).
- `docs/plans/2026-11-01-c3-telegram-agent-deferred.md` — connection guide, mobile half (Task 11; mark resolved; other entries stay open, so the file keeps its name).
- D0 open items — device preferred locale list and unknown `StatusDto` / `AccountStatusDto` labels (Task 2).

## File Structure

| Area | Files |
|---|---|
| Design system & theme | `mobile/assets/fonts/Sora-Variable.ttf`, `OFL-Sora.txt`, `SOURCES.md`, `mobile/lib/ui/theme/{tokens,app_theme}.dart`, `mobile/lib/ui/widgets/{logo,status_badge}.dart` |
| Shell & navigation | `mobile/lib/ui/screens/shell_screen.dart`, `mobile/lib/ui/router.dart`, `mobile/lib/ui/screens/placeholder_screens.dart` |
| Server picker | `mobile/lib/data/config/server_url.dart`, `mobile/lib/data/repositories/preferences_repository.dart`, `mobile/lib/state/{server,gate}.dart`, `mobile/lib/data/http/dev_trust.dart`, `mobile/lib/ui/screens/{server_picker_sheet,server_screen}.dart` |
| Workspace & act-as | `mobile/lib/data/http/act_as.dart`, `mobile/lib/data/repositories/workspaces_repository.dart`, `mobile/lib/state/workspace.dart`, `mobile/lib/ui/workspace_paths.dart`, `mobile/lib/ui/widgets/{workspace_switcher,workspace_banner}.dart` |
| Preferences | `mobile/lib/data/repositories/me_repository.dart`, `mobile/lib/state/{user_preferences,calendar_week}.dart`, `mobile/lib/ui/screens/preferences_screen.dart` |
| Notifications (Alerts) | `mobile/lib/data/repositories/notifications_repository.dart`, `mobile/lib/data/notifications/notice.dart`, `mobile/lib/state/notifications.dart`, `mobile/lib/ui/notifications/notification_links.dart`, `mobile/lib/ui/screens/alerts_screen.dart` |
| Delegations | `mobile/lib/data/repositories/delegations_repository.dart`, `mobile/lib/state/delegations.dart`, `mobile/lib/ui/screens/delegations_screen.dart` |
| Platforms, `SchemaForm`, structured API errors | `mobile/lib/data/http/api_error.dart`, `mobile/lib/data/repositories/platforms_repository.dart`, `mobile/lib/state/platforms.dart`, `mobile/lib/ui/i18n/agent_text.dart`, `mobile/lib/ui/widgets/{platform_badge,schema_parser,schema_form}.dart` |
| Accounts & deep links | `mobile/lib/data/repositories/{accounts,target_groups}_repository.dart`, `mobile/lib/data/deep_links/oauth_return_listener.dart`, `mobile/lib/ui/errors/oauth_result.dart`, `mobile/lib/state/{accounts,target_groups,pending_connection}.dart`, `mobile/lib/ui/screens/{accounts,account_detail,target_groups,connect_platform,connect_credentials,connect_confirm,account_import}_screen.dart`, `mobile/lib/ui/widgets/dns_check_section.dart`, `mobile/lib/ui/errors/dns_findings.dart` |
| Android/iOS config | `mobile/android/app/src/main/AndroidManifest.xml`, `mobile/ios/Runner/Info.plist`, `mobile/pubspec.yaml` |

---

### Task 1: Design system tokens, Sora font, Lucide icons, and `StatusBadge`

**Files:**
- Modify: `mobile/pubspec.yaml`, `mobile/assets/fonts/SOURCES.md`
- Add: `mobile/assets/fonts/Sora-Variable.ttf`, `mobile/assets/fonts/OFL-Sora.txt` (from `google/fonts`, SIL OFL 1.1)
- Remove: `mobile/assets/fonts/BricolageGrotesque-Variable.ttf`, `OFL-BricolageGrotesque.txt`, `Onest-Variable.ttf`, `OFL-Onest.txt`
- Modify: `mobile/lib/ui/theme/tokens.dart`, `mobile/lib/ui/theme/app_theme.dart`, `mobile/lib/ui/widgets/logo.dart`, `mobile/lib/main.dart`
- Create: `mobile/lib/ui/widgets/status_badge.dart`
- Test: `mobile/test/ui/theme/contrast_test.dart`, `mobile/test/ui/widgets/{status_badge,logo}_test.dart`

**Interfaces:**
- Old token to new token: `bg` -> `ground`, `text` -> `ink`, `mutedText` and `faint` -> `inkMuted`, `pink` -> `accent`, `onPink` -> `onAccent`, `pinkText` -> `accentStrong` (the focused input border -> `focus`), `pinkSoft` -> `accentSoft`. `track` and `disabled` are unused and go away. Home's admin warning card: `warnBg` -> `surface`, `warnLine` and `warnIcon` -> `warning`, `warnText` -> `ink`.
- Icons: `LucideIcons` at its regular weight. The package ships fixed weights 100 to 600 and no 1.75 stroke; import only `lucide_icons.dart`, never `lucide_icons_weights.dart`. `main()` calls `LucideIcons.forceCompileTimeTreeShaking()` first: without it a release build can carry the unused weights' fonts in full, about 3.6 MB.
- Produces: updated `PostitTokens` carrying all `docs/design/system/tokens.json` color fields (`ground`, `surface`, `raised`, `line`, `lineSoft`, `lineStrong`, `ink`, `inkBody`, `inkMuted`, `inkFaint`, `inkLogo`, `signal`, `accent`, `onAccent`, `accentStrong`, `accentSoft`, `accentLine`, `focus`, `success`, `warning`, `danger`); `enum PostitStatusTone { draft, scheduled, publishing, success, warning, danger, muted }`; `class StatusBadge extends StatelessWidget` rendering glyph + localized word.

- [ ] **Step 1: Write failing tests.** Update `contrast_test.dart` for the new `PostitTokens` fields (checking 4.5:1 on `ink`/`inkBody`/`inkMuted`/`accentStrong`/`success`/`warning`/`danger` over `ground`/`surface`, 4.5:1 on `ink`/`inkBody` over `raised`, 3:1 for `focus` and `lineStrong` over all three, and documenting the two source exceptions: `onAccent` on `accent` in light at 3.7:1 and `inkFaint` in light at 2.6:1). Create `status_badge_test.dart` verifying each `PostitStatusTone` shows its exact glyph (`○`, `◇`, `◆`, `●`, `▲`, `✕`, `–`) and label in both `TextDirection.ltr` and `TextDirection.rtl`. Create `logo_test.dart`: the ink `logo.dart` swaps (exposed as `@visibleForTesting const wordmarkInk`) occurs in `assets/logo/postit-f.svg`, so the wordmark can never silently stop following the theme.
- [ ] **Step 2: Run** `flutter test test/ui/theme/contrast_test.dart test/ui/widgets/status_badge_test.dart test/ui/widgets/logo_test.dart`. Expected: FAIL (new fields, `StatusBadge`, and the public `wordmarkInk` missing).
- [ ] **Step 3: Implement.** Add `lucide_icons_flutter` to `pubspec.yaml`, swap font assets to Sora + JetBrains Mono (removing BricolageGrotesque/Onest so body uses the system font), update `tokens.dart` and `app_theme.dart` (48px min touch targets, tabular figures on mono styles, `120ms`/`200ms` helpers respecting `disableAnimationsOf`), rename `_wordmarkInk` to `wordmarkInk` in `logo.dart` and keep its value `Color(0xFF1D1A1C)`, because it must equal the ink baked into `postit-f.svg` (the theme's ink comes from `tokens.inkLogo`), and write `StatusBadge`. Move every old token reference across `mobile/lib/ui/` by the mapping above, and update `SOURCES.md`.
- [ ] **Step 4: Run** `flutter test test/ui/` (the renamed tokens and fonts reach every screen) `&& flutter analyze && dart format --output=none --set-exit-if-changed lib/main.dart lib/data lib/state lib/ui test integration_test`. Expected: PASS.
- [ ] **Step 5: Commit** `feat(mobile): align theme tokens, fonts, icons, and StatusBadge with design system`.

### Task 2: D0 open items — device locale list and unknown status labels

**Files:**
- Modify: `mobile/lib/state/locale.dart`, `mobile/lib/ui/labels.dart`, `mobile/lib/l10n/app_en.arb`
- Test: `mobile/test/state/locale_test.dart`, `mobile/test/ui/labels_test.dart`

**Interfaces:**
- Produces: `String? firstSupportedLanguage(Iterable<Locale> preferred, Set<String> supported)`; `AppLocale.fromLocales(Iterable<Locale> locales)` (calls it with the shipped languages, then falls back to `AppLocale.en`); `statusLabel(BuildContext, StatusDto)` (explicit `StatusDto.deleting`, unknown -> `user_status_unknown`); `accountStatusLabel(BuildContext, AccountStatusDto)` (unknown -> `account_status_unknown`).

- [ ] **Step 1: Write failing tests.** In `locale_test.dart`, test `firstSupportedLanguage` with a supported set of `{en, fr}`, since the app ships one language and `AppLocale` alone cannot show the order: `[de, fr_CA, en_US]` -> `fr`, `[en_GB, fr]` -> `en`, `[de, ja]` -> `null`, `[]` -> `null`. Test `AppLocale.fromLocales([de, ja])` -> `AppLocale.en`. Create `labels_test.dart` verifying `StatusDtoUnknown('suspended')` returns `user_status_unknown` (not "Deleting") and `AccountStatusDtoUnknown('paused')` returns `account_status_unknown`.
- [ ] **Step 2: Run** `flutter test test/state/locale_test.dart test/ui/labels_test.dart`. Expected: FAIL.
- [ ] **Step 3: Implement.** Add `user_status_unknown`, `account_status_active`, `account_status_needs_reconnect`, `account_status_revoked`, `account_status_disconnected`, and `account_status_unknown` to `app_en.arb`; run `flutter gen-l10n` (removing stale `lib/l10n/gen/app_localizations_ar.dart` if `gen-l10n` leaves it behind); update `locale.dart` (`deviceLocaleProvider` reads `PlatformDispatcher.instance.locales`) and `labels.dart`.
- [ ] **Step 4: Run** `flutter test test/state/locale_test.dart test/ui/labels_test.dart test/ui/l10n_test.dart && flutter analyze`. Expected: PASS.
- [ ] **Step 5: Commit** `fix(mobile): honor device preferred locale list and label unknown statuses`.

### Task 3: Five-tab shell navigation and Users moved under Profile

**Files:**
- Modify: `mobile/lib/ui/screens/shell_screen.dart`, `mobile/lib/ui/router.dart`, `mobile/lib/ui/screens/{profile,home,users,user_detail}_screen.dart`, `mobile/lib/l10n/app_en.arb`, `mobile/lib/state/gate.dart`
- Create: `mobile/lib/ui/screens/placeholder_screens.dart` (temporary D6b/D6d views for `/calendar` and `/compose`, plus `/alerts` stub until Task 7)
- Test: `mobile/test/ui/screens/{shell,profile,users,user_detail}_screen_test.dart`, `mobile/test/state/gate_test.dart`

**Interfaces:**
- Routes: `/home`, `/calendar`, `/compose`, `/alerts`, `/profile`, with `/profile/users` and `/profile/users/:id` guarded by `isAdmin` in `redirectFor` (update `/users` guard to `/profile/users`).
- Branch layout for the whole slice: every later screen nests under a tab's root, so Back returns to that tab and the tab bar and banner stay visible. Profile: `/profile/users`, `/profile/users/:id`, `/profile/preferences`, `/profile/delegations`, `/profile/accounts`, `/profile/accounts/:id`, `/profile/accounts/connect`, `/profile/accounts/connect/confirm`, `/profile/accounts/connect/:platform/credentials`, `/profile/accounts/import/:platform`, `/profile/target-groups`. Alerts: `/alerts/publish-jobs/:id`. Declare fixed segments before `:id`.

- [ ] **Step 1: Write failing tests.** In `shell_screen_test.dart`, verify all 5 tabs render in order (`Home`, `Calendar`, `New`, `Alerts`, `Profile`) with Lucide 20px icons, `accentStrong` active icon, `ink` active label, and `NavigationRail` at >= 600px. In `profile_screen_test.dart`, verify admins see the Users row with the pending count badge navigating to `/profile/users`, and members do not. In `users_screen_test.dart` and `user_detail_screen_test.dart`, tapping a user opens `/profile/users/{id}` and deleting one returns to `/profile/users`. Update `gate_test.dart` for `/profile/users`.
- [ ] **Step 2: Run** `flutter test test/ui/screens/shell_screen_test.dart test/ui/screens/profile_screen_test.dart test/ui/screens/users_screen_test.dart test/ui/screens/user_detail_screen_test.dart test/state/gate_test.dart`. Expected: FAIL.
- [ ] **Step 3: Implement.** Add `nav_calendar`, `nav_new`, `nav_alerts`, and placeholder strings to `app_en.arb`, run `flutter gen-l10n`, update `router.dart`, `gate.dart`, `shell_screen.dart`, `profile_screen.dart`, and `home_screen.dart` ("Review" button routes to `/profile/users`). `users_screen.dart` and `user_detail_screen.dart` go to `/profile/users/:id` and `/profile/users` instead of the old paths.
- [ ] **Step 4: Run** `flutter test test/ui/screens/ test/state/gate_test.dart test/ui/l10n_test.dart && flutter analyze`. Expected: PASS.
- [ ] **Step 5: Commit** `feat(mobile): move to five-tab shell and place Users under Profile`.

### Task 4: Server picker and server-switching lifecycle

**Files:**
- Create: `mobile/lib/data/config/server_url.dart`, `mobile/lib/state/server.dart`, `mobile/lib/ui/screens/{server_picker_sheet,server_screen}.dart`
- Modify: `mobile/lib/data/repositories/preferences_repository.dart`, `mobile/lib/data/http/dev_trust.dart`, `mobile/lib/state/{providers,gate}.dart`, `mobile/lib/ui/router.dart`, `mobile/lib/ui/screens/{sign_in_screen,status_screens,profile_screen}.dart`, `mobile/lib/l10n/app_en.arb`, `mobile/test/helpers/harness.dart`, `mobile/integration_test/smoke_test.dart`
- Test: `mobile/test/data/config/server_url_test.dart`, `mobile/test/state/server_switch_test.dart`, `mobile/test/ui/screens/server_picker_test.dart`, `mobile/test/data/http/dev_trust_test.dart`, `mobile/test/state/gate_test.dart`

**Interfaces:**
- Produces: `validateServerUrl(String raw) -> Uri` (HTTPS only, valid host, no userinfo/query/fragment, trailing slash stripped); `activeServerUrlProvider`; `ServerSwitcherController.probe(Uri)` and `switchTo(Uri)` (it signs out without asking; the sheet shows the warning first); `SecurityContext? trustFor(AppConfig config, SecurityContext? devTrust, Uri target)`; `serverChosenProvider` (`Notifier<bool>` over `PreferencesRepository.serverChosen`, in memory when storage is unavailable); `GateTarget.server('/server')`.
- Trust: `devTrust(config)` stays async and is still loaded once in `main()` into `trustProvider`. `trustFor` is synchronous and returns that context only when `target.host == config.apiBaseUrl.host`; the two Dio providers and the probe's temporary Dio call it with their own URL.
- First launch: `gateTarget` takes `required bool serverChosen` and returns `GateTarget.server` before every other state while it is false. `ServerScreen` shows the address filled with the configured server and one Continue button. Continue probes, then calls `switchTo`. `switchTo` with the address already in use only marks it chosen and signs nobody out.

- [ ] **Step 1: Write failing tests.** Test `validateServerUrl` rejects `http://`, userinfo, query, fragment, and empty host, and trims trailing `/`. Test `trustFor` returns the context for the configured host (on any port) and `null` for another host. Test the gate shows `/server` until a server is chosen, for a signed-out and a signed-in session, and never again after. Test `switchTo` to the address in use keeps the session. Test `switchTo` clears the store even when `sessionManagerProvider` is in error, so the old server's refresh token never reaches the new identity provider. Test `switchTo` probes `/api/v1/auth/config`, checks platform client ID, signs out, clears stored session, persists URL, and invalidates `activeServerUrlProvider`. Test `server_picker_sheet` displays current server, validates inline, shows error when probe fails, and warns before signing out when signed in.
- [ ] **Step 2: Run** `flutter test test/data/config/server_url_test.dart test/state/server_switch_test.dart test/ui/screens/server_picker_test.dart test/data/http/dev_trust_test.dart test/state/gate_test.dart`. Expected: FAIL.
- [ ] **Step 3: Implement.** Extend `PreferencesRepository` with `serverUrl`/`setServerUrl`/`clearServerUrl` and `serverChosen`/`setServerChosen` (`postit.serverChosen`); update `providers.dart` so `_publicDioProvider`, `sessionManagerProvider`, and `apiDioProvider` watch `activeServerUrlProvider` and use `trustFor`; have the router listen to `serverChosenProvider`; override `serverChosenProvider` to `true` in `pumpApp` so the other widget tests start past it; tap Continue first in `smoke_test.dart`; add `ServerPickerSheet` button to `SignInScreen`, `ErrorScreen`, `NotConfiguredScreen`, and `ProfileScreen`.
- [ ] **Step 4: Run** the tests above plus `flutter test test/ui/screens/ test/ui/l10n_test.dart` (the gate changed under every screen) and `flutter analyze`. Expected: PASS.
- [ ] **Step 5: Commit** `feat(mobile): add server picker with probe and sign-out lifecycle`.

### Task 5: Workspace state, `ActAsInterceptor`, and `Access` gating

**Files:**
- Create: `mobile/lib/data/http/act_as.dart`, `mobile/lib/data/repositories/workspaces_repository.dart`, `mobile/lib/state/workspace.dart`, `mobile/lib/ui/workspace_paths.dart`, `mobile/lib/ui/widgets/{workspace_switcher,workspace_banner}.dart`
- Modify: `mobile/lib/state/providers.dart`, `mobile/lib/ui/screens/shell_screen.dart`, `mobile/lib/ui/screens/{home,profile}_screen.dart`, `mobile/lib/l10n/app_en.arb`
- Test: `mobile/test/data/http/act_as_test.dart`, `mobile/test/state/workspace_test.dart`, `mobile/test/ui/workspace_paths_test.dart`, `mobile/test/ui/widgets/workspace_switcher_test.dart`

**Interfaces:**
- Produces: `bool needsActAs(Uri url)`; `class ActAsInterceptor extends Interceptor` with `ActAsInterceptor({required String? Function() owner, required void Function() onDelegationInvalid})`; `bool keepsOnSwitch(String path)`; `final activeWorkspaceOwnerIdProvider` (`String?`, `null` = own); `final workspacesProvider`; `final workspaceAccessProvider` returning `Access { bool own, AccessLevel level, bool atLeast(DelegatedLevel), bool inLimit(String accountId) }`; `final workspaceNoticeProvider`.
- Interceptor rules: it is the first interceptor added to `apiDioProvider`, before `AuthInterceptor`, because `AuthInterceptor` awaits a token refresh and its 401 retry runs every interceptor again. The first pass stores the owner (or own) in `options.extra['postit.actAs']`; a later pass of the same request reuses it and never reads the provider again. `onError` calls `onDelegationInvalid` only when the code is `delegation_invalid` and the stored owner is still the active one.
- Access rules: `own` is true only when no owner is active. While acting for an owner whose workspace row is not loaded, `level` is `view` and `inLimit` is false.
- Switch rules: `keepsOnSwitch` is true for the five tab roots, `/profile/accounts`, `/profile/target-groups`, `/profile/delegations`, `/profile/preferences`, and `/profile/users`. On a switch, any other open page goes to `/home`, and every other tab returns to its root the next time it is opened, so an item of workspace A never loads as "not found" in B.

- [ ] **Step 1: Write failing tests.** In `act_as_test.dart`, assert `needsActAs` returns `false` for `/api/v1/me`, `/api/v1/notifications`, `/api/v1/push`, `/api/v1/users`, `/api/v1/admin`, `/api/v1/auth`, `/api/v1/platforms`, `/api/v1/delegations/received`, `/api/v1/ai/presets`, and `true` for `/api/v1/media`, `/api/v1/accounts`, `/api/v1/posts`, `/api/v1/delegations`, `/api/v1/ai/generate`, and `true` for `/api/v1/meta` (whole segments only). Port the two OpenAPI checks from `web/src/api/actAs.test.ts`, which take the expected answer from each operation's `403` description in `../backend/openapi.json`: `needsActAs` is false for every route whose description says it does not accept the header (the two phrases the web test matches), and true for every route that lists `delegation_invalid`, except `/api/v1/platforms`, its subpaths, and `/api/v1/ai/presets`. Test the interceptor with `ScriptedAdapter`: a request started in A whose token refresh finishes after a switch to B goes out as A; one that gets `401`, then a switch to B, retries as A; one started in the own workspace retries with no header after a switch to B; a late `delegation_invalid` from A does not leave B. In `workspace_test.dart`, test switching A -> B -> A disposes workspace-scoped providers, late response for A never lands in B, and `403 delegation_invalid` resets to own workspace once without retrying. In `workspace_paths_test.dart`, test `keepsOnSwitch` for each kept path and for `/profile/users/u1`, `/profile/accounts/a1`, and `/alerts/publish-jobs/j1` (false), and that a detail page left open in another tab is gone after a switch. Test `WorkspaceSwitcher` and `WorkspaceBanner` in LTR and RTL.
- [ ] **Step 2: Run** `flutter test test/data/http/act_as_test.dart test/state/workspace_test.dart test/ui/workspace_paths_test.dart test/ui/widgets/workspace_switcher_test.dart`. Expected: FAIL.
- [ ] **Step 3: Implement.** Port `web/src/api/actAs.ts` rules into `act_as.dart`, install `ActAsInterceptor` first on `apiDioProvider` (then `AuthInterceptor`, then `RecheckInterceptor`), clear `activeWorkspaceOwnerIdProvider` on sign-out and server switch, and show `WorkspaceBanner` above shell content when `!access.own` with a "Return to my workspace" button and switcher entry in Profile/Home.
- [ ] **Step 4: Run** the tests above plus `flutter analyze`. Expected: PASS.
- [ ] **Step 5: Commit** `feat(mobile): add workspace switching, ActAsInterceptor, and Access gating`.

### Task 6: Preferences screen — time zone, calendar week, and notification switches

**Files:**
- Modify: `mobile/pubspec.yaml` (add `flutter_timezone`, `timezone`)
- Modify: `mobile/lib/data/repositories/me_repository.dart`, `mobile/lib/ui/screens/{shell,profile}_screen.dart`, `mobile/lib/ui/router.dart`, `mobile/lib/l10n/app_en.arb`
- Create: `mobile/lib/state/user_preferences.dart`, `mobile/lib/state/calendar_week.dart`, `mobile/lib/ui/screens/preferences_screen.dart`
- Test: `mobile/test/state/user_preferences_test.dart`, `mobile/test/state/calendar_week_test.dart`, `mobile/test/ui/screens/preferences_screen_test.dart`

**Interfaces:**
- Produces: `MeRepository.updatePreferences(UpdatePreferences)` (preserving existing `putPreferences(String locale)` or migrating callers cleanly); `userPreferencesProvider` (`AsyncNotifier<PreferencesDto>`) with `updateTimezone`, `updateWeekStartsOn(WeekdayDto?)`, `updateWorkDays(List<WeekdayDto>?)`, `updateEmailNotifications`, `updateCommentDigest`, `updateSwitch(kind, {email, push})`; route `/profile/preferences`.
- Device zone rule: a saved zone is the user's choice and is always used, `UTC` included. `null` means never chosen: `zoneProvider` (`String`) gives the saved zone, else the device's, else `UTC`, and every screen that shows or reads a time uses it. `adoptDeviceTimezone()` sends `{"device_timezone": <device zone>}` when the saved zone is `null`; the server saves it only while none is saved, so it can never replace a choice made on another device, and the app keeps no flag of its own. `ShellScreen` calls it once per sign-in; a failure changes nothing and shows nothing, and the next sign-in tries again.
- Calendar week: `automaticWeek(Locale) -> ({WeekdayDto firstDay, List<WeekdayDto> workDays})` in `calendar_week.dart` goes by the region of the device's locale, as the web does, with the table below. `intl` cannot answer by region: it has no `en_EG` or `en_DE`, for example, and gives the week of the United States for both. Without a region it reads `FIRSTDAYOFWEEK` and `WEEKENDRANGE` (0 is Monday) from `intl`'s date symbols for the language, and without those it answers Sunday with Monday to Friday. A null `week_starts_on` or `work_days` means automatic, and the screen names what that is now, such as "Automatic (Sunday)". The generated `UpdatePreferences` leaves out nulls, so `MeRepository.updateCalendarWeek(Map<String, Object?> body)` sends these two fields as a raw map: the key is present with `null` to return to automatic. The settings are the user's own and do not change with the workspace. D6d's calendar reads them.
- Week by region (CLDR 48; Monday first and a Saturday and Sunday weekend for every region not listed):

  | Week starts on | Regions |
  |---|---|
  | Friday | MV |
  | Saturday | AF BH DJ DZ EG IQ IR JO KW LY OM QA SD SY |
  | Sunday | AG AS BD BR BS BT BU BW BZ CA CO DM DO ET GT GU HK HN ID IL IN IS JM JP KE KH KR LA MH MM MO MT MX MZ NI NP PA PE PH PK PR PT PY RH SA SG SV TH TT TW UM US VE VI WS YD YE ZA ZW |

  | Weekend | Regions |
  |---|---|
  | Thursday and Friday | AF |
  | Friday | IR |
  | Friday and Saturday | BH DZ EG IL IQ JO KW LY OM QA SA SD SY YD YE |
  | Sunday | IN UG |

- Email switches: `KindSwitchDto.email` is null for a kind that is never emailed. That row has no email switch, because the server refuses the change with `validation_failed`.
- Theme and language move from `ProfileScreen` to `PreferencesScreen`; `ProfileScreen` keeps one link.

- [ ] **Step 1: Write failing tests.** Test `adoptDeviceTimezone` sends only `{"device_timezone": …}` when the saved zone is `null`, and sends nothing for any saved zone, `UTC` included; test that a failed save shows nothing and that `zoneProvider` still gives the device's zone; test `zoneProvider` gives a saved `UTC` on a device in another zone, and `UTC` when the device names no zone; test toggling a per-kind switch sends only that `KindSwitchUpdate`; test `automaticWeek` gives Sunday with Monday to Friday for `en_US`, Monday with Monday to Friday for `en_GB` and `en_DE`, Saturday with Sunday to Thursday for `en_EG` and `ar_EG`, Monday to Saturday for `en_IN`, Monday for `de` without a region, and the fallback for a language `intl` does not know; test choosing a first day sends only `{"week_starts_on": "saturday"}` and choosing Automatic sends `{"week_starts_on": null}` with the key present, the same for `work_days`, and that the last work day cannot be turned off; test `PreferencesScreen` searches IANA zones, renders every notification kind with a push switch, shows an email switch only where `email` is not null, and keeps `store_ai_prompts` hidden until D6c.
- [ ] **Step 2: Run** `flutter test test/state/user_preferences_test.dart test/state/calendar_week_test.dart test/ui/screens/preferences_screen_test.dart`. Expected: FAIL.
- [ ] **Step 3: Implement.** Add `flutter_timezone` and `timezone` (`FlutterTimezone.getLocalTimezone()` returns a `TimezoneInfo`; the zone name is its `identifier`), initialize the database from `package:timezone/data/latest_all.dart` (`latest.dart` lacks older names a device or server may use, such as `Asia/Calcutta`), build `PreferencesScreen` with searchable zone modal sheet, first day of the week and work days, language switch when `AppLocale.multilingual`, `ThemeControl`, master email switch, comment digest switch, and per-kind switches. Link from `ProfileScreen`.
- [ ] **Step 4: Run** the tests above plus `flutter test test/ui/screens/ test/ui/widgets/theme_control_test.dart test/ui/l10n_test.dart` and `flutter analyze`. Expected: PASS.
- [ ] **Step 5: Commit** `feat(mobile): add preferences screen with time zone, calendar week, and notification switches`.

### Task 7: Notifications (Alerts tab) and workspace-aware deep links

**Files:**
- Create: `mobile/lib/data/repositories/notifications_repository.dart`, `mobile/lib/data/notifications/notice.dart`, `mobile/lib/state/notifications.dart`, `mobile/lib/ui/notifications/notification_links.dart`, `mobile/lib/ui/screens/alerts_screen.dart`
- Modify: `mobile/lib/ui/screens/shell_screen.dart`, `mobile/lib/ui/router.dart`, `mobile/lib/l10n/app_en.arb`
- Test: `mobile/test/data/repositories/notifications_repository_test.dart`, `mobile/test/ui/notifications/notification_links_test.dart`, `mobile/test/ui/screens/alerts_screen_test.dart`

**Interfaces:**
- Decoding: the generated `NotificationDtoPayload.fromJson` requires exactly one variant to match, but `AccountNotice` needs only `account`, which delivery, reconnect, and comment payloads also carry, so it throws `FormatException` on all of them (checked on 2026-12-28), and on the payload of any kind added later. `NotificationsRepository` therefore reads `GET /notifications` and `GET /notifications/{id}` as raw JSON through Dio, and `Notice.fromJson` picks the payload class by `kind` and calls that class's own `fromJson`. An unknown kind, or a payload that does not fit its kind, gives a `Notice` with a null payload: a general line and no link. A row without a readable `id` or `created_at` is left out. Nothing outside `mobile/lib/api/` calls `NotificationDto.fromJson` or `NotificationsClient`'s two reading methods.
- Produces: `Notice { String id, NotificationKind kind, String? ownerId, DateTime createdAt, DateTime? readAt, Severity severity, NotificationDtoPayload? payload }`.
- Produces: `notificationLinkFor(Notice, {required String myUserId}) -> NotificationLink?` (`{ path, scope: owner | self }`); `unreadCountProvider` (60s foreground poll + `AppLifecycleState.resumed` refresh); `notificationsProvider` (paginated, pull-to-refresh, `markRead`, `markAllRead`).
- Route: `/alerts/publish-jobs/:id` shows a placeholder from `placeholder_screens.dart` ("Post details arrive in a later version") until D6b builds the job page, so a delivery notice never opens go_router's error page.

- [ ] **Step 1: Write failing tests.** In `notifications_repository_test.dart`, decode through `ScriptedAdapter` one page that holds a real payload for every `NotificationKind`, a kind the app does not know, and a delivery notice without its `job_id`: every row is there, each known kind has its own payload class, and the last two have none. In `notification_links_test.dart`, cover every `NotificationKind` (account notices -> `/profile/accounts/{id}` owner scope, delegation notices -> `/profile/delegations?tab=granted` when `owner_id` is mine, else `?tab=received`, self scope, `user_pending` -> `/profile/users` self scope, delivery/job notices -> `/alerts/publish-jobs/{id}` owner scope, recurrence/comment notices and an unknown kind -> `null`), and assert every non-null path matches a route in the app's router. In `alerts_screen_test.dart`, verify tapping an owner-scoped notice switches workspace before navigating, tapping a self-scoped notice never switches, tapping a notice with no link only marks it read, unread badge updates on mark read, and mark all read clears badge.
- [ ] **Step 2: Run** `flutter test test/data/repositories/notifications_repository_test.dart test/ui/notifications/notification_links_test.dart test/ui/screens/alerts_screen_test.dart`. Expected: FAIL.
- [ ] **Step 3: Implement.** Port `web/src/features/notifications/links.ts`, add `NotificationsRepository`, foreground polling controller paused when backgrounded, `AlertsScreen` with pull-to-refresh and pagination, and bind unread badge onto the Alerts tab in `ShellScreen`.
- [ ] **Step 4: Run** the tests above plus `flutter analyze`. Expected: PASS.
- [ ] **Step 5: Commit** `feat(mobile): add Alerts tab with polling badge and workspace-aware links`.

### Task 8: Delegations (Granted, Received, and tri-state PATCH)

Resolves `docs/plans/2026-10-26-b6-delegation-deferred-done.md`.

**Files:**
- Create: `mobile/lib/data/repositories/delegations_repository.dart`, `mobile/lib/state/delegations.dart`, `mobile/lib/ui/screens/delegations_screen.dart`
- Modify: `mobile/lib/ui/screens/profile_screen.dart`, `mobile/lib/ui/router.dart`, `mobile/lib/l10n/app_en.arb`, `docs/plans/2026-10-26-b6-delegation-deferred-done.md` (renamed to `-deferred-done.md`)
- Test: `mobile/test/data/repositories/delegations_repository_test.dart`, `mobile/test/ui/screens/delegations_screen_test.dart`

**Interfaces:**
- Produces: `sealed class ExpiryPatch { const factory ExpiryPatch.keep(); const factory ExpiryPatch.clear(); const factory ExpiryPatch.set(DateTime utc); }`; `sealed class AccountLimitPatch { const factory AccountLimitPatch.keep(); const factory AccountLimitPatch.all(); const factory AccountLimitPatch.only(List<String> accountIds); }` (the server refuses `all_accounts: false`, and `all_accounts` together with `account_ids`, so neither can be written); `DelegationsRepository.change(String id, {LevelDto? level, AccountLimitPatch accounts = const AccountLimitPatch.keep(), ExpiryPatch expiresAt = const ExpiryPatch.keep()})`; route `/profile/delegations` (`?tab=granted|received`).

- [ ] **Step 1: Write failing tests.** In `delegations_repository_test.dart`, capture the exact JSON body sent via `ScriptedAdapter` for all three `ExpiryPatch` variants: `keep()` omits `expires_at`, `clear()` sends `"expires_at": null`, and `set(dt)` sends UTC ISO 8601; and for all three `AccountLimitPatch` variants: `keep()` sends neither key, `all()` sends only `"all_accounts": true`, and `only([])` sends only `"account_ids": []`. In `delegations_screen_test.dart`, verify own workspace shows Granted + Received tabs, delegated workspace shows Received only, lookup by exact email works, account limit picker works, and revoke/leave ask for confirmation.
- [ ] **Step 2: Run** `flutter test test/data/repositories/delegations_repository_test.dart test/ui/screens/delegations_screen_test.dart`. Expected: FAIL.
- [ ] **Step 3: Implement.** Write `DelegationsRepository` using raw JSON map serialization for `PATCH /delegations/{id}`, build `DelegationsScreen` with grant/edit bottom sheet and confirm dialogs, and link from `ProfileScreen`. Mark the entry resolved in `docs/plans/2026-10-26-b6-delegation-deferred-done.md` with this task's number, `git mv` the file to `docs/plans/2026-10-26-b6-delegation-deferred-done.md`, and update every link to the old name (`git grep -n b6-delegation-deferred`).
- [ ] **Step 4: Run** the tests above plus `flutter analyze`. Expected: PASS.
- [ ] **Step 5: Commit** `feat(mobile): add delegations screen with tri-state expiry PATCH`.

### Task 9: Platforms catalog, `agentText`, generic `SchemaForm`, and structured API errors

**Files:**
- Modify: `mobile/lib/data/http/api_error.dart`, `mobile/lib/ui/errors/messages.dart`
- Create: `mobile/lib/data/repositories/platforms_repository.dart`, `mobile/lib/state/platforms.dart`, `mobile/lib/ui/i18n/agent_text.dart`, `mobile/lib/ui/widgets/{platform_badge,schema_parser,schema_form}.dart`
- Test: `mobile/test/ui/widgets/schema_parser_test.dart`, `mobile/test/ui/widgets/schema_form_test.dart`, `mobile/test/data/http/api_error_test.dart`, `mobile/test/ui/no_platform_ids_test.dart`

**Interfaces:**
- Produces: `platformsProvider` (workspace-independent); `platformIconProvider(String id)` (cached PNG `Uint8List?`); `agentText(Message message)`; `parseSchema(Map<String, Object?> schema) -> List<SchemaFieldSpec>`; `isVisible`, `initialValues`, `submittedValues`; `SchemaForm({required List<SchemaFieldSpec> fields, required Map<String, Object?> values, required ValueChanged<Map<String, Object?>> onChanged, Map<String, String> errors = const {}})`, which shows `errors[name]` under that field.
- Produces: `ApiError` gains `String? field`, `List<Violation> violations` (empty by default), `Message? agentMessage` (the body's `message`), and `Duration? retryAfter` (the `Retry-After` header, in seconds), all optional, so existing callers do not change. `ApiError.fromDio` fills them; a violation or message of the wrong shape is dropped, never thrown on. Tasks 10, 11, 13, and 14 use them.
- Produces: `Map<String, String> fieldErrors(BuildContext context, ApiError error)` in `messages.dart`: a `validation_failed` violation whose path is `options.<field>` reads `violationMessage`; a `credentials_invalid` with `field` reads `agentText(agentMessage)`, or a general "This value was not accepted" when there is none.

- [ ] **Step 1: Write failing tests.** In `schema_parser_test.dart`, verify every keyword in `KEYWORDS`, unknown-keyword skipping, `noDefault` marking required and skipping default, `secret` skipping default, `dependsOn` visibility, and `submittedValues` omitting hidden/empty optional fields. In `schema_form_test.dart`, render every widget (`string`, `multiline`, `enum`, `boolean`, consent checkbox with `x-postit-consent-text`, `integer`, `datetime` in user's zone, `secret` with show/hide never prefilled, `help` text, `dependsOn`, and a field error) in both `TextDirection.ltr` and `TextDirection.rtl`. In `api_error_test.dart`, test each new field present, absent, and of the wrong shape, and `Retry-After` as seconds, missing, and not a number. Create `no_platform_ids_test.dart` as a port of the platform rules in `web/src/features/noPlatformIds.test.ts` (scan `mobile/lib/` except `lib/api/` and `lib/l10n/gen/`; the eleven distinctive IDs fail as any quoted literal; `email` and `x` fail only in a comparison, a `case`, or a `platform:` value), with its own tests for what each rule catches and lets through.
- [ ] **Step 2: Run** `flutter test test/ui/widgets/schema_parser_test.dart test/ui/widgets/schema_form_test.dart test/data/http/api_error_test.dart`. Expected: FAIL. Run `flutter test test/ui/no_platform_ids_test.dart`. Expected: PASS already, since nothing names a platform yet; it guards every task from here on.
- [ ] **Step 3: Implement.** Port `web/src/components/kit/schema.ts` to Dart; build `PlatformsRepository` (with in-memory icon cache), `PlatformBadge` (fetches `/platforms/{id}/icon`, with the first letter on `brand_color` while it loads or is missing, always beside the platform's name, as the web badge does; no bundled logos), the `ApiError` fields, `fieldErrors`, `agentText`, and `SchemaForm` using design-system tokens and 48px targets.
- [ ] **Step 4: Run** the tests above plus `flutter test test/data/http/ test/ui/errors/` and `flutter analyze`. Expected: PASS.
- [ ] **Step 5: Commit** `feat(mobile): add platforms catalog, SchemaForm, and structured API errors`.

### Task 10: Accounts list, detail, writing style, and target groups

**Files:**
- Create: `mobile/lib/data/repositories/{accounts,target_groups}_repository.dart`, `mobile/lib/state/{accounts,target_groups}.dart`, `mobile/lib/ui/screens/{accounts,account_detail,target_groups}_screen.dart`
- Modify: `mobile/lib/ui/screens/profile_screen.dart`, `mobile/lib/ui/router.dart`, `mobile/lib/l10n/app_en.arb`
- Test: `mobile/test/ui/screens/{accounts,account_detail,target_groups}_screen_test.dart`

**Interfaces:**
- Produces: workspace-scoped `accountsProvider`, `accountProvider(id)`, `writingStyleProvider(id)`, `targetGroupsProvider`; routes `/profile/accounts`, `/profile/accounts/:id`, `/profile/target-groups` (linked from Profile and Home); `accountStatusTone(AccountStatusDto) -> PostitStatusTone`: active -> `success`, needs reconnect and revoked -> `warning`, disconnected and unknown -> `muted`.

- [ ] **Step 1: Write failing tests.** Test all 4 access levels + limited account scope: `owner` sees Connect/Rename/Test flag/Check/Disconnect; `edit` inside limit edits writing style and target groups but sees no owner controls; `view` sees read-only views; accounts outside a limited delegate's limit do not appear. Verify `StatusBadge` and `accountStatusLabel` render on each account row with the tone above for every status, unknown included, and that `WorkspaceBanner` and the tab bar show on all three screens while acting for an owner.
- [ ] **Step 2: Run** `flutter test test/ui/screens/accounts_screen_test.dart test/ui/screens/account_detail_screen_test.dart test/ui/screens/target_groups_screen_test.dart`. Expected: FAIL.
- [ ] **Step 3: Implement.** Wire `AccountsRepository` and `TargetGroupsRepository`, build the three screens with pull-to-refresh, inline rename/test toggle, danger-zone disconnect dialog, writing style form (`AutoDirectionText` fields), and target groups CRUD using an account picker limited to `access.inLimit`.
- [ ] **Step 4: Run** the tests above plus `flutter analyze`. Expected: PASS.
- [ ] **Step 5: Commit** `feat(mobile): add accounts list, detail, writing style, and target groups`.

### Task 11: Credentials connect with guides, discovery checklist, and pending connections

Resolves the mobile half of `docs/plans/2026-11-01-c3-telegram-agent-deferred.md`.

**Files:**
- Create: `mobile/lib/state/pending_connection.dart`, `mobile/lib/ui/screens/{connect_platform,connect_credentials,connect_confirm}_screen.dart`
- Modify: `mobile/lib/ui/screens/accounts_screen.dart`, `mobile/lib/ui/router.dart`, `mobile/lib/l10n/app_en.arb`, `docs/plans/2026-11-01-c3-telegram-agent-deferred.md`
- Test: `mobile/test/state/pending_connection_test.dart`, `mobile/test/ui/screens/connect_credentials_test.dart`

**Interfaces:**
- Produces: `PendingConnectionHolder` (strictly in-memory: `connectId`, `pendingId`, `platform`, `discovered`, `expiresAt`, `userId`); routes `/profile/accounts/connect`, `/profile/accounts/connect/:platform/credentials`, `/profile/accounts/connect/confirm`. All are owner-only: while acting for someone else they redirect to `/profile/accounts`.

- [ ] **Step 1: Write failing tests.** In `pending_connection_test.dart`, verify expiry, user mismatch, workspace switch, and sign-out clear the entry, and nothing writes to `PreferencesRepository`. In `connect_credentials_test.dart`, verify guide steps and external link render from `AgentDescriptor.guide`, empty discovery shows message with no `pending_id` and no cancel call, `credentials_invalid` renders the agent's message under the field it names (`fieldErrors`, Task 9), a `validation_failed` violation renders under its field, checklist confirms chosen accounts and shows how many were skipped because someone else has them (`ConfirmResponse.skipped_elsewhere`), and the pending list on `AccountsScreen` shows **Cancel** and **Start again** — never **Confirm**.
- [ ] **Step 2: Run** `flutter test test/state/pending_connection_test.dart test/ui/screens/connect_credentials_test.dart`. Expected: FAIL.
- [ ] **Step 3: Implement.** Build `PendingConnectionHolder`, platform picker (from `GET /platforms`), credentials form (guide + `url_launcher` link + `SchemaForm`), discovery checklist confirm/cancel screen, and pending connections section on `AccountsScreen`. Mark `docs/plans/2026-11-01-c3-telegram-agent-deferred.md` connection guide resolved.
- [ ] **Step 4: Run** the tests above plus `flutter analyze`. Expected: PASS.
- [ ] **Step 5: Commit** `feat(mobile): add credentials connect with guides, checklist, and pending connections`.

### Task 12: OAuth account connect and Android/iOS deep-link return

**Files:**
- Modify: `mobile/pubspec.yaml` (add `app_links`)
- Modify: `mobile/android/app/src/main/AndroidManifest.xml`, `mobile/ios/Runner/Info.plist`
- Create: `mobile/lib/data/deep_links/oauth_return_listener.dart`, `mobile/lib/ui/errors/oauth_result.dart`
- Modify: `mobile/lib/ui/screens/connect_platform_screen.dart`, `mobile/lib/ui/app.dart`, `mobile/lib/l10n/app_en.arb`
- Test: `mobile/test/data/deep_links/oauth_return_listener_test.dart`, `mobile/test/ui/errors/oauth_result_test.dart`

**Interfaces:**
- Produces: `OAuthReturnListener` listening to `app_links` for `{config.scheme}://oauth-done` only; parses `result=ok&connect_id=…` (fetches `GET /accounts/connect/{connect_id}`, populates `PendingConnectionHolder`, navigates to `/profile/accounts/connect/confirm`) or `result=error&code=…` (surfaces translated error). It takes the links as a `Stream<Uri>` so tests can feed it.
- Waiting: a link is held in memory until the gate is at the shell and `/me` is loaded, then handled once. This covers Android killing the app behind the browser. Sign-out and a server switch drop a held link. The same `connect_id` delivered twice is handled once.
- Workspace: the route is owner-only and whoever started the connection finishes it, so the listener returns to the own workspace before it fetches.
- A `404` from the fetch says the connection expired, with Start again.
- Produces: `oauthResultMessage(BuildContext, String? code)` with `oauth_result_*` ARB entries for `access_denied`, `provider_error`, `exchange_failed`, `scope_missing`, `discovery_failed`, `no_accounts`, `platform_unavailable`, `state_invalid`, `account_connected_elsewhere`, and `unknown` (any other or missing code). These are not `ErrorCode`s, so `messageFor` cannot translate them. Copy the texts from `oauthResult` in `web/src/i18n/en-US/accounts.json`.

- [ ] **Step 1: Write failing tests.** In `oauth_return_listener_test.dart`, verify valid `postit-dev://oauth-done?result=ok&connect_id=abc` fetches pending OAuth result and opens confirm screen, `result=error&code=account_connected_elsewhere` reports the translated message, and wrong scheme (`other://oauth-done`), wrong host (`postit-dev://auth/callback`), or missing params are ignored. Test a link that arrives before the session is restored opens the checklist after it is; one that arrives while acting for an owner returns to the own workspace and fetches with no `X-Postit-Act-As`; a repeat is ignored; one held at sign-out is dropped; a `404` shows the expired text. In `oauth_result_test.dart`, test that every code has its own text and an unknown one reads as `unknown`.
- [ ] **Step 2: Run** `flutter test test/data/deep_links/oauth_return_listener_test.dart test/ui/errors/oauth_result_test.dart`. Expected: FAIL.
- [ ] **Step 3: Implement.** Add `app_links`; in `AndroidManifest.xml` add `xmlns:tools`, override `net.openid.appauth.RedirectUriReceiverActivity` with `tools:node="replace"`. Replacing drops everything the libraries declared, so state it in full: `android:exported="true"`, `android:theme="@style/Theme.AppCompat.Translucent.NoTitleBar"`, and an intent filter with the `VIEW` action, the `DEFAULT` and `BROWSABLE` categories, and `<data android:scheme="${appAuthRedirectScheme}" android:host="auth"/>`. Then add an intent filter to `.MainActivity` with the same action and categories and `<data android:scheme="${appAuthRedirectScheme}" android:host="oauth-done"/>`, set `flutter_deeplinking_enabled = false`; in `Info.plist` set `FlutterDeepLinkingEnabled = false`. Wire OAuth start in `ConnectPlatformScreen` sending `return_to: '${config.scheme}://oauth-done'` and launching `authorize_url` with `LaunchMode.externalApplication`. Attach `OAuthReturnListener` in `PostitApp`.
- [ ] **Step 4: Run** `flutter test test/data/deep_links/ test/ui/errors/ test/ui/l10n_test.dart && flutter analyze`. Expected: PASS. Then run `flutter build apk --debug --flavor development --dart-define-from-file=config/development.json` and read the merged `AndroidManifest.xml` for `developmentDebug` under `build/app/intermediates/`. Expected: `RedirectUriReceiverActivity` appears once with host `auth`, its theme, and `exported="true"`; `MainActivity` has host `oauth-done`; no filter has the scheme without a host.
- [ ] **Step 5: Commit** `feat(mobile): add OAuth account connect and scoped oauth-done deep links`.

### Task 13: Email DNS check and finding catalog

Resolves the mobile half of `docs/plans/2026-10-30-c1-c2-contacts-email-agent-deferred.md`.

**Files:**
- Modify: `mobile/lib/l10n/app_en.arb`, `mobile/test/ui/l10n_test.dart`, `mobile/lib/ui/screens/account_detail_screen.dart`, `docs/plans/2026-10-30-c1-c2-contacts-email-agent-deferred.md`
- Create: `mobile/lib/ui/errors/dns_findings.dart`, `mobile/lib/ui/widgets/dns_check_section.dart`
- Test: `mobile/test/ui/widgets/dns_check_section_test.dart`

**Interfaces:**
- Produces: `dnsFindingCopy(BuildContext, DomainFinding, {required bool sentSelector}) -> ({String title, String guidance})`; `DnsCheckSection(accountId: String)` shown on `AccountDetailScreen` when `access.own` and the descriptor's `capabilities` contain `sender_domain_check`, as the web page does (zero platform ID literals).

- [ ] **Step 1: Write failing tests.** Add a completeness test in `l10n_test.dart` reading `DomainFindingCode` from `../backend/openapi.json` and asserting every code has non-empty ARB title/guidance entries (plus `dkim_unknown_no_selector` and `dkim_unknown_failed`). Create `dns_check_section_test.dart` testing selector submission, both `dkim_unknown` variants, `422 validation_failed` on `dkim_selector`, `429 rate_limited` wait message with the seconds from `ApiError.retryAfter` (60 when absent), and visibility: owner with the capability sees it; a delegate, and an account whose platform lacks the capability, do not.
- [ ] **Step 2: Run** `flutter test test/ui/l10n_test.dart test/ui/widgets/dns_check_section_test.dart`. Expected: FAIL.
- [ ] **Step 3: Implement.** Add all `dns_*` entries to `app_en.arb`, run `flutter gen-l10n`, build `dns_findings.dart` and `DnsCheckSection` using `StatusBadge` / design tokens, wire into `AccountDetailScreen`, and mark the C1/C2 deferred entry resolved.
- [ ] **Step 4: Run** `flutter test test/ui/l10n_test.dart test/ui/widgets/dns_check_section_test.dart && flutter analyze`. Expected: PASS.
- [ ] **Step 5: Commit** `feat(mobile): add DNS check section and DomainFindingCode catalog`.

### Task 14: Account CSV import

Resolves `docs/plans/2026-10-23-b3-credential-connection-deferred-done.md`.

**Files:**
- Modify: `mobile/pubspec.yaml` (add `file_picker`)
- Modify: `mobile/lib/data/repositories/accounts_repository.dart`, `mobile/lib/ui/screens/accounts_screen.dart`, `mobile/lib/ui/router.dart`, `mobile/lib/l10n/app_en.arb`, `docs/plans/2026-10-23-b3-credential-connection-deferred-done.md` (renamed to `-deferred-done.md`)
- Create: `mobile/lib/ui/screens/account_import_screen.dart`, `mobile/lib/data/files/csv_picker.dart`
- Test: `mobile/test/data/repositories/account_import_test.dart`, `mobile/test/data/files/csv_picker_test.dart`, `mobile/test/ui/screens/account_import_screen_test.dart`

**Interfaces:**
- Produces: `AccountsRepository.importCsv(platform, csv, {required bool commit})`, `getImport(id)`, `continueImport(id)`, `cancelImport(id)`; route `/profile/accounts/import/:platform` (owner-only, as Task 11's routes).
- Produces: `CsvPicker.pick() -> Future<PickedCsv?>` (`{ String name, String text }`), the only code that touches `file_picker`. The file holds credentials, and the picker copies it into the app cache (`copyToCache: false` skips the copy, but the plugin then cannot read the file). So `pick` reads the bytes into memory and calls `FilePicker.clearTemporaryFiles()` in a `finally`; it also calls it before picking, for a copy left when the app was killed. Bytes that are not UTF-8 throw `CsvNotUtf8`, shown as "Save the file as UTF-8 and try again." The screen keeps the text in widget state only and drops it once the import with `commit: true` is accepted or the screen closes.

- [ ] **Step 1: Write failing tests.** In `account_import_test.dart`, assert via `ScriptedAdapter` that `AccountsClient.import2` sends `Content-Type: text/csv` and decodes `202` `AccountImportDto`. In `account_import_screen_test.dart`, test dry run vs commit, 2s polling while `processing`, per-row report showing line numbers and codes without cell values, `awaiting_decision` Continue / Cancel buttons, and the `csv_invalid` and `payload_too_large` refusals. In `csv_picker_test.dart`, with a fake `FilePickerPlatform`, test the temporary files are cleared after a good read, a failed read, bytes that are not UTF-8, and a canceled pick.
- [ ] **Step 2: Run** `flutter test test/data/repositories/account_import_test.dart test/data/files/csv_picker_test.dart test/ui/screens/account_import_screen_test.dart`. Expected: FAIL.
- [ ] **Step 3: Implement.** Add `file_picker` and its `file_picker_platform_interface` (dev, for the fake), write `CsvPicker`, wire repository methods over `AccountsClient.import2`, build `AccountImportScreen` (owner only, credential platforms only), and mark the entry resolved in `docs/plans/2026-10-23-b3-credential-connection-deferred-done.md` with this task's number. `git mv` that file to `docs/plans/2026-10-23-b3-credential-connection-deferred-done.md` and update every link to the old name, contract 03's D6 section included (`git grep -n b3-credential-connection-deferred`).
- [ ] **Step 4: Run** the tests above plus `flutter test test/ui/no_platform_ids_test.dart test/ui/l10n_test.dart` and `flutter analyze`. Expected: PASS.
- [ ] **Step 5: Commit** `feat(mobile): add account CSV import`.

---

## Finishing the branch

Done once by whoever runs the plan, after Task 14 and the final review. Never inside a subagent task.

- [ ] **Step 1: Run the branch gate** from `mobile/` in PowerShell. This slice changes the theme, gate, router, and HTTP layer under every screen, so it is the one full suite run.
  ```powershell
  dart format --output=none --set-exit-if-changed lib/main.dart lib/data lib/state lib/ui test integration_test
  flutter analyze
  flutter test
  flutter build apk --debug --flavor development --dart-define-from-file=config/development.json
  ```
  Expected: all four exit 0.
- [ ] **Step 2: Write `docs/plans/2026-12-27-d6a-design-workspace-accounts-verification.md`** with the human checks. Each entry gives the item, why an agent cannot do it, and its trigger:
  1. On an Android device or emulator, connect the mock OAuth account and return to the checklist, once normally and once after force-stopping the app while the browser is open; sign in and out still work, with no app chooser. Trigger: before merging D6a.
  2. On a fresh install, the server screen appears once; switch to a second host and back. Trigger: when a second host exists (plan 03 G1 at the latest).
  3. Look at every D6a screen in light and dark on a phone and at 600px or wider. Trigger: before merging D6a.
  4. On an iOS device or simulator, sign in and return from the mock OAuth sign-in. Trigger: when a Mac is available, D6d at the latest.
- [ ] **Step 3: Update the docs.** In `AGENTS.md` "Project state", record D6a and drop "no mobile screens yet (D6)". In contract 03's Phase D6, add an "As built (D6a)" note: the server screen, the nested routes, the act-as interceptor's position, and the device zone rule.
- [ ] **Step 4: Write `docs/plans/2026-12-27-d6a-design-workspace-accounts-deferred.md`** only if an issue truly cannot be fixed in this slice. The placeholder screens need no entry: the spec gives them to D6b and D6d.
- [ ] **Step 5: Commit** `docs(plans): record D6a verification and as-built notes`.

---

## Verification

- All D6a unit, widget, LTR/RTL, access-level, OpenAPI catalog completeness, and `no_platform_ids` tests pass.
- `flutter analyze`, `dart format`, and the development debug APK build succeed.
- Human checks for D6a are in `docs/plans/2026-12-27-d6a-design-workspace-accounts-verification.md`, committed with the branch ("Finishing the branch", Step 2).
- The B3 and B6 deferred files end in `-deferred-done.md`, and nothing links to their old names.
