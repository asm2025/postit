# Web breadcrumbs and a dev mock OAuth provider

Follow-up to the D4a to D4c verification walk (2026-11-30 and 2026-12-01). Two pieces of work remain after
the small fixes done on 2026-12-01 (see "Already done").

## Already done (2026-12-01)

- Notifications now has a sidebar item (`web/src/components/Shell.tsx`); before, only the header bell led there.
- Radio buttons showed no selection: `RadioGroupItem` had no indicator, so "Use the shared post" and "Change it
  for this account" looked identical when chosen. It now draws a dot (`components/ui/radio-group.tsx`).
- The composer's "Check" section repeated its name beside the button; the heading now reads "Before you publish".
- The "repeated form controls" in `/compose/new` are the account's own copy of the post, shown when that account
  has an override. Nothing renders twice. It looked like a bug only because the radio showed no selection.
  An AI draft that writes an override equal to the shared post still opens this copy (see task 3).

## 1. Breadcrumbs instead of back links

**Goal.** One breadcrumb trail under the header on every page that is not top level, replacing the "Back to ..."
links. A back control stays only where there is no parent page (none today besides the workspace banner's
"Back to my workspace", which is not navigation within a workspace, and Random mode's "Back to the editor",
which is a mode switch, not a page).

**Design.**
- Kit component `components/kit/Breadcrumbs.tsx` over the shadcn `breadcrumb` primitive
  (`components/ui/breadcrumb.tsx`, add it), `<nav aria-label>` with `aria-current="page"` on the last item.
  On a narrow screen collapse the middle items to an ellipsis menu. RTL-ready (logical properties, mirrored
  separator).
- Route handles carry the trail: `routes.tsx` gives each route `handle: { crumb }` (a label key, or a function of
  loader/query data for a name such as a post, a provider, or a job). `Shell` renders `useMatches()` into
  `Breadcrumbs` above `<main>`'s content. One owner for the trail; pages stop rendering back links.
- Data-driven crumbs (account, post, provider name) read the query the page already runs, so no extra request.
- Trails: Accounts > Import; Accounts > Connect (platform); AI providers > Add / provider name / History;
  Queue > Job; Compose > Draft or post; History > Job; Campaigns > Campaign; Delegations; Users; Admin pages.
- Remove: `accounts.back`, `ai.add.back`, `ai.provider.back`, `ai.history.back`, `queue.job.back` keys and their
  links (`AddProviderPage`, `HistoryPage`, `ProviderPage`, the accounts and job pages).
- A page left with unsaved work still asks first: the breadcrumb links are ordinary `Link`s, so the composer's
  `useBlocker` covers them.

**Tests.** `Breadcrumbs` unit test (trail, current page, collapse), one route test that every non-top route has
a `crumb` handle (a guard test like `kitGuard.test.ts`, so a new page cannot ship without one), and one test
that a removed back link is gone from each page that had it.

**Done when.** Walking from Accounts into Import, from the AI providers into a provider and its history, and
from the queue into a job shows a trail on each, each crumb leads to the right page, and no "Back to ..." link
remains.

## 2. A mock OAuth provider in the development server

**Problem.** The D4a end-to-end spec's first test ("Offer Mock OAuth to people") and its OAuth connect fail:
`mock_oauth` exists only through the test seam `start_with_agents`; `compose.rs` registers `mock` and
`mock_direct`. The conformance suite has the agent kit's `MockOAuthProvider`, but a running server has no
provider to send the browser to, so registering the agent alone would give a dead "Connect" button.

**Design.**
- Behind the existing `mock-agent` feature (never in production, `refuse_mock_in_production` already
  guards it), add a small provider router served by the development server under `/dev/mock-oauth/`:
  `authorize` (a one-page "Approve" form that redirects to `redirect_uri` with `code` and the unchanged
  `state`), `token` (accepts the scripted code and the configured client credentials, returns an access
  token), and `revoke`. Reuse the agent kit's `MockOAuthProvider` logic rather than rewriting it.
- Register `MockAgent::oauth(provider_url)` in `agent_registry` with the provider URL taken from
  `server.public_url` plus that prefix.
- Development config and vault: a `[platforms.mock_oauth]` entry with a fixed `client_id` and `client_secret`
  (secrets in `postit.env` as the vault rules say; Claude edits the extracted file, the maintainer re-packs).
- Make `d4a.spec.ts` re-runnable: it must find or remove an `e2e-shop` and `e2e-a..c` left by a previous
  run (delete them in a `beforeAll` through the API, or name them with a run id).

**Tests.** A route test for the three endpoints (code accepted once, wrong secret refused, `state` returned),
a registry test that `mock_oauth` is registered only with `mock-agent`, then the spec itself.

**Done when.** `cargo dev` offers "Mock OAuth" after the admin switches it on, the OAuth connect returns to
`/accounts` with no `connect_id` in the address, and `e2e/d4a.spec.ts` passes twice in a row on one database
(the run itself is a human check, see the d4a verification file, item 1).

## 3. Smaller findings from the walk, to fix with this plan

Pulled from the verification files; each is agent work.

- A draft whose per-account text equals the shared text should open as "Use the shared post", not as its own
  copy (drop an override field equal to the base when the AI result is applied).
- The import report: a committed import still labels connected rows "Ready to connect"; "Connect the 1000 rows
  read" does not format the count; raw `{{name}}` placeholders show for an over-long token; "Connect valid
  rows" is enabled when no row is valid.
- A link to a post in another workspace, opened in a new tab, says "That post no longer exists" instead of
  offering the switch.
- The notifications popover hides the newest "Shared access changed" behind five older ones; the media page
  reads "0 byte of 20 GB used".

## Not in this plan (waiting for the maintainer)

Rechecking "Try again" and "Resolve unknown" with live publishes to Mock accounts needs the maintainer's
explicit go-ahead for each live publish (every live publish is confirmed by a person). It is a human check
and is recorded in the D4b verification file, not here.
