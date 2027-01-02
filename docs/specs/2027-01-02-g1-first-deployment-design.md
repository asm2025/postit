# G1 First deployment: design

Date: 2027-01-02. Source: `docs/contracts/03. publishing roadmap.md` (phase G1) and `docs/contracts/04. infrastructure and tooling.md` (V1, V4). Terms are defined in `CONTEXT.md`. Decisions marked **(user)** were proposed to the user and approved on 2027-01-02. Decisions marked **(call)** are the designer's.

## Intent

G1 takes postit from a development-only stack to a real, public, zero-VPS-cost deployment on a local Linux VM that the household can use every day, and that mobile apps, OAuth callbacks, Slack image blocks, email unsubscribe links, and TikTok's audit can reach over public HTTPS. It also closes the pre-G1 deferred hardening fixes, moves production secrets out of the committed vault archive, adds `db migrate` ahead of freezing `0001_InitialSchema.sql`, adds a `v*`-tag release workflow to publish the production container image to GHCR, and extends `zitadel-bootstrap` so the operator configures the production Zitadel from their workstation.

## Goals

- Close all four pre-G1 deferred code items and add `no-transform` to `/legal/*` `Cache-Control` so Cloudflare does not obfuscate contact emails on legal pages:
  1. Separate per-IP `rate_limit.email_events` bucket for email click/open event recording.
  2. Reject NUL (`\u0000`) centrally in `ApiJson`, `ApiQuery`, and `ApiPath` with `422 validation_failed`.
  3. Validate that an email target's contact lists exist and belong to the owner on validate and delivery start (`ViolationCode::ContactListMissing`), and show deleted lists as removable rows in the web `AudiencePicker`.
  4. Independently cross-check the A2 vault sealed-column format test vector (`FORMAT_VECTOR`) against a standalone pure-RFC HKDF-SHA-256 and XChaCha20-Poly1305 implementation.
- Keep production secrets out of committed `!ref/vault.7z` (`vault.{sh,ps1}`), support `vault init production --local-vm` with a separate `zitadel` database role, add `db migrate <add|run|revert|info>` (`db.{sh,ps1}`), and support `--local-vm` in `compose.{sh,ps1}` and `doctor.{sh,ps1}` so operators never assemble `-f` chains by hand.
- Extend `cargo xtask zitadel-bootstrap` with a remote/production mode targeting a public HTTPS issuer URL using system root CAs, printing the project audience, OIDC client IDs, and `POSTIT__IDENTITY_MAIL__SIGNING_KEY` instead of modifying development files.
- Publish the host-neutral production `postit-server` image (default features, no `mock-agent`) to private GHCR (`ghcr.io/<owner>/postit-server`) on `v*` tags via `.github/workflows/release.yml`, pinned by immutable digest on the VM.
- Ship the complete local-VM recipe under `deploy/local-vm/`: Compose overlay (`docker-compose.local-vm.yml`), `Caddyfile`, Zitadel first-instance steps template (`zitadel-steps.yaml.example`), encrypted off-VM backup script (`backup.sh`) with systemd service/timer (`age` + `rclone`), and a step-by-step operations/hardening/restore runbook (`README.md`).
- Freeze `0001_InitialSchema.sql` once G1 goes live and carry G0's deferred public-URL and TikTok registration checks into G1's verification plan.

## Non-goals

- Cloud-provider Terraform, Kubernetes manifests, or managed-service provisioning (deferred until a cloud host is chosen; `docker/docker-compose.production.yml` and `postit-server` remain host-neutral).
- Android APK signing, distribution, or `/app/android/latest` (Phase G2).
- Custom Caddy plugins (such as `replace-response` for injecting dev login JS/CSS into Zitadel); stock `caddy:2-alpine` is used.
- Closing non-G1 deferred items (such as `chrono` replacement, email contact-page consent date formatting, or `email_events.link_index` for E3).
- Automating VM OS installation, Cloudflare account setup, or TikTok audit submission (operator-run from the runbook and `docs/developer-apps.md`).

## Anti-goals

- Packing production secrets into `!ref/vault.7z` or storing real production passwords/keys in git (including Zitadel's initial admin password in `steps.yaml`).
- Exposing `postit-api`'s internal `identity_mail` port (`44312`), Postgres (`5432`), or Caddy's HTTP listener to the public internet or host LAN.
- Trusting `X-Forwarded-For` from the whole Docker subnet or allowing clients to spoof `CF-Connecting-IP` around Cloudflare Tunnel.
- Storing the backup decryption private key on the VM (compromise of the VM must not decrypt off-VM backups).
- Silently succeeding a backup run when the off-VM copy fails, or silently succeeding an email campaign whose contact lists were deleted.
- Shipping `mock-agent` in the `v*`-tag release image.
- Opening sign-up on a public deployment without the operator asking for it.
- Leaving the bootstrap machine user's private key in a container log once first boot is done.

## Constraints

- `docker/docker-compose.production.yml` stays clean for operators bringing their own IdP and reverse proxy; local-VM additions live strictly in `deploy/local-vm/docker-compose.local-vm.yml`.
- Zitadel and Login V2 remain pinned to `v4.23.2` (matching development and D0c's identity-mail payload fixtures).
- Every operator script change ships in both Bash (`.sh`) and PowerShell (`.ps1`) twins with automated tests in `tests/scripts/` (no Docker required).
- `ViolationCode::ContactListMissing` is additive to `/api/v1`; regenerate `backend/openapi.json`, `web/src/api/schema.d.ts`, and `mobile/lib/api/` via `cargo xtask openapi` and keep web/mobile violation catalog completeness tests green.
- Adding `ContactListRepo::existing_ids` updates `backend/crates/data/.sqlx/` offline caches (`./db.sh prepare`).
- No new Rust crate dependencies for the vault vector cross-check or NUL rejection (keeps `cargo deny check` untouched).
- US English, lowercase `postit`, no `unwrap()`/`expect()`/`panic!()`/`unsafe` in Rust production code.

## Approaches

**Off-VM encrypted backup transport and encryption.**

| Approach | Trade-off |
|---|---|
| **A. `age` public-key encryption + `rclone` off-VM copy (user)** | The VM holds only the `age` public recipient key (cannot decrypt past backups); `rclone` supports SFTP to the operator's host machine as well as Cloudflare R2, Backblaze B2, S3, NAS, or Google Drive with one config line. |
| B. `age` + `rsync`/SSH | Zero `rclone` install, but ties the script to an SSH host and does not work with object storage like R2/B2 without rewriting. |
| C. `age` + mounted host/shared folder | Simple copy, but a compromised VM with read/write access to the mount can delete or overwrite off-VM backups. |

**Running Compose and Doctor with the local-VM overlay.**

| Approach | Trade-off |
|---|---|
| **A. Add `--local-vm` (`-LocalVm`) flag for `production` to `compose`, `vault`, and `doctor` (call)** | Keeps `AGENTS.md`'s rule ("never type the compose `-f` chain by hand"), ensures `compose up production --local-vm` preflights all five vault files, and lets `doctor check production --local-vm` validate the overlay's vault files and Compose variables. |
| B. Keep scripts unchanged and document raw `docker compose -f ...` commands | Smaller script diff, but breaks preflight/doctor checks and forces operators to type three `-f` flags by hand. |

**Independent sealed-column test vector cross-check.**

| Approach | Trade-off |
|---|---|
| **A. Pure-Rust standalone RFC 5869 (HKDF-SHA-256) + RFC 7539 / draft-irtf-cfrg-xchacha (HChaCha20 + ChaCha20-Poly1305) integration test in `backend/crates/vault/tests/` (call)** | Zero external dependencies, runs automatically in CI on every commit, shares zero crypto code with `hkdf` or `chacha20poly1305` crates, and verifies `FORMAT_VECTOR` byte-for-byte. |
| B. One-off Python script with PyNaCl/cryptography | Fast to write once, but requires Python packages in CI or becomes an unrun manual check. |

**Validating deleted contact lists.**

| Approach | Trade-off |
|---|---|
| **A. Add `ViolationCode::ContactListMissing` (`contact_list_missing`) checked on validate, publish, and worker start (call)** | Mirrors `MediaMissing`, gives both clients an exact plain-language message at `options.lists`, and fails a scheduled delivery cleanly if its list is deleted before send time. |
| B. Reuse `OptionNotAllowed` | No enum addition, but produces a confusing "must be one of" message with an empty allowed list. |

## Design details

### 1. Pre-G1 backend, API, and client fixes

- **Legal `no-transform` (`backend/crates/api/src/routes/legal.rs`):** change `LEGAL_CACHE_CONTROL` from `"public, max-age=300"` to `"public, max-age=300, no-transform"` so Cloudflare Email Address Obfuscation does not rewrite contact addresses on legal pages. Update `backend/crates/api/tests/legal.rs`.
- **Separate email events rate bucket (`postit-config`, `postit-api`):**
  - Add `email_events: RateBucket` to `RateLimitSettings` (`backend/crates/config/src/settings.rs`), validated in `validate_limits`, defaulting in `backend/config/default.toml` (and `loader.rs` baseline) to `rate_per_minute = 300`, `burst = 100`.
  - Add `pub email_events: KeyedLimiter<IpAddr>` to `Limits` (`backend/crates/api/src/state.rs`), wired into `Limits::new` and `Limits::retain_recent`.
  - Change `may_record` in `backend/crates/api/src/routes/public_email.rs` to check `state.limits.email_events` instead of `state.limits.ip`.
  - Test in `backend/crates/api/tests/public_email.rs` that exhausting `email_events` from one IP leaves `rate_limit.unauthenticated` untouched and keeps click/open links succeeding.
- **Central NUL rejection (`backend/crates/api/src/json.rs`):**
  - `ApiJson<T>`: read raw body bytes preserving `413 PayloadTooLarge`, reject any raw `0x00` byte with `422 validation_failed`, and if raw bytes contain a `\u0000` sequence, parse as `serde_json::Value` and walk all object keys and strings rejecting any actual `'\0'` char (so an escaped literal `\\u0000` passes cleanly). Then rebuild the request from the original bytes and pass it to `axum::Json`, which keeps its `Content-Type` check, duplicate-key and number handling, and the existing `safe_serde_detail` error handling. `T` is never built from the parsed `Value`.
  - `ApiQuery<T>`: if `parts.uri.query()` contains `%00`, parse query pairs via `url::form_urlencoded::parse` (already a `postit-api` dependency) and reject with `422 validation_failed` if any decoded key or value contains `'\0'`.
  - `ApiPath<T>`: inspect `axum::extract::RawPathParams`, whose values axum 0.8 has already percent-decoded; if any contains `'\0'`, reject with `422 validation_failed` before deserializing `T`. The text `%00` in a decoded value is a legitimate `%2500` and passes.
  - Keep existing contact CSV/multipart NUL checks intact. Test against an existing non-contact route (e.g., `PATCH /api/v1/accounts/{id}`) plus unit tests for raw NUL, `\u0000`, `\\u0000` (allowed), and query and path `%00` (refused) and `%2500` (allowed).
- **Deleted contact lists (`postit-core`, `postit-data`, `postit-publishing`, OpenAPI, `web/`, `mobile/`):**
  - Add `ContactListMissing => "contact_list_missing"` (params: `id` string) to `ViolationCode` in `backend/crates/core/src/validation/violation.rs`.
  - Add `ContactListRepo::existing_ids(conn: &mut PgConnection, scope: &OwnerScope, ids: &[ContactListId]) -> Result<HashSet<ContactListId>, DataError>` in `backend/crates/data/src/contacts.rs` and refresh `backend/crates/data/.sqlx/`.
  - Add `direct::validate_audience_lists(pool: &PgPool, scope: &OwnerScope, audience: &Audience) -> Result<Vec<Violation>, DataError>` in `backend/crates/publishing/src/direct.rs`, emitting one `ContactListMissing` violation at `options.lists` with `id` per missing/foreign list (preserving order, deduplicated).
  - Call `validate_audience_lists` in `PublishingService::check_targets_for`, `PublishingService::revalidate`, and `worker::revalidate` (failing the delivery with `revalidation_failed` containing `contact_list_missing` when a list disappears after scheduling).
  - Regenerate OpenAPI (`cargo xtask openapi`), add `contact_list_missing` to `web/src/i18n/en-US/violations.json` and `mobile/lib/l10n/app_en.arb` + `mobile/lib/ui/errors/violations.dart`.
  - In `web/src/features/email/AudiencePicker.tsx` (and `web/src/i18n/en-US/email.json`), once `lists.data` has loaded, render any selected list ID absent from `lists.data` as a checked removable row labeled "Deleted list" with destructive helper text (even if `lists.data` is empty), matching mobile's `audience_picker.dart`.
- **Vault test-vector cross-check (`backend/crates/vault/tests/format_vector_crosscheck.rs`):**
  - Implement minimal, self-contained pure-RFC SHA-256, HMAC-SHA-256, HKDF-SHA-256 (RFC 5869), HChaCha20, ChaCha20, Poly1305 (RFC 8439), and XChaCha20-Poly1305 in an integration test file (zero shared code with `hkdf`, `sha2`, or `chacha20poly1305` crates).
  - Independently derive the KEK, construct the AAD (`postit.vault.v1` length-prefixed framing), wrap the fixed DEK, encrypt `"vector"`, assert the assembled envelope matches `FORMAT_VECTOR` byte-for-byte, and verify `Vault::open` opens the independently produced bytes. Close the A2 item in `docs/deferred.md`.

### 2. Operator scripts (`vault`, `db`, `compose`, `doctor`)

All changes land in both `.sh` and `.ps1` twins (plus `scripts/lib/common.{sh,ps1}` and `tests/scripts/`):

- **`vault.{sh,ps1}` (plan 04 V1):**
  - `pack`: always exclude `production/` (`-xr!production`), with any flag: `--force` already means "drop files only the archive holds", so giving it a second meaning would publish production secrets during a routine cleanup. Also exclude `production/` when comparing archive vs working tree for dropped files.
  - `check`: ignore `production/` on both sides (archive and `!ref/vault/`).
  - `unpack`: exclude `production/` (`-xr!production`) when extracting so older archives never overwrite or resurrect live production secrets. The guard that refuses when `!ref/vault/` already holds files ignores `production/` as well.
  - `init`: exempt `production` from the archive-exists guard. Add `--local-vm` (`-LocalVm`), valid only with `production`: writes `postgres.env`, `postit.env`, `zitadel.env` (`ZITADEL_MASTERKEY` 32 chars, `ZITADEL_DATABASE_POSTGRES_ADMIN_USERNAME`/`PASSWORD` from `postgres.env`, and a separate `ZITADEL_DATABASE_POSTGRES_USER_USERNAME=zitadel` + random 43-char `ZITADEL_DATABASE_POSTGRES_USER_PASSWORD`), `zitadel-login.env` (`ZITADEL_SESSION_COOKIE_SECRET` 43 chars), and `cloudflared.env` (blank `TUNNEL_TOKEN=` placeholder for the operator to fill in).
- **`db.{sh,ps1}` (plan 04 V4):**
  - Add `db migrate <add|run|revert|info> [environment] [Name]` (or `db migrate add <Name>` and `db migrate <run|revert|info> [environment]`, defaulting `environment` to `development` for `run`/`revert`/`info`):
    - `add <Name>`: runs `sqlx migrate add -r <Name> --source backend/crates/data/migrations` (reversible `.up.sql` + `.down.sql`). No database needed.
    - `run` / `info` / `revert`: resolve `DATABASE_URL` from the environment first; for `development` only, fall back to `DATABASE_URL` in `!ref/vault/development/postgres.env` with the host rewritten to `127.0.0.1`, as `db prepare` does. It is already complete and percent-encoded. For `qa`/`production` without `DATABASE_URL`, refuse with a clear message explaining those databases publish no port and the server migrates on boot.
    - Guard: `revert production` is refused outright (production rolls forward); `run` against `qa`/`production` and `revert` against `qa` require retyping the environment name.
    - Missing `sqlx` fails with the exact pinned install command (`cargo install sqlx-cli --version 0.9.0 --no-default-features --features rustls,postgres --locked`).
- **`compose.{sh,ps1}` & `doctor.{sh,ps1}`:**
  - `compose_args` accepts an optional local-VM flag (`--local-vm` / `-LocalVm`, allowed only with `production`), appending `-f deploy/local-vm/docker-compose.local-vm.yml`. `up`, `down`, and `restart` for `production` without the flag refuse when the running `postit-postgres` was started with the overlay (read from its Compose config-file label), because they would recreate services without the overlay's settings.
  - `vault_files` includes `zitadel.env`, `zitadel-login.env`, and `cloudflared.env` when `production` + `--local-vm`.
  - `compose preflight` checks all five vault files for `production --local-vm` and refuses `up` unless `POSTIT_ZITADEL_STEPS_FILE`, or the default `/srv/postit/zitadel/steps.yaml`, is a regular file. Docker creates a missing bind source as an empty directory; Zitadel then logs only a warning and, on an empty database, creates its published default administrator on the public address. `doctor` makes the same check. For `production`, both scripts' hints point to the password manager and `vault init production`, never to `vault pack` or `vault unpack`.
  - `doctor check production --local-vm` validates all five vault files (including `ZITADEL_MASTERKEY` length == 32, `ZITADEL_SESSION_COOKIE_SECRET` >= 32, `ZITADEL_DATABASE_POSTGRES_USER_USERNAME` != `POSTGRES_USER`, `ZITADEL_DATABASE_POSTGRES_ADMIN_USERNAME`/`PASSWORD` equal to the login in `postgres.env`, non-empty `TUNNEL_TOKEN`, non-empty `POSTIT__IDENTITY_MAIL__SIGNING_KEY` as a WARN/FAIL note before/after bootstrap, and `POSTIT_DOMAIN`, `POSTIT_IMAGE`, and `POSTIT_OIDC_CLIENT_ID` in `docker/.env`; it fails while `POSTIT_OIDC_AUDIENCE` is the first-boot placeholder `pending-bootstrap`, and warns when `POSTIT_BOOTSTRAP_ADMIN_EMAIL` or a mobile client ID is unset). Note: `POSTIT__IDENTITY_MAIL__SIGNING_KEY` is populated after step 1 of first boot, so `doctor` warns (or reports clearly) if missing rather than blocking step 1, or checks it with a clear fix pointing to `zitadel-bootstrap`.

### 3. Remote `cargo xtask zitadel-bootstrap`

Extend `backend/xtask/src/zitadel_bootstrap.rs` and `main.rs` so the existing zero-flag development invocation works identically, while remote mode accepts explicit flags (or env vars):

- `--env <development|qa|production>` (default `development`; it replaces `POSTIT_ENV` here, the second-factor default included)
- `--issuer <https://auth.example.com>` (required outside development)
- `--app-url <https://app.example.com>` (required outside development)
- `--api-url <https://api.example.com>` (required outside development). All three URLs are reduced to their origin; a path, query, fragment, or user name is refused.
- `--machine-key <path>` (path to the `postit-bootstrap` JSON key captured from the remote Zitadel container's first-boot logs; required outside development)
- `--identity-mail-url <url>` (default in remote mode: `http://172.30.0.21:44312/internal/identity-mail`, the fixed address the overlay gives `postit-api`. Zitadel resolves a host name when it creates the provider and refuses the call when the lookup fails; `postit-api` is not running at that point, because it needs the project ID this command creates.)
- `--check` (verifies remote Zitadel without mutating)

Behavior differences in remote mode (`env != development`):
- Uses system root CAs (`extra_ca_files: vec![]`), never reads `docker/shared/nginx/certs/postit-dev-ca.crt` or `docker logs`.
- Keeps self-registration off unless `ZITADEL_ALLOW_REGISTRATION=true` is set in the shell (development keeps it on). `docker/.env` is not read in remote mode.
- Never reads/writes `backend/config/local.toml`, never reads/writes `!ref/vault/development/postit.env`, never creates `member@postit.com`, and never registers the dev Papercut SMTP provider (`host.docker.internal`).
- Sets `devMode: false` on `postit-app`, registers `https://<app>/auth/callback` (and Swagger redirect only if `--include-swagger` is passed; off by default in production), registers mobile native apps with `postit-qa://` (qa) or `postit://` (production), sets `defaultRedirectUri` to `https://<app>/`, enforces MFA by default (`ZITADEL_FORCE_MFA=false` overrides), and applies English message texts, Login V2 settings, and branding.
- For the HTTP identity-mail provider: creates/activates it pointing at `--identity-mail-url` and prints `POSTIT__IDENTITY_MAIL__SIGNING_KEY=<key>` once to stdout (with a note to paste it into `!ref/vault/production/postit.env` and the password manager). If the provider already exists and is active, does not rotate the key unless `--rotate-identity-mail-key` is passed.
- Prints the ready-to-copy `docker/.env` lines (`POSTIT_OIDC_AUDIENCE`, `POSTIT_OIDC_CLIENT_ID`, `POSTIT_OIDC_ANDROID_CLIENT_ID`, `POSTIT_OIDC_IOS_CLIENT_ID`), the names the Compose files interpolate.

### 4. GHCR release workflow (`.github/workflows/release.yml`)

- Triggered on tag push `v*` (and `workflow_dispatch`, a dry run that never pushes and is tagged only `sha-<short-sha>`, because a branch name may hold a `/`).
- Permissions: `contents: read`, `packages: write`, `actions: read`.
- Refuses to publish a tagged commit that has no successful `ci.yml` run.
- Runs `docker/build-push-action@v6` against `docker/server.Dockerfile` with empty `CARGO_FEATURES` (production build: default agents + `ffprobe`, never `mock-agent`).
- Pushes to `ghcr.io/${{ github.repository_owner }}/postit-server` (lowercased owner) with tags `<semver>` (from tag without leading `v`, plus exact tag `v*`) and `sha-<short-sha>`.
- Writes the immutable `ghcr.io/<owner>/postit-server@sha256:...` digest to the workflow job summary (`$GITHUB_STEP_SUMMARY`) so the operator pins `POSTIT_IMAGE` by digest on the VM.

### 5. Local-VM deployment recipe (`deploy/local-vm/`)

- **`deploy/local-vm/docker-compose.local-vm.yml`:** Compose overlay layered on `docker/docker-compose.yml` and `docker/docker-compose.production.yml`. Compose resolves its relative paths from `docker/`, the directory of the first `-f` file, so they are written `../!ref/...` and `../deploy/local-vm/...`. The four long-running services it adds use `restart: unless-stopped`, so they come back after a reboot:
  - `postit-postgres`: unchanged. `start-from-init` creates the `zitadel` role, database, and grant itself with the admin login and skips what exists, so no init script is needed and Postgres never receives `ZITADEL_MASTERKEY`.
  - `postit-api` and `postit-worker`: `POSTIT_IMAGE` is required and `build` is reset, so the VM pulls by digest and never builds.
  - `postit-zitadel-volume-init`: one-shot `chown 1000:1000 /login-client` on `postit-zitadel-login-pat` volume (matching dev).
  - `postit-zitadel`: `ghcr.io/zitadel/zitadel:v4.23.2`, `start-from-init --masterkeyFromEnv --tlsMode external --steps /steps.yaml`, `env_file` `zitadel.env`, `ZITADEL_EXTERNALDOMAIN: auth.${POSTIT_DOMAIN:?...}`, `ZITADEL_EXTERNALPORT: "443"`, `ZITADEL_EXTERNALSECURE: "true"`, `ZITADEL_TLS_ENABLED: "false"`, `ZITADEL_HTTPCLIENT_DENYLIST: "169.254.0.0/16"`, mounts `${POSTIT_ZITADEL_STEPS_FILE:-/srv/postit/zitadel/steps.yaml}:/steps.yaml:ro` and `postit-zitadel-login-pat:/login-client`.
  - `postit-zitadel-login`: `ghcr.io/zitadel/zitadel-login:v4.23.2`, `env_file` `zitadel-login.env`, `postit-zitadel-login-pat:/login-client:ro`, `ZITADEL_API_URL: http://postit-zitadel:8080`, `NEXT_PUBLIC_BASE_PATH: /ui/v2/login`, `ZITADEL_SERVICE_USER_TOKEN_FILE: /login-client/login-client.pat`, `CUSTOM_REQUEST_HEADERS: "Host:auth.${POSTIT_DOMAIN:?...},X-Forwarded-Proto:https"`, `EMAIL_VERIFICATION: "true"`.
  - `postit-api`: fixed IPv4 `172.30.0.21` on `postit-net` (the webhook address), adds `POSTIT__IDENTITY_MAIL__ENABLED: "true"`, `POSTIT__IDENTITY_MAIL__BIND: "0.0.0.0:44312"` (not published to host), overrides `POSTIT__SERVER__TRUSTED_PROXIES: "[${POSTIT_TRUSTED_PROXIES:-172.30.0.20/32}]"`, and passes optional `POSTIT__PUSH__ENABLED`, `POSTIT__PUSH__VAPID_SUBJECT`, `POSTIT__AUTH__OIDC__CLIENT_ID`, `POSTIT__AUTH__OIDC__ANDROID_CLIENT_ID`, `POSTIT__AUTH__OIDC__IOS_CLIENT_ID` from `POSTIT_PUSH_*` and `POSTIT_OIDC_*` in `docker/.env` (with `postit-worker` also receiving the push settings so the worker can send push notifications).
  - `postit-caddy`: `caddy:2-alpine`, fixed IPv4 `172.30.0.20` on `postit-net`, no host ports published, mounts `../deploy/local-vm/Caddyfile:/etc/caddy/Caddyfile:ro`, passes `POSTIT_DOMAIN`.
  - `postit-cloudflared`: `cloudflare/cloudflared:latest` (pinned to a specific release tag, e.g., `2026.x.y`, checked at implementation time), `command: tunnel --no-autoupdate run`, `env_file` `cloudflared.env`, joins `postit-net`, depends on `postit-caddy`.
  - Volume `postit-zitadel-login-pat`.
- **`deploy/local-vm/Caddyfile`:**
  - `auto_https off` (Cloudflare Tunnel terminates public TLS; Caddy listens on `:80` inside `postit-net` only).
  - Redirects any request arriving with `X-Forwarded-Proto: http` to `https://{host}{uri}` (`308`).
  - Sets `Strict-Transport-Security "max-age=31536000"` on `app.`, `api.`, and `auth.` responses.
  - Routes:
    - `http://app.{$POSTIT_DOMAIN}` -> `reverse_proxy postit-api:8082` with `header_up X-Forwarded-For {http.request.header.CF-Connecting-IP}` and `header_up X-Forwarded-Proto https`.
    - `http://api.{$POSTIT_DOMAIN}` -> `reverse_proxy postit-api:8080` with the same `X-Forwarded-For` / `X-Forwarded-Proto` headers.
    - `http://auth.{$POSTIT_DOMAIN}` -> `/ui/v2/login*` to `postit-zitadel-login:3000`, everything else to `postit-zitadel:8080` (with `Host` preserved and `X-Forwarded-Proto https`).
- **`deploy/local-vm/zitadel-steps.yaml.example`:** first-instance Zitadel template with placeholders for admin email/password (`Email.Verified: true`, which postit's bootstrap admin rule needs, and `PasswordChangeRequired: true`), `login-client` machine user (`Pat.ExpirationDate`), and `postit-bootstrap` machine user. The live copy is owned by user 1000 with mode `600`, because Zitadel runs as that user.
- **`deploy/local-vm/backup.sh` + `postit-backup.service` + `postit-backup.timer`:**
  - Reads `/etc/postit/backup.env` (`POSTIT_REPO`, `POSTIT_BACKUP_STAGE`, `AGE_RECIPIENT`, `RCLONE_REMOTE`, `POSTIT_LEGAL_DIR`, `RETENTION_DAYS`, `REMOTE_RETENTION_DAYS`).
  - Dumps both `postit` and `zitadel` databases via `docker exec postit-postgres pg_dump -Fc`, archives the `postit_postit-media` (excluding `.parts/`) and `postit_postit-zitadel-login-pat` volumes (the names Compose gives them; the script fails when either does not exist, because `docker run -v` would create it empty), and includes non-secret host config (`docker/.env`, legal Markdown files; not `steps.yaml`, which may hold the initial password and is rebuilt from the template; live vault secrets are NOT backed up beside DB dumps per plan 01).
  - Tars and encrypts with `age -r "$AGE_RECIPIENT"` into a timestamped `.tar.age` archive, verifies the ciphertext file is non-empty, copies it off-VM with `rclone copy` (strict `set -euo pipefail`: a failed copy exits non-zero so systemd records failure), cleans up staging temp files on every exit path, and prunes archives past retention, local (14 days) and off-VM (90 days, or `0` to leave it to the storage's lifecycle rule).
  - `postit-backup.timer` runs daily with randomized delay and `Persistent=true`.
- **`deploy/local-vm/README.md`:** end-to-end operator runbook covering VM sizing/hardening (Ubuntu/Debian >= 4 GB RAM, Docker, UFW, unattended-upgrades, `age`, `rclone`), secrets layout (`vault init production --local-vm` + password manager + offline encrypted copy), Cloudflare Tunnel setup (three public hostnames to `http://postit-caddy:80`), legal pages setup, two-step first boot (identity side first with a placeholder audience -> machine key captured, then the container recreated so its log no longer holds the key -> `zitadel-bootstrap` from workstation -> full stack up), closed sign-up and how to open it, Web Push setup (`vault init` already made the VAPID key), SMTP relay + SPF/DKIM/DMARC guidance, scheduled backups + off-VM restore drill (exact commands; Zitadel's database is restored and checked before its first start and keeps `zitadel` as owner; an empty `steps.yaml` is created by hand, because the backup leaves it out), digest-pinned upgrades, and migration freeze.

### 6. Documentation & verification

- Update `docs/configuration.md` (`rate_limit.email_events`, `POSTIT_DOMAIN`, `POSTIT_ZITADEL_STEPS_FILE`), `docs/deployment.md` (link to `deploy/local-vm/README.md`, note `no-transform` on legal pages, note production vault exclusion), `docs/scripts.md` (`vault` production exclusion & `--local-vm`, `db migrate`, `compose --local-vm`, `doctor --local-vm`), `README.md`, `AGENTS.md`, `docs/contracts/03. publishing roadmap.md` (`As built (G1)`), `docs/contracts/04. infrastructure and tooling.md` (mark V1 production exclusion and V4 `db migrate` built), and `docs/deferred.md` (close the A2 vault vector item).
- Mark the resolved entries in `docs/plans/2026-10-30-c1-c2-contacts-email-agent-deferred.md` and `docs/plans/2026-12-29-d6c2-contacts-email-deferred.md`.
- Write `docs/plans/2027-01-02-g1-first-deployment-verification.md` covering all human/operator checks: VM bootstrap & two-step first boot, G0 deferred legal-text edit + public-URL `200` check + TikTok developer-app registration and audit request, Web Push + identity-mail + SMTP test, trusted-proxy real-IP audit check, reboot survival, the package's visibility, a large upload through the tunnel, and the full restore drill from an off-VM `age`-encrypted backup. It also links every earlier verification entry whose trigger is G1.

## Left to the builder

- Exact `rclone` remote configuration examples in `deploy/local-vm/README.md` (SFTP to host OS and Cloudflare R2 / Backblaze B2).
- Pinning the current stable `cloudflare/cloudflared` image tag in `deploy/local-vm/docker-compose.local-vm.yml`.
- Exact error/help wording in `vault.{sh,ps1}`, `db.{sh,ps1}`, `compose.{sh,ps1}`, and `doctor.{sh,ps1}` matching existing script conventions.
