# D5 calendar verification on a real platform

## 4. Move a post held by the platform

- [ ] Repeat the [Mock scheduling check](2026-12-20-d5-web-calendar-verification-done.md#4-move-a-natively-scheduled-job-and-see-the-held-line) on a real account.
- Run this check when a connected agent supports native scheduling. On 2027-01-02 only Mock advertised a native scheduling window.
- The maintainer must explicitly confirm live publishing on the real account.

Schedule a post inside the platform's supported window and confirm the platform holds it.
Drag it to another supported time and check that the calendar, job and delivery all show
the new time. Use **Move to…** to request a time outside the window. Check that the held
message appears and the delivery keeps its last accepted time. If all deliveries refuse
the move, the calendar and job should also keep that time. Record the platform, dates and result here.
