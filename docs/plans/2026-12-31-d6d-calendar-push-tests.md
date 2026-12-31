# D6d Mobile calendar, push notifications, polling fallback, and tests Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** The final slice of D6: the mobile publishing calendar (Agenda, Month, Week, and Work week views in the user's time zone with long-press drag-reschedule and Move to…), Android UnifiedPush with RFC 8291 decryption and tap deep-linking, the WorkManager/BGAppRefreshTask polling fallback with the one-time ntfy hint, composer golden tests in LTR and RTL, and the opt-in integration test against the dev compose stack.

**Architecture:** All work lives inside `mobile/` with zero backend changes, in the existing `data/` -> `state/` -> `ui/` layers. Four vetted packages from the D6 spec join `mobile/pubspec.yaml` (`table_calendar`, `unifiedpush`, `workmanager`, `flutter_local_notifications`), each sitting behind a thin injectable gateway so widget and unit tests never touch platform channels. Calendar views convert instants to wall-clock dates in `zoneProvider`, reuse `RescheduleSheet` with `CalendarItemDto.etag`, and overlay in-flight moves until refetch lands. Push registration runs on Android only; iOS and Android devices without a distributor fall back to periodic `GET /api/v1/notifications/unread-count` polling with `If-None-Match`.

**Tech Stack:** Flutter 3.50.1, Dart ^3.14.0, Riverpod 3, go_router 18, Dio 5, `shared_preferences`, `flutter_secure_storage`, `intl`, `lucide_icons_flutter`, `timezone`, `table_calendar`, `unifiedpush`, `workmanager`, `flutter_local_notifications`.

**Spec:** `docs/specs/2026-12-27-d6-mobile-publishing-ui-design.md` (read with `docs/contracts/03. publishing roadmap.md` Phases D1, D5, and D6, "Notifications and push", "As built (D5)", "As built (redesign, decided 2026-12-28)", and `docs/design/system/README.md`, `components/MobileApp/README.md`, `components/Calendar/README.md`).

**Order:** independent of `2026-12-29-d6c3-first-run-setup.md` (calendar, push, polling, and goldens share no code with D6c-3). `AGENTS.md` and `03. publishing roadmap.md` mark D6 complete only once both D6c-3 and D6d are merged; if D6c-3 lands first, `mobile/integration_test/d6_publishing_test.dart` handles `/setup` when it appears.

**Work branch:** `feat/mobile-calendar-push`. Every subagent dispatch names it.

## Global Constraints

- US English in code, ARB keys, copy, docs, and commits.
- Run Flutter commands from `mobile/` in PowerShell:
  - `flutter pub get` after editing `mobile/pubspec.yaml` (commit the updated `mobile/pubspec.lock`: CI's `cli-macos` job runs `flutter pub get --enforce-lockfile`)
  - `flutter gen-l10n` after editing `mobile/lib/l10n/app_en.arb`
  - `dart format --output=none --set-exit-if-changed lib/main.dart lib/data lib/state lib/ui test integration_test`
  - `flutter analyze`
  - `flutter test <paths>` for the files a task names, plus every existing test file covering a file the task changed. Any task that edits `app_en.arb` also runs `test/ui/l10n_test.dart`. No task runs the whole suite; it runs once in "Finishing the branch".
- Never edit `mobile/lib/api/` by hand.
- No platform ID literal and no AI preset key literal in `mobile/lib/` outside tests; `mobile/test/ui/no_platform_ids_test.dart` must stay green.
- **No secrets on disk or in logs.** Never persist or log a push endpoint URL, `p256dh`, `auth`, or decrypted push message body. `PreferencesRepository` may store only the server-assigned `endpointId` UUID (and which server URL it belongs to) so sign-out and server switch can call `DELETE /api/v1/me/push-endpoints/{id}`.
- **Generated enums are sealed classes.** `CalendarKindDto` has `CalendarKindDtoKnown(value)` and `CalendarKindDtoUnknown(rawValue)`; ignore any item whose `kind != CalendarKindDto.job`. Every label, glyph, and color helper handles unknown enum values safely.
- **Preference time zone is authoritative.** Saved `timezone` (`UTC` included) governs day boundaries, today highlight, headers, drag targets, and schedule times; while `userPreferencesProvider` is loading, the calendar shows a spinner and never flashes in another zone. Pass plain `DateTime.utc(y, m, d)` calendar dates into `TableCalendar` so the widget never leaks the device's local time zone.
- **The web app is the behavioral reference** for calendar range math, pending move overlays, move result classification, work-week hidden post counts, and post details. Where the D6 spec differs from the web redesign (Agenda default, 30-day chunks with "Show more", long-press drag-reschedule), the D6 spec and this plan win.
- **User content keeps its own direction.** Render `textHead`, full post text, account names, and campaign names with `AutoDirectionText` (or `isolate` inside translated sentences).
- **Avoid Riverpod cycles, plugin calls in tests, and leaked timers.** `apiDioProvider` never reads a provider that depends on `apiDioProvider`. Workspace-scoped calendar providers watch `activeWorkspaceOwnerIdProvider`; push and notifications providers are self-scoped (never watch `activeWorkspaceOwnerIdProvider`, since `/push`, `/me/push-endpoints`, and `/notifications` are excluded from `X-Postit-Act-As` in `act_as.dart`). Every periodic timer uses `publishSchedulerProvider` and cancels in `ref.onDispose`. `pumpApp` in `test/helpers/harness.dart` overrides push, local notifications, and polling gateways with inert fakes by default so existing tests never touch platform channels.
- **Keep iOS builds green.** `unifiedpush` is invoked only when `platformProvider == MobilePlatform.android`. Never add `networkSecurityConfig` or dev trust assets to `qa` or `production` builds.
- Touch targets >= 48px; motion respects `MediaQuery.disableAnimationsOf(context)`; test direction-sensitive screens in both `TextDirection.ltr` and `TextDirection.rtl`, and gate-sensitive screens across all 5 access levels (`owner`, `view`, `edit`, `publish`, limited `publish` account scope).
- Commit trailer: `Co-Authored-By: <model that did the work> <noreply@anthropic.com>`.

## Review Focus

1. **Time zone and week integrity on the calendar:** `TableCalendar` receives only `DateTime.utc(y, m, d)` calendar dates derived from `wallTime(instant, zone)`; a user with `timezone: 'Asia/Tokyo'` or `'America/New_York'` on a UTC device sees posts on the right days, DST days produce 23- or 25-hour `[from, to)` UTC bounds, every request stays <= 62 days (30-day Agenda chunks), and `weekStartsOn` / `workDays` respect saved overrides and `automaticWeek` fallback. (Tasks 1, 2)
2. **Drag-reschedule safety, ETag, and rollback:** only `scheduled` items drag, and only when `canActOnJobProvider` is true (owner or all-accounts `publish` delegate; `view`, `edit`, and limited `publish` delegates have neither drag nor Move to…). A drop sends `If-Match: item.etag`, holds the optimistic overlay on success until the refetch lands, rolls back immediately on `409`/`412`/error, refuses past wall-clock times before calling the API, and opens `RescheduleSheet` pre-populated with offsets on `422` DST ambiguity/gap. (Tasks 1, 2)
3. **Push security, lifecycle, and iOS safety:** `endpoint`, `p256dh`, `auth`, and decrypted message payloads never touch disk or logs; sign-out (`ProfileScreen._SignOutButton`, `_DeleteAccountDialog`) and server switch (`ServerSwitcherController.switchTo`) call `DELETE /api/v1/me/push-endpoints/{id}` while the access token is still valid, unregister UnifiedPush, and cancel WorkManager polling; `404 push_disabled` skips UnifiedPush and hides the ntfy hint while still allowing polling fallback; iOS never touches UnifiedPush. (Tasks 3, 4)
4. **Background polling reliability:** `UnreadPollRunner` uses plain `Dio` (with `devTrust` in dev builds) to refresh via OIDC `token_endpoint` (persisting any rotated `refresh_token` back to `SecureSessionStore` and never wiping `SecureSessionStore` on a background error), sends `If-None-Match` on `/api/v1/notifications/unread-count`, handles `304`, syncs baseline counts with foreground `UnreadCountNotifier`, and notifies only when the count rises above a known previous count. (Task 4)
5. **Notification tap deep-linking:** cold-start and warm taps are held until the shell and `/me` are ready, cleared on sign-out or server switch, fetch `GET /api/v1/notifications/{id}`, mark read, switch workspace when `NotificationLinkScope.owner` names another workspace, and navigate to `link.path` (or `/alerts` when no link applies). (Task 3)
6. **Cross-OS golden stability:** composer golden tests load bundled fonts and use a tight tolerant comparator so `flutter test` passes reliably on both Windows dev machines and `ubuntu-latest` CI while catching layout, color, or RTL mirroring regressions. (Task 5)

## Deferred items pulled in

- None. Every open `docs/plans/*-deferred.md` file was checked: all D6-triggered entries (B3 CSV import, B4 media streaming, B6 delegation PATCH, C1/C2 DNS findings mobile half, C3 connection guide mobile half) were resolved in D6a and D6b.
- One open human verification entry from `docs/plans/2026-11-27-consolidated-verification.md` ("Real push services and UnifiedPush distributors", trigger: D6) is carried into D6d's verification checklist in "Finishing the branch".

## Decisions taken in this plan

- **Delete `placeholder_screens.dart`:** `CalendarPlaceholderScreen` is its last remaining widget; Task 2 removes the file and the unused `placeholder_calendar_body` ARB key.
- **Work week UI:** `TableCalendar` always renders 7 columns, so Month and Week use `TableCalendar` (header hidden behind our own toolbar so buttons never shift when the period title changes width), while Work week uses a compact day strip containing only the user's effective `workDays` ordered from `firstDay`, plus day-grouped post sections and the hidden-posts banner ("N posts on hidden days" + "Show full week").
- **Agenda chunks:** Agenda opens on 30 days from anchor, hides empty days, and offers "Show more" to append another 30-day chunk as its own `[from, to)` request (each strictly <= 62 days), matching the D6 spec. Stepping prev/next or tapping Today resets chunks to 1.
- **Slot -> Compose (`?at=`):** `/compose/:postId` accepts an optional `at` query parameter (`YYYY-MM-DDTHH:MM`), forwarded to `ComposerScreen` -> `PublishSheet` to pre-select scheduled mode with that local time in `zoneProvider`.
- **Single sign-out helper (`signOutCleanly`):** centralizes pre-sign-out push endpoint deletion, UnifiedPush unregister, polling cancel, and `SessionManager.signOut()` so `ProfileScreen._SignOutButton`, `_DeleteAccountDialog`, and `ServerSwitcherController.switchTo` never drift.
- **Background poll task ID:** `io.github.asm2025.postit.unreadPoll` (matching `applicationId` and declared in `mobile/ios/Runner/Info.plist` under `BGTaskSchedulerPermittedIdentifiers`).

## File Structure

| Area | Files |
|---|---|
| Dependencies & native config | `mobile/pubspec.yaml`, `mobile/pubspec.lock`, `mobile/android/app/build.gradle.kts`, `mobile/android/app/src/main/AndroidManifest.xml`, `mobile/ios/Runner/Info.plist` |
| Calendar | `mobile/lib/data/repositories/publishing_repository.dart`, `mobile/lib/ui/calendar/calendar_math.dart`, `mobile/lib/state/calendar.dart`, `mobile/lib/ui/screens/calendar_screen.dart`, `mobile/lib/ui/widgets/{calendar_post_card,calendar_post_details_sheet,reschedule_sheet}.dart`, remove `mobile/lib/ui/screens/placeholder_screens.dart` |
| Push & polling | `mobile/lib/data/repositories/{push_repository,preferences_repository}.dart`, `mobile/lib/data/push/{push_payload,local_notifications_service,unified_push_service,notification_tap_listener,unread_poll_runner,workmanager_scheduler}.dart`, `mobile/lib/state/{push,notifications,server}.dart` |
| App wiring & copy | `mobile/lib/main.dart`, `mobile/lib/ui/{app,router}.dart`, `mobile/lib/ui/screens/{alerts,composer,publish_sheet,profile}_screen.dart`, `mobile/lib/l10n/app_en.arb`, `mobile/test/helpers/{harness,fake_publishing,fake_push}.dart` |
| Goldens & integration | `mobile/test/ui/screens/composer_golden_test.dart`, `mobile/test/ui/screens/goldens/composer_{ltr,rtl}.png`, `mobile/integration_test/d6_publishing_test.dart` |

---

### Task 1: Dependencies, native setup, calendar math, calendar state, and `RescheduleSheet` support

**Files:**
- Modify: `mobile/pubspec.yaml`, `mobile/pubspec.lock`, `mobile/android/app/build.gradle.kts`, `mobile/android/app/src/main/AndroidManifest.xml`, `mobile/ios/Runner/Info.plist`, `mobile/lib/data/repositories/publishing_repository.dart`, `mobile/lib/ui/widgets/reschedule_sheet.dart`, `mobile/test/helpers/fake_publishing.dart`
- Create: `mobile/lib/ui/calendar/calendar_math.dart`, `mobile/lib/state/calendar.dart`
- Test: `mobile/test/ui/calendar/calendar_math_test.dart`, `mobile/test/state/calendar_state_test.dart`, `mobile/test/ui/widgets/reschedule_sheet_test.dart`

**Port from:** `web/src/features/calendar/{range,moves,post,queries}.ts` and their tests.

**Interfaces:**
- Dependencies added to `mobile/pubspec.yaml` (run `flutter pub get` and verify compatibility with Dart `^3.14.0` / Flutter `3.50.1`, and confirm `unifiedpush` declares Android/Linux platforms without breaking iOS):
  - `table_calendar: ^3.3.0`
  - `unifiedpush: ^6.0.0` (or the latest 5.x/6.x compatible with Flutter 3.50.1)
  - `workmanager: ^0.10.11`
  - `flutter_local_notifications: ^23.2.0`
- Native config:
  - `mobile/android/app/build.gradle.kts`: in `compileOptions`, set `isCoreLibraryDesugaringEnabled = true`; add a `dependencies { coreLibraryDesugaring("com.android.tools:desugar_jdk_libs:2.1.4") }` block (required by `flutter_local_notifications`).
  - `mobile/android/app/src/main/AndroidManifest.xml`: add `<uses-permission android:name="android.permission.POST_NOTIFICATIONS" />`.
  - `mobile/ios/Runner/Info.plist`: add `UIBackgroundModes` (`<array><string>fetch</string></array>`) and `BGTaskSchedulerPermittedIdentifiers` (`<array><string>io.github.asm2025.postit.unreadPoll</string></array>`).
- Produces in `publishing_repository.dart`:
  - `Future<List<CalendarItemDto>> getCalendar({required DateTime from, required DateTime to})`: calls `_api.getCalendar(from: from.toUtc().toIso8601String(), to: to.toUtc().toIso8601String())` and returns only items where `item.kind == CalendarKindDto.job`, sorted by `scheduledAt` then `jobId`.
- Produces in `calendar_math.dart`:
  - `enum CalendarView { agenda, month, week, workweek }`
  - `const agendaChunkDays = 30;`
  - `DateTime dayInZone(DateTime instant, String zone)`: returns plain `DateTime.utc(w.year, w.month, w.day)` from `wallTime(instant, zone)`.
  - `DateTime startOfDayUtc(DateTime utcDay, String zone)`: UTC instant of local midnight in `zone` (handles DST gap via `tz.TZDateTime`, matching `format.dart`).
  - `({DateTime from, DateTime to}) rangeOfDays(List<DateTime> utcDays, String zone)`: `[startOfDayUtc(first, zone), startOfDayUtc(last + 1 day, zone))`.
  - `List<({DateTime from, DateTime to})> agendaChunkRanges(DateTime anchorUtcDay, int chunks, String zone)`: `chunks` consecutive 30-day ranges in `zone` (every range strictly <= 62 days).
  - `List<DateTime> viewDays(CalendarView view, DateTime anchorUtcDay, WeekdayDto firstDay)`: 42 days (6 weeks) for `month`, 7 days starting on `firstDay` for `week` and `workweek`, 30 days for `agenda`.
  - `DateTime shiftAnchor(CalendarView view, DateTime anchorUtcDay, int step)`: `±1` month (clamped to day 1), `±7` days for `week`/`workweek`, `±30` days for `agenda`.
  - `({DateTime first, DateTime last}) periodBounds(CalendarView view, DateTime anchorUtcDay, WeekdayDto firstDay, List<WeekdayDto> workDays)`: mirrors web `periodDays`.
  - `List<WeekdayDto> orderedWorkDays(WeekdayDto firstDay, List<WeekdayDto> workDays)`: the work days rotated to start at `firstDay`.
  - `int hiddenWorkWeekPosts(List<CalendarDayItem> items, List<DateTime> weekDays, List<WeekdayDto> workDays, String zone)`.
  - `ScheduleLocal dragTargetDay(DateTime scheduledAt, DateTime targetUtcDay, String zone)`: keeps the post's wall-clock `HH:MM:SS` in `zone` on `targetUtcDay` (so a DST gap or overlap is preserved for server validation).
  - `bool isPastWallTime(ScheduleLocal at, DateTime now)`: checks all instants matching the local wall-clock time in `at.zone` (for an ambiguous DST overlap, past only when every matching instant is `<= now`; for a nonexistent gap, returns `false` so the server reports `schedule_time_nonexistent` rather than "already passed").
  - `String? slotTimeForDay(DateTime utcDay, String zone, DateTime now)`: `null` if before today in `zone`, `'YYYY-MM-DDT09:00'` if after today or before 09:00 today, else next 15-minute mark today (`null` at/after 23:45).
  - `String? safeCalendarLink(String? raw)`: allows only `http` and `https`.
  - `Color? parseCampaignColor(String? hex)`: parses `#RRGGBB` safely, else `null`.
- Produces in `state/calendar.dart`:
  - `CalendarRangeKey { DateTime from, DateTime to }` with value equality.
  - `CalendarDayItem { CalendarItemDto item, bool pending }`.
  - `sealed class CalendarMoveResult`: `Moved(int held)`, `Held(int held)`, `Started`, `Changed`, `PickTime(List<Violation> violations)`, `Refused(Object error, List<Violation> violations)`, `Invalid`, `Offline(Object error)`.
  - `calendarRangeProvider = FutureProvider.autoDispose.family<List<CalendarItemDto>, CalendarRangeKey>` (watches `activeWorkspaceOwnerIdProvider`).
  - `calendarPendingMovesProvider` (`NotifierProvider<CalendarPendingMovesNotifier, Map<String, ({CalendarItemDto item, DateTime scheduledAt})>>`, watches `activeWorkspaceOwnerIdProvider` so a workspace switch drops pending overlays).
  - `List<CalendarDayItem> applyPendingMoves(List<CalendarItemDto> items, Map<String, ({CalendarItemDto item, DateTime scheduledAt})> pending, DateTime from, DateTime to)`: exact port of web `applyPending`.
  - `calendarMoveControllerProvider`: `Future<CalendarMoveResult> move(CalendarItemDto item, ScheduleLocal at, List<CalendarRangeKey> activeRanges)` — sets optimistic overlay, sends `PATCH /api/v1/publish-jobs/{id}` with `If-Match: item.etag`, on `Moved` invalidates `activeRanges` and awaits their reload before clearing the overlay (and invalidates `publishJobsProvider`), on any other outcome clears the overlay immediately so it rolls back at once.
  - `calendarPostProvider = FutureProvider.autoDispose.family<PostDto, String>` (watches `activeWorkspaceOwnerIdProvider`, calls `postsRepositoryProvider.get(postId).data`).
- Modifies `reschedule_sheet.dart`:
  - `showRescheduleSheet` gains optional `String? initialEtag`, `DateTime? initialScheduledAt`, `ScheduleValue? initialAt`, `List<Violation> initialViolations = const []`, and `VoidCallback? onAfterMove`.
  - Initializes `_etag = widget.initialEtag ?? _latestEtag()`, `_at = widget.initialAt`, `_violations = widget.initialViolations`. When `initialEtag != null` and `412` returns, fetches `publishJobProvider(widget.jobId)` to refresh `_etag`. Displays `job?.scheduledAt ?? widget.initialScheduledAt`.

- [ ] **Step 1: Add packages & native config.** Edit `pubspec.yaml`, `build.gradle.kts`, `AndroidManifest.xml`, and `Info.plist`; run `flutter pub get`. Confirm `pubspec.lock` updates cleanly.
- [ ] **Step 2: Write failing tests.** In `calendar_math_test.dart`: `viewDays`, `rangeOfDays` across spring-forward (23h) and fall-back (25h) DST in `America/New_York`, `agendaChunkRanges` staying under 62 days, `periodBounds` with custom `firstDay` and `workDays`, `hiddenWorkWeekPosts`, `dragTargetDay` preserving wall-clock time across DST, `isPastWallTime` on normal, gap, and overlap instants, `slotTimeForDay` before/after 09:00 and late night, `safeCalendarLink` rejecting `javascript:`/`data:`, `parseCampaignColor`. In `calendar_state_test.dart`: `getCalendar` ignores `CalendarKindDtoUnknown`; `applyPendingMoves` moves an item within range and removes it when moved outside range; `CalendarMoveController.move` sends `If-Match: item.etag`, holds overlay until refetch on `Moved`, rolls back immediately on `409 not_reschedulable` (`Started`), `412` (`Changed`), `422` DST ambiguity (`PickTime`), and network error (`Offline`); workspace switch clears pending moves. In `reschedule_sheet_test.dart`: opening with `initialEtag` + `initialAt` + `initialViolations` sends `initialEtag` without requiring `publishJobProvider`, displays DST offset buttons, and refreshes etag on `412`.
- [ ] **Step 3: Run** `flutter test test/ui/calendar/calendar_math_test.dart test/state/calendar_state_test.dart test/ui/widgets/reschedule_sheet_test.dart`. Expected: FAIL.
- [ ] **Step 4: Implement** `calendar_math.dart`, `PublishingRepository.getCalendar`, `state/calendar.dart`, `reschedule_sheet.dart` updates, and `calendarItemJson` helper in `fake_publishing.dart`.
- [ ] **Step 5: Run** the tests above plus `flutter test test/ui/screens/publish_job_screen_test.dart && flutter analyze`. Expected: PASS.
- [ ] **Step 6: Commit** `feat(mobile): add calendar dependencies, range math, and move state`.

---

### Task 2: Calendar screen (Agenda, Month, Week, Work week), post details sheet, drag-reschedule, and access matrix

**Files:**
- Create: `mobile/lib/ui/screens/calendar_screen.dart`, `mobile/lib/ui/widgets/calendar_post_card.dart`, `mobile/lib/ui/widgets/calendar_post_details_sheet.dart`
- Modify: `mobile/lib/ui/router.dart` (mount `CalendarScreen` on `/calendar`; pass `?at=` as `initialSchedule` to `ComposerScreen`), `mobile/lib/ui/screens/composer_screen.dart` & `mobile/lib/ui/screens/publish_sheet.dart` (accept optional `initialSchedule` string -> pre-select Schedule with that local time in `zoneProvider`), `mobile/lib/l10n/app_en.arb` (add `calendar_*` keys, remove `placeholder_calendar_body`), `mobile/test/ui/screens/shell_screen_test.dart` (override fake calendar/preferences data if needed when tapping Calendar)
- Delete: `mobile/lib/ui/screens/placeholder_screens.dart`
- Test: `mobile/test/ui/screens/calendar_screen_test.dart`, `mobile/test/ui/screens/d6d_calendar_access_test.dart`

**Port from:** `web/src/features/calendar/{CalendarPage,CalendarToolbar,PostBlock,PostDetails}.tsx` and their tests, following `docs/design/system/components/Calendar/README.md` and `components/MobileApp/README.md`.

**Interfaces:**
- Consumes: Task 1 (`calendar_math.dart`, `calendarRangeProvider`, `calendarPendingMovesProvider`, `calendarMoveControllerProvider`, `calendarPostProvider`, `showRescheduleSheet`), `userPreferencesProvider`, `zoneProvider`, `deviceWeekLocaleProvider`, `automaticWeek`, `jobCampaignsProvider`, `jobAccountsProvider`, `platformsProvider`, `canActOnJobProvider`, `workspaceAccessProvider`, `appForegroundProvider`, `publishSchedulerProvider`, `clockProvider`, `StatusBadge`, `PlatformBadge`, `MediaThumb`, `AutoDirectionText`, `LoadError`.
- Produces `CalendarScreen` (`/calendar`):
  - Waits for `userPreferencesProvider`: shows spinner while loading, `LoadError` with retry on error (never renders in the wrong zone).
  - Opens in **Agenda** view (`CalendarView.agenda`) anchored on `dayInZone(now, zone)`.
  - Foreground 60-second refresh via `publishSchedulerProvider` + `appForegroundProvider` (cancels cleanly on dispose and pauses while backgrounded), plus pull-to-refresh invalidating active ranges.
  - Toolbar:
    - **Today** pill (pink-tinted `accentSoft`/`accentLine`, disabled when today is inside the current period), **Campaign** dropdown (`All campaigns`, `No campaign`, plus campaigns from `jobCampaignsProvider`), Prev / Next buttons with period-specific tooltips/semantics (`calendar_prev_month`, `calendar_next_month`, etc.), period title, and 4-segment view control (**Agenda**, **Month**, **Week**, **Work week**; >= 48px touch targets).
    - Status region for move feedback lines (`Moved to…`, `Some targets held`, `Already started`, `Updated elsewhere`, `Past time`, violations, offline message) and work-week hidden-posts banner (`calendar_hidden_posts(count)` + **Show full week** button switching to `week`).
  - Views:
    - **Agenda**: 30-day chunks starting at anchor, hiding empty days, day headers in `zone`, **Show more** button appending another 30-day chunk (`chunks + 1`, each chunk a separate `calendarRangeProvider` request <= 62 days), no drag.
    - **Month**: `TableCalendar<CalendarDayItem>` (`headerVisible: false`, `calendarFormat: CalendarFormat.month`, `startingDayOfWeek` mapped from effective `firstDay`, `currentDay: todayUtc`, `focusedDay: anchorUtc`, `selectedDayPredicate` matching selected day, `calendarBuilders` wrapping day cells in `DragTarget<CalendarItemDto>` when `canMove` and showing event markers) + selected day's posts list below + "New post" button when `access.atLeast(DelegatedLevel.edit)` and `slotTimeForDay(selectedDay, zone, now) != null` (navigates to `/compose/new?at=$slot`).
    - **Week**: `TableCalendar<CalendarDayItem>` (`headerVisible: false`, `calendarFormat: CalendarFormat.week`, `startingDayOfWeek` from `firstDay`, day cells as `DragTarget`) + 7 day sections below (each section header/area is a `DragTarget<CalendarItemDto>` when `canMove`, with optional "New post" slot button for `edit`+).
    - **Work week**: compact weekday strip showing ONLY `orderedWorkDays(firstDay, effectiveWorkDays)` (each chip is a `DragTarget`), hidden-posts banner when `hiddenCount > 0`, plus day sections for those work days only.
  - `CalendarPostCard`:
    - Campaign tint (`Color.lerp(tokens.surface, color, 0.16)` or `tokens.raised`), finished jobs muted by color (`tokens.inkMuted`), status glyph, mono time in `zone`, `AutoDirectionText` for `textHead` (or `queue_no_text`), dashed/accent border while `entry.pending`.
    - Wrapped in `LongPressDraggable<CalendarItemDto>` ONLY when `canMove && item.status == JobStatus.scheduled`. Dropping on a day runs `calendarMoveControllerProvider.move(item, dragTargetDay(item.scheduledAt, targetDay, zone), activeRanges)` after checking `isPastWallTime` (refusing past drops inline without an API call); `PickTime` opens `showRescheduleSheet` with `initialEtag: item.etag`, `initialScheduledAt: item.scheduledAt`, `initialAt: target`, `initialViolations: result.violations`.
  - `CalendarPostDetailsSheet`:
    - Opens on post tap; shows formatted date/time in `zone`, `StatusBadge`, `textHead` immediately while `calendarPostProvider(item.postId)` loads full text, media thumbnails (`MediaThumb`), safe `http`/`https` link, accounts (`PlatformBadge` + `AutoDirectionText`), campaign name, **Open job** (`/home/publish-jobs/${item.jobId}`), and **Move to…** (opens `showRescheduleSheet` with `initialEtag: item.etag`, `initialScheduledAt: item.scheduledAt`, and `onAfterMove` invalidating active calendar ranges) ONLY when `canMove && item.status == JobStatus.scheduled`.

- [ ] **Step 1: Write failing tests.** In `calendar_screen_test.dart`: opens on Agenda by default with 30-day range; "Show more" requests the next 30-day chunk (never > 62 days) and merges items; switches between Agenda, Month, Week, and Work week; Work week omits non-work days, reports hidden post count, and "Show full week" switches to Week; respects saved `timezone` (e.g. `Asia/Tokyo` placing a late-UTC post on the next day), `weekStartsOn`, and `workDays`; waits while `userPreferencesProvider` loads and shows `LoadError` on failure; campaign filter filters by campaign and "No campaign"; ignores `CalendarKindDtoUnknown` items; tap opens `CalendarPostDetailsSheet` with full post content, accounts, campaign, Open job, and Move to…; Move to… sends `CalendarItemDto.etag` as `If-Match`; long-press drag onto another day sends `PATCH` with `If-Match`, shows pending state until refetch, rolls back immediately on `409 not_reschedulable` and `412`, refuses past drop without calling API, and opens `RescheduleSheet` on `422` DST ambiguity; empty future slot opens `/compose/new?at=…` and pre-fills Publish sheet; LTR and RTL. In `d6d_calendar_access_test.dart`: all 5 callers (`owner`, `view`, `edit`, `publish`, limited `publish` delegate) — only `owner` and all-accounts `publish` have drag and Move to…; `edit`+ sees slot compose; `view` and limited `publish` cannot drag or Move to….
- [ ] **Step 2: Run** `flutter test test/ui/screens/calendar_screen_test.dart test/ui/screens/d6d_calendar_access_test.dart`. Expected: FAIL.
- [ ] **Step 3: Implement** ARB keys + `flutter gen-l10n`, `CalendarPostCard`, `CalendarPostDetailsSheet`, `CalendarScreen`, `?at=` wiring in `router.dart`/`composer_screen.dart`/`publish_sheet.dart`, delete `placeholder_screens.dart`, and update `shell_screen_test.dart` if tapping Calendar needs a fake repository override.
- [ ] **Step 4: Run** the tests above plus `flutter test test/ui/screens/shell_screen_test.dart test/ui/screens/composer_screen_test.dart test/ui/screens/publish_sheet_test.dart test/ui/l10n_test.dart test/ui/no_platform_ids_test.dart && flutter analyze`. Expected: PASS.
- [ ] **Step 5: Commit** `feat(mobile): add the calendar tab with drag-reschedule and move sheet`.

---

### Task 3: Push repository, UnifiedPush registration & decryption, local notifications, and tap deep-linking

**Files:**
- Create: `mobile/lib/data/repositories/push_repository.dart`, `mobile/lib/data/push/push_payload.dart`, `mobile/lib/data/push/local_notifications_service.dart`, `mobile/lib/data/push/unified_push_service.dart`, `mobile/lib/data/push/notification_tap_listener.dart`, `mobile/lib/state/push.dart`, `mobile/test/helpers/fake_push.dart`
- Modify: `mobile/lib/data/repositories/preferences_repository.dart` (add `pushEndpointId`, `pushEndpointServerUrl`, `unreadPollEtag`, `unreadPollLastCount`, `ntfyHintDismissed`), `mobile/lib/state/server.dart` (call push deregistration BEFORE `manager.signOut()` in `switchTo`), `mobile/lib/ui/screens/profile_screen.dart` (use shared `signOutCleanly` in `_SignOutButton` and `_DeleteAccountDialog`), `mobile/lib/ui/app.dart` (mount `NotificationTapListener`, keep `pushControllerProvider` alive, clean up local push state on forced sign-out), `mobile/lib/l10n/app_en.arb`, `mobile/test/helpers/harness.dart` (default inert fakes for push, local notifications, and polling gateways)
- Test: `mobile/test/data/push/push_payload_test.dart`, `mobile/test/state/push_state_test.dart`, `mobile/test/data/push/notification_tap_listener_test.dart`

**Interfaces:**
- Consumes: generated `PushClient`, `NotificationsRepository.get(id)`, `notificationLinkFor`, `workspaceSwitchTargetProvider`, `activeWorkspaceOwnerIdProvider`, `platformProvider`, `sessionStateProvider`, `meProvider`, `activeServerUrlProvider`, `PreferencesRepository`.
- Produces in `push_repository.dart`:
  - `Future<String?> vapidPublicKey()`: calls `GET /api/v1/push/vapid-public-key`; returns `null` on `404` (`push_disabled`), rethrows other errors.
  - `Future<PushEndpointCreated> registerEndpoint({required String endpoint, required String p256dh, required String auth, required PushPlatformDto platform, required String deviceLabel})`
  - `Future<void> deleteEndpoint(String id)`: calls `DELETE /api/v1/me/push-endpoints/$id`; treats `404` as success (already removed).
- Produces in `push_payload.dart`:
  - `class PushMessagePayload { String id; NotificationKind kind; String title; String body; String tag; }`: parses the backend's decrypted UTF-8 JSON (`backend/crates/notify/src/push.rs`: `{ id, kind, title, body, tag }`), returning `null` on malformed/incomplete JSON. Never logs payload text.
  - `int notificationIdForTag(String tag)`: stable 31-bit non-negative hash of `tag` so notifications for the same job replace each other on Android.
  - `sealed class LocalTapTarget`: `OpenNotification(String id)` / `OpenAlerts`; `encodeTapPayload(LocalTapTarget)` and `decodeTapPayload(String?)`.
- Produces in `local_notifications_service.dart`:
  - `abstract interface class LocalNotificationsGateway`: `initialize()`, `requestPermission()`, `showPush(PushMessagePayload message)`, `showUnreadSummary({required String title, required String body})`, `getLaunchPayload()`, `Stream<String> get taps`.
  - Real `FlutterLocalNotificationsGateway` using `flutter_local_notifications` v20+ named `settings:` parameter (`AndroidInitializationSettings('@mipmap/ic_launcher')`, `DarwinInitializationSettings(requestAlertPermission: false, requestBadgePermission: false, requestSoundPermission: false)`), channel `postit_alerts`, and fixed ID for polling summaries.
- Produces in `unified_push_service.dart`:
  - `class UnifiedPushRegistration { String endpoint; String p256dh; String auth; }`
  - `abstract interface class UnifiedPushGateway`: `initialize({required void Function(UnifiedPushRegistration) onNewEndpoint, required void Function(Uint8List content, bool decrypted) onMessage, required void Function() onRegistrationFailed, required void Function() onUnregistered})`, `Future<List<String>> getDistributors()`, `Future<String?> getDistributor()`, `Future<void> saveDistributor(String distributor)`, `Future<void> register({required String vapid})`, `Future<void> unregister()`.
  - Real `AndroidUnifiedPushGateway` wrapping `package:unifiedpush/unifiedpush.dart` (guards every call with `Platform.isAndroid`; reads `endpoint.url`, `endpoint.pubKeySet?.pubKey`, `endpoint.pubKeySet?.auth`; uses a fixed instance ID `'postit'`). When `onMessage(content, decrypted)` runs (foreground or background wakeup): if `decrypted` is true and `PushMessagePayload.tryParseBytes(content)` succeeds, calls `LocalNotificationsGateway.showPush(payload)` immediately (never logs content).
- Produces in `state/push.dart`:
  - `enum PushMode { inactive, unifiedPush, pollingFallback, disabled }`
  - `class PushState { PushMode mode; bool serverPushEnabled; bool hasDistributor; String? endpointId; }`
  - `PushController`:
    - Runs when signed in (`SessionStatus.signedIn`) and `me.status == StatusDto.active`.
    - On `MobilePlatform.ios`: never calls `UnifiedPushGateway`; sets `mode: PushMode.pollingFallback, serverPushEnabled: false, hasDistributor: false` and activates polling (Task 4).
    - On `MobilePlatform.android`: fetches `vapidPublicKey()`.
      - If `null` (`404 push_disabled`): sets `mode: PushMode.pollingFallback, serverPushEnabled: false, hasDistributor: false` and activates polling.
      - If VAPID key present: checks `getDistributors()`. If non-empty: picks existing distributor (if still installed) or first available, calls `saveDistributor` + `register(vapid: vapidKey)`. On `onNewEndpoint`: calls `pushRepository.registerEndpoint(...)` (`platform: PushPlatformDto.android`, `deviceLabel: 'Android'`), stores ONLY `endpointId` + `activeServerUrl` in `PreferencesRepository` (never `endpoint`, `p256dh`, or `auth`), sets `mode: PushMode.unifiedPush, serverPushEnabled: true, hasDistributor: true`, and stops polling. If no distributor is installed, or on `onRegistrationFailed` / `onUnregistered`: clears stored `endpointId`, sets `mode: PushMode.pollingFallback, serverPushEnabled: true, hasDistributor: false`, and starts polling.
    - `Future<void> deregisterAndStop({required bool deleteRemote})`: if `deleteRemote` and a `pushEndpointId` is stored for the current server, calls `pushRepository.deleteEndpoint(id)` (best effort, swallowing errors so sign-out / server switch never blocks); calls `unifiedPush.unregister()` on Android; clears stored `pushEndpointId`, `pushEndpointServerUrl`, `unreadPollEtag`, and `unreadPollLastCount`; stops polling.
  - `Future<void> signOutCleanly(WidgetRef ref)`: calls `deregisterAndStop(deleteRemote: true)` then `manager.signOut()`.
- Produces in `notification_tap_listener.dart`:
  - `NotificationTapListener` mounted in `PostitApp` (alongside `OAuthReturnListener`): subscribes to `localNotifications.taps` and checks `getLaunchPayload()` on mount. Holds one pending tap until `gateTarget == GateTarget.shell && meProvider.hasValue`, drops it on sign-out or server switch.
  - On `OpenAlerts`: navigates to `/alerts`, invalidates `unreadCountProvider` and `notificationsProvider`.
  - On `OpenNotification(id)`: calls `notificationsRepositoryProvider.get(id)` (if `null` or error, navigates to `/alerts`), marks it read (best effort), computes `notificationLinkFor(notice, myUserId: myId)`. If `link == null`, navigates to `/alerts`. If `link.scope == NotificationLinkScope.owner && notice.ownerId != null && notice.ownerId != active`, switches workspace to `notice.ownerId == myId ? null : notice.ownerId` with `workspaceSwitchTargetProvider.location = link.path`; otherwise `router.go(link.path)`.

- [ ] **Step 1: Write failing tests.** In `push_payload_test.dart`: parses valid backend `PushPayload` JSON, rejects malformed/missing fields, produces deterministic non-negative tag IDs (same job tag -> same ID, different IDs -> distinct), round-trips `OpenNotification` and `OpenAlerts` tap payloads. In `push_state_test.dart`: Android with VAPID + distributor registers UnifiedPush with VAPID, posts `endpoint`/`p256dh`/`auth` to `/api/v1/me/push-endpoints`, persists ONLY `endpointId` (asserting `PreferencesRepository` never holds endpoint URL, `p256dh`, or `auth`), and handles decrypted `onMessage` -> `LocalNotificationsGateway.showPush` (ignoring undecrypted or malformed bytes); Android with no distributor or `onUnregistered` enters `pollingFallback` with `serverPushEnabled: true, hasDistributor: false`; Android when server answers `404 push_disabled` enters `pollingFallback` with `serverPushEnabled: false`; iOS never touches `UnifiedPushGateway` and enters `pollingFallback`; `signOutCleanly` and `ServerSwitcherController.switchTo` call `DELETE /api/v1/me/push-endpoints/{id}` BEFORE wiping tokens, call `unregister()`, and clear stored push state. In `notification_tap_listener_test.dart`: cold-start and warm taps wait for shell + `/me`, clear on sign-out/server switch, open `/alerts` for `OpenAlerts`, fetch `GET /notifications/{id}` + mark read + navigate for own-workspace delivery/account notices, switch workspace for delegated `owner`-scoped notices, and fall back to `/alerts` on `404` or unknown kind.
- [ ] **Step 2: Run** `flutter test test/data/push/push_payload_test.dart test/state/push_state_test.dart test/data/push/notification_tap_listener_test.dart`. Expected: FAIL.
- [ ] **Step 3: Implement** `push_repository.dart`, `push_payload.dart`, `local_notifications_service.dart`, `unified_push_service.dart`, `notification_tap_listener.dart`, `state/push.dart`, `PreferencesRepository` additions, `ServerSwitcherController` & `ProfileScreen` & `PostitApp` wiring, ARB keys + `flutter gen-l10n`, and `harness.dart` + `fake_push.dart`.
- [ ] **Step 4: Run** the tests above plus `flutter test test/state/server_switch_test.dart test/ui/screens/profile_screen_test.dart test/ui/screens/alerts_screen_test.dart test/ui/l10n_test.dart test/ui/no_platform_ids_test.dart && flutter analyze`. Expected: PASS.
- [ ] **Step 5: Commit** `feat(mobile): add UnifiedPush registration, local notifications, and tap deep links`.

---

### Task 4: WorkManager polling fallback and one-time ntfy hint

**Files:**
- Create: `mobile/lib/data/push/unread_poll_runner.dart`, `mobile/lib/data/push/workmanager_scheduler.dart`
- Modify: `mobile/lib/main.dart` (initialize `Workmanager` + `LocalNotificationsGateway` once on startup), `mobile/lib/state/push.dart` (wire `PollingSchedulerGateway.enable()` / `disable()`), `mobile/lib/state/notifications.dart` (sync `UnreadCountNotifier` counts to `PreferencesRepository.setUnreadPollLastCount`), `mobile/lib/ui/screens/alerts_screen.dart` (one-time ntfy hint banner on Android when `pollingFallback && serverPushEnabled && !hasDistributor && !ntfyHintDismissed`), `mobile/lib/l10n/app_en.arb`, `mobile/test/helpers/harness.dart`
- Test: `mobile/test/data/push/unread_poll_runner_test.dart`, `mobile/test/ui/screens/alerts_screen_test.dart`

**Interfaces:**
- Consumes: Task 3 (`LocalNotificationsGateway`, `PushController`, `PreferencesRepository`), `SessionStore`, `AppConfig`, `devTrust`/`trustFor`, `createDio`, `clientIdFor`, `UnreadCountNotifier`.
- Produces in `unread_poll_runner.dart`:
  - `class UnreadPollRunner`: injectable `PreferencesRepository`, `SessionStore`, `LocalNotificationsGateway`, `AppConfig`, `MobilePlatform`, `Dio Function(Uri)` factory, and localized title/body builder (`unreadTitle`, `unreadBody(int count)` — plain English strings safe in a background isolate with no `BuildContext`).
  - `Future<bool> run()`:
    1. Reads `StoredSession` from `SessionStore`. If `null`, returns `true` without making network calls.
    2. Resolves active server URL from `PreferencesRepository.serverUrl` (validated, falling back to `config.apiBaseUrl`).
    3. Loads `GET {baseUrl}/api/v1/auth/config`, extracts `clientIdFor(auth, platform)` (if `null`, returns `true`), fetches `{issuer}/.well-known/openid-configuration` -> `token_endpoint`, and `POST`s `grant_type=refresh_token`, `client_id`, `refresh_token` (`application/x-www-form-urlencoded`). If the response carries a new `refresh_token`, persists the updated `StoredSession` to `SessionStore` immediately. Never clears `SessionStore` on error in the background isolate (foreground `SessionManager` owns session expiry).
    4. Calls `GET {baseUrl}/api/v1/notifications/unread-count` with `Authorization: Bearer <accessToken>` and `If-None-Match: <savedEtag>` when present (`validateStatus: (s) => s == 200 || s == 304`).
    5. On `304`: no change, returns `true`.
    6. On `200`: parses `count` and reads `ETag` header. Saves new `etag` and `count` in `PreferencesRepository`. If `previousCount != null && count > previousCount`, calls `localNotifications.showUnreadSummary(...)` with tap payload `OpenAlerts`.
    7. Any network or auth failure is caught and returns `true` (WorkManager keeps the periodic schedule alive).
- Produces in `workmanager_scheduler.dart`:
  - `const unreadPollTaskName = 'io.github.asm2025.postit.unreadPoll';`
  - `abstract interface class PollingSchedulerGateway`: `initialize()`, `enable()`, `disable()`.
  - `@pragma('vm:entry-point') void unreadPollCallbackDispatcher()`: initializes `WidgetsFlutterBinding.ensureInitialized()`, opens `PreferencesRepository`, `SecureSessionStore`, `devTrust`, `FlutterLocalNotificationsGateway`, and runs `UnreadPollRunner().run()`.
  - `WorkmanagerPollingScheduler`: registers periodic task `unreadPollTaskName` with `frequency: const Duration(minutes: 15)`, `ExistingPeriodicWorkPolicy.keep`, `Constraints(networkType: NetworkType.connected)`; `disable()` calls `cancelByUniqueName(unreadPollTaskName)`.
- Modifies `alerts_screen.dart`:
  - Renders a dismissible hint card (`Key('ntfy-hint-card')`) at the top of Alerts ONLY when `platformProvider == MobilePlatform.android && push.mode == PushMode.pollingFallback && push.serverPushEnabled && !push.hasDistributor && !ntfyHintDismissed`.
  - Plain-language copy explaining that installing a UnifiedPush app such as ntfy makes alerts instant instead of checking every 15 minutes, with a 48px "Got it" button (`Key('ntfy-hint-dismiss')`) that persists `setNtfyHintDismissed(true)` and hides the card permanently.

- [ ] **Step 1: Write failing tests.** In `unread_poll_runner_test.dart`: no stored session makes zero requests; refreshes access token and writes back rotated `refresh_token` to `SessionStore`; sends `If-None-Match` when ETag is stored and shows nothing on `304`; first poll with no previous count records baseline without firing a notification; subsequent poll where count increases (`1 -> 3`) updates ETag/count and fires `showUnreadSummary`; equal or lower count (`3 -> 2`) updates count without firing; auth `401`/`invalid_grant` does NOT clear `SessionStore` and returns `true`; `PushController` enables polling on iOS, on Android without distributor, and on Android when push is disabled, and disables polling when UnifiedPush registers or on sign-out/server switch. In `alerts_screen_test.dart`: ntfy hint shows on Android in `pollingFallback` with `serverPushEnabled && !hasDistributor`, persists dismissal on tap and does not reappear, never shows on iOS, never shows when UnifiedPush is active, and never shows when `serverPushEnabled == false`; foreground `UnreadCountNotifier` syncs `unreadPollLastCount`.
- [ ] **Step 2: Run** `flutter test test/data/push/unread_poll_runner_test.dart test/ui/screens/alerts_screen_test.dart test/state/push_state_test.dart`. Expected: FAIL.
- [ ] **Step 3: Implement** `unread_poll_runner.dart`, `workmanager_scheduler.dart`, `main.dart` initialization, `state/push.dart` scheduler wiring, `UnreadCountNotifier` baseline sync, `AlertsScreen` ntfy hint, ARB keys + `flutter gen-l10n`.
- [ ] **Step 4: Run** the tests above plus `flutter test test/ui/l10n_test.dart test/ui/no_platform_ids_test.dart && flutter analyze`. Expected: PASS.
- [ ] **Step 5: Commit** `feat(mobile): add WorkManager unread polling fallback and one-time ntfy hint`.

---

### Task 5: Composer golden tests (LTR & RTL) and D6 dev-stack integration test

**Files:**
- Create: `mobile/test/ui/screens/composer_golden_test.dart`, `mobile/test/ui/screens/goldens/composer_ltr.png`, `mobile/test/ui/screens/goldens/composer_rtl.png`, `mobile/integration_test/d6_publishing_test.dart`

**Interfaces:**
- Produces in `composer_golden_test.dart`:
  - Loads bundled `assets/fonts/Sora-Variable.ttf` and `assets/fonts/JetBrainsMono-Variable.ttf` via `FontLoader` in `setUpAll`.
  - Uses a small `LocalFileComparator` subclass (`_TolerantGoldenComparator`, threshold `0.015`) so minor FreeType/DirectWrite subpixel antialiasing differences between Windows and `ubuntu-latest` CI do not flake while real layout, color, or RTL mirroring regressions fail.
  - Pumps `ComposerScreen` at `Size(400, 800)` with deterministic fake data (one saved draft with base text, character counter, two target accounts, one campaign chip, and a validation notice) in `TextDirection.ltr` (`goldens/composer_ltr.png`) and `TextDirection.rtl` (`goldens/composer_rtl.png`), verifying both `matchesGoldenFile(...)` and directional layout invariants.
- Produces in `mobile/integration_test/d6_publishing_test.dart`:
  - Opt-in (not run by CI `flutter test`, matching `mobile/integration_test/smoke_test.dart` and `web/e2e/d4.spec.ts`): runs against the dev compose stack (`./compose.ps1 up` + `cargo dev`) on an Android emulator.
  - End-to-end flow:
    1. First-launch server screen (`Continue`) -> sign in as owner through Zitadel (skips `/setup` if D6c-3 is merged and the user has not completed setup).
    2. Profile -> Accounts -> Connect -> pick the mock platform -> submit credentials -> confirm discovery checklist -> verify account listed.
    3. New tab -> compose a post targeting the mock account -> Save draft -> open Publish -> Dry run -> confirm simulated job -> return to post -> Schedule live (with confirmation tick) -> open Calendar tab -> confirm scheduled item appears in Agenda and Month -> reschedule via Move to… -> confirm job publishes on the mock agent and appears in History / Alerts.
    4. Sign out -> sign in as `member@postit.com` (with a `publish` delegation granted on the owner's workspace) -> switch workspace -> compose and publish live to the mock account -> verify the job appears in the delegated workspace's Queue/Calendar.

- [ ] **Step 1: Write** `composer_golden_test.dart` and generate baselines with `flutter test --update-goldens test/ui/screens/composer_golden_test.dart`. Inspect both PNGs visually (no clipped text, no overflow stripes, proper RTL mirroring).
- [ ] **Step 2: Verify** `flutter test test/ui/screens/composer_golden_test.dart` passes without `--update-goldens`.
- [ ] **Step 3: Write** `mobile/integration_test/d6_publishing_test.dart` and verify it formats and analyzes cleanly (`dart format --output=none --set-exit-if-changed integration_test && flutter analyze`).
- [ ] **Step 4: Commit** `test(mobile): add LTR/RTL composer goldens and D6 integration test`.

---

## Finishing the branch

Done once by whoever runs the plan, after Task 5 and the final review. Never inside a subagent task.

- [ ] **Step 1: Run the full mobile gate** from `mobile/` in PowerShell:
  ```powershell
  dart format --output=none --set-exit-if-changed lib/main.dart lib/data lib/state lib/ui test integration_test
  flutter analyze
  flutter test
  flutter build apk --debug --flavor development --dart-define-from-file=config/development.json
  ```
  Expected: all four exit 0.
- [ ] **Step 2: Write `docs/plans/2026-12-31-d6d-calendar-push-tests-verification.md`** with the human checks (item, why an agent cannot do it, trigger):
  1. **Calendar views, time zone, drag-reschedule, and access on a device/emulator:** walk Agenda (30-day "Show more"), Month, Week, and Work week (with hidden-posts banner and "Show full week") in light and dark on a phone and at >= 600px, LTR and RTL, with a non-UTC saved time zone; verify long-press drag-reschedule and Move to… (including rollback on conflict), starting a post from a future slot, and read-only enforcement for `view`, `edit`, and limited `publish` delegates. Trigger: before merging D6d.
  2. **Real UnifiedPush delivery on Android** (carries the D6 trigger from `docs/plans/2026-11-27-consolidated-verification.md`, "Real push services and UnifiedPush distributors"): install a UnifiedPush distributor such as ntfy on an Android device/emulator (including LAN with `push.allow_private_endpoints` if self-hosted), sign in, verify endpoint registration, trigger a notification, confirm the RFC 8291 decrypted local notification appears and tapping it opens the target job or account (switching workspace when delegated), confirm sign-out and server switch delete the endpoint, and confirm `410` cleanup. Mark the Android UnifiedPush half of the consolidated verification entry resolved when done. Trigger: before merging D6d (or at G1 if no distributor test host is at hand).
  3. **Android without a distributor and iOS polling build:** on Android with no distributor installed, confirm the one-time ntfy hint appears once on Alerts and stays gone after "Got it", and confirm the WorkManager periodic poll fires a local notification when unread count rises; on macOS/iOS, confirm the unsigned iOS build succeeds (`cli-macos` CI green) and background fetch (`BGAppRefreshTask`) polls unread count cleanly. Trigger: before merging D6d (iOS live check when an iOS device/macOS host is at hand).
  4. **Dev-stack integration test:** run `flutter test integration_test/d6_publishing_test.dart --flavor development --dart-define-from-file=config/development.json` against the dev compose stack (`./compose.ps1 up` + `cargo dev`) on an Android emulator, exercising owner and `publish` delegate flows end to end. Trigger: before merging D6d.
- [ ] **Step 3: Update docs.** Update `AGENTS.md` ("Project state": record D6d; mark D6 complete once both D6c-3 and D6d are merged) and `docs/contracts/03. publishing roadmap.md` (add an "As built (D6d)" note under Phase D6 covering the calendar views and drag-reschedule, Android UnifiedPush with RFC 8291 decryption and tap deep-linking, WorkManager/BGAppRefreshTask polling fallback and one-time ntfy hint, composer LTR/RTL goldens, and the dev-stack integration test; add the overall "As built (D6)" summary once D6c-3 is also merged).
- [ ] **Step 4: Write `docs/plans/2026-12-31-d6d-calendar-push-tests-deferred.md`** only if an issue truly cannot be fixed in this slice.
- [ ] **Step 5: Commit** `docs(plans): record D6d verification and as-built notes`.

---

## Verification

- All D6d unit, state, widget, golden (LTR & RTL), and 5-caller access matrix tests pass.
- `dart format`, `flutter analyze`, `flutter test`, and the development debug APK build succeed, and `mobile/pubspec.lock` is up to date for CI's `cli-macos` iOS release build.
