# Calendar Redesign Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Replace the web calendar's views, toolbar, and drag with FullCalendar 7 behind postit's own toolbar, with an hourly week, a work week, per-user week settings, posts that enlarge on click, and new posts started from an empty slot.

**Architecture:** The backend gains two nullable preferences, and the saved time zone becomes nullable, so "never chosen" and a chosen `UTC` are different values. On the web, the URL stays the only owner of view, date, and campaign, and TanStack Query stays the only owner of positions: `CalendarGrid` is the single file that touches FullCalendar, takes items as props, and reports clicks and drops through callbacks. D5's query, move mutation, and pending overlay stay; only the move's target changes from a day to a wall-clock time.

**Tech Stack:** Rust (axum, sqlx, utoipa); React 19, TanStack Query 5, React Router 8, Tailwind 4, Radix, i18next; new: `@fullcalendar/react` 7.2.0 and `temporal-polyfill` (both MIT); vitest with MSW and jsdom; Playwright (opt-in).

**Spec:** `docs/specs/2026-12-28-calendar-redesign-design.md`. Read it with `docs/design/system/README.md`, `docs/design/system/components/Calendar/README.md`, and `web/AGENTS.md`.

## Global Constraints

- US English in code, copy, i18n keys, docs, and commits.
- pnpm only, run from PowerShell in `web/`. Exact versions in `package.json`, as its other entries. Do not approve the build script or the "skills" that `@fullcalendar/react` offers.
- `CARGO_TARGET_DIR=K:/cargo-target/postit` for every cargo command.
- One migration: edit `backend/crates/data/migrations/0001_InitialSchema.sql`. Add no migration file. The maintainer allowed dropping the development database.
- Run only the tests a task names, and check that only those files ran. The whole-project checks stay cheap and always run: `pnpm typecheck`, `pnpm lint`, `pnpm format:check`, and for Task 1 `cargo fmt --check`, `cargo clippy --workspace --all-targets --all-features -- -D warnings`, `cargo check --workspace --all-targets`.
- Never use FullCalendar's premium plugins, its paid "scheduler" packages, or its generated class names (`fc-breezy-…`).
- Every calendar test file sets `process.env.TZ = 'America/Los_Angeles'` in `beforeAll` and restores it, and runs its views in `ltr` and `rtl` with `describe.each`, as D5's do.
- ETags are opaque: send back the item's own `etag`.
- Day columns are at least 7rem wide in Month, Week, and Work week; below that the grid scrolls sideways in its own frame, never the page. `dayMinWidth` is a premium option: do not use it.
- Controls are at least 44 px high. Color never carries meaning alone.
- Commit trailer: `Co-Authored-By: <model that did the work> <noreply@anthropic.com>`.

## Review Focus

1. **A click that only closes something.** With a post enlarged, a menu open, or "+N more" open, a click on an empty slot must close it and stay on the calendar, not jump to the composer. (Task 6)
2. **A post close to midnight.** A 23:50 post with a 15-minute block ends the next day. It must appear once, on its own day, in every view. (Task 5)
3. **A drop on an hour that a clock change skips or repeats.** FullCalendar turns it into an existing instant, which would hide the problem. The time sent must come from the post's wall-clock time plus the distance dragged, so the server can refuse it and **Move to…** opens. (Task 3)
4. **Press and hold on a touch screen.** Android also fires `contextmenu` then. It must start the drag and open no menu, neither ours nor the browser's. (Task 4)
5. **The calendar refreshes every minute.** The refresh must not scroll the week back to its opening time, close the enlarged post, or show an older version of it. (Tasks 5 and 6)
6. **A saved zone is the user's choice, `UTC` included.** No client may replace it or show another zone in its place. Only an unset zone (`null`) follows the device, and saving the device's zone must never overwrite a choice made meanwhile on another device. The user can change the zone at any time, from any device: `timezone` always replaces the saved one. (Tasks 1 and 2)

## Deferred and human checks scanned

- No open `docs/plans/*-deferred.md` entry has this work as its trigger.
- `docs/plans/2026-12-20-d5-web-calendar-verification-done.md`: entries 2 and 3 (drag feel, keyboard drag with NVDA) describe code this plan removes. Task 8 closes them and moves what remains to this plan's own verification file. Entry 4 remains open in [the real-platform follow-up](2026-12-20-d5-web-calendar-verification-deferred.md).

## File Structure

| File | Responsibility |
|---|---|
| `backend/crates/core/src/recurrence.rs` | `Weekday` gains its English names |
| `backend/crates/data/{migrations/0001_InitialSchema.sql,src/preferences.rs}` | the two columns and their checks; the nullable time zone and `zone_or_utc` |
| `backend/crates/identity/src/claims.rs` | creates a user with no zone |
| `backend/crates/{notify/src/{email,push}.rs,publishing/src/direct.rs,api/src/routes/schedule.rs}` | read the zone through `zone_or_utc` |
| `backend/crates/api/src/{dto.rs,routes/me.rs}` | the two fields, the nullable `timezone`, and `device_timezone` on the wire |
| `web/src/features/me/week.ts` | weekday names, the automatic week, the week in force |
| `web/src/features/me/timeZones.ts` | `effectiveZone`, `useZone` |
| `web/src/features/me/useAdoptTimeZone.ts` | saves the browser's zone for a user who has none |
| `web/src/features/me/CalendarSettings.tsx` | the Profile group |
| `web/src/features/calendar/range.ts` | the days and title span of each view, and the posts on hidden days |
| `web/src/features/calendar/openingView.ts` | URL, remembered, or narrow |
| `web/src/features/calendar/moves.ts` | pure time rules: drag distance, past, slot time, scroll time |
| `web/src/features/calendar/queries.ts` | D5's queries and move, `DayItem`, plus one post's content |
| `web/src/features/calendar/sideScroll.ts` | the sideways frame: its width, today in view, scrolling during a drag |
| `web/src/features/calendar/PostBlock.tsx` | what a block draws |
| `web/src/features/calendar/PostDetails.tsx` | the enlarged block |
| `web/src/features/calendar/PostMenu.tsx` | the menu's items, and the menu at a point |
| `web/src/features/calendar/{CalendarGrid.tsx,calendar.css}` | the only FullCalendar code, and its colors |
| `web/src/features/calendar/{CalendarToolbar,CalendarPage}.tsx` | the toolbar; the page's state and results |

Removed in Task 6: `MonthView.tsx`, `WeekView.tsx`, `AgendaView.tsx`, `CalendarItem.tsx`, `DayMore.tsx`, `dnd.tsx`, `drag.test.tsx`, and `@dnd-kit/core`.

---

### Task 1: The preferences in the backend

**Files:**
- Modify: `backend/crates/core/src/recurrence.rs`, `backend/crates/data/migrations/0001_InitialSchema.sql` (`user_preferences`), `backend/crates/data/src/preferences.rs`, `backend/crates/api/src/dto.rs`, `backend/crates/api/src/routes/{me,schedule}.rs`, `backend/crates/identity/src/claims.rs`, `backend/crates/notify/src/{email,push}.rs`, `backend/crates/publishing/src/direct.rs`
- Regenerate: `backend/crates/*/.sqlx/`, `backend/openapi.json`, `web/src/api/schema.d.ts`, `mobile/lib/api/`
- Test: `backend/crates/data/tests/{preferences,schema}.rs`, `backend/crates/api/tests/preferences.rs`, `backend/crates/notify/tests/digest.rs`, `backend/crates/identity/tests/approval_emails.rs` (its `create_default` call)

**Interfaces:**
- Produces, core: `Weekday::name(self) -> &'static str` (`"monday"` … `"sunday"`) and `Weekday::from_name(&str) -> Option<Weekday>`.
- Produces, data: `UserPreferences { week_starts_on: Option<Weekday>, work_days: Option<Vec<Weekday>>, .. }`; `PreferencesUpdate { week_starts_on: Option<Option<Weekday>>, work_days: Option<Option<Vec<Weekday>>>, .. }`, where the outer `None` changes nothing.
- Produces, data, time zone: `UserPreferences.timezone: Option<String>`, where `None` means never chosen; `UserPreferences::zone_or_utc(&self) -> &str`, the only place that turns `None` into `UTC`; `PreferencesUpdate { device_timezone: Option<String>, .. }`; `create_default(conn, user_id, timezone: Option<&str>, locale)`.
- Produces, wire, time zone: `PreferencesDto.timezone` is nullable; `UpdatePreferences.device_timezone` is the zone a client detected, saved only while no zone is. In `timezone`, absent or `null` still changes nothing, as today.
- Produces, wire: schema `WeekdayDto` (lowercase English names); nullable `week_starts_on` and `work_days` on `PreferencesDto` and `UpdatePreferences`.

- [ ] **Step 1: Write the failing tests.**

`backend/crates/api/tests/preferences.rs`:

```rust
// week_settings_round_trip
// GET of a new user:
assert_eq!(get.body["week_starts_on"], json!(null));
assert_eq!(get.body["work_days"], json!(null));
// PUT {"week_starts_on": "saturday", "work_days": ["sunday", "monday", "wednesday"]}:
assert_eq!(put.body["week_starts_on"], "saturday");
assert_eq!(put.body["work_days"], json!(["monday", "wednesday", "sunday"])); // week order
// PUT {"timezone": "Asia/Tokyo"} leaves both as they were.
// PUT {"week_starts_on": null, "work_days": null} returns both to null.

// invalid_week_settings_are_422: each body answers 422 validation_failed and changes nothing
for body in [
    json!({"week_starts_on": "Monday"}), json!({"week_starts_on": ""}),
    json!({"work_days": []}), json!({"work_days": ["monday", "monday"]}),
    json!({"work_days": ["funday"]}), json!({"work_days": [null]}),
] { /* status, code, and the unchanged GET */ }

// week_settings_belong_to_the_caller: another user's GET still shows null for both.

// zone_is_null_until_saved: GET of a new user has "timezone": null.
// device_zone_fills_only_an_unset_zone, in this order:
//   PUT {"device_timezone": "Asia/Tokyo"} on a new user   -> "Asia/Tokyo"
//   PUT {"device_timezone": "Europe/Paris"}               -> still "Asia/Tokyo"
//   PUT {"timezone": "UTC"}                               -> "UTC"
//   PUT {"device_timezone": "Europe/Paris"}               -> still "UTC": it was chosen
//   PUT {"timezone": "Europe/Paris"}                      -> "Europe/Paris": the user can always change it
//   another new user, PUT {"timezone": "UTC", "device_timezone": "Asia/Tokyo"} -> "UTC"
// invalid_device_zone_is_422: "Mars/Olympus" answers 422 validation_failed, is not echoed, and saves nothing.
```

`backend/crates/data/tests/preferences.rs`: `week_settings_absent_null_and_value` asserts the same three cases through `UserPreferencesRepo::upsert`; `device_zone_fills_only_an_unset_zone` asserts the sequence above; `zone_or_utc_reads_an_unset_zone_as_utc`. Tests that expect a new user's zone to be `UTC` now expect `None`.

`backend/crates/notify/tests/digest.rs`: `unset_zone_gets_the_digest_at_8_utc`.

`backend/crates/data/tests/schema.rs`: `week_columns_refuse_bad_values` updates the row directly and asserts `ErrorKind::CheckViolation` for `week_starts_on = 'Monday'` and for `work_days` of `{}`, `{monday,monday}`, `{Monday}`, and `{monday,NULL}`, and success for all seven days.

- [ ] **Step 2: Run them.** `cargo test -p postit-data --test preferences --test schema -- week zone`, `cargo test -p postit-api --test preferences -- week zone`, and `cargo test -p postit-notify --test digest -- unset_zone`. Expected: FAIL (unknown fields and columns).

- [ ] **Step 3: Implement.** In the migration, replace the `timezone` column, and after `checklist_dismissed` add the two others:

```sql
    -- IANA zone name; NULL until the user picks one or a client saves the device's. A stored
    -- UTC is a choice like any other.
    timezone TEXT,

    -- The first day of the week on the calendar; NULL follows the client's language and region.
    week_starts_on TEXT CHECK (week_starts_on IN
        ('monday', 'tuesday', 'wednesday', 'thursday', 'friday', 'saturday', 'sunday')),
    -- The work week on the calendar: one to seven distinct days; NULL as above.
    work_days TEXT[] CHECK (
        array_position(work_days, NULL) IS NULL
        AND cardinality(work_days) BETWEEN 1 AND 7
        AND cardinality(work_days) = ('monday' = ANY (work_days))::int
            + ('tuesday' = ANY (work_days))::int + ('wednesday' = ANY (work_days))::int
            + ('thursday' = ANY (work_days))::int + ('friday' = ANY (work_days))::int
            + ('saturday' = ANY (work_days))::int + ('sunday' = ANY (work_days))::int)
```

In the repository, every query that lists the columns gains both, and the update sets each with `CASE WHEN $n::bool THEN $m ELSE <column> END`. A stored name that `from_name` does not know is `corrupt`, as other stored text is. In the DTO, both update fields use the existing `present` deserializer (`dto_contacts.rs`). `to_update` sorts `work_days` Monday first and refuses an empty list or a repeated day with `validation("work_days must be one to seven different days")`. Document `null` on both fields and correct `UpdatePreferences`' doc comment, which says null never changes anything.

For the time zone, the update is one atomic expression, so a device can never overwrite a choice: `timezone = COALESCE($timezone, timezone, $device_timezone)`. Both fields go through the same `parse_zone` check. `claims.rs` passes `None` instead of `"UTC"`. The four readers that fall back to `"UTC"` when there is no preferences row (`schedule.rs`, `email.rs`, `push.rs`, `direct.rs`) use `zone_or_utc` when there is one, and `digest_candidates` selects `COALESCE(p.timezone, 'UTC') AS "timezone!"`. The server has no device to ask, so what it sends by itself uses UTC until a zone is saved.

- [ ] **Step 4: Regenerate.** `./db.sh prepare` from the repo root, then `cargo xtask openapi` from `backend/`. Check with `cargo xtask openapi --check`.
- [ ] **Step 5: Run** the tests of Step 2 without their name filters, `cargo test -p postit-notify --test email --test push`, `cargo test -p postit-identity --test approval_emails`, `cargo test -p postit-api --test publishing`, the cargo checks from Global Constraints, `pnpm typecheck` in `web/`, and `flutter analyze` in `mobile/`. Expected: PASS.
- [ ] **Step 6: Commit** `feat(preferences): add week settings and tell an unset time zone from UTC`.

### Task 2: Week settings and one time zone rule on the web

**Files:**
- Create: `web/src/features/me/week.ts`, `web/src/features/me/CalendarSettings.tsx`, `web/src/features/me/useAdoptTimeZone.ts`
- Modify: `web/src/features/me/{timeZones.ts,TimeZoneSetting.tsx,ProfilePage.tsx}`, `web/src/features/setup/{SetupWizard.tsx,checklist.ts}`, `web/src/components/Shell.tsx`, `web/src/features/publish/PublishDialog.tsx`, `web/src/features/queue/{JobList,PublishJobPage}.tsx`, `web/src/features/home/NextUpCard.tsx`, `web/src/features/compose/ComposerPage.tsx`, `web/src/i18n/en-US/me.json`
- Test: `web/src/features/me/{week,timeZones}.test.ts`, `web/src/features/me/{CalendarSettings,useAdoptTimeZone,NotificationSettings}.test.tsx`, `web/src/features/setup/checklist.test.ts`, `web/src/features/publish/{PublishDialog,PublishDialogState}.test.tsx`

**Interfaces:**
- Consumes: `WeekdayDto`, `week_starts_on`, `work_days`, the nullable `timezone`, `device_timezone` (Task 1); `usePreferences`, `useUpdatePreferences`.
- Produces:
  - `type Weekday = components['schemas']['WeekdayDto']`; `WEEKDAYS: readonly Weekday[]` (Monday first); `dayIndex(day: Weekday): number` (Sunday is 0)
  - `interface Week { firstDay: number; workDays: number[] }` (Sunday is 0, `workDays` ascending)
  - `automaticWeek(language: string): Week`; `weekOf(prefs: Pick<Preferences, 'week_starts_on' | 'work_days'>, language: string): Week`
  - `effectiveZone(saved: string | null, browser?: string | null): string`: the saved zone, else the browser's, else `UTC`; `useZone(): string | undefined` (undefined until preferences load)
  - `useAdoptTimeZone(): void`, called by `Shell`

- [ ] **Step 1: Write the failing tests.**

```ts
// week.test.ts
expect(automaticWeek('en-US')).toEqual({ firstDay: 0, workDays: [1, 2, 3, 4, 5] })
expect(automaticWeek('en-GB')).toEqual({ firstDay: 1, workDays: [1, 2, 3, 4, 5] })
expect(automaticWeek('ar-EG')).toEqual({ firstDay: 6, workDays: [0, 1, 2, 3, 4] })
expect(automaticWeek('not a tag')).toEqual({ firstDay: 0, workDays: [1, 2, 3, 4, 5] })
// without getWeekInfo and weekInfo on Intl.Locale (older Firefox), 'en-GB' gives the same fallback
// with only the older `weekInfo` property, it is read
expect(weekOf({ week_starts_on: 'saturday', work_days: null }, 'en-US')).toEqual({ firstDay: 6, workDays: [1, 2, 3, 4, 5] })
expect(weekOf({ week_starts_on: null, work_days: ['monday', 'saturday', 'sunday'] }, 'en-US').workDays).toEqual([0, 1, 6])

// timeZones.test.ts
expect(effectiveZone(null, 'Asia/Tokyo')).toBe('Asia/Tokyo')
expect(effectiveZone('UTC', 'Asia/Tokyo')).toBe('UTC') // chosen, so kept
expect(effectiveZone('Europe/Paris', 'Asia/Tokyo')).toBe('Europe/Paris')
expect(effectiveZone(null, null)).toBe('UTC')
```

`CalendarSettings.test.tsx`: with `navigator.language` `en-US` and both null, the selects read "Automatic (Sunday)" and "Automatic (Monday to Friday)"; picking Saturday sends exactly `{ week_starts_on: 'saturday' }`; picking Automatic again sends `{ week_starts_on: null }`; picking "Choose days" shows seven checkboxes set to the automatic days and sends nothing yet; turning Friday off sends `{ work_days: ['monday', 'tuesday', 'wednesday', 'thursday'] }`; the last checked day is disabled; a failed save shows the error and the old value.

`useAdoptTimeZone.test.tsx`: with `timezone` null and setup finished or skipped, it sends exactly `{ device_timezone: <browser zone> }` once; with a saved zone, `UTC` included, with setup unfinished, or without a browser zone, it sends nothing; a failed save shows nothing and is not repeated until the next load.

The existing tests that use a saved `UTC` to mean "not chosen" (`NotificationSettings`, `PublishDialog`, `PublishDialogState`) use `null` instead. New beside them: with `UTC` saved and the browser in another zone, the picker shows `UTC`, and the publish dialog reads times in `UTC` and shows no zone picker. `checklist.test.ts`: `null` is not done, and `UTC` is done.

- [ ] **Step 2: Run** `pnpm exec vitest run src/features/me/week.test.ts src/features/me/timeZones.test.ts src/features/me/CalendarSettings.test.tsx src/features/me/useAdoptTimeZone.test.tsx src/features/me/NotificationSettings.test.tsx src/features/setup/checklist.test.ts src/features/publish`. Expected: FAIL.
- [ ] **Step 3: Implement.** `CalendarSettings` is a section titled "Calendar" with the hint "These are your own settings, in every workspace.", placed after `<NotificationSettings />`. It uses `FormField`, `OptionSelect`, and `Checkbox`. Weekday names come from `Intl.DateTimeFormat` in the app's language. A work-day set that is not Monday to Friday is listed ("Automatic (Sunday, Monday, Tuesday, Wednesday, Thursday)"). `PublishDialog` drops its own `DEFAULT_ZONE` and `browserZone`; there and in `TimeZoneSetting`, `prefilled` means the saved zone is `null`, never that it is `UTC`. `SetupWizard` and `TimeZoneSetting` use `effectiveZone`; the checklist's language item is done when setup is finished or `timezone` is not `null`. `useAdoptTimeZone` waits until `setup_completed_at` is set, because the wizard's first step asks for the zone and saves it; it covers **Skip setup** and later sign-ins. `JobList`, `PublishJobPage`, `NextUpCard`, and `ComposerPage` use `useZone()`. The shared preferences fixture keeps `UTC`, which now means a chosen zone, so tests that expect UTC times stay as they are.
- [ ] **Step 4: Run** the tests of Step 2 plus `pnpm exec vitest run src/features/me src/features/publish src/features/queue src/features/home src/features/setup src/features/compose/ComposerPage.test.tsx`, then typecheck, lint, and format check. Expected: PASS.
- [ ] **Step 5: Commit** `feat(web): add calendar week settings and respect a chosen UTC`.

### Task 3: Ranges, opening view, and wall-clock moves

**Files:**
- Create: `web/src/features/calendar/{openingView,moves}.ts`
- Modify: `web/src/features/calendar/{range,queries}.ts`, `web/src/features/calendar/{CalendarPage,CalendarItem,MonthView,WeekView,AgendaView,DayMore}.tsx` (only to keep compiling: `DayItem` moves out of `CalendarItem.tsx`), `web/src/test/setup.ts` (clear `postit.calendarView`)
- Test: `web/src/features/calendar/{range,openingView,moves}.test.ts`, `web/src/features/calendar/queries.test.tsx`

**Interfaces:**
- Consumes: `Week` (Task 2); `addDays`, `dateIn`, `timeIn`, `startOfDay`, `weekdayOf` from `@/lib/zone`; `scheduleInstant`.
- Produces:
  - `type CalendarView = 'month' | 'week' | 'workweek' | 'agenda'`
  - `viewDays(view, anchor: Ymd, firstDay: number): Ymd[]` (42, 7, 7, 30 days; the work week keeps all seven, so hidden posts are still loaded and counted)
  - `periodDays(view, anchor, week: Week): { first: Ymd; last: Ymd }` (what the title names: for the work week, its first and last work day)
  - `shiftAnchor(view, anchor, step: -1 | 1): Ymd` (month, 7, 7, 30 days); `rangeOf` unchanged; `firstDayOfWeek` and `agendaChunks` removed
  - `openingView(param: string | null, wide: boolean): CalendarView`; `rememberView(view: CalendarView, wide: boolean): void`
  - `interface WallTime { local: string; zone: string }`
  - `dragTarget(scheduledAt: string, zone: string, delta: { days: number; milliseconds: number }): WallTime`
  - `isPast(at: WallTime, nowMs: number): boolean`
  - `slotTime(slotMs: number, zone: string, view: CalendarView, nowMs: number): string | null` (`YYYY-MM-DDTHH:MM`, or null for a slot that starts no post)
  - `openingScroll(nowMs: number, zone: string): string` (`HH:MM:00`)
  - `hiddenPosts(items: DayItem[], days: Ymd[], week: Week, zone: string): number`, in `range.ts`
  - `interface DayItem { item: CalendarItem; pending: boolean }`, in `queries.ts`, moved from `CalendarItem.tsx`
  - `MoveVars` becomes `{ item: CalendarItem; at: WallTime }`; `useCalendarPost(postId: string | null)` returns the query of one `PostDto`

- [ ] **Step 1: Write the failing tests.**

```ts
// moves.test.ts — Asia/Tokyo is UTC+9; 2026-12-20T00:07:33Z is 09:07:33 there
expect(dragTarget('2026-12-20T00:07:33Z', 'Asia/Tokyo', { days: 0, milliseconds: 900_000 }).local).toBe('2026-12-20T09:22:33')
expect(dragTarget('2026-12-20T00:07:33Z', 'Asia/Tokyo', { days: 2, milliseconds: 0 }).local).toBe('2026-12-22T09:07:33')
expect(dragTarget('2026-12-20T14:50:00Z', 'Asia/Tokyo', { days: 0, milliseconds: 900_000 }).local).toBe('2026-12-21T00:05:00')
// New York skips 02:00–03:00 on 2027-03-14: the skipped time is kept, for the server to refuse
expect(dragTarget('2027-03-13T07:30:00Z', 'America/New_York', { days: 1, milliseconds: 0 }).local).toBe('2027-03-14T02:30:00')

const now = Date.parse('2026-12-20T03:10:00Z') // 12:10 in Tokyo
expect(isPast({ local: '2026-12-20T12:10:00', zone: 'Asia/Tokyo' }, now)).toBe(true)
expect(isPast({ local: '2026-12-20T12:11:00', zone: 'Asia/Tokyo' }, now)).toBe(false)

const day = (ymd: string) => startOfDay(ymd, 'Asia/Tokyo')
expect(slotTime(day('2026-12-21'), 'Asia/Tokyo', 'month', now)).toBe('2026-12-21T09:00')
expect(slotTime(day('2026-12-20'), 'Asia/Tokyo', 'month', now)).toBe('2026-12-20T12:15')
expect(slotTime(day('2026-12-19'), 'Asia/Tokyo', 'month', now)).toBeNull()
expect(slotTime(day('2026-12-20'), 'Asia/Tokyo', 'month', Date.parse('2026-12-20T14:50:00Z'))).toBeNull() // 23:50
expect(slotTime(Date.parse('2026-12-20T03:15:00Z'), 'Asia/Tokyo', 'week', now)).toBe('2026-12-20T12:15')
expect(slotTime(Date.parse('2026-12-20T03:00:00Z'), 'Asia/Tokyo', 'week', now)).toBeNull()

expect(openingScroll(now, 'Asia/Tokyo')).toBe('11:10:00')
expect(openingScroll(Date.parse('2026-12-20T15:20:00Z'), 'Asia/Tokyo')).toBe('00:00:00') // 00:20

// openingView.test.ts
expect(openingView('workweek', false)).toBe('workweek')
expect(openingView('nonsense', true)).toBe('month')
rememberView('week', true);   expect(openingView(null, true)).toBe('week')
expect(openingView(null, false)).toBe('agenda')
rememberView('agenda', false); expect(openingView(null, true)).toBe('week')
// localStorage that throws: openingView gives 'month', rememberView does not throw
```

`range.test.ts`: for anchor `2026-12-30`, a Sunday-first week is `2026-12-27` … `2027-01-02`, and a Saturday-first one starts `2026-12-26`; `periodDays('workweek', '2026-12-30', { firstDay: 0, workDays: [1, 2, 3, 4, 5] })` is `2026-12-28` to `2027-01-01`; with work days `[0, 5]` and a Saturday-first week it is Sunday `2026-12-27` to Friday `2027-01-01`; the agenda has 30 days; the month grid has 42.

`queries.test.tsx`: D5's cases stay, with `at` in place of `target`; add that a move of 15 minutes on the same day sends `{ at: { local: '…T09:22:33', zone } }` with the item's `If-Match`, and is drawn at the new time while pending. `useCalendarPost` asks `/posts/{id}` once, not at all for `null`, and does not write the composer's cache entry: `usePostCached(id)` stays empty.

- [ ] **Step 2: Run** `pnpm exec vitest run src/features/calendar/range.test.ts src/features/calendar/openingView.test.ts src/features/calendar/moves.test.ts src/features/calendar/queries.test.tsx`. Expected: FAIL.
- [ ] **Step 3: Implement.** `useCalendarPost` keys under `key('publishJobs', 'calendar', 'post', id)` with a stale time of 30 s: the composer's own entry never goes stale and must not be filled from here. `CalendarPage` passes `at: moveToDay(item.scheduled_at, zone, target)` and treats `workweek` as `month` until Task 6.
- [ ] **Step 4: Run** the tests of Step 2 plus `src/features/calendar/drag.test.tsx`, then typecheck, lint, and format check. Expected: PASS.
- [ ] **Step 5: Commit** `refactor(web): move calendar posts by wall-clock time`.

### Task 4: The block, the enlarged post, and its menu

**Files:**
- Create: `web/src/features/calendar/{PostBlock,PostDetails,PostMenu}.tsx`
- Modify: `web/src/i18n/en-US/calendar.json`
- Test: `web/src/features/calendar/{PostBlock,PostDetails,PostMenu}.test.tsx`

**Interfaces:**
- Consumes: `DayItem`, `useCalendarPost` (Task 3); `useMediaItems`, `MediaThumb`, `PlatformBadge`, `useAllAccounts`, `usePlatforms`.
- Produces:
  - `<PostBlock entry={DayItem} zone={string} />`: glyph, time, first line, and a visually hidden `item.label` sentence as its only accessible text
  - `<PostMenuItems item={CalendarItem} onMove={(() => void) | undefined} />`: `DropdownMenuItem`s, **Open post** as a `Link` to `/publish-jobs/{job_id}`
  - `<PostMenu item={CalendarItem | null} at={{ x: number; y: number }} onMove onClose />`: a `DropdownMenu` opened at a point of the window
  - `menuPoint(event: MouseEvent, block: HTMLElement): { x: number; y: number } | null`: null for touch; the pointer when it is over the block; else the block's lower start corner, for the keyboard
  - `<PostDetails entry={DayItem} anchor={DOMRect} zone campaignName={string | null} onMove onClose />`

- [ ] **Step 1: Write the failing tests.** New strings in `calendar.json`:

```json
"item": { "label": "{{time}}, {{text}}, {{status}}", "more": "More options" },
"details": { "label": "Post details", "loading": "Loading the whole post…", "ownVersions": "Some accounts get their own version of this post." },
"menu": { "open": "Open post", "move": "Move to…" }
```

  - `PostBlock`: name "9:07 AM, Teaser, Scheduled"; an empty first line shows the existing "no text" string; each of the six statuses draws a different glyph (`data-glyph`); a finished post has the muted color class and no opacity class; a pending one has `border-dashed`.
  - `PostDetails`: shows the first line and "Loading the whole post…" before the answer, then the full three-line text with its line breaks, one thumbnail per photo, the link, "Wed, Dec 30, 9:07 AM", the status, each account's name, and the campaign's name; a 500 keeps the first line and shows the error; `overrides` that are not empty show the `ownVersions` line; the only button is "More options"; Escape calls `onClose`; there is no link to the job outside the menu.
  - `PostMenu`: both entries for a scheduled post with `onMove`; only "Open post" without it; choosing "Move to…" calls `onMove` once and closes.
  - `menuPoint`: `pointerType: 'touch'` gives null; a point inside the block gives that point; `clientX: 0, clientY: 0` from the keyboard gives the block's corner, mirrored in right-to-left.

- [ ] **Step 2: Run** `pnpm exec vitest run src/features/calendar/PostBlock.test.tsx src/features/calendar/PostDetails.test.tsx src/features/calendar/PostMenu.test.tsx`. Expected: FAIL.
- [ ] **Step 3: Implement.** `PostDetails` is a controlled Radix `Popover` on a virtual anchor made from `anchor`, a snapshot, because the block's element may be replaced or gone. It covers the block (`sideOffset` of minus its height), is at least as wide as the block and at least 18.75rem, grows from the block's corner, and is still under `motion-reduce`. Its **⋯** button is the trigger of its own `DropdownMenu`, so the post stays enlarged while that menu is open. The block's tint is the campaign's color mixed into the surface, or `--raised` without one; text stays `--text`, finished text `--muted-text`.
- [ ] **Step 4: Run** the tests of Step 2, then typecheck, lint, and format check. Expected: PASS.
- [ ] **Step 5: Commit** `feat(web): add the calendar's post block, details, and menu`.

### Task 5: FullCalendar in postit's colors

**Files:**
- Modify: `web/package.json`, `web/pnpm-lock.yaml` (`pnpm add --save-exact @fullcalendar/react@7.2.0 temporal-polyfill@1.0.9`)
- Create: `web/src/features/calendar/CalendarGrid.tsx`, `web/src/features/calendar/sideScroll.ts`, `web/src/features/calendar/calendar.css`
- Test: `web/src/features/calendar/CalendarGrid.test.tsx`, `web/src/features/calendar/sideScroll.test.ts`, `web/src/features/calendar/calendarTheme.test.ts`

**Interfaces:**
- Consumes: Tasks 2 to 4.
- Produces:

```ts
interface CalendarGridProps {
  view: CalendarView
  date: Ymd
  zone: string
  localeTag: string
  week: Week
  items: DayItem[]
  /** Whether the caller may move posts at all. */
  canMove: boolean
  onOpen: (item: CalendarItem, block: HTMLElement) => void
  onMenu: (item: CalendarItem, at: { x: number; y: number }, block: HTMLElement) => void
  onDrop: (item: CalendarItem, at: WallTime) => void
  /** Absent when the caller cannot write posts. */
  onSlot?: (local: string) => void
}
```

`sideScroll.ts` produces `gridMinWidth(view: CalendarView, workDays: number): string | undefined`, `centerOffset(frame: DOMRect, day: DOMRect): number` (to add to `scrollLeft`), `edgeStep(x: number, frame: DOMRect): number`, and `startEdgeScroll(frame: HTMLElement): () => void` (returns its stop function).

- [ ] **Step 1: Write the failing tests.** `sideScroll.test.ts`:

```ts
expect(gridMinWidth('month', 5)).toBe('49rem')
expect(gridMinWidth('week', 5)).toBe('calc(4rem + 49rem)')     // 4rem for the hours
expect(gridMinWidth('workweek', 5)).toBe('calc(4rem + 35rem)')
expect(gridMinWidth('agenda', 5)).toBeUndefined()
const frame = new DOMRect(20, 0, 300, 400)                       // 20 to 320
expect(centerOffset(frame, new DOMRect(420, 0, 100, 50))).toBe(300)
expect(edgeStep(170, frame)).toBe(0)                             // nothing 48 px or more from an edge
expect(edgeStep(318, frame)).toBeGreaterThan(0)
expect(edgeStep(22, frame)).toBeLessThan(0)
expect(edgeStep(900, frame)).toBe(10)                            // at most 10 px a frame
```

  `CalendarGrid.test.tsx`: jsdom draws all FullCalendar views (checked on 2026-12-28), but has no layout, so nothing here drags. In both directions, with the clock at `2026-12-20T03:00:00Z` and the zone `Asia/Tokyo`:
  - a 23:30 Tokyo post sits under `[data-date="2026-12-20"]` in Month and Week;
  - a 23:50 post is drawn exactly once in Month, Week, and Agenda;
  - five posts on one day show three and "+2 more" in Month, and the link lists all five;
  - Work week with work days Monday to Friday has no Saturday or Sunday column; with seven work days it has seven columns;
  - Week starts on Saturday with `firstDay: 6`;
  - Agenda from December 20 shows a post on January 18 and not one on January 19;
  - in the week that holds March 14, 2027 in `America/New_York`, posts at 01:30 and 03:30 on the 14th sit on the 14th;
  - a click and Enter on a post call `onOpen` once with its item; `contextmenu` calls `onMenu` and is prevented; with `pointerType: 'touch'` it is prevented and calls nothing;
  - `useOpeningScroll(view, date, zone)`, exported for this test, gives the same value after the clock moves 30 minutes, and a new one after `date` changes.

  `calendarTheme.test.ts` reads `node_modules/@fullcalendar/react/themes/breezy/theme.css`, collects every `--fc-breezy-*` name except `--fc-breezy-border-style` (a line style that the theme sets itself, not a color), adds `--fc-breezy-event`, `--fc-breezy-event-contrast`, and `--fc-breezy-background-event`, and asserts that `calendar.css` defines each one from a `var(--…)` token and holds no color literal and no `.fc-breezy-` selector.

- [ ] **Step 2: Run** `pnpm exec vitest run src/features/calendar/CalendarGrid.test.tsx src/features/calendar/sideScroll.test.ts src/features/calendar/calendarTheme.test.ts`. Expected: FAIL.
- [ ] **Step 3: Implement.** Import `skeleton.css`, `themes/breezy/theme.css`, then `calendar.css`; import no palette. The props that are decided:

| Option | Value |
|---|---|
| `plugins` | breezy theme, daygrid, timegrid, list, interaction |
| `views` | `dayGridMonth`, `timeGridWeek`, `workweek` (`timeGrid`, one week, `hiddenDays` from the week), `agenda` (`list`, 30 days) |
| `headerToolbar`, `allDaySlot`, `eventDurationEditable` | `false` |
| `timeZone`, `locale`, `firstDay`, `direction` | `zone`, `localeTag`, `week.firstDay`, the document's direction |
| `now` | a function, `() => clock.now()`. FullCalendar reads a plain value once and then advances it by the machine's clock, so it would drift from the app clock |
| `slotDuration`, `snapDuration`, `slotHeaderInterval` | `00:15:00`, `00:15:00`, `01:00:00` |
| `slotMinHeight` | 22 |
| `scrollTime` | `useOpeningScroll`: `openingScroll`, computed again only when `view` or `date` changes |
| `dayMaxEvents`, `eventMaxStack` | 3, 3 |
| `eventDisplay`, `nowIndicator`, `height` | `block`, `true`, `100%` |
| `eventLongPressDelay` | 500 |
| `eventAllow` | the drop's start is after the clock's current time |

  Each event's `id` is the job ID and its end is 15 minutes after its start, or local midnight if that comes first. It is `editable` when `canMove`, `scheduled`, and not pending, and never in Agenda. `eventDrop` calls `revert()` first, then `onDrop(item, dragTarget(item.scheduled_at, zone, delta))`. View and date changes go through the controller's `changeView(view, date)`; the grid never navigates by itself. `dateClick` passes through `slotTime`. The menu listens on the wrapper and finds the block by the `data-job-id` that `eventDidMount` sets. Text FullCalendar shows ("+N more", close, no posts) comes from `calendar.json`.
  The grid sits in a frame with `overflow-x: auto` and an inner box of `gridMinWidth`. Center today after FullCalendar has laid the new dates out (two animation frames after `datesSet`; one effect earlier finds no cells), once per view and period, so the minute refresh never scrolls it back. FullCalendar scrolls only its own elements during a drag, so `eventDragStart` starts `startEdgeScroll` on the frame and `eventDragStop` and unmounting stop it. It follows both `mousemove` and `touchmove`.
- [ ] **Step 4: Run** the tests of Step 2, then typecheck, lint, format check, and `pnpm build`. Expected: PASS. Note the size of the `index` chunk for Task 6. The build already warns about it (638.90 kB on 2026-12-28), so the warning alone is not a failure.
- [ ] **Step 5: Commit** `feat(web): draw the calendar with FullCalendar`.

### Task 6: The toolbar and the page

**Files:**
- Modify: `web/src/features/calendar/{CalendarToolbar,CalendarPage}.tsx`, `web/src/routes.tsx`, `web/src/i18n/en-US/calendar.json`, `web/package.json`, `web/pnpm-lock.yaml` (`pnpm remove @dnd-kit/core`)
- Delete: the files listed under File Structure
- Test: `web/src/features/calendar/{CalendarToolbar,CalendarPage,moves.page}.test.tsx`

**Interfaces:**
- Consumes: Tasks 2 to 5; `RescheduleDialog`, `useCanActOnJob`, `useAccess`, `useMediaQuery('(min-width: 960px)')`.
- Produces: the page at `/calendar`, loaded with `lazy` inside `Suspense` with `<Loading />`; navigation to `/compose/new?at=YYYY-MM-DDTHH:MM`, the time in the calendar's zone.

- [ ] **Step 1: Write the failing tests.** Strings that change: `previous` and `next` become per view ("Previous month", "Previous week", "Previous work week", "Previous 30 days", and the same with "Next"); `view.workweek` "Work week"; `moved` "Moved to {{time}}." with the day and the time; `hidden_one` "{{count}} post is on a day outside your work week.", `hidden_other` "{{count}} posts are on days outside your work week.", `showWeek` "Show the full week". `zone`, `showMore`, and `drag.*` go.

  `CalendarToolbar.test.tsx`: the controls come in the order Today, campaign filter, previous, next, title, then the four views; the title is the last child of its group, so no button follows it there; Today is disabled only when today is inside the period, and in Work week when it is anywhere in that week, so on a Saturday it is not a button that does nothing; the current view has `aria-pressed="true"`; no time zone is shown.

  `CalendarPage.test.tsx`, in both directions: D5's cases for preferences loading and failing, calendar failing, the filter, a wrong date in the URL, unknown kinds, and the empty message, which is now a `role="status"` line in the second row, so the empty grid stays on screen and clickable; plus:
  - opening view: the URL wins; the remembered view without one; Agenda below 960 px; choosing a view below 960 px leaves the remembered one alone;
  - with no saved zone and the browser in Los Angeles, it draws Los Angeles days; with `UTC` saved, it draws UTC days;
  - Work week with two posts on Saturday and one filtered out says "1 post is on a day outside your work week."; its button opens Week on the same date;
  - a click enlarges the post and the URL does not change; Escape returns focus to the block;
  - with a post enlarged, a click on an empty slot closes it and stays on `/calendar`; the next click on that slot opens the composer; the same with the menu open and with "+N more" open;
  - an enlarged post stays open through a refresh, shows the new status, and closes when the post is gone from the range;
  - an empty slot opens `/compose/new?at=2026-12-21T09:00` from Month; a `view` delegate's click does nothing;
  - "Move to…" is in the menu for the owner and a whole-workspace `publish` delegate, and absent for a `view` delegate, a limited `publish` delegate, and a finished post.

  `moves.page.test.tsx` replaces `CalendarGrid` with a stub that keeps its props, then calls `onDrop`. It carries over D5's cases from `drag.test.tsx`: moved, held, 409, 412, ambiguous and nonexistent times opening **Move to…** on the dropped time, a refusal with violations, offline, two drops where the first is refused, a time that passed during the drag (no request, the `passed` line), results naming their post, and results cleared by a later drop or another period. New: a 15-minute change sends the new time, and the result line names the day and the time.

- [ ] **Step 2: Run** `pnpm exec vitest run src/features/calendar`. Expected: FAIL in the three files named here.
- [ ] **Step 3: Implement.** The toolbar is a container-query grid: one line when the page is at least 68rem wide, the views on a second line below that, and the arrows with the title on their own line below 40rem, where the four views become equal parts of the full width and none is cut off. The title truncates and never wraps. The filter is `OptionSelect` with `fill` in a fixed 11rem box. The view buttons share one font weight. The arrows mirror in right-to-left. To tell a closing click from a new one, note on `pointerdown` (capture, on the grid's wrapper) whether a post, a menu, or FullCalendar's list (found by our `popoverClass`) is open, and ignore the slot click that follows. The page is a full-height column, so only the grid scrolls. The shell's `main` grows with its content, so the grid must not add to it: put it in a `relative` box that takes the remaining height, at least 24rem, and fill that box with an absolutely positioned child. In a window too short for 24rem, the page scrolls as well. Choosing a view writes `view` to the URL for every view, Month included, and calls `rememberView`.
- [ ] **Step 4: Run** `pnpm exec vitest run src/features/calendar src/routes.test.tsx src/components/kit/kitGuard.test.ts`, then typecheck, lint, format check, and `pnpm build`. Check that `dnd-kit` appears nowhere under `web/` outside `node_modules`, that FullCalendar is only in chunks loaded with the calendar page, that each of those is under 500 kB, and that `index` is no larger than Task 5 noted. Expected: PASS.
- [ ] **Step 5: Commit** `feat(web): redesign the calendar page`.

### Task 7: A new post from an empty slot

**Files:**
- Modify: `web/src/features/compose/ComposerPage.tsx`, `web/src/features/publish/PublishDialog.tsx`
- Test: `web/src/features/publish/PublishDialog.test.tsx`

**Interfaces:**
- Consumes: `at` in the composer's URL (Task 6); `effectiveZone` (Task 2); `isPast` (Task 3).
- Produces: `PublishDialog` prop `startAt?: string | null` (`YYYY-MM-DDTHH:MM`, read in the dialog's zone).

- [ ] **Step 1: Write the failing tests**, through `ComposerRoute`, with the clock at `2026-12-20T03:00:00Z` and the preference `Asia/Tokyo`:
  - `/compose/p1?at=2026-12-21T09:15` opens the dialog on "Later" with the date `2026-12-21` and the time `09:15`, and the check request carries `{ local: '2026-12-21T09:15:00', zone: 'Asia/Tokyo' }`; nothing is scheduled without the confirmation;
  - the user can change the time, and can go back to "Now";
  - `at=2026-12-20T11:00` (passed), `at=2026-02-31T09:00`, and `at=soon` open the dialog on "Now";
  - from `/compose/new?at=…`, the time is still there after the first save changes the address.
- [ ] **Step 2: Run** `pnpm exec vitest run src/features/publish/PublishDialog.test.tsx`. Expected: FAIL.
- [ ] **Step 3: Implement.** Read `at` once when the dialog opens; accept it only if the day exists (`isYmd`), the time matches `HH:MM`, and it is not past.
- [ ] **Step 4: Run** `pnpm exec vitest run src/features/publish src/features/compose`, then typecheck, lint, and format check. Expected: PASS.
- [ ] **Step 5: Commit** `feat(web): start a post from a calendar slot`.

### Task 8: End-to-end checks and documents

**Files:**
- Modify: `web/e2e/d5.spec.ts`, `docs/design/system/components/Calendar/{README.md,preview.html}`, `docs/contracts/03. publishing roadmap.md` (D5), `AGENTS.md` (project state), `docs/plans/2026-12-20-d5-web-calendar-verification-done.md`
- Create: `docs/plans/2026-12-28-calendar-redesign-verification-done.md`
- Delete: `web/e2e/d5.spec.ts-snapshots/calendar-month-{ltr,rtl}-win32.png`, replaced by the new set

- [ ] **Step 1: Rewrite the end-to-end spec.** Add the two fields to `fixedDecember`'s preferences, and route `/posts/{id}`. Cases:
  - the live flow of D5, with the block itself dragged a day in Month, then **Open post** from the right-click menu to the job page;
  - in Week, a drag down by one slot sends 15 minutes later, and one sideways keeps the minutes of a 10:07 post; in both directions;
  - a drop on the last column in both directions, as today;
  - `buttons stay put`: the positions of every toolbar button are the same after each of 12 clicks on Next in each view, at widths of 1440, 1000, and 390 px;
  - at 390 px, in both directions: Month, Week, and Work week are wider than their frame, the page is not, and today is in view; a post held at the frame's edge scrolls it and drops on the day under the pointer; in a context with touch, a sideways swipe that starts on a post or on an empty slot scrolls the grid, moves nothing, and opens nothing (send raw `Input.dispatchTouchEvent`s: Chromium's `synthesizeScrollGesture` arrives as a tap here); all four view buttons fit;
  - at 844 × 390 px (a phone on its side) the grid is at least 24rem high, and the page scrolls to its end;
  - a click on an empty slot reaches the composer with the time filled in;
  - after two minute ticks of the page's clock, a week scrolled by hand has not moved;
  - screenshots of Month and Week in both directions, in the light theme, and of Month in the dark theme.
- [ ] **Step 2: Reset the development database**, which the maintainer allowed: `./db.sh drop development --force`, then start the server so it migrates. If the first admin or an account is needed, the spec's own setup creates it.
- [ ] **Step 3: Run it** as described in D5's verification entry 1, with `--update-snapshots`. If the passwords are not available to you, record that in the verification file instead. Expected: PASS.
- [ ] **Step 4: Update the design system.** The README describes the four views, the toolbar order and why the title is last, the tinted block with a glyph per status, the enlarged post, the menu, three posts then "+N more", and Agenda below 960 px. `preview.html` shows the Month view with the new toolbar and one enlarged post.
- [ ] **Step 5: Update the records.** Contract 03: turn the redesign note into "As built", and mark the D5 notes it replaces; the notes on the preference zone and on schedule violations say what an unset zone means. `AGENTS.md`: the four views, drag by day and time, and the week settings. D5's verification file: close entries 2 and 3 as replaced by this plan.
- [ ] **Step 6: Write the verification file.** Each entry has the item, why an agent cannot do it, and its trigger ("before merging this plan" unless noted):
  1. Accept the new screenshots, in both themes.
  2. On a real phone or tablet: a swipe scrolls in both directions, press and hold drags, also to a day that was off screen, a tap enlarges, and no browser menu appears.
  3. Judge the mirrored calendar in right-to-left.
  4. With NVDA: a post's name, the enlarged post, and the menu opened with Shift+F10 are announced, and focus returns to the post. Trigger: the D4 batched verification run.
- [ ] **Step 7: Commit** `docs: record the calendar redesign`.

---

## Finishing the branch

Run once, after Task 8 and the final review: `pnpm typecheck`, `pnpm lint`, `pnpm format:check`, `pnpm build`, and one full `pnpm test`, because the zone rule touches many pages; `cargo xtask openapi --check`; the cargo checks from Global Constraints. Fix every finding. Write `docs/plans/2026-12-28-calendar-redesign-deferred.md` only for an issue that truly cannot be fixed here.
