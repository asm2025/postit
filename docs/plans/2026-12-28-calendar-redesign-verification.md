# Calendar redesign verification (human checks)

Checks only a person can do, because they need real touch hardware, a screen reader, or judgment of the visual
baseline and right-to-left mirroring. Each entry says why an agent cannot do it and when it is due. The trigger is
before merging this plan unless noted.

## 1. Accept the new screenshots, in both themes

- **Item:** inspect and accept as the visual baseline the screenshots in `web/e2e/d5.spec.ts-snapshots/`:
  `calendar-month-light-{ltr,rtl}-win32.png`, `calendar-week-light-{ltr,rtl}-win32.png`, and
  `calendar-month-dark-{ltr,rtl}-win32.png`. They are written by running from `web/`, with the dev stack up
  (`cargo dev` from `backend/`, so the mock platforms exist, and `pnpm dev`),
  `POSTIT_E2E=1 POSTIT_ADMIN_PASSWORD=... pnpm exec playwright test e2e/d5.spec.ts --update-snapshots`.
  Check Month and Week in both directions in the light theme, and Month in the dark theme. Playwright keeps one
  set per system (the suffix is `-win32` on Windows), so a run on another system writes its own set.
- **Why an agent cannot do it:** the agent can write the spec, run it against the dev stack, and inspect the
  generated images, but accepting them as the design baseline in both themes is a person's visual judgment.
- **Trigger:** before merging this plan.
- **E2E run status (2026-12-28):** the original Task 8 run passed 16/16 with `--update-snapshots` on a
  freshly reset development database, on the native dev stack (`cargo dev` from `backend/` and `pnpm dev`).
  The later final fix-wave run, on the same dev stack, first removed 4 accumulated live-flow test posts left
  by earlier spec runs (a targeted delete, not a database reset), then ran the full spec with
  `--update-snapshots` again and passed 16/16; that run regenerated the six screenshots above. Accepting
  them as the visual baseline is still the person's check in this entry.

## 2. On a real phone or tablet

- **Item:** on a real phone or tablet (Android and iOS browsers), open the calendar with scheduled posts. A
  sideways swipe in Month, Week, and Work week scrolls the grid in both directions, moves and opens nothing, and
  the page does not scroll sideways. Press and hold a post for about half a second, then drag it, including to a
  day that was off screen: the grid scrolls at the edge and the post drops where the finger is. A tap enlarges
  the post in place. No browser's own context menu appears on press and hold. Use the enlarged post's **⋯**
  button to open the menu on touch.
- **Why an agent cannot do it:** it needs real touch hardware and the browser's own gesture handling (long-press
  context menus, kinetic scrolling, overscroll, and touch scrolling inside the grid frame); Playwright's touch
  events and emulation cannot reproduce the feel, and a person must judge it.
- **Trigger:** before merging this plan.

## 3. Judge the mirrored calendar in right-to-left

- **Item:** set `<html dir="rtl">` (or use a right-to-left build when one ships) and inspect Month, Week, Work
  week, and Agenda, the toolbar, the enlarged post, and its menu. Columns, arrows, title, and the starting scroll
  position mirror as they should, dates and times read correctly, no control or text is clipped, the toolbar
  order still leaves the buttons in place through period changes, and a drag drops on the day and time under the
  pointer.
- **Why an agent cannot do it:** it is a human visual judgment of the mirroring and the Arabic-script-ready
  layout; the automated tests assert geometry and drop targets, not whether the mirrored page reads right.
- **Trigger:** before merging this plan.

## 4. With NVDA: post name, enlarged post, and the Shift+F10 menu

- **Item:** with NVDA on Windows, focus a post and hear its time, text, and status announced. Press Enter and hear
  the enlarged post announced, with its date and time, status, full text, accounts, and campaign. Press
  Shift+F10 (or the keyboard's menu key) on a post and hear the **Post actions** menu and its items (**Open post**,
  and **Move to…** when the caller can move it). Dismiss the menu or shrink the enlarged post with Escape or a
  click elsewhere and confirm focus returns to the post.
- **Why an agent cannot do it:** it needs Windows with NVDA and a person to listen to the announcements; the
  component tests assert the text, roles, and focus in the DOM only.
- **Trigger:** the D4 batched verification run.
