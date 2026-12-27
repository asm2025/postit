# D5 — Web calendar: design

Date: 2026-12-20. Phase D5 of `docs/contracts/03. publishing roadmap.md`. Needs D4, which is complete.

The views, the toolbar, and the drag described here are replaced by `docs/specs/2026-12-28-calendar-redesign-design.md`.

## Intent

Users plan around dates. The queue lists what is next but does not show how a week or a month is laid out. D5 adds a calendar page to the web client. People see their scheduled and past live posts by day, filter them by campaign, open any of them, and move a pending one to another day by dragging it. D6 mirrors this on mobile later, so the client logic stays separate from the drag library. Then D6 can port the rules without porting the views.

**Exit criterion (roadmap):** users can see and reschedule pending posts from the calendar on the web.

## Goals

- `/calendar` with three views: **month**, **week**, and **agenda**. All three mirror in right-to-left.
- Items show campaign colors, or a status tone when the post has no campaign, and a campaign filter narrows them.
- Clicking an item opens the job detail (`/publish-jobs/:id`).
- Dragging a `scheduled` item to another day reschedules it through `PATCH /publish-jobs/{id}`. On `409` it rolls back and says why. A keyboard and pointer alternative exists: **Move to…**, which changes the day and the time.
- Drag and Move are hidden for anyone who cannot act on the whole job (see Access).

## Non-goals

- An hourly time grid, drag-to-create, or resizing. The week view shows day columns with items in time order. Dragging changes the day only, and **Move to…** changes the time.
- Drag in the agenda view, which offers **Move to…** only.
- Recurrence occurrences. They join with E1 as `kind: "occurrence"`. D5 ignores unknown kinds and draws nothing for them.
- Mobile (D6). Non-Gregorian calendars (plan 01 non-goal).

## Anti-goals

- A day boundary drawn in the browser's zone while scheduling uses the preference zone. A post at 23:30 in the user's zone must sit on that day, whatever zone the browser is in.
- A drop that silently fails, or that leaves the item on the new day when the server refused the move.
- A client that builds an `If-Match` value from a version number. ETags stay opaque, as in D4b.

## Approaches (the phase-start check)

1. **Custom views on our kit (chosen).** The month grid, the week columns, and the agenda list are built with Tailwind logical properties, `Intl`, and the existing kit. Drag uses `@dnd-kit/core` (MIT, small, with pointer, touch, and keyboard sensors, and it works in right-to-left). Time zone, right-to-left, styling, and i18n all stay under our control, and the only new dependency is dnd-kit. The cost is more view code to write and test, and the week view has no hourly grid.
2. **FullCalendar, MIT core (dayGrid, timeGrid, list, interaction).** It brings hourly-grid drag and `direction: 'rtl'` for free. Named time zones need its luxon plugin, the bundle is heavy, and its look has to be overridden to match the shadcn kit.
3. **react-big-calendar.** It has an `rtl` prop and a drag add-on, but time zone support through its localizers is weak, and the styling is dated. Ruled out.

The user chose 1. The roadmap section gets an "As built (D5)" note recording this check.

## How it works

### Backend (small)

- `CalendarItemDto` gains `etag: String`, a tag that `If-Match` on `PATCH /publish-jobs/{id}` accepts for that job's current version. `If-Match` compares only the version part, so the tag does not need the full job hash, but it must parse as the server's job tag. The client sends it back unchanged. Tests:
  - A reschedule with an item's `etag` succeeds.
  - After the job changes, the same tag answers `412`.
- Regenerate `backend/openapi.json`, `web/src/api/schema.d.ts`, and the Dart client (`cargo xtask openapi`).
- Nothing else changes. `GET /calendar` already returns live jobs in every status for `[from, to)` (62 days at most), with the caller's visible `account_ids`.

### Time zone

- The calendar works in the **preference zone** (`GET /me/preferences`, `timezone`). The job page does the same. Day boundaries, labels, and drop times all use it. The page header names the zone. A link to Profile lets the user change it.
- While preferences load, nothing renders, so the grid never flashes in another zone. If they fail to load, the page shows an error with a retry. Without a preferences row, the server's default (`UTC`) applies.
- A range request sends `from` and `to` as the UTC instants of local midnight in that zone, which makes DST days 23 or 25 hours long.

### Ranges and fetching

- **Month:** the 6-week grid around the month (42 days, under the 62-day cap), in one request.
- **Week:** 7 days.
- **Agenda:** 30 days starting today (today and the next 29), with **Show more** fetching the next 30. Each 30-day chunk is its own request and its own cache entry, because a single growing range would pass the 62-day cap on the second click.
- The first day of the week comes from `Intl.Locale(...).getWeekInfo()` (or `weekInfo`), falling back to Sunday for `en-US`. Today's locale is English only.
- URL state: `?view=month|week|agenda&date=YYYY-MM-DD&campaign=<id>`. Previous, next, and Today move `date`: a month in the month view (to the first of that month), 7 days in the week view, and 30 days in the agenda. The default is month view on today. Reload and the back button keep the view.
- The toolbar names the period shown: the month and year in the month view ("December 2026"), the first and last day in the week view, and the first and last loaded day in the agenda, all through `Intl`.
- Query key: the workspace key `['publishJobs', 'calendar', from, to]`. Because it sits under `publishJobs`, the invalidation that a reschedule, cancel, or publish anywhere already does refreshes the calendar too. Stale time 30 s, refetch on focus, and a 60 s refresh through the clock seam (`web/src/lib/clock.tsx`) while the page is visible.
- Campaign filtering happens on the client, over `campaign_id`. The filter is a single select, like the queue's, with a "No campaign" option.

### Items

- Each item shows the local time, `text_head` (in `<bdi dir="auto">`; empty shows the queue's "No text"), and the platform badges of its `account_ids` from the accounts query.
- The color stripe is `campaign_color` when set, else a tone per `JobStatus`. Status tones come from one map shared with the queue badges. Hollow items are reserved for E1 occurrences.
- In the month and week views an item is stacked: the time and up to two lines of text, then the handle, badges, and menu. One line does not fit a day cell. On a narrow screen the grid scrolls sideways.
- Finished and failed jobs stay visible but muted, by their colors (`bg-raised` with muted text; the stripe keeps the status or campaign color). Opacity is not used for this: it takes the text under the WCAG AA contrast of 4.5:1. An item whose move is pending has a dashed border.
- A month cell shows at most 3 items, then a "+N more" control. That control opens a popover listing the day, with the same items and **Move to…** but no drag: the popover covers the cells a drag would drop on.
- Every item holds a link to `/publish-jobs/:id`. Its accessible name is the time, the text, and the status. When the item can move, two buttons sit beside the link, never inside it: a drag handle and an actions menu with **Move to…**. Dragging starts from the handle only, so the link keeps its role and a click on it always opens the job.

### Access

Drag and **Move to…** appear only on a `scheduled` item, and only when the caller can act on the whole job. That is the job page's `canJobActions` rule: `publish` level, and either the owner or a delegation over all accounts. A limited delegate sees only part of a job's deliveries, so they cannot move it. A `view` or `edit` caller sees the calendar read-only.

### Drag and drop

- A drop target is a day cell (month) or a day column (week). With a pointer it is the day under the pointer, never a neighbor that the dragged item overlaps. A day before today in the zone is not a target. Neither is today, when the item's time of day has already passed there; that cutoff is the instant the move would send, resolved in the zone, so a DST change that day cannot shift it.
- The new time is the target day at the item's own wall-clock time in the zone. It is sent as `at: { local, zone }`, so the server resolves daylight saving time, with `If-Match: item.etag`.
- **The dragged copy:** a `DragOverlay` drawn on the page body follows the pointer, and the row stays where it was, dimmed. Moving the row itself would widen the grid's own scroll box, and dnd-kit's auto-scroll would chase its growing end, so a drop on the last column could never land.
- A drop sends the item as it was picked up, with that tag. A change that a refetch brings in during the drag answers `412` instead of being overwritten. When the time passes between the page's minute tick and the drop, nothing is sent and a line says so.
- **Optimistic move:** the item shows on the new day at once, marked as pending. The pending position is drawn from the move mutations in flight, not written into the query cache. So a refetch during the move cannot pull it back, two moves at once cannot undo each other, and every cached range that shows either day agrees. A failed move ends its mutation, and the item is back where the server has it, with nothing to restore.
- How each answer is handled:
  - **200:** refetch, and keep the item pending until the refetch lands, so it never flashes back to the old day. Every other answer ends the pending move at once and refetches in the background, so a refetch that fails and retries cannot hold a refused item on the wrong day. If `failed` is not empty, show the job page's message (`queue:reschedule.held`, count): natively scheduled uploads that kept their old time. When `moved` is empty too, nothing moved: the server put the old time back, so the pending move ends at once and that message is the only one.
  - **409 `not_reschedulable`:** roll back and explain that the post already started or was canceled.
  - **412:** roll back, refetch, and say it changed or started going out in the meantime. A post that starts during the drag usually answers 412, not 409, because the worker's claim bumps the job's version.
  - **422 with `schedule_time_ambiguous` or `schedule_time_nonexistent`:** roll back and open **Move to…** on that day, showing the job page's ambiguity choice.
  - **Other 422s and 403 `account_not_in_scope`:** roll back and show the violations, or the message when there are none.
  - **Network error, or a browser that is offline:** roll back at once and show the message. The move is never queued for later.
- Every message shows as a line in a `role="status"` region, which is always mounted so that screen readers announce each change. A line starts with its post's text. A new move clears the lines of settled ones (moves in flight together keep all of theirs), and so does changing the view, the period, or the filter. The web client has no toasts.
- Each drop reads its own result from the promise of `mutateAsync`. Callbacks passed to `mutate` fire only for the latest call on the hook, so with two drops in flight the first one's message would be lost.
- dnd-kit's keyboard sensor gives keyboard drag from the handle: space lifts and drops, escape and tab cancel, and enter does not lift. Its default step is 25 px, so a custom coordinate getter moves the item a whole day: left and right go to the next droppable day in that direction (mirrored in right-to-left), and up and down move a week in the month view and do nothing in the week view. Screen-reader announcements are written with i18n. After a drop, focus follows the item to its new day, and back if the move is refused; the handle stays focusable but disabled while the move is pending.

### Move to…

The job page's reschedule form becomes one shared component, which both the job page and the calendar use. It holds `ScheduleInput` in the preference zone, the violations list, the ambiguity choice, and the `held` message. On the calendar it opens as a dialog, from an item's menu or from a failed drop. It sends the tag it opened with, even when a background refetch brings a newer one, so another person's change answers `412` instead of being overwritten; only after that refusal does it take the newest tag. It cannot be closed while its request runs, because the answer shows in the form; so its request, like a drop, is never queued while offline but fails at once.

### Navigation

A **Calendar** nav item goes after Queue, with the lucide `CalendarDays` icon. The breadcrumb is a single crumb. All strings are i18n keys in a `calendar` namespace, in en-US.

## Tests

- **Component, per view, in both directions:**
  - Correct placement around zone midnight, with the browser in another zone (the tests set `TZ` themselves rather than rely on the machine's zone).
  - The 60 s refresh fires while visible and not while hidden.
  - A DST-change week.
  - Week start.
  - "+N more".
  - Campaign filter and colors.
  - An unknown `kind` is ignored.
  - A `view` delegate and a limited delegate get no drag and no Move.
- **Drag:**
  - Success with a held count.
  - Rollback on `409`, `412`, `422` ambiguous (the dialog opens), and network error.
  - Two moves at once, where the first fails: the second stays, and each reports its own result.
  - A past day refuses the drop.
  - Keyboard drag.
- **Screenshots:** Playwright `toHaveScreenshot` of the month view in left-to-right and right-to-left, in the opt-in E2E spec, over fixed data and a fixed date. The repo has no DOM-snapshot practice, and jsdom does no layout, so a component test checks only that the views use logical classes.
- **Backend:** API tests for the `etag` field (accepted, `412` after a change) in `backend/crates/api/tests/publishing.rs`.
- **E2E:** `web/e2e/d5.spec.ts` (opt-in, like D4's) schedules a post, sees it on the calendar, drags it a day, and sees the job page's new time. Its human run goes in the plan's `-verification.md`.

## Calls made while writing this (check these)

- The `etag` comes from `j.version` added to the calendar query, emitted in a form that `preconditions.rs` already accepts (`"v{n}"` or `"v{n}-{hash}"`).
- `canJobActions` becomes a shared hook that both the job page and the calendar use.
- Optimistic moves are an overlay drawn from `useMutationState` over the pending move mutations, not cache writes, because the spill-over days of adjacent months overlap and a whole-cache snapshot restore would undo a concurrent move.
- The status-tone map is new. The queue badges adopt it too, so one owner decides status colors.
- Drag is `@dnd-kit/core`. There is no date library: wall-clock math stays on `Intl`, as `ScheduleInput` does today.

## Left to the builder

- Component split and file layout under `web/src/features/calendar/`.
- The exact server tag format for `etag`, as long as `If-Match` accepts it and a test proves it.
- The status tone palette, within the kit's tokens and with the contrast checked.
- Popover and menu primitives from the existing Radix kit.
