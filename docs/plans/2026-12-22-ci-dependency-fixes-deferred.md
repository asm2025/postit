# CI dependency fixes: deferred

Open work from the 2026-12-22 CI and dependency advisory fixes. That work had no plan of its own.

## 1. Replace `chrono`, `chrono-tz` and `humantime`

- **Issue:** all three crates are unmaintained (RUSTSEC-2026-0543, RUSTSEC-2026-0555, RUSTSEC-2026-0542)
  and have no fixed release. `backend/deny.toml` ignores the three notices so that `cargo deny check`
  passes. None of them has a known vulnerability; one would get its own advisory and still fail CI.
- **Why not now:** `chrono` appears in more than 240 Rust files and is the date type of our `sqlx`,
  `cron` and `utoipa` integrations, so replacing it (with `jiff` or `time`) needs its own plan.
  `humantime` is used only in `backend/crates/config/src/duration.rs` and can go first.
- **Trigger:** a vulnerability advisory against any of the three, `sqlx` or `cron` dropping `chrono`, or
  the hardening phase (plan 03, G), whichever comes first. Remove the three ignores with it.
