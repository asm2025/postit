# D4b verification (human checks)

Checks only a person can do, because they need the Zitadel passwords, a signed-in browser, or the dev
stack running with the mock platforms. Each entry says why an agent cannot do it and when it is due.
`2026-11-27-consolidated-verification.md` has no D4b-triggered item. The D4a file
`2026-11-27-d4a-workspace-accounts-verification.md` is still open although D4a is merged: its
Playwright run and its walk-through are waiting for you.

## 1. Run the D4b end-to-end spec

- **Item:** from `web/`, with the dev stack up (`cargo dev` from `backend/`, so the mock platforms
  exist, and `pnpm dev`), run
  `POSTIT_E2E=1 POSTIT_ADMIN_PASSWORD=... POSTIT_MEMBER_PASSWORD=... pnpm exec playwright test e2e/d4b.spec.ts`.
  The spec walks: the owner uploads a generated 1 MB PNG and sees its thumbnail; writes a brand profile
  and makes a campaign; composes a post with the picture and the campaign, checks it, and saves; runs it
  as a dry run (the job ends published with simulated deliveries); schedules it two minutes ahead, sees it
  in the queue, and waits for history to show it published with a link on the platform; then
  `member@postit.com`, given `publish`, switches workspace, composes, dry-runs, and publishes live with the
  confirmation tick.
- **Why an agent cannot do it:** it signs in through Zitadel, whose passwords sit in the maintainer's
  vault and are not given to an agent. The spec was written and parsed (`playwright test --list`) but
  never run, and its selectors were checked against the components only by reading them.
- **Trigger:** before merging D4b. Like the D4a spec it shares the dev stack's state and is not
  re-runnable on one database (it connects `e2e-pub` and makes a campaign); run it on an emptied
  database with the member signed in once and approved.

## 2. Resume a large upload by hand

- **Item:** upload a 200 MB video over a throttled connection (DevTools network throttling), reload the
  page in the middle, pick the same file again from the media grid ("Pick the same file to continue"), and
  check it continues from where it stopped and ends `ready` with its thumbnail. Also go offline for a
  minute mid-file and back, and switch workspace mid-upload (it must stop and not send a chunk anywhere
  else).
- **Why an agent cannot do it:** it needs a real browser, a real file, and a person to throttle and
  reload; the tests prove the protocol against a scripted server only.
- **Trigger:** before merging D4b.

## 3. Walk the composer and the queue by hand

- **Item:** on `https://postit.local:44315`: compose to two accounts of different platforms, change one
  account's text, watch the counters, use the fixes (shorten, remove a file), check, save, and open the
  publish dialog; schedule into a daylight-saving gap and overlap in a zone that has one (the dialog must
  explain, and ask which offset for the overlap); edit the post in a second tab, then save in the first
  (the "Your unsaved changes" panel); cancel a job, retry a failed delivery, resolve an unknown one.
- **Why an agent cannot do it:** the Playwright browser tools need the maintainer to sign in, and the
  conflict needs two live tabs. The live check of the plan's Task 13 (Step 2) was not done for the same
  reason.
- **Trigger:** before merging D4b, after items 1 and 2.
