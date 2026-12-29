<h1 align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="assets/postit-f-dark.svg">
    <img src="assets/postit-f.svg" alt="postit" width="360">
  </picture>
</h1>

<div align="center">

**Write once, publish everywhere you already are.**<br>Self-hosted marketing for small teams on a small budget: posts, AI drafts and email campaigns in one place.

![Rust](https://img.shields.io/badge/Rust-API_%2B_worker-e0679f?style=flat-square&logo=rust&logoColor=white&labelColor=1d1a1c) ![React](https://img.shields.io/badge/React-web-e0679f?style=flat-square&logo=react&logoColor=white&labelColor=1d1a1c) ![Flutter](https://img.shields.io/badge/Flutter-mobile-e0679f?style=flat-square&logo=flutter&logoColor=white&labelColor=1d1a1c) [![License: MIT](https://img.shields.io/badge/License-MIT-e0679f?style=flat-square&labelColor=1d1a1c)](LICENSE)

[Getting started](#getting-started) · [Deployment](docs/deployment.md) · [Configuration](docs/configuration.md) · [Security](docs/security.md) · [Troubleshooting](#troubleshooting)

</div>

## Overview

> **postit is under development.** This section describes the intended product; some platforms
> and features are not available.

postit is a marketing tool for people with little technical experience and a small budget: one
place to publish to their own social accounts and to email their own contact lists. A team can
host it for itself, or an operator can run one deployment for many independent users; both use
the same image.

- **Server:** a Rust REST API and background worker on PostgreSQL, shipped as one Docker image.
- **Clients:** a React web app, which includes the admin screens, and a Flutter mobile app for
  Android and iOS. The interface is in English. There is no desktop app and no end-user CLI.
- **Sign-in:** any OpenID Connect provider that issues JWT access tokens (Zitadel in
  development). postit stores no passwords, and an admin approves each new user.
- **Private workspaces:** each user's accounts, posts and contacts are their own. An owner can
  give another user scoped access: view, edit or publish.
- **Platforms:** email, Telegram, Slack, Discord, Bluesky, Mastodon, TikTok, X, YouTube,
  LinkedIn, Facebook, Instagram and Threads. Each is an agent compiled into the server, so
  what a deployment offers depends on its build and on what its operator enables.
- **Publishing:** posts go out now, on a schedule or on a repeating schedule, with comment
  replies and analytics. Email campaigns go only to contacts with recorded consent.
- **AI drafting:** optional, with each user's own provider key.

The rules behind the product:

- **Real accounts only.** Users connect accounts they own or manage; postit never creates
  accounts or evades bot detection.
- **Official APIs only.** No platform passwords and no browser automation.
- **AI drafts, people approve.** A person confirms every live publish.

Documentation: [deployment guide](docs/deployment.md),
[configuration reference](docs/configuration.md), [security](docs/security.md) and
[operator scripts](docs/scripts.md). The product and engineering specifications are in
`docs/contracts/`.

What lives where:

| Path                         | What it is                                                                                                     |
| ---------------------------- | -------------------------------------------------------------------------------------------------------------- |
| `backend/`                   | Cargo workspace (`backend/crates/*`, package names `postit-*`), `backend/config/*.toml` settings layers, `xtask`, `openapi.json` |
| `web/`                       | React web client (Vite, TypeScript)                                                                             |
| `mobile/`                    | Flutter mobile client, Android and iOS only                                                                    |
| `docker/`                    | Compose files, `server.Dockerfile`, and the dev-only nginx, Postgres init and Zitadel configuration            |
| `deploy/env/`                | Environment-variable reference per environment, for deployments that are not this compose                      |
| `!ref/vault.7z`              | Encrypted per-environment secrets, committed; extracted to `!ref/vault/` (git-ignored)                         |
| `compose.ps1` / `.sh`        | The Docker Compose stack, one environment at a time — see [docs/scripts.md](docs/scripts.md)                    |
| `db.ps1` / `.sh`             | The postit database: `psql`, `backup`, `restore`, `drop`, `prepare` (the sqlx cache)                           |
| `vault.ps1` / `.sh`          | The encrypted vault archive: `init`, `unpack`, `pack`, `check`                                                   |
| `doctor.ps1` / `.sh`         | Is this machine ready, and is an environment's vault complete                                                  |
| `cert.ps1` / `.sh`           | Development TLS certificate: `setup`, `gen`, `trust`                                                           |
| `js.ps1` / `.sh`             | The web client's pnpm packages and quality gate                                                                |
| `scripts/lib/`               | What the root scripts share; `tests/scripts/` tests every script's Bash and PowerShell halves                  |

## Prerequisites

- Docker Desktop (Windows, macOS) or Docker Engine with the Compose plugin (Linux).
  Tested with Compose 5.5.1.
- Rust stable, 1.98 or newer — `backend/rust-toolchain.toml` tracks the stable channel and
  the workspace sets `rust-version = "1.98"` as the floor.
- OpenSSL, for the development certificate. Already present on macOS and Linux; on Windows
  it ships with Git for Windows (`C:\Program Files\Git\usr\bin\openssl.exe`), which
  `cert.ps1` finds by itself when `openssl` is not on `PATH`.
- 7-Zip, to extract the vault. Every environment needs it, development included: the
  Postgres password and the other real secrets are in the vault, never in the clear in the
  repository.
- A local SMTP tool listening on `localhost:25` (for example Papercut). Development mail,
  including the approval emails and Zitadel's own, goes there; nothing is bundled.
- Node 26 and pnpm, for the web app and `cargo xtask openapi` (see [Web app](#web-app)).
- Flutter and the Android SDK, only for the mobile app (see [Mobile app](#mobile-app)).
- `psql`, only for `db drop` with `ADMIN_DATABASE_URL` (a database outside this stack).
- `sqlx-cli`, only for `db prepare` (see [Database](#database)).

`./doctor.ps1` (`./doctor.sh`) checks the tools and the steps below in one go; it does
not check the SMTP tool.

### Hosts file configuration

Every development URL is `https://postit.local:<port>`, and the certificate is issued for
that name, so it has to resolve.

**Windows** — edit `C:\Windows\System32\drivers\etc\hosts` as Administrator:

```text
127.0.0.1 postit.local
```

**macOS / Linux** — add the same line to `/etc/hosts` with `sudo`.

## Getting started

1. **Extract the vault (first time, and after every change to `!ref/vault.7z`).** Get the
   password out of band, then:

    ```bash
    ./vault.sh unpack     # .\vault.ps1 unpack on Windows; 7-Zip asks for the password
    ```

    It produces `!ref/vault/<environment>/*.env` and refuses to overwrite an extracted vault
    unless `--force` (`-Force`). It finds 7-Zip on `PATH` or in `C:\Program Files\7-Zip`;
    without 7-Zip installed at all, open `!ref/vault.7z` in the 7-Zip GUI and extract into
    `!ref/`. What the files hold: [Environment files and secrets](#environment-files-and-secrets).

    No password? Create your own development secrets instead: see
    [Vault without the password](#vault-without-the-password).

2. **Generate and trust the development certificate (first time only).**

    **Windows:**

    ```powershell
    .\cert.ps1
    ```

    **macOS / Linux:**

    ```bash
    ./cert.sh
    ```

    Both run `setup`: `gen` creates a development CA and a `postit.local` certificate (SAN
    `postit.local`, `*.postit.local`) in `docker/shared/nginx/certs/`, which is git-ignored,
    and reuses the CA on later runs; `trust` adds the CA to the current user's Windows Root
    store (from either script) and prints the `update-ca-certificates` commands on Linux.
    Restart the browser afterward.

3. **Start the development stack.**

    **Windows:**

    ```powershell
    .\compose.ps1 up
    ```

    **macOS / Linux:**

    ```bash
    ./compose.sh up
    ```

    `development` is the default environment, so it needs no argument. The script builds
    the compose `-f` chain and refuses to start if the vault files from step 1 or the
    certificate from step 2 are missing.
    This brings up `postit-postgres`, `postit-zitadel`, `postit-zitadel-login` and
    `postit-nginx-infra`. Zitadel's first boot takes about a minute; `compose up` waits for
    Zitadel and its login to report healthy. Follow it with
    `compose logs development postit-zitadel`.

4. **Bootstrap Zitadel and write `backend/config/local.toml`.**

    ```bash
    cd backend
    cargo xtask zitadel-bootstrap
    ```

    It is idempotent. It creates:

    - the `postit` project;
    - the web, Android and iOS OIDC applications;
    - the `member@postit.com` user.

    It also:

    - requires Login V2 (the separate login container at `/ui/v2/login`), restricts the
      instance to English with no public organization registration, and sets postit's login
      wording;
    - sends Zitadel's mail through postit's webhook (`identity_mail`, port 44312), which
      renders the branded emails and hands them to your SMTP tool;
    - applies the English message texts and the branding;
    - keeps the SMTP provider as an inactive fallback;
    - writes the generated client IDs and audience into `backend/config/local.toml`.

    **Re-run it after every database wipe** (`compose down --volumes`): the IDs belong
    to one Zitadel instance, which is why `local.toml` is never shared or put in the vault.
    Until it runs, no OIDC application exists, so the app and Swagger UI cannot sign in.

    The first run also generates the webhook's signing key and writes
    `POSTIT__IDENTITY_MAIL__SIGNING_KEY` into `!ref/vault/development/postit.env`: restart postit
    and ask the maintainer to re-pack `vault.7z`. `cargo xtask zitadel-bootstrap --check` reports
    the providers, texts and login settings without changing anything.

5. **Sign in** at <https://postit.local:44300/ui/console> with one of the
   [development accounts](#development-accounts). Zitadel's own mail (verification,
   password reset) lands in your local SMTP tool (e.g. Papercut) at `localhost:25`.

6. **Run the server**, natively (this step) or in containers (step 8). From `backend/`:

    ```bash
    cargo run
    ```

    `cargo run` starts the `postit` binary (`default-run`); `xtask` is only a helper you call
    as `cargo xtask <task>`. `POSTIT_ENV` defaults to `development` in a debug build, and
    `POSTIT_ROLE` defaults to `all`: the API on 44310 and the worker on 44311 in one process.
    Set `POSTIT_ROLE=api` or `worker` to run them separately. Secrets come from the vault
    through `POSTIT_SECRETS_FILE`, and the Zitadel client ID and audience from `local.toml`
    (step 4). Migrations run at startup.

    To try publishing without a real account, use `cargo dev` instead: it compiles in scripted
    mock platforms (see [Mock agent](docs/configuration.md#mock-agent)). The development
    Docker image includes them too, and production refuses to start with them.

7. **Check that it works.**

    ```powershell
    curl.exe https://postit.local:44310/health
    curl.exe https://postit.local:44310/ready      # 200 once the database and JWKS are loaded
    curl.exe https://postit.local:44311/ready      # the worker
    ```

    Then open <https://postit.local:44310/docs> and use **Authorize**; it signs in through
    Zitadel. Both seeded accounts use the password in the [development accounts](#development-accounts) table.
    Run `GET /api/v1/me` as `admin@postit.com`: you get `role: admin`, `status: active`.
    Sign out of Zitadel (or use a private window), authorize as `member@postit.com` and
    `GET /api/v1/me` returns `status: pending`; every other route returns 403
    `account_pending`. The admin gets a `user_pending_approval` mail in your SMTP tool.
    Approve the member with `PATCH /api/v1/users/{id}` and `{"status":"active"}`; the
    change usually shows at once, and within `auth.principal_cache_ttl` (5 minutes) at most.

8. **Or run the server and web app in containers**, instead of `cargo run` and `pnpm dev`.
   The `app` compose profile adds `postit-server` behind `postit-nginx-app`: the API on
   44310, the worker on 44311 and the built web app on 44315. Plain `compose up` leaves the
   profile off, so those ports stay free for `cargo run` and `pnpm dev`; stop either before
   switching. Build the image first, and again after every code change — `up` reuses an
   existing `postit-server:local` image and does not rebuild it:

    ```powershell
    .\compose.ps1 build development -App   # ./compose.sh build development --app
    .\compose.ps1 up -App                  # ./compose.sh up --app
    ```

    The container reads `backend/config/local.toml` from step 4 through a mount, so run the
    bootstrap first. Then open <https://postit.local:44315>.

## Resetting the development stack

`compose down --volumes`, then `compose up`, wipes the database, Zitadel's instance
included, and the uploaded media of a containerized server; `down --volumes` asks you to type
the environment name first. Afterward, every step that depends on that instance has to run
again:

```powershell
.\compose.ps1 down -Volumes             # type "development" to confirm
.\compose.ps1 up                        # waits for Zitadel and its login to be healthy
# follow the first boot: .\compose.ps1 logs development postit-zitadel
cd backend; cargo xtask zitadel-bootstrap; cd ..
.\compose.ps1 build development -App    # containers only, when the code changed
.\compose.ps1 up -App                   # containers; or `cargo run` from backend/ and `pnpm dev` from web/
```

To empty only the postit database and keep Zitadel's, use `db drop development` instead (see
[Database](#database)); the server migrates it again on its next boot.

Sign in again everywhere (browser and app): old sessions belong to the wiped instance.

Before the first production deployment, schema changes edit one migration file in place,
`backend/crates/data/migrations/0001_InitialSchema.sql`. After pulling a change
to it, the server refuses to start on an existing development database with `migration 1 was
previously applied but has been modified`; `doctor` reports it as a `migration` row. Reset
with `db drop development` (or as above).

## Upgrading from Zitadel v4.19.1

Zitadel v4.23.2 serves sign-in from its own Login V2 container and writes that client's token
only when the instance is first created, so an existing development database cannot be
upgraded in place. Get the new vault file (`./vault.sh unpack`, or
`./vault.sh init development --force` without the password), then
[reset the development stack](#resetting-the-development-stack). The reset deletes the postit
development database too, and every user gets a new ID.

## Development accounts

Seeded into Zitadel. Every value here is fixed, insecure and development-only.

| Account             | Password   | Created by                                                  | Role in postit                                                                                 |
| ------------------- | ---------- | ----------------------------------------------------------- | ---------------------------------------------------------------------------------------------- |
| `admin@postit.com`  | `P@$$w0rd` | Zitadel's first-instance setup, `docker/zitadel/steps.yaml` | Bootstrap admin (`auth.bootstrap.admin_email` in `backend/config/development.toml`)             |
| `member@postit.com` | `P@$$w0rd` | `cargo xtask zitadel-bootstrap`                             | Ordinary user — signs in as `pending` until an admin approves, which is what it exists to test |

`steps.yaml` also creates the `postit-bootstrap` machine user. Zitadel prints its key
**once**, on the boot that creates the instance; the bootstrap task captures it from
`docker logs postit-zitadel` and caches it at
`docker/zitadel/machinekey/postit-bootstrap.json` (git-ignored). That key belongs to the
Zitadel instance inside the database volume, so `compose down --volumes` deletes it along
with the volume.

The other development secrets, such as the Postgres password, the Zitadel master key and the
audit pseudonym key, are random and live in `!ref/vault/development/`, like qa's and
production's. The exceptions are published on purpose: the two account passwords above, and
the vault, media signing, email signing, and email hash keys in `backend/config/development.toml`,
which qa and production refuse.

## Multi-environment usage

| Environment           | Command                          | What runs                                                                           |
| --------------------- | -------------------------------- | ----------------------------------------------------------------------------------- |
| Development (default) | `compose.ps1 up` / `./compose.sh up` | Postgres, Zitadel, nginx TLS front doors; the server runs natively with `cargo run`, or in containers with `-App` / `--app` |
| QA                    | `compose.ps1 up qa`                  | Postgres, `postit-api`, `postit-worker`                                             |
| Production            | `compose.ps1 up production`          | Same as QA, with a promoted image                                                   |

Compose runs development and reproduces qa or production on one host; it is one deployment option among container hosts. See [docs/deployment.md](docs/deployment.md).

Each resolves to the same thing, with nothing left to remember:

```text
docker compose -f docker/docker-compose.yml -f docker/docker-compose.<environment>.yml up -d
```

The compose commands — `up`, `down`, `restart`, `ps`, `logs`, `config`, `build` — are in
`compose.ps1 help` / `./compose.sh help`; the database, vault, doctor and certificate
commands are in their own scripts, all listed in [docs/scripts.md](docs/scripts.md). Every
compose command takes an optional environment in second position (`compose.ps1 logs qa
postit-api`), and anything after it — service names, or compose flags such as
`--tail=100` — is passed through to `docker compose`.

> **One host runs one environment.** All three environments are the same Compose project
> (`name: postit`) with the same container names and the same named volumes,
> `postit_postit-pgdata` and `postit_postit-media`. They cannot run side by
> side, and switching between them on one machine reuses the previous environment's
> **database and media**. When switching, run `compose down <environment> --volumes`, then
> `compose up <environment>`.

### Hostnames

| Service                             | Development                                     | QA                           | Production                |
| ----------------------------------- | ----------------------------------------------- | ---------------------------- | ------------------------- |
| API (`/api/v1`, `/docs`, `/health`) | `https://postit.local:44310`                    | `https://api.qa.postit.com`  | `https://api.postit.com`  |
| Web app                             | `https://postit.local:44315`                    | `https://app.qa.postit.com`  | `https://app.postit.com`  |
| OIDC issuer                         | `https://postit.local:44300` (bundled Zitadel)  | `https://auth.qa.postit.com` | `https://auth.postit.com` |
| SMTP                                | local SMTP tool (e.g. Papercut), `localhost:25` | `smtp.qa.postit.com:587`     | `smtp.postit.com:587`     |

Where each value is owned:

- **QA** — `backend/config/qa.toml`, which is baked into the image. The qa compose file does
  not repeat it.
- **Production** — `docker/docker-compose.production.yml`, because
  `backend/config/production.toml` deliberately bundles no issuer or hostname. Each value is a
  required variable in `docker/.env` (copy `docker/.env.example`); compose refuses to resolve
  the file without them, and `doctor check production` lists what is missing.
- **Development** — `backend/config/development.toml` and the compose file; the host is
  always `postit.local`.

`auth.*` is the operator's OIDC provider and is **not** bundled in the qa and production
compose files: the operator runs or subscribes to one. The provider must issue
JWT access tokens with postit's audience and allow a PKCE public client with postit's
redirect URIs.

### Environment files and secrets

Per-environment secrets are packed into one encrypted archive, `!ref/vault.7z`, which **is**
committed. Extracted ([Getting started](#getting-started), step 1), it is one folder per
environment and **one file per project**, holding that project's secrets and nothing else:

```text
!ref/vault/
    development/
        postgres.env      POSTGRES_USER, POSTGRES_PASSWORD, DATABASE_URL (for sqlx tooling and tests)
        postit.env        POSTIT__DATABASE__USERNAME / __PASSWORD, POSTIT__AUDIT__PSEUDONYM_KEY,
                          POSTIT__PUSH__VAPID_PRIVATE_KEY, POSTIT__IDENTITY_MAIL__SIGNING_KEY,
                          POSTIT__PLATFORMS__MOCK_OAUTH__CLIENT_SECRET
        zitadel.env       ZITADEL_MASTERKEY, ZITADEL_DATABASE_POSTGRES_{ADMIN,USER}_{USERNAME,PASSWORD}
        zitadel-login.env ZITADEL_SESSION_COOKIE_SECRET (at least 32 characters)
    qa/
        postgres.env
        postit.env        the database, audit and push keys above, plus POSTIT__VAULT__KEYS__1,
                          POSTIT__MEDIA__SIGNING_KEY, POSTIT__EMAIL__SIGNING_KEY,
                          POSTIT__EMAIL__HASH_KEY (each at least 32 bytes;
                          POSTIT__MEDIA__SIGNING_KEY, POSTIT__EMAIL__SIGNING_KEY,
                          POSTIT__EMAIL__HASH_KEY and POSTIT__AUDIT__PSEUDONYM_KEY must be
                          distinct), and POSTIT__MAIL__SMTP__USERNAME / __PASSWORD when the
                          relay needs a login
    production/
        postgres.env
        postit.env
```

`!ref/vault/` is git-ignored — never commit the extracted files in the clear. `vault unpack`
and `vault init` create its folders.

**Secrets only.** Usernames, passwords, keys and client secrets go in the vault; URLs,
hostnames, ports and every other setting are config and stay with their project —
`backend/config/<environment>.toml` for postit, the compose files for the containers. That is
why `database.url` is `postgres://postit-postgres:5432/postit` in `qa.toml` and carries no
credentials: the config loader refuses a `database.url` that does. The one exception is
`DATABASE_URL` in `postgres.env`, which sqlx tooling and the database tests read.

**How each file is read.** Every file is `KEY=value` lines named after the variables its
project already understands, so nothing translates them:

| File           | Read by                                                                                                                                                                                                    |
| -------------- | ---------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `postgres.env` | `postit-postgres`, through `env_file:` in every environment file                                                                                                                                           |
| `postit.env`   | `postit-api` and `postit-worker` through `env_file:` (qa, production); a native `cargo run` through `POSTIT_SECRETS_FILE`, which `backend/.cargo/config.toml` points at `!ref/vault/development/postit.env` |
| `zitadel.env`  | `postit-zitadel`, through `env_file:` (development only — qa and production bundle no IdP)                                                                                                                 |
| `zitadel-login.env` | `postit-zitadel-login`, through `env_file:` (development only; signs its session cookie and holds no other secret)                                                                                    |

A missing `env_file` is a hard error to Compose, but only for the first one it meets;
`compose up` checks every file of the environment first and names the missing ones.

**Quote any value that contains `$`.** Compose interpolates `$` in an `env_file:` (`$$`
becomes `$`), so an unquoted `POSTGRES_PASSWORD=ab$$cd` reaches the container as `ab$cd` and
Postgres initializes with a password the native server, which reads the file literally,
never sends. Wrap the value in single quotes — `POSTGRES_PASSWORD='ab$$cd'` — which Compose
takes literally and `postit-config` strips the same way. Double quotes still interpolate.

**One database role, the default `postgres` superuser, in every environment.** postit and
Zitadel connect as the same role `postgres.env` creates, so its password appears in
`postgres.env`, `postit.env` and (development) `zitadel.env` — each project file stays
self-contained. They have to agree, and nothing checks it. Postgres applies
`POSTGRES_PASSWORD` only when it initializes an empty volume, so **rotating it** means
`ALTER ROLE postgres PASSWORD '…'` through `db psql <environment>`, then the same value in
every file that holds it, then a re-pack. `doctor` catches a `postgres.env` and a
`postit.env` that disagree.

There is no `local.toml` in the vault — its client ID and audience belong to one Zitadel
instance, so every clone runs `cargo xtask zitadel-bootstrap`.

**Re-pack after editing any vault file**; nothing enforces it, and an un-packed change
reaches nobody else:

```bash
./vault.sh check      # which files differ from the archive (names only)
./vault.sh pack       # .\vault.ps1 pack on Windows; then commit !ref/vault.7z
```

`pack` encrypts the file names as well (`-mhe=on`), packs every environment, production
included, and replaces the archive only when 7-Zip succeeds. It asks for the password once,
without echoing it, and refuses one that does not open the current archive, so a typo cannot
re-key the vault; `pack --new-password` (`-NewPassword`) changes it on purpose. It also refuses to
drop files that only the archive holds, such as an environment you never unpacked, unless
`--force` (`-Force`). Every committed version of the archive stays decryptable
with the password it was made with, forever — **rotating a leaked secret means rotating the
secret itself**, not re-packing or changing the archive password.

### Vault without the password

The archive's password is shared only with the maintainer's team. In your own clone or fork,
create a development vault instead of extracting one:

```bash
./vault.sh init development --force     # .\vault.ps1 init development -Force on Windows
```

It writes `!ref/vault/development/` with new random secrets and needs neither a password nor
7-Zip. `--force` is needed because the repository already contains an archive; it says you
want secrets of your own instead of the shared ones. `init` never changes a value that is
already there: it only fills missing files and keys, so it is also the fix when a new version
needs a key your vault lacks.

Then continue with step 2 of [Getting started](#getting-started). The bootstrap in step 4 adds
the last secret, the identity mail signing key. If a development database already exists, it
keeps its old password: [reset the stack](#resetting-the-development-stack).

To deploy your own qa or production, run `init qa --force` or `init production --force` as
well. Then replace the host placeholder in that environment's `DATABASE_URL`, and add the SMTP
login if your relay needs one.

To keep your secrets in an archive of your own, pack them under a new password:

```bash
./vault.sh pack --new-password     # .\vault.ps1 pack -NewPassword on Windows
```

It asks for the new password twice, without needing the old one, and **replaces**
`!ref/vault.7z` with exactly what is in `!ref/vault/`; the original stays in git history.
With `--new-password` there is no check for files that only the old archive holds, because it
cannot be opened. Commit the archive to your fork only, never in a pull request to this repository, and share
the password out of band. From then on `vault unpack`, `check` and `pack` use your password.

### Compose file layering

All compose files live in `docker/` and **nothing is auto-merged**. Compose auto-merges
`docker-compose.override.yml` only when it discovers `docker-compose.yml` in the working
directory; every invocation here names its files with `-f`, so development is passed exactly
like qa and production and a forgotten flag cannot leak development settings into another
environment.

```text
docker/
    docker-compose.yml               base: postit-postgres, postit-net, the two volumes
    docker-compose.development.yml   + ports, Zitadel and its Login V2 container, nginx front doors
    docker-compose.qa.yml            + postit-api, postit-worker
    docker-compose.production.yml    + the same, with production hostnames
    server.Dockerfile                the postit-server image
    .env.example                     optional local overrides (copy to docker/.env)
    postgres/init/                   dev only: creates the zitadel database
    shared/nginx/                    dev only: TLS front-door config, certs/ (git-ignored)
    zitadel/                         dev only: first-instance seed, login assets, machinekey/ (git-ignored)
```

Conventions, all deliberate:

- **One file per environment, named after it** — `docker-compose.<environment>.yml`, the
  same word `POSTIT_ENV` uses — so the launcher and the scripts derive it and never map
  `dev` to `development`.
- **The project name is pinned** (`name: postit`). Compose otherwise names the project after
  the directory of the first `-f` file, `docker`, and every container, network and volume
  would change name with it.
- **Every service is `postit-`-prefixed and `container_name` equals the service name**, so
  `docker logs postit-zitadel`, `docker exec postit-postgres …` and the nginx upstreams work
  without knowing the compose file chain.
- **One explicit network, `postit-net`, and two named volumes:** `postit-pgdata` for the
  database and `postit-media` for uploaded media.
- **Relative paths resolve against `docker/`**, the directory of the first `-f` file,
  wherever the command runs from. The image build is the exception on purpose: its context
  is `..`, the repository root, because the image needs `backend/` and `web/`.
- **The base file is never run alone.** It holds no credentials: each environment file
  adds `env_file: ../!ref/vault/<environment>/<project>.env` for its own vault folder, and
  no compose file contains a secret value.

### The server image

`docker/server.Dockerfile` builds `postit-server` from the repository root:

```bash
docker build -f docker/server.Dockerfile -t postit-server:local .
```

`compose build qa` does the same through compose. It compiles the `dist` profile on
`rust:1-slim-trixie` (latest stable), runs on `debian:trixie-slim` as the unprivileged `postit` user,
and ships `backend/config/{default,qa,production}.toml` at `/app/config/` — `local.toml`
never enters the build context (`.dockerignore`, which also excludes `!ref/`), and secrets
arrive only at run time, from the vault's `postit.env`. **The same image** is promoted from qa to production; production pins it
with `POSTIT_IMAGE` in `docker/.env` instead of building.

### Reverse proxy (qa, production)

qa and production publish **nothing to the network**: `postit-api` binds the API on
`127.0.0.1:8080` and the web app on `127.0.0.1:8082`, the worker publishes no port at all,
and Postgres is reachable only over `postit-net`. TLS on 443 belongs to the operator's
reverse proxy on the same host. A Caddy example, not bundled:

```caddyfile
api.qa.postit.com {
    reverse_proxy 127.0.0.1:8080
}

app.qa.postit.com {
    reverse_proxy 127.0.0.1:8082
}
```

Production is the same with `api.postit.com` and `app.postit.com`. The 443xx port convention
is development-only. Security headers, trusted proxies and cloud load balancers are covered in
[docs/deployment.md](docs/deployment.md#tls-reverse-proxy-and-security-headers).

## Web app

The React client lives in `web/` (Vite, TypeScript, Tailwind, shadcn/ui; see `web/README.md`).

- Prerequisites: Node 26 (`web/.nvmrc`) and pnpm, never npm. Run `pnpm install` in `web/` before `cargo xtask openapi`, which needs Node, with or without `--check`.
- `pnpm dev` in `web/` serves `https://postit.local:44315` with the dev certificate (`cert.ps1` / `cert.sh` first).
- `cargo xtask openapi` regenerates `backend/openapi.json`, `web/src/api/schema.d.ts` and the mobile client in `mobile/lib/api/`; never edit them by hand. The mobile part needs Flutter; `--skip-dart` skips it.
- The Docker image includes the web build; `./compose.ps1 up development -App` serves it on 44315 behind `postit-nginx-app`.
- Tokens live in memory only. After this browser has signed in once, a reload restores the session with one top-level redirect to the IdP (at most once per tab), and renewal uses the rotating refresh token; the app never uses an iframe. A browser that never signed in shows postit's own sign-in page. See [docs/security.md](docs/security.md).
- Playwright smoke (opt-in): `POSTIT_E2E=1 POSTIT_ADMIN_PASSWORD=... POSTIT_MEMBER_PASSWORD=... pnpm e2e` in `web/`. The member test needs `member@postit.com` to be pending, so run it on a freshly reset stack.

## Mobile app

The Flutter client lives in `mobile/` and runs on Android and iOS. It signs in through the same IdP as the web app, with a native OIDC client per platform. Of the admin screens it has only user management; the rest are in the web app.

- Prerequisites: Flutter 3.50.1, the Android SDK with `ANDROID_HOME` and `ANDROID_USER_HOME` set, Java 21, and a **Google APIs** (not Google Play) AVD.
- Recommended AVD: the `system-images;android-35;google_apis;x86_64` image (not a `ps16k` 16 KB page image, and not above API 35, where the emulator logs "Guest Angle is still unstable") on a `pixel_8` device, with `hw.ramSize=6144`, `hw.cpu.ncore=8`, `hw.gpu.mode=host` and `disk.dataPartition.size=10G` in its `config.ini`. `./mobile/tool/android-dev.ps1 create <avd>` makes exactly that (installing the image when missing); `help` lists its options. The first boot after creating or wiping an AVD takes several minutes; later starts restore the quick-boot snapshot in seconds, `-writable-system` included. Debug builds start slower than profile or release builds, but only debug development builds trust the dev CA.
- Steps:
    1. `./cert.ps1` (the dev certificate authority).
    2. `./compose.ps1 up`, then `cargo xtask zitadel-bootstrap` from `backend/` (again after every [reset](#resetting-the-development-stack)).
    3. `cargo run` from `backend/`, or `./compose.ps1 build development -App` and `./compose.ps1 up -App`.
    4. `./mobile/tool/android-dev.ps1 create <avd>` and `./mobile/tool/android-dev.ps1 prepare <avd>` once, then `./mobile/tool/android-dev.ps1 start <avd>` each session (`./mobile/tool/android-dev.sh` on Linux and macOS). `list` shows the AVDs.
    5. From `mobile/`, after `flutter pub get`: `flutter run --flavor development --dart-define-from-file=config/development.json` runs it attached, with hot reload and logs. To install the latest build so it stays on the emulator, build and install the APK instead:

        ```powershell
        flutter build apk --debug --flavor development --dart-define-from-file=config/development.json
        adb install -r build/app/outputs/flutter-apk/app-development-debug.apk
        ```

- Only debug `development` builds trust the dev CA, so use one against the local stack.
- Flavors and app IDs: `development` (`io.github.asm2025.postit.dev`, scheme `postit-dev`), `qa` (`io.github.asm2025.postit.qa`, `postit-qa`), and `production` (`io.github.asm2025.postit`, `postit`). The test users and passwords are the ones under [Development accounts](#development-accounts). A `qa` build talks to `https://api.qa.postit.com`, so without a qa deployment there it opens on "Can't reach postit".
- Physical devices: for USB, run `adb reverse tcp:44300 tcp:44300` and `adb reverse tcp:44310 tcp:44310`, and make `postit.local` resolve to the dev machine (a hosts entry only works on rooted devices; a LAN DNS record works otherwise). Install the dev CA through Settings > Security > Encryption & credentials > Install a certificate > CA certificate.
- Opt-in smoke test: `flutter test integration_test/smoke_test.dart --flavor development --dart-define-from-file=config/development.json` from `mobile/`, with the dev stack running and the AVD started. Sign in by hand in Chrome within two minutes. The dev bootstrap turns off Zitadel's second-factor prompts, so the password is enough.
- Generated client: `cargo xtask openapi` also writes `mobile/lib/api/` and needs Flutter and `flutter pub get` in `mobile/`. `--skip-dart` skips it on a machine without Flutter; `--check` and CI never skip it.
- To reproduce the iOS CI build on a Mac with Xcode, run these commands from `mobile/`.
  The shared `Runner` scheme uses `Production.xcconfig` for Release. No signing credentials are needed.

    ```sh
    flutter pub get --enforce-lockfile
    flutter build ios --release --no-codesign --no-pub --dart-define-from-file=config/production.json
    ```

- For local iOS development with named flavors:
    1. In Xcode, duplicate the Debug and Release configurations as `Debug-development`/`Release-development`, `-qa` and `-production`, each based on its flavor xcconfig in `mobile/ios/Flutter/`.
    2. Create the schemes `development`, `qa` and `production`.
    3. Install the dev CA profile on the simulator (drag `postit-dev-ca.crt` onto it, then Settings > General > About > Certificate Trust Settings). This covers the system browser and native code.
    4. Copy `docker/shared/nginx/certs/postit-dev-ca.crt` to `mobile/assets/dev/postit-dev-ca.crt` (git-ignored). Only the Android Gradle build copies it automatically, and dio needs it on iOS too.
    5. Map `postit.local` in the Mac's `/etc/hosts`.

## PostgreSQL named volume

- Data lives in the Docker-managed named volume `postit_postit-pgdata`, on the
  Linux-native filesystem inside the Docker Desktop VM. A Windows host bind-mount would
  route every I/O through the gRPC-FUSE/9p layer, a documented cause of slow
  Postgres-in-Docker on Windows.
- The image is `postgres:18`, the version CI tests against. The volume mounts at
  `/var/lib/postgresql` — not `.../data` — because postgres 18 keeps its data in
  `/var/lib/postgresql/18/docker`.
- `compose down` preserves the data. **`compose down --volumes` destroys it**, and the uploaded media in
  `postit_postit-media`, after you type
  the environment name; production also requires `--force` / `-Force`. Back it up with
  `db backup` (see [Backups](docs/deployment.md#backups)).
- In development the same server also holds Zitadel's own `zitadel` database, created on
  first init by `docker/postgres/init/01-zitadel-db.sql`. qa and production do not mount
  that script.

## Database

`db drop` empties an environment's postit database in place (Postgres only): it drops every
schema in it (`public`, `apalis`, and any other) in one transaction and recreates an empty
`public`. The database itself, its owner, settings, and grants stay; it never runs
`DROP DATABASE`. The server migrates the empty database on its next boot, and creates the
database first if it does not exist (which needs `CREATEDB`).

```bash
./db.sh drop development             # dev: type "postit", then it stops the running app services, empties the database, restarts them
./db.sh drop qa --no-stop            # qa/production: docker stop postit-api postit-worker first
```

To boot a different migration, for example after collapsing the migrations into one, stop the
app services yourself and pass `--no-stop`, so nothing restarts on the old image; rebuild,
then `compose up`.

`--force` skips the typed confirmation in development and qa; `production` always asks and
refuses `--force`. The `zitadel` database is never touched. The script runs `psql` inside
`postit-postgres` on this host, as the container's own `POSTGRES_USER` over the local socket,
which the postgres image trusts — so it handles no password, needs no host `psql`, and works
in qa and production where no database port is published. To reset a database somewhere
else, set `ADMIN_DATABASE_URL=postgres://user:password@host:port/postit`; that path uses a
host `psql`.

Each crate with `query!` macros keeps its own offline cache (for example
`backend/crates/data/.sqlx`). `db prepare` refreshes every one against a scratch database,
`postit_prepare`, built from the current migration on the development server, and drops it
afterward, so a development database that lags the migration never leaks into the cache.
It needs `sqlx-cli`, at the version matching the workspace's `sqlx` dependency (CI pins the
same):

```bash
cargo install sqlx-cli --version 0.9.0 --no-default-features --features rustls,postgres --locked
./db.sh prepare
```

Before the first production deployment, change the schema by editing `0001_InitialSchema.sql` in
place; from then on, every change is a new migration file.

For an interactive shell on the running stack's database, `db psql <environment>`.

## Ports

Development ports sit in 44300–44399, except Postgres, which uses its default 5432.

| Port  | Service                                                             | Development                                      | qa / production                |
| ----- | ------------------------------------------------------------------- | ------------------------------------------------ | ------------------------------ |
| 44300 | Zitadel (issuer, login UI, console)                                 | `postit-nginx-infra`                             | —                              |
| 44310 | API: `/api/v1/*`, `/docs`, `/api/openapi.json`, `/health`, `/ready` | `cargo run`, or `postit-nginx-app`               | —                              |
| 44311 | Worker: `/health`, `/ready`                                         | same                                             | —                              |
| 44312 | Zitadel's email webhook (`identity_mail`), plain HTTP                | `cargo run`, or `postit-server`                  | —                              |
| 44315 | React web app                                                       | `pnpm dev`, or `postit-nginx-app`               | —                              |
| 5432  | Postgres, for SQLx tooling and `cargo sqlx prepare`                 | `postit-postgres`                                | not published                  |
| 8080  | API, plain HTTP                                                     | —                                                | `postit-api`, `127.0.0.1` only |
| 8082  | Web app, plain HTTP                                                 | —                                                | `postit-api`, `127.0.0.1` only |

In development nginx terminates TLS for Zitadel, and a natively run server terminates its own
TLS with the same certificate. Two ports are not HTTPS: Postgres, which tooling reaches
directly, and the email webhook on 44312, which Zitadel calls with signed requests. SMTP is
not bundled — point `backend/config/development.toml` at your own local SMTP tool (e.g.
Papercut, `localhost:25`).

## Continuous integration

`.github/workflows/ci.yml` runs on pushes to `main` and `stage` and on pull requests:

- **`server (linux)`** — `cargo fmt --check`, `cargo clippy … -D warnings`,
  `cargo check` (also without agents), the sqlx offline cache, `cargo deny check` and
  `cargo test --workspace`.
- **`server (windows)`** — `cargo check` and `cargo clippy` with `SQLX_OFFLINE=true`.
- **`web`** — install, dependency audit, typecheck, lint, format check, test and build of `web/`.
- **`app`** — `flutter pub get`, `dart format` check, `flutter analyze`, `flutter test` and
  qa and production debug APK builds of `mobile/`, checked to carry no dev trust configuration.
- **`cli-macos (iOS build)`** — compiles the unsigned production iOS release on macOS.
  Sign-in, camera permissions and HEIC conversion still need simulator or device checks.
- **`contract`** — `cargo xtask openapi --check`, then an oasdiff breaking-change check
  against the newest `v*` tag (skipped with a notice when there is none).
- **`docker`** — runs the operator script tests (`tests/scripts/run.sh`, Bash and PowerShell
  halves), then builds the image and runs it as separate api and worker containers against
  Postgres and a stub issuer, probing `/health`, `/ready` and `/config.json`, and builds the production variant.

The server jobs run from `backend/`. CI never touches the vault and never publishes live.

## Common commands

| Action                                     | Command                                                                                                               |
| ------------------------------------------ | --------------------------------------------------------------------------------------------------------------------- |
| Is this machine ready?                     | `doctor.ps1` / `./doctor.sh`                                                                                          |
| Extract the vault                          | `vault.ps1 unpack` / `./vault.sh unpack`                                                                              |
| Create a development vault without the password | `vault.ps1 init development -Force` / `./vault.sh init development --force`                                      |
| Re-pack the vault after an edit            | `vault.ps1 pack` / `./vault.sh pack`                                                                                  |
| Generate and trust the dev certificate     | `cert.ps1` / `./cert.sh`                                                                                              |
| Start (development infrastructure)         | `compose.ps1 up` / `./compose.sh up`                                                                                  |
| Start with the server and web in containers | `compose.ps1 up -App` / `./compose.sh up --app`                                                                       |
| Rebuild the development server image       | `compose.ps1 build development -App` / `./compose.sh build development --app`                                         |
| Stop                                       | `compose.ps1 down`                                                                                                    |
| Stop and wipe the database                 | `compose.ps1 down -Volumes` / `./compose.sh down --volumes`                                                           |
| Container status                           | `compose.ps1 ps`                                                                                                      |
| Follow all logs                            | `compose.ps1 logs`                                                                                                    |
| Zitadel logs only                          | `compose.ps1 logs development postit-zitadel`                                                                         |
| Resolved compose config for an environment | `compose.ps1 config qa`                                                                                               |
| Build the server image                     | `compose.ps1 build qa`                                                                                                |
| Postgres shell                             | `db.ps1 psql development`                                                                                             |
| Check an environment's vault and variables | `doctor.ps1 check qa`                                                                                                 |
| Back up the database                       | `db.ps1 backup qa`                                                                                                    |
| Restore a dump                             | `db.ps1 restore qa !ref/backups/postit-qa-<UTC>.dump`                                                                 |
| Bootstrap Zitadel, write `local.toml`      | `cargo xtask zitadel-bootstrap` (from `backend/`)                                                                      |
| Reset the postit database only             | `db.ps1 drop development`                                                                                             |
| Refresh the sqlx offline cache             | `db.ps1 prepare`                                                                                                      |
| Everything else                            | `<script>.ps1 help`, and [docs/scripts.md](docs/scripts.md)                                                           |
| Run the server (API and worker)            | `cargo run` (from `backend/`)                                                                                          |
| Run the server with the mock platforms     | `cargo dev` (from `backend/`)                                                                                          |
| Check the web client                       | `js.ps1 check` / `./js.sh check`                                                                                      |
| Build                                      | `cargo build` (from `backend/`)                                                                                        |
| Quality gates                              | `cargo fmt --check`, `cargo clippy --workspace --all-targets --all-features -- -D warnings`, `cargo test --workspace` |

## Troubleshooting

**`compose: no dev certificate at docker/shared/nginx/certs/postit.local.crt`.** Run
`cert.ps1` / `./cert.sh` first. The script checks before compose does, because without the
certificate `postit-nginx-infra` starts and then fails to load its TLS configuration.

**The browser warns about the certificate.** Expected until the CA is trusted — re-run the
certificate script, then restart the browser completely. Also check the URL says
`postit.local`: the certificate names `postit.local` and `*.postit.local`, not `localhost`.

**`compose: development needs these vault files, and they are missing`** (or `qa`,
`production`). The vault is not extracted, or predates the one-file-per-project layout. See
[Environment files and secrets](#environment-files-and-secrets). Run through compose
directly, the same condition is `env file …/!ref/vault/… not found`, for the first missing
file only.

**`postit-zitadel` restarts with `password authentication failed for user "postgres"`**, or
postit cannot connect after a vault change. The volume was initialized with a different
`POSTGRES_PASSWORD` — Postgres reads it only once, on an empty volume. In development,
`compose down --volumes`, then `compose up`; elsewhere, rotate as described under
[Environment files and secrets](#environment-files-and-secrets).

**`cargo run` fails with `password authentication failed for user "postgres"`.** The
`.pgpass ... not found` debug line above it is harmless. The server did read the vault and
connect; the database rejected the password. Postgres applies `POSTGRES_PASSWORD` only when
it initializes an empty volume, so the volume was created before the vault password
changed. In development run `compose down --volumes`, then `compose up` (it wipes the
database, Zitadel's data included),
then re-run `cargo xtask zitadel-bootstrap`. To confirm first, connect inside the
container over its network address (not `127.0.0.1`, which the image trusts) with the vault
password; it fails the same way.

**`postit-zitadel-login` never becomes healthy.** The database volume was created by a
Zitadel older than v4.23.2, whose first-instance setup created neither the login client nor its
token. Reset the development stack (`compose down --volumes`, `compose up`, then
`cargo xtask zitadel-bootstrap`). A `postit-nginx-infra` still running with the old
`infra.conf` is reported by `doctor` as an `identity` failure until the reset recreates it.

**`postit.local:44310` and `:44315` do not answer after `compose up`.** Plain `compose up`
starts only Postgres, Zitadel, its login and its front door. Run the server with `cargo run` (and the web
app with `pnpm dev`), or start the containers with `compose build development -App` and
`compose up -App` (step 8 of [Getting started](#getting-started)).

**`postit-server` restarts with `migration 1 was previously applied but has been
modified`.** The single migration file changed under an existing database; see
[Resetting the development stack](#resetting-the-development-stack).

**Swagger UI `Authorize` fails with `The requested redirect_uri is missing in the client
configuration`.** The `postit-app` application lacks `https://postit.local:44310/docs/oauth2-redirect.html`.
Re-run `cargo xtask zitadel-bootstrap`: it updates an existing app's redirect URIs.

**`cargo xtask zitadel-bootstrap`: "Zitadel never became reachable".** Zitadel is still on
its first boot, or the stack is not up. `compose ps` should show `postit-zitadel`,
`postit-zitadel-login` and `postit-nginx-infra` running; `compose logs development
postit-zitadel` shows it reach `server is listening`. `doctor` reports the same as its
`identity` row.

**`cargo xtask zitadel-bootstrap`: "no machine key found in `docker logs postit-zitadel`".**
Zitadel prints the machine key only on the boot that creates the instance, and the cached
copy is gone — typically the container was recreated over an existing volume after the
cache file was deleted. Start over with `compose down --volumes` and `compose up`, then run
the bootstrap again.

**The bootstrap authenticates and is refused, after a database wipe done by hand.** The
cached `docker/zitadel/machinekey/postit-bootstrap.json` belongs to the previous Zitadel
instance. `compose down --volumes` deletes it; a raw `docker compose down -v` does not.
Delete the file and re-run the bootstrap.

**`./compose.sh` from PowerShell fails with `failed to connect to the docker API at
unix:///var/run/docker.sock`.** `bash` on a Windows `PATH` is usually WSL's, which has no
Docker socket of its own unless Docker Desktop's WSL integration is on. Use the `.ps1`
scripts, or run the `.sh` ones from Git Bash — where they pass Windows paths (`D:/…`) to
`docker.exe` themselves.

**Port conflicts.** Everything in development is in 44300–44399 (Postgres on its default 5432). If one
is taken, `docker compose` reports `port is already allocated` on `up`; `docker ps` shows the
holder when it is a container.

**qa or production `compose up` fails or restarts in a loop.** `postit-api` and
`postit-worker` refuse to start without an OIDC issuer and audience, a database password, SMTP
settings, `audit.pseudonym_key`, a vault key (`vault.keys.1`), the media and email signing keys, and the email hash key. `doctor check qa` names a missing secret,
`compose config qa` shows the resolved configuration, and `compose logs qa postit-api` the refusal.
