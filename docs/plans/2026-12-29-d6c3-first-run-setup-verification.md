# D6c-3 verification (human checks)

Human checks for `docs/plans/2026-12-29-d6c3-first-run-setup.md`. An agent cannot run these because they need the Android build, a running development stack, and a person judging layout, contrast, and touch targets.

- [ ] **First-run setup, return paths, and Home checklist on the Android build.** Sign in as a fresh user with `setup_completed_at == null`: confirm the first-run setup wizard opens once, step through time zone and brand profile, jump from the wizard to connect an account (credential and mock OAuth) and add an AI provider verifying both return to `/setup`, add an AI provider with a wrong key and confirm the AI step says why its test failed (on the web wizard too), start a connection from the wizard, leave it for Home, then connect an account normally and confirm it ends on Accounts, test Android Back and "Do this later" leaving the Home checklist visible and "Dismiss" hiding it, and confirm a delegated workspace never shows setup or the checklist.
  - Why an agent cannot do it: needs the development compose stack, a signed-in Android app, a fresh user with no completed setup, an AI provider configured, and a delegation grant.
  - Trigger: before merging D6c-3.

- [ ] **Layout, contrast, touch targets, and RTL on the Setup wizard and Home checklist.** Walk the Setup wizard and the Home checklist in light and dark on a phone and at >= 600px, checking contrast, 48px touch targets, overflow, and RTL mirroring.
  - Why an agent cannot do it: visual and physical-device checks.
  - Trigger: before merging D6c-3.
