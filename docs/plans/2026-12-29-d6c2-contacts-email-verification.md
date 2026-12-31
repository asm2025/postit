# D6c-2 verification (human checks)

Human checks for `docs/plans/2026-12-29-d6c2-contacts-email.md`. An agent cannot run these because they need the Android build, a running development stack, an email provider (Papercut), and a person judging layout, contrast, and touch targets.

- [ ] **Contacts, lists, suppressions, and email campaigns on the Android build.** From the Android build, create a contact list, add and edit contacts (clearing an optional name), verify search and filters, check suppressions (bounce removal as owner, explanation on opt-out); compose a plain-text email campaign to that list, inspect the live preview, send a test email and verify it arrives in Papercut, then publish live; also open a rich block email authored on the web and confirm mobile shows the read-only preview banner and server preview without altering its blocks, while still allowing audience changes, test send, and publishing.
  - Why an agent cannot do it: needs the development compose stack, a signed-in Android app, a connected email account, and Papercut.
  - Trigger: before merging D6c-2.

- [ ] **Layout, contrast, touch targets, and RTL on every D6c-2 screen.** Walk every D6c-2 screen (Contacts, contact detail, contact lists, suppressions, email target and preview) in light and dark on a phone and at >= 600px, checking contrast, 48px touch targets, overflow, and RTL mirroring.
  - Why an agent cannot do it: visual and physical-device checks.
  - Trigger: before merging D6c-2.
