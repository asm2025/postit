# G0 Public pages and developer-app checklist Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Serve operator-configured Markdown legal pages at `/legal/privacy`, `/legal/terms`, and `/legal/data-deletion` with localized chrome and client discovery, link them from the web footer and mobile settings/sign-in screens, ship editable legal templates in `docs/legal/`, and write the platform developer-app checklist in `docs/developer-apps.md`.

**Architecture:** `postit-api` compiles and sanitizes configured Markdown files once at API startup (`pulldown-cmark` + `ammonia`) into `LegalPages`, serves them outside `/api` through Askama templates and `postit-i18n` chrome, and exposes enabled flags on `GET /api/v1/auth/config` (`AuthConfigDto.legal`, optional in the schema so a newer client still accepts an older server). `postit-server` loads `LegalPages` only for API roles and reserves `/legal` in `web.rs` so the SPA fallback never captures it. Both web and mobile clients read the flags from `auth/config` (zero extra network requests) and render links only for configured pages.

**Tech Stack:** Rust 2024 (`axum`, `askama`, `pulldown-cmark`, `ammonia`, `utoipa`, `postit-i18n`), React + TypeScript + Vitest (`web/`), Flutter 3.50.1 + Riverpod 3 + `url_launcher` (`mobile/`).

**Spec:** `docs/specs/2027-01-02-g0-public-pages-developer-apps-design.md` (read with `docs/contracts/03. publishing roadmap.md` Phase G0 and `docs/design/system/README.md` + `docs/design/system/tokens.css`).

**Work branch:** `feat/g0-public-pages-developer-apps`. Every subagent dispatch that edits code must name and use this work branch.

## Global Constraints

- US English in code, copy, templates, docs, and commits. Product name is always lowercase `postit`; address users as "you", never "we"; no emoji in UI or templates.
- No `unwrap()`, `expect()`, `panic!()`, or `unsafe` in Rust code (`[workspace.lints]`).
- New Rust dependencies must pass `cargo deny check` against `backend/deny.toml` (MIT/Apache-2.0, no wildcards, no unknown sources).
- Run Rust checks from `backend/`:
  - `cargo fmt --check`
  - `cargo clippy --workspace --all-targets --all-features -- -D warnings`
  - `cargo check --workspace --all-targets`
  - `cargo test -p <crate> ...` per task; full `cargo test --workspace` once in "Finishing the branch".
- Run `cargo xtask openapi` from `backend/` after changing `AuthConfigDto`, and verify with `cargo xtask openapi --check`. Never edit `web/src/api/schema.d.ts` or `mobile/lib/api/` by hand.
- Run web checks from `web/`: `pnpm typecheck`, `pnpm lint`, `pnpm format:check`, `pnpm test`, `pnpm build` (targeted `pnpm vitest run <file>` per task).
- Run Flutter checks from `mobile/`: `flutter gen-l10n` after editing `app_en.arb`, `dart format --output=none --set-exit-if-changed lib/ test/`, `flutter analyze`, `flutter test <paths>` per task (full suite in "Finishing the branch").
- Visual tokens must follow `docs/design/system/tokens.css`: light `ground` `#f8fafc`, `surface` `#ffffff`, `line` `#e2e8f0`, `ink` `#1f1e24`, `ink-body` `#334155`, `ink-muted` `#64748b`, `accent-strong` `#c2457f`; dark `ground` `#17161b`, `surface` `#1f1e24`, `line` `#34333b`, `ink` `#f8fafc`, `ink-body` `#d5dae3`, `ink-muted` `#a3a9b6`, `accent-strong` `#f6b8d5`. Touch targets >= 48px on mobile; logical CSS/Flutter properties for LTR and RTL.
- No platform ID literal in `mobile/lib/` outside tests (`mobile/test/ui/no_platform_ids_test.dart` must stay green).
- No deferred entries from `docs/plans/*-deferred.md` trigger on G0.

## Review Focus

1. **Markdown XSS, unsafe links, and oversized files:** raw `<script>`, `<iframe>`, `<img onerror=...>`, `<style>`, `<form>`, `javascript:` links, and `data:` links inside operator Markdown are stripped by `ammonia`, `style` survives only as `text-align` on table cells, links gain `rel="noopener noreferrer"`, and files over `512 * 1024` bytes (or missing / invalid UTF-8) fail API startup fast without unbounded allocation. (Task 1)
2. **Unconfigured vs configured pages and caching:** unconfigured slugs return `404` with `Cache-Control: no-store` and localized chrome; configured slugs return `200` with `Cache-Control: public, max-age=300`, `Vary: Accept-Language`, strong `ETag`, no `noindex` meta tag, strict CSP, and `304 Not Modified` on matching `If-None-Match`; `X-Postit-Act-As` is rejected with `403 owner_only`. (Task 1)
3. **Worker isolation and shared-port routing:** `worker` processes never fail startup when `[legal]` paths point to files absent from the worker container; shared-port deployments route `/legal/*` to the API router and standalone web listeners return `404` (never `index.html`) for `/legal/*`. The qa and production Compose files pass the paths and mount the files into `postit-api` only. (Task 2)
4. **Zero broken links & subpath server URLs:** when all legal flags are `false`, neither web (`Shell`, `LoginPage`) nor mobile (`ProfileScreen`, `SignInScreen`) renders a legal footer/section; when a subset is enabled, only enabled pages appear in Privacy -> Terms -> Data deletion order; mobile's `legalUri` preserves any base path on `activeServerUrlProvider` rather than stripping it with leading-slash `Uri.resolve`. (Tasks 3, 4)
5. **Version skew & startup retry:** a server that omits `legal` is read as "no legal pages" by web and mobile, so sign-in, the server picker probe, and background polling keep working; Retry and "Sign in again" on the mobile error screen refetch a failed `auth/config`. (Tasks 1, 3, 4)
6. **Test isolation & RTL layout:** extracting `authConfigProvider` in mobile never breaks existing widget tests (`pumpApp` overrides it by default) and makes only one `GET /api/v1/auth/config` request per server; web and mobile legal components render cleanly in both LTR and RTL. (Tasks 3, 4)

## File Structure

| Area | Files |
|---|---|
| Config & i18n | `backend/Cargo.toml`, `backend/Cargo.lock`, `backend/crates/config/src/settings_publishing.rs`, `backend/crates/i18n/locales/en-US/public.ftl` |
| Legal renderer & routes | `backend/crates/api/Cargo.toml`, `backend/crates/api/src/{legal.rs,dto.rs,openapi.rs,state.rs,router.rs,testkit.rs,lib.rs}`, `backend/crates/api/src/routes/{mod.rs,auth.rs,legal.rs}`, `backend/crates/api/templates/{legal_page.html,legal_not_found.html}`, `backend/crates/api/tests/legal.rs`, `backend/openapi.json`, `web/src/api/schema.d.ts`, `mobile/lib/api/` |
| Server, templates & Compose | `backend/crates/server/src/{lib.rs,web.rs}`, `backend/crates/server/tests/{web.rs,smoke.rs}`, `backend/config/development.toml`, `docker/docker-compose.{development,qa,production}.yml`, `docker/.env.example`, `docs/legal/{privacy,terms,data-deletion}.md` |
| Web UI | `web/src/config/{runtime.ts,runtime.test.ts}`, `web/src/i18n/en-US/common.json`, `web/src/components/{LegalLinks.tsx,LegalLinks.test.tsx,Shell.tsx,Shell.test.tsx}`, `web/src/features/me/{LoginPage.tsx,LoginPage.test.tsx}`, `web/src/test/render.tsx`, `web/src/App.test.tsx`, `web/src/auth/userManager.test.ts` |
| Mobile UI | `mobile/lib/state/providers.dart`, `mobile/lib/ui/widgets/legal_links.dart`, `mobile/lib/ui/screens/{profile_screen.dart,sign_in_screen.dart,status_screens.dart}`, `mobile/lib/l10n/app_en.arb`, `mobile/lib/l10n/gen/*`, `mobile/test/helpers/harness.dart`, `mobile/test/api/generated_contract_test.dart`, `mobile/test/ui/widgets/legal_links_test.dart`, `mobile/test/ui/screens/{profile_screen_test.dart,sign_in_screen_test.dart,status_screens_test.dart}` |
| Docs & checklists | `docs/developer-apps.md`, `docs/configuration.md`, `docs/deployment.md`, `deploy/env/{qa,production}.env.example`, `docs/plans/2027-01-02-g0-public-pages-developer-apps-verification.md`, `docs/plans/2027-01-02-g0-public-pages-developer-apps-verification-deferred.md`, `AGENTS.md`, `docs/contracts/03. publishing roadmap.md` |

---

### Task 1: Config normalization, Markdown legal renderer, `/legal/*` routes, `AuthConfigDto.legal`, and contract regeneration

**Files:**
- Modify: `backend/Cargo.toml`, `backend/crates/config/src/settings_publishing.rs`, `backend/crates/i18n/locales/en-US/public.ftl`, `backend/crates/api/Cargo.toml`, `backend/crates/api/src/{lib.rs,dto.rs,openapi.rs,state.rs,router.rs,testkit.rs}`, `backend/crates/api/src/routes/{mod.rs,auth.rs}`
- Create: `backend/crates/api/src/legal.rs`, `backend/crates/api/src/routes/legal.rs`, `backend/crates/api/templates/legal_page.html`, `backend/crates/api/templates/legal_not_found.html`, `backend/crates/api/tests/legal.rs`
- Regenerate: `backend/openapi.json`, `web/src/api/schema.d.ts`, `mobile/lib/api/`

**Interfaces:**
- Produces in `postit-config` (`settings_publishing.rs`):
  - `LegalSettings` fields (`privacy_path`, `terms_path`, `data_deletion_path`) deserialize blank strings (`""`, `"   "`) as `None` via `blank_path_as_none`.
- Produces in `postit-api` (`legal.rs`, re-exported from `lib.rs`):
  - `pub const MAX_LEGAL_MARKDOWN_BYTES: usize = 512 * 1024;`
  - `pub enum LegalKind { Privacy, Terms, DataDeletion }` with `pub const ALL: [Self; 3]`, `pub const fn slug(self) -> &'static str` (`"privacy"`, `"terms"`, `"data-deletion"`), `pub const fn path(self) -> &'static str` (`"/legal/privacy"`, `"/legal/terms"`, `"/legal/data-deletion"`), `pub const fn title_key(self) -> &'static str` (`"legal-privacy-title"`, `"legal-terms-title"`, `"legal-data-deletion-title"`), `pub const fn config_key(self) -> &'static str` (`"legal.privacy_path"`, `"legal.terms_path"`, `"legal.data_deletion_path"`).
  - `pub struct LegalPages` with:
    - `pub fn empty() -> Self`
    - `pub fn load(settings: &postit_config::LegalSettings) -> Result<Self, LegalLoadError>` (bounded read of `MAX_LEGAL_MARKDOWN_BYTES + 1` bytes per configured path, UTF-8 check, `pulldown-cmark` compile with `Options::ENABLE_TABLES | Options::ENABLE_STRIKETHROUGH`, `ammonia` sanitization)
    - `pub fn from_markdown(privacy: Option<&str>, terms: Option<&str>, data_deletion: Option<&str>) -> Result<Self, LegalLoadError>` (for unit tests and `testkit`)
    - `pub fn html(&self, kind: LegalKind) -> Option<&str>`
    - `pub fn availability(&self) -> LegalPagesDto`
- Produces in `postit-api` (`dto.rs`, `state.rs`, `routes/legal.rs`):
  - `pub struct LegalPagesDto { pub privacy: bool, pub terms: bool, pub data_deletion: bool }` (registered in `ApiDoc` components)
  - `AuthConfigDto.legal: Option<LegalPagesDto>`, always `Some` in this server's answers. It is `Option` so the schema leaves it out of `required`: the generated Dart `fromJson` throws on a missing required key, which would stop a newer app from signing in to an older server. Doc comment: "Which legal pages this deployment publishes; absent on servers older than this field, which publish none."
  - `AppState.legal: Arc<LegalPages>`
  - `pub fn legal_router(settings: &ApiSettings) -> Router<AppState>` merged into `api_router`'s `public_group`, with `reject_act_as` and `with_limits` inside and wrapped in `api_headers` like the other public routers. `api_headers` sets `Cache-Control: no-store` only when the handler set none, so `200`/`304` keep `public, max-age=300` and error responses (`403`, `408`) get `no-store`
  - `TestApp::start_with_legal(pool: PgPool, legal: LegalPages) -> Self` in `testkit.rs` (default `TestApp::start` uses `LegalPages::empty()`).
- Regenerated contract in `backend/openapi.json`, `web/src/api/schema.d.ts`, and `mobile/lib/api/`. It belongs to this task because `committed_spec_is_current` (`backend/crates/api/tests/openapi.rs`) fails on any commit that changes a DTO without it.

- [ ] **Step 1: Add `pulldown-cmark` to workspace and `postit-api` dependencies**

In `backend/Cargo.toml` under `[workspace.dependencies]`:
`pulldown-cmark = { version = "0.13", default-features = false, features = ["html"] }`
In `backend/crates/api/Cargo.toml` under `[dependencies]`:
add `ammonia.workspace = true` and `pulldown-cmark.workspace = true`.

- [ ] **Step 2: Write failing config tests for blank `[legal]` paths**

In `backend/crates/config/src/settings_publishing.rs` (unit test module), add tests asserting that `POSTIT__LEGAL__PRIVACY_PATH=""` and whitespace-only strings deserialize `LegalSettings.privacy_path` as `None`, while a non-empty path deserializes as `Some(PathBuf)`.

- [ ] **Step 3: Implement `blank_path_as_none` in `backend/crates/config/src/settings_publishing.rs` and run config tests**

Update doc comments on `LegalSettings` to remove "Reserved: validated at load, not yet read." Apply `#[serde(default, deserialize_with = "blank_path_as_none")]` to all three fields.
Run from `backend/`: `cargo test -p postit-config legal`
Expected: PASS.

- [ ] **Step 4: Add localized chrome keys to `backend/crates/i18n/locales/en-US/public.ftl`**

Add:
```ftl
## Public legal pages

legal-privacy-title = Privacy policy
legal-terms-title = Terms of service
legal-data-deletion-title = Data deletion
legal-nav-label = Legal pages
legal-not-found-title = Page not available
legal-not-found-body = This deployment has not published this legal page.
```

- [ ] **Step 5: Write failing integration and unit tests in `backend/crates/api/tests/legal.rs`**

Cover:
1. `unconfigured_legal_pages_return_404_and_false_in_auth_config`: with `LegalPages::empty()`, `GET /legal/privacy`, `/legal/terms`, `/legal/data-deletion` each return `404`, `text/html; charset=utf-8`, `Cache-Control: no-store`, `Vary: Accept-Language`, strict CSP, `X-Frame-Options: DENY`, `Referrer-Policy: no-referrer`, and `Page not available`; `GET /api/v1/auth/config` returns `legal: { privacy: false, terms: false, data_deletion: false }`.
2. `configured_pages_render_markdown_strip_xss_and_expose_nav`: with privacy + terms configured (data deletion unset) containing headings, a table with a right-aligned column, `<td style="text-align: center; position: fixed">`, links, `<script>alert(1)</script>`, `<iframe src="https://evil.example">`, `<img src=x onerror=alert(1)>`, `<a href="javascript:alert(1)">bad</a>`, and `<a href="https://example.com">good</a>`:
   - `GET /legal/privacy` returns `200`, `text/html; charset=utf-8`, `Cache-Control: public, max-age=300`, `Vary: Accept-Language`, an `ETag`, strict CSP, `X-Frame-Options: DENY`, `Referrer-Policy: no-referrer`, no `noindex` meta tag, rendered `<table>` whose cells keep `text-align` (compare without depending on whitespace) and no `position`, exactly one `<h1>` (the localized title), sanitized prose, no `<script`, `<iframe`, `<img`, `onerror`, or `javascript:`, `rel="noopener noreferrer"` on the safe link, sibling nav link to `/legal/terms` and `aria-current="page"` on `/legal/privacy`, and NO link to `/legal/data-deletion`.
   - `GET /legal/data-deletion` returns `404`.
   - `GET /api/v1/auth/config` returns `legal: { privacy: true, terms: true, data_deletion: false }`.
3. `if_none_match_returns_304_with_etag_and_cache_headers`: second `GET /legal/privacy` sending `If-None-Match` with the first response's `ETag` (and weak `W/...` form) returns `304`, empty body, same `ETag`, `Cache-Control: public, max-age=300`, `Vary: Accept-Language`, and CSP.
4. `act_as_header_is_rejected_on_legal_routes`: `GET /legal/privacy` with `X-Postit-Act-As: <uuid>` returns `403` `owner_only` with `Cache-Control: no-store`.
5. `load_rejects_missing_oversized_and_invalid_utf8_files`: unit tests on `LegalPages::load` verify: missing file fails naming `legal.privacy_path`; file of `MAX_LEGAL_MARKDOWN_BYTES + 1` bytes fails naming the key and limit; invalid UTF-8 file fails naming the key; valid file at exact `MAX_LEGAL_MARKDOWN_BYTES` succeeds.
6. `auth_config_schema_keeps_legal_optional`: in the generated spec, `AuthConfigDto.required` does not contain `legal`.

- [ ] **Step 6: Run the new test file to confirm it fails before implementation**

Run from `backend/`: `cargo test -p postit-api --test legal`
Expected: FAIL (compile error: `legal` module / `TestApp::start_with_legal` not defined).

- [ ] **Step 7: Implement `legal.rs`, Askama templates, `routes/legal.rs`, DTO/OpenAPI, router, and `testkit`**

- `backend/crates/api/src/legal.rs`: implement `LegalKind`, `LegalLoadError`, `LegalPages`, bounded file reader (`File::open` + `.take((MAX_LEGAL_MARKDOWN_BYTES + 1) as u64)`), `pulldown-cmark` compilation (`ENABLE_TABLES | ENABLE_STRIKETHROUGH`), and `ammonia::Builder::default()` sanitization (the default also drops the content of `script` and `style`; override the allowlists with exactly the spec's, and set `generic_attributes` to empty: tags `h1`..`h6`, `p`, `br`, `hr`, `blockquote`, `pre`, `code`, `ul`, `ol`, `li`, `dl`, `dt`, `dd`, `table`, `thead`, `tbody`, `tr`, `th`, `td`, `a`, `em`, `strong`, `del`, `sup`, `sub`, `span`, `div`; attributes `a` -> `href`, `title`, `th`/`td` -> `style`, `ol` -> `start`; `filter_style_properties({"text-align"})`, because `pulldown-cmark` writes column alignment as `style="text-align: …"` and never as `align`; schemes `http`, `https`, `mailto`, `tel`; `link_rel(Some("noopener noreferrer"))`).
- `backend/crates/api/templates/legal_page.html` and `legal_not_found.html`: standalone Askama templates using `tokens.css` colors (light + `@media (prefers-color-scheme: dark)`), `max-width: 720px` card, logical CSS properties (`margin-inline`, `padding-inline`, `border-inline-start`, `text-align: start`), `lang="{{ lang }}" dir="{{ dir }}"`, readable prose/table/code/blockquote styles, and nav bar for configured pages. The page renders the localized title as its only `<h1>`; the Markdown body starts at `##`. Use `{{ body_html|safe }}` ONLY for the already `ammonia`-sanitized HTML.
- `backend/crates/api/src/routes/legal.rs`: handlers `privacy`, `terms`, `data_deletion` delegating to one helper `serve(state, headers, kind)`. Negotiate locale via `postit_i18n::negotiate`. Render template, compute `ETag` via `crate::preconditions::content_etag(html.as_bytes())`, check `crate::preconditions::if_none_match(&headers, &etag)`, and set `LEGAL_CSP`, `X-Frame-Options: DENY`, `Vary: Accept-Language`, and `Cache-Control` (`api_headers` adds `Referrer-Policy: no-referrer` and `nosniff`).
- Wire `LegalPagesDto` in `dto.rs` and `openapi.rs`, `legal: Arc<LegalPages>` in `state.rs`, `auth::config` in `routes/auth.rs`, `legal_router` in `routes/mod.rs` and `router.rs`, `TestApp::start_with_legal` in `testkit.rs`, and re-export `LegalLoadError`, `LegalPages` from `lib.rs`.

- [ ] **Step 8: Regenerate the contract, then run tests and checks for Task 1**

Run from `backend/`:
```sh
cargo xtask openapi
cargo xtask openapi --check
cargo test -p postit-api --test legal --test openapi --test act_as --test hardening
cargo test -p postit-api --lib
cargo test -p postit-i18n
```
Expected: PASS, and `--check` exits 0. In `mobile/lib/api/auth/models/auth_config_dto.dart`, `legal` must be a nullable `LegalPagesDto?` without `required: true`. Then run `flutter test test/api/generated_contract_test.dart test/state/server_switch_test.dart test/data/push/unread_poll_runner_test.dart` from `mobile/`: these fixtures have no `legal` key and must pass unchanged.

- [ ] **Step 9: Commit Task 1**

```sh
git add backend/Cargo.toml backend/Cargo.lock backend/crates/config backend/crates/i18n backend/crates/api backend/openapi.json web/src/api/schema.d.ts mobile/lib/api
git commit -m "feat(api): serve sanitized Markdown legal pages and expose availability"
```

---

### Task 2: Operator templates, server wiring, shared-port routing, dev config, and Compose

**Files:**
- Create: `docs/legal/privacy.md`, `docs/legal/terms.md`, `docs/legal/data-deletion.md`
- Modify: `backend/crates/server/src/lib.rs`, `backend/crates/server/src/web.rs`, `backend/crates/server/tests/web.rs`, `backend/crates/server/tests/smoke.rs`, `backend/config/development.toml`, `docker/docker-compose.development.yml`, `docker/docker-compose.qa.yml`, `docker/docker-compose.production.yml`, `docker/.env.example`

**Interfaces:**
- Consumes: `postit_api::LegalPages::load` from Task 1.
- Produces:
  - `postit_server::web::RESERVED` includes `"/legal"`.
  - `postit_server::prepare` loads `LegalPages` when `role.runs_api()` is true, skips loading when `!role.runs_api()`, and passes `Arc<LegalPages>` into `api_state`.
  - Compose variables for qa and production: `POSTIT_LEGAL_DIR` (host directory), `POSTIT_LEGAL_PRIVACY_PATH`, `POSTIT_LEGAL_TERMS_PATH`, `POSTIT_LEGAL_DATA_DELETION_PATH` (container paths, blank by default, which leaves the page off).

- [ ] **Step 1: Write operator Markdown templates in `docs/legal/`**

Create three concise, honest, editable templates with clear `[OPERATOR NAME]`, `[CONTACT EMAIL]`, `[POSTAL ADDRESS]`, and `[EFFECTIVE DATE]` placeholders and a short top note telling the operator to customize before publishing. Write the note as an HTML comment (`<!-- … -->`): the sanitizer drops comments, so it never reaches the public page. Start headings at `##`, because the page renders the title. Check every statement against the code and contract 01, "User deletion"; a policy that is wrong is worse than one that is short:
- `docs/legal/privacy.md`: what data postit collects (OIDC subject/email/display name, vault-sealed platform tokens/credentials, uploaded media with EXIF/metadata stripped, user-imported contacts/consent/suppressions, optional user-supplied AI provider calls and optional prompt retention, audit logs and IP retention), retention periods matching `backend/config/default.toml` (read notifications 90d, delivery attempts/inbox/direct sends/email events 180d, AI prompts 30d / generation rows 365d, audit 365d / IPs 90d), who receives data (the identity provider that signs users in; the operator's SMTP relay for notification emails and each user's own email sending method for campaigns; the browser or UnifiedPush push service for notifications; the platforms a user connects; the AI provider a user adds; the hosting provider, as a placeholder the operator names), user rights, and contact details.
- `docs/legal/terms.md`: acceptable use aligned with plan 03 product guidelines (real accounts you own/manage, official APIs only, human review before live publishing, email only to consented contacts with unsubscribe/postal address, no spam or unlawful content), availability/as-is self-hosted or hosted operator terms, account suspension/termination, and contact details.
- `docs/legal/data-deletion.md`: how to delete a postit account directly in Profile ("Delete my postit account") and what happens: access is blocked at once, then a background job cancels pending publish jobs, revokes platform tokens where supported, deletes owned data (contacts, suppressions, inbox items, metrics, media, push endpoints, delegations, preferences), pseudonymizes audit entries, and deletes the user last. State the limits too: the sign-in account at the identity provider is not deleted and must be removed there, content already published stays on the platforms, and a post a platform already holds on its own schedule may still go live when the platform does not let postit delete it; how to disconnect a single social account; how email recipients unsubscribe or request deletion; how platform-initiated deauthorization/data-deletion callbacks (e.g. Meta) are handled once such a platform is available; and how to email `[CONTACT EMAIL]` if you cannot sign in.

- [ ] **Step 2: Write failing tests in `backend/crates/server/tests/web.rs` and `backend/crates/server/tests/smoke.rs`**

- In `web.rs`: add `"/legal/privacy"` and `"/legal"` to `reserved_prefixes_never_get_the_spa_fallback` and add a `/legal/privacy` route check in `dispatch_sends_reserved_paths_to_the_api_router`.
- In `smoke.rs`:
  1. `api_refuses_to_start_when_legal_path_is_missing`: `Role::Api` with `legal.privacy_path = "/nonexistent/privacy.md"` returns `Err` naming `legal.privacy_path` before binding/serving.
  2. `worker_starts_when_legal_path_is_missing`: `Role::Worker` with the same missing `legal.privacy_path` starts cleanly and answers `200` on `/ready`.
  3. `api_serves_configured_legal_page_and_reports_auth_config`: `Role::All` with temp legal Markdown files serves `200` on `/legal/privacy` and `legal.privacy == true` on `/api/v1/auth/config`, and when `server.web.enabled = true` on the shared port, `/legal/privacy` serves the legal page rather than `index.html`.

- [ ] **Step 3: Run server tests to confirm they fail**

Run from `backend/`: `cargo test -p postit-server --test web && cargo test -p postit-server --test smoke legal`
Expected: FAIL.

- [ ] **Step 4: Wire `LegalPages` in `postit-server`, add `"/legal"` to `web.rs`, and configure dev**

- `backend/crates/server/src/web.rs`: add `"/legal"` to `RESERVED` (`[&str; 7]`).
- `backend/crates/server/src/lib.rs`: add `legal: Option<Arc<postit_api::LegalPages>>` to `Prepared`, populate it in `prepare` only when `role.runs_api()` via `postit_api::LegalPages::load(&settings.legal).context("loading legal pages")?`, and pass into `api_state` -> `AppState.legal`.
- `backend/config/development.toml`: add:
  ```toml
  [legal]
  privacy_path = "../docs/legal/privacy.md"
  terms_path = "../docs/legal/terms.md"
  data_deletion_path = "../docs/legal/data-deletion.md"
  ```
- `docker/docker-compose.development.yml`: under `postit-server`, mount `- "../docs/legal:/srv/legal:ro"` in `volumes` and set `POSTIT__LEGAL__PRIVACY_PATH: /srv/legal/privacy.md`, `POSTIT__LEGAL__TERMS_PATH: /srv/legal/terms.md`, `POSTIT__LEGAL__DATA_DELETION_PATH: /srv/legal/data-deletion.md` in `environment`.
- `docker/docker-compose.qa.yml` and `docker/docker-compose.production.yml`: on `postit-api` only (not the shared anchors, so the worker gets neither), add to `environment`:
  ```yaml
  # Blank leaves the page off. Paths are inside the container, under the mount below.
  POSTIT__LEGAL__PRIVACY_PATH: "${POSTIT_LEGAL_PRIVACY_PATH:-}"
  POSTIT__LEGAL__TERMS_PATH: "${POSTIT_LEGAL_TERMS_PATH:-}"
  POSTIT__LEGAL__DATA_DELETION_PATH: "${POSTIT_LEGAL_DATA_DELETION_PATH:-}"
  ```
  and a `volumes` list. A service's own list replaces the anchor's, so repeat the media volume:
  ```yaml
  volumes:
      - "postit-media:/var/lib/postit/media"
      - "${POSTIT_LEGAL_DIR:-../docs/legal}:/srv/legal:ro"
  ```
- `docker/.env.example`: add the four variables, commented out, for qa and production: `POSTIT_LEGAL_DIR=/srv/postit/legal` (a host directory holding the operator's edited copies, kept outside the checkout so an upgrade never overwrites them) and the three container paths `/srv/legal/{privacy,terms,data-deletion}.md`.

- [ ] **Step 5: Run server tests and check the Compose files**

Run from `backend/`:
```sh
cargo test -p postit-server --test web
cargo test -p postit-server --test smoke legal
```
Run from the repository root: `./compose.sh config development`, `./compose.sh config qa`, and `./compose.sh config production` (with throwaway values for production's required variables set in the shell, not in `docker/.env`).
Expected: all tests PASS. In the qa and production output, `postit-api` has both volumes and the three `POSTIT__LEGAL__*` keys, and `postit-worker` has only the media volume and none of the keys.

- [ ] **Step 6: Commit Task 2**

```sh
git add docs/legal backend/crates/server backend/config/development.toml docker/docker-compose.development.yml docker/docker-compose.qa.yml docker/docker-compose.production.yml docker/.env.example
git commit -m "feat(server): wire legal pages at startup and in Compose, and add templates"
```

---

### Task 3: Web legal footer on Shell and LoginPage

**Files:**
- Modify: `web/src/config/runtime.ts`, `web/src/config/runtime.test.ts`, `web/src/i18n/en-US/common.json`, `web/src/components/Shell.tsx`, `web/src/components/Shell.test.tsx`, `web/src/features/me/LoginPage.tsx`, `web/src/features/me/LoginPage.test.tsx`, `web/src/test/render.tsx`, `web/src/App.test.tsx`, `web/src/auth/userManager.test.ts`
- Create: `web/src/components/LegalLinks.tsx`, `web/src/components/LegalLinks.test.tsx`

**Interfaces:**
- Consumes: optional `AuthConfigDto.legal` from `web/src/api/schema.d.ts` (Task 1).
- Produces:
  - `export interface LegalPages { privacy: boolean; terms: boolean; data_deletion: boolean }` in `web/src/config/runtime.ts`
  - `export const NO_LEGAL_PAGES: LegalPages` (all `false`) and `AuthConfig.legal: LegalPages` in `web/src/config/runtime.ts`. `legal` is required here: `loadAuthConfig` fills it in.
  - `export function LegalLinks({ className }: { className?: string })` in `web/src/components/LegalLinks.tsx`
  - `RenderOptions.legal?: Partial<LegalPages>` in `web/src/test/render.tsx` (defaults to all `false`).

- [ ] **Step 1: Write failing tests for runtime config parsing and `LegalLinks` rendering**

- In `web/src/config/runtime.test.ts`: test `loadAuthConfig` parses `legal: { privacy: true, terms: false, data_deletion: true }` and defaults a missing or `null` `legal` (older server) to `{ privacy: false, terms: false, data_deletion: false }`.
- Create `web/src/components/LegalLinks.test.tsx`:
  - Renders nothing when all three flags are `false`.
  - Renders only enabled links in order (`Privacy policy`, `Terms of service`, `Data deletion`) inside a `<footer>` and `<nav aria-label="Legal">`.
  - Each link points to `${API}/legal/<slug>` with `target="_blank"` and `rel="noopener noreferrer"`.
  - Renders cleanly under `dir="rtl"`.
- In `web/src/components/Shell.test.tsx`: add test asserting `Shell` renders the legal footer when `legal` flags are enabled and omits it when all are `false`.
- In `web/src/features/me/LoginPage.test.tsx`: add test asserting `LoginPage` renders enabled legal links and omits the footer when none are enabled.

- [ ] **Step 2: Run targeted Vitest tests to verify they fail**

Run from `web/`: `pnpm vitest run src/config/runtime.test.ts src/components/LegalLinks.test.tsx src/components/Shell.test.tsx src/features/me/LoginPage.test.tsx`
Expected: FAIL.

- [ ] **Step 3: Implement `runtime.ts`, translations, `LegalLinks.tsx`, `Shell.tsx`, `LoginPage.tsx`, and `render.tsx`**

- `web/src/config/runtime.ts`: add `LegalPages`, `NO_LEGAL_PAGES`, add `legal: LegalPages` to `AuthConfig`, normalize `body.legal` in `loadAuthConfig` (booleans default to `false`).
- `web/src/i18n/en-US/common.json`: add `"legal": { "navLabel": "Legal", "privacy": "Privacy policy", "terms": "Terms of service", "dataDeletion": "Data deletion" }`.
- `web/src/components/LegalLinks.tsx`: read `useConfig()`; build enabled items in fixed order (`privacy` -> `/legal/privacy`, `terms` -> `/legal/terms`, `data_deletion` -> `/legal/data-deletion`); return `null` if empty; render `<footer className={...}><nav aria-label={t('legal.navLabel')} className="flex flex-wrap items-center gap-x-4 gap-y-1 text-xs text-muted-foreground">...` with `<a href={`${runtime.API_BASE_URL}/legal/${slug}`} target="_blank" rel="noopener noreferrer" className="inline-flex min-h-8 items-center underline-offset-4 hover:text-foreground hover:underline focus-visible:rounded-xs focus-visible:outline-none focus-visible:ring-2 focus-visible:ring-ring focus-visible:ring-offset-2">`.
- `web/src/components/Shell.tsx`: mount `<LegalLinks className="mt-auto border-t border-line-soft pt-6" />` inside the `<div className="mx-auto flex w-full max-w-[1120px] flex-1 flex-col">` right after `<Outlet key={workspaceKey} />`.
- `web/src/features/me/LoginPage.tsx`: mount `<LegalLinks className="mt-4 flex justify-center" />` below `<LanguageSwitch />`.
- `web/src/test/render.tsx`: add optional `legal?: Partial<LegalPages>` to `RenderOptions` and merge with `NO_LEGAL_PAGES` in `ConfigContext.Provider`.
- `web/src/App.test.tsx` and `web/src/auth/userManager.test.ts`: add `legal: NO_LEGAL_PAGES` to their `AuthConfig` literals, or `pnpm typecheck` fails.

- [ ] **Step 4: Run web tests, typecheck, lint, and the format check**

Run from `web/`:
```sh
pnpm vitest run src/config/runtime.test.ts src/components/LegalLinks.test.tsx src/components/Shell.test.tsx src/features/me/LoginPage.test.tsx src/App.test.tsx src/auth/userManager.test.ts
pnpm typecheck
pnpm lint
pnpm format:check
```
Expected: PASS.

- [ ] **Step 5: Commit Task 3**

```sh
git add web/src
git commit -m "feat(web): link configured legal pages in shell footer and sign-in page"
```

---

### Task 4: Mobile legal links on ProfileScreen and SignInScreen

**Files:**
- Modify: `mobile/lib/state/providers.dart`, `mobile/lib/ui/screens/profile_screen.dart`, `mobile/lib/ui/screens/sign_in_screen.dart`, `mobile/lib/ui/screens/status_screens.dart`, `mobile/lib/l10n/app_en.arb`, `mobile/lib/l10n/gen/*`, `mobile/test/helpers/harness.dart`, `mobile/test/api/generated_contract_test.dart`, `mobile/test/ui/screens/profile_screen_test.dart`, `mobile/test/ui/screens/sign_in_screen_test.dart`, `mobile/test/ui/screens/status_screens_test.dart`
- Create: `mobile/lib/ui/widgets/legal_links.dart`, `mobile/test/ui/widgets/legal_links_test.dart`

**Interfaces:**
- Consumes: generated `AuthConfigDto.legal` (`LegalPagesDto?`, null from an older server and read as no pages) from `mobile/lib/api/` (Task 1).
- Produces:
  - `final authConfigProvider = FutureProvider<AuthConfigDto>(...)` in `mobile/lib/state/providers.dart` (`sessionManagerProvider` awaits `ref.watch(authConfigProvider.future)`). It caches a failed fetch, and `main.dart` turns Riverpod's automatic retry off, so every place that restarts startup must invalidate it together with `sessionManagerProvider`.
  - `final launchExternalUrlProvider = Provider<Future<bool> Function(Uri)>((ref) => (uri) => launchUrl(uri, mode: LaunchMode.externalApplication));` in `mobile/lib/state/providers.dart`.
  - `Uri legalUri(Uri serverUrl, String slug)` in `mobile/lib/ui/widgets/legal_links.dart`: appends `['legal', slug]` to non-empty `serverUrl.pathSegments` (preserving any deployment base path, clearing query/fragment).
  - `class LegalSettingsCard extends ConsumerWidget` and `class LegalLinksRow extends ConsumerWidget` in `mobile/lib/ui/widgets/legal_links.dart`.
  - `pumpApp` in `mobile/test/helpers/harness.dart` overrides `authConfigProvider` by default (with optional `LegalPagesDto? legal` and `Future<bool> Function(Uri)? launchExternalUrl` parameters).

- [ ] **Step 1: Add ARB keys and run `flutter gen-l10n`**

Add to `mobile/lib/l10n/app_en.arb`:
- `"legal_section_title": "Legal"`
- `"legal_privacy": "Privacy policy"`
- `"legal_terms": "Terms of service"`
- `"legal_data_deletion": "Data deletion"`

Run from `mobile/`: `flutter gen-l10n`

- [ ] **Step 2: Write failing mobile unit and widget tests**

- Create `mobile/test/ui/widgets/legal_links_test.dart`:
  - `legalUri` handles root server URL (`https://api.postit.com` -> `https://api.postit.com/legal/privacy`), trailing slash (`https://api.postit.com/` -> `https://api.postit.com/legal/terms`), and subpath server URL (`https://host.example/postit` -> `https://host.example/postit/legal/data-deletion`).
  - `LegalSettingsCard` renders nothing when all legal flags are `false`; renders enabled rows in order and calls `launchExternalUrlProvider` with the exact URI on tap; works in both `TextDirection.ltr` and `TextDirection.rtl`.
  - `LegalLinksRow` renders nothing when all flags are `false`; renders enabled buttons in order and launches exact URIs on tap.
  - Both render nothing when `AuthConfigDto.legal` is `null`.
- In `mobile/test/api/generated_contract_test.dart`: assert the existing `AuthConfigDto.fromJson` fixture, which has no `legal` key, parses with `legal == null`, and that a fixture with `legal` parses its flags.
- In `mobile/test/ui/screens/status_screens_test.dart`: with the real `sessionManagerProvider` and an `authConfigProvider` override that throws `ApiError(0, 'network')` on the first call and answers on the second, tapping "Retry" refetches it (two calls) and reaches the sign-in screen. Add the same test for "Sign in again" with `AuthUnavailable`. Keep the existing tests that override `sessionManagerProvider` itself.
- In `mobile/test/ui/screens/profile_screen_test.dart`: test `ProfileScreen` shows enabled legal links (and launches the tapped URI) and hides the legal card when none are configured.
- In `mobile/test/ui/screens/sign_in_screen_test.dart`: test `SignInScreen` shows enabled legal links (and launches the tapped URI) and hides them when none are configured.

- [ ] **Step 3: Run targeted Flutter tests to confirm they fail**

Run from `mobile/`: `flutter test test/ui/widgets/legal_links_test.dart test/ui/screens/profile_screen_test.dart test/ui/screens/sign_in_screen_test.dart test/ui/screens/status_screens_test.dart`
Expected: FAIL.

- [ ] **Step 4: Implement `providers.dart`, `legal_links.dart`, `profile_screen.dart`, `sign_in_screen.dart`, `status_screens.dart`, and `harness.dart`**

- `mobile/lib/state/providers.dart`: extract `authConfigProvider = FutureProvider<AuthConfigDto>` using `_publicDioProvider`; update `sessionManagerProvider` to `final auth = await ref.watch(authConfigProvider.future);`; add `launchExternalUrlProvider`.
- `mobile/lib/ui/widgets/legal_links.dart`: implement `legalUri`, `LegalSettingsCard` (section label `LabelText(l.legal_section_title)` + `Card` of `ListTile`s with `LucideIcons.externalLink` trailing icon and `ValueKey('legal-$slug')`), and `LegalLinksRow` (centered `Wrap` of `TextButton`s with `ValueKey('sign-in-legal-$slug')`, min touch target 48px). Both watch `authConfigProvider` and `activeServerUrlProvider` and return `SizedBox.shrink()` while loading/error, when `legal` is `null`, or when no pages are enabled.
- `mobile/lib/ui/screens/profile_screen.dart`: add `const LegalSettingsCard()` after the main settings `Card` in the scrollable `ListView` (and reuse `launchExternalUrlProvider` for `accountUrl` if clean, or leave `accountUrl` untouched to keep diff narrow).
- `mobile/lib/ui/screens/sign_in_screen.dart`: add `const LegalLinksRow()` below the "Change server" button.
- `mobile/lib/ui/screens/status_screens.dart`: in `ErrorScreen`, both the Retry button (when `startup.hasError`) and `_signInAgain` invalidate `authConfigProvider` and then `sessionManagerProvider`.
- `mobile/test/helpers/harness.dart`: add default `authConfigProvider` override in `pumpApp` (`LegalPagesDto(privacy: false, terms: false, dataDeletion: false)`) plus optional `LegalPagesDto? legal` and `Future<bool> Function(Uri)? launchExternalUrl` parameters.

- [ ] **Step 5: Run Flutter formatting, analyzer, and targeted tests**

Run from `mobile/`:
```sh
dart format --output=none --set-exit-if-changed lib/ test/
flutter analyze
flutter test test/ui/widgets/legal_links_test.dart test/ui/screens/profile_screen_test.dart test/ui/screens/sign_in_screen_test.dart test/ui/screens/status_screens_test.dart test/ui/screens/server_picker_test.dart test/state/server_switch_test.dart test/api/generated_contract_test.dart test/ui/l10n_test.dart test/ui/no_platform_ids_test.dart
```
Expected: PASS.

- [ ] **Step 6: Commit Task 4**

```sh
git add mobile/lib mobile/test
git commit -m "feat(mobile): link configured legal pages in profile settings and sign-in"
```

---

### Task 5: Developer-app checklist, operator docs, and verification checklist

**Files:**
- Create: `docs/developer-apps.md`, `docs/plans/2027-01-02-g0-public-pages-developer-apps-verification.md`, `docs/plans/2027-01-02-g0-public-pages-developer-apps-verification-deferred.md`
- Modify: `docs/configuration.md`, `docs/deployment.md`, `deploy/env/qa.env.example`, `deploy/env/production.env.example`, `AGENTS.md`, `docs/contracts/03. publishing roadmap.md`

- [ ] **Step 1: Write `docs/developer-apps.md`**

Open with the order of work: no app is registered before G1, because registration and review need stable public URLs for the legal pages and the OAuth callback; TikTok is the first one after G1. Cover all five reviewed platform providers in exact roadmap order:
1. **TikTok** (Content Posting API + Login Kit; mock-backed demo path before F1; posting UX rules: creator info, no default privacy, interaction toggles, commercial-content & AI disclosures, consent text; private-only while unaudited)
2. **Google (YouTube)** (Google Cloud Console OAuth consent screen & verification; `youtube.upload` vs `youtube.force-ssl` for reschedule/delete/replies; unverified apps upload private; 7-day refresh-token expiry in testing mode; 10,000-unit daily project quota)
3. **Meta (Facebook Pages, Instagram, Threads)** (Meta for Developers App Review + business verification; Facebook Login vs Instagram Login decision noted for F6; Threads API own host; deauthorize and data-deletion callback URLs `{server.public_url}/api/v1/platforms/{id}/events/{deauthorize,data_deletion}` + `/legal/data-deletion`)
4. **X** (X Developer Portal OAuth 2.0 PKCE confidential client; scopes `tweet.read`, `tweet.write`, `users.read`, `offline.access`, `media.write`; paid access tiers and app-level post caps)
5. **LinkedIn** (LinkedIn Developers self-serve Share on LinkedIn vs Community Management API for organization pages; API versioning)

For each platform include:
- Developer portal URL and what to register
- Exact OAuth redirect URI per environment (dev tunnel, `qa`, `production`: `{server.public_url}/api/v1/platforms/{id}/oauth/callback`) and event/webhook URLs where applicable. Link to "Registering a platform developer app" in `docs/deployment.md` for the tunnel setup and the per-provider redirect URI rules instead of copying them, and link back from that section
- Required legal URLs (`{server.public_url}/legal/privacy`, `/legal/terms`, `/legal/data-deletion`)
- Scopes and products (with "verify at F-phase start" note)
- Review checklist (demo video, test account, privacy/terms/data-deletion URLs, business verification)
- Expected review timelines
- Status tracker table at the top/per platform (Environment, Status, App ID location, Notes, Last checked).

- [ ] **Step 2: Update `docs/configuration.md`, `docs/deployment.md`, and `deploy/env/{qa,production}.env.example`**

- `docs/configuration.md`: update `### legal` (no longer reserved; document Markdown format, 512 KiB max, startup check on API role only, optional `404` when unset, dev defaults pointing at `docs/legal/*.md`, the page title coming from postit so headings start at `##`), and add the four `POSTIT_LEGAL_*` variables to the "Production Compose variables" table, as optional.
- `docs/deployment.md`: add a "Legal pages" section explaining, for Compose, copying the `docs/legal/` templates to a directory outside the checkout, editing them, and setting `POSTIT_LEGAL_DIR` and the three `POSTIT_LEGAL_*_PATH` variables in `docker/.env`; for other hosts, mounting the files read-only into the API process (not needed on the worker) and setting `POSTIT__LEGAL__*_PATH`; restarting the API after an edit; ensuring the reverse proxy routes `/legal/*` to the API port (`127.0.0.1:8080`), and checking public reachability before starting platform reviews.
- `deploy/env/qa.env.example` and `deploy/env/production.env.example`: add commented optional `POSTIT__LEGAL__PRIVACY_PATH`, `POSTIT__LEGAL__TERMS_PATH`, and `POSTIT__LEGAL__DATA_DELETION_PATH` entries (these files are for hosts that do not use Compose; Task 2 covers Compose).

- [ ] **Step 3: Write the two verification files**

Each entry states the item, why an agent cannot do it, and its trigger.

`docs/plans/2027-01-02-g0-public-pages-developer-apps-verification.md`, checks that can run on the dev stack once the branch is done:
1. Dev stack serves `/legal/privacy`, `/legal/terms`, `/legal/data-deletion` over `https://postit.local:44310/legal/*` with readable light and dark mode rendering, sibling navigation, and `304` on reload.
2. Web app (`https://postit.local:44315`) shows the quiet legal footer on both the sign-in screen and inside the signed-in shell, opening each page in a new tab.
3. Mobile dev build shows Legal links on Profile and Sign-in screens and opens them in Chrome/system browser.

`docs/plans/2027-01-02-g0-public-pages-developer-apps-verification-deferred.md`, checks that wait for G1 and block no merge:
1. The operator edits copies of `docs/legal/{privacy,terms,data-deletion}.md`, fills every placeholder, and has the text checked for their jurisdiction. Trigger: G1, before the deployment is public.
2. All three pages answer `200` on the public URL, signed out, from a network outside the host. Trigger: G1, once the domain serves HTTPS.
3. The operator registers the TikTok developer app with `docs/developer-apps.md`, requests the audit, and records the status there. Trigger: G1, right after check 2.

- [ ] **Step 4: Update `AGENTS.md` and `docs/contracts/03. publishing roadmap.md`**

- `AGENTS.md`: append G0 to "Built so far".
- `docs/contracts/03. publishing roadmap.md`: add `**As built (G0).**` under Phase G0 summarizing the design spec, plan, optional startup-compiled Markdown loader, `AuthConfigDto.legal`, `/legal` reservation in `web.rs`, web/mobile links, templates, and checklist, and naming the deferred verification file that carries the public-URL check and the TikTok registration to G1.

- [ ] **Step 5: Commit Task 5**

```sh
git add docs/developer-apps.md docs/configuration.md docs/deployment.md deploy/env docs/plans/2027-01-02-g0-public-pages-developer-apps-verification.md docs/plans/2027-01-02-g0-public-pages-developer-apps-verification-deferred.md AGENTS.md "docs/contracts/03. publishing roadmap.md"
git commit -m "docs(g0): add developer-app checklist, legal deployment docs, and verification plan"
```

---

### Finishing the branch

- [ ] **Step 1: Run all repository quality gates**

From `backend/`:
```sh
cargo fmt --check
cargo clippy --workspace --all-targets --all-features -- -D warnings
cargo check --workspace --all-targets
cargo test --workspace
cargo deny check
cargo xtask openapi --check
```
From `web/`:
```sh
pnpm lint
pnpm typecheck
pnpm format:check
pnpm test
pnpm build
```
From `mobile/`:
```sh
dart format --output=none --set-exit-if-changed lib/ test/
flutter analyze
flutter test
```

- [ ] **Step 2: Review diff against spec, Review Focus, and Global Constraints**

Check `git status` and `git diff --stat stage...HEAD`; ensure no unintended files or secrets are staged, all six Review Focus items are pinned by passing tests, and `backend/openapi.json` / TS / Dart generated outputs are in sync.
