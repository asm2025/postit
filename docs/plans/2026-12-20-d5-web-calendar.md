# D5 Web Calendar Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** A `/calendar` page in the web client with month, week, and agenda views over `GET /calendar`, where a `publish` user moves a scheduled post to another day by dragging it, or to any time with **Move to…**.

**Architecture:** One small backend addition: each calendar item carries the `If-Match` tag of its job. The web side has five parts:
- a pure zone-math module, the one owner of wall-clock arithmetic, shared with `ScheduleInput`;
- shared pieces lifted out of the job page: the whole-job access rule, the status tones, and the reschedule dialog;
- a calendar query and an optimistic move mutation, kept under the `publishJobs` key so existing invalidations refresh the calendar;
- three views drawn from the kit;
- drag through `@dnd-kit/core`.

**Tech Stack:**
- Backend: Rust (axum, sqlx, utoipa).
- Web: React 19, TanStack Query 5, React Router 8, i18next, Tailwind 4 and the Radix kit, `@dnd-kit/core`.
- Tests: vitest with MSW and jsdom, Playwright (opt-in).

**Spec:** `docs/specs/2026-12-20-d5-web-calendar-design.md`

## Global Constraints

- **Spelling:** US English in code, comments, copy, commit messages, and i18n keys.
- **Packages:** pnpm only, never npm. Run pnpm from PowerShell, because the Git Bash pnpm shim is broken.
- **Cargo target:** `CARGO_TARGET_DIR=K:/cargo-target/postit` (Windows path form) for every cargo command.
- **Scoped tests:** run only the scope a task names:
  - web: `pnpm exec vitest run <paths>`, checking that only those files ran;
  - backend: `cargo test -p postit-api --test publishing calendar`.
  - The whole-project cheap checks stay: `pnpm typecheck`, `pnpm lint`, `pnpm format:check`, and `cargo clippy --workspace --all-targets --all-features -- -D warnings`. A full suite runs only once, at branch finish, if needed.
- **No migrations.** This phase adds no schema; the single-migration policy is untouched.
- **ETags are opaque on the client.** Send back exactly what the server gave; never build one from a version.
- **Calendar range:** `[from, to)`, at most 62 days, enforced by the server.
- **Kit rules:** pages build from `src/components/kit/`. `kitGuard.test.ts` forbids a raw `<table>` or `<select>` in a page. There are no "Back to …" links; the calendar is top level, so it gets no `handle`.
- **Agenda span:** today plus 30 days; **Show more** adds 30 more.
- **Month cell:** at most 3 items, then "+N more".
- **Refresh:** stale time 30 s, a 60 s refresh while visible, and refetch on focus.
- **Direction:** every view is tested with `document.documentElement.dir` set to `'ltr'` and to `'rtl'` (the `describe.each` pattern in `ScheduleInput.test.tsx`).
- **Commit trailer:** `Co-Authored-By: <model that did the work> <noreply@anthropic.com>`.

## Review Focus

1. **The browser zone is not the preference zone.** Example: the browser in `America/Los_Angeles` and the preference `Asia/Tokyo`, with a job at 23:30 Tokyo time. The job must sit on the Tokyo day. Moving it a day must send `{ local: "<next day>T23:30:00", zone: "Asia/Tokyo" }`. Owned by Task 2 (`moveToDay`) and Task 5 (placement test).
2. **A drop onto a day where the item's wall time does not exist or happens twice.** A 02:30 job dropped on a spring-forward or fall-back day must roll back and open **Move to…** on that day. For an ambiguous time the dialog shows the two offsets. It must never leave the item on the new day. Owned by Task 6.
3. **The job starts publishing while it is being dragged.** The server answers 409 `not_reschedulable`. The item must return to its old day with a sentence saying it already started. Owned by Task 4 (mutation) and Task 6 (message).
4. **The same job sits in two cached ranges.** A month grid's spill-over days overlap the next month's range. An optimistic move and its rollback must update both, so the job never shows twice or vanishes. Owned by Task 4.
5. **A delegate whose limit covers only some of the job's accounts.** They see the item, but cannot drag it and get no **Move to…**, as on the job page. Owned by Task 3 (the rule) and Task 5 (no drag handle rendered).

---

## File Structure

**Backend:**
- `backend/crates/data/src/publishing/jobs.rs`: `CalendarJob.version` and the query selects `j.version`.
- `backend/crates/api/src/dto_publishing.rs`: `CalendarItemDto.etag`.
- `backend/crates/api/tests/publishing.rs`: the etag tests.
- `backend/openapi.json`, `web/src/api/schema.d.ts`, `mobile/lib/api/`: regenerated.
- `backend/.sqlx/`: refreshed with `./db.sh prepare`.

**Web:**
- `web/src/lib/zone.ts` (new): wall-clock math in a named zone. Its private helpers move here from `ScheduleInput.tsx`.
- `web/src/workspace/useJobActions.ts` (new): `useCanActOnJob()`.
- `web/src/features/queue/statusTone.ts` (new): job status to tone classes, used by the queue badges and the calendar.
- `web/src/features/queue/RescheduleDialog.tsx` (new): extracted from `PublishJobPage.tsx`.
- `web/src/features/calendar/` (new):
  - `range.ts`: which days a view shows and the `[from, to)` it asks for;
  - `queries.ts`: `useCalendar` and `useMoveCalendarItem`;
  - `CalendarItem.tsx`, `MonthView.tsx`, `WeekView.tsx`, `AgendaView.tsx`, `DayMore.tsx`, `CalendarToolbar.tsx`, `CalendarPage.tsx`;
  - `dnd.tsx`: dnd-kit context, draggable, droppable, and announcements;
  - tests beside each file.
- `web/src/i18n/en-US/calendar.json` (new), registered in `web/src/i18n/index.ts` and `i18next.d.ts`.
- `web/src/routes.tsx`, `web/src/components/Shell.tsx`: route and nav item.
- `web/e2e/d5.spec.ts` (new).

**Docs:**
- `docs/contracts/03. publishing roadmap.md`: "As built (D5)".
- `AGENTS.md`: project state.
- `docs/plans/2026-12-20-d5-web-calendar-verification.md`.

---

### Task 1: Calendar items carry their job's `If-Match` tag

**Files:**
- Modify: `backend/crates/data/src/publishing/jobs.rs` (the `CalendarJob` struct near line 224 and `JobRepo::calendar` near line 400)
- Modify: `backend/crates/api/src/dto_publishing.rs` (`CalendarItemDto` near line 416 and its `From`)
- Test: `backend/crates/api/tests/publishing.rs`

**Interfaces:**
- Produces: `CalendarItemDto.etag: String`, the value of `ETag(version).header_value()`, that is `"\"v{n}\""`. The web reads it as `components['schemas']['CalendarItemDto']['etag']`.

- [ ] **Step 1: Write the failing tests** next to `calendar_304_on_matching_etag_and_changes_after_reschedule`:
  - `calendar_item_etag_reschedules_the_job`: schedule a job (`scheduled_at(&w, &[w.a], "2036-06-01T12:00:00Z")`), GET the calendar for that day, take `items[0]["etag"]`, then PATCH `/api/v1/publish-jobs/{id}` with `{"at": "2036-06-01T18:00:00Z"}` and `if-match` set to that value. Assert 200.
  - `calendar_item_etag_is_stale_after_a_change`: take the item's `etag`, reschedule once with the job's own tag (from `res`), then PATCH again with the item's old `etag`. Assert 412 and `body["code"] == "version_conflict"`.
- [ ] **Step 2: Run them and see them fail.** Run `cargo test -p postit-api --test publishing calendar_item_etag`. Expected: FAIL, because `items[0]["etag"]` is null.
- [ ] **Step 3: Implement.**
  - Add `pub version: i64` to `CalendarJob` and select `j.version` in the query (`i64::from(row.version)`).
  - In the DTO, add `/// The job's entity tag; send it as If-Match to reschedule from the calendar. pub etag: String`, set from `ETag(job.version).header_value().to_str()`. A `"v{n}"` value is always ASCII, so convert with `unwrap_or_default` after `to_str().map(str::to_owned)`.
  - `ETag` lives in `crate::preconditions`.
- [ ] **Step 4: Refresh the sqlx offline cache.** Run `./db.sh prepare` (needs the dev Postgres). Expected: `backend/.sqlx/` changes for the calendar query only.
- [ ] **Step 5: Run them and see them pass.** Run `cargo test -p postit-api --test publishing calendar`. Expected: every calendar test passes, the existing ones included.
- [ ] **Step 6: Regenerate the clients.** Run `cargo xtask openapi`, then `cargo xtask openapi --check`. Expected: `openapi.json`, `schema.d.ts`, and `mobile/lib/api/` change; the check passes.
- [ ] **Step 7: Gates.** Run `cargo fmt --check` and `cargo clippy --workspace --all-targets --all-features -- -D warnings`. Expected: clean.
- [ ] **Step 8: Commit** `feat(api): calendar items carry the job's If-Match tag`.

### Task 2: Zone math and calendar ranges

**Files:**
- Create: `web/src/lib/zone.ts`, `web/src/lib/zone.test.ts`
- Modify: `web/src/components/kit/ScheduleInput.tsx`: delete its private `zoneOffsetMs` and `dateIn`, and import them from `@/lib/zone`
- Create: `web/src/features/calendar/range.ts`, `web/src/features/calendar/range.test.ts`

**Interfaces:**
- Produces, in `@/lib/zone`. `Ymd` is a `YYYY-MM-DD` string.
  - `zoneOffsetMs(zone: string, utcMs: number): number` (moved);
  - `dateIn(ms: number, zone: string): Ymd` (moved, now exported);
  - `timeIn(ms: number, zone: string): string`, which returns `HH:MM:SS`;
  - `startOfDay(ymd: Ymd, zone: string): number`, the epoch ms of local midnight. When midnight does not exist, it is the first instant of that day.
  - `addDays(ymd: Ymd, n: number): Ymd`, pure calendar arithmetic with no zone;
  - `weekdayOf(ymd: Ymd): number`, where 0 is Sunday;
  - `moveToDay(scheduledAt: string, zone: string, target: Ymd): { local: string; zone: string }`, where `local` is `${target}T${timeIn(...)}`.
- Produces, in `@/features/calendar/range`:
  - `type CalendarView = 'month' | 'week' | 'agenda'`;
  - `firstDayOfWeek(localeTag: string): number`: `new Intl.Locale(tag).getWeekInfo?.().firstDay ?? weekInfo?.firstDay`, mapped so 7 becomes 0; the fallback is 0;
  - `viewDays(view: CalendarView, anchor: Ymd, weekStart: number, agendaDays: number): Ymd[]`. Month gives the 42 days of the 6-week grid that holds `anchor`'s month, week gives 7, and agenda gives `agendaDays` days starting at `anchor`.
  - `rangeOf(days: Ymd[], zone: string): { from: string; to: string }`, as ISO UTC: the start of `days[0]` and the start of the day after the last.

- [ ] **Step 1: Write the failing tests.**
  - `zone.test.ts`:
    - `dateIn(Date.parse('2026-12-20T14:30:00Z'), 'Asia/Tokyo') === '2026-12-20'` and `dateIn(Date.parse('2026-12-20T15:30:00Z'), 'Asia/Tokyo') === '2026-12-21'`.
    - `startOfDay('2026-03-08', 'America/New_York') === Date.parse('2026-03-08T05:00:00Z')` and `startOfDay('2026-03-09', 'America/New_York') === Date.parse('2026-03-09T04:00:00Z')`. Together they give a 23-hour day.
    - `moveToDay('2026-12-20T14:30:00Z', 'Asia/Tokyo', '2026-12-22')` deep-equals `{ local: '2026-12-22T23:30:00', zone: 'Asia/Tokyo' }`.
    - `addDays('2026-12-31', 1) === '2027-01-01'`.
    - `weekdayOf('2026-12-20') === 0`.
  - `range.test.ts`:
    - `viewDays('month', '2026-12-20', 0, 30)` has length 42, starts `'2026-11-29'`, and ends `'2027-01-09'`.
    - With `weekStart` 1, the same call starts `'2026-11-30'`.
    - `viewDays('week', '2026-12-20', 0, 30)` is `'2026-12-20'` … `'2026-12-26'`.
    - `rangeOf(viewDays('week', '2026-03-08', 0, 30), 'America/New_York')` deep-equals `{ from: '2026-03-08T05:00:00.000Z', to: '2026-03-15T04:00:00.000Z' }`.
    - `firstDayOfWeek('en-US') === 0`.
- [ ] **Step 2: Run them and see them fail.** Run `pnpm exec vitest run src/lib/zone.test.ts src/features/calendar/range.test.ts`. Expected: FAIL, because the modules are missing.
- [ ] **Step 3: Implement both modules.**
  - `startOfDay` uses the same two-pass offset trick as `scheduleInstant`. If the result's `dateIn` is the previous day, step forward to the first instant whose `dateIn` is `ymd`.
  - `addDays` works through `Date.UTC`.
- [ ] **Step 4: Run them, plus the moved helpers' consumer.** Run `pnpm exec vitest run src/lib/zone.test.ts src/features/calendar/range.test.ts src/components/kit/ScheduleInput.test.tsx`. Expected: PASS.
- [ ] **Step 5: Commit** `feat(web): zone math and calendar ranges`.

### Task 3: Shared job pieces: the access rule, status tones, and the reschedule dialog

**Files:**
- Create: `web/src/workspace/useJobActions.ts`, `web/src/workspace/useJobActions.test.tsx`
- Create: `web/src/features/queue/statusTone.ts`
- Create: `web/src/features/queue/RescheduleDialog.tsx`
- Modify: `web/src/features/queue/PublishJobPage.tsx` (the `canJobActions` line, and the `move`, `ambiguous`, and dialog block from about line 84 to line 230)
- Modify: `web/src/features/queue/JobList.tsx:111`, so the status badge uses the tone

**Interfaces:**
- Produces:
  - `useCanActOnJob(): boolean`, true when `access.atLeast('publish') && (access.own || workspace.current?.all_accounts === true)`. Keep the comment explaining why a limited delegate is excluded.
  - `JOB_STATUS_TONE: Record<JobStatus, string>`: Tailwind classes, drawn from the kit's tokens, for the border-start stripe and badge accent. Every one of the six statuses is in it.
  - `jobStatusTone(status: JobStatus): string`.
  - The `RescheduleDialog` component:

```ts
interface RescheduleDialogProps {
  open: boolean
  onOpenChange: (open: boolean) => void
  jobId: string
  etag: string | null
  zone: string
  /** Shown under the title: the job's current time. */
  currentLabel: string
  /** Prefills the input; a calendar opening after a failed drop passes the dropped day. */
  initial?: ScheduleValue | null
  /** Violations to show at once, such as the ambiguity of a failed drop. */
  initialViolations?: Violation[]
  onMoved: (outcome: { moved: string[]; failed: string[] }) => void
}
```

  The dialog owns `useRescheduleJob(jobId)`, the ambiguity buttons, `ViolationList`, and `ErrorText`.

- [ ] **Step 1: Write the failing test.** In `useJobActions.test.tsx`, check the hook's result in four workspaces:
  - own workspace: true;
  - a `publish` delegate with `all_accounts: true`: true;
  - a `publish` delegate with `all_accounts: false`: false;
  - an `edit` delegate: false.

  Use `delegatedWorkspaceFixture`.
- [ ] **Step 2: Run it and see it fail.** Run `pnpm exec vitest run src/workspace/useJobActions.test.tsx`. Expected: FAIL.
- [ ] **Step 3: Implement the hook, the tone map, and the dialog.** Then rewire `PublishJobPage` to use `useCanActOnJob()` and `<RescheduleDialog …>`, and `JobList` to use `jobStatusTone`. Behavior and copy stay the same.
- [ ] **Step 4: Run the hook test and every queue test.** Run `pnpm exec vitest run src/workspace/useJobActions.test.tsx src/features/queue`. Expected: PASS, with the existing `PublishJobPage` reschedule and ambiguity tests unchanged.
- [ ] **Step 5: Commit** `refactor(web): share the job access rule, status tones, and reschedule dialog`.

### Task 4: Calendar query and the optimistic move

**Files:**
- Create: `web/src/features/calendar/queries.ts`, `web/src/features/calendar/queries.test.tsx`

**Interfaces:**
- Consumes: `CalendarItemDto` (with `etag`), `moveToDay` and `startOfDay` (Task 2), and `useWsKey`.
- Produces:
  - `type CalendarItem = components['schemas']['CalendarItemDto']`
  - `calendarKey(key: WsKey, from: string, to: string)`, which is `key('publishJobs', 'calendar', from, to)`. It sits under `publishJobs`, so `useRescheduleJob`, `useCancelJob`, and publishing already refresh it.
  - `useCalendar(from: string, to: string)`: `GET /api/v1/calendar`, `staleTime: 30_000`, `refetchOnWindowFocus: true`, and a refetch every 60 s driven by `useNow(60_000)` from the clock seam (an effect calls `refetch` when `now` changes and `document.hidden` is false). It returns only items with `kind === 'job'`.
  - `useMoveCalendarItem()`: a mutation over `{ item: CalendarItem; target: Ymd; zone: string }` that resolves to a `MoveResult`:

```ts
type MoveResult =
  | { kind: 'moved'; held: number }
  | { kind: 'started' }                       // 409 not_reschedulable
  | { kind: 'changed' }                       // 412
  | { kind: 'pickTime'; violations: Violation[] } // 422 with schedule_time_ambiguous or schedule_time_nonexistent
  | { kind: 'refused'; message: string }      // any other ApiError, 403 account_not_in_scope included
  | { kind: 'offline'; message: string }      // a network error
```

  - `onMutate` cancels and snapshots every query matching `key('publishJobs', 'calendar')` with `getQueriesData`, then uses `setQueriesData` to set the item's `scheduled_at` to the instant of `moveToDay(...)` (computed with `scheduleInstant`) in every range that holds it, adding it to a range the new time enters and removing it from one it leaves. The moved item carries `pending: true` in a client-only overlay map rather than in the DTO.
  - Any result other than `moved` restores the snapshots.
  - Every result invalidates `key('publishJobs')`.
  - The mutation never throws to the caller: errors are mapped to a result.

- [ ] **Step 1: Write the failing tests.** Use MSW handlers for `/api/v1/calendar` and `PATCH /api/v1/publish-jobs/:id`, and seed two overlapping ranges in the cache.
  - `moves the item in every cached range that holds it`: after `mutate`, both ranges show the new `scheduled_at` before the response lands.
  - `sends the wall time in the preference zone with the item's etag`: the request body is `{ at: { local: '2026-12-22T23:30:00', zone: 'Asia/Tokyo' } }` and `If-Match` is the item's `etag`.
  - `rolls back on 409 not_reschedulable`: the result is `{ kind: 'started' }` and both ranges hold the original time.
  - `rolls back on 412`: the result is `{ kind: 'changed' }`.
  - `ambiguous time asks for a time`: a 422 with a `schedule_time_ambiguous` violation gives `{ kind: 'pickTime' }` carrying that violation, and the ranges are rolled back.
  - `reports held deliveries`: a 200 with `{ moved: ['d1'], failed: ['d2', 'd3'] }` gives `{ kind: 'moved', held: 2 }`.
  - `ignores unknown kinds`: a response item with `kind: 'occurrence'` is not returned by `useCalendar`.
- [ ] **Step 2: Run them and see them fail.** Run `pnpm exec vitest run src/features/calendar/queries.test.tsx`. Expected: FAIL.
- [ ] **Step 3: Implement as specified above.**
- [ ] **Step 4: Run them and see them pass.** Same command. Expected: PASS.
- [ ] **Step 5: Commit** `feat(web): calendar query and optimistic move`.

### Task 5: Views, page, route, and nav (read-only)

**Files:**
- Create: `web/src/features/calendar/CalendarItem.tsx`, `MonthView.tsx`, `WeekView.tsx`, `AgendaView.tsx`, `DayMore.tsx`, `CalendarToolbar.tsx`, `CalendarPage.tsx`, `CalendarPage.test.tsx`
- Create: `web/src/i18n/en-US/calendar.json`, and register the `calendar` namespace in `web/src/i18n/index.ts` and `i18next.d.ts`
- Modify: `web/src/routes.tsx`: add `{ path: 'calendar', element: <CalendarPage /> }` next to `queue`, and add `'/calendar'` to the top-level list near line 60
- Modify: `web/src/components/Shell.tsx`: a `NavItem to="/calendar"` with lucide `CalendarDays`, right after Queue
- Modify: `web/src/components/Shell.test.tsx`: the expected nav list gains `['Calendar', '/calendar']` after Queue

**Interfaces:**
- Consumes: Tasks 2 to 4, `usePreferences`, `useAllAccounts`, `usePlatforms`, `PlatformBadge`, `useCampaigns`, `OptionSelect`, `useFormat`, and `useCanActOnJob`.
- Produces:
  - `CalendarItem` props: `{ item: CalendarItem; zone: string; pending?: boolean; draggable: boolean; onMove?: () => void }`. It is a `Link` to `/publish-jobs/${item.job_id}`. Its accessible name is `"{time}, {text}, {status}"`, with `text_head` in `<bdi dir="auto">` and `queue:noText` when the text is empty. Its border-start color is `campaign_color` (an inline style) or `jobStatusTone(status)`. `published`, `canceled`, `failed`, and `partial` are muted. A "Move to…" menu item shows when `onMove` is set.
  - `DayCell` slot props, used by Task 6: each view renders days through `renderDay(ymd: Ymd, items: CalendarItem[]): ReactNode`, so Task 6 can wrap cells in droppables without touching the views.
  - URL state through `useSearchParams`:
    - `view` (default `month`);
    - `date` (default `dateIn(clock.now(), zone)`);
    - `campaign`: empty means all, the literal `none` means no campaign, and otherwise a campaign ID.
  - The toolbar holds Previous, Today, Next, the view switch (`pillClass` tabs), the campaign `OptionSelect` (`anyLabel` set to "All campaigns", plus a "No campaign" option, then the campaigns), and the zone name as a link to `/profile`.
- Copy, in `calendar.json` (exact):
  - `title`: "Calendar"
  - `view.month`: "Month"
  - `view.week`: "Week"
  - `view.agenda`: "Agenda"
  - `today`: "Today"
  - `previous`: "Previous"
  - `next`: "Next"
  - `zone`: "Times in {{zone}}"
  - `campaign.all`: "All campaigns"
  - `campaign.none`: "No campaign"
  - `more`: "+{{count}} more"
  - `showMore`: "Show more"
  - `empty`: "Nothing scheduled in these days."
  - `move.menu`: "Move to…"

  Task 6 adds its own keys.

- [ ] **Step 1: Write the failing tests** in `CalendarPage.test.tsx`, wrapped in `describe.each(['ltr', 'rtl'])`. Use preferences `timezone: 'Asia/Tokyo'`, the browser zone left at the test default (UTC), and a test clock at `2026-12-20T03:00:00Z`.
  - `month view places a 23:30 Tokyo job on its Tokyo day`: a job at `2026-12-20T14:30:00Z` sits in the cell labeled for December 20, not 21.
  - `month view asks for the 6-week grid`: the calendar request's `from` is `2026-11-28T15:00:00.000Z` (Tokyo midnight of Nov 29) and its `to` is `2027-01-09T15:00:00.000Z`.
  - `a crowded day shows three and "+N more"`: 5 jobs on one day show 3 links and a "+2 more" button. The button opens `DayMore`, which lists all 5.
  - `week view lists the week in time order`.
  - `agenda view shows 30 days and Show more fetches the next 30`.
  - `campaign filter narrows items`: choosing "No campaign" hides items that have `campaign_id`.
  - `item links to its job and uses the campaign color`.
  - `today goes back to today's month`: from `?date=2027-03-01`, Today sets `date=2026-12-20`.
  - `nothing renders until preferences load`: while preferences are pending, there is no grid in the DOM.
  - In both directions, `month grid uses logical classes only`: no element in the calendar carries a `left-`, `right-`, `ml-`, `mr-`, `pl-`, `pr-`, `border-l`, or `border-r` class (a regex over every `className`). jsdom does no layout, so the mirroring itself is checked by Task 7's screenshots.
- [ ] **Step 2: Run them and see them fail.** Run `pnpm exec vitest run src/features/calendar/CalendarPage.test.tsx`. Expected: FAIL.
- [ ] **Step 3: Implement the views, page, i18n, route, and nav.** Weekday headers come from `Intl.DateTimeFormat(tag, { weekday: 'short', timeZone: 'UTC' })` over `startOfDay(ymd, 'UTC')`. Day numbers come from the same formatter with `day: 'numeric'`. The month grid is CSS grid, 7 columns, with logical properties only.
- [ ] **Step 4: Run the new and touched tests.** Run `pnpm exec vitest run src/features/calendar src/components/Shell.test.tsx src/routes.test.tsx src/i18n src/components/kit/kitGuard.test.ts src/backLinkGuard.test.ts`. Expected: PASS.
- [ ] **Step 5: Commit** `feat(web): calendar page with month, week, and agenda views`.

### Task 6: Drag to reschedule, and Move to…

**Files:**
- Install: in PowerShell, from `web/`, run `pnpm add @dnd-kit/core` (pin the exact resolved version, as the other dependencies are pinned)
- Create: `web/src/features/calendar/dnd.tsx`, `web/src/features/calendar/drag.test.tsx`
- Modify: `CalendarPage.tsx` (wrap the views with `CalendarDnd`, add the message region and the `RescheduleDialog`), `calendar.json`

**Interfaces:**
- Consumes: `useMoveCalendarItem` and `MoveResult` (Task 4), the `renderDay` slot and `CalendarItem.draggable`/`onMove` (Task 5), `RescheduleDialog` (Task 3), and `useCanActOnJob` (Task 3).
- Produces, in `dnd.tsx`:
  - `CalendarDnd({ zone, todayYmd, nowMs, onDrop, children })`. `onDrop` has the signature `(item: CalendarItem, target: Ymd) => void`. The component wraps `DndContext` with `PointerSensor` (activation distance 6 px) and `KeyboardSensor`, plus i18n `accessibility.announcements` and `screenReaderInstructions`.
  - `DraggableItem` and `DroppableDay({ ymd, children })`.
  - `canDropOn(item, target, todayYmd, zone, nowMs): boolean`. It is false for a day before `todayYmd`, false for `target === todayYmd` when `startOfDay(target) + time-of-day of the item` is at or before `nowMs`, and false when `target` is the item's own day.
- Rules:
  - Drag and **Move to…** apply only to `status === 'scheduled'` items, and only when `useCanActOnJob()` is true. The agenda view gets **Move to…** but no droppables.
  - A rejected target is not a drop target (`useDroppable({ disabled })`), and an invalid drop does nothing.
- Result handling: a message region (`role="status"`, the same markup as the job page's lines) shows one line per result. Copy, in `calendar.json` (exact):
  - `moved`: "Moved to {{day}}."
  - `held`: reuse `queue:reschedule.held`
  - `started`: "This post already started or was canceled, so it stayed where it was."
  - `changed`: "This post changed somewhere else. It is back where it was; try again."
  - `refused`: the server's message, through `messageFor`
  - `offline`: the server's message, through `messageFor`
  - `pickTime` shows no line. It opens `RescheduleDialog` with `initial: { local: moveToDay(...).local, zone }` and the result's violations.
  - `drag.instructions`: "Press space to pick up a post, use the arrow keys to move it by a day, and press space again to drop it, or escape to cancel."
  - `drag.picked`: "Picked up {{text}}."
  - `drag.over`: "Over {{day}}."
  - `drag.dropped`: "Dropped on {{day}}."
  - `drag.canceled`: "Move canceled."

- [ ] **Step 1: Write the failing tests** in `drag.test.tsx`. dnd-kit measures droppables with `getBoundingClientRect`, so give a test helper `layoutGrid(container)` that stubs each `[data-day]` cell's rect as a 100×100 square in a 7-column grid. Drive drags with the keyboard sensor: focus the handle, then `{Space}`, `{ArrowRight}`, `{Space}`.
  - `dragging a scheduled item a day moves it and says so`: the PATCH is sent, the item shows in the new cell at once, and the status line reads "Moved to …".
  - `409 rolls back and explains`: the item is back in its old cell and the `started` sentence shows.
  - `412 rolls back and asks to try again`.
  - `an ambiguous time opens Move to… on that day`: the dialog is open, its input shows the dropped day, and the two offset buttons show.
  - `held deliveries are reported`.
  - `past days are not drop targets`: dragging onto yesterday sends no request.
  - `view and limited publish delegates get no drag handle and no Move to…`
  - `finished items are not draggable`
  - `Move to… from an item menu opens the dialog for that job`
  - Each case runs in both directions, `describe.each(['ltr', 'rtl'])`. In `rtl`, `{ArrowLeft}` moves to the next day, which is dnd-kit's coordinate getter over mirrored rects, so `layoutGrid` mirrors the columns when `dir` is `rtl`.
- [ ] **Step 2: Run them and see them fail.** Run `pnpm exec vitest run src/features/calendar/drag.test.tsx`. Expected: FAIL.
- [ ] **Step 3: Implement.**
- [ ] **Step 4: Run the calendar tests.** Run `pnpm exec vitest run src/features/calendar src/i18n`. Expected: PASS.
- [ ] **Step 5: Run the web checks.** In PowerShell from `web/`, run `pnpm typecheck; pnpm lint; pnpm format:check; pnpm build`. Expected: clean.
- [ ] **Step 6: Commit** `feat(web): drag to reschedule on the calendar`.

### Task 7: E2E, docs, and the human checks

**Files:**
- Create: `web/e2e/d5.spec.ts`, reusing `web/e2e/support.ts` steps
- Modify: `docs/contracts/03. publishing roadmap.md`: add an "As built (D5)" paragraph after the D5 section
- Modify: `AGENTS.md` ("Built so far": D5 done, no mobile screens yet)
- Create: `docs/plans/2026-12-20-d5-web-calendar-verification.md`

- [ ] **Step 1: Write `d5.spec.ts`.** Opt-in, like D4's. It schedules a post on the mock agent for tomorrow at 10:00 in the preference zone, opens `/calendar`, and finds the item on tomorrow. It drags it (mouse) to the day after, opens the item, and sees the job page show that day at 10:00. It also takes a `toHaveScreenshot` of the month view in `ltr` and `rtl` (set `dir` on `<html>`). These screenshots are the "visual tests" the roadmap asks for; D4 has no DOM-snapshot practice to follow.
- [ ] **Step 2: Typecheck the spec.** Run `pnpm exec tsc --noEmit -p tsconfig.node.json` (it includes `e2e`). Expected: clean. Do not run the spec; its run is a human check.
- [ ] **Step 3: Write the "As built (D5)" note.** Cover:
  - the phase-start check result: custom views with `@dnd-kit/core`, and why FullCalendar and react-big-calendar were not used;
  - `CalendarItemDto.etag`;
  - the preference-zone rule;
  - drag changes the day only and **Move to…** changes the time;
  - the whole-job access rule;
  - the open item: E1 occurrences.
- [ ] **Step 4: Write the verification file.** Its entries:
  1. Run `web/e2e/d5.spec.ts` against the dev compose stack with the mock agent and accept its screenshots.
  2. Drag with a real mouse and a touch screen in Chrome and Firefox, including a long-distance drag across a month.
  3. Keyboard drag with a screen reader (NVDA), checking the announcements.
  4. Move a natively scheduled job and see the `held` line.

  For each, say why an agent cannot do it (needs a browser and hands, or the stack and a person to judge). The trigger is the D4 batched verification run, so these join it.
- [ ] **Step 5: Final checks.**
  - Backend: `cargo fmt --check`, `cargo clippy --workspace --all-targets --all-features -- -D warnings`, `cargo check --workspace --all-targets`, `cargo xtask openapi --check`.
  - Web: `pnpm typecheck; pnpm lint; pnpm format:check; pnpm build`.
  - Run `pnpm exec vitest run src/features/calendar src/features/queue src/workspace src/components src/i18n src/lib src/routes.test.tsx`.
  - Expected: clean. Record the narrowed scope in the task report.
- [ ] **Step 6: Commit** `docs: D5 as built, e2e spec, verification`.
