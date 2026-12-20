# Web sidebar pin and resize: human verification

Checks from `2026-11-28-web-sidebar-pin-resize.md` that an agent could not do. The agent's own browser
pass (Chrome, `pnpm dev` on the Docker stack, 2026-11-28) covered: drag stops at 15% and 90%, arrow
keys resize the focused handle, the width survives a reload, unpin and pin with focus on the menu
button and the "Unpin sidebar" button, edge hover leaves focus on the page, the overlay at exactly the
saved percentage (35% of 1920px), the content panel scrolls while the sidebar stays put, the page is
not remounted across the `md` breakpoint (checked in a resized same-origin iframe, since the browser
window could not be resized), the mobile sheet (modal, close button, 24rem cap) closing when the
window widens, and RTL placement of the panel, handle, edge strip, and sheet.

## 1. Touch device

- **Item:** on a tablet at least 768px wide (or a touch laptop), drag the docked sidebar's handle by
  touch; unpin and open the overlay from the menu button (a touch screen has no hover, so the edge
  strip does not help there); close it by tapping the page. On a phone, open and close the modal sheet
  and rotate to landscape and back with text typed into a form: the text stays.
- **Why an agent cannot do it:** needs a real touch device; the browser tools only send mouse and
  keyboard input.
- **Trigger:** before merging this branch.
- **Skipped 2026-11-30:** the maintainer chose not to run this check.

## 2. Screen reader

- **Item:** with NVDA or VoiceOver, check that the handle is announced as "Resize sidebar" with its
  value, the pin button's name flips between "Pin sidebar" and "Unpin sidebar", and the overlay opened
  from the menu button is announced as a dialog.
- **Why an agent cannot do it:** needs a person listening to a real screen reader.
- **Trigger:** before merging this branch.
- **Skipped 2026-11-30:** the maintainer chose not to run this check.
