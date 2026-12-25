# C4 Slack and Discord: verification

Human work from plan `2026-12-24-c4-slack-discord` that an agent cannot do. Each entry names why an
agent cannot do it and its trigger. When an entry is done, mark it resolved with the result; when
all are resolved, `git mv` this file to `2026-12-24-c4-slack-discord-verification-done.md`.

## Before merging

### Reset the development database

- **Item:** Run `./db.sh drop development`, then start the server so it migrates the database
  from the edited `0001_InitialSchema.sql` (it now includes `email_hash_state`, which the first
  start populates with the development `email.hash_key` check value).
- **Why an agent cannot do it:** dropping the development database destroys local data and is
  an interactive destructive step only the maintainer runs.
- **Trigger:** before merging the C4 branch.
- **Resolved** (2026-12-25): the maintainer dropped the development database and rebuilt the image.
  The server started healthy, and `email_hash_state` holds its one row.
