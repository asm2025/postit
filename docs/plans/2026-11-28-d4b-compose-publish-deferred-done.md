# D4b deferred (agent work)

Work found while verifying D4b that does not fit the verification branch. Each entry says why it waits and
what picks it up.

**Resolved in D5 (Task 7):** `DeliveryDto.tries` and `last_tried_at` are read from `delivery_attempts`, and `DeliveryRow` shows "Tried {{count}} times, last {{time}}" when `tries > 1`.

## 1. The job page cannot show that a retry ran

- **Issue:** after "Try again" on a failed delivery, the retry runs (the 2026-12-20 recheck found two rows in
  `delivery_attempts` for the delivery), but the job page shows nothing new: the delivery is `failed` again with
  the same last error. `DeliveryDto.attempt_count` cannot show it: it is the retry budget the worker counts
  toward `max_attempts`, reset to 0 by a manual retry and not raised by a permanent failure, so it read 0 after
  two tries. The page needs the attempt history: at least how many tries and when the last one started.
- **Why not now:** it adds fields to `DeliveryDto` computed from `delivery_attempts` in every delivery read of
  `postit-data` (`publishing/deliveries.rs` has seven), which means new sqlx queries and a `./db.ps1 prepare`, a
  regenerated OpenAPI and Dart client, and a design call (a count and a time on the row, or a list of attempts
  with their outcomes). That is a small feature, not a verification fix.
- **Do:** add `tries` (count of `delivery_attempts`) and `last_tried_at` (`max(started_at)`) to the delivery row
  type and `DeliveryDto`, with an API test after a retry; `cargo xtask openapi`; in
  `web/src/features/queue/DeliveryRow.tsx` show "Tried {{count}} times, last {{time}}" when `tries > 1`.
- **Planned 2026-12-21:** Task 7 of `2026-12-20-d5-web-calendar.md`, which closes this entry.
- **Trigger:** D5 (the calendar opens the job page from each post) or the next plan that touches the job page.
