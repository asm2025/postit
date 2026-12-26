# C5 Bluesky and Mastodon agents: design

Date: 2026-12-25. Source: `docs/contracts/03. publishing roadmap.md`, phase C5; the entry "Telegram counts characters,
not UTF-16 units" of `docs/plans/2026-11-01-c3-telegram-agent-deferred.md`; the entry "`Status.retry_after` on
non-429/503 4xx" of `docs/deferred.md` (B1); and entry 3 of `docs/plans/2026-12-24-contracts-review-deferred.md`. Terms
are defined in `CONTEXT.md`. Decisions marked **(user)** were proposed to the user and approved on
2026-12-25. Decisions marked **(call)** are the designer's.

## Intent

C5 adds the last two platforms of release R1. Both are open networks that need no platform review: the user pastes a
Bluesky app password or a Mastodon access token and publishes through the existing engine.

They are also the first platforms that break three assumptions postit makes today:

- A limit belongs to a platform. Each Mastodon server sets its own.
- A file that is too large is the user's problem. Bluesky takes images up to 2 MB, and most phone photos are larger.
- The platform makes the link preview. Bluesky shows only the card the client sends.

## Goals

- Text, images, video, and links reach a Bluesky account and a Mastodon account through the engine.
- A lost answer never causes a second post on either platform, and is settled without the user where the platform lets
  postit find out.
- The composer, the AI drafter, and the publish check use the limits of the user's own Mastodon server.
- A photo over the limit is sent as a smaller copy, and never without the user's agreement.
- No file leaves for any platform with its location or camera data, because the library does not store them.
- A post stopped only by a platform's daily limit goes out by itself when the limit resets, up to 24 hours late.
- When a platform refuses a credential or a post, the user reads why, in words the agent wrote.
- Both agents pass the conformance suite, are default-on Cargo features (`bluesky`, `mastodon`), and refuse private
  hosts unless the deployment allows them.
- Telegram message text is counted the way Telegram counts it.

## Non-goals

- Inbox (E2), metrics (E3), OAuth for either platform, replies, threads, quotes, polls, and native scheduling.
- Bluesky content labels, reply controls, post languages, captions, and galleries of more than 4 images.
- Shortening long links in Bluesky text. A link counts in full against the 300 characters.
- Mastodon's `direct` visibility and post language.
- Shrinking video, cropping, trimming, and a shrunk copy saved in the media library (E4).
- Keeping a creator name, a copyright note, or an "AI-generated" mark inside a file. Disclosure of AI content is the
  post's own setting.
- Showing the user a platform's own error text. postit stores and shows only text an agent wrote.
- Other servers that speak part of Mastodon's API. They may work; nothing is promised or tested.
- Mobile screens (D6). The generated Dart client follows the API.

## Anti-goals

- A second post after a timeout.
- An app password, access token, session token, or service token in a log, error, `Debug` output, or API response.
- A request to a private address because a user typed a host, or because a web page named one.
- A stored file that changes after its upload is complete.
- A file in the library that still carries hidden data, or an upload accepted without cleaning it.
- A post that is held back because its link preview could not be made.

## Constraints

- Agent crates depend on `postit-core`, `postit-http`, and `postit-agent-kit` only.
- Adding a platform is a new crate, a feature, and a registration line.
- One migration: schema changes edit `backend/crates/data/migrations/0001_InitialSchema.sql`, so development databases
  are reset.
- The web client names no platform. Forms, options, guides, and limits come from the API.
- `web/src/components/kit/textMeasure.ts` is an exact port of the core measures and shares their test vectors.

## Approaches

**Overall scope.**

| Approach | Trade-off |
|---|---|
| **A. Solve the shared problems in C5 (user)** | Larger than C4 and touches the web client, but everyday posts work. |
| B. Agents only: a fixed 500 limit, large photos refused, no cards | Small, but phone photos fail, users of servers with higher limits are blocked, and Bluesky links look bare. |

**Limits per account.**

| Approach | Trade-off |
|---|---|
| **A. Save the account's own list of formats beside the account (call)** | One value replaces the descriptor's `formats` everywhere, so every consumer follows. It is as old as the last check. |
| B. Save only a maximum length | Smaller, but file sizes, file types, and image counts also differ per server. |
| C. Ask the server on every check | Always fresh, but the composer's counter would need a request, and a slow server would slow every check. |

**Hidden data in files** (`docs/adr/0001-clean-media-at-upload.md`).

| Approach | Trade-off |
|---|---|
| **A. Clean every file once, at upload (user)** | One place covers every agent, and also the signed links that Slack and email hand out. The exact uploaded file is not kept. |
| B. Clean when sending, in each agent | Keeps the uploaded file, but every agent must do it, and a signed link still serves the stored file. |
| C. Clean images for Bluesky and Mastodon only | Smallest, but video, GIF, and five agents stay open until E4. |

**Smaller copies.**

| Approach | Trade-off |
|---|---|
| **A. Make the copy while publishing and discard it (call)** | No rows, quota, or cleanup. A retry makes it again, which takes about a second. |
| B. Store a derived asset | Reusable, but needs jobs, quota rules, and deletion rules that belong to E4. |

## Shared part 1: limits per account

- `AccountInfo` and `DiscoveredAccount` gain `formats: Option<Vec<FormatSpec>>`. `None` means the descriptor's formats
  apply, which stays true for every other agent.
- `connected_accounts` gains a nullable `formats JSONB` column. Connecting, reconnecting, the CSV import, and every
  successful `AccountService::check` write it, `None` included. The preflight already checks an account within the hour
  before a scheduled post, so scheduled posts see fresh limits.
- A list that breaks the rules a descriptor's formats must meet is not saved: the check logs a warning and keeps the
  old value.
- A stored list that can no longer be read (its shape changed in an upgrade) counts as `None`, with a warning, until the
  next check writes it again. It never makes the account unusable.
- `BoundClient.descriptor` becomes the effective descriptor: the agent's, with the account's formats in place of its own
  when there are any. The engine, the publish check, and the email routes follow without other changes.
- The agent gets the same formats. A client is bound to a grant, not to an account, so it cannot hold them:
  `AgentClient::validate` gains a `formats: &[FormatSpec]` parameter and `PublishRequest` a `formats` field, both filled
  from `BoundClient.descriptor`. Every agent's signature changes; only Mastodon reads the values in C5, for the length
  of the content warning and for the limits an image is shrunk to.
- The drafter uses the same effective descriptor for its prompt and its own check. One function in core builds it.
- `AccountDto` gains `formats`, null when the descriptor's apply. `useTargetInfo` prefers it.
- `SharedCounters` groups by limit and lists platform names. When two accounts of one platform have different limits, it
  lists the account names instead.
- A post published at once right after a server lowered its limit is refused by the server, and nothing is posted
  **(call)**. The delivery shows the agent's message for a refused post (shared part 8). A server that raised its limit
  takes effect at the next check.

## Shared part 2: two new measures

`TextMeasure` gains two variants. Both are wire values, so `backend/openapi.json`, the web and mobile clients, the web
port with its vectors, and the drafter's wording follow.

- `code_points`: Unicode code points. Drafter wording: "characters (an emoji can count as several)".
- `mastodon_weighted`: grapheme clusters, after two replacements. An `http://` or `https://` URL counts 23, and
  `@user@domain` counts as `@user`. A bare domain is plain text. Drafter wording: "characters (a link counts 23)".
  - Mastodon finds URLs with a large grammar that postit does not copy, and version 5.0 replaced it with another. A link
    counts 23 only when both grammars surely agree on it. When it is unclear where a URL ends or whether it is one, the
    measure takes the larger of the two counts, so it never says a text fits when the server refuses it. Profile links
    such as `https://medium.com/@name/post` are clear and count 23.

**Telegram.** `TextMeasure::Utf16Units` becomes `CodePoints` for message text (4,096), which the live check of 2026-11-19
proved. Captions (1,024) keep `Utf16Units` until a person runs the probe with a real bot. The deferred entry is marked
half resolved: its remaining part is a one-line change once the probe's result is known.

## Shared part 3: files cleaned at upload

**What is removed (user).** Every upload is cleaned before it becomes `ready`: location, camera data, names, comments,
dates, and anything else that is not needed to show or play the file. The color profile and the rotation stay, because
without them the picture looks wrong. The rule is a list of what is kept, not of what is removed, so a kind of metadata
nobody thought of is removed too:

- **JPEG, PNG, and WebP:** the picture data, animation included, the color information, and the rotation alone. Data after
  the end of a JPEG goes too: phones put a short video there, with its own location. `img-parts` is the candidate library.
- **GIF:** the frames and the loop count. `img-parts` does not cover GIF, so it needs its own small step.
- **MP4 and MOV:** the video and audio tracks, copied without encoding them again, and the rotation. Data tracks (cameras
  store the route in them), subtitles, chapters, and cover pictures go. `ffmpeg` does this, as it already does for video
  thumbnails. A sample MOV with a GPS position and a rotation lost the first and kept the second on 2026-12-25.

**How.**

- `MediaService::finish` cleans the file after its type is recognized and before anything else reads it. Size, SHA-256,
  dimensions, duration, and thumbnail are those of the cleaned file.
- The cleaned file is written under a new storage key. The one write that makes the asset `ready` also points it at that
  key, so a ready asset never names an uncleaned file, and nothing is renamed. A completion that failed for a passing
  reason leaves the uploaded file as it was and can be asked for again. Afterwards the uploaded file is deleted, and
  `media_gc` removes one left behind, because no asset names it.
- A video needs its own size again on disk until then. Cleaning shares `media.complete_timeout` (10 minutes) with probing.
- `width` and `height` are stored as the file is displayed, after rotation **(call)**. Today they are the raw values, so a
  portrait phone photo counts as landscape.
- The upload screen says: "postit removes location, camera, and other hidden data from files you upload."

**A file that cannot be cleaned is refused (user)** with `422 media_not_cleanable`: "postit could not remove the location
data from this file. Export it again and upload the new copy." When `ffmpeg` is missing the user cannot help, so the
answer to a video is `503 video_uploads_unavailable`, "This server cannot accept videos. Tell the person who runs it."
**(call)**, and the server logs a warning when it starts. `GET /admin/doctor`, a later phase, already lists `ffmpeg` among
its checks. The production image has `ffmpeg`; a native run must
install it. Cleaning does not depend on the `ffprobe` feature.

Files uploaded before this change are not cleaned again. Only development databases exist, and C5 resets them.

## Shared part 4: smaller copies

**Rules.** `MediaRules` gains `max_pixels: Option<u64>` and `shrink_images: bool` (absent means `false`). `MediaAsset` and
`media_assets` gain `animated`, set when a file is uploaded: always for GIF, and for WebP and PNG when the file says so.

With `shrink_images`, core validation no longer reports a still JPEG, PNG, or WebP that is over `max_bytes` or
`max_pixels`. It reports a **notice** instead. Animated images and videos over the limit stay violations, because
shrinking would lose the animation. A file over `max_pixels` is reported as `media_dimensions`, with `max_pixels` as a
parameter.

**Notices.** A notice is a fact the user should know that does not block publishing: a code, a path, and parameters, like
a violation. C5 has one, `image_will_shrink`, with the image's size and the limit it is over. Each target of a check
answer gains `notices`, and `valid` ignores them. The composer's check and the publish dialog's summary row show them:
"Photo 2 is 5.1 MB. Bluesky accepts up to 2 MB, so a smaller copy will be sent. The photo in your library is not changed."
The dialog shows this above the confirmation tick, so the user confirms with it in view **(user)**.

**Agreement (user).** Confirming the dialog is the user's agreement. It covers that photo, on that account, for that post,
whatever the final size, so a limit that drops further is not asked about again.

- `deliveries` gains `smaller_copies_agreed`, the IDs of the photos agreed to. The publish request lists the photos whose
  notice was on screen. When the server's own check finds one that is not listed, it refuses with the fresh check, so the
  dialog can show it **(call)**.
- A limit can still drop after a scheduled post was confirmed, or a postit upgrade can lower one. Before it calls the
  agent, the worker compares the notices with the agreement. A photo that would shrink without agreement parks the
  delivery under a new reason, `smaller_copy_not_agreed`. Nothing is sent. Dry runs are not held.
- Only a person clears that reason: the owner, or a delegate with `publish` access. The sweep never does, not even when
  the limit rises again.
- **The question comes early.** `account_preflight` refreshes the limits of accounts with a post due within the hour. It
  then compares every pending delivery due in that window with the saved limits, whether or not its account was checked in
  this run. The first time it finds a photo without agreement, it sends a notification of a new kind,
  `smaller_copy_question`, and stamps the delivery so that it asks once. No platform is called for this.
- `POST /deliveries/{id}/agree-smaller-copies`, with `confirm: true` and the photo IDs that were shown, records the
  agreement. A pending delivery then goes out on time. A parked one goes out at once, however late it is. The job page
  offers it as "Send smaller copy", in place of Retry, beside Cancel. A plain retry of a delivery parked for this reason
  is refused, so nobody agrees by accident **(call)**.

**Making the copy.** A core trait `ImageShrinker` on `AgentContext`, implemented in `postit-media`, takes a stored asset
or bytes, a byte limit, and a pixel limit, and returns an image in memory with its MIME type and its dimensions. An
image within both limits is sent as stored, because the library already holds it clean.

A still image over a limit is made smaller:

- It applies the rotation, keeps an RGB color profile, and adds no metadata.
- An image without transparent pixels becomes a JPEG. Quality is lowered first and dimensions second, until the result
  fits both limits. An alpha channel with no transparent pixel in it, as in most screenshots, counts as no transparency.
- An image with transparent pixels becomes a PNG and only its dimensions are lowered, so its background never changes.
- If nothing reasonable fits, it fails.
- It decodes under the existing limits, off the async threads, one image at a time per process.
- A new setting, `media.shrink_max_pixels`, defaults to 64,000,000 **(call)**. The existing thumbnail limit of 40,000,000
  would refuse 48 and 50 megapixel phone photos. An agent reports an image over the setting as a violation, "This image
  is too large to shrink. Upload a smaller version."

Every agent may use this later. C5 turns `shrink_images` on for Bluesky and Mastodon only.

**Roadmap change (user).** E4's "Cheap automatic fixes, offered as suggested fixes, never applied silently" becomes:
reducing an image's file size is automatic once the user has agreed, normally by confirming the publish dialog that shows
it; crops, trims, and format changes the user would notice still need the user's choice.

## Shared part 5: link cards

`postit-agent-kit` gains a function that takes a URL and answers a title, a description, and an optional picture, or
nothing.

- It uses a third HTTP handle, `HttpHandles.web_pages`, which always applies the strict address policy. The setting that
  allows private hosts for accounts does not affect it: otherwise any member could make postit read an internal page
  and publish its title.
- `http` and `https` on their default ports only. At most 5 redirects, each checked by the same client. No cookies and no
  credentials.
- 10 seconds in all for the page and 10 for the picture. At most 1 MiB of a page is read, and it must be HTML. At most
  10 MiB of a picture is read.
- The title is `og:title`, else `twitter:title`, else `<title>`. The description is `og:description`, else
  `twitter:description`, else the `description` meta tag. The picture is `og:image`, else `twitter:image`. The page is
  parsed with `html5ever`, already in the workspace, and its declared character set is honored. Title and description are
  plain text, trimmed to 300 and 1,000 characters **(call)**.
- No title means no card. A picture that fails means a card without one.
- A failure is logged with its reason, never the page's content, and never stops or delays a post beyond these limits.

The contract's sentence "postit never fetches user-supplied media URLs" stays true for media. It gains one exception: the
page of a post's link, for its card.

## Shared part 6: private hosts

A new setting, `accounts.allow_private_hosts` (`POSTIT__ACCOUNTS__ALLOW_PRIVATE_HOSTS`), is `false` in every environment
**(call)**. It builds the policy of `HttpHandles.user_hosts`, which is strict everywhere today. It follows the three
existing `allow_private` flags in `docs/configuration.md`. `https` is required either way.

## Shared part 7: waits on errors that are not rate limits

Bluesky and Mastodon send rate-limit headers on every answer. The headers say when the window ends, not that the caller
must wait. Today `backend/crates/http/src/retry.rs` reads them on any failure, with two results:

- `with_reset` gives an ordinary `400` a wait.
- `decide_status` uses the end of the window as the retry delay of a `5xx`. A brief `500` then waits for minutes, is not
  retried because the wait is over the budget, or is reported as `RateLimited` when the window is longer than
  `max_retry_after`.

The rule becomes: the window headers (`DeltaSeconds`, `EpochSeconds`, `EpochMillis`, and the new one below) are read only
on a `429`. `Retry-After` is a real request to wait and is read on every status, as today. A `5xx` without it uses the
normal backoff, and a non-idempotent `503` without it is `OutcomeUnknown`. Both uses of the header go through
`reset_delay`, so the status is checked there, once. This closes the B1 entry.

Mastodon's `X-RateLimit-Reset` is a written date and time, which `ResetHeader` cannot read yet. It gains a variant for it.

## Shared part 8: messages that reach the user

An agent can explain a refusal today, but nobody sees it. A delivery's `last_error` keeps a code and a class, and
`AccountError::from_agent` keeps a field name and the missing scopes. That rule protects against platform text, which can
hold anything. It stays, and text written by the agent is added beside it:

- `AgentError::InvalidCredentials`, `Authentication`, and `AccountUnreachable` gain `reason: Option<Message>`: a fixed
  key and English text. Platform text never goes into it. A permanent refusal uses what exists, `AgentError::Validation`
  with an `agent_rule` violation, which already carries a `Message`.
- One function, `AgentError::reason()`, returns that message for any of them.
- `last_error` gains an optional `message`, filled from `reason()`. `LastErrorDto` gains it too, and the delivery row
  shows it in place of the general text for the class. An error without one is shown as today.
- `AccountError::CredentialsInvalid` keeps the reason, and the `credentials_invalid` answer gains `message`, which the
  connect form shows at the field.
- The platform's own words go to the server log only, redacted.

In the error tables below, a message in quotes is such a `Message`.

## Shared part 9: resuming after a daily limit

This builds the user's decision on contracts review entry 3, for every platform **(user)**.

- A delivery parked as `quota_exceeded` resumes by itself when `parked_until` has come, as long as `parked_until` is at
  most 24 hours after its due time. Later than that it stays parked and the owner is asked, as today.
- `parked_until` decides this, not the moment the sweep runs. Otherwise a post due at midnight that waits for the next
  midnight would be promised to resume and then refused, because the sweep comes a few seconds later. When the sweep
  comes more than `publishing.park_grace` after `parked_until`, because the server was down, the owner is asked.
- The 24 hours are a new setting, `publishing.quota_grace` (`POSTIT__PUBLISHING__QUOTA_GRACE`). Every other parking
  reason keeps `publishing.park_grace`, 15 minutes. Both the filter and the staleness test in `Sweep::unpark` depend on
  the reason. One function in core answers when a delivery resumes by itself, and the sweep, the notice, and the delivery
  answer all use it.
- The due time here is the job's scheduled time, not the delivery's `next_attempt_at`, which moves to the present each time
  a delivery resumes. A delivery that hits the limit again therefore parks again without gaining another 24 hours.
- `DeliveryNotice` and the delivery answer gain `resumes_at`, set only when the delivery will resume by itself. The
  notification and the queue row then say when, in the reader's time zone, and that the post can be canceled until then.
  Without it they say that the post waits for the owner. The queue's text today, "It continues when the platform limit
  resets.", is shown for both cases and is usually wrong.

## Shared part 10: repeating after a lost answer

Mastodon needs three things from the engine **(user)**. Agents that do not use them do not change.

- **"Too early to tell".** `ReconcileOutcome` gains `TooEarly { until }`. The engine asks again after its usual delay,
  or at `until` when that comes first. `ReconcileRequest` gains `unknown_since`, the moment the delivery entered
  `outcome_unknown`. The attempt's start is not enough: an upload before the post can take longer than the wait.
- **"This is a repeat".** `PublishRequest` gains `earlier_attempt: Option<EarlierAttempt>`, set when an earlier attempt
  of the delivery ended with an unknown outcome. It holds the start of the first such attempt and `risk_accepted`, which
  is true when the owner pressed retry and acknowledged that the post may be live. `ReconcileRequest` gains the same
  start, so a later round never overlooks a post from the first attempt. The acceptance is stored with the retry and
  covers the next attempt that reaches the platform, not later ones.
- **"These posts belong to others".** `ReconcileRequest` and `PublishRequest` gain `known_posts`: the remote IDs postit
  recorded for other deliveries to the same account since shortly before the first unknown attempt. An agent that finds a
  post by its content skips them. Without this, a lost post would be taken for an identical one that another job
  published, and would never go out.

## Phase-start findings

Read from docs.bsky.app, the `bluesky-social` repositories, docs.joinmastodon.org, and the `mastodon/mastodon` source on
2026-12-25. Read them again if the phase slips. Read Mastodon's behavior at release tags, not only on `main`: servers run
several supported releases at once.

**Bluesky**
- A post holds 300 graphemes and 3,000 bytes, and one embed: images, a video, or a link card.
- At most 4 images of 2,000,000 bytes each, with alt text, which may be empty. A card's picture is at most 1,000,000
  bytes.
- Video is MP4, at most 300,000,000 bytes. The account needs a verified email, and there are daily limits. Bluesky's own
  app stops at 10 minutes; whether the service does was not verified.
- `createSession` answers with the account's DID document, which names its real server. For an account on `bsky.social`
  that is another host, and Bluesky's own client sends every later call there.
- The video service takes a service token from `getServiceAuth`. For an upload its audience is `did:web:` and the host of
  the account's real server, and its method is `com.atproto.repo.uploadBlob`. For the limits the audience is
  `did:web:video.bsky.app` and the method `app.bsky.video.getUploadLimits`.
- The video service answers "this account cannot upload" with `401` and `canUpload: false`. The same status means a bad
  service token, with an error of `invalid_token`, `missing_token`, or `missing_identity`.
- The documentation makes removing image metadata the client's job. Shared part 3 does it.
- `createRecord` accepts a key chosen by the client. The reference server's storage refuses a second record under the
  same key with a plain error that `createRecord` does not translate, so a `500` is expected. Other servers may answer
  `4xx`.
- `getRecord` needs no login and answers `RecordNotFound` for a missing record.
- `createSession` is limited to 30 per 5 minutes and 300 per day for each account.
- Links, mentions, and tags are marked by UTF-8 byte positions. A mention needs the account's DID.

**Mastodon**
- The standard limit is 500, and the content warning counts toward it. `/api/v2/instance` gives each server's limits.
- Up to 4.7, links are found with the `twitter-text` library. From 5.0 on, the `uts58` library does it. The new one
  refuses ports outside 1 to 65535, reads at most 5 host labels, and does not link a public suffix such as `co.uk`. Both
  refuse empty labels and allow `@` in a path.
- `Idempotency-Key` is kept for one hour, counted from when the first request finishes. A repeat after that gets the
  first post. A repeat sent **while the first is still running** gets it only from 4.6.0 on. Older releases, 4.5.26 and
  4.4.33 of 2026-12-17 included, have no lock and make a second post.
- At most 4 attachments. A video cannot be combined with anything else.
- An image holds at most 33,177,600 pixels, a video 8,294,400, and a GIF 921,600. The instance answer gives the first two
  (`image_matrix_limit`, `video_matrix_limit`) and not the third.
- `POST /api/v2/media` answers `202` while it processes a file. A post that uses an unfinished file is refused.
- 30 uploads per 30 minutes, and 300 requests per 5 minutes.
- A post whose text is empty takes its content warning as its text.
- `/api/v1/statuses/:id/source` returns a post's text as it was written, to its author.

## Bluesky agent

Crate `backend/crates/agents/bluesky`, platform ID `bluesky`, broadcast, no capabilities.

**Connecting.** `handle` (plain), `app_password` (secret), `server` (plain, default `bsky.social`).
- A leading `@` is dropped from the handle. An email address is refused.
- The password must have the form of an app password, `xxxx-xxxx-xxxx-xxxx`. Anything else is refused before any call:
  "Use an app password, not your account password." **(call)**
- `server` is a host name, with an optional port. A pasted `https://` address is reduced to its host.
- `createSession` verifies them. A rejected password names `app_password`, and an unreachable server names `server`.
- The account's remote ID is its **DID**, so a changed handle or a new app password returns to the same account. The
  display name and picture come from the profile; without one, the handle is the name.
- `revoke` is `Unsupported`. The guide says how to delete the app password.

**Sessions.** The agent keeps sessions in memory, keyed by server, account, and a hash of the password. It refreshes an
expired session once, then signs in once more, then answers `Authentication`. Two calls for one account share one
sign-in. Sign-in goes to the host the user typed. Every later call, refreshing included, goes to the server named by the
session's DID document, kept with the session; without a usable one, to the typed host. That address comes from outside,
so it must be `https` and goes through `HttpHandles.user_hosts`, like the typed one. Sign-in uses the DID once it is
known. Sessions are never stored in the database or logged. Checking an account always makes a real call.

**Formats** (graphemes, link and tags included in the text):

| Format | Text | Media |
|---|---|---|
| Text | 300, required | none |
| Image | 300, optional | 1 JPEG, PNG, WebP, or GIF |
| Carousel | 300, optional | 2 to 4 of the same |
| Video | 300, optional | 1 MP4 |

Images are at most 2,000,000 bytes, with `shrink_images`. Video is at most 300,000,000 bytes and 10 minutes **(call)**,
the limit of Bluesky's own app. Text over 3,000 bytes is a violation. Alt text over 2,000 characters is a violation
**(call)**; Bluesky documents no limit.

**Options:** `no_link_preview`, off by default.

**Text.** The post is `post_text`. URLs that start with `http://` or `https://` become links, `#tags` become tags, and
`@handle.domain` becomes a mention when the handle resolves. A handle that does not exist stays plain text; Bluesky says so
with `400 HandleNotFound` for its own domains and with `400 InvalidRequest` for any other. Text whose last part does not
start with a letter (`@7.30pm`) is never looked up. A failure to ask is retried before anything is posted.

**Link card.** With no media, the card is made for the post's link, else for the first URL in its text. The URL stays in
the text, so a post without its card still works.

**Publishing.**
1. A dry run plans the steps and calls nothing.
2. The record key is made from the delivery ID and has the form Bluesky expects (a TID). The same delivery always gives
   the same key.
3. `getRecord` asks whether that key exists. If it does, an earlier attempt succeeded: the answer is its receipt.
4. Images are uploaded, as smaller copies where needed (shared part 4). A video goes to Bluesky's video service at
   `video.bsky.app`, through the default HTTP handle, with the service tokens described in the findings: upload limits
   are checked, the file is streamed with a timeout of 30 minutes **(call)**, which is also the token's life, its job ID
   is saved as the container reference, and the job is polled for at most 10 minutes **(call)**. After that the attempt
   ends as a retryable error, and the next one continues the saved job. A saved job that failed or is gone is started
   again. A job that ends with a file is a success even when it reports `already_exists`, and an upload answered with a job
   ID is followed to that job whatever its HTTP status. A card's picture is shrunk to 1,000,000 bytes.
5. `createRecord` sends the post with that key. Each image and video carries its `aspectRatio`, from the dimensions as
   displayed of what was sent; it is left out when they are unknown. After any answer but a success, `getRecord`
   decides. This includes a `4xx`, because an earlier request that arrived late may have taken the key. Found is
   published. Missing after a `4xx` keeps the refusal, and missing after anything else is a retry. No answer is
   `OutcomeUnknown`. A `429` is the exception: it stays `RateLimited`, and the next attempt looks first (step 3).
6. The receipt holds the record's address and `https://bsky.app/profile/{did}/post/{key}`.

**Reconcile.** `getRecord` on the same key: `Found` or `Absent`, never `Unresolvable`. `Absent` is safe even if the first
request is still on its way, because both use one key.

**Errors.**

| Answer | Becomes |
|---|---|
| sign-in refused | `Authentication`; while connecting, `InvalidCredentials` on `app_password` |
| account taken down, suspended, or deactivated | `AccountUnreachable`, with one message for each |
| `429` | `RateLimited`, from the `ratelimit-reset` header |
| the video service says `canUpload: false`, with any status, and a daily count or byte allowance is used up, or the file is larger than what is left today | `Quota`, until the next midnight UTC |
| `canUpload: false` for any other reason | permanent, "Bluesky does not let this account upload videos. Check that its email address is verified." |
| the video service refuses the service token | one new token, then `Transport`; never `Authentication`, because the account's own sign-in is fine |
| a failed video job | permanent for a bad file, "Bluesky could not process this video.", retried for a service failure |
| other `4xx`; from `createRecord`, only when `getRecord` finds no post | permanent, "Bluesky refused this post." |
| `5xx` or a timeout before `createRecord` | `Transport`, retried |

The video service's `401` is read before the shared mapping, which would turn it into `Authentication` and mark the
account for reconnect. A post parked by `Quota` resumes by itself (shared part 9). Midnight UTC is an estimate, because
the service does not say when its count resets; a post that is still over the limit then parks again.

## Mastodon agent

Crate `backend/crates/agents/mastodon`, platform ID `mastodon`, broadcast, no capabilities.

**Connecting.** `server` (plain, required) and `access_token` (secret).
- `server` accepts a host name or any `https://` address on that server, and keeps the host.
- The guide says to create an application under Preferences, Development, with `read:accounts`, `read:statuses`,
  `write:statuses`, and `write:media`.
- Reading `/api/v2/instance` finds the limits. A server without it is refused: "postit needs Mastodon 4.0 or later."
- `verify_credentials` finds the account, and listing its posts proves `read:statuses`. The two write scopes are proven
  by an empty post and an empty upload, which a server refuses with `422` when the scope is there and `403` when it is
  not. Nothing is posted. This leans on observed behavior, so the live test covers it. A missing scope is
  `InvalidCredentials` on `access_token`: "This token lacks a permission. Create it again with read:accounts,
  read:statuses, write:statuses, and write:media."
- The account's remote ID is `{server domain}/{account ID}`, because account IDs repeat between servers. The display name,
  the picture, and `@user@domain` come from the account.
- `revoke` is `Unsupported`. The guide says how to delete the application.

**Formats** (`mastodon_weighted`, link and tags included). The descriptor holds these standard values, and each account
saves its own server's:

| Format | Text | Media |
|---|---|---|
| Text | 500, required | none |
| Image | 500, optional | 1 JPEG, PNG, WebP, or GIF |
| Carousel | 500, optional | 2 to 4 JPEG, PNG, or WebP |
| Video | 500, optional | 1 MP4 or MOV |

- Images are at most 16 MiB and 33,177,600 pixels, with `shrink_images`. Video is at most 99 MiB and 8,294,400 pixels.
- A GIF over 921,600 pixels (1280 by 720) is a violation from the agent's own check, because `MediaRules` has no limit per
  file type and the server does not report this one **(call)**.
- From the server come the text length, the attachment count, the file sizes, both pixel limits, and the file types. A
  missing or absurd value falls back to the standard one. Text length is capped at 100,000 **(call)**.
- Alt text over 1,500 characters is a violation **(call)**: every supported version accepts that much.

**Options:**
- `visibility`: `public` (default), `unlisted`, or `private`, shown as "Public", "Quiet public", and "Followers".
- `content_warning`: text shown before the post. It counts toward the limit. The agent's own check adds it, against the
  account's formats it is given; the composer's live counter does not **(call)**.
- `sensitive`: hides the media behind a tap.

**Publishing.**
1. A dry run plans the steps and calls nothing.
2. Images over the limits in `PublishRequest.formats` become smaller copies (shared part 4). Each file is uploaded with
   its alt text, with a timeout of 10 minutes, video streamed, and polled until it is ready, for at most 10 more
   **(call)**. A video's media ID is saved as the container reference. A file that is not ready in time ends the attempt
   as a retryable error, and the next one continues it, or uploads again if the server no longer has it or could
   not process it (`422` from the file's status call). Images are uploaded again.
3. When the request names an earlier attempt, the agent looks for its post first, as in Reconcile but from that
   attempt's start. Exactly one match becomes the receipt, and nothing is sent. No match goes on to step 4. When it
   cannot tell (several matches, or the list does not reach back far enough), it goes on only if the owner accepted the
   risk. Otherwise it answers `OutcomeUnknown` without sending, and reconcile puts the question to the owner.
4. `POST /api/v1/statuses` with the delivery ID as `Idempotency-Key`, sent as `Idempotency::NonIdempotent` although it
   carries a key. An immediate repeat after a timeout would reach a server older than 4.6 while the first request is
   still running, and post twice. The call waits up to 2 minutes for its answer **(call)**, longer than a server normally
   works on a post. A lost answer is `OutcomeUnknown`, and reconcile decides. The key protects the later retry.
5. The receipt holds the post's ID and URL.

**Reconcile.** The agent lists the account's own posts, boosts excluded, from 2 minutes before the first attempt whose
outcome was unknown, and skips those in `known_posts`. It compares each remaining one's source text, content warning, and
attachment count with what was sent.

| Found | Answer |
|---|---|
| exactly one match | `Found` |
| no match, and the outcome has been unknown for less than 10 minutes | `TooEarly` until the 10 minutes are over |
| no match after that, and the list reaches back past that attempt or to the account's first post | `Absent`; the retry looks once more before it sends, and carries the same key |
| several matches, or the list does not reach back far enough in 3 pages | `Unresolvable`, so the user decides |

The comparison trims the text, as Mastodon does, and allows for the content warning that became the text.

A post that did land is still found within seconds, because every round looks before it answers `TooEarly`. One that did
not land goes out about 10 minutes later than it would today.

The wait is needed because a server older than 4.6 has no lock, and Mastodon sets no time limit on a request, so the first
one may still be running. The look before sending covers a post that appeared after `Absent`, however much later the retry
comes. A second post would now need a request that runs for more than 10 minutes and finishes between the look and the
repeat.

**Errors.**

| Answer | Becomes |
|---|---|
| `401` | `Authentication` |
| `403` for a missing scope | while connecting, `InvalidCredentials` as above; while publishing, `Authentication` with the same message, so the post waits for a new token |
| other `403` | `AccountUnreachable`, "This Mastodon server does not let the account post." |
| `422` to the post | permanent, "The server refused this post. Check the account in postit to read the server's current limits, then try again." |
| `429` | `RateLimited`, from the `X-RateLimit-Reset` header |
| a redirect | permanent, "this server has moved; connect the account again with its new address" |
| `5xx` or a timeout before the post is sent | `Transport`, retried |
| `5xx`, a timeout, or an unreadable answer after it is sent | `OutcomeUnknown` |

## Tests

- **Core:** the measure vectors, shared with the web port; the effective descriptor; notices for each image type and
  limit; animated images over the limit still refused.
- **Cleaning:** for each file type, a planted GPS position, camera name, comment, and creator are gone, while the
  picture, sound, animation, loop count, color profile, and rotation are unchanged. A JPEG with a video after its end,
  and a video with a data track, lose them. Size and SHA-256 are the cleaned file's, and a rotated photo has its
  displayed dimensions. A damaged file is refused and nothing of it stays on disk. A completion that failed after
  cleaning, in the probe or in the last write, can be asked for again. A missing `ffmpeg` refuses videos with its
  own message and still accepts images.
- **Smaller copies:** orientation, color profile, both limits met, an image over the setting, and the stored file
  unchanged byte for byte. A transparent PNG stays transparent, and one with an unused alpha channel becomes a JPEG.
- **Agreement:** a limit lowered after confirming asks once within the hour before the due time, for an account checked
  in that run and for one checked earlier. Agreeing in time publishes on time, and agreeing late publishes at once.
  Without an answer nothing is sent, and neither the sweep nor a plain retry sends it. A limit that drops again does not
  ask again. A photo missing from the publish request's list is refused with the fresh check. A `view` or `edit`
  delegate cannot agree.
- **Daily limit:** a parked delivery resumes when the limit resets, also when that is exactly 24 hours after the due
  time and the sweep comes a little later. Past 24 hours, or after a long outage, it stays parked and asks the owner,
  once: past 24 hours the parked notice already asks.
  `resumes_at` is present exactly when it will resume. Other parking reasons keep 15 minutes.
- **Repeats:** after a repeat that could not tell, reconcile still looks from the first unknown attempt; `TooEarly` asks
  again no later than its time and never counts an attempt; a retry carries the first unknown attempt; an accepted risk
  covers one attempt; `known_posts` holds the account's other posts and never the delivery's own.
- **Retries:** with a window header on every answer, a `500` and a `503` back off normally, a `400` has no wait, and a
  `429` waits for the window. `Retry-After` is honored as before.
- **Messages:** an agent's reason reaches the delivery answer, the delivery row, the credential check, and the connect
  form; platform text planted in every error reaches none of them.
- **Link cards:** each tag fallback, a page over the limit, a slow page, a non-HTML page, a redirect loop, and a redirect
  and a picture that point to a private address, with `accounts.allow_private_hosts` both off and on.
- **Limits:** saved on connect, refreshed by a check, cleared to null, and used by the check route, the worker, the
  drafter, the web counter, and the agent's own check and publish. A stored list that cannot be read falls back to the
  descriptor's.
- **Bluesky:** calls after sign-in go to the server in the DID document, and one that points to a private address is
  refused; a `4xx` for a key that already exists is a published post; the service token's audience and method; `401` with
  `canUpload: false` never marks the account for reconnect;
  `aspectRatio` of a rotated and shrunk photo.
- **Mastodon:** a slow answer to the post request leads to exactly one request, then to reconcile. `Absent` is never
  answered in the first 10 minutes, also when an upload took longer than that. A post that appears after `Absent` is
  found before the repeat, more than an hour later too. The owner's retry sends nothing when the post is found, and
  sends when it cannot tell, while an automatic one stops. The same text sent twice, with the second answer lost, ends as
  two posts, each with its own link. A content warning that passes the standard limit but not the
  account's; a GIF and a video over their pixel limits.
- **Each agent:** conformance with `deduplicates: true`; the credentials and error tables; publishing through the engine
  against wiremock with real stored media; a lost answer that landed and one that did not, each ending in exactly one
  post; a private host refused and then allowed; no secret in any captured log or error.
- **Opt-in live tests** (`POSTIT_LIVE_TESTS=1`) read `POSTIT_BLUESKY_HANDLE`, `POSTIT_BLUESKY_APP_PASSWORD`,
  `POSTIT_MASTODON_SERVER`, and `POSTIT_MASTODON_TOKEN`. The Bluesky one sends the same key twice.

## Left to the person

Written to `docs/plans/2026-12-25-c5-bluesky-mastodon-verification-done.md`, before merging:

- Reset the development database.

Written to `docs/plans/2026-12-25-c5-bluesky-mastodon-verification-deferred.md`, blocking no merge:

- Run the live tests with a real Bluesky account and a real Mastodon account, and look at the posts: a large photo, a
  video, a link card, and whether a GIF under 2 MB moves on Bluesky. Download the photo and the video from each platform
  and check that no location data is left. The Mastodon server should be older than 4.6 if one is at hand.
- Probe a Telegram caption of 1,024 emoji with the real bot. The result decides the caption's measure.

## Documentation

Contract 03 (C5; the media rule, cleaning at upload included; E4's wording; the parking rule and the new reason; the
delivery routes; the outbound policy; what `last_error` holds; which reset headers count on which status; and the two
"Open decision" notes on quota), contract 01 (`deliveries`, `connected_accounts`, and `media_assets`), `AGENTS.md`,
`docs/configuration.md` (features, the three settings, the address policy, and what `ffmpeg` is for),
`docs/deployment.md` (native runs need `ffmpeg`), `docs/deferred.md`, and the C3 deferred file. Contracts review entry 3
is marked resolved.

## Left to the builder

Module layout inside each crate (Telegram's is the model), the image shrinker's exact quality and size steps, the
session cache's structure, the exact bits of the record key, test helpers, the wording of guides and help texts, and the
icon drawings, which are drawn for postit and are not the platforms' logos.

## Order

1. Shared part 3, cleaning at upload. It depends on nothing else, and it protects the agents that already exist.
2. Shared parts 1, 2, 4, 6, 7, 8, 9, and 10, each complete with its web half. Telegram's fix is in part 2, so it does not
   wait for either agent. Part 4 needs part 1.
3. Link cards (part 5), then Bluesky, which uses every shared part except 1 and 10.
4. Mastodon, which proves the limits per account and the repeats.
5. Documentation.
