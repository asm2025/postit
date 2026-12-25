# C5 Bluesky and Mastodon Agents Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Text, images, video, and links reach a Bluesky account and a Mastodon account through the engine, without a second post after a lost answer, and no stored file carries hidden data.

**Architecture:** Cleaning uploads lands first and stands alone. Then come the shared engine changes, each complete with its web half: limits per account, new measures, reasons, notices with an agreement, the quota resume, and repeats after a lost answer. The two agents are crates modeled on `backend/crates/agents/telegram` and use only those shared parts.

**Tech Stack:** Rust 2024, sqlx on Postgres, reqwest through `postit-http`, `image`, `img-parts` 0.4, `ffmpeg`, `html5ever`, `encoding_rs`, wiremock, the `postit-agent-kit` conformance suite, React with Vitest.

**Spec:** `docs/specs/2026-12-25-c5-bluesky-mastodon-design.md`. Read it with this plan: its format, error, reconcile, and finding tables and its quoted messages are not repeated here. "Part N" means its shared part N. Terms are in `CONTEXT.md`; the reason for cleaning at upload is in `docs/adr/0001-clean-media-at-upload.md`.

**Deferred entries pulled in:** entry 3 of `docs/plans/2026-12-24-contracts-review-deferred.md` (Task 12); "Telegram counts characters, not UTF-16 units" of `docs/plans/2026-11-01-c3-telegram-agent-deferred.md`, message text only (Task 4); "`Status.retry_after` on non-429/503 4xx" of `docs/deferred.md` (Task 3). No other open entry has C5 as its trigger.

## Global Constraints

- US English in code, comments, copy, commits, and keys.
- Agent crates depend on `postit-core`, `postit-http`, and `postit-agent-kit` only. Only `postit-http` builds clients.
- App passwords, access tokens, session tokens, and service tokens never appear in a log, span, error, `Debug` output, receipt, or API response. Platform text goes to the server log only, redacted.
- The web client names no platform (`web/src/features/noPlatformIds.test.ts`).
- `web/src/components/kit/textMeasure.ts` is an exact port of the core measures and shares their test vectors.
- One migration file: edit `backend/crates/data/migrations/0001_InitialSchema.sql` in place.
- New settings and defaults: `media.shrink_max_pixels` = 64,000,000; `accounts.allow_private_hosts` = `false` in every environment; `publishing.quota_grace` = `"24h"`. Each goes into `backend/config/default.toml`, the loader's built-in defaults, and `docs/configuration.md` in the task that adds it (`config/tests/reference_doc.rs` checks the document).
- A new API error code goes into `api/src/error.rs`, `web/src/i18n/en-US/common.json`, `mobile/lib/l10n/app_en.arb`, and `mobile/lib/ui/errors/messages.dart` in the same task; then `flutter gen-l10n` from `mobile/`. A new violation, park reason, or notification kind also updates its web catalog, and `mobile/lib/ui/errors/violations.dart` where it applies.
- After a change to the API: `cargo xtask openapi`, and commit `backend/openapi.json`, `web/src/api/schema.d.ts`, and `mobile/lib/api/` with it.
- Agents never run `vault pack` and never commit files from `!ref/vault/`.
- Cargo: run from `backend/` with `CARGO_TARGET_DIR=K:/cargo-target/postit`. Database tests take `DATABASE_URL` from `!ref/vault/development/postgres.env` with host `127.0.0.1`, and `-- --test-threads=3`. After changing a `query!`, run `db prepare`.
- Web tests: `pnpm exec vitest run <path>` from `web/`, in PowerShell. A task that changes `web/` also runs its lint and type check (`web/AGENTS.md`).
- Run only the tests a task names. The cheap whole-project checks are `cargo fmt --check` and `cargo clippy --workspace --all-targets --all-features -- -D warnings`; run both before each commit.
- Commit trailer: `Co-Authored-By: <model that did the work> <noreply@anthropic.com>`.

## Review Focus

1. A Bluesky handle copied from the app carries invisible direction marks (U+202A, U+202C, U+2069) and connects anyway. (Task 15)
2. An iPhone HEVC video keeps its `hvc1` tag after cleaning, so it still plays on Apple devices. (Task 2)
3. A link followed by a comma, a closing parenthesis, or Japanese text with no space: the link ends in the right place, and the count never says a text fits when the server refuses it. A `medium.com/@name/…` link still counts 23. (Tasks 4 and 16)
4. A delivery that waits for quota and meets the limit again never moves its own 24 hours forward. Unparking sets `next_attempt_at` to now, so the limit counts from the job's `scheduled_at`. A post due at 00:00 UTC that waits for the next midnight does resume. (Task 12)
5. A Mastodon server pasted as `https://Mastodon.Social/@user`, or with a trailing slash, is the same account as `mastodon.social`. (Task 18)
6. The user swaps a photo or adds an account while the publish dialog is open: only photos whose notice was on screen count as agreed to. (Task 11)
7. A CMYK JPEG keeps its colors after cleaning, because its Adobe marker is color information. (Task 1)
8. The same text goes to one Mastodon account from two jobs, and the second answer is lost: the second delivery never takes the first one's post as its own. (Tasks 13, 19, and 20)

## File Structure

| File | Responsibility |
|---|---|
| `backend/crates/media/src/clean/{mod,jpeg,png,webp,gif,video}.rs` | Removing hidden data, one format per file |
| `backend/crates/media/src/shrink.rs`, `backend/crates/core/src/image_shrinker.rs` | Smaller copies: implementation and trait |
| `backend/crates/core/src/validation/{mastodon,notice}.rs` | The Mastodon measure; notices |
| `backend/crates/publishing/src/smaller_copies.rs` | Comparing notices with the agreement, the question, and the agree action |
| `backend/crates/publishing/src/{service,worker,reconcile,outcome,preflight,sweep}.rs`, `backend/crates/data/src/publishing/{sweep,deliveries}.rs` | Holding, resuming, and repeating |
| `backend/crates/agent-kit/src/{link_card,shrink}.rs` | Link cards; the shrink helpers both agents use |
| `backend/crates/agents/bluesky/src/{lib,descriptor,credentials,session,api,facets,compose,video,client}.rs` | Bluesky agent |
| `backend/crates/agents/mastodon/src/{lib,descriptor,credentials,instance,api,compose,lookup,client}.rs` | Mastodon agent |
| `backend/crates/server/tests/{bluesky,mastodon}_publish{,_logs}.rs` | Each agent through the engine |

Paths below are under `backend/crates/` unless they start with `web/`, `mobile/`, `docs/`, or `backend/`.

Before Task 1: create branch `c5-bluesky-mastodon` from `stage` and commit the spec, this plan, `CONTEXT.md`, `docs/adr/`, and the changed contracts review file there.

---

### Task 1: Clean images and GIFs

**Files:**
- Create: `media/src/clean/{mod,jpeg,png,webp,gif}.rs`
- Modify: `media/src/lib.rs`, `media/Cargo.toml`, `backend/Cargo.toml` (`img-parts = "0"`)
- Test: `media/tests/clean_images.rs`

**Interfaces:**
- Produces: `pub fn clean_image(mime: &str, input: &[u8]) -> Result<CleanedImage, CleanError>`; `pub struct CleanedImage { pub bytes: Vec<u8>, pub animated: bool, pub orientation: u8 }` (EXIF value 1 to 8); `pub enum CleanError { NotCleanable, ToolMissing, Io(std::io::Error) }`.

What is kept, by format. Everything else goes, data after the end of the file included:

| Format | Kept |
|---|---|
| JPEG | `APP0` JFIF, `APP2` segments that start with `ICC_PROFILE\0`, `APP14` Adobe, and every non-`APPn`, non-`COM` segment up to `EOI` |
| PNG | `IHDR PLTE tRNS cHRM gAMA iCCP sBIT sRGB cICP mDCV cLLI bKGD pHYs acTL fcTL fdAT IDAT IEND` |
| WebP | `VP8X` (its EXIF and XMP flags corrected), `VP8 `, `VP8L`, `ALPH`, `ANIM`, `ANMF`, `ICCP`; inside `ANMF` only `ALPH`, `VP8 `, `VP8L` |
| GIF | header, screen descriptor, color tables, graphic control extensions, image data, trailer, and the loop sub-block of `NETSCAPE2.0` or `ANIMEXTS1.0` |

The orientation is written back as a new EXIF block with that one tag, and only when it is not 1.

- [ ] **Step 1: Write the failing tests.** Build the inputs in the test with the `image` crate and hand-written segments. Every test decodes input and output and compares pixels.

  - `jpeg_loses_hidden_data`: an EXIF block with GPS and `CameraX`, an XMP packet, a comment, IPTC in `APP13`, and an `MPF` `APP2`. None of the planted strings is in the output. ICC bytes and orientation 6 are unchanged.
  - `jpeg_loses_the_video_after_its_end`: bytes `ftypmp42…+48.8577` after `EOI` are gone.
  - `progressive_jpeg_survives`: several scans decode to the same pixels.
  - `cmyk_jpeg_keeps_its_adobe_marker` (committed fixture `media/tests/fixtures/cmyk.jpg`).
  - `png_loses_text_and_time`: `tEXt`, `iTXt`, `zTXt`, `tIME`, `eXIf` with GPS, and a private chunk are gone; `iCCP` and the rotation stay.
  - `apng_keeps_its_frames` and `webp_keeps_its_animation`: `animated` is true, frames and timing unchanged; an unknown chunk inside `ANMF` is gone.
  - `still_webp_loses_exif_and_xmp`: the `VP8X` flags match the chunks that are left.
  - `gif_keeps_frames_and_loop_count`: a comment, a plain text extension, an XMP application extension, and data after the trailer are gone; loop count 3 stays; `animated` is true for every GIF.
  - `damaged_files_are_refused`: truncated input in each format gives `NotCleanable`, never a panic.
  - `clean_twice_is_the_same`: cleaning the output changes no byte.

- [ ] **Step 2: Run** `cargo test -p postit-media --test clean_images`. Expected: FAIL, `clean_image` not found.
- [ ] **Step 3: Implement.** `img-parts` reads and writes JPEG, PNG, and WebP; GIF is a block walker of its own. A segment the table does not name is dropped.
- [ ] **Step 4: Run** the same command. Expected: PASS.
- [ ] **Step 5: Commit** `feat(media): remove hidden data from images`

### Task 2: Clean videos and put cleaning into the upload

**Files:**
- Create: `media/src/clean/video.rs`
- Modify: `media/src/{service,storage,gc,error,probe}.rs`, `core/src/media.rs` (`MediaAsset.animated: bool`; the `derived_from` doc says "stored file"), `data/src/media.rs`, the migration (`media_assets.animated BOOLEAN NOT NULL DEFAULT FALSE`), `api/src/{error,dto_media}.rs`, `api/src/routes/media.rs`, `server/src/compose.rs`
- Modify: `web/src/features/media/MediaPage.tsx`, `web/src/i18n/en-US/{media,common}.json`, and the mobile error catalog
- Test: `media/tests/{clean_videos,intake,gc}.rs`, `api/tests/media.rs`, `web/src/features/media/MediaPage.test.tsx`

**Interfaces:**
- Consumes: Task 1.
- Produces: `pub async fn clean_video(ffmpeg: &Path, mime: &str, input: &Path, output: &Path) -> Result<(), CleanError>`.
- Produces: `ReadyMedia.animated: bool` and `ReadyMedia.storage_key: String`, which `MediaRepo::set_ready` writes in the same `UPDATE` as `status = 'ready'`; `MediaServiceError::{NotCleanable, VideoUploadsUnavailable}`, answered as `422 media_not_cleanable` and `503 video_uploads_unavailable` with the spec's texts.

- [ ] **Step 1: Write the failing video tests.** They need `ffmpeg`, as `media/tests/frames.rs` does.

  - `video_loses_hidden_data`: a MOV with a GPS string, a title, a chapter, a subtitle track, a data track, and a cover picture. The output has only the video and audio tracks, none of the planted strings, and rotation 90. The stream hashes (`-f streamhash`) of video and audio are unchanged.
  - `hevc_keeps_its_tag`: a small committed fixture tagged `hvc1` is still `hvc1`.
  - `silent_video_is_accepted`.
  - `missing_ffmpeg_is_its_own_error`: a path that does not exist gives `ToolMissing`; a damaged file gives `NotCleanable`.

- [ ] **Step 2: Write the failing upload tests** in `intake.rs`, `gc.rs`, and `api/tests/media.rs`

  - `stored_size_and_hash_are_the_cleaned_files`, for the single-request upload and the chunked one.
  - `rotated_photo_has_displayed_dimensions`: a 40x30 JPEG with orientation 6 is stored as 30x40, and `portrait.mov` as portrait.
  - `refused_file_leaves_nothing`: after `NotCleanable`, neither the uploaded file nor a cleaned one is on disk.
  - `completion_can_be_asked_again`: a probe that fails with an I/O error after cleaning leaves the uploaded bytes and the row's `storage_key` as they were, and a second `complete` succeeds. The same holds when `set_ready` fails.
  - `ready_row_names_the_cleaned_file`: the row's `storage_key` differs from the upload's, the file it names has the stored hash, and the uploaded file is gone.
  - `without_ffmpeg_images_still_upload`: a video gets `503 video_uploads_unavailable` and is discarded; a JPEG is accepted.
  - `gc_removes_leftovers`: an uploaded file whose row already names the cleaned one, and a cleaned file that no row names. A ready asset's file stays.
  - `late_clean_counts_against_complete_timeout`: cleaning, probing, and the thumbnail share one deadline.

- [ ] **Step 3: Run** `cargo test -p postit-media -- --test-threads=3`. Expected: the new tests FAIL.
- [ ] **Step 4: Implement `clean_video`** with `-map 0:V -map 0:a? -c copy -map_metadata -1 -map_metadata:s -1 -map_chapters -1 -write_tmcd 0 -movflags +faststart -fflags +bitexact -protocol_whitelist file`, the output format from the MIME type, no standard input, and the child killed when dropped.
- [ ] **Step 5: Put cleaning into `MediaService::finish`**, after sniffing and before the probe. The cleaned file gets a new `StorageKey` with a fresh UUID in the same folder, and everything after it, the thumbnail's key included, uses that key. Nothing is renamed: `set_ready` points the row at the new key in the same `UPDATE` that makes it `ready`, and only then is the uploaded file deleted. A failure before `set_ready` deletes the cleaned file and its thumbnail; after an error from `set_ready` itself they stay for `media_gc`, because the write may have landed. `sweep_orphans` already removes a file with a valid key that no row names, and `StorageKey`'s doc no longer says that the last part is the asset's ID. `hash_file` checks the declared length, so hash the cleaned file separately. `finish` turns every probe error into `UnsupportedMediaType` today, which discards the upload: map `MediaError::Io` to `MediaServiceError::Io` instead. Turn the probe's dimensions by the rotation. At startup, log one warning naming `media.ffmpeg_path` when the tool cannot be run. (`GET /admin/doctor` does not exist yet; contract 03 already lists "ffmpeg presence" for the phase that builds it.)
- [ ] **Step 6: Show the sentence** from part 3 on the upload screen, and test that it is there.
- [ ] **Step 7: Regenerate** the sqlx cache and the API clients.
- [ ] **Step 8: Run** `cargo test -p postit-media -- --test-threads=3`, `cargo test -p postit-api --test media -- --test-threads=3`, `cargo test -p postit-server --test media -- --test-threads=3`, and `pnpm exec vitest run src/features/media`. Expected: PASS.
- [ ] **Step 9: Commit** `feat(media): store only cleaned files`

### Task 3: Reset headers count only on a 429

**Files:**
- Modify: `http/src/retry.rs`, `docs/deferred.md` (close the B1 entry)
- Test: `http/tests/{retry,rate_limit}.rs`

**Interfaces:**
- Produces: `ResetHeader::DateTime` (RFC 3339); `reset_delay(status: StatusCode, spec: &RateLimitHeaders, headers: &HeaderMap, now: DateTime<Utc>) -> Option<Duration>`.

- [ ] **Step 1: Write the failing tests,** each with `ratelimit-reset` 300 seconds ahead on every answer

  - `window_header_does_not_delay_a_500`: the retry uses the normal backoff and succeeds.
  - `non_idempotent_503_with_a_window_is_unknown`: `OutcomeUnknown`, one request.
  - `a_400_has_no_wait`: `Status.retry_after` is `None`.
  - `a_429_waits_for_the_window`, for `EpochSeconds` and for `DateTime` with `2026-12-25T10:05:00.123456Z`.
  - `retry_after_counts_on_every_status`: 400, 429, 500, and 503, as today.
  - `unreadable_date_is_ignored`.

- [ ] **Step 2: Run** `cargo test -p postit-http --test retry --test rate_limit`. Expected: FAIL.
- [ ] **Step 3: Implement** the status check inside `reset_delay`, once, for both callers.
- [ ] **Step 4: Run** `cargo test -p postit-http` and `cargo test -p postit-agent-telegram -p postit-agent-discord -p postit-agent-slack`. Expected: PASS.
- [ ] **Step 5: Commit** `fix(http): read rate-limit windows only on a 429`

### Task 4: Two new measures, and Telegram's count

**Files:**
- Create: `core/src/validation/mastodon.rs`
- Modify: `core/src/{format.rs,validation/text.rs}`, `drafter/src/prompt.rs` (`measure_unit`), `agents/telegram/src/descriptor.rs`, `docs/plans/2026-11-01-c3-telegram-agent-deferred.md`
- Modify: `web/src/components/kit/textMeasure.ts`, the shared vectors
- Test: `core/src/validation/text.rs` (unit), `web/src/components/kit/textMeasure.test.ts`, `agents/telegram/tests/publish.rs`

**Interfaces:**
- Produces: `TextMeasure::{CodePoints, MastodonWeighted}`, on the wire `code_points` and `mastodon_weighted`; `pub fn mastodon_weighted(text: &str) -> u32`.

The Mastodon count is the number of grapheme clusters after these replacements. The rule errs on one side only: it may count too much, never too little.

- A token runs from `http://` or `https://` to the next whitespace. It is **clear** when all of this holds: it is at most 2,000 characters long; it starts the text or follows whitespace, `(`, or `"`; the scheme is lowercase; the host is clear (next point), with an optional port from 1 to 65535; the rest is empty or starts with `/` or `?` and uses only `A-Z a-z 0-9 / _ - . = & ? % + ~ #`, and `@` directly after a `/`, after trailing `. , ! ? ; : ' " ) ] }` are taken off; and it then ends in a letter, a digit, or `/`.
- A host is clear when it has 2 to 5 labels joined by single dots; each label is ASCII letters, digits, and hyphens, does not start or end with a hyphen, and does not start with `xn--`; the last label is in a fixed list of about 60 common top-level domains (`COMMON_TLDS`, a constant beside the function); and it is not a two-label public suffix, meaning `co`, `com`, `net`, `org`, `gov`, `edu`, `ac`, `ne`, `or`, or `go` before a two-letter domain. Mastodon 5.0 and the versions before it use different link grammars, and outside these bounds at least one of them may see no link. `@` is safe after a `/` because both allow it in a path and no mention starts there.
- A clear token counts 23, and the characters taken off its end count as themselves.
- Any other `http://` or `https://`, in any letter case and anywhere in the text, leaves the text as it is and adds 12. That is the most a server can add: it replaces at least the 11 characters of `http://a.co` by 23.
- `@user@domain` counts as `@user` when it starts the text or follows whitespace or `(`, `user` is `[A-Za-z0-9_]+`, `domain` is ASCII words joined by `.` or `-`, and after it come the end, whitespace, or one of `. , ! ? ; : ) " '` followed by whitespace or the end. Anything else counts in full.

- [ ] **Step 1: Write the failing vectors,** shared by Rust and TypeScript

| Text | `mastodon_weighted` |
|---|---|
| `hello` | 5 |
| `👩‍👩‍👧` | 1 |
| `https://example.com/a/very/long/path/that/goes/on` | 23 |
| `(https://example.com/x).` | 26 |
| `see example.com` | 15 |
| `https://example.com。あと` | 34 |
| `https://foo.invalidtld/x` | 36 |
| `HTTPS://EXAMPLE.COM` | 31 |
| `https://medium.com/@ann/how-we-grew` | 23 |
| `https://mastodon.social/@ann@example.social` | 55 |
| `https://a..com/abcdefghijklmnopqrstuvwxyz` | 53 |
| `https://-a.com/x` | 28 |
| `https://example.com:99999/x` | 39 |
| `https://a.b.c.d.e.com/x` | 35 |
| `https://co.uk/x` | 27 |
| `@ann@example.social hi` | 7 |
| `@ann@пример.рф` | 14 |
| `mail@ann@example.social` | 23 |

  `code_points`: `👩‍👩‍👧` is 5, `é` typed as two code points is 2, `a` is 1. The web test adds `overflowStart` with a clear link across the limit: the link is marked whole.

- [ ] **Step 2: Write the failing Telegram test.** `text_of_4096_emoji_is_accepted` and `text_of_4097_emoji_is_refused`. A caption of 513 emoji is still refused.
- [ ] **Step 3: Run** `cargo test -p postit-core validation` and `pnpm exec vitest run src/components/kit/textMeasure.test.ts`. Expected: FAIL.
- [ ] **Step 4: Implement** in both languages. Telegram's text format moves to `CodePoints`; its captions keep `Utf16Units`. The drafter's wording is in part 2.
- [ ] **Step 5: Mark the C3 deferred entry** half resolved: text done here, captions wait for the probe in this plan's `-verification-deferred.md`.
- [ ] **Step 6: Regenerate** the API clients. **Run** `cargo test -p postit-core -p postit-agent-telegram -p postit-drafter --lib --tests -- --test-threads=3` and `pnpm exec vitest run src/components/kit`. Expected: PASS.
- [ ] **Step 7: Commit** `feat(core): count text the way Telegram and Mastodon do`

### Task 5: Limits per account, in the engine

**Files:**
- Modify: `core/src/{receipt,descriptor}.rs`, `core/src/agent/client.rs`, every `impl AgentClient` (discord, email, mock, slack, telegram, `agent-kit/tests/support/echo.rs`, the test doubles)
- Modify: `data/src/accounts.rs`, the migration (`connected_accounts.formats JSONB`), `oauth/src/{service,connect,manage,import}.rs`, `api/src/routes/accounts.rs:522`, `publishing/src/{service,worker}.rs`, `agent-kit/src/testkit/conformance/checks.rs`, `agents/mock/src/script.rs`
- Test: `core/src/descriptor.rs` (unit), `oauth/tests/{connect,manage,import,bound_client}.rs`, `publishing/tests/{service,publish}.rs`

**Interfaces:**
- Produces: `formats: Option<Vec<FormatSpec>>` on `AccountInfo`, `DiscoveredAccount`, and `postit_data::accounts::Account`. The first two lose `Eq`.
- Produces: `AgentDescriptor::check_formats(&[FormatSpec]) -> Result<(), DescriptorError>`, taken out of `validate`; `AgentDescriptor::with_account_formats(&self, Option<&[FormatSpec]>) -> AgentDescriptor`, the one function that builds the effective descriptor.
- Produces: `AgentClient::validate(&self, variant: &Variant, assets: &[MediaAsset], formats: &[FormatSpec])`; `PublishRequest.formats: &'a [FormatSpec]`.
- Produces: `AccountRepo::set_formats(conn, scope, id, Option<&[FormatSpec]>)`; the mock's `set_formats(Option<Vec<FormatSpec>>)`, used by its discovery and its `account_info`.

- [ ] **Step 1: Write the failing tests**

  - `connect_saves_formats`; `reconnect_replaces_formats`; `import_saves_formats`; `check_refreshes_formats`; `check_clears_formats_to_null`.
  - `broken_formats_keep_the_old_value`: a list that `check_formats` refuses is not saved and logs a warning.
  - `unreadable_stored_formats_count_as_none`: a row holding `{"v": 0}` still binds a client with the agent's own formats.
  - `bound_descriptor_carries_the_account_formats`.
  - `create_job_uses_the_account_limit` and `worker_revalidates_against_the_account_limit`: text of 600 characters passes with a saved limit of 1,000 and fails with 500.
  - `agent_receives_the_account_formats`, in `validate` and in `publish`.

- [ ] **Step 2: Run** `cargo test -p postit-oauth -p postit-publishing formats -- --test-threads=3`. Expected: FAIL.
- [ ] **Step 3: Implement.** Agents other than Mastodon ignore the new parameter.
- [ ] **Step 4: Run** `cargo test -p postit-core -p postit-agent-kit -p postit-oauth -p postit-publishing -- --test-threads=3`, `cargo test -p postit-data --test accounts -- --test-threads=3`, and the five agent crates' tests. Expected: PASS.
- [ ] **Step 5: Commit** `feat(accounts): keep each account's own limits`

### Task 6: Limits per account, in the drafter and the web

**Files:**
- Modify: `drafter/src/generate.rs` (`Target`, the brief, the check), `api/src/dto_accounts.rs` (`AccountDto.formats`, null when the agent's apply)
- Modify: `web/src/features/compose/{useTargetInfo.ts,SharedCounters.tsx}`
- Test: `drafter/tests/generate.rs`, `api/tests/accounts.rs`, `web/src/features/compose/SharedCounters.test.tsx`

**Interfaces:**
- Consumes: `with_account_formats` (Task 5).

- [ ] **Step 1: Write the failing tests**

  - `prompt_states_the_account_limit` and `draft_is_checked_against_the_account_limit`: a saved limit of 1,000 is in the prompt, and an answer of 600 characters needs no repair.
  - `account_answer_carries_formats`: the list, or null.
  - Web: two accounts of one platform with limits 500 and 1,000 show two counters named by account. With one limit they show the platform name once, as today.

- [ ] **Step 2: Run** `cargo test -p postit-drafter --test generate -- --test-threads=3` and `pnpm exec vitest run src/features/compose/SharedCounters.test.tsx`. Expected: FAIL.
- [ ] **Step 3: Implement,** and regenerate the API clients. `useTargetInfo` prefers `account.formats` to the descriptor's.
- [ ] **Step 4: Run** the same commands, `cargo test -p postit-api --test accounts -- --test-threads=3`, and `pnpm exec vitest run src/features/compose`. Expected: PASS.
- [ ] **Step 5: Commit** `feat(compose): count against the account's own limit`

### Task 7: The agent's reason reaches the user

**Files:**
- Modify: `core/src/error.rs` and every place that builds the three variants (about 135, `reason: None` unless said otherwise)
- Modify: `publishing/src/outcome.rs` (`last_error`), `oauth/src/error.rs`, `api/src/{error,dto_publishing}.rs`
- Modify: `web/src/features/queue/DeliveryRow.tsx`, `web/src/features/accounts/connect/CredentialsStep.tsx`, `web/src/api/errors.ts`
- Test: `core/src/error.rs` (unit), `publishing/tests/publish.rs`, `oauth/tests/{connect,leak}.rs`, `api/tests/{accounts,publishing_leak}.rs`, `web/src/features/queue/DeliveryRow.test.tsx`, `web/src/features/accounts/connect/ConnectPage.test.tsx`

**Interfaces:**
- Produces: `reason: Option<Message>` on `AgentError::{InvalidCredentials, Authentication, AccountUnreachable}`; `AgentError::reason(&self) -> Option<&Message>`, which also answers the first `agent_rule` message of a `Validation`.
- Produces: `last_error` JSON `{code, class, message?: {key, en}}`; `LastErrorDto.message: Option<Message>`; `AccountError::CredentialsInvalid { field, missing_scopes, reason }`; extension `message` on `credentials_invalid`.

- [ ] **Step 1: Write the failing tests**

  - `reason_of_each_variant`: the three variants, `Validation`, and `None` for all others.
  - `last_error_keeps_the_reason`, and it has no `message` key without one.
  - `credentials_invalid_carries_the_reason`.
  - `platform_text_reaches_nobody`: `PLANTED-7f3a` in every free-text field of every `AgentError` appears in no delivery answer, account answer, or connect answer.
  - Web: the row shows the message in place of the class text, and today's text without one. The connect form shows the message at the named field.

- [ ] **Step 2: Run** `cargo test -p postit-core error` and `pnpm exec vitest run src/features/queue/DeliveryRow.test.tsx`. Expected: FAIL.
- [ ] **Step 3: Implement.** Web text goes through `agentText`, as other agent messages do. Regenerate the API clients.
- [ ] **Step 4: Run** `cargo test -p postit-core -p postit-publishing -p postit-oauth -- --test-threads=3`, `cargo test -p postit-api --test accounts --test publishing --test publishing_leak -- --test-threads=3`, and `pnpm exec vitest run src/features/queue src/features/accounts`. Expected: PASS.
- [ ] **Step 5: Commit** `feat(publishing): show the agent's reason to the user`

### Task 8: Notices for photos that will shrink

**Files:**
- Create: `core/src/validation/notice.rs`
- Modify: `core/src/format.rs`, `core/src/validation/engine.rs`, `agent-kit/src/declare.rs`, `publishing/src/{service,posts}.rs`, `api/src/dto_posts.rs`
- Modify: `web/src/components/kit/ViolationList.tsx` or a sibling `NoticeList.tsx`, `web/src/features/compose/ValidationSection.tsx`, `web/src/features/publish/PublishDialog.tsx`, `web/src/i18n/en-US/violations.json`
- Test: `core/src/validation/notice.rs` (unit), `publishing/tests/posts.rs`, `api/tests/posts.rs`, `web/src/features/compose/ValidationSection.test.tsx`, `web/src/features/publish/PublishDialog.test.tsx`

**Interfaces:**
- Consumes: `MediaAsset.animated` (Task 2), the effective descriptor (Task 5).
- Produces: `MediaRules.max_pixels: Option<u64>` and `.shrink_images: bool`, both `#[serde(default)]`.
- Produces: `pub struct PostNotice { pub code: NoticeCode, pub path: Option<String>, pub params: Map<String, Value> }`; `NoticeCode::ImageWillShrink` (`image_will_shrink`) with params `media_id`, `bytes`, `pixels`, `max_bytes`, `max_pixels` (the last two only when exceeded); `pub fn notices_for_target(input: &ValidationInput) -> Vec<PostNotice>`.
- Produces: `notices: Vec<PostNotice>` on `TargetCheck`, `TargetReport`, and `TargetReportDto`. `valid` ignores it.

- [ ] **Step 1: Write the failing tests**

  - `still_images_over_the_limit_are_noticed`: JPEG, PNG, and WebP, over bytes and over pixels, give one notice and no violation.
  - `animated_images_and_videos_stay_violations`: GIF, animated WebP, and animated PNG over the limit give `media_too_large`. Over `max_pixels` they give `media_dimensions` with `max_pixels`.
  - `without_shrink_images_nothing_changes`, and stored formats without the two fields still parse.
  - `other_rules_still_apply`: a wrong MIME type on an oversized image is a violation.
  - `a_check_with_only_notices_is_valid`, through the API.
  - Web: the composer's check and the dialog show "Photo 2 is 5.1 MB. … accepts up to 2 MB, so a smaller copy will be sent. The photo in your library is not changed.", in the dialog above the confirmation tick. A pixel limit has its own wording in megapixels.

- [ ] **Step 2: Run** `cargo test -p postit-core notice` and `pnpm exec vitest run src/features/publish/PublishDialog.test.tsx`. Expected: FAIL.
- [ ] **Step 3: Implement,** and regenerate the API clients. The platform's display name in the text comes from the API.
- [ ] **Step 4: Run** `cargo test -p postit-core`, `cargo test -p postit-publishing --test posts -- --test-threads=3`, `cargo test -p postit-api --test posts -- --test-threads=3`, and `pnpm exec vitest run src/features/compose src/features/publish`. Expected: PASS.
- [ ] **Step 5: Commit** `feat(publishing): tell the user when a photo will shrink`

### Task 9: Make the smaller copy

**Files:**
- Create: `core/src/image_shrinker.rs`, `media/src/shrink.rs`, `agent-kit/src/shrink.rs`
- Modify: `core/src/agent/context.rs`, `oauth/src/service.rs` (`AccountServiceDeps.shrinker`), `server/src/compose.rs`, `agent-kit/src/testkit/{context,fakes}.rs`, `config/src/{settings,loader}.rs`, `backend/config/default.toml`, `docs/configuration.md`
- Test: `media/tests/shrink.rs`, `agent-kit/src/shrink.rs` (unit)

**Interfaces:**
- Produces, in core:

```rust
#[async_trait]
pub trait ImageShrinker: Send + Sync {
    fn max_source_pixels(&self) -> u64;
    async fn shrink(&self, source: ImageSource<'_>, limits: ImageLimits) -> Result<PreparedImage, ShrinkError>;
}
pub enum ImageSource<'a> { Asset(&'a MediaAsset), Bytes(Bytes) }
pub struct ImageLimits { pub max_bytes: u64, pub max_pixels: Option<u64> }
pub struct PreparedImage { pub bytes: Bytes, pub mime: String, pub width: Option<u32>, pub height: Option<u32> }
pub enum ShrinkError { SourceTooLarge, Unreadable, DoesNotFit, Storage(MediaError) }
```

- Produces: `AgentContext.shrinker: Arc<dyn ImageShrinker>`; `postit_media::Shrinker::new(store: Arc<FsMediaStore>, max_source_pixels: u64)`; `MediaSettings.shrink_max_pixels`.
- Produces, in agent-kit: `shrink::violations(assets: &[MediaAsset], rules: &MediaRules, shrinker: &dyn ImageShrinker) -> Vec<Violation>`, an `agent_rule` at `media[i]` with "This image is too large to shrink. Upload a smaller version."; `shrink::error(ShrinkError) -> AgentError`, where `Storage` is retryable and the others are permanent.

- [ ] **Step 1: Write the failing tests**

  - `image_within_limits_is_sent_as_stored`: byte for byte, animated files included.
  - `large_jpeg_fits_both_limits`: a noisy 6000x4000 JPEG with 2,000,000 bytes and 10,000,000 pixels; the aspect ratio is within 1%.
  - `quality_goes_before_size`: an image that fits at a lower quality keeps its dimensions.
  - `rotation_is_applied`: orientation 6 comes out upright, and the answer's dimensions are the upright ones.
  - `rgb_profile_stays_and_a_cmyk_one_goes`; no EXIF, XMP, or comment in the output.
  - `opaque_alpha_becomes_a_jpeg`; `real_transparency_stays_a_png` with the same corner alpha.
  - `over_the_setting_is_refused` before it is decoded; `nothing_fits_fails` with a limit of 100 bytes.
  - `stored_file_is_untouched`: same SHA-256 before and after.
  - `one_at_a_time`: two calls at once never decode together.

- [ ] **Step 2: Run** `cargo test -p postit-media --test shrink`. Expected: FAIL.
- [ ] **Step 3: Implement** in `spawn_blocking` behind a semaphore of one, with the decoder limits the thumbnailer uses.
- [ ] **Step 4: Run** the same command, `cargo test -p postit-agent-kit`, and `cargo test -p postit-config`. Expected: PASS.
- [ ] **Step 5: Commit** `feat(media): make smaller copies of large photos`

### Task 10: Hold a post until its owner agrees

**Files:**
- Create: `publishing/src/smaller_copies.rs`
- Modify: the migration (`deliveries.smaller_copies_agreed UUID[] NOT NULL DEFAULT '{}'`, `smaller_copies_asked_at TIMESTAMPTZ`, the `parked_reason` check), `core/src/delivery.rs`, `data/src/publishing/{deliveries,jobs}.rs`, `publishing/src/{service,worker,error}.rs`, `api/src/{error,dto_publishing}.rs`, `api/src/routes/publishing.rs`
- Test: `core/src/delivery.rs` (unit), `data/tests/publishing_actions.rs`, `publishing/tests/smaller_copies.rs`, `api/tests/publishing.rs`

**Interfaces:**
- Consumes: `notices_for_target` (Task 8).
- Produces: `ParkReason::SmallerCopyNotAgreed` (`smaller_copy_not_agreed`); `DeliveryEvent::SmallerCopiesAgreed`, the only event besides cancel that leaves it, to `pending`.
- Produces: `PublishInput.smaller_copies: Vec<(AccountId, MediaAssetId)>`; body field `smaller_copies: [{account_id, media_id}]`, default empty.
- Produces: `PublishingError::SmallerCopiesNotConfirmed(ValidationReport)`, answered `409 smaller_copies_not_confirmed` with the fresh check in `check`; `409 agreement_required` for a plain retry.
- Produces: `PublishingService::agree_smaller_copies(scope, delivery, photos: &[MediaAssetId], confirm: bool, audit) -> Result<Delivery, PublishingError>`; route `POST /api/v1/deliveries/{id}/agree-smaller-copies`, body `{confirm, media_ids}`.
- Produces: `DeliveryDto.smaller_copies: Vec<PostNotice>`, the notices without agreement, for a pending or parked delivery.

- [ ] **Step 1: Write the failing tests**

  - `only_an_agreement_leaves_the_reason`: `Unpark` and `UserRetry` are refused from it; cancel works.
  - `unlisted_photo_is_refused_with_the_fresh_check`; `listed_photo_is_saved_as_agreed`, per account; a listed photo that needs no shrinking is ignored; a dry run needs no list.
  - `lowered_limit_parks_and_sends_nothing`: the mock's saved limit drops after confirming. No agent call, no attempt counted, and the reserved quota is given back.
  - `lower_again_does_not_ask_again`; `dry_run_is_not_held`; `the_sweep_never_resumes_it`, also when the limit rises.
  - `agreeing_before_the_due_time_publishes_on_time`; `agreeing_three_days_late_publishes_at_once`.
  - `agreeing_covers_only_the_photos_shown`: a second photo that began to shrink meanwhile parks the delivery again.
  - API: `confirm: false` is `400 confirmation_required`; `view` and `edit` delegates get `403`; a `publish` delegate outside the account limit gets `404`; a plain retry is `409 agreement_required`.

- [ ] **Step 2: Run** `cargo test -p postit-publishing --test smaller_copies -- --test-threads=3`. Expected: FAIL.
- [ ] **Step 3: Implement.** The worker compares after `revalidate` and before `start_remote`. An agreement sets `next_attempt_at` to now only when the delivery is parked. Regenerate the sqlx cache and the API clients.
- [ ] **Step 4: Run** `cargo test -p postit-core delivery`, `cargo test -p postit-publishing -- --test-threads=3`, `cargo test -p postit-data --test publishing_actions --test publishing_sweep --test schema -- --test-threads=3`, and `cargo test -p postit-api --test publishing --test posts -- --test-threads=3`. Expected: PASS.
- [ ] **Step 5: Commit** `feat(publishing): hold a post until its owner agrees to a smaller copy`

### Task 11: Ask early, and agree in the web client

**Files:**
- Modify: `core/src/notification.rs` (`ALL` becomes 16), the migration's notification kinds, `publishing/src/{smaller_copies,preflight,notices}.rs`, `data/src/publishing/sweep.rs`, `notify/src/` (email and push texts), `api/src/dto_notifications.rs`
- Modify: `web/src/features/publish/{PublishDialog.tsx,queries.ts}`, `web/src/features/queue/{DeliveryRow.tsx,DeliveryActions.tsx,deliveryStates.ts,jobQueries.ts}`, `web/src/features/{me/notificationKinds,notifications/links}.ts`, `web/src/i18n/en-US/{queue,publish,notifications,me}.json`
- Test: `publishing/tests/preflight.rs`, `notify/tests/{email,push}.rs`, the web tests beside those files

**Interfaces:**
- Consumes: Task 10.
- Produces: `NotificationKind::SmallerCopyQuestion` (`smaller_copy_question`), carrying `DeliveryNotice`, default-on for the same channels as `delivery_parked`.
- Produces: `Sweep::unasked_due_deliveries(conn, until: DateTime<Utc>, after: Option<(DateTime<Utc>, DeliveryId)>, limit: i64) -> Result<Vec<(DateTime<Utc>, DeliveryId)>, DataError>`: `pending`, live, due by `until`, `smaller_copies_asked_at IS NULL`, ordered by `(next_attempt_at, id)` and starting after `after`.
- Produces: `actionsFor(...).agree: boolean`, true for a delivery with entries in `smaller_copies`. `retry` is false when parked for this reason.

- [ ] **Step 1: Write the failing engine tests**

  - `question_is_asked_within_the_hour`: for an account checked in this run, and for one checked 20 minutes earlier.
  - `question_is_asked_once`: three runs, one notification. `nothing_to_ask_sends_nothing` and leaves the stamp empty, so a limit that drops 10 minutes later still asks.
  - `nothing_to_ask_hides_nobody`: with a page of 2 and three deliveries that need no question, the fourth, which does, is asked about in the same run.
  - `asking_calls_no_platform`: only `check` calls reach the mock.
  - `parking_after_the_question_still_notifies` with `delivery_parked`.

- [ ] **Step 2: Write the failing web tests**

  - The dialog sends exactly the photos whose notice it shows. Unticking an account drops its photos.
  - `409 smaller_copies_not_confirmed` replaces the shown check with the one in the answer and clears the tick. Nothing is sent again by itself.
  - The job page shows "Send smaller copy" with the photos and sizes and no Retry. Confirming posts the listed `media_ids`. A `view` or `edit` delegate sees no button.
  - The notification links to the job page.

- [ ] **Step 3: Run** `cargo test -p postit-publishing --test preflight -- --test-threads=3` and `pnpm exec vitest run src/features/publish src/features/queue`. Expected: FAIL.
- [ ] **Step 4: Implement.** The question pass runs after the account checks in `run_preflight` and reads page after page until one is empty. A delivery with nothing to ask keeps an empty stamp, so a single page would list the same rows in every run and never reach the later ones. Regenerate the sqlx cache and the API clients.
- [ ] **Step 5: Run** the same commands, `cargo test -p postit-notify -- --test-threads=3`, `cargo test -p postit-api --test notifications -- --test-threads=3`, and `pnpm exec vitest run src/features/me src/features/notifications src/i18n`. Expected: PASS.
- [ ] **Step 6: Commit** `feat(publishing): ask before sending a smaller copy`

### Task 12: Resume after a daily limit

**Files:**
- Modify: `config/src/{settings_publishing,loader}.rs`, `backend/config/default.toml`, `docs/configuration.md`, `data/src/publishing/sweep.rs`, `core/src/{delivery,notification}.rs`, `publishing/src/{sweep,worker,notices}.rs`, `api/src/{dto_publishing,testkit}.rs`, `notify/src/`
- Modify: `web/src/features/queue/DeliveryRow.tsx`, `web/src/i18n/en-US/{queue,notifications}.json`
- Test: `data/tests/publishing_sweep.rs`, `publishing/tests/sweep.rs`, `notify/tests/email.rs`, `api/tests/publishing.rs`, `web/src/features/queue/DeliveryRow.test.tsx`

**Interfaces:**
- Produces: `PublishingSettings.quota_grace: Duration`; `UnparkInput.quota_grace`; `pub struct ParkGrace { pub park: TimeDelta, pub quota: TimeDelta }` and `pub fn resumes_at(reason: ParkReason, parked_until: Option<DateTime<Utc>>, scheduled_at: DateTime<Utc>, now: DateTime<Utc>, grace: ParkGrace) -> Option<DateTime<Utc>>` in core: `parked_until` when the reason is quota, it is at most `grace.quota` after `scheduled_at`, and `now` is at most `grace.park` after it.
- Produces: `resumes_at` on `DeliveryNotice` and `DeliveryDto`.

- [ ] **Step 1: Write the failing tests**

  - `quota_resumes_twenty_hours_late` and `quota_at_twenty_five_hours_asks_the_owner`, once.
  - `quota_at_exactly_twenty_four_hours_resumes`: due at 00:00 UTC and parked until the next midnight, it resumes in a sweep 40 seconds after that.
  - `quota_after_an_outage_asks_the_owner`: `parked_until` was in time, but the sweep comes an hour after it.
  - `limit_met_again_keeps_the_first_due_time`: park, resume, and park again, three days in a row. It resumes only while `parked_until` is within 24 hours of the job's `scheduled_at`, then asks.
  - `rescheduled_job_counts_from_its_new_time`.
  - `other_reasons_keep_fifteen_minutes`: each of them, 20 minutes late, asks.
  - `resumes_at_is_set_exactly_when_it_will_resume`: a table over reason, time, and grace, compared with what `Sweep::unpark` does.
  - Web and email: with `resumes_at`, the text gives the time in the reader's zone and says the post can be canceled until then. Without it, it says the post waits for the owner.

- [ ] **Step 2: Run** `cargo test -p postit-data --test publishing_sweep -- --test-threads=3`. Expected: FAIL.
- [ ] **Step 3: Implement.** In `Sweep::unpark`, both the SQL filter and the `stale` test depend on the reason. A quota delivery is stale when `resumes_at` answers `None`, and the SQL filter says the same: `parked_until` more than `quota_grace` after `publish_jobs.scheduled_at`, or more than `park_grace` before now. The time of the sweep is never compared with `scheduled_at`. The other reasons count `park_grace` from `next_attempt_at` as today. Regenerate the sqlx cache and the API clients.
- [ ] **Step 4: Run** the same command, `cargo test -p postit-publishing --test sweep --test checks -- --test-threads=3`, `cargo test -p postit-notify -- --test-threads=3`, `cargo test -p postit-api --test publishing -- --test-threads=3`, `cargo test -p postit-config`, and `pnpm exec vitest run src/features/queue`. Expected: PASS.
- [ ] **Step 5: Commit** `feat(publishing): resume a post when its daily limit resets`

### Task 13: Repeats after a lost answer

**Files:**
- Modify: `core/src/agent/client.rs`, the migration (`deliveries.risk_accepted BOOLEAN NOT NULL DEFAULT FALSE`), `data/src/publishing/{deliveries,sweep}.rs`, `publishing/src/{worker,reconcile}.rs`, `agent-kit/src/testkit/conformance/checks.rs`, `agents/mock/src/{client,script}.rs`
- Test: `publishing/tests/{processing,publish}.rs`, `data/tests/publishing_deliveries.rs`

**Interfaces:**
- Produces: `ReconcileOutcome::TooEarly { until: DateTime<Utc> }`; `pub struct EarlierAttempt { pub started_at: DateTime<Utc>, pub risk_accepted: bool }`; `PublishRequest.earlier_attempt: Option<EarlierAttempt>`; `ReconcileRequest.unknown_since: DateTime<Utc>`; `known_posts: &'a [String]` on both requests, empty in `PublishRequest` unless `earlier_attempt` is set. `ReconcileRequest.attempted_at` becomes the start of the first attempt whose outcome was unknown.
- Produces: `AttemptRepo::first_unknown(conn, DeliveryId) -> Result<Option<DateTime<Utc>>, DataError>`: the earliest attempt that ended unknown or never finished, the current one left out.
- Produces: `DeliveryRepo::known_posts(conn, account: AccountId, except: DeliveryId, since: DateTime<Utc>) -> Result<Vec<String>, DataError>`: the `remote_id` of every other delivery to the account whose `state_changed_at` is at or after `since`. The engine passes the first unknown attempt's start minus one hour, which covers clock differences between the server and postit.
- Produces: the mock's scripted `TooEarly` answer, and a record of the requests it received.

- [ ] **Step 1: Write the failing tests**

  - `too_early_asks_again_at_its_time`: at `until` when that is before the usual delay, else after the usual delay. The attempt count and the state do not change.
  - `unknown_since_is_when_the_state_began`, not the attempt's start.
  - `retry_after_absent_names_the_first_unknown_attempt`; a retry after a plain `Transport` failure names none.
  - `an_expired_lease_counts_as_unknown`.
  - `reconcile_looks_back_to_the_first_unknown_attempt`, after a second attempt that also ended unknown.
  - `accepted_risk_covers_one_attempt`: it is true for the attempt after the owner's retry with the acknowledgment. It stays when that attempt ends before any remote call, and is false after one that reached the platform or lost its lease.
  - `late_success_still_publishes_once`.
  - `known_posts_are_the_accounts_other_posts`: a post of another delivery to the account is listed, in reconcile and in the repeat. The delivery's own post, another account's, and one from two hours before the attempt are not.

- [ ] **Step 2: Run** `cargo test -p postit-publishing --test processing -- --test-threads=3`. Expected: FAIL.
- [ ] **Step 3: Implement.** `TooEarly` reuses `Verdict::Retry(Some(until))` with the earlier of the two times. It never reaches the `processing_timeout` branch. In the conformance suite, `idempotency` gives each key its own text (the sample's with a number added), because lost posts from other checks stay on the fake platform and an agent that looks posts up by content cannot tell equal ones apart. After a loss the suite also accepts `TooEarly`.
- [ ] **Step 4: Run** `cargo test -p postit-publishing -- --test-threads=3`, `cargo test -p postit-data --test publishing_deliveries --test publishing_actions -- --test-threads=3`, and `cargo test -p postit-agent-kit -p postit-agent-mock`. Expected: PASS.
- [ ] **Step 5: Commit** `feat(publishing): tell the agent about an earlier lost attempt`

### Task 14: Private hosts and link cards

**Files:**
- Create: `agent-kit/src/link_card.rs`
- Modify: `core/src/agent/context.rs` (`HttpHandles.web_pages`), `http/src/client.rs`, `agent-kit/src/{http,lib}.rs`, `agent-kit/src/testkit/context.rs`, `config/src/{settings,loader}.rs`, `backend/config/default.toml`, `docs/configuration.md` (lines 378 to 384), `server/src/compose.rs:164`, `oauth/src/testkit.rs`, `backend/Cargo.toml` (`encoding_rs = "0"`)
- Test: `agent-kit/tests/link_card.rs`, `http/tests/handles.rs`, `server/tests/agents.rs`

**Interfaces:**
- Produces: `AccountsSettings.allow_private_hosts: bool`; `agent_handles(standard, user_hosts: PublicClient, web_pages: PublicClient) -> HttpHandles`; `postit_agent_kit::web_pages(&HttpHandles) -> Result<&PublicClient, AgentError>`.
- Produces: `pub async fn link_card(http: &HttpHandles, url: &Url) -> Option<LinkCard>`; `pub struct LinkCard { pub title: String, pub description: String, pub picture: Option<Bytes> }`.

- [ ] **Step 1: Write the failing tests.** The parser and the fetch loop take the client as a parameter, so tests use a permissive one against wiremock.

  - `title_fallbacks`, `description_fallbacks`, `picture_fallbacks`: each step of part 5, and a relative `og:image`.
  - `declared_character_set_is_honored`: `windows-1252` in the header, and `shift_jis` in a `meta` tag.
  - `text_is_plain_and_trimmed`: entities decoded, whitespace collapsed, 300 and 1,000 characters.
  - No card for: no title, a non-HTML answer, a 404, a sixth redirect, a redirect loop, port 8443, an `ftp` link, or a page that takes over 10 seconds.
  - `page_is_read_up_to_one_mebibyte`: a title before the cut works, and the rest is not downloaded.
  - `failed_picture_gives_a_card_without_one`: 11 MiB, a timeout, and a 500.
  - `private_addresses_are_never_read`: a page, a redirect, and a picture on `127.0.0.1`, with `accounts.allow_private_hosts` off and on.
  - `log_has_no_page_content`: a planted string in the page is in no captured line.
  - `setting_opens_user_hosts_only`, through the composed server; `http` is still refused by the agents' own checks (Tasks 15 and 18).

- [ ] **Step 2: Run** `cargo test -p postit-agent-kit --test link_card`. Expected: FAIL.
- [ ] **Step 3: Implement.** Each redirect is a new request through the same client. No cookies, no credentials, and no retries.
- [ ] **Step 4: Run** the same command, `cargo test -p postit-http --test handles`, `cargo test -p postit-config`, and `cargo test -p postit-server --test agents -- --test-threads=3`. Expected: PASS.
- [ ] **Step 5: Commit** `feat(agent-kit): read a page's title and picture for link cards`

### Task 15: Bluesky crate, descriptor, and connection

**Files:**
- Create: `agents/bluesky/{Cargo.toml,assets/icon.png}`, `agents/bluesky/src/{lib,descriptor,credentials,session,api}.rs`, `agents/bluesky/src/client.rs` (connection half), `agents/bluesky/tests/{common/mod,connect}.rs`
- Modify: `backend/Cargo.toml` (workspace members and dependency)

**Interfaces:**
- Consumes: reasons (Task 7), `max_pixels` and `shrink_images` (Task 8), `web_pages` (Task 14).
- Produces: `BlueskyAgent::new(clock: Arc<dyn Clock>) -> BlueskyAgent`, `with_video_host(self, Url)` for tests; `Session { did, access, refresh, host: Url }`; `Api::{get, post}` with every platform error mapped by the spec's table.

- [ ] **Step 1: Write the failing tests** against wiremock, with `allow_private` clients

  - `descriptor_matches_the_spec`: the format table, 2,000,000 and 300,000,000 bytes, 600,000 ms, `shrink_images`, option `no_link_preview`, no capabilities.
  - `handle_is_tidied`: `@Ann.bsky.social`, surrounding spaces, and U+202A, U+202C, U+2066, U+2069 are taken off; an email address is refused.
  - `account_password_is_refused_before_any_call` with the spec's message; `abcd-efgh-ijkl-mnop` passes.
  - `server_is_reduced_to_its_host`: `https://pds.example.com/xrpc/`, `PDS.example.com:8443`; `http://` is refused; the default is `bsky.social`.
  - `connect_uses_the_did`: a changed handle gives the same remote ID. The profile gives name and picture; without one the handle is the name.
  - `wrong_password_names_app_password`; `unreachable_server_names_server`.
  - `later_calls_go_to_the_real_server`: the DID document names a second mock server. A document without a service, or with an `http` one, falls back to the typed host. One that names a private address is refused by a strict client.
  - `expired_session_is_refreshed_once`, then one new sign-in, then `Authentication`. `two_calls_share_one_sign_in`. `new_password_starts_a_new_session`.
  - `account_check_always_calls`; takedown, suspension, and deactivation are `AccountUnreachable` with three messages.
  - `secrets_stay_out`: password, tokens, and service token in no log, error, or `Debug` output.

- [ ] **Step 2: Run** `cargo test -p postit-agent-bluesky`. Expected: FAIL.
- [ ] **Step 3: Implement.** Sessions live in the agent, keyed by server, account, and a SHA-256 of the password, behind one lock per key. The guide names Settings, Privacy and security, App passwords, and says how to delete one.
- [ ] **Step 4: Run** the same command. Expected: PASS.
- [ ] **Step 5: Commit** `feat(bluesky): connect an account with an app password`

### Task 16: Bluesky posts

**Files:**
- Create: `agents/bluesky/src/{facets,compose,video}.rs`, `agents/bluesky/tests/{publish,video}.rs`
- Modify: `agents/bluesky/src/client.rs`

**Interfaces:**
- Consumes: Task 15; `shrink::{violations, error}` and `ctx.shrinker` (Task 9); `link_card` (Task 14).
- Produces: `record_key(DeliveryId) -> String`; `find_facets(&str) -> Vec<RawFacet>` with UTF-8 byte ranges; the full `AgentClient`.

- [ ] **Step 1: Write the failing text and post tests**

  - `record_key_is_a_tid`: matches `^[234567abcdefghij][234567a-z]{12}$`, is the same for the same delivery, and carries the ID's own time to within a millisecond. It differs for 10,000 fixed IDs one millisecond apart, and for two fixed IDs of the same millisecond with different random bits. Do not test many IDs of one millisecond: a key has only about a million values for each, so some would collide.
  - `facet_ranges_are_bytes`: with emoji before the link. A link ends before `,`, `.`, `)`, and `。`, and keeps a balanced `(…)`. `#tag` keeps no trailing punctuation, and `#1` is no tag. `ann@example.com` is no mention.
  - `unknown_handle_stays_text`; `failure_to_resolve_posts_nothing` and is retryable.
  - `limits`: 301 graphemes, 3,001 bytes under 300 graphemes, and alt text of 2,001 characters are violations.
  - `image_post`: one to four images with alt text and `aspectRatio` in order. A rotated photo over 2,000,000 bytes goes out smaller, with the upright ratio of what was sent. Unknown dimensions send no ratio.
  - `link_card_is_made_once`: for the link field, else the first URL in the text; none with media or with `no_link_preview`; a card picture is at most 1,000,000 bytes; a failed card still posts.
  - `earlier_success_is_found_first`: the key exists, so the receipt is that record and nothing is uploaded.
  - `lost_answer`: `createRecord` times out. `getRecord` finds it: published. It answers `RecordNotFound`: a retry. It does not answer: `OutcomeUnknown`.
  - `refusal_for_a_taken_key_is_a_success`: the first `getRecord` finds nothing, `createRecord` answers `400`, and the second `getRecord` finds the record: published. When it finds nothing, the refusal stands, "Bluesky refused this post." A `500` for a taken key is published too. A `429` stays `RateLimited`.
  - `reconcile_is_found_or_absent`; `dry_run_makes_no_call`; `cancel_before_send_posts_nothing`; the error table, row by row.

- [ ] **Step 2: Write the failing video tests**

  - `service_token_audience`: `did:web:` and the real server's host with `com.atproto.repo.uploadBlob`, and `did:web:video.bsky.app` with `app.bsky.video.getUploadLimits`.
  - `video_is_streamed` with a known length; `job_is_saved_and_continued` on the next attempt; `lost_job_is_started_again`; `already_exists_with_a_file_is_success`.
  - `slow_job_ends_as_retryable` after 10 minutes of the test clock.
  - `cannot_upload_is_never_authentication`: `401` with `canUpload: false` is permanent with the email message; with no videos or bytes left today, or a file larger than what is left, it is `Quota` until the next midnight UTC.
  - `refused_service_token_is_renewed_once`, then `Transport`.
  - `failed_job`: a bad file is permanent, and a service failure is retried.

- [ ] **Step 3: Run** `cargo test -p postit-agent-bluesky`. Expected: FAIL.
- [ ] **Step 4: Implement.** `createRecord` is sent as `NonIdempotent`, and every answer to it but a success and a `429` is followed by `getRecord`. The video upload has a timeout of 30 minutes.
- [ ] **Step 5: Run** the same command. Expected: PASS.
- [ ] **Step 6: Commit** `feat(bluesky): publish text, images, video, and link cards`

### Task 17: Bluesky conformance, registration, and the engine

**Files:**
- Create: `agents/bluesky/tests/{conformance,live}.rs`, `server/tests/{bluesky_publish,bluesky_publish_logs}.rs`
- Modify: `server/{Cargo.toml,src/compose.rs,tests/agents.rs}`

**Interfaces:**
- Produces: feature `bluesky = ["dep:postit-agent-bluesky"]`, in `default`.

- [ ] **Step 1: Write the conformance tests** with samples image, text, carousel, and video, and `deduplicates: true`. The fault server is a small PDS that keeps records by key.
- [ ] **Step 2: Write the failing server tests**

  - `bluesky_is_registered`.
  - In `bluesky_publish.rs`, with real stored media: a text post is `published` with its `bsky.app` link. A photo over the limit, listed in `smaller_copies`, arrives under 2,000,000 bytes.
  - `lost_answer_that_landed` and `lost_answer_that_did_not` each end with exactly one record.
  - `refused_password_parks_with_the_reason`: the delivery answer has the agent's message, and a new app password for the same DID resumes the post.
  - `daily_video_limit_resumes`: it parks with `resumes_at` at midnight UTC, then publishes.
  - `private_server_needs_the_setting`: refused by default, accepted with `accounts.allow_private_hosts`.
  - `secrets_stay_secret`, in `bluesky_publish_logs.rs`, a binary of its own because it captures every log line, like `slack_publish_logs.rs`.

- [ ] **Step 3: Run** `cargo test -p postit-server --test agents --test bluesky_publish --test bluesky_publish_logs -- --test-threads=3`. Expected: FAIL.
- [ ] **Step 4: Register the agent** and add the feature to the `allow(unused_mut)` list.
- [ ] **Step 5: Write `live.rs`,** gated like Telegram's, reading `POSTIT_BLUESKY_HANDLE` and `POSTIT_BLUESKY_APP_PASSWORD`. It posts text with a link, a mention, and a tag; a large photo; a GIF under 2 MB; a video; and a link card. It sends the same key twice and prints the answer to the second. It prints every post's link.
- [ ] **Step 6: Run** `cargo test -p postit-agent-bluesky`, the command of Step 3, and `cargo check -p postit-server --no-default-features`. Expected: PASS, no warnings.
- [ ] **Step 7: Commit** `feat(bluesky): register the agent and publish through the engine`

### Task 18: Mastodon crate, descriptor, and connection

**Files:**
- Create: `agents/mastodon/{Cargo.toml,assets/icon.png}`, `agents/mastodon/src/{lib,descriptor,credentials,instance,api}.rs`, `agents/mastodon/src/client.rs` (connection half), `agents/mastodon/tests/{common/mod,connect}.rs`
- Modify: `backend/Cargo.toml`

**Interfaces:**
- Consumes: `formats` on accounts (Task 5), reasons (Task 7), `ResetHeader::DateTime` (Task 3), `MastodonWeighted` (Task 4).
- Produces: `MastodonAgent::new(clock: Arc<dyn Clock>) -> MastodonAgent`; `formats_from(instance: &Instance) -> Vec<FormatSpec>`; `Api` with every platform error mapped by the spec's table.

- [ ] **Step 1: Write the failing tests**

  - `descriptor_matches_the_spec`: the format table; 16 MiB and 33,177,600 pixels with `shrink_images`; 99 MiB and 8,294,400 pixels; `visibility` with its three labels, `content_warning`, and `sensitive`.
  - `server_is_reduced_to_its_host`: `mastodon.social`, `https://Mastodon.Social/@ann`, `https://mastodon.social/`, and spaces give one account; `http://` is refused.
  - `limits_come_from_the_instance`: 5,000 characters, 2 attachments (the carousel is 2 to 2), its sizes, pixel limits, and types. With 1 attachment there is no carousel.
  - `missing_or_absurd_values_fall_back`: null, 0, negative, and text; 10,000,000 characters becomes 100,000. Every result passes `check_formats`.
  - `old_server_is_refused` with "postit needs Mastodon 4.0 or later."
  - `each_scope_is_proven`: a `403` on any of the four checks names `access_token` with the spec's message. No status and no media is created.
  - `remote_id_has_the_server`; `check_refreshes_the_limits`.
  - `redirect_is_permanent` with the moved message; other `403` answers are `AccountUnreachable`; `429` waits for the written date.
  - `token_stays_out`, as in Task 15.

- [ ] **Step 2: Run** `cargo test -p postit-agent-mastodon`. Expected: FAIL.
- [ ] **Step 3: Implement.** The remote ID uses the `domain` of the instance answer. The guide names Preferences, Development, the four scopes, and how to delete the application.
- [ ] **Step 4: Run** the same command. Expected: PASS.
- [ ] **Step 5: Commit** `feat(mastodon): connect an account with an access token`

### Task 19: Mastodon posts

**Files:**
- Create: `agents/mastodon/src/{compose,lookup}.rs`, `agents/mastodon/tests/{publish,reconcile}.rs`
- Modify: `agents/mastodon/src/client.rs`

**Interfaces:**
- Consumes: Task 18; `earlier_attempt`, `unknown_since`, `known_posts`, and `TooEarly` (Task 13); `ctx.shrinker` and `shrink::*` (Task 9).
- Produces: `lookup::find(api, sent: &Sent, since: DateTime<Utc>, known: &[String]) -> Result<Lookup, AgentError>`; `enum Lookup { One(PublishReceipt), None, CannotTell }`, used by `publish` and by `reconcile`; the full `AgentClient`.

- [ ] **Step 1: Write the failing publish tests**

  - `text_post`: one `POST` with the delivery ID as `Idempotency-Key`; the receipt has ID and URL.
  - `media_post`: alt text, order, `sensitive`, and visibility; a `202` is polled until ready; the post never names an unfinished file.
  - `video_upload_is_continued` from the container reference, and uploaded again when the server answers `404`.
  - `content_warning_counts`: 450 characters with a warning of 100 is a violation at `options.content_warning` with 500, and passes with the account's 1,000.
  - `gif_over_921600_pixels` and alt text of 1,501 characters are violations.
  - `photo_shrinks_to_the_account_limit`: the limits in `PublishRequest.formats`, not the standard ones.
  - `slow_answer_sends_once`: exactly one `POST` to `/api/v1/statuses`, then `OutcomeUnknown`. A `500`, a `503`, and an unreadable `200` do the same.
  - `repeat_looks_first`: found is the receipt with no `POST`. Not found sends with the same key. Cannot tell gives `OutcomeUnknown` without a `POST`, and sends when `risk_accepted`.
  - `refused_post` has the spec's `422` message; `dry_run_makes_no_call`; `cancel_before_send_posts_nothing`; the error table, row by row.

- [ ] **Step 2: Write the failing reconcile tests**

  - `match_compares_source_warning_and_count`: trimmed text matches; a boost, another warning, or another attachment count does not; a warning that became the text matches.
  - `known_post_is_skipped`, in reconcile and before a repeat: an identical post listed in `known_posts` is no match, and with a second identical post the second one is the match.
  - `too_early_for_ten_minutes`: from `unknown_since`, also when the attempt began 25 minutes earlier. A post that landed is `Found` at once.
  - `absent_after_ten_minutes`, when the list reaches back 2 minutes before `attempted_at` or to the account's first post.
  - `two_matches` and `three_full_pages_too_new` are `Unresolvable`.

- [ ] **Step 3: Run** `cargo test -p postit-agent-mastodon`. Expected: FAIL.
- [ ] **Step 4: Implement.** The post request is `NonIdempotent` with a timeout of 2 minutes. Uploads have 10 minutes, and polling 10 more.
- [ ] **Step 5: Run** the same command. Expected: PASS.
- [ ] **Step 6: Commit** `feat(mastodon): publish posts and settle lost answers`

### Task 20: Mastodon conformance, registration, and the engine

**Files:**
- Create: `agents/mastodon/tests/{conformance,live}.rs`, `server/tests/{mastodon_publish,mastodon_publish_logs}.rs`
- Modify: `server/{Cargo.toml,src/compose.rs,tests/agents.rs}`

**Interfaces:**
- Produces: feature `mastodon = ["dep:postit-agent-mastodon"]`, in `default`.

- [ ] **Step 1: Write the conformance tests** with samples image, text, carousel, and video, and `deduplicates: true`. The fault server has two modes: with the key lock (4.6), and without it (4.5: a repeat during a running request posts twice).
- [ ] **Step 2: Write the failing server tests,** all against the server without the lock

  - `mastodon_is_registered`.
  - `server_limit_is_used_everywhere`: with 1,000 characters on the server, 800 pass the check route and publish. After the server drops to 500, a check refreshes the account and the check route refuses.
  - `lost_answer_that_landed`: `Found` in the first round, one status.
  - `same_text_from_two_jobs`: the first is published, and a minute later the second is lost without landing. It goes out after the wait, and each delivery has its own link.
  - `lost_answer_that_did_not`: no second `POST` in the first 10 minutes, then one, and one status in the end.
  - `post_that_appears_after_absent_is_found`: also 70 minutes later, past the key's life. One status.
  - `owner_retry_looks_first`: found sends nothing; several matches send, because the owner acknowledged the risk; the automatic retry in the same case stops as `outcome_unresolvable`.
  - `lowered_photo_limit_asks`: the question arrives within the hour, and agreeing publishes a copy under the new limit.
  - `private_server_needs_the_setting`; `secrets_stay_secret`, in `mastodon_publish_logs.rs`, as in Task 17.

- [ ] **Step 3: Run** `cargo test -p postit-server --test agents --test mastodon_publish --test mastodon_publish_logs -- --test-threads=3`. Expected: FAIL.
- [ ] **Step 4: Register the agent.**
- [ ] **Step 5: Write `live.rs`,** reading `POSTIT_MASTODON_SERVER` and `POSTIT_MASTODON_TOKEN`. It prints the server's version first, proves the scope checks create nothing, then posts with `private` visibility: text with a link and a mention, a large photo, a video, and a content warning. It sends one key twice in a row.
- [ ] **Step 6: Run** `cargo test -p postit-agent-mastodon`, the command of Step 3, and `cargo check -p postit-server --no-default-features`. Expected: PASS, no warnings.
- [ ] **Step 7: Commit** `feat(mastodon): register the agent and publish through the engine`

### Task 21: Documentation and branch finish

**Files:**
- Modify: `docs/contracts/01. vision and architecture.md` (lines 363, 372, 383), `docs/contracts/03. publishing roadmap.md` (lines 238, 283 to 305, 385 to 412, 509, 542, 689 to 696, 998, 1009, and the delivery routes and error codes near 181), `AGENTS.md`, `docs/configuration.md`, `docs/deployment.md` (line 260, "Tools"), `docs/deferred.md`, `docs/plans/2026-12-24-contracts-review-deferred.md`
- Create: `docs/plans/2026-12-25-c5-bluesky-mastodon-verification.md`, `docs/plans/2026-12-25-c5-bluesky-mastodon-verification-deferred.md`

- [ ] **Step 1: Update the contracts** with every point of the spec's "Documentation" section. Both "Open decision" notes on quota go. The parking rule says that the quota grace compares `parked_until` with the job's scheduled time. The media rule names its one exception, the page of a post's link. C5 records what was built. Then `rg -n "Open decision" "docs/contracts/03. publishing roadmap.md"` shows no note about quota.
- [ ] **Step 2: Mark contracts review entry 3 resolved,** naming this plan. Entries 4 and 5 stay open, so the file keeps its name.
- [ ] **Step 3: Update `AGENTS.md`:** the platforms and phases built, and the default-on features `bluesky` and `mastodon`. `docs/configuration.md`: the two features, the address policy with `web_pages` always strict, and what `ffmpeg` is for. `docs/deployment.md`: a native run needs `ffmpeg`, or it refuses videos.
- [ ] **Step 4: Write the two verification files** from the spec's "Left to the person". Each entry has the item, why an agent cannot do it, and its trigger.

  - `-verification.md`, before merging: reset the development database (`./db.sh drop development`, then start the server), because the migration changed and old uploads were not cleaned.
  - `-verification-deferred.md`, before G1: both live tests with a look at the posts, the downloaded photo and video searched for location data, the GIF on Bluesky, a Mastodon server older than 4.6 if there is one, and the Telegram caption of 1,024 emoji.

- [ ] **Step 5: Run the finishing checks.** Start the independent ones at the same time.

Run: `cargo fmt --check`, `cargo clippy --workspace --all-targets --all-features -- -D warnings`, `cargo xtask openapi --check`, `cargo test --workspace -- --test-threads=3` (once: the agent contract, the engine, and media changed for every platform), and, from `web/` in PowerShell, lint, the type check, and `pnpm exec vitest run src/features src/components/kit src/i18n`. From `mobile/`: `flutter analyze` and `flutter test test/ui`.
Expected: all pass. Fix every issue found, minor ones included. Only what cannot be fixed here goes to `docs/plans/2026-12-25-c5-bluesky-mastodon-deferred.md`.

- [ ] **Step 6: Commit** `docs: record C5 as built`
