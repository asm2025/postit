# Configuration reference

postit is configured by layered files and environment variables. This page lists every setting under the environment variable that sets it. A test (`backend/crates/config/tests/reference_doc.rs`) fails when a setting exists that is not listed here, so the tables below cannot silently fall behind the code.

## How configuration is loaded

Settings are merged from these layers, in this order. A later layer overrides an earlier one:

1. `config/default.toml`, the baseline shared by every environment.
2. `config/{environment}.toml`, the overlay for `development`, `qa` or `production`.
3. `config/local.toml`, read in development only. It is git-ignored and holds developer-machine overrides.
4. The dotenv file named by `POSTIT_SECRETS_FILE`, if that variable is set. A native `cargo run` uses it to read the same vault file a container receives through `env_file:`.
5. `POSTIT__SECTION__KEY` environment variables.
6. `POSTIT__SECTION__KEY_FILE` variables, which read the value from a file (see Secrets below). These win over every other layer.

An unknown key in any layer is an error, so a misspelled variable stops startup instead of being ignored.

### Process variables

Three variables select how a process starts. They are not settings and are not part of the settings tree:

| Variable | Meaning |
| --- | --- |
| `POSTIT_ENV` | The environment: `development`, `qa` or `production`. A debug build defaults to `development` when it is unset. A release build, including every container image, refuses to start without it. |
| `POSTIT_ROLE` | What the process runs: `all` (API and worker together), `api`, or `worker`. It defaults to `all` in development. Outside development it is required. |
| `POSTIT_SECRETS_FILE` | Path to a dotenv file of `POSTIT__SECTION__KEY=value` lines, read before the environment. Real environment variables override it. |

### Naming a variable

A setting `section.sub_section.key` is set by `POSTIT__SECTION__SUB_SECTION__KEY`: upper case, with a double underscore between levels. A single underscore stays part of a name, so `server.api_port` is `POSTIT__SERVER__API_PORT`.

### Value syntax

- **Text, numbers and booleans** are written as they are: `44310`, `true`, `postit-app`.
- **Lists** are written in brackets, with the whole value in single quotes so the shell leaves the double quotes alone: `'["https://app.example.com"]'`. Items are always kept as text. Lists are split on commas, so an item cannot itself contain a comma. List syntax works only in real environment variables: values read from the `POSTIT_SECRETS_FILE` dotenv file are never parsed as lists.
- **Durations** use humantime syntax, such as `"30s"`, `"5min"`, `"1h"` or `"30days"`. Every duration must be greater than zero and at most 100 years, except `POSTIT__AUTH__OIDC__LEEWAY`, which may be `"0s"`.
- **Optional settings** are simply left unset. A blank value for the two bootstrap settings counts as unset.
- **Values containing `$`** should be quoted with single quotes, so the shell and dotenv parsers do not expand them.

## Secrets

Six settings are secrets:

- `POSTIT__DATABASE__USERNAME`
- `POSTIT__DATABASE__PASSWORD`
- `POSTIT__AUDIT__PSEUDONYM_KEY`
- `POSTIT__MAIL__SMTP__USERNAME`
- `POSTIT__MAIL__SMTP__PASSWORD`
- `POSTIT__IDENTITY_MAIL__SIGNING_KEY` (the Zitadel email webhook key, needed only while that webhook is enabled; see [identity_mail](#identity_mail))

All six come from the vault and are secrets by policy, and none of them appears in the committed TOML files. Masking in logs and admin dumps is narrower: only the password and key settings (`POSTIT__DATABASE__PASSWORD`, `POSTIT__AUDIT__PSEUDONYM_KEY`, `POSTIT__MAIL__SMTP__PASSWORD`, `POSTIT__IDENTITY_MAIL__SIGNING_KEY`) print as `[redacted]`. The two usernames are plain strings and appear in clear text in the startup configuration dump. Each one can be supplied in either of two ways:

- As a plain variable, for example `POSTIT__DATABASE__PASSWORD=...`.
- As a `_FILE` variable holding the path of a file whose contents are the value, for example `POSTIT__DATABASE__PASSWORD_FILE=/run/secrets/db_password`. Leading and trailing whitespace in the file is trimmed. `_FILE` variables are honored only as real process environment variables; a `..._FILE` line inside the `POSTIT_SECRETS_FILE` dotenv file is ignored. This matches how Docker secrets, Kubernetes secrets, and the secret mounts of ECS and Azure Container Apps deliver values.

Later phases added more secrets, each marked "yes" in the Secret column of the [Reference](#reference) tables: the vault master keys, the media and email signing keys, the email hash key (`POSTIT__EMAIL__HASH_KEY`), the platform app secrets, and the VAPID private key (`POSTIT__PUSH__VAPID_PRIVATE_KEY`). They come from the vault too and print as `[redacted]`.

`POSTIT__DATABASE__URL` must never carry credentials. Put only the host, port and database name in it, and supply the user and password through the two database secrets. A URL with a username or password is rejected at startup.

## Mock agent

The `mock-agent` Cargo feature of `postit-server` compiles in `postit-agent-mock`, a scripted fake platform used to try account connection without a real provider. It registers two credential-based agents, `mock` (broadcast) and `mock_direct`; the startup log line `registered agents` lists the platform ids in the build. It has no settings.

- On: `cargo dev` (the `backend/.cargo/config.toml` alias for `cargo run --features mock-agent --`), the test builds, and the development Docker image (`CARGO_FEATURES=mock-agent`, set in the development compose file and the CI docker job).
- Off: a plain `cargo run`/`cargo build` and the qa and production images (`CARGO_FEATURES` is not set in their compose files, so the Dockerfile default of empty applies). Such a build registers only the real agents, which are on by default: the `email` feature, the email agent (platform id `email`); the `telegram` feature, the Telegram agent (platform id `telegram`, connected with a bot token; it has no settings); the `discord` feature, the Discord agent (platform id `discord`, connected with a webhook URL; it has no settings); the `slack` feature, the Slack agent (platform id `slack`, connected with a webhook URL and a channel name; it has no settings); the `bluesky` feature, the Bluesky agent (platform id `bluesky`, connected with a handle and app password; it has no settings); and the `mastodon` feature, the Mastodon agent (platform id `mastodon`, connected with a server and access token; it has no settings). `cargo build -p postit-server --no-default-features` builds a server with no agents at all.
- Guard: a binary built with the feature refuses to start when `POSTIT_ENV` is `production`, after the settings load but before it builds the vault, connects to the database, or binds a port.

## Required outside development

The `qa` and `production` environments refuse to start unless all of the following hold. The shipped `qa.toml` fills in some of these for QA; production leaves them to the deployment.

| Requirement | Setting |
| --- | --- |
| The OIDC issuer is an `https` URL. | `POSTIT__AUTH__OIDC__ISSUER` |
| At least one accepted audience is set. This applies in every environment. | `POSTIT__AUTH__OIDC__AUDIENCES` |
| The database password is not blank. | `POSTIT__DATABASE__PASSWORD` |
| The SMTP host is not blank. | `POSTIT__MAIL__SMTP__HOST` |
| The mail sender is not blank. | `POSTIT__MAIL__FROM_ADDRESS` |
| The SMTP connection uses TLS, so `none` is not allowed. | `POSTIT__MAIL__SMTP__TLS` |
| The audit pseudonymization key is not blank. This applies in every environment. | `POSTIT__AUDIT__PSEUDONYM_KEY` |
| At least one vault master key is set, and it is not a development key. | `POSTIT__VAULT__KEYS__1` |
| The media signing key is set, and it is not a development key. | `POSTIT__MEDIA__SIGNING_KEY` |
| The email signing key is set, and it is not a development key. | `POSTIT__EMAIL__SIGNING_KEY` |
| The email hash key is set, at least 32 bytes, not a development key, and different from the media signing key, email signing key, and audit pseudonym key. | `POSTIT__EMAIL__HASH_KEY` |
| When push is enabled, the VAPID private key and a `mailto:` or `https://` subject are set. This applies in every environment. Push is off by default in qa and production until the G1 checklist generates their keys. | `POSTIT__PUSH__ENABLED`, `POSTIT__PUSH__VAPID_PRIVATE_KEY`, `POSTIT__PUSH__VAPID_SUBJECT` |

Production has one further rule that depends on the database. At startup it must find at least one active admin, or else a bootstrap rule that will create one: `POSTIT__AUTH__BOOTSTRAP__ADMIN_EMAIL` or `POSTIT__AUTH__BOOTSTRAP__ADMIN_SUBJECT`, never both. Without either, production refuses to start.

### Production Compose variables

`docker/docker-compose.production.yml` maps a smaller set of `docker/.env` variables onto the settings above. The first six are required; Compose stops with a message if one is missing.

| Compose variable | Required | Sets |
| --- | --- | --- |
| `POSTIT_API_URL` | yes | `POSTIT__SERVER__PUBLIC_URL` |
| `POSTIT_APP_URL` | yes | `POSTIT__APP__PUBLIC_URL`, and the single entry of `POSTIT__CORS__ALLOWED_ORIGINS` |
| `POSTIT_OIDC_ISSUER` | yes | `POSTIT__AUTH__OIDC__ISSUER` |
| `POSTIT_OIDC_AUDIENCE` | yes | the single entry of `POSTIT__AUTH__OIDC__AUDIENCES` |
| `POSTIT_SMTP_HOST` | yes | `POSTIT__MAIL__SMTP__HOST` |
| `POSTIT_MAIL_FROM` | yes | `POSTIT__MAIL__FROM_ADDRESS` |
| `POSTIT_BOOTSTRAP_ADMIN_EMAIL` | no | `POSTIT__AUTH__BOOTSTRAP__ADMIN_EMAIL`; leave it empty once the first admin exists |
| `POSTIT_TRUSTED_PROXIES` | no, defaults to `172.30.0.1/32` | the entries of `POSTIT__SERVER__TRUSTED_PROXIES` |
| `POSTIT_LEGAL_DIR` | no, defaults to `../docs/legal` | host directory mounted read-only at `/srv/legal` on `postit-api` only (never on `postit-worker`) |
| `POSTIT_LEGAL_PRIVACY_PATH` | no; blank leaves the page off | `POSTIT__LEGAL__PRIVACY_PATH`, a path inside the container under `/srv/legal` |
| `POSTIT_LEGAL_TERMS_PATH` | no; blank leaves the page off | `POSTIT__LEGAL__TERMS_PATH`, a path inside the container under `/srv/legal` |
| `POSTIT_LEGAL_DATA_DELETION_PATH` | no; blank leaves the page off | `POSTIT__LEGAL__DATA_DELETION_PATH`, a path inside the container under `/srv/legal` |

The qa Compose file uses the same four optional legal variables as production.

## Reference

In the tables below, the Default column shows the value in `config/default.toml`. "Required" means `default.toml` has no value, so one must come from an environment overlay or from a variable. The shipped overlays already supply some of these:

- `POSTIT__DATABASE__URL` in `development.toml`, `qa.toml` and `production.toml`.
- `POSTIT__MAIL__SMTP__PORT` in all three overlays: 25 in development, 587 in qa and production.
- `POSTIT__SERVER__PUBLIC_URL`, `POSTIT__APP__PUBLIC_URL`, `POSTIT__AUTH__OIDC__ISSUER`, `POSTIT__AUTH__OIDC__AUDIENCES`, `POSTIT__MAIL__FROM_ADDRESS` and `POSTIT__MAIL__SMTP__HOST` in `development.toml` and `qa.toml`, but not in `production.toml`.

The username, password and pseudonym key are never in a TOML file and must always come from the vault or a variable. "Unset" means the setting is optional and off until you provide it. The Secret column marks secrets by policy; "yes (not masked)" means the value is a secret but is printed in clear text in configuration dumps, while plain "yes" values print as `[redacted]`.

### server

Listeners, proxies and request handling.

| Variable | Default | Secret | Meaning |
| --- | --- | --- | --- |
| `POSTIT__SERVER__HOST` | `0.0.0.0` | no | Interface address both listeners bind. |
| `POSTIT__SERVER__API_PORT` | `44310` | no | Port of the API listener. |
| `POSTIT__SERVER__WORKER_PORT` | `44311` | no | Port of the worker's health and metrics listener. |
| `POSTIT__SERVER__TLS__ENABLED` | `false` | no | Whether the API terminates TLS itself. |
| `POSTIT__SERVER__TLS__CERT_PATH` | unset | no | PEM certificate chain. Required when TLS is enabled. |
| `POSTIT__SERVER__TLS__KEY_PATH` | unset | no | PEM private key. Required when TLS is enabled. |
| `POSTIT__SERVER__TRUSTED_PROXIES` | empty list | no | Reverse-proxy addresses or CIDRs whose forwarded headers are trusted for the client IP. |
| `POSTIT__SERVER__PUBLIC_URL` | required | no | Externally visible base URL of the API. |
| `POSTIT__SERVER__SHUTDOWN_TIMEOUT` | `30s` | no | How long shutdown waits for in-flight work before exiting. |
| `POSTIT__SERVER__REQUEST_TIMEOUT` | `30s` | no | Per-request timeout applied to API routes. |
| `POSTIT__SERVER__BODY_LIMIT` | `1048576` | no | Maximum request body size in bytes. Must be at least 1. |
| `POSTIT__SERVER__WEB__ENABLED` | `false` | no | Whether the server also serves the web client. |
| `POSTIT__SERVER__WEB__ROOT` | unset | no | Directory holding the built web client. Required when web serving is enabled. |
| `POSTIT__SERVER__WEB__BIND` | unset | no | Socket address of a dedicated web listener, for example `0.0.0.0:44315`. When unset, the web app is served on the API listener. Must be an IP socket address. |
| `POSTIT__SERVER__WEB__API_BASE_URL` | unset | no | Base URL the web client calls for the API. When unset, it falls back to `server.public_url`. |
| `POSTIT__SERVER__WEB__CONTENT_SECURITY_POLICY` | unset | no | Full Content-Security-Policy for the web app. When unset, the server derives one that allows only the page's origin, the API origin and the identity provider's origin, and forbids all framing. Must be one line. |

### database

| Variable | Default | Secret | Meaning |
| --- | --- | --- | --- |
| `POSTIT__DATABASE__URL` | required | no | Where the database is, as `postgres://host:port/name`. It must not carry credentials. |
| `POSTIT__DATABASE__USERNAME` | required | yes (not masked) | Database user. |
| `POSTIT__DATABASE__PASSWORD` | required | yes | Database password. Must not be blank outside development. |
| `POSTIT__DATABASE__MAX_CONNECTIONS` | `10` | no | Upper bound on pooled connections. |

### auth

Sign-in through the OIDC provider, first-admin bootstrap, and account lifecycle.

| Variable | Default | Secret | Meaning |
| --- | --- | --- | --- |
| `POSTIT__AUTH__OIDC__ISSUER` | required | no | Issuer URL. The `iss` claim must match it, and discovery starts here. Must be `https` outside development. |
| `POSTIT__AUTH__OIDC__AUDIENCES` | required | no | Accepted `aud` values. A token must carry at least one. Must not be empty. |
| `POSTIT__AUTH__OIDC__CLIENT_ID` | `postit-app` | no | OAuth client ID of the web client. |
| `POSTIT__AUTH__OIDC__ANDROID_CLIENT_ID` | unset | no | OAuth client ID of the Android app, a native application in the identity provider. Must differ from the web and iOS client IDs. Returned by `GET /api/v1/auth/config`. |
| `POSTIT__AUTH__OIDC__IOS_CLIENT_ID` | unset | no | OAuth client ID of the iOS app, a native application in the identity provider. Must differ from the web and Android client IDs. Returned by `GET /api/v1/auth/config`. |
| `POSTIT__AUTH__OIDC__ALLOWED_CLIENTS` | empty list | no | Clients whose tokens the API accepts, read from the client claim. Empty means every configured client ID (`client_id`, `android_client_id`, `ios_client_id`). List every app registered in the identity provider project that calls the API. |
| `POSTIT__AUTH__OIDC__SCOPES` | `openid`, `profile`, `email`, `offline_access` | no | Scopes the clients request at sign-in. |
| `POSTIT__AUTH__OIDC__ACCEPTED_ALGORITHMS` | `RS256` | no | JWT signature algorithms the verifier accepts. |
| `POSTIT__AUTH__OIDC__LEEWAY` | `1min` | no | Clock-skew tolerance when checking `exp` and `nbf`. May be zero. |
| `POSTIT__AUTH__OIDC__JWKS_REFRESH_INTERVAL` | `1h` | no | How often the signing keys are refreshed. |
| `POSTIT__AUTH__OIDC__CLAIM_NAMES__EMAIL` | `email` | no | Claim carrying the email address. |
| `POSTIT__AUTH__OIDC__CLAIM_NAMES__EMAIL_VERIFIED` | `email_verified` | no | Claim carrying whether the email address is verified. |
| `POSTIT__AUTH__OIDC__CLAIM_NAMES__NAME` | `name` | no | Claim carrying the display name. |
| `POSTIT__AUTH__OIDC__CLAIM_NAMES__PREFERRED_USERNAME` | `preferred_username` | no | Claim carrying the preferred username. |
| `POSTIT__AUTH__OIDC__CLAIM_NAMES__CLIENT_ID` | `client_id` | no | Claim carrying the client a token was issued to. When it is absent, `azp` is read instead. |
| `POSTIT__AUTH__OIDC__USERINFO` | `fallback` | no | When the `userinfo` endpoint is consulted: `fallback` (only when the token lacks needed claims), `always`, or `never`. |
| `POSTIT__AUTH__OIDC__ACCOUNT_URL` | unset | no | Link to the provider's account-management page, shown to users when set. |
| `POSTIT__AUTH__BOOTSTRAP__ADMIN_EMAIL` | unset | no | Email address whose first sign-in becomes the initial admin. Mutually exclusive with the subject setting. A blank value counts as unset. |
| `POSTIT__AUTH__BOOTSTRAP__ADMIN_SUBJECT` | unset | no | Subject (`sub`) whose first sign-in becomes the initial admin. Mutually exclusive with the email setting. A blank value counts as unset. |
| `POSTIT__AUTH__PENDING_TTL` | `30days` | no | How long a user may stay pending before being purged. |
| `POSTIT__AUTH__PRINCIPAL_CACHE_TTL` | `5min` | no | How long a resolved principal is cached. |
| `POSTIT__AUTH__APPROVAL_EMAIL_INTERVAL` | `1h` | no | Minimum interval between approval-request emails to admins. |

### audit

| Variable | Default | Secret | Meaning |
| --- | --- | --- | --- |
| `POSTIT__AUDIT__RETENTION` | `365days` | no | How long audit events are kept. |
| `POSTIT__AUDIT__IP_RETENTION` | `90days` | no | How long the IP address on an audit event is kept before it is cleared. |
| `POSTIT__AUDIT__PSEUDONYM_KEY` | required | yes | HMAC key used to pseudonymize audit subjects when a user is deleted. Must not be blank in any environment. Must differ from `POSTIT__MEDIA__SIGNING_KEY`, `POSTIT__EMAIL__SIGNING_KEY` and `POSTIT__EMAIL__HASH_KEY`. |

### retention

Retention windows for operational data other than the audit log, applied by the daily `data_retention` job. Expired OAuth states and pending connections are purged by their own expiry time and have no setting.

| Variable | Default | Secret | Meaning |
| --- | --- | --- | --- |
| `POSTIT__RETENTION__NOTIFICATIONS_READ_AFTER` | `90days` | no | How long after being read a notification is kept. |
| `POSTIT__RETENTION__DELIVERY_ATTEMPTS_AFTER` | `180days` | no | How long delivery attempt rows are kept. |
| `POSTIT__RETENTION__AI_GENERATION_PROMPT_AFTER` | `30days` | no | How long an AI generation's prompt text is kept. |
| `POSTIT__RETENTION__AI_GENERATION_ROW_AFTER` | `365days` | no | How long an AI generation row is kept. |
| `POSTIT__RETENTION__INBOX_ITEMS` | `180days` | no | How long an inbox item is kept. |
| `POSTIT__RETENTION__DIRECT_SENDS` | `180days` | no | How long a direct send record is kept. |
| `POSTIT__RETENTION__EMAIL_EVENTS` | `180days` | no | How long an email event (open, click, bounce) is kept. |
| `POSTIT__RETENTION__ACCOUNT_IMPORTS` | `30days` | no | How long an account import's report is kept. An import still processing or waiting for the owner's choice with no change for 24 hours (fixed) is marked failed and its staged rows are deleted, so staged credentials cannot outlive a dead upload. |
| `POSTIT__RETENTION__CONTACT_IMPORTS` | `30days` | no | How long a contact import's report is kept. Separately, an import still processing with no progress for 24 hours (fixed) is marked failed and its staged rows are deleted, so staged addresses cannot outlive a dead upload. |

### ops

The periodic operational health check. Both settings are reserved: validated at load, not yet read by any job.

| Variable | Default | Secret | Meaning |
| --- | --- | --- | --- |
| `POSTIT__OPS__CHECK_INTERVAL` | `5min` | no | Reserved: how often the check runs. |
| `POSTIT__OPS__DUE_DELIVERY_OVERDUE_AFTER` | `5min` | no | Reserved: how late a due delivery may be before it is flagged as overdue. |

### rate_limit

Token-bucket limits applied by the API. Every rate and burst must be at least 1.

| Variable | Default | Secret | Meaning |
| --- | --- | --- | --- |
| `POSTIT__RATE_LIMIT__UNAUTHENTICATED__RATE_PER_MINUTE` | `240` | no | Sustained refill rate, in requests per minute, per client IP. On the email links (`/public/u/`, `/public/t/`) a valid token is never refused: this bucket only decides whether a click or open records its event, and a bad token is charged to its IP. |
| `POSTIT__RATE_LIMIT__UNAUTHENTICATED__BURST` | `60` | no | Bucket capacity, the largest burst allowed, per client IP. |
| `POSTIT__RATE_LIMIT__PROVISIONING__RATE_PER_MINUTE` | `10` | no | Sustained refill rate, in requests per minute, for first-sign-in provisioning, keyed by client IP. |
| `POSTIT__RATE_LIMIT__PROVISIONING__BURST` | `5` | no | Bucket capacity for first-sign-in provisioning requests. |
| `POSTIT__RATE_LIMIT__AUTHENTICATED__RATE_PER_MINUTE` | `1800` | no | Sustained refill rate, in requests per minute, per authenticated user. |
| `POSTIT__RATE_LIMIT__AUTHENTICATED__BURST` | `600` | no | Bucket capacity per authenticated user. |
| `POSTIT__RATE_LIMIT__CREDENTIAL_CHECKS__RATE_PER_MINUTE` | `500` | no | Sustained refill rate, in requests per minute, per user, for requests that check a pasted credential against a platform: `POST /accounts/credentials/{platform}` and the CSV import (one charge per request). |
| `POSTIT__RATE_LIMIT__CREDENTIAL_CHECKS__BURST` | `50` | no | Bucket capacity for those requests. |
| `POSTIT__RATE_LIMIT__LOOKUP__RATE_PER_MINUTE` | `10` | no | Sustained refill rate, in requests per minute, per user, for the delegate-by-email lookup (`GET /users/lookup`). |
| `POSTIT__RATE_LIMIT__LOOKUP__BURST` | `5` | no | Bucket capacity for those lookups. |
| `POSTIT__RATE_LIMIT__CONTACT_TRANSFERS__RATE_PER_MINUTE` | `10` | no | Sustained refill rate, in requests per minute, per user, for contact CSV imports and exports (`POST /contacts/import`, `GET /contacts/export`, one charge per request). |
| `POSTIT__RATE_LIMIT__CONTACT_TRANSFERS__BURST` | `5` | no | Bucket capacity for those requests. |
| `POSTIT__RATE_LIMIT__EMAIL_CHECKS__RATE_PER_MINUTE` | `10` | no | Sustained refill rate, in requests per minute, per user, for requests that reach an email account's server or the sending domain's DNS: `POST /accounts/{id}/test-email` and `GET /accounts/{id}/dns-check` (one charge per request). |
| `POSTIT__RATE_LIMIT__EMAIL_CHECKS__BURST` | `5` | no | Bucket capacity for those requests. |
| `POSTIT__RATE_LIMIT__UPLOADS__RATE_PER_MINUTE` | `30` | no | Sustained refill rate, in requests per minute, per user, for starting an upload: `POST /media` and `POST /media/uploads`. The chunk `PUT`s of a resumable upload are not charged, so one upload is one charge. |
| `POSTIT__RATE_LIMIT__UPLOADS__BURST` | `10` | no | Bucket capacity for those requests. |
| `POSTIT__RATE_LIMIT__PUBLISH_ACTIONS__RATE_PER_MINUTE` | `240` | no | Sustained refill rate, in requests per minute, per user, for publishing actions: publish, both validate routes, reschedule, cancel, retry, and resolve (one charge per request). |
| `POSTIT__RATE_LIMIT__PUBLISH_ACTIONS__BURST` | `60` | no | Bucket capacity for those requests. |
| `POSTIT__RATE_LIMIT__EMAIL_PREVIEWS__RATE_PER_MINUTE` | `240` | no | Sustained refill rate, in requests per minute, per user, for email previews: `POST /accounts/{id}/email-preview` (one charge per request). Apart from the publishing actions so editing an email does not spend the bucket Publish, Retry, and Cancel need. |
| `POSTIT__RATE_LIMIT__EMAIL_PREVIEWS__BURST` | `60` | no | Bucket capacity for those requests. |
| `POSTIT__RATE_LIMIT__AI_REQUESTS__RATE_PER_MINUTE` | `20` | no | Sustained refill rate, in requests per minute, per user, for AI calls: `POST /ai/generate`, `POST /ai/providers/{id}/test`, and `GET /ai/providers/{id}/models` (one charge per request). They cost the user money and take seconds each. |
| `POSTIT__RATE_LIMIT__AI_REQUESTS__BURST` | `5` | no | Bucket capacity for those requests. |

### mail

| Variable | Default | Secret | Meaning |
| --- | --- | --- | --- |
| `POSTIT__MAIL__TRANSPORT` | `smtp` | no | Delivery transport. `smtp` is the only one. |
| `POSTIT__MAIL__FROM_ADDRESS` | required | no | Address, or `Name <address>`, that mail is sent from. Must not be blank outside development. |
| `POSTIT__MAIL__SEND_EMAIL_MAX_ATTEMPTS` | `8` | no | Attempts made to send one email before the job fails for good. |
| `POSTIT__MAIL__SMTP__HOST` | required | no | SMTP server host. Must not be blank outside development. |
| `POSTIT__MAIL__SMTP__PORT` | required | no | SMTP server port. The shipped `qa.toml` and `production.toml` use 587. |
| `POSTIT__MAIL__SMTP__USERNAME` | unset | yes (not masked) | SMTP username, when the server requires authentication. |
| `POSTIT__MAIL__SMTP__PASSWORD` | unset | yes | SMTP password, when the server requires authentication. |
| `POSTIT__MAIL__SMTP__TLS` | `starttls` | no | TLS mode: `starttls` (upgrade a plain connection), `tls` (implicit TLS, usually port 465), or `none` (plain SMTP, development only). |

### jobs

The background job runtime. Concurrency is a map keyed by queue name, so each queue has its own variable.

| Variable | Default | Secret | Meaning |
| --- | --- | --- | --- |
| `POSTIT__JOBS__CONCURRENCY__MAIL` | `4` | no | Worker concurrency of the `mail` queue. |
| `POSTIT__JOBS__CONCURRENCY__MAINTENANCE` | `1` | no | Worker concurrency of the `maintenance` queue. |
| `POSTIT__JOBS__CONCURRENCY__DEFAULT` | `4` | no | Worker concurrency of the `default` queue. |
| `POSTIT__JOBS__CONCURRENCY__PUBLISHING` | `4` | no | Worker concurrency of the `publishing` queue. |
| `POSTIT__JOBS__CONCURRENCY__CONTACTS` | `2` | no | Worker concurrency of the `contacts` queue (the `contact_import` and `email_event_apply` jobs). |
| `POSTIT__JOBS__OUTBOX_POLL_INTERVAL` | `5s` | no | How often the worker polls the job outbox. |
| `POSTIT__JOBS__UNKNOWN_TYPE_MAX_AGE` | `7days` | no | How long a job of a type no running worker knows is re-queued (a rolling deploy) before it is killed. Also the age at which the history purge kills outbox rows no worker relayed. |
| `POSTIT__JOBS__HISTORY_RETENTION__SUCCEEDED` | `7days` | no | How long succeeded jobs are kept. |
| `POSTIT__JOBS__HISTORY_RETENTION__FAILED` | `30days` | no | How long failed jobs are kept. |
| `POSTIT__JOBS__SCHEDULES__JOB_HISTORY_PURGE` | `0 10 3 * * *` | no | Cron schedule of the job-history purge. |
| `POSTIT__JOBS__SCHEDULES__PURGE_PENDING_USERS` | `0 20 3 * * *` | no | Cron schedule of the pending-user purge. |
| `POSTIT__JOBS__SCHEDULES__AUDIT_RETENTION` | `0 30 3 * * *` | no | Cron schedule of the audit-log retention sweep. |
| `POSTIT__JOBS__SCHEDULES__DATA_RETENTION` | `0 40 3 * * *` | no | Cron schedule of the operational data retention sweep. |
| `POSTIT__JOBS__SCHEDULES__MEDIA_GC` | `0 50 3 * * *` | no | Cron schedule of the media garbage collection. |
| `POSTIT__JOBS__SCHEDULES__DELEGATION_EXPIRY` | `0 */5 * * * *` | no | Cron schedule of the expired-delegation sweep. |
| `POSTIT__JOBS__SCHEDULES__REFRESH_CREDENTIALS` | `0 */5 * * * *` | no | Cron schedule of the sweep that renews expiring account credentials. |
| `POSTIT__JOBS__SCHEDULES__OAUTH_STATE_PURGE` | `0 0 * * * *` | no | Cron schedule of the purge of expired OAuth connection states. |
| `POSTIT__JOBS__SCHEDULES__DELIVERY_DUE_SWEEP` | `0 * * * * *` | no | Cron schedule of the sweep that resumes parked deliveries and restarts stalled ones. |
| `POSTIT__JOBS__SCHEDULES__ACCOUNT_PREFLIGHT` | `0 */10 * * * *` | no | Cron schedule of the account check ahead of due deliveries. |
| `POSTIT__JOBS__SCHEDULES__NOTIFICATION_DIGEST` | `0 0 * * * *` | no | Cron schedule of the notification digest run (sends at each user's local digest hour). |

Schedules use cron syntax with seconds first: second, minute, hour, day of month, month, day of week.

### http

The shared outbound HTTP client.

| Variable | Default | Secret | Meaning |
| --- | --- | --- | --- |
| `POSTIT__HTTP__CONNECT_TIMEOUT` | `5s` | no | TCP connect timeout. |
| `POSTIT__HTTP__REQUEST_TIMEOUT` | `30s` | no | Whole-request timeout. |
| `POSTIT__HTTP__USER_AGENT` | `postit/0.7.0` | no | `User-Agent` header sent on outbound requests. |
| `POSTIT__HTTP__EXTRA_CA_FILES` | empty list | no | Extra PEM CA bundles trusted in addition to the system roots. |

### app

| Variable | Default | Secret | Meaning |
| --- | --- | --- | --- |
| `POSTIT__APP__PUBLIC_URL` | required | no | Externally visible base URL of the app, used in emails and redirects. |

### cors

| Variable | Default | Secret | Meaning |
| --- | --- | --- | --- |
| `POSTIT__CORS__ALLOWED_ORIGINS` | empty list | no | Origins allowed to call the API from a browser. |

### vault

The secret vault's master keys. Each key is at least 32 bytes and must not start or end with whitespace (a trailing newline in an environment variable is refused; `_FILE` values are trimmed). The highest version seals new secrets; keep older versions while secrets sealed with them exist. Versions are positive integers without leading zeros. A real deployment adds a key as `POSTIT__VAULT__KEYS__2` and so on. The newest key also derives the AI prompt hash key, so adding one changes the hash of prompts generated after it ([ai](#ai)).

| Variable | Default | Secret | Meaning |
| --- | --- | --- | --- |
| `POSTIT__VAULT__KEYS__1` | required outside development | yes | Master key of vault version 1. Development ships an insecure literal in `development.toml`; every other environment refuses it. |

### accounts

Connecting accounts with pasted credentials. The CSV import reads a file as a stream and stages its rows, sealed, for the `account_import` job; every row is a call to the platform, so the row limit is the real bound. A file that goes over the byte or row limit after its header is not refused: the rows read before the limit are kept, and the owner chooses to connect them or cancel. The CSV limits must be at least 1.

| Variable | Default | Secret | Meaning |
| --- | --- | --- | --- |
| `POSTIT__ACCOUNTS__CSV_MAX_BYTES` | `5242880` | no | Largest CSV body the import accepts, in bytes (5 MiB). |
| `POSTIT__ACCOUNTS__CSV_MAX_ROWS` | `1000` | no | Most data rows one import may carry. |
| `POSTIT__ACCOUNTS__CSV_CONCURRENCY` | `4` | no | How many rows are checked with the platform at once. |
| `POSTIT__ACCOUNTS__CSV_TIMEOUT` | `5min` | no | Longest the import request may run. It bounds the upload and its staging only; the platform checks run afterward in the `account_import` job and are not bound by it. |
| `POSTIT__ACCOUNTS__ALLOW_PRIVATE_HOSTS` | `false` | no | Whether a host a user supplies for an account (a Mastodon instance, a Bluesky PDS host) may resolve to a private or loopback address. `https` is still required either way. Link cards never use this flag: their client always applies the strict policy. See [Outbound address policy](#outbound-address-policy). |

### contacts

The contact CSV import (`POST /contacts/import`). The request reads the file as a stream and stages its rows for the `contact_import` job, so neither limit is held in memory. A file over either limit answers `413 csv_too_large`; the route's body limit sits 64 KiB above `CSV_MAX_BYTES` for the multipart overhead. The import and export routes are not bound by `POSTIT__SERVER__REQUEST_TIMEOUT` or `POSTIT__SERVER__BODY_LIMIT`; they are cut off only after `POSTIT__MEDIA__IDLE_TIMEOUT` with no data. Both values must be at least 1.

| Variable | Default | Secret | Meaning |
| --- | --- | --- | --- |
| `POSTIT__CONTACTS__CSV_MAX_BYTES` | `52428800` | no | Largest CSV file the contact import reads, in bytes (50 MiB). |
| `POSTIT__CONTACTS__CSV_MAX_ROWS` | `200000` | no | Most data rows one contact import reads. |

### media

| Variable | Default | Secret | Meaning |
| --- | --- | --- | --- |
| `POSTIT__MEDIA__STORAGE_ROOT` | `/var/lib/postit/media` | no | Directory holding stored media. Development uses `../.data/media`. |
| `POSTIT__MEDIA__SIGNING_KEY` | required outside development | yes | HMAC key signing media view and public URLs. At least 32 bytes. Must differ from `POSTIT__EMAIL__SIGNING_KEY`, `POSTIT__EMAIL__HASH_KEY` and `POSTIT__AUDIT__PSEUDONYM_KEY`. |
| `POSTIT__MEDIA__PUBLIC_BASE_URL` | unset | no | Externally visible base URL media links are built on; unset uses `POSTIT__SERVER__PUBLIC_URL`. |
| `POSTIT__MEDIA__SINGLE_REQUEST_MAX` | `20000000` | no | Largest body accepted by a single-request upload, in bytes. |
| `POSTIT__MEDIA__CHUNK_MAX` | `16000000` | no | Largest chunk accepted by a chunked upload, in bytes. |
| `POSTIT__MEDIA__UPLOAD_SESSION_TTL` | `24h` | no | How long an unfinished upload session lives. |
| `POSTIT__MEDIA__VIEW_URL_TTL` | `10min` | no | How long a signed view URL stays valid. |
| `POSTIT__MEDIA__PUBLIC_URL_TTL` | `1h` | no | How long a signed public URL handed to a platform stays valid. |
| `POSTIT__MEDIA__USER_QUOTA_BYTES` | `21474836480` | no | Per-user storage quota in bytes; `0` means unlimited. |
| `POSTIT__MEDIA__FIT_CONCURRENCY` | `1` | no | How many media fitting jobs run at once. |
| `POSTIT__MEDIA__FIT_MAX_DURATION` | `10min` | no | Longest a single fitting job may run. |
| `POSTIT__MEDIA__FFMPEG_PATH` | `ffmpeg` | no | The `ffmpeg` executable used to fit media and to remove hidden data from uploaded videos. A native run needs `ffmpeg`, or video uploads answer 503 `video_uploads_unavailable` (images still upload); the production image carries it. Cleaning does not depend on the `ffprobe` feature. |
| `POSTIT__MEDIA__FFPROBE_PATH` | `ffprobe` | no | The `ffprobe` executable used to probe videos. |
| `POSTIT__MEDIA__IMAGE_MAX_BYTES` | `52428800` | no | Largest image accepted, in bytes. |
| `POSTIT__MEDIA__VIDEO_MAX_BYTES` | `4294967296` | no | Largest video accepted, in bytes. |
| `POSTIT__MEDIA__THUMBNAIL_MAX_PIXELS` | `40000000` | no | Images with more pixels than this get no thumbnail. |
| `POSTIT__MEDIA__SHRINK_MAX_PIXELS` | `64000000` | no | Images with more pixels than this cannot be shrunk for a platform whose byte or pixel limit they exceed; the user is asked to upload a smaller version. |
| `POSTIT__MEDIA__IDLE_TIMEOUT` | `60s` | no | How long an upload or download may sit idle before it is cut off. |
| `POSTIT__MEDIA__COMPLETE_TIMEOUT` | `10min` | no | Longest the upload-completion request may run, and the deadline for cleaning, probing, and making the thumbnail of any upload. |

### email

| Variable | Default | Secret | Meaning |
| --- | --- | --- | --- |
| `POSTIT__EMAIL__SIGNING_KEY` | required outside development | yes | HMAC key signing unsubscribe, tracking and image links. May be rotated; links in mail already sent then stop working. At least 32 bytes. Must differ from `POSTIT__MEDIA__SIGNING_KEY`, `POSTIT__EMAIL__HASH_KEY` and `POSTIT__AUDIT__PSEUDONYM_KEY`. |
| `POSTIT__EMAIL__HASH_KEY` | required outside development | yes | HMAC key keying every stored address hash; never change it on a database that holds contacts (see [deployment](deployment.md#vault-keys-backup-and-rotation)). At least 32 bytes. Must differ from `POSTIT__MEDIA__SIGNING_KEY`, `POSTIT__EMAIL__SIGNING_KEY` and `POSTIT__AUDIT__PSEUDONYM_KEY`. |
| `POSTIT__EMAIL__BATCH_SIZE` | `50` | no | Recipients per send batch. |
| `POSTIT__EMAIL__IMAGE_URL_TTL` | `365days` | no | How long a signed email image URL stays valid. An image a campaign embeds cannot be deleted (`media_in_use`) until this long after the last batch that mailed it, so images keep loading when recipients open mail late. |
| `POSTIT__EMAIL__TRACKING_BASE_URL` | unset | no | Externally visible base URL for tracking and unsubscribe links; unset uses `POSTIT__SERVER__PUBLIC_URL`. Must be `http` or `https` (the server refuses to start otherwise); its query and fragment are dropped. |
| `POSTIT__EMAIL__ALLOW_PRIVATE_HOSTS` | `false` (`true` in development) | no | Whether campaign links, images and the SMTP host may resolve to private or loopback addresses. It also allows an SMTP account with `tls = none`, which is refused otherwise so a password never crosses a public network in clear. See [Outbound address policy](#outbound-address-policy). |
| `POSTIT__EMAIL__COMMAND_TIMEOUT` | `30s` | no | Limit on the SMTP host lookup, the connect, and each step of the session (`STARTTLS`, `AUTH`, `MAIL`, `RCPT`, `DATA`, the message itself, `RSET`, `QUIT`), so a stalled relay cannot hold a send batch forever. It applies to campaign batches, the connection check, and test emails. |

### push

Web Push (RFC 8030) to browsers and UnifiedPush distributors, signed with VAPID (RFC 8292) and encrypted per subscription (RFC 8291, `aes128gcm`). A push message carries only the notification ID, its kind, a localized title and body, and a collapse tag; see [docs/security.md](security.md). Each notification kind can be switched off for push in the user's preferences; a `410` or `404` from the push service deletes the endpoint.

| Variable | Default | Secret | Meaning |
| --- | --- | --- | --- |
| `POSTIT__PUSH__ENABLED` | `false` (`true` in development) | no | Whether web push is on. Requires the VAPID key and subject in every environment. |
| `POSTIT__PUSH__VAPID_PRIVATE_KEY` | unset | yes | VAPID private key: the raw P-256 scalar in base64url, from `cargo xtask vapid-keygen`. Required when push is enabled. Changing it invalidates every browser subscription. |
| `POSTIT__PUSH__VAPID_SUBJECT` | unset (`mailto:admin@postit.local` in development) | no | VAPID subject, a `mailto:` or `https://` contact for the push services; required when push is enabled, and refused in any other form. |
| `POSTIT__PUSH__ALLOW_PRIVATE_ENDPOINTS` | `false` | no | Whether push endpoints may be `http` and resolve to private or loopback addresses, for a self-hosted UnifiedPush distributor on a LAN. A host given as an IP address is checked when a device registers; every host is resolved and checked again on every send. See [Outbound address policy](#outbound-address-policy). |

### Outbound address policy

The four `allow_private` flags (`POSTIT__ACCOUNTS__ALLOW_PRIVATE_HOSTS`, `POSTIT__AI__ALLOW_PRIVATE_ENDPOINTS`, `POSTIT__PUSH__ALLOW_PRIVATE_ENDPOINTS`, `POSTIT__EMAIL__ALLOW_PRIVATE_HOSTS`) apply to hosts a user supplies. Requests to them go through the public client of `postit-http`: it resolves the host itself and drops every address the policy forbids, follows no redirects (a 3xx is returned as is) and ignores `HTTP_PROXY`/`HTTPS_PROXY`. The client carries its policy, so IP literals in a URL, including obfuscated forms such as `http://2130706433/`, are checked the same way before anything is sent, with or without retries.

The policy is in place in `postit-http`; callers wire it in as each feature lands. Push sending uses it since D1 (`POSTIT__PUSH__ALLOW_PRIVATE_ENDPOINTS` builds the permissive client). Email sending uses it since C2: the email agent resolves an account's SMTP host once through the policy's checked lookup and connects to the checked addresses only, so the SMTP library never does its own lookup and a DNS rebinding cannot reach a forbidden address; `POSTIT__EMAIL__ALLOW_PRIVATE_HOSTS` lifts the private ranges for SMTP hosts, as development does for Papercut on `localhost`. AI drafting uses it since D2: every provider request (generation, connection test, model list) goes through the public client built from `POSTIT__AI__ALLOW_PRIVATE_ENDPOINTS`, redirects are answered as an invalid response, and a refused address answers `ai_provider_failed` with `address_refused`. A base URL is also checked when it is saved, so a private or local host is refused up front while the flag is off, and an address no flag allows (unspecified, multicast, broadcast, reserved) is refused always. Account connections use it since C5: Mastodon instances and Bluesky PDS hosts go through the public client built from `POSTIT__ACCOUNTS__ALLOW_PRIVATE_HOSTS`, which is their only flag. Link cards go through a third handle, `HttpHandles.web_pages`, whose client always uses the strict policy and accepts `http` and `https` on their default ports only, with no credentials in the URL; `POSTIT__ACCOUNTS__ALLOW_PRIVATE_HOSTS` never opens it, so a member cannot make postit read an internal page.

With the flag off (the default), only public internet addresses are reachable. Turning it on lifts the loopback, private (RFC 1918), carrier-grade NAT, link-local (this includes the cloud metadata address `169.254.169.254`) and IPv6 unique-local and link-local ranges. It never lifts the unspecified, multicast, broadcast and reserved ranges (`0.0.0.0/8`, `192.0.0.0/24`, `198.18.0.0/15`, `224.0.0.0/4`, `240.0.0.0/4`, `::`, `ff00::/8`). IPv4-mapped, IPv4-compatible and NAT64 IPv6 addresses are checked as their embedded IPv4 address. Turn a flag on only for a LAN or loopback setup you control.

An account host must still be `https` whether `POSTIT__ACCOUNTS__ALLOW_PRIVATE_HOSTS` is on or off; the flag lifts only the address ranges. Link cards are always strict, so a self-hosted Mastodon on a private network can be reached as an account host only when the flag is on, while the pages its posts link to are still read under the strict policy.

### publishing

Read by the publishing engine (`postit-publishing`). Publishing jobs run on the `publishing` queue with no job-level retries: the delivery state machine owns retries, so the admin console shows their retry and cancel actions as disabled (`publishing_managed`). Retries back off as `min(30min, 30s × 2^attempt)` with full jitter, processing polls as `min(15min, 15s × 2^poll)`, and a platform's `Retry-After` wins over both.

| Variable | Default | Secret | Meaning |
| --- | --- | --- | --- |
| `POSTIT__PUBLISHING__LIVE` | `true` | no | Whether live publishing starts on. Seeds the runtime switch an admin can change; while it is off, live deliveries park with `live_publish_disabled` and dry runs still run. It never forces dry runs. |
| `POSTIT__PUBLISHING__MAX_ATTEMPTS` | `5` | no | Attempts made to publish one delivery before it fails for good. At least 1. An ambiguous round (the outcome is unknown, or a lease expired mid-call) counts as an attempt, so a reconcile that finds no post once the budget is spent ends the delivery `dead_letter` instead of sending again. |
| `POSTIT__PUBLISHING__LEASE` | `5min` | no | How long a worker holds a delivery before another may take it. The worker renews it every third of the lease and stops at the next safe checkpoint when a renewal reports a cancel or the server is shutting down. |
| `POSTIT__PUBLISHING__SWEEP_GRACE` | `2min` | no | How long past its lease a delivery waits before the sweep reclaims it, and how long past its due time a processing poll or reconcile may be late before the sweep restarts that chain. |
| `POSTIT__PUBLISHING__PARK_GRACE` | `15min` | no | How long past its due time a parked delivery may still resume on its own once its cause clears. Past it the delivery stays parked, the owner gets one `delivery_stale` notification, and nothing publishes until the owner retries. A `quota_exceeded` park counts this from its reset (`parked_until`) instead. |
| `POSTIT__PUBLISHING__QUOTA_GRACE` | `24h` | no | How far after its job's scheduled time a `quota_exceeded` park's reset may fall and still resume by itself. A reset later than this keeps the delivery parked and asks the owner. |
| `POSTIT__PUBLISHING__PROCESSING_TIMEOUT` | `24h` | no | How long a platform may take to process an uploaded post. |

### oauth

| Variable | Default | Secret | Meaning |
| --- | --- | --- | --- |
| `POSTIT__OAUTH__RETURN_TO_ALLOWLIST` | empty list | no | Extra URLs an account connection may return to. Each entry must be an absolute URL without a query or fragment; the load fails naming `oauth.return_to_allowlist[<i>]` otherwise. Empty means only `POSTIT__APP__PUBLIC_URL` and the app's custom URL scheme. |

Callback URL: register `{POSTIT__SERVER__PUBLIC_URL}/api/v1/platforms/{platform_id}/oauth/callback` as the redirect URI in each platform developer app (for example `https://api.example.com/api/v1/platforms/x/oauth/callback` when `POSTIT__SERVER__PUBLIC_URL` is `https://api.example.com`).

### ai

Read by the AI drafter (`postit-drafter`, compiled in by the server's `ai` feature, on by default). Users bring their own AI provider keys; the deployment configures no provider and holds no AI key. Generations, connection tests, and model lists are also limited per user by `POSTIT__RATE_LIMIT__AI_REQUESTS__*` ([rate_limit](#rate_limit)).

| Variable | Default | Secret | Meaning |
| --- | --- | --- | --- |
| `POSTIT__AI__REQUEST_TIMEOUT` | `120s` | no | The deadline of one AI service call (a generation with its one repair, a connection test, or a model list), attempts and waits between them included. The route allows 5 seconds more, so the drafter's own deadline answers first with a clear reason. |
| `POSTIT__AI__ALLOW_PRIVATE_ENDPOINTS` | `false` | no | Whether a provider's endpoint may resolve to a private or loopback address, for a local model server (Ollama, llama.cpp, vLLM, LM Studio). While it is off, the local presets are listed as unavailable and a base URL naming a private or local host is refused when it is saved. See [Outbound address policy](#outbound-address-policy). |

Inside the postit container `localhost` is the container itself, so a model server on the Docker host is reached at `host.docker.internal` (or the host's address), with `POSTIT__AI__ALLOW_PRIVATE_ENDPOINTS` on.

Every generation row keeps a keyed hash of its prompt: HMAC-SHA-256 over the owner and the prompt, under a key derived from the newest vault key. It marks repeats of one owner's prompt without storing the prompt, and a bare hash would let anyone reading the database guess short prompts. Adding a newer vault key (see [vault](#vault)) changes the derived key, so a prompt hashed before the rotation no longer matches the same prompt after it; nothing else reads the hash, so this is expected. The prompt text itself is stored only when the owner turns on `store_ai_prompts` in `PUT /me/preferences`, and is cleared after `POSTIT__RETENTION__AI_GENERATION_PROMPT_AFTER`.

### limits

The limits a new user starts with, copied into that user's `user_limits` row when the user is provisioned. Changing a value here does not change existing users; per-user edits arrive with the admin limits route (plan 03 D3). `0` means unlimited for all three.

| Variable | Default | Secret | Meaning |
| --- | --- | --- | --- |
| `POSTIT__LIMITS__EMAIL_DAILY_CAP` | `500` | no | Campaign emails one user may send per day; `0` means unlimited. Past it, the rest of a campaign waits for the next day and continues on its own. Test emails do not count. |
| `POSTIT__LIMITS__CONTACTS_CAP` | `10000` | no | Contacts one user may keep; `0` means unlimited. Adding a contact past it answers `409 contact_limit_exceeded`, and an import rejects the rows for new addresses (rows for existing addresses still update). |
| `POSTIT__LIMITS__STORAGE_QUOTA_BYTES` | unset | no | Per-user storage quota in bytes; `0` means unlimited, unset uses `POSTIT__MEDIA__USER_QUOTA_BYTES`. |

### recurrence

Reserved: validated at load, not yet read.

| Variable | Default | Secret | Meaning |
| --- | --- | --- | --- |
| `POSTIT__RECURRENCE__LEAD` | `10min` | no | Reserved: how far ahead of its time an occurrence is materialized. |

### inbox

Reserved: validated at load, not yet read.

| Variable | Default | Secret | Meaning |
| --- | --- | --- | --- |
| `POSTIT__INBOX__ACTIVE_INTERVAL` | `5min` | no | Reserved: polling interval for an account with recent activity. |
| `POSTIT__INBOX__IDLE_INTERVAL` | `1h` | no | Reserved: polling interval for an idle account. |

### legal

Markdown files for the public legal pages at `/legal/privacy`, `/legal/terms`, and `/legal/data-deletion`, served without sign-in by the API. Each page is enabled only when its path is set; blank or unset means that page answers `404` with `no-store` and is hidden from the web and mobile clients. The files are read, compiled, and sanitized once when the API role starts; the worker role does not read them. Editing a file takes effect after restarting the API.

The Markdown is compiled with tables and strikethrough and sanitized to a prose allowlist: headings, paragraphs, lists, tables, code, blockquotes, and safe links survive; scripts, styles, iframes, images, forms, and inline event handlers are stripped. Links receive `rel="noopener noreferrer"`, and inline `style` is limited to `text-align` on table cells. HTML comments are dropped. The page renders the localized title (negotiated from `Accept-Language`) as its only `<h1>`, so start your headings at `##`. Each file may be at most 512 KiB (524,288 bytes); a configured path that is missing, unreadable, not valid UTF-8, or larger fails API startup with the configuration key named.

In development, `development.toml` points at `docs/legal/{privacy,terms,data-deletion}.md`. The qa and production Compose files pass blank paths by default and mount `POSTIT_LEGAL_DIR` at `/srv/legal` on `postit-api` only. See [deployment.md](deployment.md#legal-pages) for publishing and checking the pages.

| Variable | Default | Secret | Meaning |
| --- | --- | --- | --- |
| `POSTIT__LEGAL__PRIVACY_PATH` | unset | no | Markdown file served as the privacy policy; blank or unset leaves the page off. |
| `POSTIT__LEGAL__TERMS_PATH` | unset | no | Markdown file served as the terms of service; blank or unset leaves the page off. |
| `POSTIT__LEGAL__DATA_DELETION_PATH` | unset | no | Markdown file served as the data-deletion instructions; blank or unset leaves the page off. |

### identity_mail

Zitadel's HTTP email provider webhook (plan 03 D0c): an internal listener that receives Zitadel's mail payloads and sends them through postit's branded mail pipeline. Enabled in development; the qa and production steps are the G1 checklist in [deployment.md](deployment.md#identity-provider), so leave it off elsewhere until then.

| Variable | Default | Secret | Meaning |
| --- | --- | --- | --- |
| `POSTIT__IDENTITY_MAIL__ENABLED` | `false` (`true` in development) | no | Whether the webhook listener runs. Requires the bind address and signing key. |
| `POSTIT__IDENTITY_MAIL__BIND` | unset (`0.0.0.0:44312` in development) | no | Socket address of the internal listener; required when enabled. |
| `POSTIT__IDENTITY_MAIL__SIGNING_KEY` | unset | yes | Key Zitadel signs each call with (`Zitadel-Signature: t=<unix>,v1=<hex>`, HMAC-SHA-256 over `{t}.{body}`); required when enabled. Generate it with `cargo xtask zitadel-bootstrap`. |
| `POSTIT__IDENTITY_MAIL__SIGNATURE_TOLERANCE` | `5m` | no | How far a signature timestamp may differ from now. From `1s` to `1h`. |
| `POSTIT__IDENTITY_MAIL__MAX_BODY_BYTES` | `65536` | no | Largest webhook body accepted, in bytes. From 1024 to 1048576. |

Zitadel never returns the signing key a second time, so the vault copy can drift from Zitadel's (a re-extracted older vault, or another developer's vault); every call then fails with 401. To force a new key in development, delete the `POSTIT__IDENTITY_MAIL__SIGNING_KEY` line from the extracted `!ref/vault/development/postit.env` and run `cargo xtask zitadel-bootstrap`: it rotates the key and writes the new one. Restart postit afterward and have the maintainer re-pack `vault.7z`. Rotating with an expiry of `0s` invalidates the old key immediately, so a running postit rejects Zitadel's calls until it restarts. The setup steps for qa and production are in [deployment.md](deployment.md#identity-provider).

### platforms

Platform developer apps are opaque `[platforms.<id>]` tables, one per platform ID (for example `tiktok`). The config crate does not know their keys; each platform's agent validates its own table. Set a value in a config file (`client_id = "..."`) or as `POSTIT__PLATFORMS__<ID>__<KEY>`, and keep secrets out of files with `POSTIT__PLATFORMS__<ID>__<KEY>_FILE`. Every value is treated as a secret: the debug output and the redacted dump show only the keys, each as `[redacted]`. Credential platforms (Telegram, Slack, Discord, Bluesky, Mastodon, email) need no table. Because the keys are open-ended, they are not listed in the reference above. One key is shared by every platform: `quota.<bucket>` (for example `POSTIT__PLATFORMS__TIKTOK__QUOTA__POSTS=20`) lowers or raises the limit of one of the agent's quota buckets per period; `0` means unlimited. A bucket the agent does not declare, or a limit that is not a whole number of zero or more, stops startup.
