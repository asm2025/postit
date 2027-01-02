# D5 verification (human checks)

Closed for the current agents on 2027-01-02. The screenshots were accepted, the calendar redesign
replaced the two drag checks, and the native scheduling checks passed on Mock. The
[real-platform repeat](2026-12-20-d5-web-calendar-verification-deferred.md) remains open.

Checks only a person can do, because they need the Zitadel passwords, a signed-in browser, a screen reader,
or the dev stack running with the mock platforms. Each entry says why an agent cannot do it and when it is
due. The trigger is the D4 batched verification run, so these join it.

## 1. Run the D5 end-to-end spec and accept its screenshots

- **Scheduling check 2027-01-01.** The remaining D5 Playwright case passed in bundled Chromium against the development stack. It scheduled a post on Mock for Jan 2 at 10:00 Africa/Cairo, dragged it to Jan 3 and opened the job from the calendar. The job retained 10:00 and Postgres showed Jan 3 at 08:00 UTC. Snapshot updates were disabled.

- **Regression check 2027-01-01.** All 15 fixed-data cases in `web/e2e/d5.spec.ts` passed in bundled Chromium against the development stack. Month and Week matched the existing snapshots with updates disabled. Excluded the case that schedules a post. The real platform check in entry 4 remains open.

- **Superseded in part 2026-12-28:** the old snapshot names `calendar-month-{ltr,rtl}.png` and the D5 spec described
  here were replaced by the calendar redesign. See entry 1 of
  `docs/plans/2026-12-28-calendar-redesign-verification-done.md` for the current screenshots and checks.

- **Item:** from `web/`, with the dev stack up (`cargo dev` from `backend/`, so the mock platforms exist,
  and `pnpm dev`), run
  `POSTIT_E2E=1 POSTIT_ADMIN_PASSWORD=... pnpm exec playwright test e2e/d5.spec.ts --update-snapshots`.
  The first test takes the browser's zone as the owner's preference, connects a mock account, schedules a
  post for tomorrow at 10:00, opens the calendar, drags the item's handle to the next day with the mouse,
  sees the "Moved to …" line and the item on its new day, opens it, and sees the job page name that day at
  10:00. The second test answers the calendar, preferences, accounts, platforms, and campaigns from fixed
  data, fixes the clock, opens December 2026, and writes `calendar-month-ltr.png` and
  `calendar-month-rtl.png`. The last two tests drag a fixed Friday post onto Saturday, the last
  column, in each direction, over the same fixed data. The spec changes the owner's saved time zone to the
  browser's and leaves behind a mock account and a scheduled post.
- **Why an agent cannot do it:** it needs the Zitadel passwords and a signed-in browser, and a person must
  look at the two screenshots and accept them as the visual baseline. The spec was typechecked
  (`pnpm exec tsc --noEmit -p tsconfig.node.json`) but not run by the agent.
- **Resolved on 2026-12-24:** all four tests passed on the rebuilt dev stack, run by an agent with the dev
  password. The maintainer accepted both screenshots for now, noting that the look is too basic. They are the
  baseline, in `web/e2e/d5.spec.ts-snapshots/` (taken on Windows; Playwright keeps one set per system).
- **Trigger:** the D4 batched verification run.

## 2. Drag by mouse and touch in Chrome and Firefox — closed 2026-12-28 (replaced by the calendar redesign)

- **Closed 2026-12-28, replaced by the calendar redesign:** the custom views and `@dnd-kit/core` drag this entry
  describes were removed by `docs/plans/2026-12-28-calendar-redesign.md`. What remains for a person — a real touch
  device and the feel of dragging — is entry 2 of
  `docs/plans/2026-12-28-calendar-redesign-verification-deferred.md`. The history below is kept for the D5 build.

- **Item:** on `https://postit.local:44315/calendar`, with the owner or a whole-workspace `publish`
  delegate, drag a scheduled item with a mouse in Chrome and Firefox, including a long-distance drag across
  the month grid and dropping over a day whose wall time has passed (it must not move), and press Escape
  mid-drag (it must stay). On a touch device or DevTools touch emulation, drag from the handle: the page must
  not scroll and the item must drop on the day under the finger. Confirm the drag handle and **Move to…** are
  absent for a `view` delegate and for a `publish` delegate limited to some accounts.
- **Why an agent cannot do it:** it needs a real browser with pointer and touch input and a person to judge
  the feel and the right-to-left mirroring; jsdom has no layout and the unit tests stub cell rects.
- **Trigger:** the D4 batched verification run.
- **Status 2026-12-24 (behavior passed, the feel is open):** an agent ran it with Playwright on the Docker stack
  (the image holds the web client of `eb76b06c`), in Chromium 156 and Firefox 157, reading each saved time back
  from the API. Passed in both browsers: a long drag down and back up the month grid, including one from the
  first row to the last that had to auto-scroll; a drop on yesterday and on today after the post's time had
  passed (no request sent, the post stayed); Escape mid-drag. Passed in Chromium with real touch events, at a
  phone and a tablet size: dragging from the handle did not pan the page, and the post landed on the day under
  the finger. Near an edge the grid scrolls by itself, by design, so the day under a still finger can change.
  Passed in Chromium with `dir="rtl"`: two drags landed on the right days, and the columns, the color stripe,
  and the row's controls were mirrored. The drag handle and **Move to…** were absent for a `view` delegate and for
  a `publish` delegate limited to one account, and present for a whole-workspace `publish` delegate, whose drag
  was saved. Still open for a person: how the drag feels, on a real touch device too, and whether the mirrored
  view looks right.
- **Partial check 2026-12-26.** Month, Week and Agenda loaded in the default Chrome browser
  on the development stack. The workspace had no connected accounts or scheduled items.
  In the saved December 24 screenshots the weekday columns, day numbers, stripes and drag
  controls mirror correctly. The RTL screenshot shows English times as “AM 10:00” and
  “PM 3:30”. Both screenshots cut off the bottom of the last visible week. This review
  leaves the live drag, touch feel and human RTL assessment open.
- **Defect found and fixed 2026-12-24:** every platform icon is a broken image in the served web client, on the
  calendar and on the accounts page, in both browsers. `usePlatformIcon` (`web/src/features/platforms/queries.ts`)
  shows the icon from a `blob:` URL, and the policy in `default_csp` (`backend/crates/server/src/web.rs`) allows
  images only from `'self'`, `data:`, and the media origin.
  Fixed: `usePlatformIcon` now returns a `data:` URL, and the policy is unchanged. On the rebuilt image the icons
  draw on both pages in Chromium and Firefox, with no policy violation in the console.

## 3. Drag by keyboard with a screen reader — closed 2026-12-28 (replaced by the calendar redesign)

- **Closed 2026-12-28, replaced by the calendar redesign:** keyboard drag and its drag handle were removed by
  `docs/plans/2026-12-28-calendar-redesign.md`; **Move to…** covers keyboard moves now. The screen-reader checks for
  the enlarged post, its menu opened with Shift+F10, and returning focus to the post are entry 4 of
  `docs/plans/2026-12-28-calendar-redesign-verification-deferred.md`. The history below is kept for the D5 build.

- **Item:** with NVDA on Windows, focus an item's drag handle, press Space, use the arrow keys across a day
  and a week in the month view, and press Space to drop; check that "Picked up …", "Over …", "Dropped on …",
  the move result line, and the "Move canceled." message after Escape or Tab are announced, and that Tab
  cancels without leaving the drag running. In the week view the up and down arrows must do nothing.
- **Why an agent cannot do it:** it needs Windows with NVDA and a person to listen to the announcements; the
  component tests assert the announcement text only in the DOM.
- **Trigger:** the D4 batched verification run.
- **Status 2026-12-24 (everything but listening passed):** an agent ran it with Playwright in Chromium and read the
  live regions. In the month view, Space, right, down, Space gave "Picked up …", "Over Dec 30, 2026.", "Over
  Jan 6, 2027.", "Dropped on Jan 6, 2027.", then "…: Moved to Jan 6, 2027."; the new time was saved and focus
  stayed on the handle. Escape and Tab each gave "Move canceled.", sent no request, and left no drag running. In the
  week view the up and down arrows did nothing. Still open for a person: hearing these with NVDA.

## 4. Move a natively scheduled job and see the held line

- **Item:** with a Mock account (it schedules natively, from 10 minutes to 30 days ahead), schedule a post for
  tomorrow with the publish dialog's switch that lets the platform hold it, and wait until the job page says
  the platform publishes it. Drag it to another day within the 30 days: only "Moved to …" shows, because
  the platform took the new time. Then use **Move to…** to move it more than 30 days ahead: the platform
  refuses, the status region says "1 held by the platform kept their old time.", and the job page still shows
  the old time on that delivery. Repeat on a real platform with native scheduling once one is connected.
- **Why an agent cannot do it:** it needs a signed-in browser with the mock platforms running, and the part on
  a real platform needs a real account and the live-publish confirmation the maintainer gives in person.
- **Trigger:** the D4 batched verification run.
- **Status 2026-12-24 (passed on Mock, a real platform is open):** an agent ran it with Playwright in Chromium. With
  the hold switch on, the job page said "The platform publishes it Dec 25, 2026, 8:00 PM". A drag to January 7
  showed only "Moved to Jan 7, 2027." and the delivery took the new time. **Move to…** February 10 showed "1 held by
  the platform kept their old time.", and the delivery still said January 7. Seen on the way, not fixed: after
  scheduling with the switch on, the composer says "Publishing now." although the post goes out the next day; after
  the refused move, the job's due time and its place on the calendar are February 10 although the platform
  publishes it on January 7. Still open: the repeat on a real platform with native scheduling, once one is
  connected.
- **Both findings fixed 2026-12-24, checked on Mock in Chromium on the rebuilt image:**
  - After scheduling with the hold switch on, the composer says "Scheduled for Dec 29, 2026, 8:00 PM."
  - When every platform refuses the new time, the job gets its old time back. **Move to…** February 10 showed only "1
    held by the platform kept their old time."; the post stayed on December 29 on the calendar, and the due time and
    the delivery both still said December 29. A drag to December 31 right after it moved all three. When only some
    deliveries move, the job keeps the new time, as before.
- **Real-platform repeat deferred 2027-01-02 (`432efbdd`).** Checked the agent descriptors under
  `backend/crates/agents/`. Only Mock declares a native scheduling window. Bluesky, Discord,
  email, Mastodon, Slack and Telegram all set `native_schedule: None`. Repeat the move on a
  connected real platform once its agent supports native scheduling.
