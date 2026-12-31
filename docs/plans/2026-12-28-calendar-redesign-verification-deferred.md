# Calendar redesign verification deferred

The maintainer deferred entries 2 and 4 from the [calendar verification checklist](2026-12-28-calendar-redesign-verification-done.md)
on 2026-12-28. Neither check blocks merging.

## 2. On a real phone or tablet

Only an Android emulator was available.

- **Regression run 2026-12-31.** All 15 fixed-data cases in `e2e/d5.spec.ts` passed against the development stack in Chromium, including sideways swipes, edge scrolling and drops in both directions, landscape layout, and the existing Month and Week screenshots. No snapshots were updated. The test that schedules a post was excluded. Physical touch and NVDA checks remain open.

- **Item:** on a real phone or tablet (Android and iOS browsers), open the calendar with scheduled posts. A
  sideways swipe in Month, Week, and Work week scrolls the grid in both directions, moves and opens nothing, and
  the page does not scroll sideways. Press and hold a post for about half a second, then drag it, including to a
  day that was off screen: the grid scrolls at the edge and the post drops where the finger is. A tap enlarges
  the post in place. No browser's own context menu appears on press and hold. Use the enlarged post's **⋯**
  button to open the menu on touch.
- **Why an agent cannot do it:** it needs real touch hardware and the browser's own gesture handling (long-press
  context menus, kinetic scrolling, overscroll, and touch scrolling inside the grid frame); Playwright's touch
  events and emulation cannot reproduce the feel, and a person must judge it.
- **Trigger:** Run on each platform when a physical phone or tablet is available. Record the device,
  browser and result for each platform.

## 4. With NVDA: post name, enlarged post, and the Shift+F10 menu

- **Item:** with NVDA on Windows, focus a post and hear its time, text, and status announced. Press Enter and hear
  the enlarged post announced, with its date and time, status, full text, accounts, and campaign. Press
  Shift+F10 (or the keyboard's menu key) on a post and hear the **Post actions** menu and its items (**Open post**,
  and **Move to…** when the caller can move it). Dismiss the menu or shrink the enlarged post with Escape or a
  click elsewhere and confirm focus returns to the post.
- **Why an agent cannot do it:** it needs Windows with NVDA and a person to listen to the announcements; the
  component tests assert the text, roles, and focus in the DOM only.
- **Trigger:** the D4 batched verification run.
- **Partial check 2026-12-28.** In Chrome 159 on an RTL Month view, the accessibility tree exposed
  time, post text and Scheduled on the mock post. Enter opened Post details with the text, status
  and Mock account. Shift+F10 opened Post actions with Open post and Move to…. Escape returned focus
  to the same post from both. This post had no campaign. Listening with NVDA remains open.
- **Campaign accessibility check 2026-12-28.** In Chromium against the built web client with mocked calendar data containing a campaign (`Winter`), Enter on the scheduled post opened `dialog "Post details"` exposing `time: Mon, Dec 21, 9:00 AM`, `text: Scheduled`, `button "More options"`, `paragraph: Winter menu launch`, `heading "Accounts" [level=2]`, `listitem: Mock Shop`, and `paragraph: "Campaign: Winter"`. Escape returned focus to the same post block. Listening with NVDA remains open.
