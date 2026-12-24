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
  `calendar-month-rtl.png`. The spec changes the owner's saved time zone to the browser's and leaves behind
  a mock account and a scheduled post.
- **Why an agent cannot do it:** it needs the Zitadel passwords and a signed-in browser, and a person must
  look at the two screenshots and accept them as the visual baseline. The spec was typechecked
  (`pnpm exec tsc --noEmit -p tsconfig.node.json`) but not run by the agent.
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

- **Item:** with an account whose platform schedules uploads natively, schedule a post, move it from the
  calendar (by drag or **Move to…**), and confirm the status line reports how many deliveries the platform
  kept at their old time ("… held by the platform kept their old time."), and that the job page shows the
  same held deliveries after the move.
- **Why an agent cannot do it:** it needs a real account on a platform with native scheduling (the dev
  mock agent does not hold uploads), a signed-in browser, and the live-publish confirmation the maintainer
  gives in person.
- **Trigger:** the D4 batched verification run.
