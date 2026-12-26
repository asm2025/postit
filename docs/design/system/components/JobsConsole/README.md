The admin job console: counts per state, recent jobs and recurring jobs.

**The consumer provides:** the counters, job summaries (ids and types only, never addresses or content), and recurring schedules, refreshed by polling.

- Job types are `pi-id` in their real spelling (`send_email`). Counts are `metric-lg`.
- Only the Dead count takes a color, and only above zero.
- Retry, Cancel, Delete and Run now each ask for confirmation, naming the job type.
- Web only, and only for admins.
