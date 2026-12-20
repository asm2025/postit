# D4a verification (human checks)

Checks only a person can do, because they need the Zitadel passwords, a signed-in browser, or the dev
stack running with the mock platforms. Each entry says why an agent cannot do it and when it is due.
`2026-11-27-consolidated-verification.md` has no D4a-triggered items: its D2 checks wait for D4c and
its Papercut check for D4d.

## 1. Run the D4a end-to-end spec

- **Item:** from `web/`, with the dev stack up (`cargo dev` from `backend/` so the mock platforms exist,
  `pnpm dev`), run `POSTIT_E2E=1 POSTIT_ADMIN_PASSWORD=... POSTIT_MEMBER_PASSWORD=... pnpm exec playwright test e2e/d4a.spec.ts`.
  The spec walks: the admin switches the mock platforms on; the owner connects an account by credentials
  and one through the mock OAuth sign-in, imports a 3-row file (check, then connect), and makes a target
  group; the owner gives `member@postit.com` publish access to one account; the member switches to that
  workspace and sees only that account, no Connect button, and the banner; the owner revokes and the
  member's tab returns to their own workspace with the notice.
- **Why an agent cannot do it:** it signs in through Zitadel, whose passwords sit in the maintainer's vault
  and are not given to an agent.
- **Trigger:** before merging D4a. The spec was written and parsed (`playwright test --list`) but never
  run; the mock OAuth hop and the selectors are the likeliest places to need a fix.
- **Status 2026-11-28 (open, not run):** selectors checked against `web/src` and the mock
  descriptor; every label and role name the spec uses exists. The run is blocked: `mock_oauth` is
  registered only through the test seam `start_with_agents` (`backend/crates/server/src/compose.rs`
  registers `mock` and `mock_direct` only), so neither `cargo dev` nor the development image offers
  "Mock OAuth" and the spec fails at its first test (`Offer Mock OAuth to people`) and again at the
  OAuth connect. The spec is also not re-runnable on one database (a second run finds `e2e-shop`
  and `e2e-a..c` already connected): run it on an emptied database (`./db.sh drop development`),
  with `member@postit.com` signed in once and approved.
- **Status 2026-12-01 (open, ready to run):** both blockers are fixed in `2026-12-01-web-breadcrumbs-and-dev-mock-oauth.md`
  (task 2). `cargo dev` and the development image now register `mock_oauth` against a provider the
  server serves under `/dev/mock-oauth/` (an approval page with Approve and Deny); the spec clicks
  Approve. Every name the spec creates ends in a run id (`e2e-shop-<id>`, `e2e-a-<id>` to `e2e-c-<id>`,
  `e2e group <id>`), so it runs twice on one database with no cleanup; the OAuth account is the same
  one every run, so that step takes a new connection or a reconnection. Before the run on each machine:
  `./vault.sh unpack`. `development.toml` names `[platforms.mock_oauth]`, so a server without
  `POSTIT__PLATFORMS__MOCK_OAUTH__CLIENT_SECRET` refuses to start. The committed `!ref/vault.7z`
  holds that secret since 2026-12-01 (item 1 of
  `2026-12-01-web-breadcrumbs-and-dev-mock-oauth-verification-done.md`). Old
  rows pile up in the development database; `./db.ps1 drop` clears them when that matters.

- **Resolved 2026-12-20:** an agent ran it on the Docker `-App` stack on an emptied database: 4 of 4 passed,
  the Mock OAuth connect included. One fix first: the revoke step reloaded `/accounts`, which signs the tab in
  again before the notice can show; it now follows the sidebar's Accounts link, as the hand check did. Whether
  a reload after a revoke shows the notice is noted as open in the D4d file (entry 1).

## 2. Walk the D4a flow by hand in a browser

- **Item:** on `https://postit.local:44315`, sign in as the owner and walk the plan's "done when" flow:
  connect an account by credentials (guide steps shown, discovery checklist, confirm) and through the mock
  OAuth sign-in (the address bar shows no `connect_id` after the return); import a file with a few rows and
  watch the progress bar and report; try a file past the size limit and check the "stopped" choices
  (connect the rows read, cancel); then sign in as the delegate in a second profile and act in the owner's
  workspace (banner, hidden owner actions, switching back). Also click a Web Push notification and check
  it lands on the right page.
- **Why an agent cannot do it:** the Playwright browser tools need the maintainer to sign in, and the
  delegate's session needs a second sign-in; a real Web Push click needs a browser that granted
  notifications.
- **Trigger:** before merging D4a, after item 1.
- **Status 2026-11-28 (open, partly done):** walked in Chrome on the Docker `-App` stack with
  `pnpm dev`. Passed: Mock switch on `/admin/platforms`; connect by credentials (guide step,
  checklist, confirm, "1 account connected." status); 3-row import, check then connect (all three
  connected, 17 jobs succeeded); progress bar ("Rows checked" up to 1,000); a 1,050-row file stopped
  at line 1001 with the row-limit reason, the connect run waited with "Connect the 1000 rows read"
  and "Cancel import", and cancel confirmed then reported "Import canceled. Nothing was connected.";
  target group with two accounts; grant to `member@postit.com` (Publish, only `e2e-shop`, "1
  account"); the member's switcher lists "Postit Admin's workspace · Can publish · 1 account" and
  the banner shows with "Back to my workspace". Not done: the mock OAuth connect (no `mock_oauth`
  in dev builds, see item 1); the 5 MiB byte limit (only the 1,000-row limit was tried); the
  member's accounts view (only `e2e-shop`, no Connect or Import), owner-only pages, switching back,
  and the revoke notice; the Web Push click. Defects found: (a) a committed import's report still
  labels every connected row "Ready to connect" (`importStatus.ok` serves the check and the connect
  run alike), and nothing says the rows were connected; (b) "Connect the 1000 rows read" does not
  format the count ("1,000" elsewhere); (c) in the sidebar the workspace switcher overflows the
  15.5rem column with a long label (`SelectTrigger` is `w-fit whitespace-nowrap h-11`).
- **Status 2026-11-29 (open, more done):** an agent walked Chrome on the Docker `-App` stack as
  `member@postit.com` (signed in by the maintainer). Passed: in Postit Admin's workspace the
  member's accounts view lists only `e2e-shop` with no Connect or Import; `/accounts/import` and
  `/ai/new` show "Only the workspace owner can do this" with "Go to my workspace", which switches
  back (banner gone); the acting workspace survives a reload. Defect (c) is fixed by `53e72103`:
  the switcher measures 207px inside the 248px column with the owner's label. Still not done: the
  mock OAuth connect, the 5 MiB byte limit, the revoke notice (needs both sessions open at once),
  the Web Push click; defects (a) and (b) not rechecked. New finding: the acting workspace is per
  tab (`sessionStorage`), so a link to an owner's post opened in a new tab answers "Something went
  wrong / That post no longer exists." with Try again and Sign out, instead of saying the post is
  in another workspace and offering the switch.
- **Status 2026-11-29, later (open, more done):** Passed: the revoke notice. The member's tab
  acted in Postit Admin's workspace on `/accounts`; the maintainer revoked the grant in the admin
  window; the tab kept the banner until its next request, and clicking "Target groups" then cleared
  `postit.actAs` and showed "Your access to that workspace ended. You are back in your own
  workspace." on the member's own page. The member's access is left revoked. Blocked: the 5 MiB
  byte limit cannot be reached on the Docker `-App` stack. `docker/shared/nginx/app.conf` sets no
  `client_max_body_size`, so nginx keeps its 1 MiB default and answers `413` without CORS headers:
  a 1.2 MB Mock CSV fails with "Something went wrong. Try again." (the browser reports a CORS
  error), while a 0.9 MB one is read. The same limit refuses media chunks (`media.chunk_max` is 16
  MB): a 4.9 MB PNG stayed "Uploading" with the client retrying `HEAD` then `PUT` until canceled,
  so a 200 MB upload (D4b item 2) cannot work through nginx either. Set `client_max_body_size`
  above `media.chunk_max` and `accounts.csv_max_bytes` plus framing (and see the D4c note on
  `proxy_read_timeout`). Still not done: the mock OAuth connect (no `mock_oauth` in dev builds, see
  item 1) and the Web Push click. New findings: the import report shows raw placeholders
  ("{{name}} can be at most {{max}} characters.") for an over-long token; the notifications
  popover lists five, "needs attention" first, so the newest "Shared access changed" (the revoke)
  is counted in the badge but not shown; the media page reads "0 byte of 20 GB used". Left behind:
  a checked (not connected) Mock import of 150 rows named `sz-150-*`.
- **Status 2026-11-29, after the nginx fix (open):** with `client_max_body_size 51m` the 1.2 MB
  file is read, but the 5 MiB byte limit still cannot be reached from a browser, and this is a server
  defect: a browser always sends `Content-Length`, and the import route's `RequestBodyLimitLayer`
  (`csv_max_bytes + 1`, `v1_custom_limits_router`) answers `413` to a 5.4 MB file before the
  handler's reader runs, so the "stopped" report with "Connect the rows read" never appears. The
  upload is cut short, so `fetch` fails and the page says only "Something went wrong. Try again."
  The comment there ("the handler's own reader trips first") holds only for a body of unknown
  length. Either let the layer allow a declared length past the limit (the reader stops at
  `csv_max_bytes`, and the handler must still drain or close cleanly), or have the web client check
  `file.size` against the limit first and explain; the plan's "stopped" choices need the first.
- **Status 2026-11-30 (open, more done):** an agent walked Chrome as the owner against a native
  `cargo run` (no nginx, no mock agent) and `pnpm dev`, after `3385af9f`. Passed: the 5 MiB byte
  limit. A 5.6 MB Telegram file (header `bot_token,chats`, 800 rows with a 7,000-character token)
  answered `202`; the check said "The check stopped after line 749: the file is larger than this
  server accepts. The rows up to there are checked below." "Connect valid rows" (`commit=true`,
  `202`) then said "The file stopped after line 749 ... Nothing is connected yet." with "Connect the
  748 rows read" and "Cancel import"; cancel asked "Cancel this import?" and ended with "Import
  canceled. Nothing was connected." Still not done: the mock OAuth connect (no `mock_oauth` in dev
  builds, see item 1) and the Web Push click; defect (a) not rechecked (it needs rows that connect).
  Findings: the raw placeholders ("{{name}} can be at most {{max}} characters.") are still shown;
  "Connect valid rows" is enabled when no row is valid, and the stopped run then offers to connect
  all 748 rows read although none is valid. Left behind: a checked (not connected) Telegram import
  of 748 rows from `tg-over-limit.csv`, and its canceled connect run.
- **Status 2026-11-30, under `cargo dev` (open):** an agent walked Chrome as the owner. Defects
  (a) and (b) rechecked and still open: a 2-row Mock import (`v1130-a`, `v1130-b`) checked "Ready to
  connect: 2", and after "Connect valid rows" both accounts are connected (Accounts lists them) but
  the connect run's report still reads "Ready to connect: 2"; a 1,050-row Mock file stopped at line
  1001 ("the file has more rows than this server reads at once"), the check counted "Ready to
  connect: 1,000", and the connect run offered "Connect the 1000 rows read" (unformatted); cancel
  ended "Import canceled. Nothing was connected." Web Push: the maintainer turned notifications on
  in Chrome, and a live publish to `e2e-a` that failed showed Chrome's "Post failed / A post to e2e-a
  on mock failed." notice (and sent the alert email); the click on it is still to be reported.
  Left behind: the Mock accounts `v1130-a` and `v1130-b`, and the canceled `mock-1050.csv` import.
- **Status 2026-12-04 (open, more done):** Passed: the Web Push click. With notifications on again
  in the maintainer's everyday Chrome (re-allowing notifications in site settings had ended the old
  subscription, so the switch read "Off" until turned on), a failed delivery's notice, clicked with
  Chrome minimized, opened the post's page with its "Try again" button. (An earlier try did nothing;
  that notice came from another Chrome window, likely the Playwright one.) After `af0b4e97` the dev
  build offers "Mock OAuth" on `/admin/platforms` and `/accounts/connect`; its Connect goes to the
  development approval page (`/dev/mock-oauth/authorize`, "The app postit-dev asks to connect a mock
  account. It asks for: read write.", Approve and Deny). With the maintainer's go-ahead, Approve
  returned to `/oauth-done` with nothing in the address bar but the path (no `connect_id`), which
  showed "Choose the accounts to connect ... 8 minutes left to confirm." with `oauth @oauth` ticked;
  Confirm landed on Accounts with "1 account connected." and `oauth` (Mock OAuth) Active. Every
  part of this item has now passed except the defects (a) and (b) above, which stay open. Left
  behind: the Mock OAuth account `oauth`. Item 1's spec run is still to do.
- **Resolved 2026-12-20:** defects (a) and (b) are fixed and checked live on the Docker `-App` stack. (a): the
  `d4a.spec.ts` run's connect report reads "Connected: 3" (`ImportReport.tsx` calls a row of a connecting run that
  has its accounts "Connected"). (b): a 1,050-row Mock file stopped at the row limit, and the connect run offered
  "Connect the 1,000 rows read"; cancel ended "Import canceled." The later findings are fixed too: the import
  report never shows a raw placeholder (a `display_name` over its limit names the column and its 100-character
  cap; a limit the schema does not state reads "… is too long."), "Connect valid rows" is not offered when no
  row is valid, a link to an owner's post opened in a new tab offers the switch, the media page reads "0 bytes",
  and a reload after a revoke now shows the same notice as a revoke mid-session (`WorkspaceProvider.tsx`). Every
  part of this item has passed.
