# Consolidated human verification (open items from D0c, D1, C1/C2, D2)

Checks only a person can do, moved here on 2026-11-27 from three older verification files so the open items live in one place. Each entry names its origin, why an agent cannot do it, and its trigger. Mark an entry resolved with the date and result; when every entry is resolved, `git mv` this file to `2026-11-27-consolidated-verification-done.md`.

Origins: D1 = `2026-10-29-d1-publishing-engine-notifications-verification-done.md`, C1/C2 = `2026-10-30-c1-c2-contacts-email-agent-verification-done.md`, D2 = `2026-11-06-d2-drafter-verification-done.md`, D0c = `2026-10-24-d0c-branded-identity-emails-deferred-done.md` (moved here on 2026-12-22). Each origin file holds the full history of its entries.

## Email and push (D1, C1/C2)

### A campaign through Papercut, checked in its UI (C1/C2)
- **Item:** with the Docker stack and Papercut, send a campaign with an image, a button, and open tracking on, to a list with one merge-field contact, one without, and one `unsubscribed`. In Papercut confirm: one message per subscribed contact with an HTML and a plain-text part; merge values and fallbacks right; the footer shows the postal address and the unsubscribe link; `List-Unsubscribe` and `List-Unsubscribe-Post` headers present; the image loads; the button goes through `/public/t/c/…` to its destination; the unsubscribed contact got nothing. Follow the unsubscribe link: the page asks to confirm, and confirming marks the contact `unsubscribed`. Send `POST /api/v1/accounts/{id}/test-email`: it arrives without the unsubscribe headers and its footer link shows the "this was a test" page.
- **Why an agent cannot:** needs Papercut's UI and a person's browser session on `postit.local`.
- **Trigger:** any time (the D3 exit flow passed on 2026-11-27 with the basic campaign checks); repeat once in D4 when the web composer can send a campaign.
- **D4d:** the web composer can now send a campaign. The repeat, with the raw HTML block's link, script, and external image added, is entry 2 of `2026-11-28-d4d-email-onboarding-verification-done.md`; mark this entry resolved with it.
- **Resolved 2026-12-20** with that entry (the `d4d.spec.ts` run, its mail read from Papercut's files).

### Live alert and digest email (D1)
- **Item:** with a real SMTP provider, confirm a critical notice sends one alert email about two minutes later (several notices of one job coalesced into one email), the daily comment digest arrives at 08:00 in the user's time zone, and both render correctly in common mail clients. (The development alert email for a failed delivery was already received on 2026-11-08.)
- **Why an agent cannot:** needs a real provider account, credentials, and real mailboxes.
- **Trigger:** plan 03 G1, with the identity-mail checks.

### Sign-up and set-password forms (D0c)
- **Item:** sign up a new user in the browser, open the verification email and confirm it, then reset the password from the emailed link and sign in with the new one. The emails themselves were checked in D0c; the forms the links open were not.
- **Why an agent cannot:** it means typing new passwords and creating an account by hand.
- **Trigger:** plan 03 G1, with the identity-email checklist in `docs/deployment.md`; or any time on the development stack.
- **Status 2026-12-22 (open, one defect):** an agent walked the flow on the development stack (the Docker web client on `https://postit.local:44315`, Zitadel on 44300) with a Playwright script in fresh browser contexts, reading the mail from Papercut's files. Passed: registration; the "Finish setting up your postit account" email, whose link opens "Activate User" with the code filled in and ends on "Email verified and Password successfully set"; the "Reset your postit password" email, whose link opens "Set Password" with the code filled in and ends on "Password successfully set"; sign-in with the new password (ends at "Waiting for approval", as a new user should); refusal of the old one ("Password is invalid"). The forms are readable, in English, and carry the postit logo and colors. **Failed:** the return to postit when the emailed link opens in a new tab, as links from mail normally do. "Next" ends on postit's sign-in page with "Sign-in could not be completed. Try again.", because the web client keeps the pending sign-in in `sessionStorage` (`stateStore` in `web/src/auth/userManager.ts`), which is per tab. Reproduced with the reset link, and with a sign-in continued in a second tab, where pressing "Sign in" once more reached "Waiting for approval"; the verification link failed the same way when opened without the first tab's `sessionStorage`. Wording: the sign-up email ("Choose a password to finish setting it up") and "Activate User" ("set your password") ask for a password the person already chose on the registration form. The throwaway user `signup-mxxzv0dw@postit.com` was left behind, pending. Resolve this entry once the return to postit is fixed and the two links are walked again.
- **Status 2026-12-22 (open, new-tab return fixed, another browser still fails):** `web/src/auth/SessionProvider.tsx` now starts one fresh sign-in, at most once per tab, when the callback lands in a tab without the sign-in state. An agent walked both links again with Playwright: the new web build, served by a local proxy in place of the one in the running image, against the development stack's API and Zitadel. The verification link and the reset link, each opened in a second tab, ended at "Waiting for approval" with no error; a sign-in continued in a second tab made exactly one restart. **Still failing:** the reset link opened in a separate browser session. The password is set, but "Next" goes to Zitadel's own login page, and signing in there lands on Zitadel's Management Console, never on postit. The web client is not involved; `cargo xtask zitadel-bootstrap` sets no default redirect in the login policy, the likely cause (not tested). The wording finding above is unchanged. A second throwaway user, `signup-mxy08w33@postit.com`, was left behind, pending. Still to do: fix that return, and check the new-tab links once on an image rebuilt with this change.
- **Resolved 2026-12-22:** `cargo xtask zitadel-bootstrap` now sets the organization's login policy `defaultRedirectUri` to the web client's root (it was unset, so Zitadel fell back to its console); `docs/deployment.md` step 7 says the same for qa and production. Run twice against the development Zitadel: the first run changed only that field, the second nothing. An agent then walked every case with Playwright, with the new web build served by the same local proxy: the verification link and the reset link each ended at "Waiting for approval" with no error, both in a second tab and in a separate browser session (there the person lands on postit's sign-in page and signs in once), as did an ordinary sign-in. Zitadel's console address still opens its own login page. Not checked: the web client inside a rebuilt image (the running one predates the fix), and qa or production. Still open as a wording nit, not fixed here: the sign-up email and "Activate User" ask for a password already chosen. Two more throwaway users, `signup-mxy2oeqxs@postit.com` and `signup-mxy2oeqxt@postit.com`, were left behind, pending.
- **Checked again 2026-12-24 on the rebuilt image:** with the Docker web client itself on `https://postit.local:44315`, no proxy, an agent walked the verification link and the reset link, each in a second tab and in a separate browser session (Playwright, Chromium). All four ended at "Waiting for approval" with no error. qa and production are still unchecked. Two more throwaway users, `signup-my1ui5q4t@postit.com` and `signup-my1ui5q4s@postit.com`, were left behind, pending.

### Rendering in real mail clients (C1/C2)
- **Item:** send a campaign (every block type, a long text block, an image with a link) to Gmail (web and Android), Outlook (web and desktop), and Apple Mail (macOS and iOS), at desktop and phone widths. Confirm the layout holds, Gmail does not clip it (HTML under 100 KiB), the plain-text part reads well, and the message avoids spam with SPF, DKIM, and DMARC set (check the `dns-check` findings for the sending domain).
- **Why an agent cannot:** needs real mailboxes, a real sending relay and domain, and a person looking at each client.
- **Trigger:** plan 03 G1, once a public sending domain exists.

### One-click unsubscribe from a real mail client (C1/C2)
- **Item:** in Gmail and Apple Mail (and Outlook where offered), use the client's own "Unsubscribe" button on a received campaign (RFC 8058 one-click). Confirm the contact becomes `unsubscribed` with an `unsubscribed` suppression and the next campaign skips the address. Open the footer link in a browser: the `GET` page changes nothing until the confirm button is pressed.
- **Why an agent cannot:** the request comes from the mail provider's servers to a public `server.public_url`; needs a public deployment, a real mailbox, and a person clicking.
- **Trigger:** plan 03 G1.

### Real TLS and STARTTLS against a relay (C1/C2)
- **Item:** connect email accounts to a real SMTP relay with `tls = starttls` (port 587) and with `tls = tls` (port 465); send a test email and a small campaign through each. Confirm the certificate is checked against the configured host name (another name's certificate must fail), login works over the encrypted session, and a relay without STARTTLS is refused rather than used in clear.
- **Why an agent cannot:** needs relay credentials only the maintainer holds.
- **Trigger:** plan 03 G1, or earlier when relay credentials are at hand.

### Real push services and UnifiedPush distributors (D1)
- **Item:** send a push through Chrome (FCM), Firefox (Mozilla autopush), Safari (Apple web push), and a UnifiedPush distributor on Android (for example ntfy, including one on a LAN with `push.allow_private_endpoints` on). Confirm delivery and the `410` cleanup.
- **Why an agent cannot:** needs real browsers and devices subscribed to the live services; CI never calls them.
- **Trigger:** D6 (mobile push, UnifiedPush) and plan 03 G1 (browser services).

## AI drafter providers (D2)

Moved on 2026-11-30 to `2026-11-30-ai-providers-verification-deferred-done.md`: they wait for provider
keys and no longer keep this file open.
