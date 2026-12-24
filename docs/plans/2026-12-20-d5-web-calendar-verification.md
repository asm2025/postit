# D5 verification (human checks)

Checks only a person can do, because they need the Zitadel passwords, a signed-in browser, a screen reader,
or the dev stack running with the mock platforms. Each entry says why an agent cannot do it and when it is
due. The trigger is the D4 batched verification run, so these join it.

## 1. Run the D5 end-to-end spec and accept its screenshots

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

## 2. Drag by mouse and touch in Chrome and Firefox

- **Item:** on `https://postit.local:44315/calendar`, with the owner or a whole-workspace `publish`
  delegate, drag a scheduled item with a mouse in Chrome and Firefox, including a long-distance drag across
  the month grid and dropping over a day whose wall time has passed (it must not move), and press Escape
  mid-drag (it must stay). On a touch device or DevTools touch emulation, drag from the handle: the page must
  not scroll and the item must drop on the day under the finger. Confirm the drag handle and **Move to…** are
  absent for a `view` delegate and for a `publish` delegate limited to some accounts.
- **Why an agent cannot do it:** it needs a real browser with pointer and touch input and a person to judge
  the feel and the right-to-left mirroring; jsdom has no layout and the unit tests stub cell rects.
- **Trigger:** the D4 batched verification run.

## 3. Drag by keyboard with a screen reader

- **Item:** with NVDA on Windows, focus an item's drag handle, press Space, use the arrow keys across a day
  and a week in the month view, and press Space to drop; check that "Picked up …", "Over …", "Dropped on …",
  the move result line, and the "Move canceled." message after Escape or Tab are announced, and that Tab
  cancels without leaving the drag running. In the week view the up and down arrows must do nothing.
- **Why an agent cannot do it:** it needs Windows with NVDA and a person to listen to the announcements; the
  component tests assert the announcement text only in the DOM.
- **Trigger:** the D4 batched verification run.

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
