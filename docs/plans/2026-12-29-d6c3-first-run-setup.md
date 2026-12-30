# D6c-3 Mobile first-run setup Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** The last third of the D6c slice: a new mobile user walks through first-run setup (time zone, brand, first account, AI provider) and finds what is left in a Home checklist.

**Architecture:** All work lives inside `mobile/` with zero backend changes and zero new pub dependencies. Setup state comes from `PreferencesDto.setupCompletedAt` and `checklistDismissed`; the wizard and the checklist share one derived list of steps. `/setup` is a top-level, owner-only route outside the tab shell. The connect and add-provider flows return to it through an in-memory path that the router drops as soon as the user is anywhere else.

**Tech Stack:** Flutter 3.50.1, Dart ^3.14.0, Riverpod 3, go_router 18, Dio 5, `shared_preferences`, `intl`, `lucide_icons_flutter`, `timezone`, `url_launcher` (no new dependencies).

**Spec:** `docs/specs/2026-12-27-d6-mobile-publishing-ui-design.md` (read with `docs/contracts/03. publishing roadmap.md` Phases D2, C1, C2, D4c, D4d, and D6, "As built (D4c)" and "As built (D4d)", and `docs/design/system/README.md`, `components/MobileApp/README.md`, `components/MobileApp/preview.html`).

**Order:** needs `2026-12-29-d6c1-ai-drafting.md` merged (`aiPresetsProvider`, `aiProvidersProvider`, `AiAddProviderScreen`, the harness's `aiPresets`). Independent of `2026-12-29-d6c2-contacts-email.md`.

**Work branch:** `feat/mobile-first-run-setup`. Every subagent dispatch names it.

## Global Constraints

- US English in code, ARB keys, copy, docs, and commits.
- Run Flutter commands from `mobile/` in PowerShell:
  - `flutter gen-l10n` after editing `mobile/lib/l10n/app_en.arb`
  - `dart format --output=none --set-exit-if-changed lib/main.dart lib/data lib/state lib/ui test integration_test`
  - `flutter analyze`
  - `flutter test <paths>` for the files a task names, plus every existing test file covering a file the task changed. Any task that edits `app_en.arb` also runs `test/ui/l10n_test.dart`. No task runs the whole suite; it runs once in "Finishing the branch".
- Never edit `mobile/lib/api/` by hand.
- No platform ID literal and no AI preset key literal (`gemini`, `openai`, `anthropic`, `openrouter`, `routellm`, `minimax`, `moonshot`, `nvidia`, `deepseek`, `zai`, `ollama`, `llamacpp`, `vllm`, `lmstudio`) in `mobile/lib/` outside tests; `mobile/test/ui/no_platform_ids_test.dart` must stay green. Preset names, guide links, notes, and local availability come from `GET /api/v1/ai/presets`; direct/email behavior comes from `AgentDescriptor.kind == AgentKind.direct` and `FormatId.htmlEmail`, never from a platform ID.
- **AI may be absent from the server.** The AI step and checklist item exist only when `GET /api/v1/ai/presets` answers with a catalog, never by a build flag.
- **Generated enums are sealed classes.** `FooDto` has `FooDtoKnown(value)` and `FooDtoUnknown(rawValue)`; the Dart enum with `.values` is `FooDtoValue`. There is no `FooDto.values`. Every label, tone, and icon function handles the unknown case with a generic fallback.
- **The web app is the behavioral reference.** Each task names the web files it ports and their tests. Read them first. Where this plan is silent, do what the web does; where they differ, this plan wins.
- **User content keeps its own direction.** Set `textDirection: contentDirection(text)` on the brand fields.
- **Avoid Riverpod cycles and paused-tab surprises.** `apiDioProvider` never reads a provider that depends on `apiDioProvider`. Workspace-scoped providers watch `activeWorkspaceOwnerIdProvider`; `aiPresetsProvider` watches `activeServerUrlProvider` and `sessionStateProvider` only (never `activeWorkspaceOwnerIdProvider`, since `GET /ai/presets` is workspace-independent and excluded from `X-Postit-Act-As` in `act_as.dart`).
- Touch targets >= 48px; motion respects `MediaQuery.disableAnimationsOf(context)`; test direction-sensitive widgets/screens in both `TextDirection.ltr` and `TextDirection.rtl`, and gate-sensitive screens across all 5 access levels (`owner`, `view`, `edit`, `publish`, limited account scope).
- Commit trailer: `Co-Authored-By: <model that did the work> <noreply@anthropic.com>`.

## Review Focus

1. **First-run setup vs `adoptDeviceTimezone()`:** the device zone is not saved while `setupCompletedAt == null`, so the time zone step is not done before the user sees it; completing setup with no saved zone then adopts the device zone. (Task 1)
2. **An abandoned return path:** opening the connect flow from setup, leaving it for another screen, and connecting an account later ends on `/profile/accounts`, never back in `/setup`. (Task 2)
3. **Coming back:** connecting by credentials or OAuth, canceling the connection, and adding an AI provider from `/setup` all return to `/setup`. (Task 2)
4. **Leaving setup:** "Do this later" and Android Back both go to Home, keep the checklist, and do not redirect again in the same run. (Tasks 2, 3)
5. **Slow or failed loads:** while AI availability loads, the wizard waits, so its steps never change under the user; when it fails, the AI step is left out; any other failure offers retry. Delegates and pending users never see setup or the checklist. (Tasks 1, 2, 3)

## Deferred items pulled in

- None. Every `docs/plans/*-deferred.md` file was checked: all D6-triggered entries (B3 CSV import, B4 media streaming, B6 delegation PATCH, C1/C2 DNS findings mobile half, C3 connection guide mobile half) were resolved in D6a and D6b.

## Decisions taken in this plan

- **Route:** `/setup`, top level and signed-in, redirects to `/home` when `!ownWorkspace`. It is not in `_keepOnSwitch`, so a workspace switch goes to `/home`.
- **Shared `ZonePickerSheet`:** extract `_ZonePickerSheet` out of `preferences_screen.dart` into `mobile/lib/ui/widgets/zone_picker_sheet.dart` so `PreferencesScreen` and `SetupWizardScreen` share one searchable IANA zone picker.
- **Test harness defaults (`mobile/test/helpers/harness.dart`):** `pumpApp` gains `bool autoSetup = false`, which overrides `setupSessionHandledProvider` to start `true`, so existing tests land on `/home`; setup tests pass `autoSetup: true`. Its `zone` becomes `String? zone = 'UTC'`, and `null` leaves the real `zoneProvider` in place: the override would hide the device zone and a zone just saved, so the time zone tests pass `zone: null` and override `deviceZoneProvider`. `fakePreferences` in `mobile/test/helpers/fake_users.dart` gains `DateTime? setupCompletedAt` (a completed setup by default: `DateTime.utc(2026, 11, 1, 10)`), `bool setupPending = false` (sends `setupCompletedAt: null`), and `bool checklistDismissed = true`, so existing tests that open Home see no checklist card and make no new request; checklist tests pass `checklistDismissed: false`.
- **In-memory state resets itself:** both setup providers watch `activeServerUrlProvider` and the session status, and the return path also watches `activeWorkspaceOwnerIdProvider`, as `PendingConnectionNotifier` does. `app.dart`, `server.dart`, and `workspace.dart` do not change.

## File Structure

| Area | Files |
|---|---|
| State | `mobile/lib/state/{setup,user_preferences,gate}.dart` |
| Setup UI | `mobile/lib/ui/screens/setup_wizard_screen.dart`, `mobile/lib/ui/widgets/{setup_checklist_card,zone_picker_sheet}.dart` |
| Integration & routing | `mobile/lib/ui/router.dart`, `mobile/lib/ui/screens/{shell,home,preferences,connect_confirm,ai_add_provider,brand_profile}_screen.dart`, `mobile/lib/l10n/app_en.arb`, `mobile/test/helpers/{harness,fake_users}.dart` |

---

### Task 1: Setup state, preferences, and the shared zone picker

**Files:**
- Create: `mobile/lib/state/setup.dart`, `mobile/lib/ui/widgets/zone_picker_sheet.dart`
- Modify: `mobile/lib/state/user_preferences.dart`, `mobile/lib/ui/screens/preferences_screen.dart` (use `ZonePickerSheet`), `mobile/test/helpers/{harness,fake_users}.dart`
- Test: `mobile/test/state/setup_state_test.dart`, `mobile/test/state/user_preferences_test.dart`

**Port from:** `web/src/features/setup/{checklist,useSetupData,returnPath}.ts` and their tests, `web/src/features/me/useAdoptTimeZone.ts`.

**Interfaces:**
- Consumes: D6c-1 (`aiPresetsProvider`, `aiProvidersProvider`), `brandProfileProvider`, `accountsProvider`, `deviceZoneProvider`.
- Produces in `user_preferences.dart`:
  - `Future<void> completeSetup()`: sends `UpdatePreferences(setupCompleted: true)`; then, while `ref.mounted` and the returned `PreferencesDto.timezone == null`, resets `_adoptionAttempted = false` and awaits `adoptDeviceTimezone()`, which catches its own errors and so cannot fail this call.
  - `Future<void> dismissChecklist()`: sends `UpdatePreferences(checklistDismissed: true)`.
  - `adoptDeviceTimezone()` now returns early when `current.timezone != null || current.setupCompletedAt == null` (matching web `useAdoptTimeZone.ts`, so first-run setup's Step 1 stays undone until the user confirms or finishes setup).
- Produces in `state/setup.dart`:
  - `enum SetupStepId { language, brand, account, ai }`
  - `class SetupChecklistItem { const SetupChecklistItem({required this.id, required this.done, required this.route}); ... }`
  - `List<SetupChecklistItem> deriveChecklistItems({required PreferencesDto prefs, required BrandProfileDto brand, required int accountsCount, required int? providersCount})`:
    - `language`: `done = prefs.setupCompletedAt != null || prefs.timezone != null`, route `'/profile/preferences'`
    - `brand`: `done = brand.id != null`, route `'/profile/brand'`
    - `account`: `done = accountsCount > 0`, route `'/profile/accounts/connect'`
    - `ai`: included only when `providersCount != null`; `done = providersCount > 0`, route `'/profile/ai/new'`
  - `bool isSetupFlowPath(String path)`: true for `/setup`, `/profile/ai/new`, `/profile/accounts/connect`, and anything under `/profile/accounts/connect/`. The first-run redirect never fires on these, and a return path never outlives them.
  - `class SetupReturnPath`: a plain mutable object, not a notifier, so the router's listener may clear it at any time (like `WorkspaceSwitchTarget`). `setForSetup()`, `String? take()` (returns `'/setup'` once and clears), `clear()`. It can hold no other path. `setupReturnPathProvider = Provider<SetupReturnPath>`.
  - `setupSessionHandledProvider`: `NotifierProvider<SetupSessionHandled, bool>` (starts `false`; `markHandled()`).
  - `class SetupData { PreferencesDto prefs; BrandProfileDto brand; List<SetupChecklistItem> items; }` and `setupDataProvider`: `Provider.autoDispose<AsyncValue<SetupData>>` over `userPreferencesProvider`, `brandProfileProvider`, `accountsProvider`, and `aiPresetsProvider` (read directly, because `aiAvailableProvider` cannot tell loading from an error). In this order:
    - an error of preferences, brand profile, or accounts is the error, even while presets still load, so a slow presets request cannot hide it behind a spinner;
    - loading while any of the four is an `AsyncLoading`, `aiPresetsProvider` included. Match the type, not `hasValue`: a refresh after `invalidate` stays an `AsyncData` and changes nothing here, while an `AsyncLoading` can still hold the value of the workspace before this one;
    - `accountsCount` leaves out `AccountStatusDto.disconnected` accounts: `accountsProvider` holds them too once the user turns on "show disconnected" on Accounts;
    - presets `AsyncData(null)` or an error -> `providersCount: null`, so there is no AI step;
    - presets with a catalog -> also watches `aiProvidersProvider`: its loading and error count like the others.
  - `void retrySetupData(WidgetRef ref)`: invalidates each of the sources that has an error. `setupDataProvider` only derives from them, so invalidating it sends nothing.

- [ ] **Step 1: Write failing tests.** In `setup_state_test.dart`: `deriveChecklistItems` derives each item, `language` ticks on a non-null `timezone` (`UTC` included) or `setupCompletedAt`, `ai` is omitted when `providersCount == null`; `isSetupFlowPath` accepts the four forms above and refuses `/home`, `/profile/accounts`, `/profile/accounts/a1`, `/profile/accounts/connected`, and `/profile/ai`; `SetupReturnPath.take()` answers once, and is empty after a sign-out, a server switch, and a workspace switch; `setupSessionHandledProvider` resets on sign-out and server switch; `setupDataProvider` is loading while presets load, has three items on a presets `404` and on a presets `500`, has four with a catalog, leaves the account item undone when every account is disconnected, and is an error when the brand profile fails, also while presets still load; `retrySetupData` sends a new request for the failed source only. In `user_preferences_test.dart` (its `_FakeMe.updatePreferences` first learns `setupCompleted` and `checklistDismissed`): existing adoption tests use a completed setup; `adoptDeviceTimezone()` sends nothing while `setupCompletedAt == null`; `completeSetup()` sends `setup_completed: true`, then `device_timezone` only when no zone is saved; `dismissChecklist()` sends `checklist_dismissed: true`.
- [ ] **Step 2: Run** `flutter test test/state/setup_state_test.dart test/state/user_preferences_test.dart`. Expected: FAIL.
- [ ] **Step 3: Implement** `state/setup.dart`, the `user_preferences.dart` changes, `ZonePickerSheet` (moved, not copied), and the harness and `fakePreferences` defaults.
- [ ] **Step 4: Run** the tests above plus `flutter test test/ui/screens/preferences_screen_test.dart test/ui/screens/shell_screen_test.dart test/ui/screens/home_screen_test.dart && flutter analyze`. Expected: PASS.
- [ ] **Step 5: Commit** `feat(mobile): add setup state and hold back the device zone until setup is done`.

---

### Task 2: Setup wizard, first-run redirect, and return path

**Files:**
- Create: `mobile/lib/ui/screens/setup_wizard_screen.dart`
- Modify: `mobile/lib/ui/router.dart` (`/setup`, and clearing the return path in `track()`), `mobile/lib/state/gate.dart` (`/setup` redirects to `/home` when `!ownWorkspace`), `mobile/lib/ui/screens/shell_screen.dart` (first-run redirect), `mobile/lib/ui/screens/connect_confirm_screen.dart`, `mobile/lib/ui/screens/ai_add_provider_screen.dart`, `mobile/lib/l10n/app_en.arb`
- Test: `mobile/test/ui/screens/setup_wizard_screen_test.dart`, `mobile/test/ui/screens/connect_credentials_test.dart` (holds the `ConnectConfirmScreen` tests), `mobile/test/data/deep_links/oauth_return_listener_test.dart`, `mobile/test/ui/screens/ai_add_provider_screen_test.dart`, `mobile/test/state/gate_test.dart`

**Port from:** `web/src/features/setup/SetupWizard.tsx`, `web/src/features/setup/useSetupRedirect.ts`, `SetupWizard.test.tsx`.

**Interfaces:**
- Consumes: Task 1 (`setupDataProvider`, `isSetupFlowPath`, `setupReturnPathProvider`, `setupSessionHandledProvider`, `completeSetup()`, `ZonePickerSheet`), `zoneProvider`, `brandProfileRepositoryProvider`, `meProvider`, `workspaceAccessProvider`, `LanguageSwitch`.
- Produces in `setup_wizard_screen.dart` (`/setup`):
  - A spinner while `setupDataProvider` loads, `LoadError` with `retrySetupData` on its error; "Do this later" works in both.
  - Resumes at the first undone step (the last step when all are done), captured once the data loads, so saving a step never jumps. Clears a stale return path and marks setup handled for this run when it opens, in a post-frame callback: a provider must not change while widgets build.
  - Steps:
    1. `language`: `LanguageSwitch(persist: true)` (when `AppLocale.multilingual`) + current zone button opening `ZonePickerSheet` (preselected to the shown zone). The state holds `String? _pickedZone`, `null` until the user picks one, and shows `_pickedZone ?? ref.watch(zoneProvider)`: the device zone arrives asynchronously, so a zone read once on load could freeze at `UTC`. Next saves the shown zone with `updateTimezone`.
    2. `brand`: description, audience, offerings (each a `TextField` with `textDirection: contentDirection(text)`), prefilled from the loaded profile; Next saves the trimmed texts when any of them is non-empty after `trim()` (keeping `avoidWords`, `examples`, `defaultLanguage`) and invalidates `brandProfileProvider`, else advances. `/setup` is outside the tab shell, but the wizard's own `setupDataProvider` keeps that provider alive, so without the refresh the brand step would stay undone.
    3. `account`: shows done banner when `done`, plus "Connect an account" button setting `setupReturnPathProvider.setForSetup()` and navigating to `/profile/accounts/connect`.
    4. `ai` (present only when `items` has it): shows done banner when `done`, plus "Add an AI provider" button setting `setupReturnPathProvider.setForSetup()` and navigating to `/profile/ai/new`.
  - Controls: Next / Finish (`completeSetup()` -> `/home`), Skip (step), "Skip setup" (`completeSetup()` -> `/home`), and "Do this later" in the AppBar (-> `/home`, leaving `setupCompletedAt == null`). A failed save shows `messageFor` and stays on the step.
  - `PopScope(canPop: false)` makes Android Back the same as "Do this later": `go('/setup')` leaves nothing beneath it, so Back would otherwise close the app.
- Return path:
  - `ConnectConfirmScreen`: Done and a successful Cancel both go to `setupReturnPathProvider.take() ?? '/profile/accounts'`.
  - `AiAddProviderScreen`: after the create and its one test, while still mounted, goes to `take()` or else `/profile/ai/${created.id}` as before.
  - `router.dart`: `track()` clears the return path whenever the current `uri.path` (not the full URI it stores, whose query would never match) is not `isSetupFlowPath`. It reads `setupReturnPathProvider` inside `track()`; watching it in `routerProvider` would rebuild the router. This covers a tab tap, Back, and a deep link alike.
- First-run redirect in `ShellScreen`: fires once per app run (`!setupSessionHandled`) when `access.own`, `me.status == StatusDto.active`, preferences are loaded with `setupCompletedAt == null`, and the current path is not `isSetupFlowPath`. It runs in a post-frame callback, which checks `mounted` and all of these again, marks it handled, then calls `context.go('/setup')`.

- [ ] **Step 1: Write failing tests.** In `setup_wizard_screen_test.dart` (with `autoSetup: true` and `setupPending: true`): the redirect fires once; resumes at the first undone step; with `zone: null`, a device zone that resolves after the step opened is shown and saved, and a picked zone wins over it; whitespace-only brand fields send nothing, saved ones are trimmed, and an existing profile is prefilled; saving the zone and the brand advances, and the brand save keeps `avoidWords`, `examples`, and `defaultLanguage` and reloads `brandProfileProvider`; "Do this later" and Android Back (`tester.binding.handlePopRoute()`) each go to `/home`, send nothing, and are not redirected again; "Skip setup" and Finish send `setup_completed: true`; three steps when presets answer `404` or fail; no step shows while presets load; a failed load offers retry; pending users and delegated workspaces are never redirected; no redirect from `/profile/accounts/connect` or `/profile/ai/new`; LTR and RTL. For the return path: from the account step, Confirm then Done ends on `/setup`, and so does Cancel; **from the account step to the connect screen, then the Home tab, then a normal connection ends on `/profile/accounts`**; connecting outside setup ends on `/profile/accounts`. In `oauth_return_listener_test.dart`: an OAuth return started from setup ends on `/setup` after Done. In `ai_add_provider_screen_test.dart`: with the return path set, a create ends on `/setup` with exactly one test request; without it, on the provider's page. In `gate_test.dart`: `/setup` with `ownWorkspace: false` goes to `/home`.
- [ ] **Step 2: Run** `flutter test test/ui/screens/setup_wizard_screen_test.dart test/ui/screens/connect_credentials_test.dart test/data/deep_links/oauth_return_listener_test.dart test/ui/screens/ai_add_provider_screen_test.dart test/state/gate_test.dart`. Expected: the new tests FAIL.
- [ ] **Step 3: Implement** ARB keys + `flutter gen-l10n`, the wizard, the route and gate, the redirect, and the return-path wiring.
- [ ] **Step 4: Run** the tests above plus `flutter test test/ui/screens/shell_screen_test.dart test/ui/screens/home_screen_test.dart test/ui/workspace_paths_test.dart test/state/server_switch_test.dart test/state/workspace_test.dart test/ui/l10n_test.dart test/ui/no_platform_ids_test.dart && flutter analyze`. Expected: PASS.
- [ ] **Step 5: Commit** `feat(mobile): add the first-run setup wizard`.

---

### Task 3: Home setup checklist and D6c-3 access matrix

**Files:**
- Create: `mobile/lib/ui/widgets/setup_checklist_card.dart`
- Modify: `mobile/lib/ui/screens/home_screen.dart`, `mobile/lib/ui/screens/brand_profile_screen.dart` (refresh after a save), `mobile/lib/l10n/app_en.arb` (keys start with `setup_checklist_`: `checklist_*` already belongs to choosing the accounts to connect)
- Test: `mobile/test/ui/widgets/setup_checklist_card_test.dart`, `mobile/test/ui/screens/brand_profile_screen_test.dart`, `mobile/test/ui/screens/d6c3_access_test.dart` (follow `d6b_access_test.dart`), `mobile/test/ui/screens/home_screen_test.dart`

**Port from:** `web/src/features/setup/SetupChecklist.tsx` and "the checklist" in `SetupWizard.test.tsx`.

**Interfaces:**
- Consumes: Task 1 (`setupDataProvider`, `dismissChecklist()`), `workspaceAccessProvider`.
- Produces `SetupChecklistCard`:
  - Mounted on `HomeScreen` above "Up next". Shows only when `access.own`, the data is loaded, `!prefs.checklistDismissed`, and an item is undone; it checks `access.own` and `userPreferencesProvider` first, and watches `setupDataProvider` only for an owner whose loaded preferences have `checklistDismissed == false`, so a delegated workspace or a dismissed checklist loads no brand profile or AI providers for a card that never shows.
  - Lists undone items linking to their routes, plus "Dismiss" (`dismissChecklist()`, disabled while saving, with an error text on failure). Loading and load errors show nothing: Home stays usable.
  - A link from here does not set the return path.
  - Home's pull to refresh also invalidates `brandProfileProvider` and `aiProvidersProvider`, which loads them only while the card watches them. It leaves `userPreferencesProvider` alone: a failed reload would make `zoneProvider` drop the saved zone for the device's.
- `BrandProfileScreen._save()` invalidates `brandProfileProvider` after a successful save, also when the user left the screen while it ran (take the provider container before the `await`). The reload must not disturb the form: its key drops `value.id` (the first save changes it from `new` to the new ID, which would rebuild the form and lose the "Saved" text and anything typed since), and a failed reload keeps the form instead of showing `LoadError`. A reload after `invalidate` stays an `AsyncData`, so only the failure needs care. Do not decide it with `profile.value != null` or `hasValue`: after a workspace switch, `AsyncLoading` and `AsyncError` still hold the profile of the workspace before, `/profile/brand` stays open on a switch, and the form would show and could save one owner's brand in another's workspace. The screen remembers the owner of its last `AsyncData` and keeps the form through an error only while that owner is still the active one.

- [ ] **Step 1: Write failing tests.** In `setup_checklist_card_test.dart`: lists the undone items and opens their routes; Dismiss sends `checklist_dismissed: true` and hides the card; hidden when all are done, when dismissed, and while loading; a dismissed checklist sends no request for the brand profile or AI providers; saving the brand from the checklist's link and going back to Home removes the brand item; no AI item on a presets `404`; LTR and RTL. In `d6c3_access_test.dart`, for all 5 callers (`owner`, `view`, `edit`, `publish`, limited `publish` delegate): only the owner is redirected to `/setup`, can open it, and sees the checklist. In `brand_profile_screen_test.dart`: the first save (no `id` before it) reloads the provider and keeps the form, its "Saved" text, and later typing; a failed reload keeps the form; after a workspace switch whose load is slow or fails, the first workspace's brand is never shown. In `home_screen_test.dart`: pull to refresh reloads the brand profile while the card shows, and sends nothing for it when the checklist is dismissed.
- [ ] **Step 2: Run** `flutter test test/ui/widgets/setup_checklist_card_test.dart test/ui/screens/d6c3_access_test.dart test/ui/screens/brand_profile_screen_test.dart`. Expected: FAIL.
- [ ] **Step 3: Implement** ARB keys + `flutter gen-l10n`, `SetupChecklistCard`, its place on `HomeScreen`, and the refresh in `BrandProfileScreen`.
- [ ] **Step 4: Run** the tests above plus `flutter test test/ui/screens/home_screen_test.dart test/ui/l10n_test.dart test/ui/no_platform_ids_test.dart && flutter analyze`. Expected: PASS.
- [ ] **Step 5: Commit** `feat(mobile): add the Home setup checklist`.

---

## Finishing the branch

Done once by whoever runs the plan, after Task 3 and the final review. Never inside a subagent task.

- [ ] **Step 1: Run the full mobile gate** from `mobile/` in PowerShell:
  ```powershell
  dart format --output=none --set-exit-if-changed lib/main.dart lib/data lib/state lib/ui test integration_test
  flutter analyze
  flutter test
  flutter build apk --debug --flavor development --dart-define-from-file=config/development.json
  ```
  Expected: all four exit 0.
- [ ] **Step 2: Write `docs/plans/2026-12-29-d6c3-first-run-setup-verification.md`** with the human checks (item, why an agent cannot do it, trigger):
  1. Sign in as a fresh user with `setup_completed_at == null`: confirm the first-run setup wizard opens once, step through time zone and brand profile, jump from the wizard to connect an account (credential and mock OAuth) and add an AI provider verifying both return to `/setup`, start a connection from the wizard, leave it for Home, then connect an account normally and confirm it ends on Accounts, test Android Back and "Do this later" leaving the Home checklist visible and "Dismiss" hiding it, and confirm a delegated workspace never shows setup or the checklist. Trigger: before merging D6c-3.
  2. Walk the Setup wizard and the Home checklist in light and dark on a phone and at >= 600px, checking contrast, 48px touch targets, overflow, and RTL mirroring. Trigger: before merging D6c-3.
- [ ] **Step 3: Update docs.** Update `AGENTS.md` ("Project state": record D6c-3, and D6c complete once all three plans are merged) and `docs/contracts/03. publishing roadmap.md` (add an "As built (D6c-3)" note under Phase D6: first-run setup, its return path, and the Home checklist; and in "As built (D6a)", "Device zone rule", replace "adopts the device zone once on sign-in" with adopting it once setup is finished or skipped, `setup_completed_at != null`).
- [ ] **Step 4: Write `docs/plans/2026-12-29-d6c3-first-run-setup-deferred.md`** only if an issue truly cannot be fixed in this slice. Do not list D6d items already assigned in the D6 spec.
- [ ] **Step 5: Commit** `docs(plans): record D6c-3 verification and as-built notes`.

---

## Verification

- All D6c-3 unit, widget, LTR/RTL, and access matrix tests pass.
- `dart format`, `flutter analyze`, `flutter test`, and the development debug APK build succeed.
