# D6c-2 deferred work

Agent work found while reviewing [D6c-2](2026-12-29-d6c2-contacts-email.md) that does not fit its scope: the plan allows no backend or web change. Human checks are in the [verification file](2026-12-29-d6c2-contacts-email-verification-done.md).

## 1. A campaign to deleted lists is reported as published

- **Issue:** a draft keeps the IDs of its contact lists after a list is deleted. `take_audience` (`backend/crates/publishing/src/direct.rs`) only checks that `lists` holds at least one UUID, and the recipients query joins `contact_list_members`, so a draft whose lists are all gone matches nobody. `start` then finishes the attempt as published and notifies the owner. The web picker (`web/src/features/email/AudiencePicker.tsx`) shows nothing ticked for such a draft and says nothing.
- **Fix:** validate that the lists exist and belong to the owner, both when the draft is checked and when the delivery starts, and refuse with a violation on `options.lists`. On the web, show a deleted list as a row that can be removed, as mobile does.
- **Why not now:** it needs a server and a web change; mobile already shows the deleted list and lets the user remove it, but does not block publishing.
- **Trigger:** the next branch that changes email campaigns or `postit-publishing`, and before the first production deployment (G1) at the latest.

## 2. The consent date can show a day early on the contact page

- **Issue:** the contact form stores the consent day as UTC midnight and shows it as that day, while the contact page formats the same instant in the user's zone. West of UTC the page shows the previous evening.
- **Fix:** show the consent date as a UTC calendar day on the contact page, on mobile (`mobile/lib/ui/screens/contact_detail_screen.dart`) and on the web together.
- **Why not now:** the plan asks for the zoned format and the web does the same; changing only mobile would make the two clients disagree.
- **Trigger:** the next branch that changes the web contacts pages.
