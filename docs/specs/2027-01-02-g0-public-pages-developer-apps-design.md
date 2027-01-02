# G0 Public pages and developer-app checklist: design

Date: 2027-01-02. Source: `docs/contracts/03. publishing roadmap.md`, phase G0. Terms are defined in `CONTEXT.md`. Decisions marked **(user)** were proposed to the user and approved on 2027-01-02. Decisions marked **(call)** are the designer's.

## Intent

G0 adds the two public-facing prerequisites for Release R1's first deployment (G1) and for submitting developer-app reviews (starting with TikTok):

1. Server-rendered public legal pages (`/legal/privacy`, `/legal/terms`, `/legal/data-deletion`) compiled from the operator's Markdown files, styled with the design system, and linked from both clients.
2. Editable operator templates in `docs/legal/` and a per-platform developer-app checklist in `docs/developer-apps.md` so the operator can register the TikTok app and request its audit as soon as G1 gives the deployment a stable public URL **(user)**.

## Goals

- Serve `/legal/privacy`, `/legal/terms`, and `/legal/data-deletion` directly from the API server outside `/api`, without authentication, with strict security headers, ETag caching, and `Accept-Language`-negotiated localized chrome.
- Keep `[legal]` paths optional in every environment so a private self-hosted deployment can leave them unset without failing startup, while failing fast at startup when a configured path is missing, unreadable, invalid UTF-8, or oversized.
- Let both signed-out and signed-in web and mobile clients discover which legal pages are published via `GET /api/v1/auth/config` so clients never render broken links, and keep newer clients working against a server that does not send the field yet.
- Render legal links quietly in the web app's shell footer and sign-in page, and in the mobile app's Profile settings and sign-in screen, opening in a new tab on web and the external browser on mobile.
- Ship honest, editable Markdown templates in `docs/legal/` (wired into development out of the box) and a complete `docs/developer-apps.md` covering TikTok, Google (YouTube), Meta (Facebook, Instagram, Threads), X, and LinkedIn.

## Non-goals

- In-app legal text editor or admin UI for editing Markdown files; operators manage the files alongside deployment config.
- Hot-reloading legal files without restarting the API process.
- Multi-language Markdown files per slug (one Markdown file per slug; page chrome follows `Accept-Language`).
- Hosting legal pages on a separate static site or CDN recipe (G1 handles the deployment's reverse proxy).
- Submitting or automating developer-portal applications (operator-run from `docs/developer-apps.md`, after G1). Registration needs stable public URLs, and free tunnel addresses change on each start.

## Anti-goals

- Serving unsanitized HTML or scripts from operator Markdown files (`<script>`, `<iframe>`, `javascript:`, inline event handlers, external images or frames).
- Broken 404 legal links in the web footer or mobile settings when an operator leaves `[legal]` unset.
- Swallowing `/legal/*` with the React SPA `index.html` fallback when the web app and API share an origin.
- Breaking the `worker` container if an operator shares `POSTIT__LEGAL__*_PATH` environment variables across `api` and `worker` without mounting the legal files into `worker`.
- Putting `<meta name="robots" content="noindex">` on legal pages (platform review crawlers such as Meta and TikTok inspect them).

## Constraints

- Reuse `LegalSettings` (`privacy_path`, `terms_path`, `data_deletion_path`) already defined in `postit-config`, mapping blank strings to `None` so Compose env defaults (`${VAR:-}`) work cleanly.
- Pure-Rust Markdown parsing (`pulldown-cmark`, MIT, no C toolchain) sanitized through the workspace's existing `ammonia` crate.
- Visual design follows `docs/design/system/README.md` and `tokens.css`: `ground` (`#f8fafc`), `surface` (`#ffffff`), `line` (`#e2e8f0`), `ink` (`#1f1e24`), `ink-body` (`#334155`), `ink-muted` (`#64748b`), and `accent-strong` (`#c2457f`) for links (>= 4.5:1 contrast), with dark-mode support via `prefers-color-scheme: dark` and logical CSS properties for RTL.
- All OpenAPI changes are additive, and `AuthConfigDto.legal` is optional in the schema, because the generated Dart client throws on a missing required key; regenerate `backend/openapi.json`, `web/src/api/schema.d.ts`, and `mobile/lib/api/` via `cargo xtask openapi`.
- No deferred items from `docs/plans/*-deferred.md` trigger on G0.

## Approaches

**Loading and rendering legal Markdown.**

| Approach | Trade-off |
|---|---|
| **A. Load, compile, and sanitize at API startup (user)** | Fails fast on a bad path at boot, zero disk I/O per request, immune to path-traversal or per-request CPU spikes. Editing a file requires restarting `api`. |
| B. Read and render from disk on every request | Picks up edits without restart, but hides broken paths until first request and does disk + parse work on every unauthenticated hit. |
| C. Serve raw operator HTML files | No Markdown dependency, but breaks consistent chrome/RTL/theme and risks XSS if an operator pastes unsafe markup. |

**Optional vs required in production.**

| Approach | Trade-off |
|---|---|
| **A. Optional in every environment; `404` when unset, hidden in UI via `auth/config` (user)** | Private self-hosted teams can run without publishing legal docs, while public/reviewed deployments configure all three and get fast startup checks. |
| B. Required outside development | Prevents forgetting legal pages in production, but blocks private self-hosted deployments that do not need public policies. |

**Client discovery of configured legal pages.**

| Approach | Trade-off |
|---|---|
| **A. Add `legal: LegalPagesDto` to `GET /api/v1/auth/config` (user)** | Already fetched before sign-in by both web and mobile; zero extra round trips, works on signed-out screens too, additive contract change. |
| B. Always render all three links in clients | Zero API change, but shows broken 404 links whenever an operator configures only a subset or none. |
| C. Dedicated `GET /api/v1/legal` endpoint | Extra unauthenticated startup request on every load. |

## Design details

### 1. Configuration (`postit-config`)

- `LegalSettings` (`backend/crates/config/src/settings_publishing.rs`) keeps `privacy_path`, `terms_path`, and `data_deletion_path` as `Option<PathBuf>`, adding a `blank_path_as_none` deserializer (mirroring `blank_as_none` in `settings.rs`) so blank env vars deserialize as `None`.
- `backend/config/development.toml` points `[legal]` at `../docs/legal/{privacy,terms,data-deletion}.md`.
- `docker/docker-compose.development.yml` mounts `../docs/legal:/srv/legal:ro` into `postit-server` and sets `POSTIT__LEGAL__*_PATH=/srv/legal/*.md`.
- `docker/docker-compose.{qa,production}.yml` mount `${POSTIT_LEGAL_DIR:-../docs/legal}:/srv/legal:ro` into `postit-api` only and pass `POSTIT__LEGAL__*_PATH` from `POSTIT_LEGAL_*_PATH` in `docker/.env`, blank by default, which leaves the pages off. `docker/.env.example` documents them.

### 2. Server loading, rendering, and routes (`postit-api`, `postit-i18n`, `postit-server`)

- **Startup load (call):** `LegalPages::load(&settings.legal)` runs in `postit-server::prepare` only when `role.runs_api()` is true. Workers skip it. Each configured file is opened and read with a hard cap of `512 * 1024` bytes (`MAX_LEGAL_MARKDOWN_BYTES`); missing files, read errors, non-UTF-8 bytes, or files exceeding 512 KiB fail startup with the config key name (`legal.privacy_path`, `legal.terms_path`, `legal.data_deletion_path`).
- **Markdown + sanitization (call):** `pulldown-cmark` with `ENABLE_TABLES | ENABLE_STRIKETHROUGH` compiles Markdown to HTML, then `ammonia::Builder` strips everything except prose/structural tags (`h1`–`h6`, `p`, `br`, `hr`, `blockquote`, `pre`, `code`, `ul`, `ol`, `li`, `dl`, `dt`, `dd`, `table`, `thead`, `tbody`, `tr`, `th`, `td`, `a`, `em`, `strong`, `del`, `sup`, `sub`, `span`, `div`), allows only `href`/`title` on `a`, `style` on `th`/`td` limited to `text-align` (how `pulldown-cmark` writes column alignment), and `start` on `ol`, restricts URL schemes to `http`, `https`, `mailto`, and `tel` (plus relative URLs), and forces `rel="noopener noreferrer"` on links.
- **Routes:** `GET /legal/privacy`, `GET /legal/terms`, `GET /legal/data-deletion`, mounted on `api_router` outside `/api/v1` under `reject_act_as`, standard `with_limits`, and `api_headers`, like the other public routes, so error responses get `no-store` (inheriting global per-IP rate limiting, request IDs, tracing, `nosniff`, and panic catching).
- **Templates and headers (call):**
  - `legal_page.html` renders the localized title as the page's only `<h1>` (the Markdown starts at `##`), postit wordmark text, sibling navigation across configured legal pages (with `aria-current="page"` on the active one), and the sanitized HTML body inside a centered `720px` card using design-system tokens and `@media (prefers-color-scheme: dark)`. No `<meta name="robots" content="noindex">`.
  - `legal_not_found.html` renders a localized `404` page (`legal-not-found-title`, `legal-not-found-body`) when a slug is not configured.
  - Response headers:
    - `Content-Security-Policy: default-src 'none'; style-src 'unsafe-inline'; frame-ancestors 'none'; base-uri 'none'; form-action 'none'`
    - `Referrer-Policy: no-referrer`
    - `X-Frame-Options: DENY`
    - `Vary: Accept-Language`
    - `200`/`304`: `Cache-Control: public, max-age=300` and strong `ETag` via `preconditions::content_etag` over the rendered HTML; matching `If-None-Match` (`preconditions::if_none_match`) returns `304 Not Modified`.
    - `404`: `Cache-Control: no-store`.
- **Shared-port routing (`web.rs`):** add `"/legal"` to `RESERVED` so shared-origin deployments forward `/legal/*` to the API router and standalone web listeners never serve `index.html` for `/legal/*`.

### 3. Client discovery (`GET /api/v1/auth/config`)

- Add `LegalPagesDto { privacy: bool, terms: bool, data_deletion: bool }` as `AuthConfigDto.legal: Option<LegalPagesDto>`. The server always sends it; clients read a missing value as no pages.
- Regenerate `backend/openapi.json`, `web/src/api/schema.d.ts`, and `mobile/lib/api/` via `cargo xtask openapi`.

### 4. Web and mobile UI

- **Web (`web/`):** `loadAuthConfig` reads `legal` (defaulting absent booleans to `false`). `LegalLinks` renders a quiet `<footer>` with `<nav aria-label="Legal">` listing enabled pages in order (Privacy policy, Terms of service, Data deletion), linking to `${API_BASE_URL}/legal/<slug>` with `target="_blank" rel="noopener noreferrer"`. Mounted at the bottom of `Shell` (pinned via `mt-auto`) and `LoginPage`. Hidden when all three are false.
- **Mobile (`mobile/`):** extract `authConfigProvider` in `providers.dart` so `sessionManagerProvider` and screens share one fetch per server. A failed fetch stays cached, so the error screen's Retry and "Sign in again" invalidate it with `sessionManagerProvider`. Inject `launchExternalUrlProvider` for testing. `legalUri(serverUrl, slug)` appends `['legal', slug]` to `serverUrl.pathSegments` so servers hosted under a subpath work too. `LegalSettingsCard` sits in `ProfileScreen` after the settings card (before the danger zone); `LegalLinksRow` sits in `SignInScreen` below "Change server". Both collapse to `SizedBox.shrink()` when no pages are configured or the server does not report them.

### 5. Operator templates and developer-app checklist

- **`docs/legal/{privacy,terms,data-deletion}.md`:** plain-English editable templates with explicit `[OPERATOR NAME]`, `[CONTACT EMAIL]`, `[POSTAL ADDRESS]`, and `[EFFECTIVE DATE]` placeholders describing postit's actual data handling (OIDC identity, vault-sealed tokens, EXIF-stripped media, consented contacts and suppressions, optional user-supplied AI providers, retention periods matching `default.toml`, who receives data (identity provider, SMTP relay, push services, connected platforms, AI providers, hosting provider), self-service account deletion with its limits (it runs in the background, and the identity provider account, published posts, and some platform-scheduled posts remain), and platform deauthorization/data-deletion callbacks). The note to the operator is an HTML comment, which the sanitizer drops.
- **`docs/developer-apps.md`:** platform-by-platform registration and review checklist ordered **TikTok**, **Google (YouTube)**, **Meta (Facebook Pages, Instagram, Threads)**, **X**, **LinkedIn**, including portals, redirect/event/legal URLs per environment, scopes, review artifacts (including TikTok's mock-backed demo path before F1), expected timelines, and a status tracker table. It links to `docs/deployment.md` for the tunnel setup and the redirect URI rules per provider.
- Update `docs/configuration.md`, `docs/deployment.md`, `deploy/env/{qa,production}.env.example`, `AGENTS.md`, and `docs/contracts/03. publishing roadmap.md`.
- The public-URL check, the operator's final legal text, and the TikTok registration wait for G1 in the plan's `-verification-deferred.md`.

## Left to the builder

- Exact CSS spacing and typography details inside `legal_page.html` within the `tokens.css` values above.
- Exact wording of the prose sections inside `docs/legal/*.md` and `docs/developer-apps.md`, keeping every technical fact aligned with `default.toml`, `docs/deployment.md`, and `docs/contracts/03. publishing roadmap.md`.
