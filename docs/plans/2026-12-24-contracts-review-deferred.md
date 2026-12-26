# Contracts review: deferred

Open work from the 2026-12-24 review of `docs/contracts/` against the code. The review had no plan of its
own. The stale contract text it found was corrected at the same time; the entries below need code or a
decision from the user.

Each phase named in a trigger points back here from its section in
`docs/contracts/03. publishing roadmap.md`. When an entry is resolved, mark it here, and remove the
"not built yet" or "open decision" note from the contracts it lists.

| Entry | Kind | Trigger |
|---|---|---|
| 1. The kill switch must stop a running campaign | code | first of C4 and C5; blocks G1 |
| 2. Address hashes need their own key | code | first of C4 and C5; blocks G1 |
| 3. When a quota-parked delivery resumes | decided 2026-12-25, code | C5 |
| 4. Pausing a recurrence while an occurrence is stuck | user's decision, then code | E1 |
| 5. Email analytics older than 180 days | user's decision, then code | E3 |

## 1. The kill switch must stop a running campaign

- **Resolved** by plan `2026-12-24-c4-slack-discord` (Task 1): `run_batch` runs the pre-send checks before claiming rows, and `Sweep::orphaned_direct` skips blocked campaigns until all five conditions clear.
- **Issue:** the contracts say the live-publishing switch stops everything except uploads already scheduled
  on the platform (plan 01, "Live publishing" and "Kill switch limit"; definition of done 10). A running email
  campaign ignores it. `pre_send_checks` (`backend/crates/publishing/src/worker.rs`) reads
  `publishing.live` and the owner's status only when `publish_delivery` claims the delivery. After that,
  `run_batch` (`backend/crates/publishing/src/direct.rs`) checks the account and the platform, never the
  switch or the owner, and `Sweep::orphaned_direct` (`backend/crates/data/src/publishing/sweep.rs`)
  re-queues batches with the account check alone. A campaign waiting on the daily cap can go on for days
  after an admin turns the switch off or disables the owner.
- **Rule to build** (already in plan 03, "Sending an email campaign", step 4): before it claims rows, every
  batch checks that the owner is `active`, the account is `active`, the platform is compiled in and enabled,
  and `publishing.live` is on. If one fails, the batch claims nothing and spends no cap units. The delivery
  stays `processing` with its rows `queued`, as it does today for `needs_reconnect`, and continues once
  every check passes. A batch already handed to the transport finishes.
- **Work:**
  - Reuse the order and the answers of `checks::park_reason` rather than writing a second list of checks.
  - `orphaned_direct` skips a delivery that is blocked for any of these reasons, so the sweep does not
    queue a batch every `sweep_grace` only for it to stop again, and picks it up once the cause clears.
  - Refresh the sqlx cache with `db prepare`.
- **Tests:** the switch turned off between two batches; the owner disabled between two batches; a campaign
  waiting for the next day's cap while the switch is off; each one resuming with no recipient mailed twice;
  no cap units spent while blocked.
- **Why not now:** the review changed documents only. The change touches the send path and needs tests on a
  database.
- **Trigger:** the first of C4 and C5 to be planned (D5, already planned, is a web phase). G1 must not go
  live while this is open.

## 2. Address hashes need their own key

- **Resolved** by plan `2026-12-24-c4-slack-discord` (Tasks 2–4): `email.hash_key` keys every address hash, the server records its check value in `email_hash_state` and refuses to start when it changes, and the scripts, deployment files, and guides carry the key.
- **Issue:** `email.signing_key` does two jobs. It signs links, and it keys the address hash
  (`backend/crates/data/src/email_hash.rs`) stored in `contacts`, `suppressions`, and `direct_sends`.
  When it changes, stored hashes keep the old key, while unsubscribe links and imports use the new one. A
  recipient who unsubscribes gets the success page, but the hash in the link matches no contact, so
  `SuppressionRepo::add_hash` changes no contact and the next campaign mails them again. A deleted contact
  who had unsubscribed can also be imported again as `subscribed`. Nothing reports either case.
- **Rule to build** (already in plan 01, "Secrets that must be backed up"): a separate secret,
  `email.hash_key` (`POSTIT__EMAIL__HASH_KEY`), keys every address hash and never changes for the life of
  the database. `email.signing_key` signs links only and may be rotated, at the cost of links in mail
  already sent.
- **Work:**
  - `postit-config`: the setting, at least 32 bytes, required outside development, different from
    `media.signing_key`, `email.signing_key`, and `audit.pseudonym_key`, with an insecure development
    literal in `development.toml` listed in `DEVELOPMENT_KEYS`.
  - Every caller of `email_hash`: `postit-contacts` (`service.rs`, `import.rs`), `postit-data`
    (`contacts.rs`), and the unsubscribe token in `postit-api` (`email_links.rs`), which signs with one key
    and hashes with the other.
  - A guard against a changed key: store a check value derived from `email.hash_key` when the server first
    starts, and refuse to start when it no longer matches, as `vault_state` does for a vault rollback.
  - `vault init` and `doctor` in both halves with their tests, `deploy/env/*.env.example`,
    `docker/ci/docker-compose.smoke.yml`, `docs/configuration.md`, and `docs/deployment.md` (backup list and
    the signing-key warning).
  - Development databases are reset or their contacts imported again, because their hashes use the old key.
- **Tests:** after `email.signing_key` changes, a new unsubscribe link still suppresses the existing contact,
  and a suppressed address imported again stays `unsubscribed`; a changed `email.hash_key` refuses to
  start.
- **Why not now:** it adds a required secret, so the maintainer has to fill it in for qa and production and
  re-pack the vault.
- **Trigger:** the first of C4 and C5 to be planned. G1 must not go live while this is open: once real
  suppressions exist, moving them to a new key needs the address, and a suppression whose contact was
  deleted has none. Until then, never change `email.signing_key` on a database that holds contacts.

## 3. When a quota-parked delivery resumes

- **Resolved** by plan `2026-12-25-c5-bluesky-mastodon` (Task 12): `publishing.quota_grace` (default 24 hours), core's `resumes_at`, the sweep and notice rules, and `resumes_at` on the delivery answer and queue row.
- **Issue:** the parking rule resumes a delivery only when its due time is at most `publishing.park_grace`
  (15 minutes) in the past, for every reason (`Sweep::unpark`). A daily or monthly quota nearly always
  resets later than that, so a `quota_exceeded` delivery waits for its owner to press retry, although plan
  03, "Quotas" reads as if it continues by itself. YouTube allows about six uploads a day for the whole
  deployment, so this would be a common case there.
- **Decided by the user on 2026-12-25:** yes. A delivery stopped only by a platform limit resumes by itself up to 24 hours
  after its due time. Later than that it stays parked and the owner is asked. The notification gives the time it will
  resume, so the owner can cancel it before then.
- **Work:** `docs/specs/2026-12-25-c5-bluesky-mastodon-design.md`, shared part 9, for every platform. When it is built, mark
  this entry resolved, and remove the "Open decision" notes from the parking rule and from Group F in plan 03.
- **Why C5:** Bluesky limits video uploads per day, so it is the first agent that runs into a platform quota.
- **Trigger:** C5. The entry stays open until the code is merged.

## 4. Pausing a recurrence while an occurrence is stuck

- **Issue:** every recurrence write takes `LockedPost`, and `PostRepo::lock` answers `post_locked` while the
  post has an unfinished job. A parked or unknown-outcome occurrence counts as unfinished, so its owner
  cannot pause or delete the recurrence until they settle that delivery. Plan 03, "Recurring posts",
  step 6, promises that pausing stops future occurrences.
- **Decision for the user:** should pause and delete work while an occurrence is unfinished?
- **Recommendation:** yes. Pausing or deleting changes no content that is being published, so
  `RecurrenceRepo::pause` and `delete` lock the post row without the unfinished-job check, and the running
  occurrence is left alone. Setting the rule, the targets, or the rewrite flag, and resuming, stay locked.
- **Why not now:** the recurrence routes do not exist until E1.
- **Trigger:** E1. Ask the user before writing that plan.

## 5. Email analytics older than 180 days

- **Issue:** `direct_sends` and `email_events` are deleted after 180 days. `deliveries.direct_counts`
  keeps the audience, queued, sent, failed, suppressed, and bounced counts, but not delivered, clicked,
  opened, unsubscribed, or complained. An old campaign would then show no engagement, while posts on other
  platforms keep their metrics for the life of the post.
- **Decision for the user:** should campaign totals outlive the per-recipient rows?
- **Recommendation:** yes. Before the purge deletes a delivery's rows, store its final totals per kind
  (counts only, no recipient data) with the delivery. Per-link and per-recipient detail still expires.
- **Why not now:** no analytics exist yet, and the shape of the totals depends on what E3 shows.
- **Trigger:** E3, and in any case before a deployment holds campaigns older than 180 days. Ask the user
  before writing that plan.
