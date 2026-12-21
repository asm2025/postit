# D4d verification (human checks)

Checks only a person can do, because they need the Zitadel passwords, a signed-in browser, Papercut's
UI, or the dev stack running. Each entry says why an agent cannot do it and when it is due.

Every entry here passed by 2026-12-21, as did the D4a, D4b and D4c files (all `-done`). Still open elsewhere:
the consolidated file `2026-11-27-consolidated-verification.md` (its Papercut entry was entry 2 below; the rest
waits for G1 or D6) and the AI provider checks in `2026-11-30-ai-providers-verification-deferred-done.md`.

## Before merging: regenerate the Dart client

- **Item:** `mobile/lib/api` was last regenerated at f2d77fbf, before this slice's API changes: the
  email-preview route (`POST /accounts/{id}/email-preview`, `preview_email`, with the preview's
  `preheader`), `GET /contacts/{id}/lists` (`list_lists_of_contact`), `q` on `GET /contacts`, the
  typed DNS finding and import rejection codes (now including `field_too_long`), the setup
  preferences, the import report's `limit`, and from the review rounds `maxLength: 256` on
  `first_name` and `last_name` in the contact create and update requests, plus the reworded
  contact error docs (merge values at most 256 characters). The agent's machine has Flutter 3.50.1 and `mobile/pubspec.yaml` pins 3.50.0, so the Dart
  step of `cargo xtask openapi` fails there and `cargo xtask openapi --check` cannot pass. With Flutter
  3.50.0, run `cargo xtask openapi`, check `git diff mobile/lib/api`, and commit it. `backend/openapi.json`
  and `web/src/api/schema.d.ts` are already current (`cargo xtask openapi --skip-dart` leaves no diff).
- **Why an agent cannot do it:** it needs the pinned Flutter SDK, which is not on the agent's machine.
- **Trigger:** before merging D4d (CI runs `--check` without `--skip-dart`).
- **Resolved 2026-12-20:** the maintainer moved the Flutter pin to 3.50.1 (`mobile/pubspec.yaml`,
  and with it CI, the README, `docs/deployment.md`, and `doctor`). `cargo xtask openapi` regenerated
  `mobile/lib/api`, and `--check` then reported all three outputs current. The new required
  `checklist_dismissed` preference broke one test helper (`test/helpers/fake_users.dart`), fixed;
  `flutter analyze` is clean and `flutter test` passed (142 tests).

## 1. Run the D4d and D4 exit specs

- **Item:** from `web/`, with the dev stack up (the Docker `-App` stack, or `cargo dev` from `backend/`
  and `pnpm dev`) and Papercut running, run
  `POSTIT_E2E=1 POSTIT_ADMIN_PASSWORD=... POSTIT_E2E_SMTP_HOST=... POSTIT_E2E_SMTP_PORT=... pnpm exec playwright test e2e/d4d.spec.ts`.
  The SMTP host and port are where Papercut listens as the server sees it (`host.docker.internal` and
  `25` are the defaults, for the Docker stack; use `localhost` for `cargo dev`). The spec walks: the admin
  offers the email platform; the owner connects an email account and checks its sending domain; makes a
  list, adds three contacts by hand (one with a first name, one without, one then set to unsubscribed),
  and imports three from a CSV with the columns mapped by hand and the consent box ticked; writes a
  campaign with a heading, a text with `{{first_name|there}}`, an image, a button, and a raw HTML block
  (a link, a `<script>`, and a picture from another site); previews at both widths; checks, under the
  served policy, that the preview frame renders, its document holds no script, the only console policy
  violation is the external picture's `img-src`, and the hint about images from other sites shows; sends
  a test; and publishes live to the list.
  Then run the plan 03 exit spec the same way with
  `POSTIT_E2E_FRESH_EMAIL=... POSTIT_E2E_FRESH_PASSWORD=... POSTIT_MEMBER_PASSWORD=... pnpm exec playwright test e2e/d4.spec.ts`.
  The fresh user is an account you create in Zitadel first and never sign in with; the spec signs in as
  it (pending), approves it as the admin, runs setup (skipping the AI key), connects a mock account,
  composes and schedules a post and waits for it in history, sends a campaign to a list with one contact,
  then grants `member@postit.com` `publish` and does the same as the delegate in that workspace.
  Then run `e2e/d4a.spec.ts`, `e2e/d4b.spec.ts`, and `e2e/d4c.spec.ts` again, each with the variables its
  own verification file names: this slice moved their shared steps onto `e2e/support.ts`, and since that
  refactor they were only parsed (`playwright test --list`), never run, so an earlier passing run of them
  does not cover the code they have now.
- **Why an agent cannot do it:** it signs in through Zitadel, whose passwords sit in the maintainer's
  vault, needs a Zitadel user that has never signed in, and needs Papercut. The specs were written and
  parsed (`playwright test --list`) but never run, and their selectors were checked against the
  components and the English catalogs only by reading them.
- **Trigger:** before merging D4d. Both specs share the dev stack's state; `d4.spec.ts` uses its fresh user
  once, so run it on an emptied database or with a new user. Expect to fix a selector or two on the first
  run, as with the earlier specs.
- **Status 2026-12-20 (open, mostly done):** an agent ran the specs on the Docker `-App` stack (image rebuilt,
  postit schemas dropped, Papercut on the host), with fresh users made through Zitadel's management API.
  `d4d.spec.ts` passed 4 of 4, `d4.spec.ts` 5 of 5, `d4a.spec.ts` 4 of 4. `d4c.spec.ts` was not run (no AI key;
  the maintainer chose to skip it). `d4b.spec.ts` passed its first 3 steps; the dry run, the scheduled live
  publish, and the delegate's step did not run to the end: the owner's per-user API bucket
  (`rate_limit.authenticated`, 300 a minute, burst 60) ran dry and the job page, whose query sets `retry: false`,
  showed "Something went wrong / Too many requests". A composer load alone makes about 25 requests (one
  `view-url` per picture in the library), so the specs, run back to back as one owner, exceed it.
  Fixed on the way (`claude/project-thread-2jkjqa`): a rate-limited read was final (it now waits for
  `Retry-After` and tries again, where a query does not opt out with `retry: false`); Vite inlined small font
  subsets as `data:` URLs, which the served `font-src 'self'` blocked (the d4d CSP check caught it); an email saved
  with no preview text stayed "You have changes that are not saved" (the server leaves the `null` preheader out);
  and spec gaps: `d4d` reconnected an email account each run (an owner has one), `d4` opened `/admin/users`
  (the page is `/users`) and assumed `member@postit.com` had signed in, `d4a` checked the revoke notice after a
  full reload (now an in-app link, as the hand check did), and every spec left earlier tests' contexts polling
  as the same user (now closed by `signedIn`).
  Findings left open: the per-user limit against the app's request volume (raise the default, cut the requests,
  or both: a product call); every query with `retry: false` (job, post, account, media, imports) still dead-ends
  on a 429; an unknown URL such as `/admin/users` shows React Router's raw "Unexpected Application Error! 404
  Not Found" (no catch-all route); the users table shows raw role and status values (`member`, `active`); two
  owners with one display name are indistinguishable in the delegate's workspace switcher; whether a reload
  after a revoke shows the "access ended" notice was not settled.
  Later the same day, on the maintainer's go-ahead: the per-user limit is raised to 1,800 a minute with a burst
  of 600 (publish actions and email previews 240 a minute, burst 60; unauthenticated 240, burst 60), and every
  query that turns retries off still waits out a 429 (except the slow delegate lookup, which shows its wait);
  `d4b.spec.ts` then passed 6 of 6. Also fixed: a catch-all route shows "There is no page here" with a way
  home; roles and statuses read "Admin", "Active", and so on; a grant that ended while the tab reloaded shows
  the "access ended" notice. Two same-name owners are now told apart by the owner's
  email (`2026-12-20-workspace-owner-disambiguation-done.md`, done 2026-12-21).
- **Resolved 2026-12-21:** the maintainer ran `d4c.spec.ts` with a funded OpenAI key
  (`POSTIT_E2E_AI_PRESET=OpenAI`, `POSTIT_E2E_AI_MODEL=gpt-6-luna`): 3 of 3 passed (provider and its test, a
  draft for two accounts with one variant edited, a dry run and a live publish, and random mode). Every spec of
  D4 has now passed.

## 2. A campaign through Papercut, checked in its UI (from the web composer)

- **Item:** the consolidated file's entry, now from the web composer. After the `d4d.spec.ts` run (or by
  hand with the same content), open the received mails in Papercut. Confirm: five messages, one per subscribed
  contact (ada, nameless, and the three imported; `gone` is unsubscribed and got nothing; the list shows six members because it counts every member), each with an HTML and a plain-text part; the first-name
  contact reads "Hello Ada" and the other "Hello there"; the footer shows the postal address and the
  unsubscribe link; `List-Unsubscribe` and `List-Unsubscribe-Post` headers are present; the image loads and
  the button goes through `/public/t/c/...` to its destination; the raw HTML block's link also goes
  through `/public/t/c/...`, in both the HTML part and the plain-text part; its `<script>` is gone; its
  external picture is shown in Papercut (unlike the preview). Follow the unsubscribe link: the page asks
  to confirm, and confirming marks the contact unsubscribed. The test send arrives without the
  unsubscribe headers and its footer link shows the "this was a test" page.
- **Why an agent cannot do it:** it needs Papercut's UI and a person's browser session on `postit.local`.
- **Trigger:** D4d. Resolve the consolidated file's entry with it.
- **Resolved 2026-12-20:** from the passing `d4d.spec.ts` run (`mxw8qcdd`), read from Papercut's stored `.eml`
  files rather than its window: five campaign messages (ada, nameless, csv-one to csv-three; `gone` got
  nothing), each with an HTML and a plain-text part and both `List-Unsubscribe` headers; "Hello Ada" and "Hello
  there"; the footer names the sender and "1 Baker Street, Springfield 00000" with the unsubscribe link; the
  library image is served from `/public/media/`; the button and the raw block's link go through `/public/t/c/` in
  both parts and answer `303` to `https://example.com/menu` and `/raw-link`; no `<script>` survives; the
  external picture is in the HTML. The unsubscribe link's `GET` page says "Nothing changes until you select the
  button"; its form's `POST` answered "You are unsubscribed", and ada's contact is now `unsubscribed`. The test
  send to admin@postit.com has no unsubscribe headers, untracked links, and its footer link answers "This link
  came from a test email, so nothing changed." Not seen by eye: how Papercut's own window draws the messages.

## 3. The preview under the served policy, by eye

- **Item:** the agent could not run the stack, so the live check was not done. Walk `d4d.spec.ts`'s steps
  by hand on `https://postit.local:44315`, then open the received mail in Papercut. Confirm that the
  preview frame renders under the served CSP (the `srcdoc` document is not blocked by `frame-src 'none'`)
  at desktop and phone widths, that a link clicked inside it does nothing, and that the raw HTML block's
  external image shows in Papercut but not in the preview (the hint says so).
- **If `srcdoc` is blocked:** stop and tell the agent. The fallback, serving the preview from its own route
  with its own CSP, is a design change for the maintainer (it widens what the app serves and changes the
  CSP rules), not a fix to make inside D4d.
- **Why an agent cannot do it:** it needs a signed-in browser on the running stack.
- **Trigger:** before merging D4d; entry 1's `d4d.spec.ts` run covers the same assertions when it passes.
- **Resolved 2026-12-20:** `d4d.spec.ts` passed against the served policy on the Docker `-App` stack: the
  `srcdoc` frame renders at both widths, its document holds no script, and the only policy violation is the
  external picture's `img-src` (after the inlined-font fix above); the external picture is in the received mail.
