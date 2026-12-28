# Zitadel v4.23.2 and Login V2: verification

Human checks for plan `2026-12-26-zitadel-upgrade-login-v2`. Each entry names the item, why an agent cannot do it, and its trigger.

## Before merging

### Approve the development reset

- **Item:** approve `./compose.sh down --volumes` for the development stack (Task 8, Step 1). It deletes postit's development data and every development Zitadel user. A `./db.sh backup` made first is only a copy to read from: every user gets a new ID, so nobody can sign in to the restored rows.
- **Why an agent cannot do it:** the data belongs to the maintainer, and the deletion cannot be undone.
- **Trigger:** Task 8.
- **Resolved 2026-12-26:** the maintainer approved the reset (1 postit user, 0 connected accounts, 0 posts before it). The reset, bootstrap twice, `--check`, and the Task 8 checks below ran on the upgraded stack.

### Decide on the sign-up verification link in another browser

- **Item:** Task 8, Step 4 expected the sign-up verification link opened in another browser to end on postit's sign-in page. On Login V2 it ends on Zitadel's `/ui/v2/login/verify/success` "User verified" page, with no link back to postit. The password reset link in another browser does end on postit's `/login`, and both links in a second tab end at "Waiting for approval". Decide whether "User verified" is acceptable (the person opens postit and signs in) or whether Zitadel's Login V2 redirect needs a setting or upstream change.
- **Why an agent cannot do it:** it is a product decision about upstream Login V2 behavior; no postit setting controls the post-verification redirect.
- **Trigger:** before merging.
- **Resolved 2026-12-27:** the maintainer accepts "User verified" as the end of that link; the person opens postit and signs in. `docs/deployment.md` describes it.

### Re-pack the vault

- **Item:** run `./vault.sh pack` after `zitadel-login.env` exists, and commit `!ref/vault.7z`. Without it, a fresh clone cannot start the stack from the archive.
- **Why an agent cannot do it:** only the maintainer packs the vault.
- **Trigger:** after Task 8, Step 2.
- **Resolved 2026-12-27:** the maintainer re-packed the vault and committed `!ref/vault.7z`.

### Look at the login pages

- **Item:** in light and dark, on a desktop and a phone width, look at the login name, password, sign-up, verification, and reset pages. Check the logo, colors, theme buttons, and password eye, and that a password manager offers to save the password.
- **Why an agent cannot do it:** it is a judgment of appearance, and password managers do not run in the test browser.
- **Trigger:** after Task 8.
- **Partial check 2026-12-27.** Reviewed the email, password and registration pages in Chrome 159 on the development stack at 1366 × 768 and 375 × 812 in light and dark modes. The theme buttons switched the colors and logo, the fields fit without horizontal scrolling, and the password eye showed and hid the entered text. Registration needed vertical scrolling at both sizes. The email page briefly showed “Welcome back!” before settling on “Sign in to postit”. In System mode the email page added and removed the dark theme class as the emulated preference changed. Still open are the verification and reset pages and a password manager's save prompt.

- **Layout check 2026-12-28.** Opened Verify user, User verified and Set Password directly for the development member in Chromium at 375 × 812 and 1366 × 812. All three switched logo and colors with the system theme and fit both widths without horizontal scrolling. Set Password needed vertical scrolling and showed an eye on both password fields. The page reported sending a new code. No code or password was submitted. A password manager's save prompt remains open.

### Press Back on the login page

- **Item:** in Chrome and Firefox, sign in to postit, end the session in Zitadel (sign out in its console), and reload postit. On the password page press Back. postit must show its sign-in page, not "Loading".
- **Why an agent cannot do it:** the page must come from the browser's back/forward cache, which automated browsers normally turn off; the unit test only simulates the event.
- **Trigger:** after Task 8, Step 3 passes.
- **Partial check 2026-12-27.** Signed in through Login V2 in isolated Playwright contexts, cleared only those contexts' cookies to simulate session loss, then reloaded postit. Both Chrome 159 and Firefox 157 reached the password page. Browser Back returned to `/login` with “Sign in to postit” and a visible Sign in button in both. Chrome reported `pageshow.persisted === true`, confirming a back/forward cache restore. Firefox reported `false` even with the Vite WebSocket intercepted on a second run. The console offered “Logout All Users”, which was not used. The exact console sign-out sequence and a confirmed Firefox cache restore remain open.

- **Repeat check 2026-12-28.** After clearing cookies in isolated signed-in browser contexts and reloading, Back from the password page returned to `/login` with Sign in visible in Chrome 159 and Firefox 157. Only Chrome reported `pageshow.persisted`. Firefox cache restoration and the console sign-out sequence remain open.

- **Static build check 2026-12-28.** Repeated the cookie-loss check against the existing web build served by Vite preview without the development WebSocket. Back returned to `/login` with Sign in visible in both browsers. Chrome restored the page from cache. Firefox still reported `pageshow.persisted === false` with ten session history viewers allowed. This run did not end sessions in the Zitadel console.

- **Sign-in regression run 2026-12-28.** All three `signin.spec.ts` tests passed on the native development stack, covering reload, a different login hint and sign-out.

- **Zitadel Console sign-out sequence and bfcache check 2026-12-28.** Against the built web client served by Vite preview (`Cache-Control: no-cache`, zero `unload`/`beforeunload` listeners, zero WebSockets), signed in to postit, opened `https://postit.local:44300/ui/console` in the same isolated Playwright context, clicked **Logout All Users** (the only logout button in Console's avatar menu; hits `/oidc/v1/end_session` and ends on `/ui/console/signedout`), reloaded postit to reach Login V2's password page, and pressed Back. Both **Chromium** and **Firefox** (default prefs and `browser.sessionhistory.max_total_viewers: 10`) returned to `/login` with “Sign in to postit” and **Sign in** visible (not stuck on “Loading”). In this headless Vite preview setup both browsers reported `pageshow.persisted === false` (`navType: "back_forward"`, `notRestoredReasons: null` in Chromium), even on a clean `/login` → `loginname` → Back probe; enabling `fission.bfcacheInParent: true` hung Playwright's Firefox protocol after `goBack()`. Real Firefox browser bfcache restoration remains open for a human check.

### Sign in from the mobile app

- **Item:** on an Android device or emulator, and on iOS if one is available, sign in, close and reopen the app, and sign out.
- **Why an agent cannot do it:** the smoke test needs a person to type the password in the system browser.
- **Trigger:** after Task 8, Step 5 passes.
- **Passed on Android 2026-12-27.** Built the development debug APK from this checkout and installed it in a temporary Pixel_API_35 emulator session. Signed in as the development admin through Login V2 in a Chrome custom tab and reached the admin dashboard. Force-stopped the app and launched it again. The dashboard returned without another sign-in. Profile → Sign out returned to “Sign in to postit”, which remained visible on a second check. The emulator was slow and Chrome had to be restarted before the successful run. No iOS device was available.

## At the first deployment

### Login V2 on qa and production

- **Item:** set up the login container, its token, its cookie secret, and the instance settings as `docs/deployment.md` describes. Then walk sign-up and password reset, including a link opened in another browser.
- **Why an agent cannot do it:** it needs the hosts, their secrets, and a real mailbox.
- **Trigger:** plan 03 G1, with the identity-mail checklist.

## Task 8 results (agent-run, 2026-12-26)

- Reset and bootstrap: `down --volumes`, `up`, `cargo xtask zitadel-bootstrap` twice (second run changed nothing), `--check` exit 0.
- Playwright on the reset stack: `smoke --workers=1` 3/3; `signin d4a --workers=1` 7/7.
- Identity mails from Papercut: all four (sign-up and reset, each in a second tab and another browser) had postit's HTML layout. The sign-up link in another browser ended at Login V2's "User verified" page; see the entry above.
- Mobile return on the real stack: both the Android and iOS client IDs returned `postit-dev://auth/callback?code=...`.
- Throwaway users deleted: 9 Zitadel users and 3 pending postit rows.
- Not exercised: `compose up` against an existing v4.19.1 database volume (the old volume was removed by the approved reset). `doctor`'s old-nginx failure path is covered by `tests/scripts/doctor.sh`; a developer still on v4.19.1 should reset as the README says.
