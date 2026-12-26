# Zitadel v4.23.2 and Login V2 Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** The development stack runs Zitadel v4.23.2 with its separate Login V2 container, and sign-in, reload, sign-up, password reset, and sign-out all work from postit's web client.

**Architecture:** `postit-zitadel-login` runs beside `postit-zitadel` and reads its access token from a volume that Zitadel writes at first boot. `postit-nginx-infra` keeps the one public origin, `https://postit.local:44300`, and sends `/ui/v2/login` to the new container. The web client stops using `prompt=none`, which Login V2 does not honor.

**Tech Stack:** Docker Compose, nginx 1.27, Zitadel and zitadel-login v4.23.2, Rust 2024 (`cargo xtask`), React with `oidc-client-ts` and Vitest, Playwright, Bash and PowerShell operator scripts.

**Spec:** none; the design is in "Decisions" and "What was measured" below. The reference is `../axon` at `ecaa03b` (Zitadel v4.22.1).

**Deferred entries pulled in:** "The `identity_unreachable` startup reason is never raised" of `docs/plans/2026-11-27-d4a-workspace-accounts-deferred.md` (Task 5). No other open entry has a matching trigger.

## Decisions

1. **Reset, not in-place upgrade.** `steps.yaml` creates the login client and its token only when the instance is first created. Each developer resets the development stack once. No qa or production Zitadel exists yet.
2. **The web client restores a session with an ordinary redirect.** It redirects on load only when this browser has signed in before (`postit.loginHint` is present), without `prompt=none`. A live session returns a code without a page. An ended one shows the password page instead of postit's own sign-in page; this is a visible change.
3. **The cookie secret gets its own vault file**, `zitadel-login.env`, so the login container never receives the master key or the database password. axon does not set this secret; v4.19.2 and later warn without it.
4. **`EMAIL_VERIFICATION` is on.** The built-in login always verified a new user's email. Login V2 skips it by default, and postit relies on `email_verified`.
5. **The built-in login stays reachable at `/ui/login/`.** Mail for a user an admin or the API creates still links there. Its nginx injection does not change.
6. **The login keeps its own theme choice.** Login V2 resets its theme on every page, so a script saves the choice in the login's `localStorage`. axon shares it with the web client through a cookie; postit does not, because its theme is stored per origin.

## What was measured

On a throwaway v4.23.2 stack with this configuration, 2026-12-26, in Chromium:

| Case | Result |
| --- | --- |
| First boot to healthy | about 75 seconds, image download included |
| `prompt=none`, no session | the interactive login name page, never `login_required` |
| `prompt=none`, a session for a different `login_hint` | HTTP 400, raw JSON `{"error":"No active session found"}` |
| No `prompt`, session and matching hint | a code at once, no page shown |
| No `prompt`, hint without a session | the password page for that user |
| Sign-up | one verification mail; the link opened in the same browser returns to the app |
| Password reset link | same browser returns to the app; another browser ends at `defaultRedirectUri` |
| Sign-out, then sign-in without a hint | an account picker |
| User created through the API | the mail links to `/ui/login/user/init`, which works |
| Token audience, issuer, `preferred_username` | unchanged |
| Restrictions and login translation calls, run twice | 200 both times |

Not measured: the return to the mobile apps' custom scheme, and postit's own webhook receiving v4.23.2 mail. Task 2, Step 7 checks the first in isolation, before any other work depends on it, and Task 8 confirms both on the real stack.

## Global Constraints

- US English in code, comments, copy, commits, and docs.
- Both images are pinned to the same tag, `v4.23.2`. v4.23.2 requires Zitadel and its login to be upgraded together.
- Secrets live only in `!ref/vault/`. Never print, log, or commit a value. Agents never run `vault pack`.
- Every script change is made in both the `.sh` and the `.ps1` twin.
- **Agents never run `compose down --volumes` or otherwise delete a volume without the maintainer's explicit approval at that moment.**
- Cargo: run from `backend/` with `CARGO_TARGET_DIR=K:/cargo-target/postit`.
- Web: `pnpm`, never npm, in PowerShell; `pnpm exec vitest run <path>` from `web/`. A task that changes `web/` also runs its lint, type check, and format check.
- Run only the tests a task names. `cargo fmt --check` and `cargo clippy --workspace --all-targets --all-features -- -D warnings` run before each commit that changes Rust.
- Subagents: `sonnet` for implementers and per-task reviewers, `opus` for the final branch review.
- Commit trailer: `Co-Authored-By: <model that did the work> <noreply@anthropic.com>`.

## Review Focus

1. A reload while another account's session is open, or after the session ended: a login page, never raw JSON (Task 5, Step 1).
2. A database volume from v4.19.1: `compose up` stops at the unhealthy login container, and `doctor` names the reset, also while the old `postit-nginx-infra` still runs (Task 2, Step 5).
3. Zitadel down when the user presses "Sign in": a message, not a dead button (Task 5, Step 1).
4. A provider that sends no `preferred_username`: a reload still restores (Task 5, Step 1).
5. Zitadel or the login recreated while nginx runs: no lasting 502 (Task 2, Step 7).
6. Back from the login page to postit: the sign-in page, never an endless "Loading" (Task 5, Step 1).
7. Zitadel down when the user signs out: the local session ends and a message says so (Task 5, Step 1).

## File Structure

| File | Responsibility |
| --- | --- |
| `docker/docker-compose.development.yml`, `docker/zitadel/steps.yaml` | The two pinned containers, the token volume, health order, the login client |
| `docker/shared/nginx/infra.conf` | Routes `/ui/v2/login`, resolves containers again after a restart, injects the assets |
| `docker/zitadel/login/login-v2.{js,css}` (new) | Password eye, saved theme, alert contrast, hidden language picker |
| `vault`, `doctor`, `scripts/lib/common` (`.sh` and `.ps1`), `tests/scripts/*` | The new vault file and its checks |
| `backend/xtask/src/zitadel_bootstrap.rs` | Requires Login V2, English only, postit's wording, `--check` |
| `backend/crates/mail/tests/*` | Fixtures with Login V2 links |
| `web/src/auth/*`, `web/src/config/runtime.ts`, `web/src/i18n/en-US/common.json` | Restore without `prompt=none`; Back from the login page; the unreachable notices |
| `web/e2e/support.ts`, `web/e2e/signin.spec.ts` (new) | Sign-in helper and the restore flow |

## Before Task 1

- [ ] Confirm that `c5-bluesky-mastodon` and `ui-sidebar-zitadel-theme` are merged into `stage`. The second edits `infra.conf` and `docs/deployment.md` too, and adds a theme switcher to the built-in login; keep that switcher, it serves only `/ui/login/`. If either is not merged, ask the maintainer. On 2026-12-26 neither was, and C5 was blocked: `2026-12-25-c5-bluesky-mastodon-verification.md` has an open "Before merging" entry, starting the server on a fresh development database. That entry is the maintainer's; remind them, and do not do it.
- [ ] Create the branch `zitadel-login-v2` from `stage`. Commit this plan and its `-verification.md` file, both untracked until then, as `docs(plans): add the Zitadel v4.23.2 and Login V2 plan`. Leave other uncommitted files alone.
- [ ] Check https://github.com/zitadel/zitadel/releases for a release after v4.23.2 that fixes a security issue. If there is one, tell the maintainer; do not change the pin on your own.

---

### Task 1: The login's vault file

**Files:**
- Modify: `scripts/lib/common.sh`, `scripts/lib/common.ps1` (`vault_files` and its twin)
- Modify: `vault.sh:220`, `vault.ps1:215`, `doctor.sh:174`, `doctor.ps1:166`
- Test: `tests/scripts/lib.sh`, `tests/scripts/vault_init.sh`, `tests/scripts/doctor.sh`

**Interfaces:**
- Produces: `!ref/vault/development/zitadel-login.env` with `ZITADEL_SESSION_COOKIE_SECRET`, at least 32 characters. qa and production have no such file.

- [ ] **Step 1: Write the failing tests**

In `lib.sh`, add `LOGIN_KEY='login-cookie-secret-0123456789abcdef'` beside `ZITADEL_KEY`, and have `write_vault` write it to `zitadel-login.env` for development unless it is `__missing__`.

In `vault_init.sh`, `test_init_development_writes_every_file`:

```bash
check "$1: login cookie secret" matches "$(value development/zitadel-login.env ZITADEL_SESSION_COOKIE_SECRET)" "$random"
```

The expected file list becomes `./development/postgres.env ./development/postit.env ./development/zitadel-login.env ./development/zitadel.env `, and the Linux modes gain one `600`. Beside the qa and production `no zitadel.env` check, add the same check for `zitadel-login.env`.

In `doctor.sh`, add `test_development_needs_the_login_cookie_secret`, in the style of `test_development_needs_the_zitadel_master_key`: exit 1 naming `ZITADEL_SESSION_COOKIE_SECRET` when the key is missing; exit 1 with `shorter than 32 characters` for a 31-character value; exit 1 naming `!ref/vault/development/zitadel-login.env` when the file is missing. No output contains the value.

- [ ] **Step 2: Run them and see them fail**

Run: `bash tests/scripts/vault_init.sh </dev/null` and `bash tests/scripts/doctor.sh </dev/null`, in parallel.
Expected: the new checks fail for both the `sh` and the `ps1` half.

- [ ] **Step 3: Implement in both twins**

- `vault_files development` lists `postgres.env postit.env zitadel.env zitadel-login.env`.
- `vault init development` fills `ZITADEL_SESSION_COOKIE_SECRET` with 43 random base62 characters.
- `doctor` reports `zitadel-login.env: ZITADEL_SESSION_COOKIE_SECRET is missing or empty`, or `... is shorter than 32 characters`.

- [ ] **Step 4: Run the tests again, plus `tests/scripts/compose.sh`, which reads the same file list**

Expected: all pass.

- [ ] **Step 5: Commit** as `feat(vault): add the Zitadel login's cookie secret`

---

### Task 2: The stack

**Files:**
- Modify: `docker/docker-compose.development.yml`, `docker/zitadel/steps.yaml`, `docker/shared/nginx/infra.conf`
- Create: `docker/zitadel/login/login-v2.js`, `docker/zitadel/login/login-v2.css` (both in the appendix)
- Modify: `doctor.sh:326-346`, `doctor.ps1:316-340` (the `identity` row)
- Modify: `tests/scripts/fakes/tool.sh`, `tests/scripts/fakes/tool.ps1`
- Test: `tests/scripts/doctor.sh`, `web/src/theme/zitadelThemeSwitcher.test.ts` (reads `infra.conf`; run only)

**Interfaces:**
- Consumes: `zitadel-login.env` from Task 1.
- Produces: services `postit-zitadel-volume-init` and `postit-zitadel-login`; volume `postit-zitadel-login-pat`; Login V2 at `https://postit.local:44300/ui/v2/login`.

- [ ] **Step 1: Create the login client in `steps.yaml`**

Under `FirstInstance`: `LoginClientPatPath: /login-client/login-client.pat` and `DefaultLanguage: en`. Under `Org`:

```yaml
        LoginClient:
            Machine:
                Username: login-client
                Name: Zitadel login container
            Pat:
                ExpirationDate: "2099-01-01T00:00:00Z"
```

- [ ] **Step 2: Change the compose file**

`postit-zitadel-volume-init`: image `postgres:18` (already used), `user: "0"`, `network_mode: none`, entrypoint `["chown", "1000:1000", "/login-client"]`, the token volume at `/login-client`. Zitadel runs as user 1000 and cannot write to a new volume.

`postit-zitadel`: image `ghcr.io/zitadel/zitadel:v4.23.2`; mount the token volume; depend on the init service with `service_completed_successfully`. Replace `--externalDomain` and `--externalPort` with environment variables, because the health check reads only the configuration:

```yaml
            ZITADEL_EXTERNALDOMAIN: postit.local
            ZITADEL_EXTERNALPORT: "44300"
            ZITADEL_EXTERNALSECURE: "true"
            ZITADEL_TLS_ENABLED: "false"
        healthcheck:
            test: ["CMD", "/app/zitadel", "ready"]
            interval: 3s
            timeout: 10s
            retries: 40
            start_period: 20s
```

Keep `--tlsMode external`, `--masterkeyFromEnv`, the denylist, and `extra_hosts`. Update the image comment: the fixtures were checked against v4.23.2, and both Zitadel images move together.

`postit-zitadel-login`:

```yaml
        image: ghcr.io/zitadel/zitadel-login:v4.23.2
        container_name: postit-zitadel-login
        restart: unless-stopped
        env_file:
            - "../!ref/vault/development/zitadel-login.env"
        environment:
            ZITADEL_API_URL: http://postit-zitadel:8080
            NEXT_PUBLIC_BASE_PATH: /ui/v2/login
            ZITADEL_SERVICE_USER_TOKEN_FILE: /login-client/login-client.pat
            CUSTOM_REQUEST_HEADERS: "Host:postit.local:44300,X-Forwarded-Proto:https"
            EMAIL_VERIFICATION: "true"
        healthcheck:
            test: ["CMD", "/usr/local/bin/node", "/app/healthcheck.mjs", "/ui/v2/login/ready"]
            interval: 3s
            timeout: 10s
            retries: 20
```

It mounts the token volume read-only, joins `postit-net`, and depends on `postit-zitadel` with `service_healthy`. `postit-nginx-infra` depends on `postit-zitadel-login` with `service_healthy`. Declare `postit-zitadel-login-pat` under `volumes:` in this file, so `down --volumes` removes it with the database.

- [ ] **Step 3: Change `infra.conf`**

In the server block add `resolver 127.0.0.11 valid=10s ipv6=off;`, `set $zitadel postit-zitadel:8080;`, and `set $zitadel_login postit-zitadel-login:3000;`. Every `proxy_pass` uses its variable, with no path after it. Add `location /ui/v2/login` with the same header set as `/ui/login/`, `sub_filter_once on`, and:

```nginx
sub_filter '</head>' '<link rel="stylesheet" href="/postit-login/login-v2.css"><script src="/postit-login/login-v2.js"></script></head>';
```

The script has no `defer`: it must run before the login's own scripts. Leave the `/ui/login/` injection alone, and say in its comment which mails still lead there (Decision 5).

- [ ] **Step 4: Create the two asset files from the appendix**

- [ ] **Step 5: Tell the user about an old volume**

Compose leaves `depends_on` out of a service's configuration hash, so a plain `up` on an old volume does not recreate `postit-nginx-infra`. It keeps running with the old `infra.conf`, and discovery can still answer 200. A check of discovery alone would then report PASS, so `doctor` also asks for the login.

First the tests. Both `fakes/tool` halves print `FAKE_CURL_LOGIN_STATUS` when the tool is `curl` and its arguments contain `/ui/v2/login/ready`, and `FAKE_CURL_STATUS` for any other `curl` call; unset prints nothing, as today. In `tests/scripts/doctor.sh`, beside the existing `identity` case:

| Discovery | Login | Row |
| --- | --- | --- |
| 200 | 200 | `PASS  identity  Zitadel and its login answer on https://postit.local:44300` |
| 200 | 404 | `FAIL`, `Zitadel's login did not answer (HTTP 404)`, with the reset |
| 200 | 502 | `FAIL`, `Zitadel's login did not answer (HTTP 502)`, with the reset |
| 502 | not called | `FAIL`, `postit-nginx-infra cannot reach Zitadel (HTTP 502)`, with the reset |
| nothing | not called | `FAIL`, `Zitadel's discovery document did not answer (HTTP none)`, with the reset |

Then change both twins. The second request goes to `https://postit.local:44300/ui/v2/login/ready` with the same flags, only after discovery answered 200. Every failure has the same fix: `./compose.sh up, then ./compose.sh logs development postit-zitadel postit-zitadel-login; a database from before Zitadel v4.23.2 needs ./compose.sh down --volumes, up, and cargo xtask zitadel-bootstrap` (the `.ps1` twin names `./compose.ps1` and `-Volumes`). Remove the comment that says nginx resolves `postit-zitadel` once.

Run: `bash tests/scripts/doctor.sh </dev/null`. Expected: PASS.

- [ ] **Step 6: Check the files without touching the running stack**

Run `./vault.sh init development --force` first; it adds the missing `zitadel-login.env` and changes nothing else.
Run: `./compose.sh config development --quiet`. Expected: exit 0.
Run: `docker run --rm -v <repo>/docker/shared/nginx/nginx.conf:/etc/nginx/nginx.conf:ro -v <repo>/docker/shared/nginx/infra.conf:/etc/nginx/conf.d/infra.conf:ro -v <repo>/docker/shared/nginx/certs:/etc/nginx/certs:ro nginx:1.27-alpine nginx -t`. Expected: `test is successful`.
Run, from `web/`: `pnpm exec vitest run src/theme/zitadelThemeSwitcher.test.ts`. Expected: PASS; the `/ui/login/` injection did not change.

- [ ] **Step 7: Prove a first boot in isolation**

The maintainer's stack keeps running, so the copy must share nothing with it. In a new temporary directory outside the repository:

- Copy `docker/` without `zitadel/machinekey/` and without `.env`. Both compose files are needed: `postit-postgres` is defined in `docker-compose.yml`.
- Create throwaway secrets with `POSTIT_VAULT_DIR=<tmp>/!ref/vault POSTIT_VAULT_ARCHIVE=<tmp>/!ref/vault.7z ./vault.sh init development`; the copied `env_file:` paths then resolve to them.
- In the copies, change `name: postit` to `name: zprobe`, and every `container_name`. Volumes follow the project name.
- Remove the `5432:5432` port: the running stack holds it, and nothing here needs it.
- Change the subnet `172.30.0.0/24` to a free one, such as `172.30.90.0/24`: Docker refuses an overlapping network.
- Change 44300 to 44390 in `ZITADEL_EXTERNALPORT`, `CUSTOM_REQUEST_HEADERS`, the published port, and `listen` in `infra.conf`.

Before starting, run `docker compose ... config` on the copies and check that no name, port, or subnet of the running stack is left. Start it and check:

- every service becomes healthy, and `/ui/v2/login/loginname` shows the login;
- after `docker compose up -d --force-recreate` of Zitadel and of the login, the same URL answers 200 within 15 seconds of both being healthy, without restarting nginx;
- the password eye toggles, a dark theme chosen on the first page survives on the password page, and no language picker shows;
- **the return to the mobile apps:** create a project and an application of type Native in the probe, through its console or the management API, with the settings of `native_oidc_config()` in `zitadel_bootstrap.rs`. With Playwright, start an authorization-code request with PKCE for that client and the redirect `postit-dev://auth/callback`, sign in as `admin@postit.com`, and record the browser's navigation request. Expected: it goes to `postit-dev://auth/callback?code=...`. Repeat it with the session still open, where the login answers without a page.

If the mobile return fails, stop: do not commit and do not start Task 3. Record what the browser did and ask the maintainer, because the plan cannot merge without it.

Then remove only that project, `docker compose -p zprobe down -v`, and delete the temporary directory, which holds a copy of the certificate key. The maintainer's `postit` stack is never stopped here.

- [ ] **Step 8: Commit** as `feat(docker): run Zitadel v4.23.2 with the Login V2 container`

---

### Task 3: The bootstrap

**Files:**
- Modify: `backend/xtask/src/zitadel_bootstrap.rs` (`run`, `ensure_builtin_login`, `check_identity_mail`'s caller, `mod tests`)

**Interfaces:**
- Produces: `cargo xtask zitadel-bootstrap` and `--check` cover the login. Function names below are private to the module.

- [ ] **Step 1: Write the failing unit tests**

```rust
#[test]
fn login_requests_are_postits() {
    assert_eq!(login_v2_body(), json!({ "loginV2": { "required": true } }));
    assert_eq!(
        restrictions_body(),
        json!({ "disallowPublicOrgRegistration": true, "allowedLanguages": { "list": ["en"] } })
    );
    assert_eq!(
        login_translation_body(),
        json!({
            "instance": true,
            "locale": "en",
            "translations": {
                "common": { "title": "Sign in to postit" },
                "loginname": { "labels": { "loginname": "Email" } },
                "register": { "description": "Create your postit account." }
            }
        })
    );
}

#[test]
fn login_state_is_compared_with_what_zitadel_returns() {
    assert!(login_v2_is_required(&json!({ "loginV2": { "required": true, "source": "SOURCE_INSTANCE" } })));
    assert!(!login_v2_is_required(&json!({ "loginV2": { "source": "SOURCE_INSTANCE" } })));
    assert!(restrictions_are_current(
        &json!({ "disallowPublicOrgRegistration": true, "allowedLanguages": ["en"] })
    ));
    assert!(!restrictions_are_current(&json!({ "allowedLanguages": ["en", "de"] })));
    let ours = login_translation_body()["translations"].clone();
    assert!(login_translation_is_current(&json!({ "etag": "x", "translations": ours })));
    assert!(!login_translation_is_current(&json!({ "translations": {} })));
}
```

- [ ] **Step 2: Run** `cargo test -p xtask zitadel_bootstrap`. Expected: it does not compile.

- [ ] **Step 3: Implement**

- Remove `ensure_builtin_login`. Add the three body functions (`-> Value`) and the three comparisons (`(&Value) -> bool`). The language list comes from `MESSAGE_LANGUAGES`.
- `async fn login_is_current(client: &reqwest::Client, token: &str) -> Result<Vec<&'static str>>` returns the names of the out-of-date parts: `login v2`, `restrictions`, `login wording`.
- `async fn ensure_login(client: &reqwest::Client, token: &str) -> Result<()>` writes only those parts and prints one line for each. `run` calls it where it called `ensure_builtin_login`.
- `--check` runs the existing mail check and this one, and fails with ``the login is out of date: <parts>; run `cargo xtask zitadel-bootstrap` ``.

| Part | Read | Write |
| --- | --- | --- |
| login v2 | `GET /v2/features/instance?inheritance=true` | `PUT /v2/features/instance` |
| restrictions | `GET /admin/v1/restrictions` | `PUT /admin/v1/restrictions` |
| login wording | `GET /v2/settings/hosted_login_translation?instance=true&locale=en&ignoreInheritance=true` | `PUT /v2/settings/hosted_login_translation` |

The login policy, branding, message texts, mail provider, and applications need no change.

- [ ] **Step 4: Run** `cargo test -p xtask zitadel_bootstrap`. Expected: PASS.
- [ ] **Step 5: Commit** as `feat(xtask): bootstrap Zitadel's Login V2`

---

### Task 4: Identity mail fixtures

**Files:**
- Modify: `backend/crates/mail/tests/fixtures/zitadel/verify_email_code.json`, `password_reset_link.json`
- Modify: `backend/crates/mail/tests/identity.rs:7` and `backend/crates/mail/tests/snapshots/identity__*.snap`

v4.23.2 sends the same payload with two differences: the links point to Login V2, and `args` gains `"passwordSet": true`. No production code changes.

- [ ] **Step 1: Edit the fixtures.** Add `passwordSet` to both. Keep the placeholder values. The links become:

```text
https://postit.local:44300/ui/v2/login/verify?code=ABCDEF&userId=1&organization=2&requestId=oidc_V2_3&mailId=4
https://postit.local:44300/ui/v2/login/password/set?code=ABCDEF&userId=1&organization=2&requestId=oidc_V2_3&mailId=4
```

- [ ] **Step 2: Set `URL` in `identity.rs` to the first link and run** `cargo test -p postit-mail --test identity`. Expected: only snapshot tests fail.
- [ ] **Step 3: Accept the snapshots.** The diff may contain the link and nothing else.
- [ ] **Step 4: Run the other readers of the fixture:** `cargo test -p postit-api --test identity_mail --test identity_mail_leak` and `cargo test -p postit-server --test smoke identity`. Expected: PASS. The leak test must still prove that the code and the whole link stay out of the logs.
- [ ] **Step 5: Commit** as `test(mail): use Zitadel v4.23.2 payloads`

---

### Task 5: Session restore without `prompt=none`

**Files:**
- Modify: `web/src/auth/SessionProvider.tsx`, `web/src/auth/session.ts`, `web/src/auth/userManager.ts:20` (comment only)
- Modify: `web/src/config/runtime.ts:7`, `web/src/i18n/en-US/common.json`
- Modify: `docs/plans/2026-11-27-d4a-workspace-accounts-deferred.md`
- Test: `web/src/auth/SessionProvider.test.tsx`, `web/src/auth/session.test.ts`, `web/src/StartupError.test.tsx`

**Interfaces:**
- Produces: `LOGIN_HINT_KEY` now also means "this browser has signed in before"; an empty string is a valid value. `Session` keeps its shape.

- [ ] **Step 1: Write the failing tests** in `SessionProvider.test.tsx`

| Test | Setup | Assertion |
| --- | --- | --- |
| `restores once per tab with an ordinary redirect, even under StrictMode` | hint `member@postit.com` | one `signinRedirect` call, exactly `{ login_hint: 'member@postit.com', extraQueryParams: { ui_locales: 'en-US' } }`; `postit.restoreAttempted` is `1` |
| `never sends prompt=none` | same | the call has no `prompt` property |
| `a browser that never signed in shows the sign-in page without a redirect` | no hint | `signedOut\|`, no `signinRedirect` |
| `restores without a hint when the provider sent no login name` | hint `''` | one call, exactly `{ extraQueryParams: { ui_locales: 'en-US' } }` |
| `remembers a sign-in that has no login name` | signed in, profile `{ sub: 's' }` | `postit.loginHint` is `''` |
| `says the sign-in service cannot be reached when a restore cannot start` | hint set; `signinRedirect` rejects with `new TypeError('Failed to fetch')` | `signedOut\|The sign-in service cannot be reached. Try again.` |
| `says so when Sign in cannot start, and clears it on the next try` | attempted; first call rejects the same way, second never settles | the notice after the first click, no notice after the second |
| `Back from the login page shows the sign-in page` | hint set, `signinRedirect` never settles; wait for its call, then dispatch `Object.assign(new Event('pageshow'), { persisted: true })` | `loading\|` before the event, `signedOut\|` after it; still one `signinRedirect` call |
| `an ordinary page load does not end a restore` | same, with `persisted: false` | still `loading\|` |
| `Back during callback recovery shows the notice` | the missing-state callback, `signinRedirect` never settles, then the persisted event | `signedOut\|Sign-in could not be completed. Try again.` |
| `signing out ends the local session when the sign-in service is down` | signed in; `signoutRedirect` rejects with `new TypeError('Failed to fetch')`; `removeUser` fires `addUserUnloaded` | `removeUser` called once; `signedOut\|` with the `auth.signOutUnreachable` text; no `signinRedirect` |

These replace the two `prompt=none` tests. The tests for one attempt per tab, sign-out, the expired notice, and callback recovery stay; set a hint in any that needs a restore. Delete `silent_errors_show_no_notice` from `session.test.ts`, and `identity_unreachable` from the list in `StartupError.test.tsx`.

- [ ] **Step 2: Run** `pnpm exec vitest run src/auth src/StartupError.test.tsx`. Expected: the new tests fail.

- [ ] **Step 3: Implement**

- Restore: read the hint before marking the tab. `null`, or blocked storage, means no redirect and `restoring` false. Otherwise redirect as the tests state.
- Remember: store `loginName ?? ''` after a sign-in.
- Remove `SILENT_ERRORS` and `isSilentRestoreError`. Rewrite the comments on `LOGIN_HINT_KEY`, `RESTORE_KEY`, `signOut`, and the restore: Login V2 ignores `prompt=none`, and answers 400 with raw JSON when it holds a session for another user (zitadel/zitadel#12165).
- Add `auth.unreachable`: `The sign-in service cannot be reached. Try again.` Show it when `signinRedirect` rejects in the restore or in `signIn`; a `DOMException` (blocked storage) shows `auth.failed` instead. It wins over an older callback error or the expired notice. Callback recovery keeps its own message.
- Back from the login page: the browser may restore postit from its back/forward cache, with `restoring` still true, and `Gate` would show "Loading" until a reload. Listen for `pageshow` on `window`, and when `event.persisted` is true set `restoring` and `canRecover` to false. Do not use the promise for this: `signinRedirect` of `oidc-client-ts` 3.5.0 resolves on any `pageshow`, the first page load included.
- Sign-out: when `signoutRedirect` rejects, call `userManager.removeUser()` and show the new `auth.signOutUnreachable`: `You are signed out of postit, but the sign-in service could not be reached, so its own session may still be open.` Today the rejection is ignored, and the button can seem to do nothing.
- Rewrite the comment at `userManager.ts:20`: a reload restores the session with an ordinary top-level redirect.
- Remove `identity_unreachable` from `StartupReason` and from the catalog.

- [ ] **Step 4: Run the tests from Step 2, the i18n catalog test (`pnpm exec vitest run src/i18n`), lint, type check, and format check.** Expected: PASS.

- [ ] **Step 5: Close the deferred entry.** Note in the D4a file: a failed provider lookup is reported on the sign-in page, where the user can try again, not at startup. Both of its entries are now resolved, so `git mv` it to `2026-11-27-d4a-workspace-accounts-deferred-done.md`.

- [ ] **Step 6: Commit** as `fix(web): restore a session without prompt=none`

---

### Task 6: End-to-end sign-in

**Files:**
- Modify: `web/e2e/support.ts` (`login`)
- Create: `web/e2e/signin.spec.ts`

- [ ] **Step 1: Change `login()`** to press `Continue` (`/^continue$/i`) in both places. Its label queries already match the new pages.

- [ ] **Step 2: Write `signin.spec.ts`**, opt-in like the other specs:

- `a reload keeps the user signed in without a password`: sign in as the owner, reload, and see the `Main` navigation; no page under `/ui/v2/login` shows a password field.
- `a reload with another user's hint asks for that user's password`: signed in as the owner, set `postit.loginHint` to `DELEGATE` and reload; the page shows the exact `Password` field, and its body does not contain `No active session found`.
- `signing out ends on postit's sign-in page`: sign out; the `Sign in` button shows, and a reload shows it again.

- [ ] **Step 3: Type check** with `pnpm exec tsc --noEmit -p tsconfig.node.json`, then lint. Expected: PASS. Task 8 runs the specs.
- [ ] **Step 4: Commit** as `test(e2e): sign in through Login V2`

---

### Task 7: Documentation

**Files:** each is listed with what must change. Search for `ui/login`, `built-in login`, `prompt=none`, and `zitadel.env` at the end; every remaining hit must still be true.

- [ ] **Step 1: `README.md`**
  - Setup and reset: first boot takes longer and `compose up` now waits for it; the bootstrap requires Login V2 instead of turning it off.
  - Vault layout and file table: `zitadel-login.env`.
  - Troubleshooting: replace the `/ui/v2/login/login` 404 entry with "`postit-zitadel-login` never becomes healthy": the database predates v4.23.2, so reset it.
  - A short "Upgrading from Zitadel v4.19.1" note: get the new vault file (`./vault.sh unpack`, or `./vault.sh init development --force`), then reset. The reset deletes the postit development database too, and every user gets a new ID.
- [ ] **Step 2: `docs/deployment.md`**
  - Requirements: the provider no longer needs `prompt=none`; it needs the refresh-token grant.
  - Production Zitadel: run both images at one version; the login client (role `IAM_LOGIN_CLIENT`) and its token; `ZITADEL_SESSION_COOKIE_SECRET`; `EMAIL_VERIFICATION=true`; the `/ui/v2/login` route on the issuer's own host.
  - Instance settings: English only, public organization registration off, and the login wording.
  - New instances require organization domain verification since v4.23.0, and a user must pass the second factor before a forced password change.
  - An emailed link returns to the app only within one hour and in the browser that asked. Otherwise it uses the default redirect, which postit sets.
  - The optional login additions: the Login V2 files, beside the built-in login's.
- [ ] **Step 3: `docs/security.md`**: rewrite the row on framing and restore; add the cookie secret and the login client's token, and who can read each; say that a sign-out while the provider is down ends only postit's session.
- [ ] **Step 4: Contracts:** `02` (service list, Zitadel bootstrap, web sign-in line 297), `03` (D0c links; remove the `identity_unreachable` open item, line 895), `04` (vault layout and `init`, lines 33 and 52–54).
- [ ] **Step 5: The rest:** `AGENTS.md` (vault layout), `docs/scripts.md`, and both `scripts/SKILL.md` copies.
- [ ] **Step 6: Commit** as `docs: Zitadel v4.23.2 and Login V2`

---

### Task 8: Move the development stack and prove it

**Files:**
- Modify: `docs/plans/2026-11-27-consolidated-verification.md`, `docs/plans/2026-12-26-zitadel-upgrade-login-v2-verification.md`

- [ ] **Step 1: Ask the maintainer.** `./compose.sh down --volumes` deletes the whole development database: postit's data and every Zitadel user. State what is in it (count users, connected accounts, and posts first). Offer `./db.sh backup`, and say what it cannot do: it saves only the postit database, not Zitadel's. postit finds a user by `(oidc_issuer, oidc_subject)`, and the reset gives every user a new subject, so nobody can sign in to the restored rows. It is a copy to read from, not a way back. Do not go on without a clear yes.
- [ ] **Step 2: Reset.** Run `./compose.sh down --volumes`, `./compose.sh up`, `cargo xtask zitadel-bootstrap`, the same again, and `--check`. Expected: the second run changes nothing and `--check` exits 0. Start the server with the mock platforms (`cargo dev` from `backend/`, or a rebuilt development image with `up --app`), and the web client. Restart a server that ran before the bootstrap: the webhook's signing key is new.
- [ ] **Step 3: Run the specs in this order**, from `web/`, with `POSTIT_E2E=1`, `POSTIT_ADMIN_PASSWORD`, and `POSTIT_MEMBER_PASSWORD` set. Playwright runs files in parallel by default, and `d4a.spec.ts` needs the member that `smoke.spec.ts` approves.
  1. `pnpm exec playwright test smoke --workers=1`. Its member test passes only once per database, because it approves the member.
  2. `pnpm exec playwright test signin d4a --workers=1`.

  Expected: PASS. The other specs use the same helper and are not needed.
- [ ] **Step 4: Walk the mail links** with a Playwright script, reading the mail from the local SMTP tool: sign-up and password reset, each opened in a second tab and in another browser. The mail must be postit's own design, which proves the webhook and its signature on v4.23.2. The second tab ends at "Waiting for approval"; the other browser ends on postit's sign-in page.
- [ ] **Step 5: Confirm the mobile return on the real stack.** Task 2, Step 7 proved it in isolation; this checks the applications the bootstrap creates. With Playwright, authorize with the Android and the iOS client ID and redirect `postit-dev://auth/callback`, sign in, and record the browser's navigation request. Expected: it goes to `postit-dev://auth/callback?code=...`. A failure here blocks the merge.
- [ ] **Step 6: Delete the throwaway users** this task created, and only those.
- [ ] **Step 7: Record the results** in the D0c entry of the consolidated file and in this plan's verification file, then commit.
- [ ] **Step 8: Final review** of the whole branch, then fix every finding.

---

## Appendix: the login assets

Both files ran in the measured stack, except the first four CSS rules, which are axon's and move the theme buttons to the top corner. Task 2, Step 7 checks them.

`docker/zitadel/login/login-v2.css`:

```css
/* Additions to Zitadel's Login V2 pages, injected by postit-nginx-infra (infra.conf). */

/* The theme buttons go to the top corner, in the order system, light, dark, as in postit. */
div:has(> div > .w-32 > button[aria-haspopup="listbox"]) {
    position: static;
    padding-block: 80px;
}
div:has(> .w-32 > button[aria-haspopup="listbox"]) {
    position: absolute;
    inset-block-start: 0;
    inset-inline-end: 0;
    margin: 0;
}
.w-32:has(> button[aria-haspopup="listbox"]) + div {
    gap: 4px;
    reading-flow: flex-visual;
}
.w-32:has(> button[aria-haspopup="listbox"]) + div > button:nth-child(2) {
    order: -1;
}

/* Login V2 writes alerts in amber on pale yellow, a color the branding cannot set. */
html:not(.dark) .text-yellow-600 {
    color: #854d0e;
}

/* English is the only language postit ships, so the language picker has nothing to offer. */
.w-32:has(> button[aria-haspopup="listbox"]) {
    display: none;
}
```

`docker/zitadel/login/login-v2.js`:

```js
// Additions to Zitadel's Login V2 pages, injected by postit-nginx-infra (infra.conf) and served from the
// same origin, so the login's CSP allows them. Loaded in <head>, before the login's own scripts.

// Keeps the chosen theme. Login V2 sets its theme back to "system" each time one of its pages mounts, so a
// choice made on the login name page would be lost on the password page.
(() => {
    const LOGIN_KEY = "cp-theme";
    const OWN_KEY = "postit.login-theme";
    const setItem = Storage.prototype.setItem;
    let theme = "system";
    try {
        const saved = localStorage.getItem(OWN_KEY);
        if (saved === "light" || saved === "dark") theme = saved;
        setItem.call(localStorage, LOGIN_KEY, theme);
    } catch {
        // Storage is blocked: the login then keeps the theme for one page only.
        return;
    }

    // Capture phase: runs before the login's own click handler, so its write below already matches.
    document.addEventListener(
        "click",
        (event) => {
            const label = event.target.closest?.("button")?.ariaLabel ?? "";
            const choice = /^Switch to (system|light|dark) mode$/.exec(label)?.[1];
            if (!choice) return;
            theme = choice;
            setItem.call(localStorage, OWN_KEY, theme);
        },
        true,
    );

    Storage.prototype.setItem = function (key, value) {
        if (this !== localStorage || key !== LOGIN_KEY || value === theme) {
            setItem.call(this, key, value);
            return;
        }
        // A reset, not a choice. The login follows storage events from other tabs, so send it one.
        setItem.call(this, key, theme);
        dispatchEvent(new StorageEvent("storage", { key, newValue: theme }));
    };
})();

// Adds a show/hide eye to every password field. The button goes after the field's label, never around the
// input: React owns that node, and the pages change without a reload.
(() => {
    const EYE = '<path d="M1 12s4-7 11-7 11 7 11 7-4 7-11 7S1 12 1 12z"/><circle cx="12" cy="12" r="3"/>';
    const SLASH = '<path d="M3 3l18 18"/>';

    function attach(input) {
        const label = input.closest("label");
        const host = label?.parentElement;
        if (!host || input.dataset.postitPw) return;
        input.dataset.postitPw = "1";
        input.style.paddingInlineEnd = "44px";
        if (getComputedStyle(host).position === "static") host.style.position = "relative";

        const button = document.createElement("button");
        button.type = "button";
        button.style.cssText =
            "position:absolute;display:grid;place-items:center;width:40px;height:36px;padding:0;background:transparent;border:0;color:inherit;cursor:pointer;transform:translateY(-50%);z-index:2";

        const place = () => {
            const box = input.getBoundingClientRect();
            const parent = host.getBoundingClientRect();
            const rtl = getComputedStyle(input).direction === "rtl";
            button.style.top = `${box.top - parent.top - host.clientTop + box.height / 2}px`;
            button.style.insetInlineEnd = `${(rtl ? box.left - parent.left : parent.right - box.right) + 2}px`;
        };
        const draw = () => {
            const hidden = input.type === "password";
            button.setAttribute("aria-label", hidden ? "Show password" : "Hide password");
            button.innerHTML = `<svg aria-hidden="true" width="20" height="20" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round">${EYE}${hidden ? "" : SLASH}</svg>`;
        };
        button.addEventListener("click", () => {
            input.type = input.type === "password" ? "text" : "password";
            draw();
            input.focus();
        });
        // Submit as a password field again, so password managers recognize and offer to save it.
        input.form?.addEventListener("submit", () => {
            input.type = "password";
            draw();
        });
        draw();
        label.after(button);
        const resize = new ResizeObserver(place);
        resize.observe(input);
        resize.observe(label);
        const cleanup = new MutationObserver(() => {
            if (host.contains(input)) return;
            resize.disconnect();
            cleanup.disconnect();
            button.remove();
        });
        cleanup.observe(host, { childList: true, subtree: true });
    }

    const scan = () => document.querySelectorAll('input[type="password"]').forEach(attach);
    const start = () => {
        new MutationObserver(scan).observe(document.body, { childList: true, subtree: true });
        scan();
    };
    if (document.readyState === "loading") document.addEventListener("DOMContentLoaded", start);
    else start();
})();
```
