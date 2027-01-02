# Web calendar redesign: design

Date: 2026-12-28. Replaces the views, toolbar, and drag of `docs/specs/2026-12-20-d5-web-calendar-design.md` (D5). It lands before D6a, so the mobile preferences screen can include the new settings.

## Intent

The D5 calendar works, but its toolbar is confusing: everything sits in one wrapping row, and **Previous**, **Today**, and **Next** read as if they moved by a day. Its look is plain, the week has no hours, and there is no work week. This redesign gives the page a clear toolbar, an hourly week like Outlook's, a work week, and settings for the first day of the week and the work days. It keeps postit's pink.

The maintainer approved a clickable mockup and this design on 2026-12-28, then two changes to it the same day: a click enlarges the post instead of opening its page, and the toolbar puts its buttons first so they never move.

## Goals

- Four views: **Month**, **Week**, **Work week**, and **Agenda**, drawn by FullCalendar 7 in postit's colors, in both themes and both directions.
- One toolbar row, with an optional second row for warnings and results.
- Week views with all 24 hours, in 15-minute steps. A drag there changes the time as well as the day.
- Per-user settings for the first day of the week and the work days, automatic until the user chooses.
- A saved time zone is always respected, `UTC` included. The device's zone is used only while none is saved.
- Clicking an empty slot starts a post for that date and time.
- Clicking a post enlarges it to show its content. Right-clicking it shows what can be done with it.

## Non-goals

- Post end dates, blocks longer than 15 minutes, resizing, multi-day bars, and campaign limits. They are the next spec. Until then every block is 15 minutes and cannot be resized.
- A working-hours setting.
- Dragging with the keyboard. **Move to…** covers it.
- Mobile screens, recurrence occurrences (E1), and FullCalendar's paid plugins.

## Anti-goals

- Drawing days in the browser's zone when the user saved another one.
- A post left on its new time after the server refused the move.
- Posts silently missing from the work week.
- Buttons that move under the pointer when the period or the view changes.
- A click on a post that leaves the calendar.
- Styling through FullCalendar's generated class names (`fc-breezy-…`), which change between releases.

## Approaches

1. **FullCalendar 7, MIT packages, with our own toolbar (chosen).** It has every view we need, named time zones without a plugin, right-to-left, hidden days, and a check on each position during a drag. It adds about 95 KB compressed, and it has no keyboard drag.
2. **react-big-calendar.** Its work week is fixed to Monday to Friday and is computed in the browser's zone. Time zones come from a date library's global default.
3. **Restyle the D5 views.** The least risk, and it keeps keyboard drag, but the hourly grid would be ours to build and maintain.

Also ruled out: CalendarKit (shades non-work days instead of hiding them, and does not document right-to-left), SVAR (agenda and time zones are paid), Untitled UI (browser zone only, and its event calendar is not in its MIT repository), and react-datepicker (a date input).

D5 rejected FullCalendar because named zones needed a Luxon plugin and its look had to be overridden. Version 7 needs no such plugin and takes its colors from CSS variables.

## The page

```text
Calendar
[Today]  [All campaigns ⌄]  (‹) (›)  December 2026     [ Month | Week | Work week | Agenda ]
[ 2 posts are on days outside your work week.  Show the full week ]        only when needed
+------------------------------------------------------------------------------------------+
|                                        the calendar                                      |
```

### Toolbar

- The order is Outlook's: buttons first, title last. The title is the only part whose width changes, so nothing it does moves a button. Every button keeps its place when the period or the view changes; the campaign filter has a fixed width and cuts off a long name, and the views keep one font weight.
- Round arrow buttons sit directly before the title, so they clearly change the period it names. Their accessible name and tooltip say which: "Previous month", "Next week", "Previous work week", "Next 30 days".
- The title is the month and year in **Month**, and the first and last day in the other views ("Dec 27, 2026 – Jan 2, 2027").
- **Today** is a flat, pink-tinted pill, disabled while today is in the period. In **Work week** the whole week counts, so on a day off it is not a button that does nothing.
- The campaign filter is beside **Today**. It keeps D5's options.
- The views are one segmented control, with the current view in solid pink and `aria-pressed`.
- The time zone is not shown.
- On a narrower page the views move to a second line, and on a phone the arrows and title move below **Today** and the filter. There the four views share the full width, so all of them stay visible. The page's width decides this, never the title's length.
- Every control is at least 44 px high.

### Second row

It holds the work-week warning, the results of moves, and "Nothing scheduled in these days." when the period has no posts, and takes no space when it has none of them. An empty grid stays on screen, so a slot can still be clicked. Results stay in D5's always-mounted `role="status"` region, with the same messages and the same clearing rules. "Moved to …" now names the time as well as the day.

### Views

| View | Shows | Arrows move by |
|---|---|---|
| Month | Six weeks. At most three posts a day, then "+N more", which lists the day | a month |
| Week | Seven days, all 24 hours | 7 days |
| Work week | The week without the days that are not work days | 7 days |
| Agenda | 30 days as a list, leaving out days without posts | 30 days |

- The page fills the window, and the grid scrolls inside it. The grid is at least 24rem high; in a shorter window, such as a phone on its side, the page scrolls too.
- **Narrow windows:** the grid does not squeeze its days. Each day column in **Month**, **Week**, and **Work week** is at least 7rem wide, and below that the grid scrolls sideways inside its own frame, weekday names included. The page and the toolbar never scroll sideways. **Agenda** is a list and needs no minimum.
- A grid that scrolls sideways opens with today in the middle, when today is in the period. A post dragged near its left or right edge scrolls it.
- Today's number is in a pink circle. Days outside the month are shaded. Week views draw a line at the current time.
- Week views open scrolled to the current time with about an hour above it, never before midnight. Weeks without today open at the same time of day.
- Week views have 15-minute slots, tall enough for one line of text. At most three posts sit side by side, then "+N more".
- **Agenda** loses **Show more**: the arrows already reach the next 30 days.
- Work week: when posts that pass the campaign filter fall on hidden days of that week, the second row says how many, with a **Show the full week** button that opens Week on the same dates.

### Posts

- A post is a block with a status glyph, its time, and its first line of text. The block is tinted with the campaign's color, or a neutral tone without a campaign. The text keeps the normal text color, so its contrast does not depend on the campaign's color.
- The glyph differs in shape for each status, so status never depends on color alone. Finished posts are muted by color, not opacity, as in D5.
- A post whose move is pending has a dashed border.
- **A click, a tap, or Enter enlarges the block** in place, over its neighbors. It shows the post's content and nothing to act on: date and time, status, the whole text with its photos and link, the accounts with their platform badges, and the campaign. It never leaves the calendar. Escape or a click elsewhere shrinks it again, and focus returns to the post.
- The calendar holds only a post's first line, so the enlarged block shows that line at once and loads the rest. If loading fails, the first line stays, with the error.
- The content is the post as it is now, like its first line. When some accounts have their own version, a line says so.
- **A right-click opens a menu**: **Open post**, and **Move to…** when the caller can move it. The keyboard's menu key and Shift+F10 open it on the focused post.
- Touch has no right-click, and press and hold drags. So the enlarged block has one small **⋯** button in its corner that opens the same menu.
- A click that only closes an enlarged block, a menu, or a "+N more" list does not also start a new post.
- The accessible name of a post is its time, text, and status, as in D5.

### Opening view

- The URL keeps `view`, `date`, and `campaign`; `view` gains `workweek`. A view in the URL wins.
- Without one, the page opens the last view used in this browser (`localStorage`, tolerating blocked storage), and **Month** the first time.
- Below 960 px it opens in **Agenda** instead. The other views stay available, and using them there does not change the remembered view.

### Starting a post from an empty slot

- Clicking a free slot opens `/compose/new` with the date and time in the URL. The publish dialog then starts on "later" with them filled in, and the user can change them. Nothing is created or scheduled by the click.
- In **Month**, which has no hours, the time is 9:00 AM, or the next quarter hour when 9:00 has passed today.
- A slot in the past does nothing. Neither does any slot for a caller who cannot write posts in this workspace.
- If the time has passed when the publish dialog opens, the dialog starts as it does today.

## Moving posts

D5's rules stay: who can move a post, `If-Match` with the item's own tag, the pending overlay instead of cache writes, the handling of each answer (200, 409, 412, 422, 403, offline), and several moves at once. What changes:

- The whole block drags; there is no handle. On touch, press and hold for about half a second. A plain swipe scrolls, sideways too.
- **Month:** a drop changes the day and keeps the time.
- **Week and Work week:** a drop changes the day, the time, or both. The time moves in steps of 15 minutes from the post's own time, so a post at 9:07 dragged one step goes to 9:22, and one dragged only sideways stays at 9:07.
- **Agenda:** no drag.
- A position at or before the current time is refused during the drag. If the time passes between that check and the drop, nothing is sent and the page says so, as today.
- A drop sends the new wall-clock time and the zone, so the server still settles clock changes. An ambiguous or missing time opens **Move to…** on the dropped time, as today.
- FullCalendar never owns a position. The drop is reverted in FullCalendar at once, and the pending overlay draws the new place, so a refused move has nothing to undo.

`@dnd-kit/core` has no other user and is removed, with D5's keyboard-drag strings.

## Time zone

- The calendar works in the user's saved zone.
- **A saved zone is a choice and is always used, `UTC` included.** `UTC` is not a stand-in for "not set".
- **None saved:** the setting is `NULL`, and the calendar uses the browser's zone. The web then saves that zone: the setup wizard's first step asks for it, and after setup is finished or skipped the app saves it by itself. The server takes a detected zone only while none is saved, in one atomic update, so a device never overwrites a choice made on another. The user can change the zone in the settings at any time, from any device.
- The rule is one shared function. The publish dialog, queue, history, job, composer, and home pages use it too, so a post opened from the calendar shows the same time there. It replaces the publish dialog's and Profile's present rule, which treats a saved `UTC` as not set.
- What the server sends by itself (emails, pushes, the digest hour, and the daily email limit) uses UTC until a zone is saved, as today.
- FullCalendar gets the current time from the app's clock (`web/src/lib/clock.tsx`), so the current-time line, today, and the tests agree.

## Settings

A **Calendar** group in Profile, after the notification settings that hold the time zone:

- **First day of the week:** Automatic, or any day.
- **Work days:** Automatic, or any set of at least one day.

"Automatic" names what it means now, for example "Automatic (Sunday)". It comes from the region of the browser's language, `Intl.Locale(navigator.language).getWeekInfo()` or `weekInfo`: its first day, and the days that are not its weekend. Without that data it is Sunday, and Monday to Friday. Websites cannot read the operating system's own week setting.

The settings belong to the person. In someone else's workspace, a delegate sees their own first day and work days.

### Backend

- `user_preferences` gains `week_starts_on` (nullable text) and `work_days` (nullable text array). `NULL` means automatic. Checks in the database allow only the seven lowercase English day names, and one to seven distinct `work_days`.
- `timezone` becomes nullable without a default, and new users start with `NULL`. `GET /me/preferences` returns `null` for it. The update gains `device_timezone`, which is saved only while no zone is.
- They go into `0001_InitialSchema.sql`, under the one-migration rule, so existing development databases must be reset.
- `GET /me/preferences` returns both. In the update, a missing field changes nothing and `null` returns to automatic, the pattern campaign dates already use. An invalid value answers `422 validation_failed`. `work_days` are stored and returned in week order, Monday first.
- Regenerate the OpenAPI document, the web schema, the Dart client, and the sqlx cache.

## Look

- FullCalendar's Breezy theme, with its `--fc-breezy-*` color variables set from postit's tokens in both themes. Anything else uses FullCalendar's documented class and content hooks.
- FullCalendar's popover, the enlarged block, and the menu use the same surface, border, and radius. The block grows from its own place, without the animation when the user asked for reduced motion.
- The calendar page is loaded on demand, so FullCalendar does not slow the first page.
- `docs/design/system/components/Calendar/` (`README.md` and `preview.html`) is updated to match.

## Tests

- **Backend:** both settings round-trip; missing versus `null`; each invalid value; the database checks; one user's settings never reach another; a new user has no zone; a detected zone fills only an unset one and never replaces a chosen `UTC`.
- **Units:** the automatic first day and work days for several regions and without week data; the shared zone rule, with a saved `UTC` kept; saving the browser's zone once, and never over a choice; the opening view (URL, remembered, narrow, blocked storage); the count of posts on hidden days; the opening scroll time just after midnight; the 9:00 rule for month clicks.
- **Component, in both directions:** each view shows posts on the right day around midnight, with the browser in another zone, and in a week with a clock change; the filter; "+N more"; the enlarged block with its content, while loading and after a failure; the menu by right-click, by keyboard, and from **⋯**, for an owner, a `view` delegate, and a limited delegate; the warning and its button; unknown kinds ignored; the publish dialog starting from a slot's time, and from one that has passed; a click that closes an enlarged block starts no post.
- **Moves:** jsdom has no layout, so component tests call the drop handler directly. They cover D5's cases for each answer, plus a time change, 9:07 staying 9:07 on a sideways move, a position in the past, and two moves at once.
- **E2E (`web/e2e/d5.spec.ts`, opt-in):** real drags in Month and Week, in both directions; a click on an empty slot; at phone width, a sideways scroll, today in view, and a drag that scrolls the grid; the toolbar's buttons staying put through a year of months and every view; new screenshots of Month and Week in both directions.
- **Human checks**, in the plan's `-verification.md`: accepting the new screenshots, and the feel of dragging on a real touch device. They replace the open drag and right-to-left entries of `docs/plans/2026-12-20-d5-web-calendar-verification-done.md`.

## Documents to update

- Plan 01, `user_preferences`: the two columns and the nullable time zone.
- Plan 03, D5: a dated note that this design replaces the custom views and `@dnd-kit/core`.
- `AGENTS.md`, project state: the four views.
- D6a (`docs/plans/2026-12-27-d6a-design-workspace-accounts.md`) and the D6 design: the preferences screen gains the two settings, and the mobile calendar uses them. Done with this design, at the maintainer's request.
- Plan 01 and plan 03 were updated with this design too. The "As built" notes, `AGENTS.md`, and the design system's Calendar pages follow with the code.

## Calls made while writing this

Approved by the maintainer on 2026-12-28:

- A user who never saved a time zone sees the browser's zone, now that the page does not name one. The maintainer added the same day: a saved `UTC` is a choice and is respected, and "not set" is its own value.
- **Agenda** has no **Show more**.
- A click in **Month** means 9:00 AM.
- At most three posts side by side in week views, then "+N more".

Made after that approval, and accepted the same day, with the sideways scroll the maintainer asked for:

- The **⋯** button in the enlarged block, because touch has no right-click.
- The enlarged block shows photos, the link, and the campaign besides the text.
- FullCalendar's own minimum day width is a paid feature, so the frame that scrolls, and its scrolling during a drag, are ours.

## Left to the builder

- File layout under `web/src/features/calendar/`, and which D5 files are rewritten or removed.
- The status glyphs and the neutral tone, within the kit's tokens and with contrast checked.
- The name of the URL parameter that carries a slot's time to the composer.
- The exact slot height and long-press time.
