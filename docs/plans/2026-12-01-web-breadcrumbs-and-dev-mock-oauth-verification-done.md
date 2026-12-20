# Web breadcrumbs and the development mock OAuth provider: verification (human checks)

Checks only a person can do for `2026-12-01-web-breadcrumbs-and-dev-mock-oauth.md`. Each entry says why an
agent cannot do it and when it is due.

## 1. Pack and commit the vault with the mock OAuth client secret

- **Item:** run `./vault.sh pack` and commit `!ref/vault.7z`. The extracted
  `!ref/vault/development/postit.env` holds `POSTIT__PLATFORMS__MOCK_OAUTH__CLIENT_SECRET`, but the
  committed archive dates from 2026-11-27 and does not. `backend/config/development.toml` now names
  `[platforms.mock_oauth]`, so anyone who unpacks the committed vault and runs `cargo dev`, or the
  development image (`./compose.ps1 up -App`), gets a server that refuses to start.
- **Why an agent cannot do it:** packing needs the vault password, which is kept out of band, and the
  project rules say only the maintainer re-packs `vault.7z`.
- **Trigger:** before `feat/breadcrumbs-mock-oauth` merges. This blocks the merge.
- **Status 2026-12-01 (resolved):** the maintainer packed the vault, and the new `!ref/vault.7z` is committed
  on `feat/breadcrumbs-mock-oauth`.

## 2. Connect a Mock OAuth account on the Docker `-App` stack

- **Item:** with `./compose.ps1 up -App` (development image, built with the mock agent), sign in on
  `https://postit.local:44315`, connect an account on the Mock OAuth platform, approve it on the
  `/dev/mock-oauth/` page, and confirm the connection. Then check that sign-in still works after a few
  `./compose.ps1 restart postit-server` cycles. This proves the shared `postit.local` network alias:
  postit-server reaches Zitadel (44300, through postit-nginx-infra) and its own token route (44310,
  through postit-nginx-app) under one name. Each nginx refuses the other's port, and postit-server's
  reqwest connector tries the next address. If either call fails now and then, give each port its own
  name instead.
- **Why an agent cannot do it:** the sign-in goes through Zitadel, whose passwords are in the
  maintainer's vault and are not given to an agent. Starting the full Docker stack is also the
  maintainer's call.
- **Trigger:** with the batched D4 human checks, together with item 1 of
  `2026-11-27-d4a-workspace-accounts-verification-done.md` (the D4a end-to-end spec), which also does the
  OAuth connect. It does not block a merge: the maintainer merged `feat/breadcrumbs-mock-oauth` into
  `stage` on 2026-12-01 with this check still open.
- **Resolved 2026-12-20:** on the Docker `-App` stack, after four rebuild-and-restart cycles of
  postit-server, every sign-in of the spec runs worked (dozens, through Zitadel on 44300), and `d4a.spec.ts`
  connected a Mock OAuth account through `/dev/mock-oauth/` (postit-server reaching its own token route on
  44310) and passed. No call failed now and then.
