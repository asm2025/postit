# C4 Slack and Discord: verification deferred

Human work from plan `2026-12-24-c4-slack-discord` that waits for a later phase and blocks no merge.
Each entry names why an agent cannot do it and its trigger. When an entry is done, mark it
resolved with the result; when all are resolved, `git mv` this file to
`2026-12-24-c4-slack-discord-verification-deferred-done.md`.

## Before the next qa or production deployment

### Add `POSTIT__EMAIL__HASH_KEY` to the qa and production vaults

- **Item:** Run `./vault.sh init qa` and `./vault.sh init production` (each adds only the
  missing `POSTIT__EMAIL__HASH_KEY` and changes nothing else), then `./vault.sh pack`. Never
  change that key afterwards; the server refuses to start if it differs from the key the
  database was created with.
- **Why an agent cannot do it:** the vault archive needs the maintainer's password, and agents
  never repack the real vault.
- **Trigger:** before the next qa or production deployment.
- **Checked 2026-12-28.** Neither extracted `qa/postit.env` nor `production/postit.env` contained `POSTIT__EMAIL__HASH_KEY`. The archive was not inspected. No secrets were changed.
- **Partially completed 2026-12-28.** Ran `./vault.ps1 init qa` and `./vault.ps1 init production`. Verified that each extracted file gained one distinct 43-character email hash key and all existing settings were preserved. The maintainer still needs to repack and commit `!ref/vault.7z` before deployment. Preserve these keys when updating the archive.
- **Resolved 2026-12-28.** The maintainer repacked `!ref/vault.7z` after both keys were added.

## Before G1

### Run both live tests against real webhooks and inspect the posts

- **Item:** Set `POSTIT_LIVE_TESTS=1` with `POSTIT_DISCORD_WEBHOOK`, `POSTIT_SLACK_WEBHOOK`, and
  `POSTIT_SLACK_IMAGE_URL`; run `cargo test -p postit-agent-discord --test live -- --ignored --nocapture`
  and `cargo test -p postit-agent-slack --test live -- --ignored --nocapture`; look at every post
  in Discord and Slack. Record how Discord counts emoji, Discord's total size limit, and Slack's
  image size limit. Check that none of the Slack posts with mentions notified the channel, and
  that the URL in the Slack image post is a clickable link. Use a test channel.
- **Why an agent cannot do it:** it needs real webhook URLs and a person looking at the rendered
  posts, mentions, and notifications in both apps.
- **Trigger:** before G1.

### Check whether Slack still shows an image after it is deleted from postit

- **Item:** With a public media host (`media.public_base_url` reachable from the internet),
  publish an image to Slack, delete it in postit, and look at the Slack post a day later.
- **Why an agent cannot do it:** it needs a real public deployment and a day-long observation
  in Slack.
- **Trigger:** before G1, with a public media host.
