# D4d verification (human checks)

Checks only a person can do, because they need the Zitadel passwords, a signed-in browser, Papercut's
UI, or the dev stack running. Each entry says why an agent cannot do it and when it is due.

Still open from earlier slices, and waiting for you: the D4a file
`2026-11-27-d4a-workspace-accounts-verification.md`, the D4b file
`2026-11-28-d4b-compose-publish-verification.md`, the D4c file `2026-11-28-d4c-ai-verification.md`, and the
consolidated file `2026-11-27-consolidated-verification.md` (its "A campaign through Papercut" entry is
entry 2 below).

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
