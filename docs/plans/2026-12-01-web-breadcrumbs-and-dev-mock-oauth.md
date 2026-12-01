# Web breadcrumbs and a dev mock OAuth provider

Follow-up to the D4a to D4c verification walk (2026-11-30 and 2026-12-01). Three pieces of work remain after
the small fixes done on 2026-12-01 (see "Already done"): breadcrumbs (task 1), a mock OAuth provider in the
development server (task 2), and the smaller findings from the walk (task 3). Each task is one commit or more
on its own, and the quality gates (root `CLAUDE.md`, `web/CLAUDE.md`) pass after each.

## Already done (2026-12-01)

- Notifications now has a sidebar item (`web/src/components/Shell.tsx`); before, only the header bell led there.
- Radio buttons showed no selection: `RadioGroupItem` had no indicator, so "Use the shared post" and "Change it
  for this account" looked identical when chosen. It now draws a dot (`components/ui/radio-group.tsx`).
- The composer's "Check" section repeated its name beside the button; the heading now reads "Before you publish".
- The "repeated form controls" in `/compose/new` are the account's own copy of the post, shown when that account
  has an override. Nothing renders twice. It looked like a bug only because the radio showed no selection.
  An AI draft that writes an override equal to the shared post still opens this copy (task 3).

## Deferred and verification scan (2026-12-01)

- No open `docs/plans/*-deferred.md` entry has a trigger this plan matches: D4a's `identity_unreachable` waits
  for sign-in or session work, and the sidebar's right-to-left resize waits for the first right-to-left
  language. Task 1 adds a component that must work in right-to-left, but does not touch the resize handle.
- Waiting for the maintainer: items 1 and 2 of `2026-11-27-d4a-workspace-accounts-verification.md` (run the
  D4a spec, walk D4a by hand). Task 2 makes item 1 possible; the run itself stays a human check.

## 1. Breadcrumbs instead of back links

**Goal.** A breadcrumb trail under the header on every page that is not top level, replacing the "Back to ..."
links. Two back controls stay because they are not navigation to a parent page: the workspace banner's
"Back to my workspace" (`workspace.back`, leaves a delegated workspace) and Random mode's "Back to the editor"
(`compose:mode.backToEditor`, a mode switch inside the composer).

**Top level** means a page reached from the shell's own navigation: the sidebar (`Nav` in `Shell.tsx`: `/`,
`/compose`, `/queue`, `/history`, `/media`, `/campaigns`, `/accounts`, `/notifications`), the user menu
(`components/shell/UserMenu.tsx`: `/profile`, `/brand`, `/ai`, `/delegations`, `/users`, `/admin/platforms`,
`/admin/publishing`, `/audit`, `/jobs`), and the Jobs tabs (`features/jobs/JobsNav.tsx`: `/jobs/list`,
`/jobs/recurring`). A top-level page shows no trail. The trail does not start with Home: the sidebar is
always there, so the trail starts at the section.

**Why not `useMatches()` alone.** `routes.tsx` declares its pages as siblings under guard layouts
(`RequireOwn`, `RequireAi`, `RequireAdmin`), not nested under their parents: `accounts/import` sits under
`RequireOwn`, not under `accounts`. The match list of `/accounts/import` is the layouts plus the leaf, so
"Accounts" never appears in it, and `publish-jobs/:id` has two possible parents. Nesting the routes would fight
the guard layouts, so each leaf declares its whole trail instead.

**Design.**
- Add the shadcn `breadcrumb` primitive as `components/ui/breadcrumb.tsx`, and a kit component
  `components/kit/Breadcrumbs.tsx` over it: `items: { label: string; to?: string }[]`, the last item is the
  current page (`aria-current="page"`, no link), inside `<nav aria-label={t('shell.breadcrumbs')}>`. Logical
  properties only, and the separator icon mirrors in right-to-left (`rtl:rotate-180`). A long last label
  truncates with an ellipsis and keeps its full text in `title`. No collapse menu: no trail is deeper than
  three items; add one when a trail passes three.
- Route handles carry the trail, in one of two forms (`web/src/components/shell/crumbs.ts` holds the types,
  `trailOf`, and the section-label helper; there is no `src/app/` folder and one file does not start one):
  - static: `handle: { trail: [{ label: 'shell.accounts', to: '/accounts' }, { label: 'accounts:crumb.import' }] }`,
    each `label` an i18n key;
  - data-driven: `handle: { Trail: AccountTrail }`, a component that gets its route's params as a prop
    (`trailOf` passes `match.params`, so a trail reads the match it came from, not Shell's `useParams()`),
    reads the page's query from the cache, and renders `<Breadcrumbs>` itself. While the query loads, the
    current item shows the page's generic label (for example "Account"); when it fails or the item is gone,
    the trail shows the parent only and the page shows its own not-found state.
  Data crumbs are components, not functions Shell calls, so each keeps its own hooks; the routes have no
  loaders to read from.
- **A trail only reads; it never fetches or polls.** It does not call the page's hook: some page hooks have
  side effects, and `usePublishJob` (`features/queue/jobQueries.ts:51`) runs its own poll loop whose
  `refetch()` would, from a second caller, start a second loop and cancel the page's fetch in flight
  (react-query's default `cancelRefetch`). Each query module exports a read-only reader next to its hook,
  for example `usePublishJobCached(id)`: `useQuery` with the same key builder (one owner for the key) and
  `enabled: false`, so it re-renders when the page's query lands and never sends a request.
- **User text in a crumb** (an account name, a provider name, a post's first line) is wrapped in
  `<bdi dir="auto">`, as the drafts list does, so a name in another script does not reorder the trail.
- `Shell` takes the deepest match that has a `trail` or `Trail` handle (`useMatches()`) and renders it above
  `<main>`'s content. One owner for the trail; pages stop rendering back links.
- Section labels reuse the sidebar and menu keys (`shell.accounts`, `shell.queue`, `shell.history`, the user
  menu's AI providers and Jobs keys), so a section reads the same in the trail and in the navigation.
- The trails (`*` marks a data-driven crumb):

  | Route | Trail |
  |---|---|
  | `accounts/connect` | Accounts > Connect an account |
  | `accounts/connect/:platform` | Accounts > Connect an account > *platform name* (platform catalog query) |
  | `accounts/import` | Accounts > Import |
  | `accounts/groups` | Accounts > Groups |
  | `accounts/:id` | Accounts > *account name* (account query) |
  | `oauth-done` | Accounts > Connecting |
  | `compose/:postId` | Compose > *post's first line*, or "New post" for `new` (post query) |
  | `publish-jobs/:id` | *Queue or History* > Job (job query; History once the job has ended, Queue before) |
  | `ai/new` | AI providers > Add a provider |
  | `ai/history` | AI providers > History |
  | `ai/:id` | AI providers > *provider name* (provider query) |
  | `jobs/:id` | Jobs > *job type* (job query) |

  The job page's parent follows the job's state, not the page the user came from, so a link pasted into a
  new tab gets the same trail. Campaigns has no detail route, so it has no trail.
- A post has no title (`PostSummaryDto` carries `text`). Its crumb is the first line of the text, or
  `compose:drafts.noText` when that line is empty, the rule the drafts list uses (`DraftsPage.tsx:45`).
  Move that rule into one helper in `features/compose/` and call it from both places.
- Remove the back links and their keys:
  - `accounts:back` in `AccountDetailPage.tsx:37`, `ConnectPage.tsx:55`, `ImportPage.tsx:82`, and
    `OAuthDonePage.tsx:56` (the cancel or expiry case already sends the user back to `/accounts` itself);
  - `ai:add.back` (`AddProviderPage.tsx:113`), `ai:history.back` (`HistoryPage.tsx:118`), `ai:provider.back`
    (`ProviderPage.tsx:49`);
  - `queue:job.back` (no page renders it any more) and `common:actions.back` (no caller);
  - add the new `crumb.*` keys in each namespace and `shell.breadcrumbs`.
- A page left with unsaved work still asks first: the breadcrumb links are ordinary `Link`s, and the composer's
  `useBlocker` (`ComposerPage.tsx:127`) blocks every navigation of the data router, these included.

**Steps.**
1. Add `components/ui/breadcrumb.tsx` (shadcn CLI through `./js.ps1` / pnpm, never npm) and
   `components/kit/Breadcrumbs.tsx` with its unit test.
2. Add `components/shell/crumbs.ts` (handle types, `trailOf(matches)`), the read-only cache readers in
   each query module, the post first-line helper, the data crumb components next to their pages
   (`features/accounts/AccountTrail.tsx` and so on), and the handles in `routes.tsx`. Export
   `TOP_LEVEL_PATHS` from `routes.tsx`.
3. Render the trail in `Shell.tsx`; update `Shell.test.tsx`.
4. Remove the back links and keys; update the page tests that clicked them.
5. Add the guard tests.

**Tests.**
- `Breadcrumbs.test.tsx`: items render in order, only the last has `aria-current="page"` and no link, the
  separator is hidden from assistive technology, a long label keeps its `title`.
- `routes.test.ts` (a guard like `kitGuard.test.ts`): every path under `Shell` is in `TOP_LEVEL_PATHS` or has a
  `trail` or `Trail` handle, and every `Nav`, `UserMenu`, and `JobsNav` link is in `TOP_LEVEL_PATHS`, so a new
  page cannot ship without a trail and the list cannot drift from the navigation. The walk joins paths
  through the pathless guard layouts (`RequireOwn`, `RequireAi`, `RequireAdmin`) and reads the index route
  (`{ index: true }`, no `path`) as `/`.
- `backLinkGuard.test.ts`: no file under `src/` renders a `Link` whose label key ends in `.back` or `:back`.
  It needs no exceptions: both controls kept on purpose are `Button`s (`WorkspaceBanner.tsx`,
  `RandomMode.tsx`), not `Link`s, and `mode.backToEditor` does not end in `.back`.
- `crumbs.test.ts`: the post first-line helper (first line, empty text, text with no newline).
- Page tests: the job page shows Queue for a pending job and History for a finished one, and its trail adds
  no request while the page polls (MSW counts the calls); the account page shows the account's name from the
  cache with no extra request; a long account name is wrapped in `bdi`; the composer asks before leaving when
  a crumb is clicked with unsaved text.

**Done when.** Walking from Accounts into Import, from the AI providers into a provider and its history, and
from the queue into a job shows a trail on each, each crumb leads to the right page, no "Back to ..." link
remains except the two kept on purpose, and `pnpm` lint, typecheck, and tests pass.

## 2. A mock OAuth provider in the development server

**Problem.** The D4a end-to-end spec's first test ("the admin switches the mock platforms on", which looks for
"Mock OAuth") and its OAuth connect fail: `mock_oauth` exists only through the test seam `start_with_agents`;
`compose.rs` registers `mock` and `mock_direct`. The agent kit's `MockOAuthProvider` is a wiremock server
behind the `testkit` feature with no authorize page (`/authorize` is only a URL there) that also accepts codes
it never issued, so it cannot serve a browser as it is, and registering the agent alone would give a dead
"Connect" button.

**Design.**
- **One owner for the provider's rules.** Move the token logic out of the wiremock responders in
  `agent-kit/src/testkit/oauth_provider.rs` into plain code, `agent-kit/src/mock_oauth.rs`, behind a new
  `mock-oauth` feature (base64, emixcrypto, serde_json, url; no wiremock): a `MockOAuthCore` with
  `approve(authorize_url) -> code`, `token(form, authorization_header) -> Result<Value, (StatusCode, Value)>`,
  and `revoke(form, authorization_header)`, holding the approvals, used codes, client, counters, and queued
  failures. `testkit` enables `mock-oauth`, and `MockOAuthProvider` becomes a thin wiremock wrapper over the
  core, so the existing tests keep their API and prove the move. Two pieces of today's `State` stay in the
  wrapper, because they are wiremock's: the request log (`requests: Vec<wiremock::Request>`, behind
  `requests()`) and the response delay (`set_delay`, applied through `ResponseTemplate::set_delay`). The
  wrapper parses the form body and the `Authorization` header and hands the core plain values.
- **`strict_codes`.** A switch on the core that refuses, with `400 invalid_grant`, an `authorization_code`
  grant whose code it did not issue, and one with no `code` at all (today's responder issues tokens for
  both, `oauth_provider.rs:193`). The testkit keeps today's lenient default; the development server turns it
  on. Refresh grants stay lenient in both: the core keeps its state in memory, so after a server restart a
  strict refresh check would force every mock account to reconnect.
- **The development router**, `server/src/dev_oauth.rs`, compiled only with `mock-agent` (which now also
  enables `postit-agent-kit/mock-oauth`), and merged into the API router at `lib.rs:451`, outside the bearer
  authentication (the browser opens `authorize` by navigation and carries no token), under
  `/dev/mock-oauth/`:
  - `GET authorize`: checks `client_id` against `[platforms.mock_oauth]` and that `redirect_uri` equals
    the OAuth engine's callback URL, `{public_url}/api/v1/platforms/mock_oauth/oauth/callback`, so there is
    no open redirect, even in development, then shows a one-page form with "Approve" and "Deny". Every value
    the page echoes (`state`, `scope`, the client name) is HTML-escaped;
  - `POST authorize`: "Approve" records the approval through the core and answers `303` to `redirect_uri`
    with `code` and the unchanged `state`; "Deny" answers `303` with `error=access_denied` and `state`;
  - `POST token` and `POST revoke`: the core's answers, as JSON.
  `refuse_mock_in_production` already stops a production start with the feature compiled in, so the router
  never runs there.
- **One owner for the callback URL.** `engine::redirect_uri` (`oauth/src/engine.rs:135`) is already
  `pub fn`; only its module is private outside `testkit` (`oauth/src/lib.rs:9-12`). Re-export it from the
  crate root (`pub use engine::redirect_uri;`). `server/src/platforms.rs:21` has a hand-written copy,
  `oauth_redirect_uri`, with the same format: replace its body with a call to `postit_oauth::redirect_uri`
  (or drop it and update its callers and its `redirect_uri_keeps_base_path` test), and have `dev_oauth` call
  the same function. After this, one function builds the callback URL.
- **The dev router's middleware.** Merged after `api_router(state)`, the routes get none of the API's
  middleware layers, so the router adds what it needs itself:
  - `reject_act_as` (`postit_api::middleware`, already `pub`) as a route layer, like every unauthenticated
    production route. `api/tests/act_as.rs:344` walks only the OpenAPI spec, so it cannot cover these
    routes; `server/tests/dev_oauth.rs` tests the refusal directly;
  - a request body limit (`RequestBodyLimitLayer`, a few KiB: the forms are tiny) and `nosniff`;
  - on the HTML page, the CSP that `api/src/routes/public_email.rs:33` uses for its server-rendered form:
    `default-src 'none'; style-src 'unsafe-inline'; form-action 'self'; frame-ancestors 'none'`, and
    `Cache-Control: no-store` and `Referrer-Policy: no-referrer`. `form-action 'self'` holds: the form posts
    to its own origin, and the `303` that follows is not a form action.
  The routes stay out of `openapi.json`: they are development scaffolding, not part of the contract, and
  `cargo xtask openapi --check` shows no change.
- **Registration.** In `agent_registry`, beside the two mock lines, register
  `MockAgent::oauth(&dev_oauth::provider_url(&settings.server.public_url))`. `provider_url` joins
  `dev/mock-oauth/` under the public URL with the rule `join_under` in `oauth/src/engine.rs` uses (a path
  that does not end in `/` gets one first), so a base path such as `https://host/postit` is kept, where
  `Url::join` would replace its last segment. `join_under` is `pub(crate)` today: make it `pub` and
  re-export it beside `redirect_uri` rather than copy it. The trailing slash on `dev/mock-oauth/` matters too: `descriptor::oauth` joins `authorize`, `token`,
  and `revoke` onto it with `Url::join`, and without the slash they would resolve under `/dev/`. The
  `#[cfg_attr(not(feature = "email"), allow(unused_variables))]` on `settings` becomes
  `not(any(feature = "email", feature = "mock-agent"))`, since the mock now reads it.
- **The test seam stays.** `server/tests/d3_flow.rs:321-324` builds `compose::agent_registry(&settings)` and
  then registers its own `mock_oauth`, pointed at a wiremock `MockOAuthProvider` it scripts. With
  `mock_oauth` compiled in, that second `register` fails ("already registered") and the `unwrap()` panics.
  Fix the test, not the registry: build its registry from `agent_registry`'s agents minus `mock_oauth`
  (`AgentRegistry::iter`, skip that id, `register` the rest), then register the wiremock agent. The other
  tests that inject `mock_oauth` (`server/tests/oauth.rs:88`, `api/tests`, `oauth/tests`) start from
  `AgentRegistry::new()` and are not affected. `start_with_agents` is still how d3_flow serves a scripted
  provider, so it stays; only its doc comment changes (`lib.rs:273-275`: the compiled-in `mock_oauth` now
  exists, and the seam swaps it for a scripted one).
- **Config and vault.** `backend/config/development.toml` gets `[platforms.mock_oauth]` with
  `client_id = "postit-dev"`. The secret goes in `!ref/vault/development/postit.env` as
  `POSTIT__PLATFORMS__MOCK_OAUTH__CLIENT_SECRET=<random>` (Claude edits the extracted file; the maintainer
  re-packs the vault). The router reads the same `[platforms.mock_oauth]` table, so the expected client and the
  agent's client cannot differ.
- **Order, or the development server stops starting.** `client_secret` is required by `mock_oauth`'s config
  schema, and `resolve_tables` (`oauth/src/catalog.rs:115`) refuses to start on a schema violation. Once
  `development.toml` names `[platforms.mock_oauth]`, a `cargo dev` or development Docker start without the
  secret fails with `invalid platform configuration: platforms.mock_oauth.client_secret: required`. So:
  1. Claude adds the secret to the extracted `!ref/vault/development/postit.env`;
  2. the maintainer re-packs the vault (`./vault.sh pack`) and commits `!ref/vault.7z`;
  3. only then does the `development.toml` change land, in the same branch, after step 2;
  4. every other machine runs `./vault.sh unpack` before its next `cargo dev`.
  The final report names step 4. The server tests are not affected: they write their own
  `development.toml` (`d3_flow.rs:87`, `campaign/mod.rs:48`), and `server/tests/agents.rs` reads the real
  one but only builds the registry, which does not resolve platform tables.
- **Docker.** The server calls its own `public_url` for the token exchange. Natively, `postit.local` resolves
  through the hosts file and the server already trusts the dev certificate (it reaches Zitadel at
  `postit.local:44300` the same way). In the development compose stack, check
  that `postit.local:44310` reaches the API from inside the API container (the `postit.local` network alias in
  `docker/docker-compose.development.yml:96-98` belongs to the infra nginx); if it does not, add the alias
  there. The "done when" below runs natively.
- **Doc comments that become false:** `agents/mock/src/lib.rs:13-14` ("It is not registered in a running
  server"), `server/src/lib.rs:273-275` (`start_with_agents` calling `mock_oauth` test-only), and the
  `testkit/oauth_provider.rs` module and struct docs.
- **A re-runnable D4a spec.** `web/e2e/d4a.spec.ts` suffixes every name it creates with a run id
  (`const run = Date.now().toString(36)`): `e2e-shop-${run}`, the import rows `e2e-a-${run}` to `e2e-c-${run}`,
  and the group, and the checkbox and link lookups build the same names. That needs no API token and no
  cleanup of accounts, groups, imports, and grants. The OAuth account the mock names is the same every run, so
  the OAuth step accepts both a new connection and a reconnection of the existing account. Old rows pile up in
  the development database; `./db.ps1 drop` clears them when that matters.

**Steps.**
1. Extract `MockOAuthCore` and rewrap `MockOAuthProvider`; `cargo test -p postit-agent-kit` passes unchanged.
2. Re-export `redirect_uri` and `join_under` from `postit-oauth`; make `server/src/platforms.rs` use them.
3. Add `dev_oauth.rs` and its tests; merge the router with its layers; register `mock_oauth`; fix
   `d3_flow.rs`'s registry; fix the doc comments.
4. Vault secret, then the maintainer's re-pack, then the config entry (the order above).
5. Re-runnable spec.

**Tests.**
- `agent-kit`: core unit tests (code accepted once, PKCE and `redirect_uri` bound, wrong client refused with
  `401 invalid_client`, under `strict_codes` an unissued code and a missing code refused with
  `400 invalid_grant` and a refresh token from before a restart still accepted), and the existing
  `tests/testkit.rs` unchanged.
- `server/tests/dev_oauth.rs`: `authorize` refuses a foreign `redirect_uri` and an unknown `client_id`;
  the page carries the CSP and escapes a `state` holding markup; "Approve" redirects with `code` and the
  same `state`; "Deny" redirects with `access_denied`; the code is accepted once at `token`; a wrong secret
  gets `401`; `revoke` answers `200`; the routes need no bearer token and refuse `X-Postit-Act-As`; an
  oversized body gets `413`. Then one connect through the real account service end to end (start, approve,
  callback, account connected).
- `server/tests/platforms.rs` (or wherever `redirect_uri_keeps_base_path` ends up): the callback URL and
  the provider URL keep a base path, through the one shared function.
- `server/tests/agents.rs`: `registry_has_both_mocks` becomes the three mocks, and `mock_oauth`'s token URL is
  `{public_url}/dev/mock-oauth/token`. A test of "absent without `mock-agent`" is not possible in this
  workspace: the server's self dev-dependency (`server/Cargo.toml:80`) compiles the mock into every server test
  build. The `#[cfg(feature = "mock-agent")]` on the registration and the router, and
  `refuse_mock_in_production`, are what keep it out of production.

**Done when.** `cargo dev` offers "Mock OAuth" after the admin switches it on; the OAuth connect goes through
the approval page and returns to `/accounts` with no `connect_id` in the address; the quality gates pass; and
`e2e/d4a.spec.ts` is ready to run twice in a row on one database. The run itself is a human check (item 1 of
`2026-11-27-d4a-workspace-accounts-verification.md`); update that item's instructions for the run id.

## 3. Smaller findings from the walk

Pulled from the verification files; each is agent work, with a test that fails before the fix.

- **An AI draft that equals the shared post.** When `applyDraft` (`web/src/features/compose/state.ts`, called
  from `AiPanel.tsx:98` and `RandomMode.tsx:75`) applies a result, drop each override field equal to the base
  (and the override when nothing is left), so the account opens as "Use the shared post". Test in
  `state.test.ts`.
- **The import report** (`features/accounts/import/`, keys in `accounts.json`):
  - a committed import still labels connected rows "Ready to connect" (`ok`): show the connected state from
    the row's result;
  - "Connect the 1000 rows read" (`connectRead_other`) does not format the count: format it with the locale
    (`{{count, number}}`) in both `connectRead_one` and `connectRead_other` (`accounts.json:179-180`);
  - an over-long token shows raw `{{name}}` placeholders: pass the interpolation values the message names;
  - "Connect valid rows" (`connectValid`) is enabled when no row is valid: disable it then.
  Tests in the import page's test file, one per case.
- **A post in another workspace.** A link to a post in a workspace the user can act in, opened in a new tab,
  says "That post no longer exists" (`compose.notFound`) instead of offering the switch. Offer the workspace
  switch when the post belongs to a workspace the user has access to, as the in-app links already do. Test in
  `ComposerPage.test.tsx`.
- **The notifications popover** (`features/notifications/NotificationBell.tsx`) hides the newest "Shared access
  changed" behind five older ones: show the newest first. Test in `NotificationBell.test.tsx`.
- **"0 byte of 20 GB used"** on the media page: `formatBytes` (`web/src/lib/format.ts`) uses `Intl`'s `byte`
  unit, whose short form is the same for every count in English. `Intl` has no plural short form for it, and
  `unitDisplay: 'long'` would put "gigabytes" next to the other sizes' "GB". So below one kilobyte, format
  through an i18n plural key in `common.json` (`bytes_one`: `{{count, number}} byte`, `bytes_other`:
  `{{count, number}} bytes`), and keep `Intl`'s short units from a kilobyte up. `formatBytes` takes the `t`
  it needs, or moves into a hook beside `useFormat`. Fix `format.test.ts`, which asserts the wrong text
  (`'0 byte'`, `'1,023 byte'`) today: `0 bytes`, `1 byte`, `1,023 bytes`, and the existing `1.5 kB`,
  `5 MB`, `3 GB` unchanged.

**Done when.** Each case above has a test that fails before its fix and passes after, and the web gates pass.

## Not in this plan (waiting for the maintainer)

Rechecking "Try again" and "Resolve unknown" with live publishes to Mock accounts needs the maintainer's
explicit go-ahead for each live publish (every live publish is confirmed by a person). It is a human check
and is recorded in the D4b verification file, not here.

## Execution notes (2026-12-01)

All three tasks are done on `feat/breadcrumbs-mock-oauth`. Where the code differs from the text above:

- **Task 1.** `renderApp` (the test harness) now runs its tree on a data router, as the app does, because `Shell`
  reads `useMatches()`. The helper test for the post's first line is `features/compose/postHeadline.test.ts`.
  A trail item that names `to` on its last position renders as a link: it is the parent standing in when the page
  has no name (the account is gone), so the trail still leads somewhere.
- **Task 2.** `MockOAuthCore::token` answers `Err((u16, Value))`, not an `http::StatusCode`: `agent-kit` has no `http`
  dependency. `server/tests/deletion.rs` also loads the real `development.toml` and needed the client secret in its
  variables, which the plan did not list. Waiting for the maintainer: pack the vault (`./vault.sh pack`) and commit
  `!ref/vault.7z` before this branch merges, because the last commit adds `[platforms.mock_oauth]` to
  `development.toml` and a server started without the secret refuses to start. The docker alias for
  `postit.local:44310` inside the API container is written but was not run here.
- **Task 3.** The post-in-another-workspace fix looks the post up in the user's other workspaces after a 404 (a
  request may now name its workspace itself; `''` is the own one). The popover sorts the fetched list newest first on
  the client; the server already orders by `created_at DESC`, so the reported hiding was not reproduced, and the
  sort is a guard. The import report fills a violation message from the platform's own schema (name, limits).
- Also fixed because it blocked `pnpm lint`: the state-in-effect error in `PublishDialog.tsx`.
