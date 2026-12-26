# C5 Bluesky and Mastodon: verification deferred

Human work from plan `2026-12-25-c5-bluesky-mastodon` that waits for a later phase and blocks no
merge. Each entry names the item, why an agent cannot do it, and its trigger. When an entry is
done, mark it resolved with the result; when all are resolved, `git mv` this file to
`2026-12-25-c5-bluesky-mastodon-verification-deferred-done.md`.

## Before G1

### Run both live tests against real accounts and inspect the posts

- **Item:** Set `POSTIT_LIVE_TESTS=1` with `POSTIT_BLUESKY_HANDLE`,
  `POSTIT_BLUESKY_APP_PASSWORD`, `POSTIT_MASTODON_SERVER`, and `POSTIT_MASTODON_TOKEN`; run
  `cargo test -p postit-agent-bluesky --test live -- --ignored --nocapture` and
  `cargo test -p postit-agent-mastodon --test live -- --ignored --nocapture`; and look at every
  post in both accounts. Look at the large photo (sent as a smaller copy), the video, the
  Bluesky link card (title, description, and picture), and whether the GIF under 2 MB moves
  (animates) on Bluesky. Confirm the same-key post appears only once on each platform and that
  the Mastodon content-warning post hides its text behind the warning. Use test accounts.
- **Why an agent cannot do it:** it needs real Bluesky and Mastodon accounts and credentials
  and a person looking at the rendered posts, the link card, and the moving GIF in the apps.
- **Trigger:** before G1.

### Download the photo and video from each platform and check for location data

- **Item:** After the live tests, download the large photo and the video from each platform's
  post and inspect the downloaded files for location and hidden data (EXIF GPS and maker data
  in the images; location, data tracks, and other metadata in the videos, for example with
  `exiftool` and `ffprobe`). Confirm no location data remains in what the platforms serve.
- **Why an agent cannot do it:** it needs the files the real platforms actually serve and a
  person with inspection tools to check them.
- **Trigger:** before G1, together with the live tests.

### Run the Mastodon live test on a server older than 4.6, if one is at hand

- **Item:** If an account on a Mastodon server older than 4.6.0 is at hand, run
  `cargo test -p postit-agent-mastodon --test live -- --ignored --nocapture` against it, with
  `POSTIT_MASTODON_SERVER` pointing at that server. Check that the same key sent twice in a row
  still makes one post. Servers older than 4.6 answer a repeat sent while the first request is
  still running without its idempotency lock, which is why the agent waits 10 minutes before
  treating a lost answer as absent; record whether the older server behaved as expected.
- **Why an agent cannot do it:** it needs an access token on a real server older than 4.6.0,
  which no agent has, and the check is optional when no such server is available.
- **Trigger:** before G1, if a suitable server is at hand; otherwise record that none was
  available and this blocks no merge.

### Probe a Telegram caption of 1,024 emoji with the real bot

- **Item:** With a real Telegram bot, send a photo or video message with a caption of 1,024
  emoji (2,048 UTF-16 units). Record whether Telegram accepts it. If it does, Telegram counts
  caption characters as code points: change the three caption formats in
  `backend/crates/agents/telegram/src/descriptor.rs` to `code_points` (a one-line change),
  mark the C3 deferred entry "Telegram counts characters, not UTF-16 units" resolved, and
  update its probe note. If Telegram refuses it, captions keep `utf16_units` and the deferred
  entry records the result. The result decides the caption's measure.
- **Why an agent cannot do it:** it needs a real Telegram bot and channel, which only a person
  holds, and the probe posts a real message; the 2026-11-19 text probe was done the same way.
- **Trigger:** before G1; the result decides the caption measure and closes the remaining part
  of the C3 deferred entry.
