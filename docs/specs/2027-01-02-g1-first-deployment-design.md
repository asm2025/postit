# G1 First deployment (local Linux VM): design

Date: 2027-01-02. Source: `docs/contracts/03. publishing roadmap.md` (phase G1, updated 2027-01-02 for local Linux VM hosting), `docs/contracts/04. infrastructure and tooling.md` (V4 `db migrate`), `docs/plans/2026-10-30-c1-c2-contacts-email-agent-deferred.md`, `docs/plans/2026-12-29-d6c2-contacts-email-deferred.md`, `docs/plans/2027-01-02-g0-public-pages-developer-apps-verification-deferred.md`, and `docs/deferred.md` (the sealed-column test vector). Terms are defined in `CONTEXT.md`. Decisions marked **(user)** were proposed to the user and approved on 2027-01-02. Decisions marked **(call)** are the designer's.

## Intent

G1 delivers the first real production deployment of postit on a **local Linux VM** (≥4 GB RAM, $0 VPS cost) exposed over real public HTTPS through **Cloudflare Tunnel** on the operator's domain **(user)**. It lets the household run the real production image, web app, and sideloaded Android builds day to day, gives external services (TikTok audit, OAuth callbacks, Slack image blocks, email unsubscribe/tracking links, legal pages) stable public HTTPS URLs, closes the deferred items whose trigger is G1, adds `db migrate` and freezes `0001_InitialSchema.sql`, and establishes repeatable backups and a tested restore drill.

## Goals

- Close the three G1-triggered deferred code items before production holds real data:
  1. Dedicated per-IP `rate_limit.email_events` bucket for click/open event recording so mail proxies and shared offices cannot exhaust `rate_limit.unauthenticated`.
  2. Reject NUL (`\u0000`) characters once in `ApiJson`, `ApiQuery`, and `ApiPath` with `422 validation_failed` on every route that uses them, instead of letting Postgres fail with `500`.
  3. Validate that every contact list in an email target's `options.lists` exists and belongs to the owner (at draft validation, publish, and worker delivery start), and show deleted lists as removable rows in the web `AudiencePicker` (matching mobile).
- Cross-check the sealed-column test vector against an independent implementation (`docs/deferred.md`, A2), and keep proxies from rewriting the legal pages.
- Implement `db migrate <add|run|revert|info>` in `db.sh` and `db.ps1` (plan 04 V4) with environment guards, and establish the `0001_InitialSchema.sql` migration freeze policy once G1 holds live data.
- Ship a self-contained, host-neutral local Linux VM deployment recipe under `deploy/local-vm/` that layers self-hosted Zitadel + Login V2, Caddy, and `cloudflared` onto `docker/docker-compose.production.yml` without modifying `postit-server` or breaking bring-your-own-IdP production Compose deployments.
- Extend `compose`, `vault`, and `doctor` (`.sh` and `.ps1` twins) with an opt-in `--local-vm` / `-LocalVm` mode (or `POSTIT_LOCAL_VM=1` in `docker/.env`, read by all three) so operators never hand-type Compose `-f` chains or hand-craft vault files.
- Publish the production image from CI to a private GHCR package, so the VM pulls a tested image and never builds one **(user)**.
- Keep production secrets out of the committed `!ref/vault.7z`: live files on the VM only, master copy in the operator's password manager **(user)**.
- Let `cargo xtask zitadel-bootstrap` set up the production Zitadel from the maintainer's workstation, over its public URL.
- Provide automated scheduled backups (both databases, the media and login-token volumes, and the host's configuration) with an encrypted, required off-VM copy, a documented restore drill, and a complete G1 verification checklist covering VAPID push, Zitadel identity emails, legal pages, pre-G1 live platform tests, reboot survival, and TikTok developer-app registration.

## Non-goals

- Cloud VPS provisioning or Terraform modules (`deploy/terraform/<provider>/`); deferred until a paid cloud host is chosen **(user)**.
- Android APK release signing distribution or `GET /app/android/latest` self-update prompt (phase G2).
- Replacing `chrono`, `chrono-tz`, and `humantime` (`docs/plans/2026-12-22-ci-dependency-fixes-deferred.md`, stays for G5 hardening or a CVE).
- Fixing the consent-date timezone display on the contact detail page (`docs/plans/2026-12-29-d6c2-contacts-email-deferred.md` entry 2; triggers on the next branch that edits the web contacts pages).
- Building custom Caddy plugins or injecting Zitadel login-page JS/CSS overlays in production (stock `caddy:2-alpine` only, matching `docs/deployment.md`).
- Running a Rust toolchain on the VM. The VM runs Docker and Bash only; `cargo xtask` runs on the maintainer's workstation.
- A qa deployment. G1 has one host; the release image passes CI's smoke test, and a qa host can join later with the same tag.

## Anti-goals

- Committing any secret (Cloudflare Tunnel token, Zitadel master key, admin password, VAPID private key, signing keys) or operator legal text into git or `deploy/local-vm/`.
- Deploying a production secret that has ever been in `!ref/vault.7z`. The repository is public, so every committed archive can be attacked offline forever; G1 generates new values.
- Exposing Postgres (`5432`), `identity_mail` (`44312`), `postit-worker` (`8081`), or `postit-caddy` on public host ports.
- Letting clients spoof `X-Forwarded-For` through Cloudflare Tunnel into `postit-api` rate limits or `audit_events.ip`.
- Modifying `docker/docker-compose.production.yml` in a way that forces Zitadel, Caddy, or `cloudflared` onto operators who bring their own IdP and reverse proxy.
- Re-introducing a second copy of the database or compose orchestration logic outside `compose.{sh,ps1}` and `db.{sh,ps1}`.

## Constraints

- The `postit-server` container image stays host-neutral and contains no reverse proxy, no TLS termination, and no Cloudflare-specific Rust code.
- Compose resolves every relative path in every `-f` file against the project directory, `docker/` (the directory of the first `-f` file), never against the overlay's own directory. Paths in the overlay are written from `docker/`.
- Cloudflare's Free plan refuses request bodies over 100 MB. postit's largest request is `media.single_request_max` (20 MB) and chunks are 16 MB, so nothing changes; neither setting may be raised past 100 MB on this deployment.
- Adding a `ViolationCode` updates `backend/openapi.json`, `web/src/api/schema.d.ts`, `mobile/lib/api/`, `web/src/i18n/en-US/violations.json`, and `mobile/lib/l10n/app_en.arb` + `mobile/lib/ui/errors/violations.dart`, passing both clients' catalog completeness tests and `cargo xtask openapi --check`.
- Every change to a root operator script (`compose`, `db`, `vault`, `doctor`) keeps `.sh` and `.ps1` twins in lockstep and passes `bash tests/scripts/run.sh`.
- `db.sh` and `db.ps1` continue to identify the running `production` environment from `com.docker.compose.project.config_files` containing `docker-compose.production.yml` even when the local-VM overlay is layered on top.
- All quality gates stay green: `cargo fmt --check`, `cargo clippy --workspace --all-targets --all-features -- -D warnings`, `cargo check --workspace --all-targets`, `cargo test --workspace`, `cargo xtask openapi --check`, web `js check`, mobile `flutter analyze` + `flutter test`, and `bash tests/scripts/run.sh`.

## Approaches

**Hosting target and public HTTPS.**

| Approach | Trade-off |
|---|---|
| **A. Local Linux VM + Cloudflare Tunnel + operator domain (user)** | $0 VPS cost, no router port forwarding or static IP, real public HTTPS so phones, Slack images, email unsubscribe links, legal pages, and TikTok audit all work publicly. Requires a domain on Cloudflare DNS and the VM to stay powered on when serving traffic. |
| B. Paid cloud VPS (Hostinger KVM / Lightsail) + Terraform + Caddy ACME | Always-on in a datacenter, but incurs recurring monthly VPS spend before the project is commercial. |
| C. Local Linux VM + Tailscale HTTPS or DuckDNS LAN-only | $0 and no domain required, but private-only: blocks public legal pages, TikTok audit, Slack images, and external email unsubscribe links. |

**Proxy and tunnel packaging on the VM.**

| Approach | Trade-off |
|---|---|
| **A. Containerized `postit-caddy` + `postit-cloudflared` in `deploy/local-vm/docker-compose.local-vm.yml` (call)** | Zero inbound host ports, pinned image tags, fixed Caddy IP (`172.30.0.10`) on `postit-net` for spoof-proof `trusted_proxies`, and one-command rebuild from git + vault. |
| B. Native Caddy and `cloudflared` installed via apt on the VM host | Matches a traditional VPS, but adds host package management and routes through Docker's `172.30.0.1/32` gateway (where any local process on the host could spoof `X-Forwarded-For`). |

**Integrating the local-VM overlay with the operator scripts.**

| Approach | Trade-off |
|---|---|
| **A. `--local-vm` / `-LocalVm` flag (and `POSTIT_LOCAL_VM=1` in `docker/.env`) on `compose`, `vault`, and `doctor` (call)** | Keeps `compose` as the single owner of `-f` chains (repo rule), leaves base `production` untouched, and lets the VM operator set `POSTIT_LOCAL_VM=1` once in `docker/.env`. |
| B. Separate `deploy/local-vm/compose.sh` wrapper | Duplicates argument parsing and preflight checks and breaks the "one owner per operation" rule in `docs/scripts.md`. |

**Getting the image onto the VM.**

| Approach | Trade-off |
|---|---|
| **A. A release workflow pushes to a private GHCR package (user)** | The VM pulls the exact image CI built and tested, pinned by digest, and a rollback is the previous digest. Needs a read-only package token on the VM. |
| B. Build on the VM | No registry, but a Rust release build is likely to run out of memory on 4 GB, and it breaks "never rebuild for production" (`docs/deployment.md`). |
| C. `docker save` and `docker load` | No registry, but every upgrade is a manual copy with no record of what ran. |

**Where production secrets live.**

| Approach | Trade-off |
|---|---|
| **A. Live files on the VM, master copy in a password manager, one encrypted offline copy (user)** | Nothing about production is in git, and either copy rebuilds the VM. The operator must update the master copy after each change. |
| B. The committed `!ref/vault.7z` | One place for every environment, but the repository is public, history is permanent, and everyone with the development password could read production. |
| C. A cloud secret manager | Strong access control and audit, but it adds an account, a cost, and a boot-time dependency for one VM. |

**Setting up the production Zitadel.**

| Approach | Trade-off |
|---|---|
| **A. `cargo xtask zitadel-bootstrap` with a target, run from the workstation (call)** | One owner for the projects, applications, texts, branding, and policies, and `--check` works against production. The command gains a few flags. |
| B. Hand-typed admin API calls from `docs/deployment.md` | No code change, but about fifteen calls that are easy to get wrong and hard to repeat. |

**Reporting deleted contact lists during validation.**

| Approach | Trade-off |
|---|---|
| **A. New `ViolationCode::ContactListMissing` (`contact_list_missing`) with `path: "options.lists"` and `id` param (call)** | Mirrors `MediaMissing`, gives both web and mobile a clear plain-language violation message checked by catalog completeness tests, and cleanly distinguishes a deleted list from a missing `options.lists` array. |
| B. Reuse `ViolationCode::OptionNotAllowed` | Avoids regenerating OpenAPI/client catalogs, but produces a confusing message ("not one of the allowed values") with no list-specific guidance. |

## Design details

### 1. Pre-G1 deferred code fixes

#### 1.1 Dedicated per-IP bucket `rate_limit.email_events`

- **`postit-config` (`backend/crates/config/src/settings.rs`, `backend/config/default.toml`):**
  - Add `pub email_events: RateBucket` to `RateLimitSettings` with default `rate_per_minute = 240`, `burst = 60` in `default.toml`, the values of the shared bucket today, so no address records fewer events than before; tune them from real click traffic later (validated like every other `RateBucket` in `settings.rs`).
- **`postit-api` (`backend/crates/api/src/state.rs`, `backend/crates/api/src/routes/public_email.rs`):**
  - Add `pub email_events: KeyedLimiter<IpAddr>` to `Limits`, constructed from `&settings.email_events`, and call `self.email_events.retain_recent()` in `Limits::retain_recent`.
  - Update `may_record` in `public_email.rs` to check `state.limits.email_events.check(ip).is_ok()` instead of `state.limits.ip`.
  - Valid click/open tokens are still never refused (`303` redirect / 1x1 GIF always answers); only event recording is bounded by `rate_limit.email_events`.
- **Tests & docs:**
  - Add an API test in `postit-api` proving that exhausting `rate_limit.email_events` with valid clicks/opens from one IP leaves `rate_limit.unauthenticated` completely untouched (an unauthenticated request from the same IP still succeeds) and still returns `303`/`200` for the click/open links.
  - Document `rate_limit.email_events` in `docs/configuration.md` and mark entry 2 in `docs/plans/2026-10-30-c1-c2-contacts-email-agent-deferred.md` resolved.

#### 1.2 Refuse NUL (`\u0000`) characters once in `ApiJson`, `ApiQuery`, and `ApiPath`

- **`ApiJson<T>` (`backend/crates/api/src/json.rs`):**
  - Buffer the body with `axum::body::Bytes` (same body limit, so an oversized body is still `413 PayloadTooLarge`), then rebuild the request from its parts and the bytes and run today's `axum::Json` extraction on it. That keeps every existing rejection as it is: the content-type rule, `malformed JSON body` for a syntax error, and `safe_serde_detail` for a field error. Do not replace it with `serde_json::from_slice`, which would merge the last two.
  - Run a fast byte pre-scan before touching `serde_json::Value`: only if the raw bytes contain `\u0000` (6 bytes; a raw `0x00` is already malformed JSON), parse into `serde_json::Value` and recursively walk strings and object keys for `'\0'`. Bytes that do not parse go on to `axum::Json`, which reports the syntax error.
  - Why walk `Value` on a hit: a literal `"\\u0000"` in JSON decodes to the 6 characters `\u0000` (no NUL byte) and must remain valid; an actual `'\0'` inside any string value or object key is rejected with `422 validation_failed` and a fixed safe detail (`"request body contains a NUL character"`).
  - The NUL detail is fixed text, so no client text leaks into the response.
- **`ApiQuery<T>` (`backend/crates/api/src/json.rs`):**
  - Before deserializing, inspect `parts.uri.query()`. If the raw query string contains `0x00` or ASCII case-insensitive `%00`, iterate `form_urlencoded::parse(raw.as_bytes())` (or percent-decoded key/value pairs) and reject with `422 validation_failed` (`"invalid query string"`) if any decoded key or value contains `'\0'`.
  - Keep the existing `refuse_nul` / `has_nul` checks in `postit-contacts`, because CSV imports and multipart uploads bypass `ApiJson`.
- **`ApiPath<T>` (`backend/crates/api/src/json.rs`):** reject with `422 validation_failed` (`"invalid path parameter"`) when the raw path contains `%00`.
- **What does not pass through these extractors:** the OAuth callback (`RawQuery` in `routes/platforms.rs`, which must always answer a `303`) and the platform event webhook (raw bytes an agent verifies). The callback gets a test that `%00` in `state` and in the platform ID ends at `/oauth-done` with `state_invalid`, never `500`; if it does not, treat a NUL as a state that matches nothing.
- **Tests & docs:**
  - Unit tests in `backend/crates/api/src/json.rs` covering: NUL in string value, NUL in object key, nested array/object NUL, escaped literal `"\\u0000"` allowed, `%00` in query value/key rejected, `%2500` (literal `%00`) allowed, `%00` in a path segment rejected, a syntax error still answering `malformed JSON body`, and an oversized body still returning `413`.
  - HTTP integration test hitting a pre-existing non-contact route (e.g., `PATCH /api/v1/accounts/{id}` or `POST /api/v1/campaigns`) with `\u0000` in `display_name`/`name`, confirming `422 validation_failed` instead of `500`.
  - Mark entry 3 in `docs/plans/2026-10-30-c1-c2-contacts-email-agent-deferred.md` resolved.

#### 1.3 Validate email contact lists exist and show deleted lists on web

- **`postit-core` (`backend/crates/core/src/validation/violation.rs`):**
  - Add `ViolationCode::ContactListMissing => "contact_list_missing"` (`/// A referenced contact list does not exist or is not the owner's. Params: id (string).`).
- **`postit-data` (`backend/crates/data/src/contacts.rs`, where `ContactListRepo` lives):**
  - Add `ContactListRepo::existing_ids(conn, owner_id: UserId, ids: &[ContactListId]) -> Result<HashSet<ContactListId>, DataError>` querying `SELECT id FROM contact_lists WHERE owner_id = $1 AND id = ANY($2)` (refreshing `.sqlx` cache with `./db.sh prepare`).
- **`postit-publishing` (`backend/crates/publishing/src/direct.rs`, `service.rs`, `worker.rs`):**
  - Add a shared helper `direct::missing_list_violations(conn, owner_id, &audience) -> Result<Vec<Violation>, DataError>` returning one `Violation::new(ViolationCode::ContactListMissing).at("options.lists").param("id", id.to_string())` for each list ID in `audience.lists` (deduplicated, in order) not present in `ContactListRepo::existing_ids`.
  - Call it in all three direct validation sites:
    1. `PublishingService::check_targets_for` (covers `POST /posts/validate`, `POST /posts/{id}/validate`, and `POST /posts/{id}/publish`).
    2. `PublishingService::revalidate` (covers `POST /deliveries/{id}/retry`).
    3. `worker::revalidate` (covers the worker right before `direct::start`, so a scheduled delivery whose list was deleted after scheduling ends `Failed` with the worker's `revalidation_failed` error listing `contact_list_missing` at `options.lists`, instead of completing as `Published` to 0 recipients). `last_error` keeps a violation's code and path only, never its parameters (`code_and_path`).
  - Note: a draft pointing to a *valid* list that currently has 0 subscribed contacts still behaves as before (publishes with zero counts). Only non-existent or foreign list IDs are violations.
- **OpenAPI & client catalogs:**
  - Regenerate `backend/openapi.json`, `web/src/api/schema.d.ts`, and `mobile/lib/api/` via `cargo xtask openapi`.
  - Add `contact_list_missing` to `web/src/i18n/en-US/violations.json`, `mobile/lib/l10n/app_en.arb`, and `mobile/lib/ui/errors/violations.dart` (plain-language text: `"One of the selected contact lists no longer exists. Remove it from the audience."`).
- **Web `AudiencePicker` (`web/src/features/email/AudiencePicker.tsx`, `web/src/i18n/en-US/email.json`):**
  - Once `lists.data` has loaded, compute the chosen IDs it lacks. Do not call them deleted yet: a list made elsewhere, such as on mobile, can be newer than the loaded lists. Refetch the lists once for those IDs, as `mobile/lib/ui/widgets/audience_picker.dart` does, and treat an ID as deleted only when a successful refetch still lacks it. While that runs, or if it fails, show no deleted row.
  - Render each deleted ID as a checked `Checkbox` row above the existing lists (mirroring `mobile/lib/ui/widgets/audience_picker.dart`), labeled `"Deleted list"` with danger-styled helper text, both with mobile's words (`audience_deleted_list`, `audience_deleted_list_help`): `"This list no longer exists, so nobody gets the email through it. Uncheck it and pick another list."`, disabled when `readOnly`. Unchecking removes that ID from `options.lists`.
  - Render the deleted list rows even when `lists.data.length === 0` (the owner deleted their only list).
- **Tests & docs:**
  - Backend publishing tests: validate/publish refuses a deleted or another owner's list ID with `contact_list_missing` at `options.lists`; a scheduled delivery whose list is deleted before due time ends `Failed` (`revalidation_failed`) instead of `Published`.
  - Web component test in `AudiencePicker.test.tsx`: renders deleted list rows (both alongside surviving lists and when no lists remain), unchecking removes the ID, read-only disables unchecking, and a list that the refetch returns is never shown as deleted.
  - Mark entry 1 in `docs/plans/2026-12-29-d6c2-contacts-email-deferred.md` resolved.

#### 1.4 Cross-check the sealed-column test vector

- `format_test_vector` in `backend/crates/vault/src/envelope.rs` pins the storage format with values our own code produced. Recompute the vector from its inputs with an independent XChaCha20-Poly1305 and HKDF implementation (for example libsodium through PyNaCl, with HKDF from Python's `hmac` and `hashlib`), in a throwaway script outside the repository.
- If they match, move the entry in `docs/deferred.md` to "Closed" with the library and version used. If they differ, stop: the format must be corrected before production seals its first secret.

#### 1.5 Keep proxies from rewriting the legal pages

- Cloudflare's Email Address Obfuscation is on by default. It replaces addresses in HTML and restores them with an injected script, which `LEGAL_CSP` (`default-src 'none'`) blocks, so visitors and platform reviewers would not see the contact address.
- Add `no-transform` to `LEGAL_CACHE_CONTROL` in `backend/crates/api/src/routes/legal.rs` (`public, max-age=300, no-transform`). It is standard HTTP, Cloudflare honors it, and it holds on any host. Update the tests and the header that `docs/deployment.md` tells the operator to expect.

### 2. Migration freeze and `db migrate` (Plan 04 V4)

- **`db.sh` and `db.ps1`:**
  - Add subcommand `migrate <add|run|revert|info> [Name] [environment]` (keeping the existing `psql`, `backup`, `restore`, `drop`, `prepare` untouched).
  - Exact command shapes:
    - `db migrate add <Name>` → `sqlx migrate add -r <Name> --source "$POSTIT_ROOT/backend/crates/data/migrations"` (reversible `.up.sql` + `.down.sql`; no database or environment required).
    - `db migrate info [environment]` → `sqlx migrate info --source "$POSTIT_ROOT/backend/crates/data/migrations"` (default `development`).
    - `db migrate run [environment]` → `sqlx migrate run --source "$POSTIT_ROOT/backend/crates/data/migrations"` (default `development`; `qa` and `production` need an explicit `DATABASE_URL` and retyping the environment name, no `--force` bypass on `production`).
    - `db migrate revert [environment]` → `sqlx migrate revert --source "$POSTIT_ROOT/backend/crates/data/migrations"` (default `development`; `qa` needs an explicit `DATABASE_URL` and retyping `qa`; **`production` is refused outright** because production always rolls forward with a new migration).
  - `DATABASE_URL` resolution for `info`/`run`/`revert`: explicit `DATABASE_URL` in the environment always wins; otherwise, for `development` only, assemble it from `database.url` in `backend/config/development.toml` and `POSTIT__DATABASE__USERNAME` / `POSTIT__DATABASE__PASSWORD` in `!ref/vault/development/postit.env` (using the same `env_value` / percent-encoding rules as `db prepare`, never passing credentials on the command line).
  - `qa` and `production` without `DATABASE_URL` are refused before anything runs. Their `database.url` names `postit-postgres`, which only containers on `postit-net` resolve, and no port is published. The message says so, says that the server applies migrations itself at every start, and gives the way to see what is applied: `./db.sh psql <environment>` and `select version, description, success from _sqlx_migrations`.
  - Missing `sqlx` binary fails cleanly with the exact install command matching the workspace `sqlx` version (`cargo install sqlx-cli --version <ver> --no-default-features --features rustls,postgres --locked`).
  - Add full Bash + PowerShell script tests in `tests/scripts/db.sh` covering `add`, `info`, `run` (dev + qa confirm + prod confirm), `revert` (dev + qa confirm + prod refusal), `DATABASE_URL` override, the `qa` and `production` refusal without `DATABASE_URL`, and missing `sqlx`.
- **`doctor.sh` and `doctor.ps1`, the `migration` check:** it compares only version 1 today. Compare every up migration in `backend/crates/data/migrations` with its row in `_sqlx_migrations`: all match is `PASS`, a file with no row is `WARN` (the server applies it at its next start), and a different checksum or a row with no file is `FAIL` naming the version. The `FAIL` fix, `db drop development`, stays: the check runs for development only.
- **Migration freeze:**
  - Update `docs/contracts/04. infrastructure and tooling.md` status header (V4 complete), `docs/scripts.md`, `docs/deployment.md`, and `.github/pull_request_template.md` to state that once G1 production holds live data, `backend/crates/data/migrations/0001_InitialSchema.sql` is frozen and every schema change uses `./db.sh migrate add <name>` following expand-then-contract.

### 3. Local Linux VM deployment recipe (`deploy/local-vm/`)

The production stack on the local Linux VM layers `deploy/local-vm/docker-compose.local-vm.yml` onto `docker/docker-compose.yml` and `docker/docker-compose.production.yml`. `docker/docker-compose.production.yml` itself remains clean and free of Zitadel, Caddy, or Cloudflare.

```text
Internet / Phones / Web / TikTok / Email recipients
                     │ HTTPS (443)
              Cloudflare Edge
                     │ outbound tunnel (zero inbound ports on VM)
        ┌────────────▼────────────── postit-net (172.30.0.0/24) ────────────┐
        │   postit-cloudflared                                              │
        │           │ http://postit-caddy:80 (CF-Connecting-IP header)      │
        │   postit-caddy (172.30.0.10)                                      │
        │     ├── api.<domain>  ──► postit-api:8080 (API, /legal, /public)  │
        │     ├── app.<domain>  ──► postit-api:8082 (Web SPA + HSTS)        │
        │     └── auth.<domain>                                             │
        │           ├── /ui/v2/login* ──► postit-zitadel-login:3000         │
        │           └── /*            ──► postit-zitadel:8080               │
        │                                                                   │
        │   postit-zitadel ──(identity_mail)──► postit-api:44312 (private)  │
        │   postit-api / postit-worker / postit-zitadel ──► postit-postgres │
        └───────────────────────────────────────────────────────────────────┘
```

#### 3.1 `deploy/local-vm/docker-compose.local-vm.yml`

- **`postit-postgres`:** mounts `./postgres/init:/docker-entrypoint-initdb.d:ro` so the first boot on an empty `postit-pgdata` volume creates the `zitadel` database alongside `postit` (the path is written from `docker/`, as every path in this overlay is; see Constraints. A script test runs `compose config` and checks that each bind-mount source exists in the repository).
- **`postit-zitadel-volume-init`**, **`postit-zitadel` (`ghcr.io/zitadel/zitadel:v4.23.2`)**, **`postit-zitadel-login` (`ghcr.io/zitadel/zitadel-login:v4.23.2`):**
  - Pinned to the same Zitadel tag as development.
  - Reads `!ref/vault/production/zitadel.env` (`ZITADEL_MASTERKEY`, `ZITADEL_DATABASE_POSTGRES_USER_USERNAME`, `ZITADEL_DATABASE_POSTGRES_USER_PASSWORD`, `ZITADEL_DATABASE_POSTGRES_ADMIN_USERNAME`, `ZITADEL_DATABASE_POSTGRES_ADMIN_PASSWORD`, plus initial first-boot `ZITADEL_FIRSTINSTANCE_ORG_HUMAN_PASSWORD`) and `!ref/vault/production/zitadel-login.env` (`ZITADEL_SESSION_COOKIE_SECRET`).
  - Mounts `../deploy/local-vm/zitadel-steps.yaml:/steps.yaml:ro` (zero secrets: `InstanceName: postit`, no bootstrap machine user, `LoginClientPatPath: /login-client/login-client.pat`, `DefaultLanguage: en`, `Org.Name: Postit`, `Org.LoginClient` with its `Pat.ExpirationDate`, `Org.Human.Email.Verified: true`, `Org.Human.PasswordChangeRequired: true`) combined with `ZITADEL_FIRSTINSTANCE_ORG_HUMAN_USERNAME` and `ZITADEL_FIRSTINSTANCE_ORG_HUMAN_EMAIL_ADDRESS` from `POSTIT_BOOTSTRAP_ADMIN_EMAIL` (and password from `zitadel.env`). Verified against `v4.23.2` during implementation; if `start-from-init` does not merge env vars over `--steps`, fall back to a host-side `/srv/postit/zitadel/steps.yaml` generated from `zitadel-steps.yaml.example` (mode `600`, outside git).
  - Sets `ZITADEL_EXTERNALDOMAIN: "${POSTIT_AUTH_DOMAIN:?set POSTIT_AUTH_DOMAIN in docker/.env, e.g. auth.example.com}"`, `ZITADEL_EXTERNALPORT: "443"`, `ZITADEL_EXTERNALSECURE: "true"`, `ZITADEL_TLS_ENABLED: "false"`, `ZITADEL_HTTPCLIENT_DENYLIST: "169.254.0.0/16"` (so Zitadel can reach `http://postit-api:44312/internal/identity-mail` over `postit-net`).
  - `postit-zitadel-login` sets `CUSTOM_REQUEST_HEADERS: "Host:${POSTIT_AUTH_DOMAIN},X-Forwarded-Proto:https"`, `EMAIL_VERIFICATION: "true"`, `NEXT_PUBLIC_BASE_PATH: /ui/v2/login`, `ZITADEL_API_URL: http://postit-zitadel:8080`, `ZITADEL_SERVICE_USER_TOKEN_FILE: /login-client/login-client.pat`, mounting the shared `postit-zitadel-login-pat` volume read-only.
- **`postit-api` and `postit-worker` overrides:**
  - `image: "${POSTIT_IMAGE:?set POSTIT_IMAGE in docker/.env, e.g. ghcr.io/asm2025/postit-server@sha256:...}"` and `build: !reset null`, so the VM can only pull a published image and never builds one (checked with Compose v5.8.1).
  - `POSTIT__SERVER__TRUSTED_PROXIES: "[172.30.0.10/32]"` (trusts `postit-caddy`'s fixed container IP on `postit-net` only).
  - OIDC client IDs from `docker/.env`, which the Zitadel setup (3.5) prints: `POSTIT__AUTH__OIDC__CLIENT_ID` from `POSTIT_OIDC_CLIENT_ID` (default `postit-app`), `POSTIT__AUTH__OIDC__ANDROID_CLIENT_ID` from `POSTIT_OIDC_ANDROID_CLIENT_ID`, and `POSTIT__AUTH__OIDC__IOS_CLIENT_ID` from `POSTIT_OIDC_IOS_CLIENT_ID`.
  - Optional Web Push from `docker/.env`: `POSTIT__PUSH__ENABLED` from `POSTIT_PUSH_ENABLED` (default `false`) and `POSTIT__PUSH__VAPID_SUBJECT` from `POSTIT_PUSH_VAPID_SUBJECT` (empty until enabled; the private key lives in `!ref/vault/production/postit.env`, where `vault init` already writes one).
  - On `postit-api` only: `POSTIT__IDENTITY_MAIL__ENABLED` from `POSTIT_IDENTITY_MAIL_ENABLED` (default `false` until Zitadel's HTTP email provider is created and its signing key is saved in `!ref/vault/production/postit.env`), `POSTIT__IDENTITY_MAIL__BIND: "0.0.0.0:44312"` (private `postit-net` only, **no published port**).
- **`postit-caddy` (`caddy:2.10.2-alpine`, pinned minor/patch verified at implementation):**
  - Attached to `postit-net` with fixed `ipv4_address: 172.30.0.10`. **No `ports:` published to the host**; only `postit-cloudflared` on `postit-net` reaches port `80`.
  - Depends on neither `postit-api` nor `postit-worker`, so it can serve `auth.<domain>` in the first boot stage (3.5).
  - Mounts `../deploy/local-vm/Caddyfile:/etc/caddy/Caddyfile:ro` and receives `POSTIT_API_DOMAIN`, `POSTIT_APP_DOMAIN`, `POSTIT_AUTH_DOMAIN` from `docker/.env`.
- **`postit-cloudflared` (`cloudflare/cloudflared:<pinned-tag>`):**
  - Reads `!ref/vault/production/cloudflared.env` (`TUNNEL_TOKEN`).
  - Runs `tunnel --no-autoupdate run`. Connects outbound to Cloudflare Edge and routes the tunnel's three public hostnames (`api.<domain>`, `app.<domain>`, `auth.<domain>`) to `http://postit-caddy:80` (with Cloudflare sending the original `Host` header).
  - Depends on `postit-caddy`.

#### 3.2 `deploy/local-vm/Caddyfile`

- Global option `auto_https off` (Cloudflare Edge terminates public TLS; Caddy listens on `:80` inside `postit-net` only).
- In every site block, a request that Cloudflare received over plain HTTP (`X-Forwarded-Proto: http`) gets a `308` to `https://{host}{uri}` before any proxying. The edge accepts `http://` too, and the blocks below tell the upstream `https` unconditionally, so without this a page could be served in the clear. Cloudflare's "Always Use HTTPS" (3.6) does the same one hop earlier.
- Three site blocks keyed on `http://{$POSTIT_API_DOMAIN}`, `http://{$POSTIT_APP_DOMAIN}`, and `http://{$POSTIT_AUTH_DOMAIN}`:
  - **`api`:** proxies to `postit-api:8080`, sets `header_up X-Forwarded-For {http.request.header.CF-Connecting-IP}` (stripping any pre-Cloudflare spoofed chain), `header_up X-Forwarded-Proto https`, and adds `Strict-Transport-Security "max-age=31536000"`. (Serves `/api/*`, `/legal/*`, `/public/*`, `/health`, `/ready`.)
  - **`app`:** proxies to `postit-api:8082`, same `X-Forwarded-For` and `X-Forwarded-Proto` rewrites, adds `Strict-Transport-Security "max-age=31536000"`.
  - **`auth`:** adds `Strict-Transport-Security "max-age=31536000"`, hides `Feature-Policy`, routes `/ui/v2/login*` to `postit-zitadel-login:3000` and everything else to `postit-zitadel:8080`, passing `Host {host}`, `X-Forwarded-Host {host}`, `X-Forwarded-Proto https`, and `X-Forwarded-For {http.request.header.CF-Connecting-IP}`.
- Moving to a cloud VPS later without Cloudflare Tunnel only changes the Caddyfile from `http://` + `CF-Connecting-IP` to `https://` with automatic HTTPS and standard `X-Forwarded-For` (documented in `deploy/local-vm/README.md`).

#### 3.3 Backups and restore (`deploy/local-vm/backup.sh`, `restore-local-vm.sh`, systemd unit/timer)

- **`deploy/local-vm/backup.sh`:**
  - Runs on the VM (manually or via `postit-backup.timer`, daily at 03:30 UTC).
  - Creates a timestamped, mode-700 snapshot directory under `${POSTIT_BACKUP_DIR:-/var/backups/postit}` (outside the git repo), every file mode `600`:
    1. `postit-production-<stamp>.dump`: calls `db.sh backup production` with `POSTIT_BACKUP_DIR` set to the snapshot directory for that call.
    2. `zitadel-production-<stamp>.dump`: `pg_dump -Fc -U "$POSTGRES_USER" -d zitadel` in `postit-postgres`, with the same container-`/tmp`-and-cleanup pattern as `db.sh`.
    3. `postit-media-<stamp>.tar.gz`: the `postit-media` volume without `.parts/`, through a short-lived container that mounts it read-only.
    4. `zitadel-login-<stamp>.tar.gz`: the `postit-zitadel-login-pat` volume. Zitadel writes this token only at its first boot, so a restored `zitadel` database without it leaves Login V2 unable to start.
    5. `config-<stamp>.tar.gz`: `docker/.env` (no secrets) and the `POSTIT_LEGAL_DIR` files, which are not in git.
  - Production secrets are never in a snapshot; they have their own copies (section 4.1).
  - **Off-VM copy, required.** Packs the snapshot into `postit-backup-<stamp>.tar.age`, encrypted with `age` to the public key in `POSTIT_BACKUP_AGE_RECIPIENT`, then runs `POSTIT_OFFSITE_CMD` with that file's path as its argument (for example an `rclone copy` or `rsync` wrapper). Dumps are unencrypted user data, so only the encrypted file ever leaves the VM, and the VM cannot decrypt old copies. The destination must be on another physical disk than the VM's own.
  - Exits non-zero when a step fails, the recipient or the command is missing, or the command fails, so `systemctl --failed` shows it. `--local-only` skips the copy for a manual run and says so; the timer never uses it.
  - Prunes local snapshots older than `${POSTIT_BACKUP_KEEP_DAYS:-14}` days, only after a fully successful run. Each snapshot holds the whole media volume, so the README gives the disk sizing: days kept times media size.
- **`deploy/local-vm/restore-local-vm.sh <snapshot directory> --force`:** requires typing `production`. Only `postit-postgres` may be running; it refuses while `postit-api`, `postit-worker`, `postit-zitadel`, or `postit-zitadel-login` runs. In order:
  1. Create the `zitadel` role when it is missing, with its password from `zitadel.env` passed on standard input. A dump holds no roles, so on a rebuilt VM the restore would otherwise stop at `role "zitadel" does not exist`.
  2. Restore `postit` with `./db.sh restore production <file> --force`.
  3. Restore `zitadel` beside the old database: create `zitadel_restore`, `GRANT ALL ON DATABASE` to the role, run `pg_restore --single-transaction --exit-on-error` **without `--no-owner`**, then drop `zitadel` and rename `zitadel_restore` to it. A failed restore leaves the old database as it was. With `--no-owner` every object would belong to `postgres`, and Zitadel would start to `permission denied for schema eventstore`. (Both the failure and this sequence were checked on `postgres:18`, 2027-01-02.)
  4. Replace the contents of the `postit-media` and `postit-zitadel-login-pat` volumes from their archives, keeping owners (10001 and 1000).
  5. Print the start command. It starts nothing.
- **Rebuilding a VM:** check out the release, put the secrets back from the password manager, decrypt a copy with the `age` key, put back `docker/.env` and the legal files, `./compose.sh up production postit-postgres`, run the restore, then `./compose.sh up production`. The restore drill does exactly this on a second, empty VM or after `down --volumes`.
- **`deploy/local-vm/postit-backup.service` and `postit-backup.timer`:** example systemd units for the operator to copy to `/etc/systemd/system/`, with the `POSTIT_BACKUP_*` and `POSTIT_OFFSITE_CMD` settings in an `EnvironmentFile` (`/etc/postit/backup.env`).

#### 3.4 Release image (`.github/workflows/release.yml`)

- Runs on a pushed `v*` tag. It fails unless `ci.yml` succeeded for the tagged commit, builds `docker/server.Dockerfile` with no `CARGO_FEATURES`, and pushes `ghcr.io/asm2025/postit-server:<version>` and `:<git-sha>`. Only this job has `packages: write`; `ci.yml` keeps `contents: read`. The run's summary prints the digest.
- The package is private. The VM logs in with a token that has `read:packages` only, and `docker/.env` pins `POSTIT_IMAGE` by digest. The VM's checkout is at the same tag, so the scripts and the image match.
- The first `v*` tag also starts the CI `contract` job's comparison: from then on a breaking change to `backend/openapi.json` fails CI.

#### 3.5 First boot and Zitadel setup

`docker-compose.production.yml` refuses to resolve without `POSTIT_OIDC_AUDIENCE`, which is the ID of a Zitadel project that does not exist before Zitadel runs. So the first boot has two stages:

1. Set `POSTIT_OIDC_AUDIENCE=pending` in `docker/.env` and start the identity side: `./compose.sh up production postit-postgres postit-zitadel postit-zitadel-login postit-caddy postit-cloudflared`. `compose up` refuses to start `postit-api` or `postit-worker` (named, or by naming no service) while the value is `pending`, and `doctor` reports it as a `WARN`.
2. Sign in to the Zitadel console as the admin, change the password, and create a temporary service user with the IAM Owner role and a personal access token that expires the next day.
3. On the workstation, run `cargo xtask zitadel-bootstrap` against the public URL (below) with `--without-identity-mail`. Copy the audience and client IDs it prints into `docker/.env`.
4. `./doctor.sh check production --local-vm`, then `./compose.sh up production`. Sign in and check that the bootstrap admin is active.
5. Run the bootstrap again without that flag. It creates and activates the HTTP email provider, which needs `postit-api` to exist on the network, and prints the signing key once. Save it as `POSTIT__IDENTITY_MAIL__SIGNING_KEY` in `!ref/vault/production/postit.env`, set `POSTIT_IDENTITY_MAIL_ENABLED=true`, and recreate `postit-api` at once: Zitadel gives up on a mail after about a minute.
6. Run it with `--check`, then delete the temporary service user.

**`backend/xtask/src/zitadel_bootstrap.rs`** gains a remote target. Without the new flags it behaves as today.

- `--issuer https://auth.<domain> --app-url https://app.<domain> --api-url https://api.<domain>`, given together, with the token in `ZITADEL_TOKEN` (never an argument) and `POSTIT_ENV=production`. It uses the system trust store.
- It takes the redirect and post-logout URIs from the production row of the table in `docs/deployment.md`, turns development mode off, and forces a second factor. The webhook endpoint is `ZITADEL_IDENTITY_MAIL_URL=http://postit-api:44312/internal/identity-mail`.
- It skips what is for development only: the machine key, the Papercut SMTP provider, and the `member@postit.com` user. It never reads or writes the development vault or `backend/config/local.toml`; it prints the values instead.
- Unit tests cover the URIs, the skipped steps, and that a remote run touches no local file.

#### 3.6 Cloudflare zone settings

Set in the dashboard, listed in the README, and checked from outside by the verification file:

- Always Use HTTPS: on.
- Email Address Obfuscation: off (1.5 already protects the legal pages; this covers the rest).
- Bot Fight Mode: off. A challenge would stop one-click unsubscribe requests, platforms fetching media, and review crawlers.

### 4. Operator script extensions (`compose`, `vault`, `doctor`)

- **Activation:** `--local-vm` (`-LocalVm` in PowerShell) on `compose`, `vault`, and `doctor` (valid for `production` only; rejected on `development` and `qa`). For all three, setting `POSTIT_LOCAL_VM=1` in `docker/.env` (or the environment) enables it automatically when the environment is `production` (and is ignored for `development` and `qa`), so the operator on the VM does not have to repeat the flag on every command.
- **`scripts/lib/common.{sh,ps1}`:**
  - `compose_args <env> [local_vm]`: "the base file plus exactly one environment file" gains this one optional third file. Appends `-f "$POSTIT_ROOT/deploy/local-vm/docker-compose.local-vm.yml"` when `env=production` and `local_vm=1`.
  - `vault_files <env> [local_vm]`: returns `postgres.env postit.env zitadel.env zitadel-login.env cloudflared.env` when `env=production` and `local_vm=1` (unchanged otherwise).
- **`vault.{sh,ps1}` (`init production --local-vm`):**
  - Generates the standard `production` vault files plus `zitadel.env` (`ZITADEL_MASTERKEY` 32 chars, `ZITADEL_DATABASE_POSTGRES_ADMIN_*` matching `postgres.env`, `ZITADEL_DATABASE_POSTGRES_USER_USERNAME=zitadel`, random `ZITADEL_DATABASE_POSTGRES_USER_PASSWORD`, random `ZITADEL_FIRSTINSTANCE_ORG_HUMAN_PASSWORD`), `zitadel-login.env` (`ZITADEL_SESSION_COOKIE_SECRET` 43 chars), and `cloudflared.env` (`TUNNEL_TOKEN=` blank placeholder with a comment explaining to paste the token from Cloudflare Zero Trust). Never overwrites existing non-empty values.
  - See 4.1 for what changes in `init`, `pack`, `check`, and `unpack`.
- **`doctor.{sh,ps1}` (`check production --local-vm`):**
  - Checks all five vault files, verifies `ZITADEL_MASTERKEY` (length 32) and `ZITADEL_SESSION_COOKIE_SECRET` (length ≥32), checks `POSTIT_API_DOMAIN`, `POSTIT_APP_DOMAIN`, `POSTIT_AUTH_DOMAIN`, and `POSTIT_IMAGE` in `docker/.env`, fails when `POSTIT_API_URL`, `POSTIT_APP_URL`, or `POSTIT_OIDC_ISSUER` is not exactly `https://` plus the matching domain, warns while `POSTIT_OIDC_AUDIENCE` is `pending`, warns if `TUNNEL_TOKEN` is still empty, warns if `POSTIT_IDENTITY_MAIL_ENABLED=true` without `POSTIT__IDENTITY_MAIL__SIGNING_KEY`, and warns if `POSTIT_PUSH_ENABLED=true` without `POSTIT__PUSH__VAPID_PRIVATE_KEY` and `POSTIT_PUSH_VAPID_SUBJECT`.
  - For `production`, the vault fix text ends with "then update the copy in your password manager" instead of `./vault.sh pack`.
- **Tests:** add tests for `--local-vm` / `POSTIT_LOCAL_VM=1` in `tests/scripts/compose.sh`, `tests/scripts/vault_init.sh`, and `tests/scripts/doctor.sh` (both Bash and PowerShell halves), and for 4.1 in `tests/scripts/vault.sh`.

#### 4.1 Production secrets **(user)**

| Copy | Where | Purpose |
|---|---|---|
| Live | `!ref/vault/production/` in the VM's checkout: git-ignored, folder mode `700`, files `600`, readable only by the account that runs Compose | What the containers read through `env_file:` |
| Master | The operator's password manager, one "postit production" entry: the five vault files, the `age` private key, the GHCR token, and the Zitadel admin login | Rebuilds the VM. Updated after every change to a live file |
| Offline | One encrypted file with the same contents, under its own passphrase, on a USB drive kept away from the VM's machine | Covers losing the password manager |

- No copy sits beside the database backups, because a dump plus the keys decrypts everything (`docs/deployment.md`, "Vault keys").
- **The archive stops carrying production.** `vault pack` leaves out `production/`, `vault check` ignores it, and `vault unpack` does not extract it from an older archive. Leaving out a `production/` that the current archive holds needs no `--force`; the guard for other environments stays. Each command says in one line that production is not in the archive.
- **`vault init production` needs no `--force`.** Its guard protects shared secrets in the archive, and production no longer has any. It already generates every key, the VAPID key included.
- **New values for G1.** `vault pack` has always included `production/`, and the archive is committed to a public repository, so none of the existing production values may be deployed. The VM runs `vault init production --local-vm` on a fresh checkout. Nothing was ever sealed or signed with the old values, so there is nothing to migrate.
- The production Android keystore (G2) follows the same rule: it lives in `!ref/vault/production/` on the build workstation, with its master copy in the password manager.

### 5. Runbook, docs, and G1 verification checklist

- **`deploy/local-vm/README.md`:** step-by-step operator guide for the Linux VM:
  1. VM sizing and OS prep (Ubuntu/Debian ≥4 GB RAM, 2+ vCPU, 30+ GB disk plus room for backups, Docker Engine + Compose plugin, `age`, UFW denying all inbound except SSH, `unattended-upgrades`, host directories `/srv/postit/legal` and `/var/backups/postit`), and the host machine: start the VM automatically and do not sleep.
  2. Domain & Cloudflare Tunnel setup (create named tunnel in Cloudflare Zero Trust, map `api.<domain>`, `app.<domain>`, `auth.<domain>` to `http://postit-caddy:80`, copy `TUNNEL_TOKEN` to `!ref/vault/production/cloudflared.env`), and the zone settings in 3.6.
  3. Checkout, image, secrets, and `docker/.env`: check out the release tag, `docker login ghcr.io`, `./vault.sh init production --local-vm` (never `unpack`), add the SMTP relay login, copy the files to the password manager and the offline copy (4.1), put the edited legal files in `/srv/postit/legal`, fill in `docker/.env`.
  4. First boot and Zitadel setup in the two stages of 3.5, then the login walk-through in `docs/deployment.md`.
  5. Trusted-proxy IP check (`audit_events.ip` shows real client IP, not `172.30.0.10`), public legal page check (`curl -I`, and the contact address readable in a browser), `curl -I http://app.<domain>` answering a redirect, and Web Push check.
  6. Creating the `age` key pair on the workstation, enabling `postit-backup.timer` with the off-VM copy, running the restore drill, and rolling upgrades (backup → check out the new tag and set the new `POSTIT_IMAGE` digest → recreate `postit-api` → recreate `postit-worker`). A rollback is the previous tag and digest.
  7. Moving to a cloud VPS later (switching Caddyfile to automatic HTTPS on `:443`, removing `postit-cloudflared`).
- **Update existing docs:** `docs/deployment.md` (link to `deploy/local-vm/README.md`, the remote bootstrap, the release image, where production secrets live, the `no-transform` header), `README.md` (vault section: `zitadel.env` files in the local-VM production, production out of the archive), the `vault` help text that waits for G1 to pick a secret store, `docs/configuration.md` (`rate_limit.email_events`), `docs/scripts.md` (`db migrate` and `--local-vm`), `docker/.env.example` (local-VM optional section), `deploy/env/production.env.example`, `.github/pull_request_template.md` (migration freeze rule), `AGENTS.md`, and `docs/contracts/03. publishing roadmap.md` (`As built (G1)` added when implemented).
- **Human verification file (`docs/plans/2027-01-02-g1-first-deployment-verification.md`):** pulls together every human check required to close G1:
  - Storing the production secrets in the password manager and the offline copy, and confirming that none came from `!ref/vault.7z`.
  - Confirming that the GHCR package is private and the VM's token is read-only.
  - Provisioning the local Linux VM, Cloudflare Tunnel, and edited legal pages (`G0 deferred` #1–2).
  - Public HTTPS checks from outside the LAN (`app.`, `api.`, `auth.`, `/legal/*` with the contact address readable, `http://` redirecting, trusted-proxy real IP in `audit_events`).
  - Zitadel identity emails and Web Push VAPID end-to-end checks (`docs/deployment.md` G1 checklists).
  - Pre-G1 live platform checks carried from `C4` (Discord/Slack webhooks + Slack image deletion check) and `C5` (Bluesky/Mastodon live posts, metadata check, Telegram 1,024-emoji caption probe).
  - VM reboot survival check and full backup + restore drill from the encrypted off-VM copy (both databases, both volumes, the configuration, and the secrets from the password manager), ending with a sign-in through Login V2 and an account whose sealed credential still opens.
  - Checks that other files hold with G1 as their trigger. Link to them and record each result in its own file:
    - `2026-11-27-consolidated-verification.md`: live alert and digest email, sign-up and set-password forms, rendering in real mail clients, one-click unsubscribe, real TLS and STARTTLS against a relay, and browser push services.
    - `2026-12-26-zitadel-upgrade-login-v2-verification.md`: Login V2 in production.
    - `2026-12-27-d6a-design-workspace-accounts-verification.md` entry 2: switching the mobile app between two hosts.
  - Registering the TikTok developer app and submitting its audit (`G0 deferred` #3).
  - Confirming `0001_InitialSchema.sql` is frozen once production holds data.

## Left to the builder

- Exact pinned tags for `caddy:2.x-alpine` and `cloudflare/cloudflared:<version>` verified from official registries at implementation time.
- Exact `sqlx-cli` version string in `db.sh` / `db.ps1` read from `backend/Cargo.toml` / `backend/Cargo.lock`.
- Exact test fixtures and helper structuring across `postit-api`, `postit-publishing`, `web/`, and `tests/scripts/`.
- Whether `postit-zitadel` merges `ZITADEL_FIRSTINSTANCE_*` env vars on top of `--steps /steps.yaml` on `v4.23.2` (verify with `docker compose` or a local Zitadel check during implementation; fall back to host-rendered `/srv/postit/zitadel/steps.yaml` outside git if not).
