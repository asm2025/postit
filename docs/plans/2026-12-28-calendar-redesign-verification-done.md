# Calendar redesign verification (human checks)

Closed on 2026-12-28. Entries 1 and 3 were accepted. The maintainer deferred entries 2 and 4.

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

- **Repeat run 2026-12-28.** All 16 D5 tests passed on the native development stack with
  `--update-snapshots=none`. All six screenshots matched. The 390 px, edge drag and emulated
  swipe checks passed in both directions. Visual acceptance and real hardware remain open.
  The calendar and SessionProvider Vitest run passed 317 tests across 18 files. During mock
  composition Vite logged TanStack Query errors about a missing `queryFn` for post queries.
  The mock post was scheduled and moved to December 30 at 10 AM.
- **Fixes after the repeat run, 2026-12-28.** The `queryFn` errors came from `useCachedQuery`, which the breadcrumb
  trail uses to read a post another hook loads. It now watches the cache instead of registering a query without a
  function. The next D5 run logged none and passed 15 of 16; the screenshots test failed only on the right-to-left
  time order fixed in entry 3. The three `-rtl-` screenshots were regenerated and that test then passed. The three
  `-ltr-` screenshots did not change.
- **Accepted 2026-12-28.** At the maintainer's request, the agent reviewed all six Windows screenshots
  at full size and accepted them as the visual baseline, including the three regenerated RTL images.
  Month in both themes and Week in light mode preserve the full times, status marks and mirrored
  controls. All six matched on a repeat run with `--update-snapshots=none`.

## 2. On a real phone or tablet

**Deferred 2026-12-28** at the maintainer's request. The [physical device check](2026-12-28-calendar-redesign-verification-deferred.md)
no longer blocks merging this plan.

## 3. Judge the mirrored calendar in right-to-left

- **Item:** set `<html dir="rtl">` (or use a right-to-left build when one ships) and inspect Month, Week, Work
  week, and Agenda, the toolbar, the enlarged post, and its menu. Columns, arrows, title, and the starting scroll
  position mirror as they should, dates and times read correctly, no control or text is clipped, the toolbar
  order still leaves the buttons in place through period changes, and a drag drops on the day and time under the
  pointer.
- **Why an agent cannot do it:** it is a human visual judgment of the mirroring and the Arabic-script-ready
  layout; the automated tests assert geometry and drop targets, not whether the mirrored page reads right.
- **Trigger:** before merging this plan.

- **Visual review 2026-12-28.** Compared the six Windows baselines and inspected Work week, Agenda,
  the enlarged post and its menu in Chrome with English text and `dir="rtl"`. The toolbar and columns
  mirrored. Month, Work week and Agenda had no page-level horizontal overflow at 1280 px. One detail
  needs review before acceptance. Post blocks showed “AM 10:00” in RTL while the enlarged post and
  accessible name read “10:00 AM”.
- **Fixed 2026-12-28.** Post blocks now show “10:00 AM” in RTL, and Month's “+2 more”, which read “more 2+”, is
  fixed too. Both were measured in Chromium in Month, Week and Agenda. Week's hour labels were already right.
- **Accepted 2026-12-28.** The agent reviewed the corrected English blocks with `dir="rtl"` in all
  four views. With five posts on one day, Month showed “10:00 AM”, “11:00 AM”, “12:00 PM” and
  “+2 more”. An existing scheduled post showed the same time in its block and its enlarged view.
  The menu fit on screen. The Next button stayed in place through four period changes per view.
  All 11 selected D5 tests passed, covering screenshots, Week drag times, last-column drops,
  narrow layouts, edge scrolling and emulated swipes in both directions.

## 4. With NVDA: post name, enlarged post, and the Shift+F10 menu

**Deferred 2026-12-28** at the maintainer's request. The [NVDA listening check and partial results](2026-12-28-calendar-redesign-verification-deferred.md)
remain open for the D4 batched verification run.
