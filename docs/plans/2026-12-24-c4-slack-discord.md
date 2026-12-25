# C4 Slack and Discord Agents Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Posts reach Slack and Discord channels through the engine, a blocked email campaign stops before its next batch, and address hashes get their own key.

**Architecture:** The two campaign fixes land first and stand alone. Each platform is then one agent crate modeled on `backend/crates/agents/telegram`, talking to one pasted webhook URL. The engine changes in one place only: a late success must still publish the delivery when its receipt has no post ID, which is always so for Slack, and when the delivery is already parked as `outcome_unresolvable`, which happens within seconds on a platform that cannot be asked.

**Tech Stack:** Rust 2024, sqlx on Postgres, reqwest through `postit-http`, wiremock, the `postit-agent-kit` conformance suite, Bash and PowerShell operator scripts.

**Spec:** `docs/specs/2026-12-24-c4-slack-discord-design.md`. Read it with this plan; its format, error, and finding tables are not repeated here.

**Deferred entries pulled in:** entries 1 and 2 of `docs/plans/2026-12-24-contracts-review-deferred.md` (Tasks 1 to 4). No other open entry in `docs/plans/` has C4 as its trigger. The older `docs/deferred.md` has one item for these agents, "Redaction matches raw URL text"; Tasks 7 and 10 satisfy it and Task 13 closes it.

## Global Constraints

- US English in code, comments, copy, commits, and keys.
- Agent crates depend on `postit-core`, `postit-http`, and `postit-agent-kit` only. Only `postit-http` builds clients.
- The webhook URL is the credential: it never appears in a log, span, error, `Debug` output, receipt, or API response. Every agent call uses `Sensitivity::Opaque`.
- A send is one attempt with `Idempotency::NonIdempotent` and `max_retry_after: Duration::ZERO`. `reconcile` returns `Unsupported`.
- Connecting or checking an account posts nothing.
- Discord: 2,000 UTF-16 units; at most 10 files; 20,971,520 bytes per file; 25,165,824 bytes per post; alt text at most 1,024 characters.
- Slack: 4,000 UTF-16 units for text posts, 3,000 with images; 1 to 10 images; 10,000,000 bytes each; alt text at most 2,000 characters; image URL TTL 365 days.
- `email.hash_key`: at least 32 bytes, required outside development, different from the media, email signing, and audit keys. Development value: `insecure-dev-only-email-hash-key-01`.
- One migration file: edit `backend/crates/data/migrations/0001_InitialSchema.sql` in place.
- Agents never run `vault pack` and never commit files from `!ref/vault/`.
- Cargo: run from `backend/` with `CARGO_TARGET_DIR=K:/cargo-target/postit`. Database tests take `DATABASE_URL` from `!ref/vault/development/postgres.env` with host `127.0.0.1`, and `-- --test-threads=3`. After changing a `query!`, run `db prepare`.
- Run only the tests a task names. The cheap whole-project checks are `cargo fmt --check` and `cargo clippy --workspace --all-targets --all-features -- -D warnings`.
- Commit trailer: `Co-Authored-By: <model that did the work> <noreply@anthropic.com>`.

## Review Focus

1. A webhook URL pasted with spaces, a trailing slash, an uppercase host, or `?wait=true` connects. (Tasks 7 and 10)
2. `#General`, `general`, and ` general ` in the same Slack workspace are one account, not three. (Task 10)
3. An image post with no text publishes on both platforms. (Tasks 8 and 11)
4. A text full of `&` near Slack's limit is refused before sending, never cut short in the channel. (Task 11)
5. A campaign blocked for two reasons stays blocked when only one clears. (Task 1)
6. `@here` or `<!channel>` typed in the text or the alt text of a Slack image post pings nobody. (Task 11)
7. A success that arrives after the delivery parked as `outcome_unresolvable` still publishes it, once. (Task 5)

## File Structure

| File | Responsibility |
|---|---|
| `backend/crates/publishing/src/{direct,worker,sweep}.rs`, `backend/crates/data/src/publishing/sweep.rs` | Fix 1 |
| `backend/crates/config/src/{settings,error,loader}.rs`, `backend/crates/data/src/email_hash.rs`, `backend/crates/api/src/email_links.rs`, `backend/crates/contacts/src/` | Fix 2 |
| `backend/crates/core/src/delivery.rs`, `backend/crates/data/src/publishing/deliveries.rs`, `backend/crates/publishing/src/worker.rs` | A late success is recorded without a post ID and after parking |
| `backend/crates/agent-kit/src/files.rs` | Resolving a variant's assets and streaming them as multipart parts, shared by Telegram and Discord |
| `backend/crates/agents/discord/src/{lib,descriptor,credentials,api,compose,client}.rs` | Discord agent |
| `backend/crates/agents/slack/src/{lib,descriptor,credentials,api,compose,client}.rs` | Slack agent |
| `backend/crates/server/tests/{discord_publish,slack_publish}.rs` | Each agent through the engine |

Before Task 1: create branch `c4-slack-discord` from `stage` and commit the spec and this plan there.

---

### Task 1: A blocked campaign stops and resumes

**Files:**
- Modify: `backend/crates/publishing/src/worker.rs:203` (`pre_send_checks`), `backend/crates/publishing/src/direct.rs:242` (`run_batch`), `backend/crates/publishing/src/sweep.rs:178`
- Modify: `backend/crates/data/src/publishing/sweep.rs` (`orphaned_direct`), the `.sqlx/` cache
- Test: `backend/crates/publishing/tests/direct.rs`, `backend/crates/data/tests/publishing_sweep.rs`; callers in `backend/crates/data/tests/publishing_direct.rs`

**Interfaces:**
- Produces: `pub(crate) async fn pre_send_checks(service, claimed) -> Result<Option<Checked>, JobError>`; `None` means the account no longer exists. The `publish_delivery` caller turns `None` into the same `JobError::Retry` it returns today.
- Produces: `Sweep::orphaned_direct(conn, now, grace, compiled_platforms: &[PlatformId], limit)`.

- [ ] **Step 1: Write the failing engine tests** in `publishing/tests/direct.rs`, with `fixture`, `start`, `run_batch`, `batch_jobs`, and `run_sweep`

  Each blocks a five-contact campaign (batch size 2) after its first batch, runs the queued batch, and asserts: 2 sends, 2 cap units, no new batch job, state `Processing`, 3 rows `queued` with no lease. It then ages the delivery as the `quiet` closure does, asserts the sweep queues nothing, clears the cause, ages it again, sweeps (`orphaned_direct == 1`), drains, and asserts 5 sends to 5 different addresses and state `Published`.

  - `live_switch_off_stops_the_campaign`: `AppSettingsRepo::set_live_publishing`.
  - `disabled_owner_stops_the_campaign`: `users.status = 'disabled'`.
  - `disabled_platform_stops_the_campaign`: `PlatformRepo::set_enabled`.
  - `two_causes_must_both_clear`: switch off and owner disabled; with only the owner active again, the sweep still queues nothing.
  - `switch_off_while_waiting_for_the_cap`: the cap of 3 is reached, the switch goes off, and the batch at the next local midnight claims nothing and spends no unit of the new day. With the switch on, the campaign finishes.

  Change `batch_whose_platform_is_gone_fails_the_campaign` to `batch_whose_platform_is_gone_waits`: the state stays `Processing`, both rows stay `queued`, no batch is queued, and no failure notice is sent. The contract (plan 03, campaign step 4) already asks for this.

- [ ] **Step 2: Write the failing sweep test** `orphaned_direct_skips_blocked_campaigns` in `data/tests/publishing_sweep.rs`

  For each of these, `orphans` is empty, and it lists the delivery again once undone: owner `disabled`; platform row `enabled = FALSE`; platform missing from `compiled_platforms`; `publishing.live` false; no `publishing.live` row at all.

  The existing `orphaned_direct` tests must first meet the new conditions, or they fail for the wrong reason. Neither data fixture writes `publishing.live`: insert it as `true` in the `orphan` helper and in `orphaned_direct_detected` (`publishing_sweep.rs`), and in `cap_reached_campaign_waits_and_resumes` (`publishing_direct.rs`). Every call passes `mastodon` as the compiled platform, the one that `common::account` creates (enabled by default); `publishing_sweep.rs` has a `platforms` helper for it, `publishing_direct.rs` does not. The owners are already `active`. `unpark` tests write the setting themselves, so do not put it in the shared `fixture`.

- [ ] **Step 3: Run them to verify they fail**

Run: `cargo test -p postit-publishing --test direct -- --test-threads=3`
Expected: the new tests FAIL with 5 sends instead of 2.

- [ ] **Step 4: Implement**

  In `run_batch`, call `pre_send_checks` after the state check and before `Sender::bind`. `None` or any `park` reason settles as `Blocked::Wait`. In `orphaned_direct`, join `users`, `connected_accounts`, and `platforms`, and use the predicates of `unpark` in the same file. Update both doc comments to list the five conditions.

- [ ] **Step 5: Refresh the cache and run the tests**

Run: `./db.sh prepare`, then `cargo test -p postit-publishing --test direct --test sweep -- --test-threads=3` and `cargo test -p postit-data --test publishing_sweep --test publishing_direct -- --test-threads=3`
Expected: PASS.

- [ ] **Step 6: Commit** `fix(publishing): stop a running campaign when sending is blocked`

### Task 2: `email.hash_key` keys every address hash

**Files:**
- Modify: `backend/crates/config/src/settings.rs` (`EmailSettings`, `DEVELOPMENT_KEYS`, validation at 1005-1078), `backend/crates/config/src/error.rs` (`SECRET_KEYS`), `backend/config/{default,development,qa,production}.toml`
- Modify: `backend/crates/contacts/src/{service,import}.rs`, `backend/crates/api/src/email_links.rs`, `backend/crates/api/src/testkit.rs`, `backend/crates/server/src/compose.rs` (`email_links`, `contacts`)
- Test: `backend/crates/config/src/loader.rs`, `backend/crates/config/tests/common/mod.rs`, `backend/crates/api/tests/{public_email,public_email_leak,contacts,contacts_leak}.rs`, `backend/crates/contacts/tests/{events,export,import,service}.rs`, `backend/crates/server/tests/{agents,d3_flow,dev_oauth,oauth,smoke,email_campaign}.rs`, `backend/crates/server/tests/campaign/mod.rs`

**Interfaces:**
- Produces: `EmailSettings.hash_key`, the same type as `signing_key`.
- Produces: `EmailLinks::new(signing_key: &[u8], hash_key: &[u8], base: Url) -> Result<Self, NotWebBase>`.
- Produces: `ContactsDeps.hash_key`, renamed from `signing_key`; `testkit::TEST_EMAIL_HASH_KEY`.

- [ ] **Step 1: Write the failing config tests**, next to the `email.signing_key` ones in `loader.rs`

  Outside development, startup is refused naming `email.hash_key` when it is missing, 31 bytes long, the development value, or equal to each of `media.signing_key`, `email.signing_key`, and `audit.pseudonym_key`. A type error on the key does not quote its value. Development loads with the shipped value.

- [ ] **Step 2: Write the failing behavior tests**

  - `unsubscribe_survives_a_new_signing_key` (`api/tests/public_email.rs`): a contact is created, then `EmailLinks` is rebuilt with another signing key and the same hash key. Its link answers 200, the contact is `unsubscribed`, and one suppression exists.
  - `import_keeps_an_unsubscribe_after_a_new_signing_key` (`server/tests/email_campaign.rs`): unsubscribe, delete the contact, change `email.signing_key` in the settings, rebuild the contact service through `compose`, and import the address. The contact is `unsubscribed`.
  - `old_links_stop_after_a_new_signing_key` (`email_links.rs` unit): `verify_unsubscribe` on a link from the old key is `None`.

- [ ] **Step 3: Run them to verify they fail**

Run: `cargo test -p postit-config hash_key`
Expected: compile error, no field `hash_key`.

- [ ] **Step 4: Implement**

  `EmailLinks` signs with one key and hashes in `unsubscribe_url` with the other. `compose` fails naming `email.hash_key` when it is unset, as it does for `email.signing_key`. Give every test configuration that sets an email signing key a different hash key of at least 32 bytes. In the TOML comments, say what each key does and that the hash key never changes. Afterwards `rg "signing_key" crates/contacts crates/data` finds nothing.

- [ ] **Step 5: Run the tests**

Run: `cargo test -p postit-config`, `cargo test -p postit-contacts -- --test-threads=3`, `cargo test -p postit-api --test public_email --test public_email_leak --test contacts --test contacts_leak -- --test-threads=3`, and `cargo test -p postit-server --test agents --test email_campaign -- --test-threads=3`
Expected: PASS.

- [ ] **Step 6: Commit** `fix(email): key address hashes with email.hash_key`

### Task 3: Refuse to start when the hash key changes

**Files:**
- Modify: `backend/crates/data/migrations/0001_InitialSchema.sql` (after `vault_state`), `backend/crates/data/src/{email_hash,error,advisory_lock}.rs`, the `.sqlx/` cache
- Modify: `backend/crates/server/src/lib.rs:102`
- Test: `backend/crates/data/tests/email_hash_state.rs` (new), `backend/crates/contacts/tests/service.rs`, `backend/crates/server/tests/smoke.rs`

**Interfaces:**
- Produces: `postit_data::email_hash::check_startup(pool: &PgPool, key: &[u8]) -> Result<(), DataError>`; `postit_data::email_hash::KEY_CHECK_LABEL: &str = "postit-email-hash-check-v1"`; `DataError::EmailHashKeyChanged`; `EMAIL_HASH_STATE_LOCK_KEY: i64 = 1_000_006`.
- Table: `email_hash_state (id BOOLEAN PRIMARY KEY DEFAULT TRUE CHECK (id), key_check BYTEA NOT NULL)`.

- [ ] **Step 1: Write the failing tests**

  - `first_start_records_the_key`: one row; a second call with the same key passes and the row is unchanged.
  - `changed_key_is_refused`: `EmailHashKeyChanged`; the row is unchanged, and the old key passes again. The message is `email.hash_key is not the key this database was created with; restore the original key`, and neither key appears in it.
  - `two_servers_starting_together_agree`: two concurrent calls with the same key both pass. With different keys, exactly one passes.
  - `key_check_label_is_not_an_address` (`backend/crates/contacts/tests/service.rs`): `parse_address(KEY_CHECK_LABEL)` is `None`. This is the whole guarantee that the stored value equals no address hash: the value is what `email_hash` would give for the label.
  - `changed_hash_key_refuses_to_start` (`smoke.rs`): `start` for `Role::Api` and for `Role::Worker` fails with that message after a first start with another key.

- [ ] **Step 2: Run them to verify they fail**

Run: `cargo test -p postit-data --test email_hash_state`
Expected: compile error, no `check_startup`.

- [ ] **Step 3: Implement**

  Model it on `vault_check_startup` in `data/src/vault.rs`: a transaction, the advisory lock, insert if empty, compare otherwise. The value is HMAC-SHA256 of `KEY_CHECK_LABEL` under the key, with a comment saying why the label has no `@`. Call it in every role, right after `check_vault_and_platforms`. When `email.hash_key` is unset, startup fails there naming it, with the same message as in `compose`; it never skips the check.

- [ ] **Step 4: Refresh the cache and run the tests**

Run: `./db.sh prepare`, then `cargo test -p postit-data --test email_hash_state --test vault_state -- --test-threads=3`, `cargo test -p postit-contacts --test service key_check -- --test-threads=3`, and `cargo test -p postit-server --test smoke -- --test-threads=3`
Expected: PASS.

- [ ] **Step 5: Commit** `feat(server): refuse to start when email.hash_key changes`

### Task 4: The key in the scripts, deployment files, and guides

**Files:**
- Modify: `vault.sh:213`, `vault.ps1:206`, `doctor.sh:191`, `doctor.ps1:180`
- Modify: `deploy/env/{qa,production}.env.example`, `docker/ci/docker-compose.smoke.yml:49`, the comments in `docker/docker-compose.{qa,production}.yml`
- Modify: `docs/configuration.md`, `docs/deployment.md`, `docs/security.md`
- Test: `tests/scripts/{lib,doctor,vault_init}.sh`

- [ ] **Step 1: Write the failing script tests**

  `lib.sh` writes `POSTIT__EMAIL__HASH_KEY` from a new `HASH_KEY` variable. `doctor.sh` adds the pair `HASH_KEY POSTIT__EMAIL__HASH_KEY` to `test_vault_and_signing_keys_outside_development` and the line to `test_double_quoted_values`. `vault_init.sh` expects the key in qa and production, not in development, and expects a second `init` on a vault that lacks only this key to add it and leave every other line unchanged.

- [ ] **Step 2: Run them to verify they fail**

Run: `bash tests/scripts/doctor.sh` and `bash tests/scripts/vault_init.sh`
Expected: FAIL naming `POSTIT__EMAIL__HASH_KEY`.

- [ ] **Step 3: Implement both halves of each script**, wherever `POSTIT__EMAIL__SIGNING_KEY` is generated or checked

- [ ] **Step 4: Update the deployment files and guides**

  `docs/deployment.md`: add the key to first boot and to the backup list. Move the "people who opted out would get mail" warning from the signing key to the hash key. Say that the signing key may be rotated, and that links in mail already sent then stop working. `docs/security.md` gets the same two sentences.

  `docs/configuration.md`: add the `POSTIT__EMAIL__HASH_KEY` row to the reference and to the startup checks table, name it in the list of later secrets, take "keying the stored address hashes" out of the signing key's row, and say in both rows which of the four keys must differ.

- [ ] **Step 5: Run the tests**

Run: `bash tests/scripts/run.sh`
Expected: `all script tests passed`.

- [ ] **Step 6: Commit** `feat(scripts): create and check email.hash_key`

### Task 5: Record a late success without a post ID, and after parking

A worker that outlives its lease and then hears "published" records that late. Today that success is lost in two cases, and the user, asked to settle the delivery, might send the post twice:

- The receipt has no ID, which is always so for Slack: `late_receipt` drops it.
- The delivery is already parked. The sweep queues the reconcile job to run at once, and an agent that answers `Unsupported` (Slack, Discord, Telegram) parks it as `outcome_unresolvable` within seconds. `record_late_receipt` accepts only `outcome_unknown`.

**Files:**
- Modify: `backend/crates/core/src/delivery.rs:290` (`transition`, and the doc comment of `ReconcileFound`), `backend/crates/data/src/publishing/deliveries.rs` (`Receipt` at 166, `record_late_receipt` at 679), `backend/crates/publishing/src/worker.rs:958` (`late_receipt`), the `.sqlx/` cache
- Test: the transition table in `core/src/delivery.rs`, `backend/crates/data/tests/publishing_deliveries.rs`, `backend/crates/publishing/tests/publish.rs`

**Interfaces:**
- Produces: `postit_data::publishing::Receipt { remote_id: Option<String>, remote_url: Option<String> }`.
- Produces: the transition `Parked(OutcomeUnresolvable)` + `ReconcileFound` → `Published`. Every other parked reason still refuses `ReconcileFound`.

- [ ] **Step 1: Write the failing tests**

  - `late_receipt_without_an_id_publishes` (data): an `outcome_unknown` delivery becomes `published` with `remote_id` null. A second late receipt returns `None` and changes nothing.
  - The transition table (core) gains the new row; the test that refuses every unlisted pair covers the other parked reasons.
  - `late_receipt_publishes_a_parked_unresolvable_delivery` (data): `parked` with `outcome_unresolvable` becomes `published`, `parked_reason` is null, and the receipt is stored. A second receipt returns `None`.
  - `late_receipt_leaves_other_states_alone` (data): a delivery that is `parked` for `account_needs_reconnect`, `canceled`, `pending` after the user's retry, or `failed` by the user's word returns `None` and is unchanged.
  - `late_success_after_parking_publishes` (publishing): hold the publish, expire the lease, run `Sweep::expired_in_flight`, and run the reconcile job for a post whose mock option `reconcile` is `unsupported`, so the delivery is `parked`. Then release the worker. The delivery is `published`, the notices are `delivery_parked` then `delivery_published`, and the platform saw one send. Run it with and without a post ID.
  - `late_success_without_an_id_publishes` (publishing): modeled on `stalled_worker_late_success_is_recorded_once`, with the mock returning a receipt without an ID. The delivery is `published`, one `DeliveryPublished` notice exists, and the platform saw one send.

- [ ] **Step 2: Run to verify they fail**

Run: `cargo test -p postit-publishing --test publish late_success -- --test-threads=3`
Expected: the new tests FAIL; the state is `outcome_unknown` without an ID, and `parked` after parking.

- [ ] **Step 3: Implement.** Remove the early return in `late_receipt`. In `record_late_receipt`, match `state = 'outcome_unknown' OR (state = 'parked' AND parked_reason = 'outcome_unresolvable')`, and set `parked_reason` and `parked_until` to null: the table's `CHECK` ties `parked_reason` to `parked`. Add the parked order to its doc comment, beside (a) to (c). If the mock cannot omit the ID, add that to `MockScript`.

- [ ] **Step 4: Run the tests**

Run: `./db.sh prepare`, then `cargo test -p postit-core delivery`, `cargo test -p postit-data --test publishing_deliveries -- --test-threads=3`, and `cargo test -p postit-publishing --test publish -- --test-threads=3`
Expected: PASS.

- [ ] **Step 5: Commit** `fix(publishing): record every late success`

### Task 6: Share the streamed file parts

**Files:**
- Create: `backend/crates/agent-kit/src/files.rs`
- Modify: `backend/crates/agent-kit/{Cargo.toml,src/lib.rs}`, `backend/crates/agents/telegram/src/{upload,compose,client}.rs`

**Interfaces:**
- Produces, moved from Telegram with their behavior unchanged:
  - `postit_agent_kit::files::resolve(variant: &Variant, assets: &[MediaAsset]) -> Result<Vec<MediaAsset>, AgentError>`
  - `postit_agent_kit::files::part(store: &dyn MediaStore, asset: &MediaAsset, index: usize) -> Result<reqwest::multipart::Part, AgentError>` (async)
  - `postit_agent_kit::files::file_name(asset: &MediaAsset, index: usize) -> String`, which gives `file0.jpg`

- [ ] **Step 1: Write the unit tests** in `files.rs`: `resolve` keeps the variant's order and reports `media[1]` as `media_missing`; `part` reports a store `NotFound` as `media_missing` and `NotReady` as `media_not_ready`; `file_name` for JPEG, PNG, WebP, GIF, MP4, and QuickTime (`mov`).
- [ ] **Step 2: Run** `cargo test -p postit-agent-kit files`. Expected: compile error.
- [ ] **Step 3: Move the code**, including the extension table, and make Telegram use it. Telegram keeps no copy.
- [ ] **Step 4: Run** `cargo test -p postit-agent-kit` and `cargo test -p postit-agent-telegram`. Expected: PASS, with no Telegram test edited.
- [ ] **Step 5: Commit** `refactor(agent-kit): share streamed file parts`

### Task 7: Discord crate, descriptor, and connection

**Files:**
- Create: `backend/crates/agents/discord/{Cargo.toml,src/lib.rs,src/descriptor.rs,src/credentials.rs,src/api.rs,src/client.rs}` and the icon PNG
- Modify: `backend/Cargo.toml` (member and workspace dependency)
- Test: unit tests in those files; `backend/crates/agents/discord/tests/{common/mod.rs,connect.rs}`

**Interfaces:**
- Produces: `DISCORD: &str = "discord"`; `DiscordConfig { api_base: Url, public_url: Url, upload_timeout: Duration }` with `DiscordConfig::new(public_url: Url)`, base `https://discord.com/api/v10/`, and Telegram's default timeout; `DiscordAgent::new(config)`.
- Produces, in `credentials`: `Webhook { id: String, token: SecretString }`; `parse(fields: &CredentialFields) -> Result<Webhook, AgentError>`.
- Produces, in `api`: `Api::new(http, config, webhook, clock)`; `get_webhook() -> Result<WebhookInfo, AgentError>`; `WebhookInfo { kind: u8, name: Option<String>, channel_id: String, guild_id: Option<String> }`. One private function builds every URL and is the only caller of `send_with_retry`, with a `Read` policy (three attempts) and a `Send` policy, as in Telegram's `api.rs`.

- [ ] **Step 1: Write the failing unit tests**

  - `webhook_urls`: accepted are the four host forms in the spec, `/api/webhooks/…`, `/api/v9/webhooks/…`, surrounding spaces, a trailing slash, an uppercase host, and `?wait=true`. Refused with `InvalidCredentials { field: Some("webhook_url") }` are `http`, another host, `discord.com.evil.example`, user info, a port, a missing token, a non-digit ID, a token with `%2F`, and a `/slack` or `/github` suffix.
  - `debug_hides_the_token`.
  - `descriptor_is_valid`: `validate()` passes; the formats match the spec's table; broadcast; no capabilities; options `silent` and `no_link_preview` default to false; `webhook_url` is secret.
  - The error table of the spec, row by row, for a send. For a read, `5xx` stays retryable. A `429` body with `retry_after: 1.5` gives 1.5 s, and with no JSON the header is used.

- [ ] **Step 2: Write the failing connection tests** against wiremock

  - `connecting_reads_the_webhook_and_posts_nothing`: one `GET`, no `POST`. The account has `remote_id` equal to the channel ID and the webhook's name (or `Discord` when it has none), with no avatar.
  - `other_webhook_types_are_refused` (type 2); `unknown_webhook_names_the_field` (`401`, and `404` with code `10015`).
  - `the_pasted_host_is_never_called`: a `ptb.` URL reaches the configured base.
  - `requests_name_the_client`: the user agent is `DiscordBot (https://api.example.com/, <crate version>)`.
  - `account_info` is active; `401` gives `Authentication`; another `channel_id` gives `AccountUnreachable`.

- [ ] **Step 3: Run** `cargo test -p postit-agent-discord`. Expected: package not found.
- [ ] **Step 4: Implement.** The guide steps: open the channel's settings, choose Integrations, then Webhooks; create a webhook and name it after the channel; copy its URL and paste it here; to replace it, create another webhook in the same channel; to stop postit, delete the webhook in Discord. The guide links to Discord's "Intro to Webhooks" help page.
- [ ] **Step 5: Run** `cargo test -p postit-agent-discord`. Expected: PASS.
- [ ] **Step 6: Commit** `feat(discord): add the crate, descriptor, and connection`

### Task 8: Discord validation and publishing

**Files:**
- Create: `backend/crates/agents/discord/src/compose.rs`
- Modify: `backend/crates/agents/discord/src/{api,client}.rs`
- Test: `compose.rs` (unit), `backend/crates/agents/discord/tests/publish.rs`

**Interfaces:**
- Consumes: Task 6's `files`, Task 7's `Api`, and `postit_agent_kit::post_text`.
- Produces: `compose::violations(variant, assets) -> Vec<Violation>`; `compose::payload(variant, assets) -> serde_json::Value`; `Api::execute(payload, files) -> Result<Message, AgentError>` with `Message { id: String, channel_id: String }`.

- [ ] **Step 1: Write the failing unit tests**

  - `violations`: files totaling 25,165,824 bytes pass and one byte more gives `agent_rule` at `media`; alt text of 1,024 characters passes and 1,025 gives `agent_rule` at `media[1].alt_text`. Through the engine's shared validation with this descriptor, 2,000 UTF-16 units pass and 2,001 do not, counting an emoji as 2 and including link and tags.
  - `payload`: `allowed_mentions` is `{"parse": []}` always, with `@everyone` in the text left as typed; `flags` is 0, 4 (no link preview), 4096 (silent), or 4100; `attachments` carries `id`, `filename`, and `description` only when there is alt text; an image post without text has no `content`.

- [ ] **Step 2: Write the failing publish tests**

  - `text_post`: one `GET`, then one `POST` with `wait=true` and a JSON body. The receipt is the message ID and `https://discord.com/channels/{guild}/{channel}/{message}`; without a guild ID, no link.
  - `files_are_streamed_in_order`: the multipart body has `payload_json`, `files[0]`, and `files[1]` with the stored bytes. A 20 MiB file is read in pieces, tested as Telegram's `upload_stays_streamed` does.
  - `moved_webhook_posts_nothing`: another `channel_id` gives `AccountUnreachable` and no `POST`.
  - `missing_file_posts_nothing`; `dry_run_makes_no_call`; `cancel_before_send_posts_nothing`.
  - `lost_answer_is_outcome_unknown`, also for `500` and for a `200` that does not parse; exactly one `POST` each.
  - `refused_connection_stays_retryable`; `reconcile_is_unsupported`.

- [ ] **Step 3: Run** `cargo test -p postit-agent-discord`. Expected: FAIL.
- [ ] **Step 4: Implement** in the spec's publishing order.
- [ ] **Step 5: Run** `cargo test -p postit-agent-discord`. Expected: PASS.
- [ ] **Step 6: Commit** `feat(discord): validate and publish posts`

### Task 9: Discord conformance, registration, and the engine

**Files:**
- Create: `backend/crates/agents/discord/tests/{conformance,live}.rs`, `backend/crates/server/tests/discord_publish.rs`
- Modify: `backend/crates/server/{Cargo.toml,src/compose.rs,tests/agents.rs}`

**Interfaces:**
- Produces: feature `discord = ["dep:postit-agent-discord"]`, in `default`.

- [ ] **Step 1: Write the conformance tests**, modeled on Telegram's: `discord_passes_conformance` (`deduplicates: false`; samples text, image, video, and carousel; `secrets` holds the token and the whole URL; skipped checks equal Telegram's) and `conformance_catches_a_token_leak`.
- [ ] **Step 2: Write the failing server tests**

  - `discord_is_registered` in `agents.rs`.
  - In `discord_publish.rs`, modeled on `telegram_publish.rs`: a text post and a two-image post with real stored media are published. A `429` with `Retry-After: 30` leaves the delivery `pending` with `next_attempt_at` at least 30 s ahead. A lost answer parks `outcome_unresolvable` with one `POST`, and the sweep sends nothing.
  - `replaced_webhook_resumes_the_post`: the webhook answers `404`, so the post parks `account_needs_reconnect`. Connecting a second webhook with the same channel ID returns the same account ID, and after a sweep the post is published through the new webhook.
  - `webhook_url_stays_secret`: the tracing output of connecting, publishing, and failing, plus `deliveries.last_error` and `delivery_attempts`, hold neither the token nor the URL.

- [ ] **Step 3: Run** `cargo test -p postit-server --test agents discord`. Expected: FAIL.
- [ ] **Step 4: Register the agent** with `DiscordConfig::new(settings.server.public_url.clone())`, and add the feature to both `cfg_attr` lists.
- [ ] **Step 5: Write `live.rs`**: ignored, runs only with `POSTIT_LIVE_TESTS=1`, reads `POSTIT_DISCORD_WEBHOOK`. It posts each format, one post with `@everyone`, one silent post, 2,000 emoji to learn how Discord counts, and files totaling just under and just over 25 MiB, and prints each link or refusal.
- [ ] **Step 6: Run** `cargo test -p postit-agent-discord` and `cargo test -p postit-server --test agents --test discord_publish -- --test-threads=3`. Expected: PASS. Then `cargo check -p postit-server --no-default-features`. Expected: no warnings.
- [ ] **Step 7: Commit** `feat(discord): register the agent and publish through the engine`

### Task 10: Slack crate, descriptor, and connection

**Files:**
- Create: `backend/crates/agents/slack/{Cargo.toml,src/lib.rs,src/descriptor.rs,src/credentials.rs,src/api.rs,src/client.rs}` and the icon PNG
- Modify: `backend/Cargo.toml`
- Test: unit tests in those files; `backend/crates/agents/slack/tests/{common/mod.rs,connect.rs}`

**Interfaces:**
- Produces: `SLACK: &str = "slack"`; `SlackConfig { api_base: Url }`, default `https://hooks.slack.com/services/`; `SlackAgent::new(config)`.
- Produces, in `credentials`: `Webhook { workspace: String, hook: String, token: SecretString, channel: String }` with `remote_id() -> String`; `parse(fields) -> Result<Webhook, AgentError>`.
- Produces, in `api`: `Api::check() -> Result<(), AgentError>` and `Api::send(payload: &Value) -> Result<(), AgentError>`.

- [ ] **Step 1: Write the failing unit tests**

  - `webhook_urls`: accepted with surrounding spaces, a trailing slash, an uppercase host, and a query. Refused naming `webhook_url`: `http`, `/workflows/…`, `/triggers/…`, `hooks.slack-gov.com`, `hooks.slack.com.evil.example`, a missing part, and an ID not starting with `T` or `B`.
  - `channel_names`: `#General`, `general`, and ` general ` give the same `remote_id`, `T123/general`. `équipe` and `فريق` pass, as does an 80-character name. An empty name, `#`, 81 characters, and names with a space, comma, or period name the `channel` field.
  - `debug_hides_the_url`; `descriptor_is_valid` (the formats table, no capabilities, `no_link_preview` off, `webhook_url` secret, `channel` required and not secret, and its help text holds both sentences of the spec).
  - The error table of the spec, row by row. Bodies are matched after trimming.

- [ ] **Step 2: Write the failing connection tests** against wiremock

  - `connecting_posts_an_empty_message`: exactly one request, with body `{}`. Both `no_text` and `invalid_payload` connect; the display name is `#general`.
  - `dead_webhooks_name_the_field`: one case for each dead-webhook code in the spec.
  - `an_ok_answer_is_refused`: a `200` to `{}` is an error, because Slack should have rejected it.
  - `account_info` is active, `Authentication` for a dead webhook, and `AccountUnreachable` for an archived channel.

- [ ] **Step 3: Run** `cargo test -p postit-agent-slack`. Expected: package not found.
- [ ] **Step 4: Implement.** `check` uses the read policy. The `channel` help text is the two sentences in the spec. The guide steps follow Slack's: create an app at `api.slack.com/apps`, turn on Incoming Webhooks, choose Add New Webhook to Workspace, pick the channel, and copy the URL; to replace it, add a new webhook for the same channel and type the same channel name; to stop postit, remove the webhook in the app's settings.
- [ ] **Step 5: Run** `cargo test -p postit-agent-slack`. Expected: PASS.
- [ ] **Step 6: Commit** `feat(slack): add the crate, descriptor, and connection`

### Task 11: Slack validation and publishing

**Files:**
- Create: `backend/crates/agents/slack/src/compose.rs`
- Modify: `backend/crates/agents/slack/src/client.rs`
- Test: `compose.rs` (unit), `backend/crates/agents/slack/tests/publish.rs`

**Interfaces:**
- Consumes: Task 6's `files::resolve`, Task 10's `Api`.
- Produces: `compose::escape(text: &str) -> String`; `compose::section_text(text: &str) -> String` (escaped, with each bare URL wrapped as `<url>`); `compose::violations(variant, assets, media_host: &dyn MediaHost) -> Vec<Violation>`; `compose::payload(variant, images: &[Url]) -> serde_json::Value`; `compose::reachable(url: &Url) -> bool`.

- [ ] **Step 1: Write the failing unit tests**

  - `escape`: `<!channel> & <@U1>` gives `&lt;!channel&gt; &amp; &lt;@U1&gt;`; `*bold*` and a bare URL with `&` in its query change only the `&`.
  - `section_text`: `see https://example.com/a?b=1&c=2.` gives `see <https://example.com/a?b=1&amp;c=2>.`; a URL ends at white space, `<`, `>`, `|`, or `` ` ``, trailing sentence punctuation, mrkdwn formatting delimiters (`*`, `_`, `~`), and unmatched closing brackets stay outside (balanced brackets like `Rust_(film)` stay inside), and URLs inside backtick code spans or fenced code blocks are left unwrapped; `@here`, `#general`, and `<!channel>` come out as `escape` gives them.
  - `violations`: 801 `&` characters (4,005 after escaping) give `text_too_long` with `max` 4,000, and 800 give none. With an image the limit is 3,000, measured on `section_text`, so the brackets around a URL count: 2,999 characters ending in a URL are refused. Alt text of 2,001 characters gives `agent_rule` at `media[0].alt_text`.
  - `reachable`: true for `https://media.example.com`. False for `http`, `https://10.0.0.5`, `https://[::1]`, `https://media`, `https://postit.local`, `https://x.localhost`, and `https://x.internal`. A post with images on an unreachable host gives one `agent_rule` at `media`; a text post gives none.
  - `payload`: a text post has `text`, `unfurl_links`, and `unfurl_media`, and no `blocks`. With images it has a `mrkdwn` section with `verbatim: true` holding `section_text`, then one image block per image in order. Without text it has no section, and `text` is the first alt text, else `Image`. A missing alt text is `Image`. `text` is always escaped, also when it comes from alt text; an image block's `alt_text` is plain text and goes out as typed. Both unfurl flags are true by default and false with `no_link_preview`. No payload has `link_names` or `parse`.
  - `nothing_pings`: for a text post, an image post, and an image post without text, with `@here @channel @everyone <!channel>` as the text or the alt text, `text` and the section hold no `<!`, and every section has `verbatim: true`.

- [ ] **Step 2: Write the failing publish tests**

  - `text_post`: one `POST`; the receipt has no ID and no link.
  - `images_are_signed_for_a_year`: `MemoryMediaHost::issued` holds each image at 365 days, in order.
  - `body_must_be_ok`: a `200` with another body, a `500`, and a dropped connection after the send give `OutcomeUnknown`, with one `POST` each.
  - `dry_run_makes_no_call`; `cancel_before_send_posts_nothing`; `missing_asset_posts_nothing`; `refused_connection_stays_retryable`; `reconcile_is_unsupported`.

- [ ] **Step 3: Run** `cargo test -p postit-agent-slack`. Expected: FAIL.
- [ ] **Step 4: Implement.** `violations` signs only the first image's URL, to read its host.
- [ ] **Step 5: Run** `cargo test -p postit-agent-slack`. Expected: PASS.
- [ ] **Step 6: Commit** `feat(slack): validate and publish posts`

### Task 12: Slack conformance, registration, and the engine

**Files:**
- Create: `backend/crates/agents/slack/tests/{conformance,live}.rs`, `backend/crates/server/tests/slack_publish.rs`
- Modify: `backend/crates/server/{Cargo.toml,src/compose.rs,tests/agents.rs}`

**Interfaces:**
- Produces: feature `slack = ["dep:postit-agent-slack"]`, in `default`.

- [ ] **Step 1: Write the conformance tests**, as in Task 9, with samples text, image, and carousel. The fault server counts a request as mutating only when its body is not `{}`.
- [ ] **Step 2: Write the failing server tests**

  - `slack_is_registered`.
  - In `slack_publish.rs`, with `https://media.example.com` as the media base: a text post is `published` with null `remote_id` and `remote_url`. An image post's block holds a signed URL on that base. A `429` waits as in Task 9. A lost answer parks `outcome_unresolvable` with one `POST`.
  - `replaced_webhook_resumes_the_post`: as in Task 9, with `404 no_service` and a new webhook for the same workspace, typed as `#General` where the first was `general`.
  - `images_are_refused_on_a_private_host`: with `https://postit.local` as the base, creating the job reports the violation, and a text post is accepted.
  - `webhook_url_stays_secret`, as in Task 9.

- [ ] **Step 3: Run** `cargo test -p postit-server --test agents slack`. Expected: FAIL.
- [ ] **Step 4: Register the agent** and add the feature to the `allow(unused_mut)` list.
- [ ] **Step 5: Write `live.rs`**, gated like Discord's, reading `POSTIT_SLACK_WEBHOOK` and `POSTIT_SLACK_IMAGE_URL`. A test media host returns that URL. It checks the empty-message answer first and stops if it is not `no_text` or `invalid_payload`. It then posts text with `<!channel>`, `@here`, `@channel`, and `*bold*`, 4,000 characters, one image, and three images, with and without link previews; one image post with the same mentions and a bare URL in its text; and one with the mentions only in its alt text. Use a test channel: a mistake here notifies everyone in it.
- [ ] **Step 6: Run** `cargo test -p postit-agent-slack` and `cargo test -p postit-server --test agents --test slack_publish -- --test-threads=3`. Expected: PASS. Then `cargo check -p postit-server --no-default-features`. Expected: no warnings.
- [ ] **Step 7: Commit** `feat(slack): register the agent and publish through the engine`

### Task 13: Documentation and branch finish

**Files:**
- Modify: `docs/contracts/01. vision and architecture.md` (lines 291, 386, 390, 440, 442), `docs/contracts/03. publishing roadmap.md` (lines 30, 236, 285 to 287, 334, 347, 513, 523, 647, the C4 and C5 sections, the parallel map)
- Modify: `docs/plans/2026-12-24-contracts-review-deferred.md`, `docs/deferred.md`, `AGENTS.md`, `docs/configuration.md`
- Create: `docs/plans/2026-12-24-c4-slack-discord-verification.md`, `docs/plans/2026-12-24-c4-slack-discord-verification-deferred.md`

- [ ] **Step 1: Update the contracts.** Remove every "not built yet" note for entries 1 and 2. In C4, record what was built: one webhook per account, Slack's typed channel name, images to Slack only from a public media host, no separate Discord link embeds, no ID or link on Slack receipts. In the platform catalog (line 30), Slack's webhook now takes images by public URL, so bot mode is for file uploads and replies. In "Fenced writes" and "Delivery states", say that a late success also publishes a delivery parked as `outcome_unresolvable`, with or without a post ID. In C5, remove the instruction to pull in the two entries. Then `rg -i "not built yet" docs/contracts` shows nothing about entry 1 or 2.
- [ ] **Step 2: Mark entries 1 and 2 resolved** in the deferred file, naming this plan. Entries 3 to 5 stay open, so the file keeps its name. In `docs/deferred.md`, move "Redaction matches raw URL text" to "Closed", naming the two `credentials` modules, and update its date.
- [ ] **Step 3: Update `AGENTS.md`:** the phases built, and the default-on features `email`, `telegram`, `discord`, and `slack`. In `docs/configuration.md`, "Mock agent", add the `discord` and `slack` features to the list of real agents (each connected with a webhook URL, no settings).
- [ ] **Step 4: Write the two verification files.** Each entry has the item, why an agent cannot do it, and its trigger.

  In `-verification.md`:
  - Before merging: reset the development database (`./db.sh drop development`, then start the server, which migrates it), because the migration changed.

  In `-verification-deferred.md`, because these wait for a later phase and block no merge:
  - Before the next qa or production deployment: run `./vault.sh init qa` and `./vault.sh init production`, which add only the missing `POSTIT__EMAIL__HASH_KEY`, then `./vault.sh pack`. Never change that key afterwards.
  - Before G1: run both live tests with real webhooks and look at the posts in each app. Record how Discord counts emoji, its total size limit, and Slack's image size limit. Check that none of the Slack posts with mentions notified the channel, and that the URL in the image post is a link.
  - Before G1, with a public media host: publish an image to Slack, delete it from postit, and look at the Slack post a day later.
- [ ] **Step 5: Run the finishing checks**

Run: `cargo fmt --check`, `cargo clippy --workspace --all-targets --all-features -- -D warnings`, `cargo xtask openapi --check`, `cargo test -p postit-publishing -- --test-threads=3`, `cargo test -p postit-server -- --test-threads=3`, and, from `web/` in PowerShell, `pnpm exec vitest run src/features/noPlatformIds.test.ts`
Expected: all pass. Fix every issue found, minor ones included. Only what cannot be fixed here goes to `docs/plans/2026-12-24-c4-slack-discord-deferred.md`.

- [ ] **Step 6: Commit** `docs: record C4 and the campaign fixes as built`
