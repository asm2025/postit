# Zitadel v4.23.2 and Login V2: verification

Human checks for plan `2026-12-26-zitadel-upgrade-login-v2`. Each entry names the item, why an agent cannot do it, and its trigger.

## Before merging

### Approve the development reset

- **Item:** approve `./compose.sh down --volumes` for the development stack (Task 8, Step 1). It deletes postit's development data and every development Zitadel user. A `./db.sh backup` made first is only a copy to read from: every user gets a new ID, so nobody can sign in to the restored rows.
- **Why an agent cannot do it:** the data belongs to the maintainer, and the deletion cannot be undone.
- **Trigger:** Task 8.

### Re-pack the vault

- **Item:** run `./vault.sh pack` after `zitadel-login.env` exists, and commit `!ref/vault.7z`. Without it, a fresh clone cannot start the stack from the archive.
- **Why an agent cannot do it:** only the maintainer packs the vault.
- **Trigger:** after Task 8, Step 2.

### Look at the login pages

- **Item:** in light and dark, on a desktop and a phone width, look at the login name, password, sign-up, verification, and reset pages. Check the logo, colors, theme buttons, and password eye, and that a password manager offers to save the password.
- **Why an agent cannot do it:** it is a judgment of appearance, and password managers do not run in the test browser.
- **Trigger:** after Task 8.

### Press Back on the login page

- **Item:** in Chrome and Firefox, sign in to postit, end the session in Zitadel (sign out in its console), and reload postit. On the password page press Back. postit must show its sign-in page, not "Loading".
- **Why an agent cannot do it:** the page must come from the browser's back/forward cache, which automated browsers normally turn off; the unit test only simulates the event.
- **Trigger:** after Task 8, Step 3 passes.

### Sign in from the mobile app

- **Item:** on an Android device or emulator, and on iOS if one is available, sign in, close and reopen the app, and sign out.
- **Why an agent cannot do it:** the smoke test needs a person to type the password in the system browser.
- **Trigger:** after Task 8, Step 5 passes.

## At the first deployment

### Login V2 on qa and production

- **Item:** set up the login container, its token, its cookie secret, and the instance settings as `docs/deployment.md` describes. Then walk sign-up and password reset, including a link opened in another browser.
- **Why an agent cannot do it:** it needs the hosts, their secrets, and a real mailbox.
- **Trigger:** plan 03 G1, with the identity-mail checklist.
