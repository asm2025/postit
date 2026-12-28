# C3 Telegram agent: deferred items

Work an agent can do, left for the phase that needs it. Each entry names the issue, why it is not in C3, and the trigger that picks it up.

## Telegram inbox and comments

- **Issue:** `InboxReader` and `Commenter` for Telegram. Comments on a channel post arrive in the linked discussion group (`ChatFullInfo.linked_chat_id`); the bot must be in that group, as an admin or with privacy mode off. Reading them means `getUpdates` with a confirming `offset`, and the update queue belongs to the bot, so to the grant, while `InboxReader::fetch_since` takes one account and one cursor. Fetching for one channel would consume another's updates, and confirming would erase the `my_chat_member` updates that discovery peeks at.
- **Why not now:** nothing can test a per-grant reader until the inbox exists, and the contract should not change without a user.
- **Trigger:** phase E2. It adds a per-grant update reader that routes one bot's updates to accounts, a confirming `offset`, a poll at least every 24 hours (Telegram keeps updates that long), and keeps discovery's peek working once updates are confirmed.

## Telegram account metric

- **Issue:** `MetricsReader` for Telegram. The Bot API has no per-post view count; `getChatMemberCount` gives the subscriber count, so an account metric is possible and a per-post one is not.
- **Why not now:** the metric tables and jobs belong to E3.
- **Trigger:** phase E3. Report the subscriber count as the account metric and no post views.

## The connection guide

**Web half resolved in D4a (Tasks 1 and 13):** `AgentDescriptor.guide` carries the steps and link, and the credentials form shows them. **Mobile half resolved in D6a Task 11:** `connect_credentials_screen.dart` renders `AgentDescriptor.guide` steps and external link ahead of the credentials `SchemaForm`; `connect_credentials_test.dart` covers them.

- **Issue:** the connection guide for the clients: create a dedicated bot in BotFather, add it as a channel admin with "Post messages", add a private channel by its numeric ID (an invite link cannot be used), and revoke the token from BotFather to disconnect (`revoke` stays `Unsupported`, since `logOut` would disable the bot for 10 minutes). It must also say to name the chats again when replacing a revoked token: discovery only sees updates from the last 24 hours, so a new token with no chats named finds nothing and the old accounts stay parked. The `chats` help text already says so in English.
- **Why not now:** the clients that show the guide do not exist yet; the `telegram.*` keys ship with English text.
- **Trigger:** phase D4 (web), then D6 (mobile).

## The stored chat ID after a group upgrade

- **Issue:** a group upgraded to a supergroup gets a new chat ID, and the contract has no way to update `remote_account_id`. The agent follows `migrate_to_chat_id` inside each call, so publishing and checks keep working, at the cost of one refused request per post and per check.
- **Why not now:** nothing needs the current ID until the inbox does.
- **Trigger:** phase E2, if its update reader needs the current ID: add a `remote_account_id` update path then.

## Telegram counts characters, not UTF-16 units

**Text half resolved in C5 (Task 4):** `TextMeasure::CodePoints` exists (wire value `code_points`) and Telegram's text format (4,096) uses it, with the tests `text_of_4096_emoji_is_accepted` and `text_of_4097_emoji_is_refused`. Captions (1,024) keep `Utf16Units` until a person runs the caption probe in `docs/plans/2026-12-25-c5-bluesky-mastodon-verification-deferred.md`; when it confirms code points, switching the three caption formats is a one-line change in `agents/telegram/src/descriptor.rs`.

- **Issue:** the live check on 2026-11-19 (public and private channel) showed Telegram accepts a text of 4,096 emoji (8,192 UTF-16 units) and refuses 4,097 with `message is too long`. So its limit counts characters (code points); the caption limit was not probed, so captions still use `Utf16Units` and stop an emoji-heavy caption at half the likely length.
- **Why not now:** only the caption probe needs a real bot; until its result is known, captions stay conservative, which is an early stop on a rare caption, never a platform refusal.
- **Trigger:** the result of the caption probe. Probe a caption of 1,024 emoji with `live.rs` first, since the caption limit was not measured.
- **D4b checked this (2026-11-28):** the composer's counter uses the descriptor's `utf16_units`, so an emoji-heavy Telegram text shows "too long" at 2,048 emoji, the same point the server stops; no user has reported it, so the trigger did not fire and the entry stays open. Since C5, the text format uses `code_points`, so only captions still wait on the probe.

## An album over Telegram's request size limit

- **Resolved (2026-11-19):** the live probe put the limit between 48 and 72 MB (two 24 MB videos accepted; two 49 MB and three 24 MB refused with `413`). `compose::violations` now refuses an album whose files add up to more than 50,000,000 bytes (`ALBUM_MAX_BYTES`), with the violation `telegram.album_too_large` and a test.
