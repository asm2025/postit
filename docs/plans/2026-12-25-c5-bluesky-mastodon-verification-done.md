# C5 Bluesky and Mastodon: verification

Human checks from plan `2026-12-25-c5-bluesky-mastodon` that must be done before merging.
Each entry names the item, why an agent cannot do it, and its trigger.

## Before merging

### Start the server on a fresh development database

- **Item:** Reset the development database (`./db.sh drop development`, then start the server),
  because the migration changed (`backend/crates/data/migrations/0001_InitialSchema.sql` was
  edited in place) and old uploads were not cleaned. Starting the server on the fresh database
  recreates the schema from the new migration and confirms the development stack starts.
- **Why an agent cannot do it:** resetting the database discards all development data, and the
  development stack and its vault secrets belong to the maintainer; an agent does not reset or
  start the maintainer's environment.
- **Status 2026-12-25:** the maintainer reported the development database dropped before this
  branch finished. The drop is done; starting the server on the fresh database remains.
- **Blocked 2026-12-26.** Chrome showed `ready` at `https://postit.local:44310/ready`, but the
  development account picker offered neither Bluesky nor Mastodon. Docker reported
  `postit-server` unhealthy because its health check rejected `accounts.allow_private_hosts`.
  Postgres recorded migration 1 on December 25 with a checksum different from the current
  migration under both LF and CRLF. The running instance therefore does not verify C5.
  No database reset or server restart was performed during this check.
- **Resolved 2026-12-26.** The development stack was reset at 22:06 local time, and the server,
  run natively on the new database, applied migration 1 at 22:28. Its checksum matches the
  current `0001_InitialSchema.sql`, `/ready` answers `ready`, and the `platforms` table lists
  Bluesky and Mastodon as enabled. This was checked in the database, not in the account picker.
  The `postit-server:local` image still predates C5 and was not part of this check.
- **Trigger:** before merging.
