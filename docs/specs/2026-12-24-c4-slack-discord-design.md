# C4 Slack and Discord agents, with the two campaign fixes: design

Date: 2026-12-24. Source: `docs/contracts/03. publishing roadmap.md`, phase C4, and entries 1 and 2 of
`docs/plans/2026-12-24-contracts-review-deferred.md`. Decisions marked **(user)** were made by the user on
2026-12-24. Decisions marked **(call)** are the designer's; the user reviewed the main ones in the conversation
and agreed.

## Intent

C4 takes postit from two real platforms to four, for people who already talk to their audience in a Slack or
Discord channel. Both connect by pasting one URL and need no platform review.

The two fixes ship with it because they block the first deployment (G1):

- An admin who turns live publishing off, or disables a user, expects sending to stop. A running email campaign
  ignores both today.
- `email.signing_key` both signs links and keys the stored address hashes. Changing it would mail people who
  opted out. The two jobs need two keys before real contacts exist.

## Goals

- A post reaches a Slack channel and a Discord channel through the engine, and `429` answers are honored.
- `postit-agent-discord` and `postit-agent-slack` pass the conformance suite with `deduplicates: false`.
- Both are registered by default-on Cargo features, `discord` and `slack`.
- A campaign claims no batch while it is blocked, and resumes by itself without mailing anyone twice.
- `email.hash_key` keys every address hash, and the server refuses to start when it changes.
- Contracts review entries 1 and 2 are marked resolved, and the "not built yet" notes leave the contracts.

## Non-goals

- Slack bot mode (OAuth, `files.uploadV2`, thread replies), GovSlack, and Workflow Builder trigger URLs.
- Discord bots, threads, forum channels, polls, and custom embeds.
- Inbox, comments, metrics, and native scheduling for either platform.
- A "paused" label in the clients for a blocked campaign. The delivery stays `processing`, as it does today for
  an account that needs a reconnect.
- A tool that moves a database to another `email.hash_key`.
- Mobile screens (D6).

## Anti-goals

- A webhook URL in a log, span, error, `Debug` output, receipt, or API response. The URL is the credential.
- A blind retry of a send whose outcome is unknown.
- A post landing in a channel other than the one the user connected, where the platform lets postit notice.
- A post that pings a whole channel because its text or alt text happened to hold `@everyone`, `@here`, or
  `<!channel>`.
- Anything posted to a channel by connecting or checking an account.

## Constraints

- Agent crates depend on `postit-core`, `postit-http`, and `postit-agent-kit` only.
- Adding a platform is a new crate, a feature, and a registration line.
- One migration: schema changes edit `backend/crates/data/migrations/0001_InitialSchema.sql`, so development
  databases are reset.
- Agents never pack the real vault. The maintainer fills in qa and production and re-packs it.
- The web client names no platform; forms, options, and guides come from the descriptor.

## Approaches

**Identity of a Slack account.** A Slack webhook URL names a workspace and a webhook but not a channel, and Slack
revokes URLs it finds leaked, so replacing one is the normal way to recover.

| Approach | Trade-off |
|---|---|
| **A. Workspace ID plus the channel name the user types (user)** | A new webhook under the same name returns to the same account, with its scheduled posts. A typo creates a second account, or takes over the account whose name was typed. |
| B. The webhook's own ID | Typos do not matter, but every replacement is a new account, and scheduled posts must be re-targeted. |

**Code layout.** Two crates, as the contract requires. One shared "webhook" crate was not chosen: the two platforms
share only the idea of a secret URL. Their verification, errors, media, and receipts all differ, and the common
request code is already in `postit-http` and `postit-agent-kit`.

## Fix 1: a blocked campaign stops

`run_batch` (`backend/crates/publishing/src/direct.rs`) runs the same checks as `publish_delivery` before it binds a
sender or claims rows.

- It reuses `worker::pre_send_checks`, and so `checks::park_reason`. There is no second list of checks. The order is
  owner, account, platform compiled in, platform enabled, live switch.
- Any park reason means **wait**: nothing is claimed, no cap unit is spent, no batch is queued, and the delivery
  stays `processing` with its rows `queued`. It does not park.
- An account that no longer exists still waits, as today. `pre_send_checks` turns that into an error, so the batch
  has to handle it.
- A batch already handed to the mail server finishes. A switch turned off between the check and the claim lets that
  one batch out **(call)**: closing the gap would hold a database lock across the send.

`Sweep::orphaned_direct` (`backend/crates/data/src/publishing/sweep.rs`) lists a delivery only when all of these hold,
with the same predicates as `Sweep::unpark`: the owner is `active`, the account is `active`, the platform is among
the compiled platforms and enabled, and `publishing.live` is on. It takes the compiled platforms as a new argument.
Once the cause clears, the next sweep queues the batch. `park_grace` does not apply, so a campaign resumes however
long it waited.

Tests: the switch turned off between two batches; the owner disabled between two batches; the platform disabled; a
campaign waiting for tomorrow's cap while the switch is off; each resumes with every recipient mailed exactly once;
no cap unit spent while blocked; the sweep lists nothing while blocked and one batch afterwards.

## Fix 2: `email.hash_key`

- **Setting:** `email.hash_key` (`POSTIT__EMAIL__HASH_KEY`), a redacted secret. At least 32 bytes, required outside
  development, and different from `media.signing_key`, `email.signing_key`, and `audit.pseudonym_key`.
  `development.toml` ships `insecure-dev-only-email-hash-key-01`, which joins `DEVELOPMENT_KEYS`. `hash_key` joins
  `SECRET_KEYS` in `backend/crates/config/src/error.rs`, so a type error never quotes it.
- **Use:** every address hash uses it: the contact service, the contact import, and the hash inside the unsubscribe
  token. `EmailLinks` holds two keys, one that signs and one that hashes. `ContactsDeps.signing_key` is renamed
  `hash_key`. `email.signing_key` signs links only and may be rotated, at the cost of links already sent.
- **Guard:** a one-row table `email_hash_state` holds `key_check`, the HMAC-SHA256 of the fixed text
  `postit-email-hash-check-v1` under the key. It can never equal an address hash, because the text is not an address.
  At startup, in every role, right after the vault check and under its own advisory lock, the server stores the value
  if the table is empty and compares it otherwise. A mismatch refuses to start, naming `email.hash_key`, never its
  value, and says to restore the old key.
- **Scripts:** `vault init` creates the key for qa and production, and `doctor` requires it there with the 32-character
  minimum, in both halves, with their tests. The development default stays in `development.toml`, like the other two.
- **Other places:** `deploy/env/*.env.example`, `docker/ci/docker-compose.smoke.yml`, the compose file comments, the
  test configurations in `backend/crates/server/tests`, `docs/configuration.md`, `docs/deployment.md` (first boot,
  backup list, and the warning, which moves from the signing key to the hash key), and contracts 01 and 03.

Tests: a link made after `email.signing_key` changed still suppresses the existing contact; a suppressed address
imported again after that change stays `unsubscribed`; a changed `email.hash_key` refuses to start; two servers
starting together agree; the configuration rules above.

## Phase-start findings

Read from docs.discord.com and docs.slack.dev on 2026-12-24. Read them again if the phase slips.

**Discord**
- `GET /webhooks/{id}/{token}` needs no login and returns `type`, `name`, `channel_id`, and `guild_id`.
- `POST` with `wait=true` returns the message. Without `wait`, a message that was not saved reports no error.
- 2,000 characters; how they are counted is not documented. At most 10 attachments. Files are limited to 20 MiB each
  by default. A 25 MiB request limit is documented for the bot route only.
- Alt text is `attachments[].description`, at most 1,024 characters.
- By default every mention in a user-created webhook's message is live, `@everyone` included.
- `429` carries `Retry-After` and `retry_after`. A webhook that answers `404` must not be called again.
- No route lists a webhook's messages, and webhook sends have no documented dedupe key.
- Clients must send a `DiscordBot (<url>, <version>)` user agent.

**Slack**
- Success is `200` with the body `ok`. No message ID is returned, and a message cannot be read or deleted.
- Errors are short plain-text bodies. `no_text` means the payload had no text. `no_service`, `no_active_hooks`,
  `invalid_token`, `no_service_id`, `no_team`, and `team_disabled` mean the webhook is dead.
- One message per second, with short bursts allowed; `429` carries `Retry-After`.
- `text` works best up to 4,000 characters. A section block takes 3,000, and a message takes 50 blocks.
- An image block takes a public URL of at most 3,000 characters, needs alt text (at most 2,000), and accepts PNG,
  JPEG, and GIF. Whether Slack keeps a copy, and the largest file, are not documented.
- `&`, `<`, and `>` must be escaped. Links in top-level text become clickable by themselves.
- A `mrkdwn` text object has `verbatim`, `false` by default: URLs and channel names become links, and "certain mentions"
  are parsed; the documented example turns a plain `@here` into `<!here>`. `true` leaves plain text alone. Top-level
  `text` parses names only with `link_names`.

## Discord agent

Crate `backend/crates/agents/discord`, platform ID `discord`, broadcast, no capabilities.

**Connecting.** One secret field, `webhook_url`.
- Accepted: `https` on `discord.com`, `discordapp.com`, or their `canary.` and `ptb.` hosts, with the path
  `/api/webhooks/{id}/{token}` or `/api/v{n}/webhooks/{id}/{token}`. Surrounding spaces, a trailing slash, and a query
  are dropped. The ID is digits; the token is letters, digits, `_`, and `-`.
- The agent takes only the ID and token from the URL and builds its own address, so a pasted host is never called.
- `GET` checks the webhook without posting. Only type 1 (incoming) is accepted. `401` and `404` name the
  `webhook_url` field as wrong.
- The account's remote ID is the **channel ID**, so a new webhook for the same channel returns to the same account. The
  display name is the webhook's name. The guide says to name the webhook after its channel. No avatar.

**Formats** (UTF-16 units, link and tags included in the text **(call)**: this never counts fewer than Discord can):

| Format | Text | Media |
|---|---|---|
| Text | 2,000, required | none |
| Image | 2,000, optional | 1 JPEG, PNG, WebP, or GIF |
| Video | 2,000, optional | 1 MP4 or MOV |
| Carousel | 2,000, optional | 2 to 10 of any of these |

Each file is at most 20 MiB (20,971,520 bytes), and all files of a post together at most 24 MiB (25,165,824 bytes)
**(call)**, which leaves room for the form inside the 25 MiB documented for the bot route. A live probe may raise the
total. Alt text over 1,024 characters is a violation.

**Options:** `silent` (`SUPPRESS_NOTIFICATIONS`) and `no_link_preview` (`SUPPRESS_EMBEDS`), both off by default.

**Publishing.**
1. A dry run plans the steps and calls nothing.
2. `GET` the webhook. If its channel is not the account's, the answer is `AccountUnreachable`: someone moved the webhook,
   and the post must not go to the wrong channel. The same call gives the guild ID for the receipt's link.
3. `POST ?wait=true`, once, as JSON, or as multipart with `payload_json` and `files[n]` when there is media. Files are
   streamed, all opened before anything is sent, with generated names. `allowed_mentions` is always `{"parse": []}`.
4. The receipt holds the message ID and `https://discord.com/channels/{guild}/{channel}/{message}`. This link form is
   not documented; without a guild ID the receipt has no link.

The roadmap's "embeds for links" is dropped: Discord makes link previews itself.

**Errors.**

| Answer | Becomes |
|---|---|
| `401`; `404`; code `10015` or `50027` | `Authentication` (the account needs a reconnect) |
| `429` | `RateLimited` with the wait from the body, else the header |
| `413`; code `40005` or `50045` | permanent, "a file is too large for this server" |
| code `220001` | permanent, "this webhook belongs to a forum channel, which postit cannot post to" |
| code `200000` or `240000` | permanent, "the server's rules blocked this post" |
| other `400` and `403` | permanent, with Discord's redacted message |
| `5xx`, a timeout, or an unreadable answer after the send | `OutcomeUnknown` |
| no connection was made | `Transport`, retried |

## Slack agent

Crate `backend/crates/agents/slack`, platform ID `slack`, broadcast, no capabilities.

**Connecting.** `webhook_url` (secret) and `channel` (plain, required).
- Accepted: `https://hooks.slack.com/services/T…/B…/…`. Workflow Builder and GovSlack URLs name `webhook_url` as wrong.
  As with Discord, the agent rebuilds the address from the parsed parts.
- `channel`: a leading `#` is dropped, the rest is trimmed and lowercased; 1 to 80 characters, with no spaces, commas,
  or periods. Letters of every script are allowed.
- The check posts `{}`. A live webhook answers `no_text` (or `invalid_payload`), and nothing is posted. Anything that
  means a dead webhook names `webhook_url` as wrong. This leans on Slack's documented error, so the live test covers it.
- The account's remote ID is `{workspace ID}/{channel}` **(user)**. The display name is `#channel`. The form says:
  "When you replace a webhook, type the same channel name to keep your scheduled posts. Type the channel this webhook
  posts to: postit cannot check it, and a wrong name sends posts to the wrong channel."
- **What a wrong name does.** Slack never says which channel a webhook posts to, so postit cannot notice any of these.
  A name that is not connected yet creates a second account. The name of a channel the user already connected moves
  that account to the new webhook, and its scheduled posts go to the new webhook's channel. Because a remote account
  belongs to one owner in a deployment, a wrong name can also stop another user from connecting the real channel, until
  the account is disconnected.

**Formats** (UTF-16 units, link and tags included):

| Format | Text | Media |
|---|---|---|
| Text | 4,000, required | none |
| Image | 3,000, optional | 1 JPEG, PNG, or GIF |
| Carousel | 3,000, optional | 2 to 10 of the same |

The agent also measures the text as it is sent, after escaping and, in a section, with the brackets around links, and
reports a violation over the same limit, because `&` becomes five characters. Its suggested length leaves room for what
sending adds. Alt text that stands in for missing text is measured escaped too, against 4,000, as an alt-text violation.
Images are at most 10 MB **(call)**, since Slack documents no limit; the live test probes it.

**Text.** `&`, `<`, and `>` are escaped, so text can never become `<!channel>` or a user mention. Slack's own marks, such
as `*bold*`, work as typed.

Escaping is not enough in a section block: by default Slack also turns a plain `@here` there into a live mention, and a
channel name into a link. So every section is sent with `verbatim: true`. That also stops Slack from making links of
bare URLs, so the agent wraps each one as `<url>` itself (leaving URLs inside backtick code spans or fenced code blocks
unwrapped, keeping balanced brackets such as `Rust_(film)` inside the link, and leaving trailing sentence punctuation,
mrkdwn formatting delimiters `*`/`_`/`~`, and unmatched closing brackets outside). Top-level `text` does this only when
the request asks with `link_names` or `parse`, which the agent never sends.

**Images.** A post with images sends a section block (when there is text) and one image block per image, with `text` as the
notification fallback: the post's text, else the first alt text, else "Image". `text` is always escaped, alt text
included; an image block's own `alt_text` is plain text and is not. An image without alt text gets "Image". Alt
text over 2,000 characters is a violation.

Slack downloads each image from a signed `MediaHost` URL valid for 365 days **(call)**, the same as campaign images. The
image is not held against deletion: when the user deletes it from postit, Slack may stop showing it. When the media
address is not `https`, or its host is an IP literal, has no dot, or ends in `.local`, `.localhost`, or `.internal`,
validation reports a violation saying that Slack cannot reach this server's media. Text posts are unaffected. So images
to Slack do not work on `postit.local` without the development tunnel.

**Options:** `no_link_preview`, off by default. `unfurl_links` and `unfurl_media` are always sent explicitly, because
Slack's documentation contradicts itself on the default.

**Publishing.** One `POST` of JSON. The receipt has no ID and no link, because Slack returns neither.

**Errors.**

| Answer | Becomes |
|---|---|
| `no_service`, `no_active_hooks`, `invalid_token`, `no_service_id`, `no_team`, `team_disabled`; another `404` | `Authentication` |
| `channel_not_found`, `channel_is_archived` | `AccountUnreachable` |
| `action_prohibited`, `posting_to_general_channel_denied`, `posting_to_channel_denied` | permanent, "the workspace does not let this webhook post here" |
| `429` | `RateLimited` with `Retry-After` |
| other `4xx` | permanent, with Slack's redacted code |
| `5xx`, a timeout, or a `200` whose body is not `ok` | `OutcomeUnknown` |
| no connection was made | `Transport`, retried |

## Shared rules for both agents

- Every call goes through `send_with_retry` with `Sensitivity::Opaque`. A send is one attempt and non-idempotent; reads
  and Slack's `{}` check may repeat.
- `reconcile` answers `Unsupported`, so an unclear send parks as `outcome_unresolvable` for the user to settle.
- A worker that outlives its lease may still hear that the post went out. That late success publishes the delivery while
  it is `outcome_unknown` or parked as `outcome_unresolvable`, with or without a post ID. Today the engine drops it when
  it has no ID or comes after the park, and the user might send the post again. A delivery the user has already settled,
  retried, or canceled is left alone.
- The API base address is part of each agent's config struct, set only by tests, as for Telegram. The Discord config
  also holds `server.public_url` for the user agent, `DiscordBot (<public URL>, <version>)` **(call)**.
- Every text is a `postit_agent_kit::message` keyed `discord.…` or `slack.…`. Each descriptor has a guide for creating,
  replacing, and removing the webhook, and an icon drawn for postit, not the platform's logo.
- Opt-in live tests (`POSTIT_LIVE_TESTS=1`) read `POSTIT_DISCORD_WEBHOOK`, `POSTIT_SLACK_WEBHOOK`, and
  `POSTIT_SLACK_IMAGE_URL`, a public image that takes the place of a media host.

Tests for each agent: conformance; the credentials table; the error table; publishing through the engine against
wiremock with real stored media; a revoked webhook parking its scheduled post, and a replacement webhook resuming it on
the same account; a lost answer parking without a second send; and no webhook URL in any captured log or error.

## Left to the person

Written to `docs/plans/2026-12-24-c4-slack-discord-verification.md`, before merging:

- Reset the development database.

Written to `docs/plans/2026-12-24-c4-slack-discord-verification-deferred.md`, before a later deployment:

- Run `./vault.sh init qa` and `./vault.sh init production`, which add `POSTIT__EMAIL__HASH_KEY` and change nothing that
  exists, then `./vault.sh pack`.
- Run the live tests with a real Discord webhook and a real Slack webhook, and look at the posts.
- See whether Slack still shows an image after it is deleted from postit.

## Left to the builder

Module layout inside each crate (Telegram's is the model), test helpers, the exact wording of guides and help texts, and
the icon drawings.

## Order

Fix 1, fix 2, the late success, Discord, Slack, then documentation. The fixes stand alone. Discord goes first because its webhook can be
checked and its answers read, which proves the webhook pattern before Slack's thinner API.
