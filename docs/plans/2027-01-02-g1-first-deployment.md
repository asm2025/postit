# G1 First deployment Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Deliver the local-VM production deployment recipe, GHCR `v*`-tag release workflow, remote `zitadel-bootstrap`, vault production isolation + `db migrate` + `--local-vm` operator scripts, and all pre-G1 hardening fixes so postit can run publicly over HTTPS via Cloudflare Tunnel.

**Architecture:** Pre-G1 application fixes land cleanly in `postit-config`, `postit-core`, `postit-data`, `postit-publishing`, `postit-api`, `postit-vault`, `web/`, and `mobile/` without touching host assumptions. Operator tooling (`vault`, `db`, `compose`, `doctor` in `.sh`/`.ps1` twins) adds production vault isolation, `db migrate`, and `--local-vm` overlay awareness, while `cargo xtask zitadel-bootstrap` gains a remote HTTPS mode. The local-VM stack lives strictly under `deploy/local-vm/` (Compose overlay, `Caddyfile`, Zitadel steps template, `age` + `rclone` backup script + systemd units, and runbook), keeping `docker/docker-compose.production.yml` and the GHCR `postit-server` image host-neutral.

**Tech Stack:** Rust 2024 (`axum`, `sqlx`, `governor`, `utoipa`, `reqwest`), React + TypeScript + Vitest (`web/`), Flutter 3.50.1 (`mobile/`), Bash + PowerShell operator scripts, Docker Compose v2, Caddy 2, Zitadel v4.23.2, `cloudflared`, `age`, `rclone`, GitHub Actions.

**Spec:** `docs/specs/2027-01-02-g1-first-deployment-design.md` (read with `docs/contracts/03. publishing roadmap.md` Phase G1 and `docs/contracts/04. infrastructure and tooling.md` V1 & V4).

**Work branch:** `feat/g1-first-deployment`. Every subagent dispatch that edits code must name and use this work branch.

## Global Constraints

- US English in code, copy, scripts, docs, and commits. Product name is always lowercase `postit`; address users as "you", never "we"; no emoji in UI or templates.
- No `unwrap()`, `expect()`, `panic!()`, or `unsafe` in Rust production code (`[workspace.lints]`).
- No new Rust crate dependencies (keeps `cargo deny check` green without modifying `backend/deny.toml`).
- Every operator script change ships in both `.sh` and `.ps1` twins (`scripts/lib/common.{sh,ps1}`, `vault.{sh,ps1}`, `db.{sh,ps1}`, `compose.{sh,ps1}`, `doctor.{sh,ps1}`) and passes `bash tests/scripts/run.sh`.
- Run Rust checks from `backend/`: `cargo fmt --check`, `cargo clippy --workspace --all-targets --all-features -- -D warnings`, `cargo check --workspace --all-targets`, targeted `cargo test` per task, and full `cargo test --workspace` once in "Finishing the branch".
- After adding a `sqlx::query*!` macro in `postit-data`, refresh `backend/crates/data/.sqlx/` via `./db.sh prepare` (or `cargo sqlx prepare -- --all-targets --all-features` against a migrated scratch database) and verify `SQLX_OFFLINE=true cargo check --workspace --all-targets`.
- After adding `ViolationCode::ContactListMissing`, regenerate `backend/openapi.json`, `web/src/api/schema.d.ts`, and `mobile/lib/api/` via `cargo xtask openapi`, and verify with `cargo xtask openapi --check`. Never edit generated client files by hand.
- Run web checks from `web/`: `pnpm typecheck`, `pnpm lint`, `pnpm format:check`, `pnpm test`, `pnpm build`.
- Run mobile checks from `mobile/`: `flutter gen-l10n` after editing `app_en.arb`, `dart format --output=none --set-exit-if-changed lib/main.dart lib/data lib/state lib/ui test integration_test`, `flutter analyze`, `flutter test`.
- Keep `docker/docker-compose.production.yml` clean for operators who bring their own IdP and reverse proxy; all local-VM services and settings live in `deploy/local-vm/docker-compose.local-vm.yml`.
- Zitadel and Login V2 remain pinned to `v4.23.2`. Never put real production passwords, tokens, or vault secrets in git or in `!ref/vault.7z`.
- All four pre-G1 deferred entries are pulled into this plan: `rate_limit.email_events` and NUL rejection (`docs/plans/2026-10-30-c1-c2-contacts-email-agent-deferred.md`), deleted contact lists (`docs/plans/2026-12-29-d6c2-contacts-email-deferred.md`), and the sealed-column format vector cross-check (`docs/deferred.md`).

## Review Focus

1. **NUL escape false positives and `413` preservation:** a JSON body carrying literal `\\u0000` (an escaped backslash, not a NUL char) must succeed; raw `0x00`, `\u0000` in any string value or object key, and `%00` in query or path parameters must return `422 validation_failed` without echoing input; a double-encoded `%2500` must succeed, because it decodes to the text `%00`; an oversized JSON body must still return `413 payload_too_large`. (Task 1)
2. **Email click/open traffic isolating unauthenticated limits:** exhausting `rate_limit.email_events` from one IP must keep serving `303` click redirects and `200` open pixels while leaving `rate_limit.unauthenticated` unspent for that IP. (Task 1)
3. **Deleted or foreign contact lists at draft and send time:** validating, publishing, or starting a scheduled direct delivery whose contact list was deleted (or belongs to another owner) must never succeed with zero recipients; it must fail with `contact_list_missing` on `options.lists`, and the web `AudiencePicker` must render removable deleted-list rows even when zero active lists remain. (Task 2)
4. **Production secrets isolation in `vault`:** `vault pack` must omit `production/` always, `--force` and `--new-password` included, `vault check` must ignore `production/`, `vault unpack` must skip `production/` even from an older archive that contains it, and `vault init production --local-vm` must create a distinct non-superuser `zitadel` runtime role separate from `postgres`. (Task 4)
5. **Destructive migration guards in `db migrate`:** `db migrate revert production` must always be refused (even with `DATABASE_URL` set); `run`/`revert`/`info` against `qa` or `production` without `DATABASE_URL` must refuse without touching containers; `run` on `qa`/`production` and `revert` on `qa` must require retyping the environment name. (Task 5)
6. **Backup failure propagation and staging cleanup:** `deploy/local-vm/backup.sh` must exit non-zero if `rclone copy` fails, must never include `!ref/vault/production/` secrets in the archive, and must remove its unencrypted staging directory on both success and failure. (Task 7)
7. **First boot can be completed in the documented order:** the identity side must start before the project ID exists (placeholder audience), the bootstrap must create the webhook provider while `postit-api` is down (an IP address in `--identity-mail-url`, because Zitadel resolves a host name when it creates the provider and refuses the call when the lookup fails), and every line the bootstrap prints must be a variable the overlay reads (`POSTIT_OIDC_*`). (Tasks 6, 7)
8. **A missing Zitadel steps file is refused before Docker sees it:** Docker creates a missing bind source as an empty directory. Zitadel v4.23.2 then only logs a warning and, on an empty database, creates its built-in default administrator (`zitadel-admin@zitadel.auth.<domain>`, with the password published in Zitadel's own defaults) on a public address (both reproduced on 2027-01-02). `compose up production --local-vm` must exit 1 before it calls Docker when the steps file is not a regular file. (Tasks 5, 7)
9. **Backups hold real data:** Compose prefixes volume names with the project (`postit_postit-media`), and `docker run -v <wrong name>` creates an empty volume without an error, so `backup.sh` must prove each volume exists before it archives it. (Task 7)
10. **Overlay paths and the forgotten flag:** every relative path in the overlay must resolve inside the checkout (Compose resolves them from `docker/`, the directory of the first `-f` file), and `compose up|down|restart production` without `--local-vm` must refuse while the running stack was started with the overlay. (Tasks 5, 7)

## File Structure

| Area | Files |
|---|---|
| Pre-G1 API hardening | `docs/configuration.md` (the new setting's row), `backend/crates/config/src/{settings.rs,loader.rs}`, `backend/config/default.toml`, `backend/crates/api/src/{state.rs,json.rs,testkit.rs}`, `backend/crates/api/src/routes/{legal.rs,public_email.rs}`, `backend/crates/api/tests/{legal.rs,public_email.rs,hardening.rs}` |
| Deleted contact lists | `backend/crates/core/src/validation/violation.rs`, `backend/crates/data/src/contacts.rs`, `backend/crates/data/.sqlx/*`, `backend/crates/publishing/src/{direct.rs,service.rs,worker.rs}`, `backend/crates/publishing/tests/*`, `backend/openapi.json`, `web/src/api/schema.d.ts`, `web/src/i18n/en-US/{violations.json,email.json}`, `web/src/features/email/{AudiencePicker.tsx,AudiencePicker.test.tsx}`, `mobile/lib/api/*`, `mobile/lib/l10n/app_en.arb`, `mobile/lib/l10n/gen/*`, `mobile/lib/ui/errors/violations.dart` |
| Vault vector cross-check | `backend/crates/vault/tests/format_vector_crosscheck.rs`, `docs/deferred.md` |
| Operator scripts | `scripts/lib/common.{sh,ps1}`, `vault.{sh,ps1}`, `db.{sh,ps1}`, `compose.{sh,ps1}`, `doctor.{sh,ps1}`, `tests/scripts/{vault.sh,vault_init.sh,db.sh,compose.sh,doctor.sh}` |
| Remote bootstrap & CI | `backend/xtask/src/{main.rs,zitadel_bootstrap.rs}`, `.github/workflows/release.yml` |
| Local-VM recipe | `deploy/local-vm/{docker-compose.local-vm.yml,Caddyfile,zitadel-steps.yaml.example,backup.sh,backup.env.example,postit-backup.service,postit-backup.timer,README.md}`, `docker/.env.example`, `tests/scripts/backup.sh` |
| Docs & verification | `docs/configuration.md`, `docs/deployment.md`, `docs/scripts.md`, `README.md`, `AGENTS.md`, `docs/contracts/{03. publishing roadmap.md,04. infrastructure and tooling.md}`, `docs/plans/{2026-10-30-c1-c2-contacts-email-agent-deferred.md,2026-12-29-d6c2-contacts-email-deferred.md,2027-01-02-g1-first-deployment-verification.md}` |

---

### Task 1: Pre-G1 API hardening — legal `no-transform`, `rate_limit.email_events`, and central NUL rejection

**Files:**
- Modify: `backend/crates/config/src/settings.rs`, `backend/crates/config/src/loader.rs`, `backend/config/default.toml`, `backend/crates/api/src/state.rs`, `backend/crates/api/src/json.rs`, `backend/crates/api/src/testkit.rs`, `backend/crates/api/src/routes/legal.rs`, `backend/crates/api/src/routes/public_email.rs`, `backend/crates/api/tests/legal.rs`, `backend/crates/api/tests/public_email.rs`, `backend/crates/api/tests/hardening.rs`, `docs/configuration.md`

**Interfaces:**
- Produces in `postit-config` (`settings.rs`):
  - `RateLimitSettings.email_events: RateBucket` (default in `default.toml` & `loader.rs` baseline: `rate_per_minute = 300`, `burst = 100`; validated non-zero in `validate_limits`).
- Produces in `postit-api`:
  - `Limits.email_events: KeyedLimiter<IpAddr>` in `state.rs` (initialized in `Limits::new`, pruned in `Limits::retain_recent`).
  - `LEGAL_CACHE_CONTROL` in `routes/legal.rs`: `"public, max-age=300, no-transform"`.
  - `ApiJson<T>`, `ApiQuery<T>`, and `ApiPath<T>` in `json.rs` reject decoded NUL characters (`'\0'`) with `422 validation_failed` (`detail: "input must not contain NUL characters"`), while preserving `413 payload_too_large`, `Content-Type` validation, `safe_serde_detail`, and escaped literal `\\u0000`.

- [ ] **Step 1: Write failing tests for `rate_limit.email_events`, legal `no-transform`, and NUL rejection**

1. In `backend/crates/config/src/loader.rs`:
   - Add `email_events_bucket_defaults`: asserts `settings.rate_limit.email_events` defaults to `rate_per_minute == 300`, `burst == 100`.
   - Add `"email_events"` to `zero_rate_is_refused_for_new_buckets`.
2. In `backend/crates/api/tests/legal.rs`:
   - Update configured-page assertions (`200` and `304`) to expect `Cache-Control: public, max-age=300, no-transform`.
3. In `backend/crates/api/tests/public_email.rs`:
   - Add `clicks_exhausting_email_events_do_not_drain_unauthenticated_bucket`: configure `email_events` with small burst (e.g., `rate_per_minute = 1, burst = 1`) and `unauthenticated` with `rate_per_minute = 1, burst = 1`; send three valid click requests from the same IP; assert all three still answer `303` to the destination, only the first records a `Clicked` event, and a subsequent unauthenticated request from the same IP (e.g., `GET /api/v1/auth/config` or an invalid token) is NOT rate-limited (`!= 429`).
   - Change `over_limit_click_redirects_without_recording` to tighten `email_events` (`rate_per_minute = 1, burst = 2`) through its own helper, `tight_events`: it asserts that 2 of 6 clicks record, which `unauthenticated` no longer decides. Leave `tight` on `unauthenticated` for `bad_tokens_penalize_the_ip` and `good_tokens_are_never_limited`.
4. In `backend/crates/api/src/json.rs` (`#[cfg(test)] mod tests`):
   - Add unit tests for `ApiJson`, `ApiQuery`, and `ApiPath`:
     - `api_json_rejects_raw_nul_and_unicode_nul_in_value_and_key` -> `422 validation_failed`, detail does not echo payload.
     - `api_json_accepts_escaped_backslash_u0000_literal` -> `{"name":"\\u0000"}` deserializes to `r"\u0000"`.
     - `api_json_preserves_413_and_missing_content_type`.
     - `api_json_keeps_axum_errors_when_the_body_holds_an_escape`: a body that contains `\\u0000` and also repeats a struct field, or misses one, gets the same `detail` as the same body without the escape.
     - `api_query_rejects_percent_encoded_nul` -> `?q=a%00b` returns `422 validation_failed`; `?q=hello` and `?q=a%2500b` (the text `a%00b`) succeed.
     - `api_path_rejects_percent_encoded_nul` -> path param with `%00` returns `422 validation_failed`; `a%2500b` succeeds and reaches the handler as `a%00b`. Send both through a `Router`, because axum fills the path parameters while it routes.
5. In `backend/crates/api/tests/hardening.rs`:
   - Add `non_contact_route_rejects_nul_with_422_instead_of_500`: send `PATCH /api/v1/accounts/{id}` (or `PUT /api/v1/brand-profile`) with `{"business_description":"hello\u0000world"}` as an authenticated user and assert `422` with `code == "validation_failed"`.

- [ ] **Step 2: Run the targeted tests to verify they fail**

Run from `backend/`:
```sh
cargo test -p postit-config email_events
cargo test -p postit-api --test legal --test public_email --test hardening
cargo test -p postit-api --lib json::tests
```
Expected: FAIL (missing `email_events`, missing `no-transform`, NUL accepted/500).

- [ ] **Step 3: Implement `rate_limit.email_events`, legal `no-transform`, and central NUL rejection**

1. `backend/crates/config/src/settings.rs`, `loader.rs`, `backend/config/default.toml`: add `pub email_events: RateBucket` to `RateLimitSettings`, check it in `validate_limits`, and add `[rate_limit.email_events]` (`rate_per_minute = 300`, `burst = 100`) to `default.toml` and `loader.rs`'s `BASELINE`. In the same step add the setting's rows to the `rate_limit` table of `docs/configuration.md` (`POSTIT__RATE_LIMIT__EMAIL_EVENTS__RATE_PER_MINUTE` and `__BURST`, per IP, used only to record email clicks and opens): `every_setting_is_in_the_reference` (`backend/crates/config/tests/reference_doc.rs`) fails without them.
2. `backend/crates/api/src/state.rs` & `routes/public_email.rs`: add `pub email_events: KeyedLimiter<IpAddr>` to `Limits`, initialize in `Limits::new`, prune in `Limits::retain_recent`, and switch `may_record` from `state.limits.ip` to `state.limits.email_events`. `backend/crates/api/src/testkit.rs` builds `RateLimitSettings` as a struct literal: add `email_events: generous()` there, or no `postit-api` test compiles.
3. `backend/crates/api/src/routes/legal.rs`: set `LEGAL_CACHE_CONTROL = "public, max-age=300, no-transform"`.
4. `backend/crates/api/src/json.rs`:
   - `ApiJson<T>`: read the body, scan it, then hand the original bytes back to `axum::Json`, so its `Content-Type` check, its errors, and the existing rejection mapping stay as they are. Split the request with `into_parts`, read `Bytes::from_request(Request::from_parts(parts.clone(), body), state)` (map its rejection exactly as the current `BytesRejection` arms do: `413`, else `422`), then:
     - a raw `0x00` byte is refused at once;
     - when the bytes contain `\u0000`, parse them as `serde_json::Value` and walk every key and string value for `'\0'`. A hit is refused. When that parse fails, go on: the next step reports the malformed body;
     - call `axum::Json::<T>::from_request(Request::from_parts(parts, Body::from(bytes)), state)` and keep today's `match`.

     Never build `T` from the parsed `Value`: it has already dropped duplicate keys and converted numbers, and its errors lack the text `safe_serde_detail` cuts on.
   - Implement `ApiQuery<T>`: check `parts.uri.query()` for `%00`; on a hit, decode pairs with `url::form_urlencoded::parse` (already in `postit-api`) and reject with `422 validation_failed` if any decoded key or value contains `'\0'`; then run `axum::extract::Query::<T>::from_request_parts`.
   - Implement `ApiPath<T>`: read `axum::extract::RawPathParams::from_request_parts` and reject with `422 validation_failed` when any value contains `'\0'`, before calling `axum::extract::Path::<T>::from_request_parts`. In spite of its name, axum 0.8 has already percent-decoded these values, so do not look for `%00` in them: that text is what a legitimate `%2500` decodes to. When `RawPathParams` itself fails, go on to `Path`, whose rejection is already mapped.

- [ ] **Step 4: Run tests and verify they pass**

Run from `backend/`:
```sh
cargo test -p postit-config
cargo test -p postit-api --lib json::tests
cargo test -p postit-api --test legal --test public_email --test hardening
```
Expected: PASS.

- [ ] **Step 5: Commit Task 1**

```sh
git add backend/config/default.toml backend/crates/config backend/crates/api docs/configuration.md
git commit -m "feat(api): add email_events rate limit, legal no-transform, and central NUL rejection"
```

---

### Task 2: Deleted contact-list validation across core, data, publishing, OpenAPI, web, and mobile

**Files:**
- Modify: `backend/crates/core/src/validation/violation.rs`, `backend/crates/data/src/contacts.rs`, `backend/crates/publishing/src/{direct.rs,service.rs,worker.rs}`, `web/src/i18n/en-US/{violations.json,email.json}`, `web/src/features/email/{AudiencePicker.tsx,AudiencePicker.test.tsx}`, `mobile/lib/l10n/app_en.arb`, `mobile/lib/ui/errors/violations.dart`
- Regenerate: `backend/crates/data/.sqlx/*`, `backend/openapi.json`, `web/src/api/schema.d.ts`, `mobile/lib/api/*`, `mobile/lib/l10n/gen/*`
- Test: `backend/crates/data/tests/*`, `backend/crates/publishing/tests/*`, `backend/crates/api/tests/*`, `web/src/features/email/AudiencePicker.test.tsx`, `web/src/i18n/violations.test.ts`, `mobile/test/ui/l10n_test.dart`

**Interfaces:**
- Produces in `postit-core` (`violation.rs`):
  - `ViolationCode::ContactListMissing => "contact_list_missing"` (params: `id` string, path: `options.lists`).
- Produces in `postit-data` (`contacts.rs`):
  - `ContactListRepo::existing_ids(conn: &mut PgConnection, scope: &OwnerScope, ids: &[ContactListId]) -> Result<HashSet<ContactListId>, DataError>` (requires `Capability::View`, returns subset of `ids` owned by `scope.owner`).
- Produces in `postit-publishing` (`direct.rs`):
  - `pub async fn validate_audience_lists(pool: &PgPool, scope: &OwnerScope, audience: &Audience) -> Result<Vec<Violation>, DataError>` (returns one `Violation::new(ViolationCode::ContactListMissing).at("options.lists").param("id", id.to_string())` per missing or foreign list ID, deduplicated in input order).

- [ ] **Step 1: Write failing backend tests for missing/foreign contact lists**

1. In `backend/crates/data/src/contacts.rs` (or `backend/crates/data/tests/`): test `ContactListRepo::existing_ids` returns only existing lists belonging to `scope.owner` (excludes deleted IDs and another user's list IDs; returns empty set for empty input; respects `OwnerScope`).
2. In `backend/crates/publishing/tests/` (direct publishing / email test file):
   - `validate_and_publish_refuse_deleted_or_foreign_contact_list`: create a direct draft referencing a deleted list ID (and another test with a second user's list ID); assert `validate` returns `contact_list_missing` at `options.lists` with `id`, and `publish` fails with `ValidationFailed` containing `contact_list_missing`.
   - `worker_fails_delivery_when_contact_list_is_deleted_before_due_time`: schedule a valid direct delivery, delete the contact list before the worker claims it, run the worker, and assert the delivery ends in `Failed` with `revalidation_failed` containing `{"code": "contact_list_missing", "path": "options.lists"}` (never `Published` with zero sends).

- [ ] **Step 2: Run the new backend tests to confirm they fail**

Run from `backend/`:
```sh
cargo test -p postit-data existing_ids
cargo test -p postit-publishing deleted_or_foreign_contact_list
```
Expected: FAIL.

- [ ] **Step 3: Implement `ViolationCode::ContactListMissing`, `ContactListRepo::existing_ids`, and publishing validation**

1. `backend/crates/core/src/validation/violation.rs`: add `ContactListMissing => "contact_list_missing"` right next to `EmailMergeTagInvalid` (or `MediaMissing`), documenting `Params: id (string)`. In the same file, `codes_are_unique_snake_case` asserts `ViolationCode::ALL.len() == 38`: make it 39.
2. `backend/crates/data/src/contacts.rs`: implement `ContactListRepo::existing_ids` with `scope.require(Capability::View)?`, short-circuiting empty `ids`, querying `SELECT id FROM contact_lists WHERE owner_id = $1 AND id = ANY($2)` with `sqlx::query_scalar!`.
3. `backend/crates/publishing/src/direct.rs`: implement `validate_audience_lists`.
4. Wire `validate_audience_lists` into:
   - `PublishingService::check_targets_for` (`backend/crates/publishing/src/service.rs`) when `operation == Operation::Direct` and `direct::take_audience(&mut checked)` returns `Ok(audience)`.
   - `PublishingService::revalidate` (`backend/crates/publishing/src/service.rs`) when `delivery.operation == Operation::Direct` and `direct::take_audience(&mut assembled.variant)` returns `Ok(audience)`.
   - `worker::revalidate` (`backend/crates/publishing/src/worker.rs`) when `claimed.operation == Operation::Direct` and `direct::take_audience(&mut assembled.variant)` returns `Ok(audience)` (convert returned violations via `code_and_path` and fail with `revalidation_failed`).
5. Refresh `backend/crates/data/.sqlx/` using `./db.sh prepare` (from repo root) and regenerate OpenAPI using `cargo xtask openapi` (from `backend/`).

- [ ] **Step 4: Update web and mobile violation catalogs and web `AudiencePicker`**

1. Write failing web tests in `web/src/features/email/AudiencePicker.test.tsx`:
   - `renders_deleted_selected_list_as_removable_row`: draft has `options.lists = [activeId, deletedId]`, server returns only `[activeId]`; assert a checked "Deleted list" row with destructive help text appears, and unchecking it removes `deletedId` while keeping `activeId`.
   - `renders_deleted_list_even_when_no_active_lists_exist`: draft has `options.lists = [deletedId]`, server returns `[]`; assert the removable "Deleted list" row still renders alongside the empty-lists hint.
   - `deleted_list_checkbox_is_disabled_for_read_only_delegate`: assert checkbox is disabled when caller is `view`.
2. Update `web/src/i18n/en-US/violations.json`: add `"contact_list_missing": "A chosen contact list no longer exists. Remove it from the audience."`.
3. Update `web/src/i18n/en-US/email.json` under `audience`: add `"deletedList": "Deleted list"` and `"deletedListHelp": "This contact list no longer exists. Remove it before you send."`.
4. Update `web/src/features/email/AudiencePicker.tsx`: compute `const known = new Set(lists.data?.map((l) => l.id) ?? [])` and `const deleted = lists.data ? [...new Set(chosen)].filter((listId) => !known.has(listId)) : []` (the draft may repeat an ID, and each row's React key is its ID); render a `<ul>` containing every `deleted` row (checked `Checkbox`, `disabled={readOnly}`, unchecking removes it via `write`, labeled with `t('audience.deletedList')` and `text-xs text-destructive` `t('audience.deletedListHelp')`) plus existing `lists.data` rows.
5. Update `mobile/lib/l10n/app_en.arb`: add `"violation_contact_list_missing": "A chosen contact list no longer exists. Remove it from the audience."`, run `flutter gen-l10n`, and map `ViolationCodeValue.contactListMissing => l.violation_contact_list_missing` in `mobile/lib/ui/errors/violations.dart`.

- [ ] **Step 5: Run backend, OpenAPI, web, and mobile verification for Task 2**

Run from `backend/`:
```sh
cargo xtask openapi --check
cargo test -p postit-core -p postit-data -p postit-publishing
SQLX_OFFLINE=true cargo check --workspace --all-targets
```
Run from `web/`:
```sh
pnpm vitest run src/features/email/AudiencePicker.test.tsx src/i18n/violations.test.ts
pnpm typecheck
pnpm lint
pnpm format:check
```
Run from `mobile/`:
```sh
dart format --output=none --set-exit-if-changed lib/ui/errors/violations.dart
flutter analyze
flutter test test/ui/l10n_test.dart test/api/generated_contract_test.dart
```
Expected: all PASS.

- [ ] **Step 6: Commit Task 2**

```sh
git add backend/crates/core backend/crates/data backend/crates/publishing backend/openapi.json web/src mobile/lib
git commit -m "feat(publishing): reject deleted email contact lists and show removable rows on web"
```

---

### Task 3: Independent cross-check of the sealed-column vault test vector

**Files:**
- Create: `backend/crates/vault/tests/format_vector_crosscheck.rs`
- Modify: `docs/deferred.md`

**Interfaces:**
- Consumes: `postit_vault::{FORMAT_VERSION, SealContext, Sealed, Vault}` and the byte layout documented in `backend/crates/vault/src/envelope.rs` (`postit.vault.v1`, HKDF-SHA-256 KEK derivation from `backend/crates/vault/src/key.rs`, XChaCha20-Poly1305 wrapping + encryption).
- Produces: standalone integration test proving `FORMAT_VECTOR` against a zero-dependency pure-RFC implementation of SHA-256, HMAC-SHA-256, HKDF-SHA-256 (RFC 5869), HChaCha20, ChaCha20, Poly1305 (RFC 8439), and XChaCha20-Poly1305.

- [ ] **Step 1: Read `derive_kek` in `backend/crates/vault/src/key.rs` and `associated_data` in `backend/crates/vault/src/envelope.rs` to verify exact domain/info/AAD framing**

Confirm exact salt, info string, and length-prefixed AAD bytes (no guessing).

- [ ] **Step 2: Write `backend/crates/vault/tests/format_vector_crosscheck.rs`**

Implement compact, pure-Rust RFC primitives (using only `std`, no `sha2`/`hkdf`/`chacha20poly1305` imports) with tests:
1. `rfc_5869_hkdf_sha256_test_case_1`: asserts independent HKDF-SHA-256 matches RFC 5869 Appendix A.1 byte-for-byte.
2. `rfc_8439_chacha20_poly1305_aead_vector`: asserts independent ChaCha20-Poly1305 matches RFC 8439 Section 2.8.2 byte-for-byte.
3. `draft_xchacha20_poly1305_test_vector`: asserts independent HChaCha20 + XChaCha20-Poly1305 matches `draft-irtf-cfrg-xchacha` Section A.3.1 byte-for-byte.
4. `sealed_column_format_vector_matches_independent_implementation`:
   - Using the exact inputs of `envelope.rs::tests::format_test_vector` (`KEY_1`, version `1`, `ctx()`, `dek = [0x11; 32]`, `wrap_nonce = [0x22; 24]`, `data_nonce = [0x33; 24]`, plaintext `br#""vector""#`), independently compute KEK, AAD, wrapped DEK, ciphertext+tag, and full 125-byte envelope.
   - Assert hex output equals `FORMAT_VECTOR` byte-for-byte.
   - Feed the independently constructed bytes into `Sealed::<String>::from_bytes` and assert `Vault::from_keys([(1, KEY_1.as_bytes().to_vec())]).unwrap().open(&sealed, &ctx).unwrap() == "vector"`.

- [ ] **Step 3: Run the vault test suite**

Run from `backend/`: `cargo test -p postit-vault`
Expected: PASS (all RFC sanity vectors and the sealed-column cross-check pass).

- [ ] **Step 4: Close the A2 vault vector item in `docs/deferred.md`**

Move "Cross-check the sealed-column format test vector" from "Open: A2" to "Closed" referencing G1 and `backend/crates/vault/tests/format_vector_crosscheck.rs`.

- [ ] **Step 5: Commit Task 3**

```sh
git add backend/crates/vault/tests/format_vector_crosscheck.rs docs/deferred.md
git commit -m "test(vault): independently cross-check sealed-column format test vector"
```

---

### Task 4: Vault production isolation and `vault init production --local-vm` (`.sh` and `.ps1`)

**Files:**
- Modify: `scripts/lib/common.sh`, `scripts/lib/common.ps1`, `vault.sh`, `vault.ps1`, `tests/scripts/vault.sh`, `tests/scripts/vault_init.sh`

**Interfaces:**
- Produces in `scripts/lib/common.{sh,ps1}`:
  - `vault_files <environment> [local_vm]` (`Get-VaultFiles -Environment <env> [-LocalVm]`): returns `postgres.env postit.env zitadel.env zitadel-login.env` for `development`, `postgres.env postit.env` for `qa` and plain `production`, and `postgres.env postit.env zitadel.env zitadel-login.env cloudflared.env` for `production` with `local_vm=1`.
- Produces in `vault.{sh,ps1}`:
  - `vault pack` never packs `production/`, with any flag. `--force` (`-Force`) keeps its one meaning, dropping files only the archive holds; if it also included `production/`, a routine cleanup would publish production secrets in a public repository.
  - `vault check` ignores `production/` on both archive and disk sides.
  - `vault unpack` skips `production/` even when an older archive contains it. Its "already holds files" guard ignores `production/` too: on the production VM, or a machine that ran `vault init production`, that folder alone must not block a first `unpack`.
  - `vault init production [--local-vm]` (`-LocalVm`) is exempt from the archive-exists guard; `--local-vm` is refused for `development` and `qa`; `production --local-vm` generates `zitadel.env` (`ZITADEL_MASTERKEY` 32 chars, `ZITADEL_DATABASE_POSTGRES_ADMIN_USERNAME`/`PASSWORD` copied from `postgres.env`, `ZITADEL_DATABASE_POSTGRES_USER_USERNAME=zitadel`, random 43-char `ZITADEL_DATABASE_POSTGRES_USER_PASSWORD`), `zitadel-login.env` (`ZITADEL_SESSION_COOKIE_SECRET` 43 chars), and `cloudflared.env` (`TUNNEL_TOKEN=` blank placeholder, never overwritten if already filled).

- [ ] **Step 1: Add failing script tests in `tests/scripts/vault.sh` and `tests/scripts/vault_init.sh`**

Test both `.sh` and `.ps1` halves for:
1. `pack` skips `production/` by default (archive does not contain `production/` files, and an existing archive containing `production/` does not trigger the dropped-files refusal when `production/` is absent on disk). `pack --force` and `pack --new-password`, run with files present in `!ref/vault/production/`, also leave them out (plan 04 V1). When the folder holds only `production/`, `pack` stops with "nothing to pack".
2. `check` returns `0` when `development/` and `qa/` match even if `!ref/vault/production/` has local files or differs from an older archive that holds `production/`.
3. `unpack` does not extract `production/` files from an archive that contains `production/postit.env`, and does not clobber existing `!ref/vault/production/` files on `unpack --force`. `unpack` without `--force` succeeds when `!ref/vault/` holds only `production/` files, and still refuses when `development/` or `qa/` holds one.
4. `init production` succeeds without `--force` even when `!ref/vault.7z` exists and `production/` is not unpacked (development and qa still require `--force`).
5. `init production --local-vm` creates all 5 files (`postgres.env`, `postit.env`, `zitadel.env`, `zitadel-login.env`, `cloudflared.env`) with `ZITADEL_DATABASE_POSTGRES_USER_USERNAME=zitadel`, `ZITADEL_DATABASE_POSTGRES_USER_PASSWORD != POSTGRES_PASSWORD`, 32-char `ZITADEL_MASTERKEY`, 43-char `ZITADEL_SESSION_COOKIE_SECRET`, and `TUNNEL_TOKEN=` present; re-running `init production --local-vm` after setting `TUNNEL_TOKEN=real-token` leaves `TUNNEL_TOKEN` unchanged.
6. `init development --local-vm` and `init qa --local-vm` exit non-zero with a usage error.

- [ ] **Step 2: Run script tests to confirm they fail**

Run from repo root: `bash tests/scripts/vault.sh && bash tests/scripts/vault_init.sh`
Expected: FAIL.

- [ ] **Step 3: Implement changes in `scripts/lib/common.{sh,ps1}` and `vault.{sh,ps1}`**

Keep Bash and PowerShell implementations in exact behavioral lockstep:
- Update `vault_files` / `Get-VaultFiles` in `scripts/lib/common.{sh,ps1}`.
- Update `vault.sh` and `vault.ps1` (`usage`, arg parsing for `--local-vm`/`-LocalVm`, `do_init`, `do_pack`, `do_unpack`, `do_check`). The help text of both halves still says that `pack` keeps `production/` until plan 03 G1 and packs "every environment included": correct both. Note: in `fill_file` for `cloudflared.env`, allow writing a blank key (`TUNNEL_TOKEN=`) only when the key is missing from the file, and never overwrite a non-empty value.

- [ ] **Step 4: Run script test suite**

Run from repo root: `bash tests/scripts/run.sh`
Expected: PASS (`all script tests passed`).

- [ ] **Step 5: Commit Task 4**

```sh
git add scripts/lib/common.sh scripts/lib/common.ps1 vault.sh vault.ps1 tests/scripts/vault.sh tests/scripts/vault_init.sh
git commit -m "feat(scripts): keep production secrets out of vault.7z and add vault init --local-vm"
```

---

### Task 5: `db migrate` and `--local-vm` support in `compose` and `doctor` (`.sh` and `.ps1`)

**Files:**
- Modify: `scripts/lib/common.sh`, `scripts/lib/common.ps1`, `db.sh`, `db.ps1`, `compose.sh`, `compose.ps1`, `doctor.sh`, `doctor.ps1`, `tests/scripts/db.sh`, `tests/scripts/compose.sh`, `tests/scripts/doctor.sh`

**Interfaces:**
- Produces in `scripts/lib/common.{sh,ps1}`:
  - `compose_args <environment> [local_vm]` (`Get-ComposeArgs -Environment <env> [-LocalVm]`): appends `-f <root>/deploy/local-vm/docker-compose.local-vm.yml` when `environment == production` and `local_vm == 1`.
  - `compose_variable <KEY>` (`Get-ComposeVariable`): the shell's value, else the one in `docker/.env` (`POSTIT_DOCKER_ENV_FILE` overrides the file, as in `doctor` today). `doctor`'s `compose-variables` check uses it too.
  - `zitadel_steps_file` (`Get-ZitadelStepsFile`): `compose_variable POSTIT_ZITADEL_STEPS_FILE`, else `/srv/postit/zitadel/steps.yaml`; a relative value is resolved from `docker/`, as Compose does.
  - `running_local_vm` (`Test-RunningLocalVm`): succeeds when the Compose config-file label of `postit-postgres` names `docker-compose.local-vm.yml` (the same label `running_environment` reads).
- Produces in `db.{sh,ps1}`:
  - `db migrate add <Name>` -> `sqlx migrate add -r <Name> --source backend/crates/data/migrations`.
  - `db migrate <run|revert|info> [environment]` (default `environment`: `development`).
  - `DATABASE_URL` resolution: explicit env `DATABASE_URL` always wins; for `development` only, falls back to `DATABASE_URL` in `!ref/vault/development/postgres.env` with its host rewritten to `127.0.0.1`, exactly as `do_prepare` does (move that parsing into one helper both use). That URL is complete and already percent-encoded by `vault init`, so the script neither parses `development.toml` nor encodes credentials itself. For `qa`/`production` without `DATABASE_URL`, exits 1 explaining those databases publish no port and the server migrates on boot.
  - Safety guards: `revert production` always refused (exit 1); `run qa`, `run production`, and `revert qa` prompt to retype the environment name (no `--force` bypass on `production`); missing `sqlx` exits 1 with the exact `cargo install sqlx-cli --version 0.9.0 ...` command.
- Produces in `compose.{sh,ps1}`:
  - `--local-vm` (`-LocalVm`) option, valid only with `production`: passes local-VM overlay through `compose_args` and preflights all 5 vault files from `vault_files production 1`.
  - `up production --local-vm` also exits 1 before it calls Docker unless `zitadel_steps_file` is a regular file (Review Focus 8). The message names the path, says a directory there is probably one Docker created (remove it), and points to the first-boot and restore sections of `deploy/local-vm/README.md`. The overlay cannot do this itself: with `create_host_path: false`, Docker Desktop still creates the path.
  - The missing-file hint for `production` no longer says `vault unpack` or `--force`. It says: restore the files from the password manager; only for a new deployment, run `./vault.sh init production` (with `--local-vm` when given). New secrets beside an existing database cannot open its sealed data.
  - Guard: `up`, `down`, and `restart` for `production` without `--local-vm` exit 1 when `running_local_vm` succeeds, naming the flag. Without it, `up production postit-api` would recreate the API with the wrong trusted proxy and the identity-mail listener off. `ps`, `logs`, and `config` are not guarded.
- `db restore production` prints `./compose.sh up production --local-vm` as its next step when `running_local_vm` succeeds.
- Produces in `doctor.{sh,ps1}`:
  - `--local-vm` (`-LocalVm`) option, valid only with `production`: checks all 5 vault files (including `ZITADEL_MASTERKEY` length == 32, `ZITADEL_SESSION_COOKIE_SECRET` >= 32, `ZITADEL_DATABASE_POSTGRES_USER_USERNAME` non-empty and `!= POSTGRES_USER`, `ZITADEL_DATABASE_POSTGRES_USER_PASSWORD` non-empty, `ZITADEL_DATABASE_POSTGRES_ADMIN_USERNAME`/`PASSWORD` non-empty and equal to `POSTGRES_USER`/`POSTGRES_PASSWORD` in `postgres.env` (`start-from-init` creates the `zitadel` role and database with that login), `TUNNEL_TOKEN` non-empty, `WARN` when `POSTIT__IDENTITY_MAIL__SIGNING_KEY` is still empty with fix pointing to `cargo xtask zitadel-bootstrap`), and, in `compose-variables`, also requires `POSTIT_DOMAIN`, `POSTIT_IMAGE`, and `POSTIT_OIDC_CLIENT_ID` (unset, the server silently falls back to `postit-app`, which is no client ID in this Zitadel), fails while `POSTIT_OIDC_AUDIENCE` is still the first-boot placeholder `pending-bootstrap`, and warns when `POSTIT_BOOTSTRAP_ADMIN_EMAIL`, `POSTIT_OIDC_ANDROID_CLIENT_ID`, or `POSTIT_OIDC_IOS_CLIENT_ID` is unset. Each row's fix points to the first-boot section of `deploy/local-vm/README.md`. It also fails when `zitadel_steps_file` is not a regular file.
  - For `production`, with or without `--local-vm`, no fix mentions `vault pack` or `vault unpack`. A wrong key's fix is "edit `!ref/vault/production/<file>` and update the password manager"; a missing file's fix is the same text as `compose`'s hint. `development` and `qa` keep today's fixes.

- [ ] **Step 1: Add failing tests in `tests/scripts/db.sh`, `tests/scripts/compose.sh`, and `tests/scripts/doctor.sh`**

Test both `.sh` and `.ps1` halves for:
1. `db`:
   - `db migrate add add_something` invokes fake `sqlx` with `migrate add -r add_something --source .../backend/crates/data/migrations`.
   - `db migrate info` (defaults to `development`) reads `DATABASE_URL` from `!ref/vault/development/postgres.env`, with host `127.0.0.1` and the port, percent-encoded password, and database unchanged, and passes it in the environment (never as a CLI arg).
   - `db migrate run` with explicit `DATABASE_URL` prefers the explicit value.
   - `db migrate run qa` and `db migrate info production` without `DATABASE_URL` refuse with a clear error.
   - `db migrate run qa` with `DATABASE_URL` prompts for `qa`, fails on wrong input, succeeds on `qa`.
   - `db migrate revert production` with `DATABASE_URL` and `production` on stdin is refused outright.
   - Missing `sqlx` prints the pinned `cargo install sqlx-cli --version 0.9.0` hint.
2. `compose`:
   - `compose config production --local-vm` passes `-f .../docker-compose.yml -f .../docker-compose.production.yml -f .../deploy/local-vm/docker-compose.local-vm.yml`.
   - `compose up production --local-vm` fails preflight when `zitadel.env`, `zitadel-login.env`, or `cloudflared.env` is missing, and passes when all 5 exist.
   - With all 5 present, `compose up production --local-vm` exits 1 and never calls the fake `docker` when the steps file is missing or is a directory, set through `POSTIT_ZITADEL_STEPS_FILE` in the shell and in `docker/.env`; it passes when the file exists. `compose config production --local-vm` needs no steps file.
   - The missing-file message for `production` names `vault init production` and the password manager, and contains neither `unpack` nor `--force`; the one for `development` is unchanged.
   - `compose up development --local-vm` and `compose up qa --local-vm` fail with a clear usage error.
   - With the fake `docker` reporting a `postit-postgres` label that includes `docker-compose.local-vm.yml`, `compose up production postit-api`, `compose down production`, and `compose restart production` exit 1 and run no compose command; the same commands with `--local-vm` run; `compose logs production` runs either way.
3. `doctor`:
   - `doctor check production --local-vm` fails when `cloudflared.env`, `TUNNEL_TOKEN`, `POSTIT_DOMAIN`, `POSTIT_IMAGE`, or `POSTIT_OIDC_CLIENT_ID` is missing, fails when `POSTIT_OIDC_AUDIENCE=pending-bootstrap`, warns when `POSTIT_BOOTSTRAP_ADMIN_EMAIL` or a mobile client ID is unset, fails when `ZITADEL_MASTERKEY` is not 32 chars or `ZITADEL_DATABASE_POSTGRES_USER_USERNAME == POSTGRES_USER`, fails when a `ZITADEL_DATABASE_POSTGRES_ADMIN_*` value is empty or differs from `postgres.env`, fails when the steps file is missing or is a directory, warns (exit 0) when only `POSTIT__IDENTITY_MAIL__SIGNING_KEY` is blank, and passes cleanly when all are populated.
   - `doctor check development --local-vm` exits 1.
   - No `doctor check production` output, with a missing file or an empty key, contains `vault.sh pack` or `vault.sh unpack`.

- [ ] **Step 2: Run script tests to confirm they fail**

Run from repo root: `bash tests/scripts/db.sh && bash tests/scripts/compose.sh && bash tests/scripts/doctor.sh`
Expected: FAIL.

- [ ] **Step 3: Implement `db migrate` and `--local-vm` in both `.sh` and `.ps1` twins**

Update `scripts/lib/common.{sh,ps1}`, `db.{sh,ps1}`, `compose.{sh,ps1}`, and `doctor.{sh,ps1}` keeping usage text, exit codes, and error messages aligned across both halves.

- [ ] **Step 4: Run the full operator script test suite**

Run from repo root: `bash tests/scripts/run.sh`
Expected: PASS (`all script tests passed`).

- [ ] **Step 5: Commit Task 5**

```sh
git add scripts/lib/common.sh scripts/lib/common.ps1 db.sh db.ps1 compose.sh compose.ps1 doctor.sh doctor.ps1 tests/scripts/db.sh tests/scripts/compose.sh tests/scripts/doctor.sh
git commit -m "feat(scripts): add db migrate and production --local-vm support in compose and doctor"
```

---

### Task 6: Remote/production mode for `cargo xtask zitadel-bootstrap` and GHCR release workflow

**Files:**
- Modify: `backend/xtask/src/main.rs`, `backend/xtask/src/zitadel_bootstrap.rs`, `docker/.env.example` (the `ZITADEL_FORCE_MFA` comment)
- Create: `.github/workflows/release.yml`

**Interfaces:**
- Produces in `backend/xtask`:
  - `pub struct BootstrapOptions` in `zitadel_bootstrap.rs`:
    - `pub check_only: bool`
    - `pub environment: Environment` (from `--env` only, default `Development`; `POSTIT_ENV` is no longer read here, so the target and its MFA default cannot disagree)
    - `pub issuer: String` (default `https://postit.local:44300` in dev; required outside dev)
    - `pub app_url: String` (default `https://postit.local:44315` in dev; required outside dev)
    - `pub api_url: String` (default `https://postit.local:44310` in dev; required outside dev)
    - `pub machine_key_path: Option<PathBuf>` (required outside dev; in dev defaults to `../docker/zitadel/machinekey/postit-bootstrap.json` with `docker logs` fallback)
    - `pub identity_mail_url: String` (default `http://host.docker.internal:44312/internal/identity-mail` in dev, `http://172.30.0.21:44312/internal/identity-mail` outside dev: the fixed address the local-VM overlay gives `postit-api`. An address, not the service name: Zitadel resolves a host name when it creates the provider, `postit-api` is not running yet at that point, and the failed lookup is refused as `Errors.NotificationProvider.Blocked.Endpoint`)
    - `pub include_swagger: bool` (default `true` in dev, `false` outside dev)
    - `pub rotate_identity_mail_key: bool` (default `false`)
    - `pub allow_registration: bool` (`ZITADEL_ALLOW_REGISTRATION`; default `true` in dev, `false` outside dev, so a public deployment opens sign-up only on purpose)
  - `pub fn parse_args(args: &[String]) -> Result<BootstrapOptions>`. `--issuer`, `--app-url`, and `--api-url` are parsed with `reqwest::Url` and stored as an origin (`url.origin().ascii_serialization()`), so a trailing `/` and a default `:443` go away. A URL with a path other than `/`, a query, a fragment, or a user name is refused. The issuer is also the `aud` of the machine key's JWT and the prefix of every API call, and the other two start the redirect URIs, so one extra slash would break sign-in.
  - `pub async fn run(opts: BootstrapOptions) -> Result<()>`
- Produces in `.github/workflows/release.yml`:
  - Triggered on tag push `v*` and `workflow_dispatch`.
  - Builds `docker/server.Dockerfile` with empty `CARGO_FEATURES`, pushes `ghcr.io/<owner>/postit-server` with semver, exact tag, and `sha-<short>` tags, and prints the `@sha256:...` digest to `$GITHUB_STEP_SUMMARY`.

- [ ] **Step 1: Write failing unit tests in `backend/xtask/src/zitadel_bootstrap.rs`**

Add unit tests covering:
1. `parse_args_defaults_to_development_behavior`: empty args produce dev issuer/app/api/swagger/dev-CA settings; `--check` alone keeps dev defaults.
2. `parse_args_requires_remote_urls_and_machine_key_outside_development`: `--env production` without `--issuer`, `--app-url`, `--api-url`, or `--machine-key` fails clearly; rejects non-HTTPS `--issuer`/`--app-url`/`--api-url` outside development.
3. `parse_args_accepts_full_production_options`: `--env production --issuer https://auth.example.com --app-url https://app.example.com --api-url https://api.example.com --machine-key /tmp/key.json` populates defaults (`identity_mail_url = "http://172.30.0.21:44312/internal/identity-mail"`, `include_swagger = false`, `allow_registration = false`).
4. `oidc_configs_match_environment`:
   - `web_oidc_config(&opts)` sets `devMode: false` outside development, registers `{app_url}/auth/callback` (and `{api_url}/docs/oauth2-redirect.html` only when `include_swagger` is true), and `{app_url}/` for post-logout.
   - `native_oidc_config(&opts)` uses `postit-dev://` in development, `postit-qa://` in qa, and `postit://` in production, with `devMode: false`.
5. `remote_identity_mail_action_does_not_rotate_active_provider_without_flag`: when an active provider already matches `identity_mail_url` and `rotate_identity_mail_key == false`, remote mode keeps it untouched instead of rotating; when `--rotate-identity-mail-key` is true, it rotates and prints the new key.
6. `registration_defaults_to_closed_outside_development`: unset gives `true` in development and `false` in qa and production; an explicit `true` or `false` wins everywhere.
7. `parse_args_normalizes_remote_urls_to_origins`: `https://auth.example.com/` and `https://auth.example.com:443` become `https://auth.example.com`, `https://app.example.com:8443/` keeps its port, and a path, query, fragment, or user name fails and names the flag.
8. `second_factor_follows_the_env_flag`: with `ZITADEL_FORCE_MFA` unset, `--env production` and `--env qa` force a second factor and no `--env` does not. `force_mfa` takes `opts.environment`; `Environment::resolve` is no longer called, so a forgotten `POSTIT_ENV=production` cannot leave MFA off.
9. `remote_env_lines_use_the_compose_variable_names`: the printed lines are exactly `POSTIT_OIDC_AUDIENCE=`, `POSTIT_OIDC_CLIENT_ID=`, `POSTIT_OIDC_ANDROID_CLIENT_ID=`, and `POSTIT_OIDC_IOS_CLIENT_ID=`, the names `docker-compose.production.yml` and the local-VM overlay interpolate. A `POSTIT__AUTH__...` name in `docker/.env` reaches no container.

- [ ] **Step 2: Run xtask tests to confirm they fail**

Run from `backend/`: `cargo test -p xtask`
Expected: FAIL.

- [ ] **Step 3: Refactor `zitadel_bootstrap.rs` and `main.rs` to thread `BootstrapOptions`**

- Replace hardcoded `ISSUER`, `WEB_REDIRECT_URIS`, `MOBILE_REDIRECT_URIS`, `DEFAULT_IDENTITY_MAIL_URL`, and `CA_PATH` reads with fields from `BootstrapOptions`.
- Call `force_mfa` with `opts.environment` and remove `Environment::resolve(true)` from `run`. Correct the module's doc comment and `docker/.env.example`, which say the default follows `POSTIT_ENV`.
- In `trusted_client(&opts)`: include `CA_PATH` only when `opts.environment == Environment::Development`; otherwise use empty `extra_ca_files` (system root CAs).
- Outside development:
  - Skip `load_env_file("../docker/.env")`: the workstation's file describes its development stack. `ZITADEL_ALLOW_REGISTRATION` and `ZITADEL_FORCE_MFA` are then read from the shell only; print both effective values at the end of the run. Also skip `VAULT_POSTIT_ENV` read/write, skip `capture_machine_key_from_logs` (read `opts.machine_key_path` directly), skip `ensure_smtp_provider` (dev Papercut), skip `ensure_member_user`, and skip `write_local_toml`.
  - Pass `opts.app_url` (with trailing `/`) as `defaultRedirectUri` in `ensure_login_policy`.
  - In `ensure_identity_mail_provider`: when creating or rotating remotely, print `POSTIT__IDENTITY_MAIL__SIGNING_KEY=<key>` once to stdout with a plain-language reminder to save it in `!ref/vault/production/postit.env` and the password manager.
  - At the end of a non-check remote run, print the exact `docker/.env` lines (`POSTIT_OIDC_AUDIENCE`, `POSTIT_OIDC_CLIENT_ID`, `POSTIT_OIDC_ANDROID_CLIENT_ID`, `POSTIT_OIDC_IOS_CLIENT_ID`).
- Update `backend/xtask/src/main.rs` to parse args via `zitadel_bootstrap::parse_args`.

- [ ] **Step 4: Write `.github/workflows/release.yml`**

Create `.github/workflows/release.yml`:
- `on`: `push: { tags: ['v*'] }` and `workflow_dispatch:`.
- `permissions: { contents: read, packages: write, actions: read }`.
- Single job `publish` on `ubuntu-latest`:
  - `actions/checkout@v4`
  - On a tag push, refuse a commit CI has not passed: with `GH_TOKEN: ${{ github.token }}`, fail unless `gh run list --workflow ci.yml --commit "$GITHUB_SHA" --status success --json databaseId --jq length` is at least 1, with the message "CI has not passed on this commit; tag a commit from stage or main after its CI run succeeds, then re-run this job".
  - Lowercase `github.repository_owner` (`owner=$(printf '%s' "$GITHUB_REPOSITORY_OWNER" | tr '[:upper:]' '[:lower:]')`) and compute image tags (for tag push: `${GITHUB_REF_NAME}`, `${GITHUB_REF_NAME#v}`, and `sha-${GITHUB_SHA::7}`; for `workflow_dispatch`, also when it is started on a tag: only `sha-${GITHUB_SHA::7}`, with `push: false`. Never put `GITHUB_REF_NAME` in a dry run's tag: a branch such as `feat/g1-first-deployment` has a `/`, which is no valid image tag, and Buildx refuses it even when nothing is pushed).
  - `docker/setup-buildx-action@v3`
  - `docker/login-action@v3` to `ghcr.io` with `github.actor` and `secrets.GITHUB_TOKEN` (only when pushing)
  - `docker/build-push-action@v6` with `context: .`, `file: docker/server.Dockerfile`, `build-args: CARGO_FEATURES=`, `platforms: linux/amd64`, `cache-from: type=gha,scope=production`, `cache-to: type=gha,mode=max,scope=production` (the scope of `ci.yml`'s production build), `provenance: false` (one plain manifest, so the digest names the image itself), `push: ${{ github.event_name == 'push' }}`, `id: build`
  - On a tag push only, write `POSTIT_IMAGE=ghcr.io/<owner>/postit-server@${{ steps.build.outputs.digest }}` into `$GITHUB_STEP_SUMMARY`.

- [ ] **Step 5: Run xtask tests and clippy**

Run from `backend/`:
```sh
cargo test -p xtask
cargo clippy -p xtask --all-targets -- -D warnings
```
Expected: PASS.

- [ ] **Step 6: Commit Task 6**

```sh
git add backend/xtask docker/.env.example .github/workflows/release.yml
git commit -m "feat(deploy): add remote mode to zitadel-bootstrap and GHCR release workflow"
```

---

### Task 7: Local-VM deployment recipe (`deploy/local-vm/`) and backup tests

**Files:**
- Create: `deploy/local-vm/docker-compose.local-vm.yml`, `deploy/local-vm/Caddyfile`, `deploy/local-vm/zitadel-steps.yaml.example`, `deploy/local-vm/backup.sh`, `deploy/local-vm/backup.env.example`, `deploy/local-vm/postit-backup.service`, `deploy/local-vm/postit-backup.timer`, `deploy/local-vm/README.md`, `tests/scripts/backup.sh`
- Modify: `docker/.env.example`

**Interfaces:**
- Consumes: `docker/docker-compose.yml`, `docker/docker-compose.production.yml`, and the 5 vault files from `vault init production --local-vm` (Task 4).
- Produces:
  - `deploy/local-vm/docker-compose.local-vm.yml` resolved via `./compose.sh <cmd> production --local-vm`.
  - `deploy/local-vm/backup.sh` supporting `POSTIT_BACKUP_ENV` (default `/etc/postit/backup.env`), `POSTIT_DOCKER`, `POSTIT_AGE`, `POSTIT_RCLONE` overrides for deterministic testing.

- [ ] **Step 1: Create `zitadel-steps.yaml.example`, `Caddyfile`, and `docker-compose.local-vm.yml`**

1. No Postgres init script. Zitadel's own `start-from-init` uses the admin login to create the non-superuser `zitadel` role, the `zitadel` database, and the grant when they are missing, and skips each one that exists (`cmd/initialise` at v4.23.2). `postit-postgres` therefore never loads `zitadel.env`, which would hand it `ZITADEL_MASTERKEY`.
2. `deploy/local-vm/zitadel-steps.yaml.example`:
   - `FirstInstance` with `InstanceName: postit`, `LoginClientPatPath: /login-client/login-client.pat`, `DefaultLanguage: en`, `Org` with `LoginClient` (`Pat.ExpirationDate: "2099-01-01T00:00:00Z"`), `Human` (`[ADMIN EMAIL]` as `UserName` and `Email.Address`, `Email.Verified: true` because postit's bootstrap admin is matched on a verified address and no mail can be sent yet, `[INITIAL STRONG PASSWORD]`, `PasswordChangeRequired: true`), and `Machine` (`postit-bootstrap`, `MachineKey` type 1). Clear top comment explaining to copy to `/srv/postit/zitadel/steps.yaml` (outside the checkout; `chown 1000:1000` and mode `600`, because Zitadel runs as user 1000 and cannot read it otherwise) and remove the initial password once first boot completes. The comment also warns: Zitadel fills anything missing here from its own published defaults, the administrator's password included, so never start it on an empty database with this file missing, emptied, or stripped of the password; rebuild it from the template first.
3. `deploy/local-vm/Caddyfile`:
   - Global block: `{ auto_https off }`.
   - Reusable snippet `(cf_headers)` setting `header Strict-Transport-Security "max-age=31536000"` and redirecting `@http header X-Forwarded-Proto http` -> `redir https://{host}{uri} 308`.
   - `http://app.{$POSTIT_DOMAIN}`: `import cf_headers`, `reverse_proxy postit-api:8082` with `header_up X-Forwarded-For {http.request.header.CF-Connecting-IP}` and `header_up X-Forwarded-Proto https`.
   - `http://api.{$POSTIT_DOMAIN}`: `import cf_headers`, `reverse_proxy postit-api:8080` with the same `header_up` lines.
   - `http://auth.{$POSTIT_DOMAIN}`: `import cf_headers`, `handle /ui/v2/login*` -> `reverse_proxy postit-zitadel-login:3000` (with `header_up X-Forwarded-For {http.request.header.CF-Connecting-IP}` and `header_up X-Forwarded-Proto https`), `handle` -> `reverse_proxy postit-zitadel:8080` (same headers, preserving `Host`).
4. `deploy/local-vm/docker-compose.local-vm.yml`. Compose resolves every relative path in it from `docker/` (the directory of the first `-f` file), not from `deploy/local-vm/`; say so in the file's header comment. So the vault is `../!ref/...` and the recipe's own files are `../deploy/local-vm/...`. `postit-zitadel`, `postit-zitadel-login`, `postit-caddy`, and `postit-cloudflared` each set `restart: unless-stopped`, as the development services do; without it they stay down after a reboot. `postit-zitadel-volume-init` sets none, because it runs once and exits:
   - `postit-postgres`: unchanged.
   - `postit-zitadel-volume-init`: `postgres:18`, `user: "0"`, `network_mode: none`, `chown 1000:1000 /login-client` on `postit-zitadel-login-pat`.
   - `postit-zitadel`: `ghcr.io/zitadel/zitadel:v4.23.2`, `start-from-init --masterkeyFromEnv --tlsMode external --steps /steps.yaml`, `env_file: ../!ref/vault/production/zitadel.env`, `ZITADEL_DATABASE_POSTGRES_HOST: postit-postgres`, `ZITADEL_DATABASE_POSTGRES_PORT: "5432"`, `ZITADEL_DATABASE_POSTGRES_DATABASE: zitadel`, SSL disable on private `postit-net`, `ZITADEL_EXTERNALDOMAIN: auth.${POSTIT_DOMAIN:?set POSTIT_DOMAIN in docker/.env}`, `ZITADEL_EXTERNALPORT: "443"`, `ZITADEL_EXTERNALSECURE: "true"`, `ZITADEL_TLS_ENABLED: "false"`, `ZITADEL_HTTPCLIENT_DENYLIST: "169.254.0.0/16"`, mounts `${POSTIT_ZITADEL_STEPS_FILE:-/srv/postit/zitadel/steps.yaml}:/steps.yaml:ro` and `postit-zitadel-login-pat:/login-client`, healthcheck `/app/zitadel ready`, depends on `postit-postgres` + `postit-zitadel-volume-init`.
   - `postit-zitadel-login`: `ghcr.io/zitadel/zitadel-login:v4.23.2`, `env_file: ../!ref/vault/production/zitadel-login.env`, mounts `postit-zitadel-login-pat:/login-client:ro`, depends on a healthy `postit-zitadel`, `ZITADEL_API_URL: http://postit-zitadel:8080`, `NEXT_PUBLIC_BASE_PATH: /ui/v2/login`, `ZITADEL_SERVICE_USER_TOKEN_FILE: /login-client/login-client.pat`, `CUSTOM_REQUEST_HEADERS: "Host:auth.${POSTIT_DOMAIN:?set POSTIT_DOMAIN in docker/.env},X-Forwarded-Proto:https"`, `EMAIL_VERIFICATION: "true"`, healthcheck `/ui/v2/login/ready`.
   - `postit-api` and `postit-worker`: `image: "${POSTIT_IMAGE:?set POSTIT_IMAGE in docker/.env to the release digest}"` and `build: !reset null`, so the VM never builds.
   - `postit-api`: joins `postit-net` with fixed `ipv4_address: 172.30.0.21` (the address in the webhook endpoint), adds `POSTIT__IDENTITY_MAIL__ENABLED: "true"`, `POSTIT__IDENTITY_MAIL__BIND: "0.0.0.0:44312"`, `POSTIT__SERVER__TRUSTED_PROXIES: "[${POSTIT_TRUSTED_PROXIES:-172.30.0.20/32}]"`, optional `POSTIT__PUSH__ENABLED: "${POSTIT_PUSH_ENABLED:-false}"`, `POSTIT__PUSH__VAPID_SUBJECT: "${POSTIT_PUSH_VAPID_SUBJECT:-}"`, `POSTIT__AUTH__OIDC__CLIENT_ID: "${POSTIT_OIDC_CLIENT_ID:-postit-app}"`, `POSTIT__AUTH__OIDC__ANDROID_CLIENT_ID: "${POSTIT_OIDC_ANDROID_CLIENT_ID:-}"`, `POSTIT__AUTH__OIDC__IOS_CLIENT_ID: "${POSTIT_OIDC_IOS_CLIENT_ID:-}"` (never publishing port `44312`).
   - `postit-worker`: adds `POSTIT__PUSH__ENABLED: "${POSTIT_PUSH_ENABLED:-false}"` and `POSTIT__PUSH__VAPID_SUBJECT: "${POSTIT_PUSH_VAPID_SUBJECT:-}"`.
   - `postit-caddy`: `caddy:2-alpine`, no host ports, mounts `../deploy/local-vm/Caddyfile:/etc/caddy/Caddyfile:ro`, `POSTIT_DOMAIN`, on `postit-net` with fixed `ipv4_address: 172.30.0.20`, depends on `postit-zitadel-login`.
   - `postit-cloudflared`: `cloudflare/cloudflared:<pinned current stable tag>`, `command: tunnel --no-autoupdate run`, `env_file: ../!ref/vault/production/cloudflared.env`, depends on `postit-caddy`, on `postit-net`.
   - Top-level `volumes: postit-zitadel-login-pat:`.
5. Update `docker/.env.example`: state that `ZITADEL_ALLOW_REGISTRATION` and `ZITADEL_FORCE_MFA` there reach only the development bootstrap, and add commented local-VM production variables (`POSTIT_DOMAIN`, `POSTIT_ZITADEL_STEPS_FILE`, `POSTIT_OIDC_CLIENT_ID`, `POSTIT_OIDC_ANDROID_CLIENT_ID`, `POSTIT_OIDC_IOS_CLIENT_ID`, `POSTIT_PUSH_ENABLED`, `POSTIT_PUSH_VAPID_SUBJECT`).

- [ ] **Step 2: Write failing test `tests/scripts/backup.sh` for `deploy/local-vm/backup.sh`**

Test with fake `docker`, `age`, and `rclone` binaries in a temp dir:
1. Happy path: dumps both `postit` and `zitadel` databases, archives `postit-media` (excluding `.parts`) and `postit-zitadel-login-pat` volumes, copies `docker/.env` and legal dir, encrypts with `age -r "$AGE_RECIPIENT"`, copies to `$RCLONE_REMOTE` via `rclone copy`, mounts the volumes as `postit_postit-media` and `postit_postit-zitadel-login-pat`, read-only, cleans up the unencrypted staging dir, and confirms no `!ref/vault/` file ever enters the tarball.
2. Failed off-VM copy: fake `rclone` exits 1 -> `backup.sh` exits non-zero AND still cleans up the unencrypted staging directory.
3. Missing `AGE_RECIPIENT` or `RCLONE_REMOTE` fails fast before invoking `docker`.
4. Off-VM pruning: after a successful copy, `rclone delete` runs with `--max-depth 1`, `--min-age <REMOTE_RETENTION_DAYS>d`, and `--include 'postit-backup-*.tar.age'`; it does not run after a failed copy, or when `REMOTE_RETENTION_DAYS=0`.
5. Missing volume: when the fake `docker volume inspect` fails for either volume, `backup.sh` exits non-zero, names the volume, and runs neither `docker run`, `age`, nor `rclone`.

- [ ] **Step 3: Implement `deploy/local-vm/backup.sh`, `backup.env.example`, `postit-backup.service`, `postit-backup.timer`, and `deploy/local-vm/README.md`**

- `backup.sh`: strict `set -euo pipefail`, `umask 077`, `trap cleanup EXIT`, validates required env vars, verifies `age` and `rclone` exist, dumps `postit` and `zitadel` DBs (`docker exec postit-postgres pg_dump -Fc`) as `postit-production-<stamp>.dump` (the name `db restore production` accepts) and `zitadel-production-<stamp>.dump`, archives the `postit_postit-media` (excluding `.parts`) and `postit_postit-zitadel-login-pat` volumes, copies non-secret host config (`docker/.env` and `$POSTIT_LEGAL_DIR` if set — explicitly never `!ref/vault/`), tars and encrypts with `age -r "$AGE_RECIPIENT"`, checks output size > 0, runs `rclone copy` to `$RCLONE_REMOTE`, prunes local encrypted archives (`postit-backup-<stamp>.tar.age`) older than `$RETENTION_DAYS` (default 14), and prunes off-VM ones older than `$REMOTE_RETENTION_DAYS` (default 90; `0` leaves it to the storage's own lifecycle rule, which the README recommends with object lock where the provider has it, because a compromised VM could otherwise delete its backups). Pruning never leaves the backup folder: `rclone delete --max-depth 1`.
  - Volumes: Compose names them after the project (`name: postit` in `docker/docker-compose.yml`), and `docker run -v` with a name that does not exist creates an empty volume and succeeds. So run `docker volume inspect` on both names before anything else and exit non-zero, naming the volume, when one is missing. Then archive each with `docker run --rm -v <volume>:/data:ro postgres:18 tar -C /data --numeric-owner -cf - .` into `postit-media.tar` and `postit-zitadel-login-pat.tar`; media adds `--exclude ./.parts` before `-cf`, because GNU tar ignores an exclude that follows the paths. `postgres:18` is already on the VM and has GNU tar.
- `postit-backup.service` & `postit-backup.timer`: daily `OnCalendar=*-*-* 03:30:00`, `RandomizedDelaySec=15m`, `Persistent=true`, `EnvironmentFile=/etc/postit/backup.env`, `Type=oneshot`.
- `deploy/local-vm/README.md`: complete operator runbook covering:
  1. VM requirements & hardening (Ubuntu/Debian >= 4 GB RAM, Docker Engine + Compose plugin, UFW denying all inbound except SSH, `unattended-upgrades`, `age`, `rclone`).
  2. Secrets & password manager workflow (`./vault.sh init production --local-vm`, copying `docker/.env.example` to `docker/.env` and filling the production variables, `POSTIT_IMAGE` with the GHCR digest and `POSTIT_BOOTSTRAP_ADMIN_EMAIL` with the admin address in `steps.yaml` included (production refuses to start with neither an admin nor that rule), logging into private GHCR with a read-only `read:packages` PAT, copying vault files to password manager + offline encrypted copy).
  3. Cloudflare Tunnel setup (`app.`, `api.`, `auth.` -> `http://postit-caddy:80`, "Always Use HTTPS", putting token in `cloudflared.env`).
  4. Legal Markdown setup (`/srv/postit/legal/{privacy,terms,data-deletion}.md`).
  5. Two-step first boot:
     - Step 1: copy `zitadel-steps.yaml.example` to `/srv/postit/zitadel/steps.yaml` and fill it in (`compose up` refuses to run without it; keep its folder readable, mode `755`, so the scripts can see the file). Set `POSTIT_OIDC_AUDIENCE=pending-bootstrap` in `docker/.env` (the real value is the ID of a project that does not exist yet, and Compose resolves no service while the variable is empty). Start the identity and proxy services only: `./compose.sh up production --local-vm postit-postgres postit-zitadel-volume-init postit-zitadel postit-zitadel-login postit-caddy postit-cloudflared`. Copy the `postit-bootstrap` machine key from `docker logs postit-zitadel` to a mode-`600` file on the workstation, and store it in the password manager.
     - Then remove the traces on the VM: delete the initial password from `/srv/postit/zitadel/steps.yaml`, and recreate the container with `docker rm -f postit-zitadel` and the same `up` command, because its log holds the private key of an instance administrator for as long as the container exists. Check that `docker logs postit-zitadel` no longer shows `"type":"serviceaccount"`.
     - Step 2: run `cargo xtask zitadel-bootstrap --env production --issuer ... --app-url ... --api-url ... --machine-key ...` from workstation; paste `POSTIT__IDENTITY_MAIL__SIGNING_KEY` into `!ref/vault/production/postit.env` (and password manager) and the four printed `POSTIT_OIDC_*` lines into `docker/.env`, replacing the placeholder audience; delete the key file from the workstation (take it from the password manager for a later `--check` or key rotation); verify with `./doctor.sh check production --local-vm`; start full stack with `./compose.sh up production --local-vm`.
     - Sign-up is closed: the admin creates household members in the Zitadel console. To open it, re-run the bootstrap with `ZITADEL_ALLOW_REGISTRATION=true` in the shell; new users still wait for approval in postit.
  6. Web Push setup: set `POSTIT_PUSH_ENABLED=true` and `POSTIT_PUSH_VAPID_SUBJECT` in `docker/.env`. `vault init production --local-vm` has already put `POSTIT__PUSH__VAPID_PRIVATE_KEY` in `postit.env`; `cargo xtask vapid-keygen` is only for replacing it, which ends every existing browser subscription.
  7. SMTP relay & DNS guidance (SPF/DKIM/DMARC for operator notification mail).
  8. Scheduled backups (`age-keygen` offline, installing `postit-backup.{service,timer}`, testing a manual run) and the full **restore drill** (restoring both DBs, volumes, host config, and separately stored vault secrets onto a fresh VM/stack). The drill gives exact commands, in this order:
     1. Restore the vault files from the password manager (never `vault init`, whose new keys cannot open the restored data) and the host configuration. The backup leaves out `steps.yaml`, and `compose up` refuses to run without it, so create an empty one; an initialized Zitadel database needs nothing from it. Then create every container and volume without starting any, and start only `postit-postgres`:
        ```sh
        sudo install -d -m 755 /srv/postit/zitadel
        echo '{}' | sudo tee /srv/postit/zitadel/steps.yaml >/dev/null
        sudo chown 1000:1000 /srv/postit/zitadel/steps.yaml
        sudo chmod 600 /srv/postit/zitadel/steps.yaml
        ./compose.sh up production --local-vm --no-start
        ./compose.sh up production --local-vm postit-postgres
        ```
     2. Before Zitadel's first start, create its role and an empty database, then restore with ownership kept. `db restore` covers only `postit`, and its `--no-owner` would leave Zitadel's tables owned by `postgres`, which Zitadel's own login cannot use:
        ```sh
        ZPW="$(sed -n 's/^ZITADEL_DATABASE_POSTGRES_USER_PASSWORD=//p' '!ref/vault/production/zitadel.env' | tr -d "\r\"'")" \
          docker exec -i -e ZPW postit-postgres sh -c 'psql -v ON_ERROR_STOP=1 -v zpw="$ZPW" -U "$POSTGRES_USER" -d postgres' <<'SQL'
        CREATE ROLE zitadel LOGIN PASSWORD :'zpw';
        CREATE DATABASE zitadel OWNER zitadel;
        SQL
        docker exec -i postit-postgres sh -c 'pg_restore --single-transaction --exit-on-error -U "$POSTGRES_USER" -d zitadel' < zitadel-production-<stamp>.dump
        docker exec postit-postgres sh -c 'psql -U "$POSTGRES_USER" -d zitadel -Atc "select count(*) from eventstore.events2"'
        ```
        Stop here unless the restore succeeded and the count is above 0. With this `steps.yaml`, Zitadel would set up an empty database with its published default administrator and serve it on `auth.`.
     3. `./db.sh restore production postit-production-<stamp>.dump --force`.
     4. Unpack both volumes, which step 1 created. The archives keep their numeric owners (10001 for media, 1000 for the login token):
        ```sh
        docker run --rm -i -v postit_postit-media:/data postgres:18 tar -C /data --numeric-owner -xpf - < postit-media.tar
        docker run --rm -i -v postit_postit-zitadel-login-pat:/data postgres:18 tar -C /data --numeric-owner -xpf - < postit-zitadel-login-pat.tar
        ```
     5. `./compose.sh up production --local-vm`.
  9. Digest-pinned upgrades (`POSTIT_IMAGE=ghcr.io/<owner>/postit-server@sha256:...`, rolling with `./compose.sh up production --local-vm postit-api`, then the same for `postit-worker`) and freezing `0001_InitialSchema.sql`.

- [ ] **Step 4: Validate Compose config and run script tests**

Run from repo root:
```sh
bash tests/scripts/run.sh
```
And verify Compose resolution with throwaway env vars in the shell (without touching `docker/.env`):
```sh
POSTIT_IMAGE=ghcr.io/example/postit-server:test POSTIT_DOMAIN=example.com POSTIT_API_URL=https://api.example.com POSTIT_APP_URL=https://app.example.com POSTIT_OIDC_ISSUER=https://auth.example.com POSTIT_OIDC_AUDIENCE=12345 POSTIT_SMTP_HOST=smtp.example.com POSTIT_MAIL_FROM='postit <noreply@example.com>' ./compose.sh config production --local-vm
```
Verify in the output:
- `postit-caddy` has `ipv4_address: 172.30.0.20` and NO `ports:`.
- `postit-api` has `POSTIT__SERVER__TRUSTED_PROXIES: "[172.30.0.20/32]"`, `POSTIT__IDENTITY_MAIL__ENABLED: "true"`, `POSTIT__IDENTITY_MAIL__BIND: "0.0.0.0:44312"`, and port `44312` is NOT in `ports:`.
- `postit-zitadel` and `postit-zitadel-login` are pinned to `v4.23.2`.
- `postit-zitadel`, `postit-zitadel-login`, `postit-caddy`, and `postit-cloudflared` have `restart: unless-stopped`, and `postit-zitadel-volume-init` has no `restart`.
- The `volumes` section names `postit_postit-media` and `postit_postit-zitadel-login-pat`, the names `backup.sh` uses.
- `postit-postgres` has NO `ports:`, and its `env_file` list does not include `zitadel.env`.
- Every `env_file` path is under `<repo>/!ref/vault/production/`, and the Caddyfile bind source is `<repo>/deploy/local-vm/Caddyfile`. Check that the Caddyfile exists: Docker creates a missing bind source as an empty directory instead of failing.
- `postit-api` has `ipv4_address: 172.30.0.21`, and neither `postit-api` nor `postit-worker` has a `build:` section.
- `postit-zitadel-login` mounts `postit-zitadel-login-pat` at `/login-client`.

Validate the Caddyfile with `docker run --rm -e POSTIT_DOMAIN=example.com -v "$PWD/deploy/local-vm/Caddyfile:/etc/caddy/Caddyfile:ro" caddy:2-alpine caddy validate --config /etc/caddy/Caddyfile`.

Then rehearse the first boot's start, which no other check covers: run the same `config` command with `POSTIT_OIDC_AUDIENCE=pending-bootstrap` and the step 1 service names, and confirm it resolves.

- [ ] **Step 5: Commit Task 7**

```sh
git add deploy/local-vm docker/.env.example tests/scripts/backup.sh
git update-index --chmod=+x deploy/local-vm/backup.sh tests/scripts/backup.sh
git commit -m "feat(deploy): add local-vm Compose overlay, Caddyfile, backup timer, and runbook"
```

---

### Task 8: Operator docs, contract updates, deferred closures, and G1 verification plan

**Files:**
- Modify: `docs/configuration.md`, `docs/deployment.md`, `docs/scripts.md`, `README.md`, `AGENTS.md`, `docs/contracts/03. publishing roadmap.md`, `docs/contracts/04. infrastructure and tooling.md`, `docs/plans/2026-10-30-c1-c2-contacts-email-agent-deferred.md`, `docs/plans/2026-12-29-d6c2-contacts-email-deferred.md`
- Create: `docs/plans/2027-01-02-g1-first-deployment-verification.md`

- [ ] **Step 1: Update operator and contract docs**

1. `docs/configuration.md` (`rate_limit.email_events` is already there from Task 1): document `no-transform` on `/legal/*`, and the local-VM Compose variables (`POSTIT_DOMAIN`, `POSTIT_ZITADEL_STEPS_FILE`, `POSTIT_OIDC_*`, `POSTIT_PUSH_*`).
2. `docs/deployment.md`: link to `deploy/local-vm/README.md` under "Where it can run", note `no-transform` in "Legal pages", note production secrets stay out of `!ref/vault.7z`, and reference the GHCR release workflow. Also correct what G1 makes wrong there: the expected legal `Cache-Control` value, "re-pack `vault.7z`" wherever production secrets are meant (VAPID key, identity-mail key, Android keystore), registration being closed by default outside development, the bootstrap's second-factor default following `--env` instead of `POSTIT_ENV`, and the webhook endpoint needing a host Zitadel can resolve when the provider is created.
3. `docs/scripts.md` & `README.md`: document `vault` production exclusion, `vault init production --local-vm`, `db migrate <add|run|revert|info>`, `compose ... production --local-vm`, and `doctor check production --local-vm`.
4. `AGENTS.md`: append G1 to "Built so far", update the "first deployment" bullet to point to `deploy/local-vm/`, and note the migration-freeze policy once production holds data.
5. `docs/contracts/03. publishing roadmap.md`: add `**As built (G1).**` under Phase G1 summarizing the design, plan, pre-G1 fixes, tooling changes, remote bootstrap, release workflow, local-VM recipe, and verification file.
6. `docs/contracts/04. infrastructure and tooling.md`: update Status line to note V1 production exclusion and V4 `db migrate` are built in G1, and correct V4's `DATABASE_URL` rule: in development it comes from `!ref/vault/development/postgres.env`, as for `db prepare`, not from `development.toml` plus `postit.env`.
7. Mark resolved entries in `docs/plans/2026-10-30-c1-c2-contacts-email-agent-deferred.md` (`rate_limit.email_events` and NUL rejection; leave `email_events.link_index` open for E3) and `docs/plans/2026-12-29-d6c2-contacts-email-deferred.md` (Entry 1 deleted contact lists; leave Entry 2 consent date open for the next web-contacts branch).

- [ ] **Step 2: Write `docs/plans/2027-01-02-g1-first-deployment-verification.md`**

List every human/operator check with what to check, why an agent cannot do it, and pass criteria:
1. Tag `v0.1.0` (or first release tag) and verify `.github/workflows/release.yml` publishes `ghcr.io/<owner>/postit-server` without `mock-agent` and outputs an immutable `@sha256:` digest. Open the package's settings on GitHub and confirm its visibility is Private: the repository is public, and GitHub's documentation is not consistent on whether a package pushed by a workflow inherits that. Confirm that an anonymous `docker pull` is refused.
2. Provision and harden the local Linux VM per `deploy/local-vm/README.md`, run `./vault.sh init production --local-vm`, store secrets in password manager + offline encrypted copy, and configure Cloudflare Tunnel.
3. Edit copies of `docs/legal/{privacy,terms,data-deletion}.md` with real operator details, have them reviewed for jurisdiction, and configure `POSTIT_LEGAL_*` (carried from G0 deferred #1).
4. Complete the two-step first boot + remote `cargo xtask zitadel-bootstrap --env production` and `--check`; confirm `./doctor.sh check production --local-vm` passes cleanly.
5. From outside the host, signed out, verify `https://api.<domain>/legal/{privacy,terms,data-deletion}` answer `200` with `Cache-Control: public, max-age=300, no-transform`, readable light/dark rendering, un-obfuscated contact email, and web/mobile legal links open them (carried from G0 deferred #2).
6. Sign in on `https://app.<domain>` as the bootstrap admin, force-change password and enroll MFA, verify Zitadel identity email arrives via postit's internal `identity_mail` listener, verify `GET /api/v1/admin/audit?kind=...` records the real client IP (not `172.30.0.20`), and verify Web Push (`GET /api/v1/push/vapid-public-key` + live notification).
7. Register the TikTok developer app following `docs/developer-apps.md` section 1, request its Content Posting API audit, and record status/date in `docs/developer-apps.md` (carried from G0 deferred #3).
8. Verify reboot survival (`sudo reboot` -> every container returns healthy, sign-in and media still work).
9. Run `deploy/local-vm/backup.sh` via systemd, confirm encrypted `.tar.age` arrives off-VM, perform a full restore drill onto a fresh stack using the off-VM backup + password-manager secrets + `age` private key, and confirm sign-in, sealed credentials opening, media serving, and scheduled deliveries resuming.
10. Freeze `backend/crates/data/migrations/0001_InitialSchema.sql` once production holds live data.
11. Upload a large video (at least 1 GB) from the web client and from the Android app through the tunnel. Completing an upload may take up to `media.complete_timeout` (10 minutes), while Cloudflare ends a request that gets no answer after roughly 100 seconds. Pass: the video becomes ready without the person uploading it again. Otherwise record the result and open an issue.

Close the file with a section "Checks already waiting for G1" that links each entry below without copying it. The result is recorded in the origin file, which is renamed to its `-done` form when its last entry closes:
- `2027-01-02-g0-public-pages-developer-apps-verification-deferred.md`: all three entries (checks 3, 5, and 7 above).
- `2026-11-27-consolidated-verification.md`: live alert and digest email, sign-up and set-password forms (with registration opened for the check), rendering in real mail clients, one-click unsubscribe, TLS and STARTTLS against a relay, and browser push services.
- `2026-12-26-zitadel-upgrade-login-v2-verification.md`: Login V2 on qa and production.
- `2026-12-27-d6a-design-workspace-accounts-verification.md`: entry 2, switching to a second host.
- `2026-12-24-c4-slack-discord-verification-deferred.md`: the live webhook tests before go-live, and the deleted Slack image once the media host is public.
- `2026-12-25-c5-bluesky-mastodon-verification-deferred.md`: all four entries, before go-live.

- [ ] **Step 3: Commit Task 8**

```sh
git add docs README.md AGENTS.md
git commit -m "docs(g1): document local-vm deployment, script updates, deferred closures, and verification plan"
```

---

### Finishing the branch

- [ ] **Step 1: Run every repository quality gate**

From `backend/`:
```sh
cargo fmt --check
cargo clippy --workspace --all-targets --all-features -- -D warnings
cargo check --workspace --all-targets
cargo check -p postit-server
cargo check -p postit-server --no-default-features
cargo deny check
cargo xtask openapi --check
SQLX_OFFLINE=true cargo check --workspace --all-targets
cargo test --workspace
```
From `web/`:
```sh
pnpm typecheck
pnpm lint
pnpm format:check
pnpm test
pnpm build
```
From `mobile/`:
```sh
dart format --output=none --set-exit-if-changed lib/main.dart lib/data lib/state lib/ui test integration_test
flutter analyze
flutter test
```
From repository root:
```sh
bash tests/scripts/run.sh
```
Expected: every check exits 0 with zero warnings or regressions.

- [ ] **Step 2: Review the full diff against Review Focus and Global Constraints before merging**

Run `git status` and `git diff stage...HEAD --stat`, verify no secrets or `!ref/vault/` files are staged or tracked, and verify every item in Review Focus has a passing test.
