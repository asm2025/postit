# G0 verification (human checks)

Human checks for `docs/plans/2027-01-02-g0-public-pages-developer-apps.md`. These run on
the development stack once the branch is done. An agent cannot do them because they need
the running development stack, a real browser and phone, and a person judging rendered
pages and external-browser launches.

- [ ] **Development stack serves the legal pages with readable chrome.** Start the
  development stack (`./compose.sh up --app` and/or `cargo dev`) and open
  `https://postit.local:44310/legal/privacy`, `/legal/terms`, and `/legal/data-deletion`
  signed out. Confirm each renders with the postit wordmark, a single title heading,
  sibling navigation that marks the current page, readable prose in light and dark mode,
  and that a reload with the ETag returns `304`. Confirm the configured templates' HTML
  comments and placeholders do not show stripped markup or broken layout.
  - Why an agent cannot do it: needs the running development stack, a browser with the
    dev certificate, and visual/theme judgment in light and dark mode.
  - Trigger: after the G0 branch is merged, before starting the G1 deployment work.

- [ ] **Web app links to the configured legal pages.** On `https://postit.local:44315`,
  confirm the sign-in screen shows the quiet legal footer with Privacy policy, Terms of
  service, and Data deletion (only for configured pages), and confirm each opens in a new
  tab. Sign in and confirm the same footer appears at the bottom of the signed-in shell
  and that links open in a new tab. Confirm it stays readable in RTL if forced and does not
  appear when all `[legal]` paths are cleared.
  - Why an agent cannot do it: needs the development web server/browser, a signed-in
    Zitadel session, and visual judgment of the footer placement.
  - Trigger: after the G0 branch is merged, before starting the G1 deployment work.

- [ ] **Mobile dev build shows and opens legal links.** Run the mobile dev build against
  the development stack, open Profile and the sign-in screen, and confirm the Legal section
  lists Privacy policy, Terms of service, and Data deletion for configured pages; tap each
  and confirm it opens the exact public URL in Chrome/the system browser. Sign out and
  confirm the sign-in screen shows the same links. Confirm both disappear when the
  `[legal]` paths are unset.
  - Why an agent cannot do it: needs an Android device or emulator, the development stack,
    and hands-on taps that leave the app for the system browser.
  - Trigger: after the G0 branch is merged, before starting the G1 deployment work.
