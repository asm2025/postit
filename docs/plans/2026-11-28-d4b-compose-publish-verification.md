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
- **Status 2026-11-29 (open, partly done):** an agent walked Chrome on the Docker `-App` stack,
  as the member in Postit Admin's workspace and then as the owner. Passed: the counter (41/500,
  then 584/500); Check names the overrun and "Shorten the text to 500" opens the account's own
  text with the cursor at 500 (it does not cut; by design in `fixes.ts`); Check then says "No
  problems found."; save ("All changes saved."); the publish dialog; a 02:30 time on 2027-03-14
  in America/New_York is refused with "doesn't exist ... because the clocks skip ahead then"; 01:30
  on 2027-11-07 asks "Which one did you mean?" with -04:00 and -05:00; the two-tab conflict shows
  "Your unsaved changes" with Reapply, Copy the text, Dismiss; a scheduled test run shows in the
  queue and "Cancel job" (with its confirm) ends it Canceled ("1 canceled."). Not done: two
  platforms (every owner account is Mock; needs a Mock Direct account), "remove a file" (no
  media), retry a failed delivery and resolve an unknown one (dry runs ignore the mock's outcome
  script, so they need a live publish to the mock, not done without the maintainer's go-ahead).
  Defects found: (a) while the account zone is still the `UTC` default, the dialog shows the
  browser's zone prefilled ("Time zone: Africa/Cairo") but reads the date and time in UTC
  (`PublishDialog.tsx` uses `prefs.data?.timezone`), so 12:00 became 12:00 UTC (14:00 Cairo) and
  the queue and job show "12:00 PM" with no zone; (b) picking a zone in the dialog saves it as the
  account's zone at once, then the picker hides (`askZone`) and the dialog no longer names the zone
  in force; (c) "Reapply my changes" replays the whole local state, so a field the other tab saved
  (its link) is blanked, and the panel previews only the text, not the field actually changed (a
  tag); (d) the gap and overlap messages show a raw ISO time ("2027-03-14T02:30:00"); (e) a
  canceled delivery still shows "Next try Nov 30, 2026, 12:00 PM"; (f) after "Shorten" moved the
  text into the account's own copy, the shared text still reads 584 / 500 in red.
  Left behind: the draft "Verification walk draft. Do not publish." with its canceled test-run job
  in Postit Admin's workspace, and `member@postit.com`'s saved time zone, now America/New_York
  (was the `UTC` default).
  Later the same night, with the maintainer's go-ahead, two live publishes to the mock as the
  member: outcome "Permanent failure" ended Failed ("Last error: Will not work as is (remote)");
  "Try again" asks "Send it again?" with a "Yes, send it again for real." tick, and the retry ran
  (a second "Post failed" notice) but the job page shows no new attempt or time. Outcome "Response
  lost after posting" with Reconcile "Cannot tell" went On hold ("It may or may not be live, and
  postit cannot tell..."); "Mark what happened" offers "It is live" and "It did not go out", and
  the second ended it Failed. Further findings: users see raw codes ("(outcome_unknown)",
  "(remote)"), the resolved delivery keeps "Last error: Unclear whether it went out", and the job
  page shows times in the saved zone ("Nov 28, 6:37 PM") while Notifications shows the same moment
  in the browser's zone ("Nov 29, 1:37 AM"), neither labelled. The draft's mock options are left at
  "Response lost after posting" / "Cannot tell".
