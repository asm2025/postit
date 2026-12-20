# D4b verification (human checks)

Checks only a person can do, because they need the Zitadel passwords, a signed-in browser, or the dev
stack running with the mock platforms. Each entry says why an agent cannot do it and when it is due.
`2026-11-27-consolidated-verification.md` has no D4b-triggered item. The D4a file
`2026-11-27-d4a-workspace-accounts-verification-done.md` is still open although D4a is merged: its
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
- **Resolved 2026-11-29:** the maintainer ran it against the Docker `-App` stack: 6 passed (upload
  and thumbnail; brand profile and campaign; compose, check, save; dry run; a live publish scheduled
  two minutes ahead reached history with "See it on the platform"; the delegate's dry run and live
  publish). Fixes made first: `e2e/support.ts` fills the password by its exact label (Zitadel's "Show
  password" toggle also matched); the spec turns on only "Mock" (dev builds register no Mock OAuth);
  the picture, campaign, and post text carry a per-run suffix so the spec re-runs on one database;
  the schedule fills the exact `Time` label ("Time zone" also matched); the live test has a 7-minute
  limit and reloads `/history?tests=none` until the post shows (the dry run is already in history
  under the same text); nginx (`docker/shared/nginx/app.conf`) gets `client_max_body_size 51m`,
  `proxy_request_buffering off`, and `proxy_read_timeout 630s` (its 1 MiB default refused the
  spec's picture). The scheduled publish first failed on defect (a) of item 3; that is fixed in
  `PublishDialog.tsx` (below). Left behind: `member@postit.com` again holds a `publish` grant from
  the spec, plus the spec's posts, campaigns, pictures, and `e2e-pub`.

## 2. Resume a large upload by hand

- **Item:** upload a 200 MB video over a throttled connection (DevTools network throttling), reload the
  page in the middle, pick the same file again from the media grid ("Pick the same file to continue"), and
  check it continues from where it stopped and ends `ready` with its thumbnail. Also go offline for a
  minute mid-file and back, and switch workspace mid-upload (it must stop and not send a chunk anywhere
  else).
- **Why an agent cannot do it:** it needs a real browser, a real file, and a person to throttle and
  reload; the tests prove the protocol against a scripted server only.
- **Trigger:** before merging D4b.
- **Status 2026-11-29 (open, mostly done):** an agent walked Chrome as the owner on the Docker
  `-App` stack after the nginx fix, with a 37 MB PNG generated the same way twice (three 16 MB
  chunks) instead of a 200 MB video. The connection was cut after the first chunk (every later
  `PUT` failed): the client checked the offset with `HEAD` (16,000,000) before each of seven more
  tries, then left the item "Uploading". After a reload the page offered "Pick the same file to
  continue"; picking the same file sent `HEAD`, then only `bytes 16000000-31999999` and
  `32000000-37155370`, completed, and the picture ended ready with its thumbnail. Pass. Not done:
  DevTools throttling with a real 200 MB video, a full minute offline, and switching workspace
  mid-upload. Findings: picking a different file in the "continue" input (same name, other size)
  is not refused: it starts a new upload, which ends as a "Failed" tile in the media grid with no
  reason shown; the quota reads 41.7 MB while the first try was waiting, so an unfinished upload
  holds its full reservation.

- **Resolved 2026-12-20:** an agent drove Chromium through Playwright on the Docker `-App` stack, with a 203 MB
  H.264 video (13 chunks of 16 MB) and the upload throttled to 3 MB/s through the DevTools protocol. Reload: after
  two chunks the page was reloaded; it offered "Pick the same file to continue", and picking the same file sent
  `HEAD` then continued at `bytes 32000000-`, and the video ended ready with its thumbnail and "1:00". Offline: a
  fresh upload went offline (DevTools offline) for a full minute after three chunks; the client retried until it
  paused, "Try again" after the connection came back asked the offset and sent only the rest (`bytes 64000000-`
  on), and it ended ready. Workspace switch: `member@postit.com` started the video in their own workspace and switched
  to Postit Admin's after the first chunk; in the next 30 seconds no chunk went anywhere (no `PUT`, none with
  `X-Postit-Act-As`), and the switcher shows the owner's media. Finding, by design: a minute offline exceeds the
  client's eight tries, so the upload waits for "Try again" rather than carrying on by itself.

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
- **Fixed 2026-11-29 (defects (a) and (b)):** while the account zone is the `UTC` default, the
  publish dialog now reads the date and time in the zone its picker shows (the browser's), and once
  the picker is shown it stays for that dialog, so saving a zone no longer hides the zone in force.
  `PublishDialogState.test.tsx` checks both; the web suite passed (1017 tests). Still open: (c) to
  (f). New finding: a finished test-run delivery also shows "Next try ..." (like (e)).
- **Status 2026-11-29, later (open, more done):** as the owner, with a Mock Direct account
  (`e2e-direct`, connected by the maintainer). Two platforms in one post cannot be done yet: Mock
  Direct is a direct (email-like) platform, its tab reads "Email content can be written once the
  email editor arrives.", and Check names "Option lists: lists is required." and "This platform
  has no way to post this kind of content (image)." with no fix; every other connectable platform
  in the dev build is Mock, email, or Telegram (a real bot). So this part waits for D4d or a real
  Telegram account. Passed, removing files: five pictures on a Mock account (it takes 2 to 4 in a
  carousel) make Check say "This platform takes 2 to 4 files; the post has 5." with "Remove all
  files"; the fix gives the account its own copy with every file unticked, and Check then says "No
  problems found."; ticking four passes too; removing a file from the shared post ("Remove
  small-test.png") also drops it from the account's own list; saved ("All changes saved.") and
  reloaded with the same state. Finding: the count fix removes every file when one too many would
  do. Item 2 is blocked on the Docker `-App` stack by nginx's 1 MiB body limit (see the D4a status
  of the same day). Left behind: the draft "Two-platform verification post..." (owner, to e2e-shop
  only) and five small test pictures in the owner's media.
- **Status 2026-11-30 (open):** defect (e) rechecked against a native `cargo run`: the canceled
  job "Fresh loaves at eight, e2e run mx1fozpu" still shows "Next try Nov 29, 2026, 8:06 AM" under
  its canceled delivery. Item 2's switch of workspace mid-upload was not tried (no delegation to the
  owner, and the member's grant is revoked).
- **Status 2026-12-01 (open, waiting for the maintainer):** recheck live publishes to the Mock. On 11-29
  "Try again" after a failed delivery sent again, but the job page showed no new attempt or time. The recheck
  takes two or three live publishes to Mock accounts: set a Mock account to fail permanently, publish live,
  press "Try again", and check the job page for a second attempt; then recheck "Resolve unknown". The Mock is
  fake and nothing leaves the machine, but every live publish needs the maintainer's explicit OK
  ("Yes, send it again for real."), so an agent does it only when told "go ahead with live publishes to the mock".
- **Status 2026-12-04 (open, more done):** Passed, two platforms in one post: as the owner, with
  the maintainer's Telegram account (`postit`) and Mock `e2e-a`, the shared text showed one counter
  per platform (86 / 500 Mock, 86 / 4,096 Telegram); "Change it for this account" on `e2e-a` (its
  radio now draws the dot) took a 586-character text shown as 586 / 500 in red; Check named only
  "Mock e2e-a Text: The text is 586 characters; this platform allows 500." with "Shorten the text
  to 500"; after shortening, Check said "No problems found." and save "All changes saved."; the
  publish dialog listed Telegram `postit` and Mock `e2e-a` as text posts, and a test run ("Test run:
  nothing is posted", "Run a test") ended Published with "Test run done" on both deliveries. Still
  open: (e) and its sibling, since both finished test-run deliveries show "Next try Dec 4, 2026,
  3:53 PM"; and the job page's times are in the saved zone (`UTC`, the default: 3:53 PM for 17:53
  Cairo) with no zone named. Not done: the retry and resolve recheck (needs live publishes to the
  mock). Left behind: the draft "Verification walk: two platforms in one post (Telegram and Mock).
  Do not publish live." and its test-run job.
- **Resolved 2026-12-20:** on the Docker `-App` stack with the raised per-user
  limits, an agent reran `d4b.spec.ts` (6 of 6 passed) and, with the maintainer's go-ahead, did the live
  recheck on a new Mock account (`rc-mxwbhmq0`). Retry: outcome "Permanent failure" ended Failed; "Try again"
  with "Yes, send it again for real." ran a second try (two rows in `delivery_attempts`) and ended Failed again,
  but the job page still cannot show that a second try ran (`attempt_count` is the retry budget, reset by the
  retry): deferred to `2026-11-28-d4b-compose-publish-deferred.md`. Resolve: "Response lost after posting" with
  "Cannot tell" went On hold; "Mark what happened" offers "It is live" and "It did not go out", and the second
  ended it Failed. Fixed in code (`claude/project-thread-2jkjqa`, unit-tested): (c) "Reapply my changes" puts
  back only the fields this tab changed, so a field the other tab saved survives, and the panel names every
  changed field; (d) the gap and overlap messages show "Mar 30, 2036, 2:30 AM", not the raw ISO time; (e) a
  finished delivery (canceled, test run, failed) shows no "Next try"; (f) the shared counter leaves out accounts
  that have their own text. Also fixed: known error classes no longer show the raw code (it is in the tooltip;
  an unknown class still shows it), a delivery that went out shows no old error, the too-many-files fix keeps
  the first files the format takes ("Keep only the first 4 files") instead of removing all, and the "Pick the same
  file to continue" input refuses a different file and names the one it needs, and the queue, history, and job page
  name the saved zone with each time ("5:30 AM EDT"). Every part of this item has now passed or is fixed; the try
  history on the job page is deferred agent work, not a human check.
