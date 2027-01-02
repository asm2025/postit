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
- **Browser zone in tests:** vitest runs in the machine's zone, which is not UTC on every machine. Every calendar and zone test file sets `process.env.TZ = 'America/Los_Angeles'` in `beforeAll` (Node honors it at runtime, on Windows too) and restores it in `afterAll`, so the browser zone always differs from the preference zones the tests use.
- **Agenda span:** 30 days starting today (today and the next 29); **Show more** adds 30 more. Each 30-day chunk is its own request and cache entry: one growing range would pass the 62-day cap on the second click.
- **Month cell:** at most 3 items, then "+N more".
- **Refresh:** stale time 30 s, a 60 s refresh while visible, and refetch on focus.
- **Direction:** every view is tested with `document.documentElement.dir` set to `'ltr'` and to `'rtl'` (the `describe.each` pattern in `ScheduleInput.test.tsx`).
- **Commit trailer:** `Co-Authored-By: <model that did the work> <noreply@anthropic.com>`.

## Review Focus

1. **The browser zone is not the preference zone.** Example: the browser in `America/Los_Angeles` and the preference `Asia/Tokyo`, with a job at 23:30 Tokyo time. The job must sit on the Tokyo day. Moving it a day must send `{ local: "<next day>T23:30:00", zone: "Asia/Tokyo" }`. Owned by Task 2 (`moveToDay`) and Task 5 (placement test).
2. **A drop onto a day where the item's wall time does not exist or happens twice.** A 02:30 job dropped on a spring-forward or fall-back day must roll back and open **Move to…** on that day. For an ambiguous time the dialog shows the two offsets. It must never leave the item on the new day. Owned by Task 6.
3. **The job starts publishing while it is being dragged.** The usual answer is **412**, not 409: a worker's claim bumps the job's version (`touch_job` in `deliveries.rs`), and `PublishingService::reschedule` compares versions before it looks at the deliveries. 409 `not_reschedulable` comes only when the calendar already holds the job's newest tag. So the 412 sentence must cover a post that started, and must not tell the user to try again. Owned by Task 4 (mutation) and Task 6 (message).
4. **The same job sits in two cached ranges, or two moves overlap.** A month grid's spill-over days overlap the next month's range, and a user can drop a second item before the first answer lands. The pending position is an overlay drawn from the move mutations in flight, never a cache write, so every range agrees, a failed move cannot undo another one, and a refetch during a move cannot pull the item back. Owned by Task 4.
5. **A delegate whose limit covers only some of the job's accounts.** They see the item, but cannot drag it and get no **Move to…**, as on the job page. Owned by Task 3 (the rule) and Task 5 (no drag handle rendered).

---

## File Structure

**Backend:**
- `backend/crates/data/src/publishing/jobs.rs`: `CalendarJob.version` and the query selects `j.version`.
- `backend/crates/api/src/preconditions.rs`: `ETag::tag`, the one owner of the `"v{n}"` text.
- `backend/crates/api/src/dto_publishing.rs`: `CalendarItemDto.etag`.
- `backend/crates/data/src/publishing/deliveries.rs`, `DeliveryDto`: how many times a delivery was tried and when last (Task 7).
- `backend/crates/api/tests/publishing.rs`: the etag tests and the tries test.
- `backend/openapi.json`, `web/src/api/schema.d.ts`, `mobile/lib/api/`: regenerated.
- `backend/crates/data/.sqlx/`: refreshed with `./db.sh prepare`.

**Web:**
- `web/src/lib/zone.ts` (new): wall-clock math in a named zone. Its private helpers move here from `ScheduleInput.tsx`.
- `web/src/workspace/useJobActions.ts` (new): `useCanActOnJob()`.
- `web/src/workspace/keys.ts`: exports `type WsKey`; `jobQueries.ts` imports it instead of its local copy.
- `web/src/features/queue/statusTone.ts` (new): job status to tone classes, used by the queue badges and the calendar.
- `web/src/features/queue/RescheduleDialog.tsx` (new): extracted from `PublishJobPage.tsx`.
- `web/src/features/calendar/` (new):
  - `range.ts`: which days a view shows and the `[from, to)` it asks for;
  - `queries.ts`: `useCalendarRanges`, `useMoveCalendarItem`, `usePendingMoves`, and `applyPending`;
  - `CalendarItem.tsx`, `MonthView.tsx`, `WeekView.tsx`, `AgendaView.tsx`, `DayMore.tsx`, `CalendarToolbar.tsx`, `CalendarPage.tsx`;
  - `dnd.tsx`: dnd-kit context, draggable, droppable, and announcements;
  - tests beside each file.
- `web/src/i18n/en-US/calendar.json` (new), registered in `web/src/i18n/index.ts` and `i18next.d.ts`.
- `web/src/features/queue/DeliveryRow.tsx`, `web/src/i18n/en-US/queue.json`: the tries line (Task 7).
- `web/src/routes.tsx`, `web/src/components/Shell.tsx`: route and nav item.
- `web/e2e/d5.spec.ts` (new).

**Docs:**
- `docs/contracts/03. publishing roadmap.md`: "As built (D5)".
- `AGENTS.md`: project state.
- `docs/plans/2026-12-20-d5-web-calendar-verification-done.md`.

---

### Task 1: Calendar items carry their job's `If-Match` tag

**Files:**
- Modify: `backend/crates/data/src/publishing/jobs.rs` (the `CalendarJob` struct near line 224 and `JobRepo::calendar` near line 400)
- Modify: `backend/crates/api/src/preconditions.rs` (`ETag`)
- Modify: `backend/crates/api/src/dto_publishing.rs` (`CalendarItemDto` near line 416 and its `From`)
- Test: `backend/crates/api/tests/publishing.rs`

**Interfaces:**
- Produces: `ETag::tag(self) -> String`, the text `"v{n}"` with its quotes, which `header_value` now builds from. `CalendarItemDto.etag: String` is `ETag(version).tag()`. The web reads it as `components['schemas']['CalendarItemDto']['etag']`.

- [ ] **Step 1: Write the failing tests** next to `calendar_304_on_matching_etag_and_changes_after_reschedule`:
  - `calendar_item_etag_reschedules_the_job`: schedule a job (`scheduled_at(&w, &[w.a], "2036-06-01T12:00:00Z")`), GET the calendar for that day, take `items[0]["etag"]`, then PATCH `/api/v1/publish-jobs/{id}` with `{"at": "2036-06-01T18:00:00Z"}` and `if-match` set to that value. Assert 200.
  - `calendar_item_etag_is_stale_after_a_change`: take the item's `etag`, reschedule once with the job's own tag (from `res`), then PATCH again with the item's old `etag`. Assert 412 and `body["code"] == "version_conflict"`.
- [ ] **Step 2: Run them and see them fail.** Run `cargo test -p postit-api --test publishing calendar_item_etag`. Expected: FAIL, because `items[0]["etag"]` is null.
- [ ] **Step 3: Implement.**
  - Add `pub version: i64` to `CalendarJob` and select `j.version` in the query (`i64::from(row.version)`).
  - In `crate::preconditions`, add `pub fn tag(self) -> String { format!("\"v{}\"", self.0) }` with a doc comment, and make `header_value` call `HeaderValue::from_str(&self.tag())`, keeping its fallback. `check_if_match` builds its `bare` comparison from `current.tag()` too, and `of_body` keeps only its `-{hash}` suffix logic. The format then has one owner.
  - In the DTO, add `/// The job's entity tag; send it as If-Match to reschedule from the calendar. pub etag: String`, set from `ETag(job.version).tag()`.
- [ ] **Step 4: Refresh the sqlx offline cache.** Run `./db.sh prepare` from Git Bash, or its twin `./db.ps1 prepare` from PowerShell (needs the dev Postgres). Expected: `backend/.sqlx/` changes for the calendar query only.
- [ ] **Step 5: Run them and see them pass.** Run `cargo test -p postit-api --test publishing calendar`. Expected: every calendar test passes, the existing ones included. Then run `cargo test -p postit-api --lib preconditions`, because Step 3 rewires `header_value` and `check_if_match`. Expected: PASS, unchanged.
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
  - `firstDayOfWeek(localeTag: string): number`: `new Intl.Locale(tag).getWeekInfo?.().firstDay ?? weekInfo?.firstDay`, mapped so 7 becomes 0; the fallback is 0. `tsconfig.app.json` has `lib: ["ES2023", "DOM"]`, which may not type `getWeekInfo` or `weekInfo`; if so, read them through a small local interface and do not widen `lib`;
  - `viewDays(view: CalendarView, anchor: Ymd, weekStart: number, agendaDays: number): Ymd[]`. Month gives the 42 days of the 6-week grid that holds `anchor`'s month, week gives 7, and agenda gives `agendaDays` days starting at `anchor`.
  - `rangeOf(days: Ymd[], zone: string): { from: string; to: string }`, as ISO UTC: the start of `days[0]` and the start of the day after the last.
  - `AGENDA_CHUNK = 30` and `agendaChunks(anchor: Ymd, count: number): Ymd[][]`: `count` consecutive 30-day spans from `anchor`, each one request.
  - `shiftAnchor(view: CalendarView, anchor: Ymd, step: -1 | 1): Ymd`: month goes to the first of the previous or next month, week moves 7 days, and agenda moves 30.
  - `periodDays(view, anchor, weekStart, agendaCount): { first: Ymd; last: Ymd }`: what the toolbar title names. Month gives the first and last of `anchor`'s month (not the grid's spill-over days), week the 7 days, and agenda the first and last loaded day.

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
    - `agendaChunks('2026-12-20', 3)` has 3 spans of 30 days; the second starts `'2027-01-19'`. Every span passed to `rangeOf` is at most 62 days.
    - `shiftAnchor('month', '2026-12-20', 1) === '2027-01-01'`, `shiftAnchor('month', '2026-03-31', -1) === '2026-02-01'`, `shiftAnchor('week', '2026-12-20', -1) === '2026-12-13'`, and `shiftAnchor('agenda', '2026-12-20', 1) === '2027-01-19'`.
    - `periodDays('month', '2026-12-20', 0, 1)` is `{ first: '2026-12-01', last: '2026-12-31' }`.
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

  - Its input and problem state start from `initial` and `initialViolations` on every opening, so render the stateful body only while `open` and key it by `jobId`. Otherwise one calendar item's time leaks into the next item's dialog.
  - It reads `etag` from its props at the moment of each submit and never copies it into state. After a 412 the refetch brings a new tag, and a copied one would fail on every retry.
  - `PublishJobPage` keeps its own message state for a failed cancel, which today shares `problem` with the dialog.

- [ ] **Step 1: Write the failing test.** In `useJobActions.test.tsx`, check the hook's result in four workspaces:
  - own workspace: true;
  - a `publish` delegate with `all_accounts: true`: true;
  - a `publish` delegate with `all_accounts: false`: false;
  - an `edit` delegate: false.

  Use `delegatedWorkspaceFixture`.
- [ ] **Step 2: Run it and see it fail.** Run `pnpm exec vitest run src/workspace/useJobActions.test.tsx`. Expected: FAIL.
- [ ] **Step 3: Implement the hook, the tone map, and the dialog.** Then rewire `PublishJobPage` to use `useCanActOnJob()` and `<RescheduleDialog …>`, and `JobList` to use `jobStatusTone`. Behavior and copy stay the same, except that the dialog's input starts empty on each opening.
- [ ] **Step 4: Run the hook test and every queue test.** Run `pnpm exec vitest run src/workspace/useJobActions.test.tsx src/features/queue`. Expected: PASS, with the existing `PublishJobPage` reschedule and ambiguity tests unchanged.
- [ ] **Step 5: Commit** `refactor(web): share the job access rule, status tones, and reschedule dialog`.

### Task 4: Calendar query and the optimistic move

**Files:**
- Create: `web/src/features/calendar/queries.ts`, `web/src/features/calendar/queries.test.tsx`
- Modify: `web/src/workspace/keys.ts` (export `type WsKey = ReturnType<typeof useWsKey>`) and `web/src/features/queue/jobQueries.ts` (import it; delete the local type at line 47)

**Interfaces:**
- Consumes: `CalendarItemDto` (with `etag`), `moveToDay`, `startOfDay`, and `agendaChunks` (Task 2), `scheduleInstant`, and `useWsKey`.
- Produces:
  - `type CalendarItem = components['schemas']['CalendarItemDto']`
  - `calendarKey(key: WsKey, from: string, to: string)`, which is `key('publishJobs', 'calendar', from, to)`. It sits under `publishJobs`, so `useRescheduleJob`, `useCancelJob`, and publishing already refresh it.
  - `useCalendarRanges(ranges: { from: string; to: string }[])`: one `GET /api/v1/calendar` per range through `useQueries`, each under its own `calendarKey`, with `staleTime: 30_000`, `refetchOnWindowFocus: true`, and a refetch every 60 s driven by `useNow(60_000)` from the clock seam (an effect refetches when `now` changes and `document.hidden` is false). It returns `{ items, isPending, error }`: the items of every range with `kind === 'job'`, merged by `job_id` and sorted by `scheduled_at`. Month and week pass one range; the agenda passes one per chunk.
  - `useMoveCalendarItem()`: a mutation over `{ item: CalendarItem; target: Ymd; zone: string }` that resolves to a `MoveResult`:

```ts
type MoveResult =
  | { kind: 'moved'; held: number }
  | { kind: 'started' }                       // 409 not_reschedulable
  | { kind: 'changed' }                       // 412
  | { kind: 'pickTime'; violations: Violation[] } // 422 with schedule_time_ambiguous or schedule_time_nonexistent
  | { kind: 'refused'; message: string; violations: Violation[] } // any other ApiError, 403 account_not_in_scope included
  | { kind: 'offline'; message: string }      // a network error
```

  - The mutation has `mutationKey: key('publishJobs', 'calendar', 'move')`. It never writes to the query cache, so there are no snapshots and no rollback.
  - `onSettled` returns `qc.invalidateQueries({ queryKey: key('publishJobs') })`. TanStack keeps the mutation pending until that promise settles, so after a 200 the item stays on its new day until the refetch shows it there, and after a refusal it returns to the day the server has.
  - The mutation never throws to the caller: errors are mapped to a result. `refused` carries the answer's `violations` (empty when it has none): `messageFor` turns every 422 into "The request was not valid.", which hides a `schedule_in_past`.
  - The mutation sets `networkMode: 'always'`. The default, `'online'`, pauses it while the browser is offline: the item would stay pending with no message, and the move would go out unannounced on reconnect. `always` makes the request fail at once and gives `offline`.
  - Callers read each drop's result from `mutateAsync(vars).then(show)`, never from callbacks passed to `mutate(vars, { onSuccess })`: TanStack Query fires those only for the latest call on the hook, so with two drops in flight the first one's message would be lost.
  - `usePendingMoves(): Map<string, { item: CalendarItem; scheduledAt: string }>`: `useMutationState` over that mutation key with `status: 'pending'`, keyed by `job_id`; `scheduledAt` is the ISO instant of `moveToDay(...)`, through `scheduleInstant`.
  - `applyPending(items: CalendarItem[], pending, from: string, to: string): { item: CalendarItem; pending: boolean }[]`: drops every item whose job is pending, then adds each pending item, with its new `scheduled_at`, whose new time falls in `[from, to)`, and sorts the result by `scheduled_at` then `job_id`, so a moving item takes its place in the day's time order. The views draw only its output, so every range agrees on where a moving item is.

- [ ] **Step 1: Write the failing tests.** Use MSW handlers for `/api/v1/calendar` and `PATCH /api/v1/publish-jobs/:id`, and seed two overlapping ranges in the cache.
  - `shows the item on its new day in every range while the move is pending`: with the PATCH held open, `applyPending` over each of two overlapping ranges places the item on the new day once and nowhere else, and the query cache still holds the server's time.
  - `keeps the item pending until the refetch lands`: after a 200, the pending map still holds the item until the calendar refetch answers with the new time.
  - `a failed move does not undo another`: start two moves, fail the first with 409, and the second item still shows on its new day.
  - `a refetch during a move does not pull the item back`: a calendar refetch with the old time lands while the PATCH is open, and the item stays on its new day.
  - `agenda chunks are separate requests`: `useCalendarRanges` over 3 agenda chunks sends 3 requests, none over 62 days, and merges their items.
  - `sends the wall time in the preference zone with the item's etag`: the request body is `{ at: { local: '2026-12-22T23:30:00', zone: 'Asia/Tokyo' } }` and `If-Match` is the item's `etag`.
  - `rolls back on 409 not_reschedulable`: the result is `{ kind: 'started' }`, and once it settles the pending map is empty and both ranges show the original time.
  - `rolls back on 412`: the result is `{ kind: 'changed' }`.
  - `ambiguous time asks for a time`: a 422 with a `schedule_time_ambiguous` violation gives `{ kind: 'pickTime' }` carrying that violation, and the item is back on its old day.
  - `a past time is refused with its violation`: a 422 with `schedule_in_past` gives `{ kind: 'refused' }` carrying that violation.
  - `an offline browser refuses at once`: with TanStack's `onlineManager.setOnline(false)` (restored in `afterEach`) and the PATCH failing with `HttpResponse.error()`, the result is `{ kind: 'offline' }` and the pending map is empty.
  - `applyPending keeps time order`: an item moved into a day with an earlier and a later item sits between them.
  - `reports held deliveries`: a 200 with `{ moved: ['d1'], failed: ['d2', 'd3'] }` gives `{ kind: 'moved', held: 2 }`.
  - `ignores unknown kinds`: a response item with `kind: 'occurrence'` is not returned by `useCalendarRanges`.
  - `refreshes every 60 s while visible`: advancing the test clock by 60 s sends one more calendar request; with `document.hidden` stubbed to `true`, advancing it again sends none.
  - `two concurrent moves each report their own result`: two `mutateAsync` calls, the first answered 409 and the second 200, resolve to `{ kind: 'started' }` and `{ kind: 'moved', held: 0 }` respectively.
- [ ] **Step 2: Run them and see them fail.** Run `pnpm exec vitest run src/features/calendar/queries.test.tsx`. Expected: FAIL.
- [ ] **Step 3: Implement as specified above.**
- [ ] **Step 4: Run them and see them pass.** Run `pnpm exec vitest run src/features/calendar/queries.test.tsx src/features/queue`. The queue tests cover the `WsKey` import change. Expected: PASS.
- [ ] **Step 5: Commit** `feat(web): calendar query and optimistic move`.

### Task 5: Views, page, route, and nav (read-only)

**Files:**
- Create: `web/src/features/calendar/CalendarItem.tsx`, `MonthView.tsx`, `WeekView.tsx`, `AgendaView.tsx`, `DayMore.tsx`, `CalendarToolbar.tsx`, `CalendarPage.tsx`, `CalendarPage.test.tsx`
- Create: `web/src/i18n/en-US/calendar.json`, and register the `calendar` namespace in `web/src/i18n/index.ts` and `i18next.d.ts`
- Modify: `web/src/routes.tsx`: add `{ path: 'calendar', element: <CalendarPage /> }` next to `queue`, and add `'/calendar'` to the top-level list near line 60
- Modify: `web/src/components/Shell.tsx`: a `NavItem to="/calendar"` with lucide `CalendarDays`, right after Queue, labeled `t('shell.calendar')`
- Modify: `web/src/i18n/en-US/common.json`: `shell.calendar`: "Calendar"
- Modify: `web/src/components/Shell.test.tsx`: the expected nav list gains `['Calendar', '/calendar']` after Queue

**Interfaces:**
- Consumes: Tasks 2 to 4, `usePreferences`, `useAllAccounts`, `usePlatforms`, `PlatformBadge`, `useCampaigns({ includeArchived: true, page: 1, pageSize: 100 })` (as `JobList` calls it), `OptionSelect`, `useFormat`, and `useCanActOnJob`.
- Produces:
  - `CalendarItem` props: `{ item: CalendarItem; zone: string; pending?: boolean; handle?: ReactNode; onMove?: () => void }`. The item is a `div` row whose children are siblings, never nested in each other:
    - the `handle` slot, which Task 6 fills with the drag handle (empty in this task);
    - a `Link` to `/publish-jobs/${item.job_id}`, whose accessible name is `"{time}, {text}, {status}"`, with `text_head` in `<bdi dir="auto">` and `queue:noText` when the text is empty;
    - when `onMove` is set, an actions menu button (`aria-label` from `item.actions`) built on `@/components/ui/dropdown-menu`, holding **Move to…**.

    Its border-start color is `campaign_color` (an inline style) or `jobStatusTone(status)`. `published`, `canceled`, `failed`, and `partial` are muted. `pending` dims the row and sets `aria-busy`.
  - `DayMore` is a popover on `@/components/ui/popover` listing the day's items with **Move to…** but no drag handle: the popover sits in a portal over the cells a drag would drop on, so dragging starts only from items in the grid.
  - `DayCell` slot props, used by Task 6: each view renders days through `renderDay(ymd: Ymd, items: { item: CalendarItem; pending: boolean }[]): ReactNode`, so Task 6 can wrap cells in droppables without touching the views. Every day cell carries `data-day={ymd}`.
  - The page draws `applyPending(items, usePendingMoves(), from, to)` (Task 4), never the raw query items.
  - URL state through `useSearchParams`:
    - `view` (default `month`);
    - `date` (default today, `dateIn(now, zone)` with `now` from `useNow(60_000)`, so a page left open past midnight moves to the new day);
    - `campaign`: empty means all, the literal `none` means no campaign, and otherwise a campaign ID.
  - Failures: when preferences fail to load, the page shows `ErrorScreen` with a retry, as the job page does; it must not stay blank. When a calendar request fails with nothing loaded, `ErrorText` and a retry button take the grid's place; when a refresh fails over loaded items, the items stay and `ErrorText` shows above them.
  - The agenda's chunk count is page state, starting at 1; **Show more** adds one, and changing `view` or `date` resets it.
  - The toolbar holds:
    - the period title, an `h2` (the page's one `h1` is the `PageHeader`, reading "Calendar"). It names `periodDays` (Task 2): `Intl.DateTimeFormat(tag, { month: 'long', year: 'numeric', timeZone: 'UTC' })` in the month view ("December 2026"), and `formatRange` of the first and last day with `{ month: 'short', day: 'numeric', year: 'numeric', timeZone: 'UTC' }` in the week and agenda views;
    - Previous and Next, which set `date` to `shiftAnchor(view, date, ∓1)`, and Today;
    - the view switch (`pillClass` tabs);
    - the campaign `OptionSelect` (`anyLabel` set to "All campaigns", plus a "No campaign" option, then the campaigns);
    - the zone name as a link to `/profile`.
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
  - `more`: "+{{count}} more" (one key, as `queue:reschedule.held` does; the text reads the same in every English plural form)
  - `showMore`: "Show more"
  - `empty`: "Nothing scheduled in these days."
  - `move.menu`: "Move to…"
  - `item.actions`: "Actions for {{text}}"
  - `item.label`: "{{time}}, {{text}}, {{status}}"

  Task 6 adds its own keys.

- [ ] **Step 1: Write the failing tests** in `CalendarPage.test.tsx`, wrapped in `describe.each(['ltr', 'rtl'])`. Use preferences `timezone: 'Asia/Tokyo'`, the browser zone set to `America/Los_Angeles` (see Global Constraints), and a test clock at `2026-12-20T03:00:00Z`.
  - `month view places a 23:30 Tokyo job on its Tokyo day`: a job at `2026-12-20T14:30:00Z` sits in the cell labeled for December 20, not 21.
  - `month view asks for the 6-week grid`: the calendar request's `from` is `2026-11-28T15:00:00.000Z` (Tokyo midnight of Nov 29) and its `to` is `2027-01-09T15:00:00.000Z`.
  - `a crowded day shows three and "+N more"`: 5 jobs on one day show 3 links and a "+2 more" button. The button opens `DayMore`, which lists all 5, each with its actions menu and none with a drag handle.
  - `week view lists the week in time order`.
  - `agenda view shows 30 days and Show more fetches the next 30`.
  - `campaign filter narrows items`: choosing "No campaign" hides items that have `campaign_id`.
  - `item links to its job and uses the campaign color`.
  - `today goes back to today's month`: from `?date=2027-03-01`, Today sets `date=2026-12-20`.
  - `the title names the period`: the month view shows "December 2026"; Next sets `date=2027-01-01` and shows "January 2027"; in the week view Previous sets `date=2026-12-13`.
  - `week view across a DST change`: preferences `America/New_York`, `?view=week&date=2026-03-08`; a job at `2026-03-08T04:30:00Z` (23:30 on Mar 7) is not shown, and jobs at `2026-03-08T05:30:00Z` and `2026-03-15T03:30:00Z` (00:30 Mar 8 and 23:30 Mar 14) sit on Mar 8 and Mar 14.
  - `week start follows the locale`: with `firstDayOfWeek` stubbed to return 1, the month grid's first header is Monday and its first cell is `2026-11-30`.
  - `the item's link keeps its role`: each item exposes a `link` named `"{time}, {text}, {status}"`, and its actions button is not inside the link.
  - `nothing renders until preferences load`: while preferences are pending, there is no grid in the DOM.
  - `a preferences failure shows an error with a retry`, and `a calendar failure shows an error with a retry`.
  - In both directions, `month grid uses logical classes only`: no element in the calendar carries a `left-`, `right-`, `ml-`, `mr-`, `pl-`, `pr-`, `border-l`, or `border-r` class (a regex over every `className`). jsdom does no layout, so the mirroring itself is checked by Task 8's screenshots.
- [ ] **Step 2: Run them and see them fail.** Run `pnpm exec vitest run src/features/calendar/CalendarPage.test.tsx`. Expected: FAIL.
- [ ] **Step 3: Implement the views, page, i18n, route, and nav.** Weekday headers come from `Intl.DateTimeFormat(tag, { weekday: 'short', timeZone: 'UTC' })` over `startOfDay(ymd, 'UTC')`. Day numbers come from the same formatter with `day: 'numeric'`. The month grid is CSS grid, 7 columns, with logical properties only.
- [ ] **Step 4: Run the new and touched tests.** Run `pnpm exec vitest run src/features/calendar src/components/Shell.test.tsx src/routes.test.tsx src/i18n src/components/kit/kitGuard.test.ts src/backLinkGuard.test.ts`, then `pnpm typecheck` from PowerShell. Expected: PASS.
- [ ] **Step 5: Commit** `feat(web): calendar page with month, week, and agenda views`.

### Task 6: Drag to reschedule, and Move to…

**Files:**
- Install: in PowerShell, from `web/`, run `pnpm add @dnd-kit/core` (pin the exact resolved version, as the other dependencies are pinned)
- Create: `web/src/features/calendar/dnd.tsx`, `web/src/features/calendar/drag.test.tsx`
- Modify: `CalendarPage.tsx` (wrap the views with `CalendarDnd`, add the message region and the `RescheduleDialog`), `calendar.json`

**Interfaces:**
- Consumes: `useMoveCalendarItem` and `MoveResult` (Task 4), the `renderDay` slot and `CalendarItem`'s `handle` and `onMove` (Task 5), `applyPending` and `usePendingMoves` (Task 4), `RescheduleDialog` (Task 3), and `useCanActOnJob` (Task 3).
- Produces, in `dnd.tsx`:
  - `CalendarDnd({ view, zone, todayYmd, nowMs, onDrop, children })`. `onDrop` has the signature `(item: CalendarItem, target: Ymd) => void`. The component wraps `DndContext` with:
    - `collisionDetection: dayCollision` (exported): `pointerWithin(args)` when `args.pointerCoordinates` is set, else `rectIntersection(args)` for the keyboard. The default is `rectIntersection` for both, and dnd-kit leaves disabled droppables out of the collision list. A pointer over a refused day, or still over the item's own day, would then drop on any enabled neighbor the item's box overlaps by a pixel, and move a live post to a day the user never pointed at;
    - `PointerSensor` (activation distance 6 px);
    - `KeyboardSensor` with `keyboardCodes: { start: ['Space'], cancel: ['Escape', 'Tab'], end: ['Space'] }`. The default also starts on Enter, and drops on Tab, which would move a post by accident. Tab cancels here, so focus never leaves a drag that is still running;
    - `coordinateGetter: dayCoordinates(view)`. The default moves 25 px per arrow press, which does not leave a 100 px cell. `dayCoordinates` reads `context.droppableRects` and the enabled `context.droppableContainers` and returns coordinates that center the collision rect on the target cell. ArrowLeft and ArrowRight pick the nearest enabled cell in that screen direction on the same row, so right-to-left mirrors with no special case because its rects are mirrored. In the month view, ArrowUp and ArrowDown pick the cell in the same column one row up or down; in the week view they return `currentCoordinates`, so they do nothing rather than take dnd-kit's 25 px default step. Any other key returns `undefined`;
    - i18n `accessibility.announcements` and `screenReaderInstructions`.
  - `DragHandle({ item })`: a kit icon button (`GripVertical`, `aria-label` from `drag.handle`) that uses `useDraggable`'s `setActivatorNodeRef`, `listeners`, and `attributes`. The draggable's `setNodeRef` goes on the item row, so it moves as a whole. The handle carries `touch-none` (`touch-action: none`): without it a touch drag scrolls the page and the browser cancels the pointer. Pass `attributes: { roleDescription: t('calendar:drag.role') }`, because dnd-kit's default is a fixed English "draggable". Only the handle gets the listeners and `role="button"`, so the item's link stays a link and a click on it always opens the job. Task 5's `handle` slot takes it.
  - `DroppableDay({ ymd, children })`.
  - `canDropOn(item, target, todayYmd, zone, nowMs): boolean`. It is false for a day before `todayYmd`, false for `target === todayYmd` when `scheduleInstant(moveToDay(item.scheduled_at, zone, target))` is at or before `nowMs` (the same path the move takes, so a DST change that day cannot shift the cutoff by an hour), and false when `target` is the item's own day.
- Rules:
  - Drag and **Move to…** apply only to `status === 'scheduled'` items, and only when `useCanActOnJob()` is true. The agenda view gets **Move to…** but no handle and no droppables.
  - A pending item has no handle until its move settles.
  - The open dialog is stored as a job ID plus its prefill, never as a copy of the item. Its `etag` comes from the current query items, so it follows each refetch. If the job is no longer in the loaded items, keep the last known tag; the server then answers 412.
  - `nowMs` and `todayYmd` come from `useNow(60_000)`, and `onDrop` checks `canDropOn` again with `clock.now()`.
  - A rejected target is not a drop target (`useDroppable({ disabled })`), and an invalid drop does nothing.
- Result handling: `onDrop` calls `move.mutateAsync(...)` and shows the result from its promise (Task 4), one line per drop. A message region (`role="status"`, the same markup as the job page's lines) shows one line per result. Copy, in `calendar.json` (exact):
  - `moved`: "Moved to {{day}}."
  - `held`: reuse `queue:reschedule.held`
  - `started`: "This post already started or was canceled, so it stayed where it was."
  - `changed`: "This post changed or started going out in the meantime, so it stayed where it was."
  - `refused`: its violations through `ViolationList` when it has any, else `messageFor`'s text
  - `offline`: the server's message, through `messageFor`
  - `pickTime` shows no line. It opens `RescheduleDialog` with `initial: { local: moveToDay(...).local, zone }` and the result's violations.
  - `drag.handle`: "Drag {{text}} to another day"
  - `drag.role`: "draggable post"
  - `drag.instructions`: "Press space to pick up a post, use the arrow keys to move it by a day or a week, and press space again to drop it, or escape to cancel."
  - `drag.picked`: "Picked up {{text}}."
  - `drag.over`: "Over {{day}}."
  - `drag.dropped`: "Dropped on {{day}}."
  - `drag.canceled`: "Move canceled."

- [ ] **Step 1: Write the failing tests** in `drag.test.tsx`. dnd-kit measures droppables with `getBoundingClientRect`, so give a test helper `layoutGrid(container)` that stubs each `[data-day]` cell's rect as a 100×100 square in a 7-column grid, and the rect of each item row as one inside its cell. The keyboard sensor also scrolls as it moves, so stub any scroll method jsdom lacks (`Element.prototype.scrollIntoView`, `scrollTo`, `scrollBy`) as no-ops in the file's `beforeEach`. Drive drags with the keyboard sensor: focus the handle, then `{Space}`, `{ArrowRight}`, `{Space}`. The sensor attaches its document key listener in a `setTimeout` after the first Space, so wait for the `drag.picked` announcement before the first arrow.
  - `dayCollision never picks a neighbor of the pointed day` (a unit test, no DOM): with the pointer inside a day left out of `droppableContainers` and the collision rect overlapping the enabled day beside it, the result is empty; with the pointer inside an enabled day, it is that day; with `pointerCoordinates: null`, it is the day the rect overlaps most.
  - `tab cancels a drag`: `{Space}`, `{ArrowRight}`, `{Tab}` sends no request.
  - `retrying Move to… after a 412 sends the refreshed tag`: the dialog's first submit answers 412, the refetch brings a new `etag`, and the second submit sends it as `If-Match`.
  - `dragging a scheduled item a day moves it and says so`: one `{ArrowRight}` targets the next day; the PATCH is sent, the item shows in the new cell at once, and the status line reads "Moved to …".
  - `arrow down moves a week in the month view`: `{ArrowDown}` drops on the day 7 days later.
  - `enter on the item's link opens the job and starts no drag`.
  - `two drops at once, where the first is refused`: the first item returns with the `started` line, and the second stays on its new day.
  - `409 rolls back and explains`: the item is back in its old cell and the `started` sentence shows.
  - `412 rolls back and explains`: the `changed` sentence shows.
  - `an ambiguous time opens Move to… on that day`: the dialog is open, its input shows the dropped day, and the two offset buttons show.
  - `held deliveries are reported`.
  - `past days are not drop targets`: dragging onto yesterday sends no request.
  - `today is not a target once the item's time has passed there`: with the clock after the item's wall time today, dragging it onto today sends no request.
  - `arrow up and down do nothing in the week view`: `{ArrowDown}` then `{Space}` sends no request.
  - `view and limited publish delegates get no drag handle and no Move to…`
  - `the agenda has Move to… but no drag handle`
  - `finished items are not draggable`
  - `Move to… from an item menu opens the dialog for that job`
  - Each case runs in both directions, `describe.each(['ltr', 'rtl'])`. In `rtl`, `{ArrowLeft}` moves to the next day, which is dnd-kit's coordinate getter over mirrored rects, so `layoutGrid` mirrors the columns when `dir` is `rtl`.
- [ ] **Step 2: Run them and see them fail.** Run `pnpm exec vitest run src/features/calendar/drag.test.tsx`. Expected: FAIL.
- [ ] **Step 3: Implement.**
- [ ] **Step 4: Run the calendar tests.** Run `pnpm exec vitest run src/features/calendar src/i18n`. Expected: PASS.
- [ ] **Step 5: Run the web checks.** In PowerShell from `web/`, run `pnpm typecheck; pnpm lint; pnpm format:check; pnpm build`. Expected: clean.
- [ ] **Step 6: Commit** `feat(web): drag to reschedule on the calendar`.

### Task 7: The job page shows that a retry ran

Picked up from `2026-11-28-d4b-compose-publish-deferred.md`, entry 1: the calendar opens the job page from each post, and after **Try again** on a failed delivery that page looks unchanged. `attempt_count` cannot show it: it is the retry budget, reset by a manual retry.

**Files:**
- Modify: `backend/crates/data/src/publishing/deliveries.rs` (the `Delivery` row type and every query that reads it)
- Modify: `backend/crates/api/src/dto_publishing.rs` (`DeliveryDto` and `DeliveryDto::new`)
- Modify: `web/src/features/queue/DeliveryRow.tsx`, `web/src/i18n/en-US/queue.json`, and the delivery fixture in `web/src/test/`
- Test: `backend/crates/api/tests/publishing.rs`, the `DeliveryRow` tests in `web/src/features/queue/`

**Interfaces:**
- Produces: `DeliveryDto.tries: i64`, the number of `delivery_attempts` rows, and `DeliveryDto.last_tried_at: Option<DateTime<Utc>>`, their latest `started_at`. Retention (`purge_delivery_attempts`) removes old attempts, so `tries` counts the attempts still kept; the doc comment says so.

- [ ] **Step 1: Write the failing API test** `a_retried_delivery_counts_its_tries`: publish to the mock so that the delivery fails, and assert `tries == 1` and a `last_tried_at`. Retry it, let the worker run, and assert `tries == 2` and a later `last_tried_at`. A delivery that has not run yet has `tries == 0` and `last_tried_at == null`.
- [ ] **Step 2: Run it and see it fail.** Run `cargo test -p postit-api --test publishing a_retried_delivery`. Expected: FAIL, because `tries` is null.
- [ ] **Step 3: Implement the backend.** Read both values with one subquery over `delivery_attempts` for the delivery, in every query that builds the row type. Refresh the cache with `./db.sh prepare`.
- [ ] **Step 4: Run it and see it pass,** then run `cargo test -p postit-api --test publishing`. Expected: PASS.
- [ ] **Step 5: Regenerate the clients** with `cargo xtask openapi`, then `cargo xtask openapi --check`.
- [ ] **Step 6: Write the failing web test, then the line.** When `tries > 1`, `DeliveryRow` shows "Tried {{count}} times, last {{time}}", with the time in the row's zone (its `at` helper). With `tries` of 0 or 1 it shows nothing. Run `pnpm exec vitest run src/features/queue src/i18n`. Expected: PASS.
- [ ] **Step 7: Close the deferred entry.** Mark entry 1 resolved in `docs/plans/2026-11-28-d4b-compose-publish-deferred.md`, and `git mv` the file to `2026-11-28-d4b-compose-publish-deferred-done.md`: it is the only entry.
- [ ] **Step 8: Gates.** Run `cargo fmt --check` and `cargo clippy --workspace --all-targets --all-features -- -D warnings`; from `web/`, `pnpm typecheck; pnpm lint; pnpm format:check`. Expected: clean.
- [ ] **Step 9: Commit** `feat(queue): the job page shows how often a delivery was tried`.

### Task 8: E2E, docs, and the human checks

**Files:**
- Create: `web/e2e/d5.spec.ts`, reusing `web/e2e/support.ts` steps
- Modify: `docs/contracts/03. publishing roadmap.md`: add an "As built (D5)" paragraph after the D5 section
- Modify: `AGENTS.md` ("Built so far": D5 done, no mobile screens yet)
- Create: `docs/plans/2026-12-20-d5-web-calendar-verification-done.md`

- [ ] **Step 1: Write `d5.spec.ts`.** Opt-in, like D4's. It schedules a post on the mock agent for tomorrow at 10:00 in the preference zone, opens `/calendar`, and finds the item on tomorrow. It drags it by its handle with the mouse to the day after (`mouse.down` on the handle, then `mouse.move` to the target cell's center with `{ steps: 10 }`, so the 6 px activation distance is crossed, then `mouse.up`), opens the item, and sees the job page show that day at 10:00. A second test takes a `toHaveScreenshot` of the month view in `ltr` and `rtl` (set `dir` on `<html>`). It must not use live data, or the baseline fails the next day: answer `**/api/v1/calendar*` and `**/api/v1/me/preferences` with fixed JSON through `page.route`, fix the time with `page.clock.setFixedTime` after sign-in, open a fixed `?view=month&date=`, and shoot the calendar's own element, not the page. These screenshots are the "visual tests" the roadmap asks for; D4 has no DOM-snapshot practice to follow.
- [ ] **Step 2: Typecheck the spec.** Run `pnpm exec tsc --noEmit -p tsconfig.node.json` (it includes `e2e`). Expected: clean. Do not run the spec; its run is a human check.
- [ ] **Step 3: Write the "As built (D5)" note.** Cover:
  - the phase-start check result: custom views with `@dnd-kit/core`, and why FullCalendar and react-big-calendar were not used;
  - `CalendarItemDto.etag`;
  - `DeliveryDto.tries` and `last_tried_at` on the job page (from D4b's deferred file);
  - the preference-zone rule;
  - drag changes the day only and **Move to…** changes the time;
  - the whole-job access rule;
  - the pending overlay instead of cache writes, and agenda chunks under the 62-day cap;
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
