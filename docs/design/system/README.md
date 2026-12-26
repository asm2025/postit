postit is a self-hosted social publishing service for a small team. People connect their accounts, write a post once, publish it now or on a schedule, and see what happened on each platform. The interface is quiet and light: white cards on a cool off-white page, dark neutral text, and one pink that marks the thing to do next.

The system covers the React web app, the Flutter app (Android and iOS) and every email a user receives, including the sign-in provider's verification messages.

## Principles

1. **One pink, for the next step.** `accent` marks the primary action, the current place and work in progress. Everything else is neutral or a status.
2. **Say what happened on each account.** A post goes to several platforms and can succeed on some and fail on others. Show each result with a reason and one action.
3. **Going live is deliberate.** Publishing always asks for confirmation and lists the accounts and the time.
4. **Emails and app look like one product.** Same card, same button, same title size, same pink.
5. **Status is a glyph and a word.** Color supports them and never stands alone.

## Voice and content

- Plain and specific: "The page rejected the video format." Not "Oops, something went wrong."
- Sentence case for labels, buttons and titles. The product name is always lowercase: postit.
- Address the person as "you". postit does not say "we".
- Buttons name the action: "Schedule post", "Reconnect", "Confirm email address".
- Always give a scheduled time with its time zone.
- Use platform names as people know them (X, YouTube) in text, and ids (`x`, `youtube`) in chips.
- Show an error in words first, then its `code` and request id in `label-mono`.
- No emoji in the interface or in emails.

## Logo

The mark is a lowercase p whose bowl is a megaphone mouth, with three sound lines. Files are in the **Logos** group.

- Lockup: sidebar (28px high), sign-in (52px), email header (`logo-mail-width`, 120px).
- Mark: app icon, favicon and anywhere narrower than 100px. Use the 32 and 16 files at those sizes.
- Keep a sound line's length clear on every side. The lines are always `signal`, never `accent`.
- On a pink tile the letter is white and the lines are ink. On a dark tile the letter is off-white and the lines are light pink.

## Color

Light is the reference theme. The apps also have a dark theme and a System setting; emails are light only.

| Layer | Token | Use |
| --- | --- | --- |
| Page | `ground` | App background, outer area of emails |
| Card | `surface` | Cards, tables, dialogs, inputs, sidebar |
| Control | `raised` | Hovered items, segmented controls, placeholders |
| Rule | `line`, `line-soft` | Card borders; row and footer dividers |
| Edge | `line-strong` | Inputs, checkboxes, secondary buttons |

- Text: `ink` for titles and labels, `ink-body` for running copy, `ink-muted` for helper text. `ink-faint` is for the email footer and disabled labels only.
- `accent` (`#df528a`) fills primary buttons and selected controls, with `on-accent` labels. Pink text and icons use `accent-strong`, because `accent` is too light to read at text size.
- `accent-soft` with an `accent-line` border highlights one thing: a code, the active page, today.
- `signal` belongs to the logo.
- No gradients. No second brand hue, and no platform brand colors.

Known contrast exceptions in light, kept from the email templates: white on `accent` is 3.7:1, `accent` link text 3.7:1, and `ink-faint` footer text 2.6:1. The minimum for text is 4.5:1. Do not add new uses of the last two.

### Status

| State | Glyph | Token |
| --- | --- | --- |
| Draft, queued | ○ | `ink-muted` |
| Scheduled | ◇ | `ink-body` |
| Publishing, running | ◆ | `accent-strong` |
| Published, active, succeeded | ● | `success` |
| Partly published, needs reconnecting, pending approval | ▲ | `warning` |
| Failed, dead | ✕ | `danger` |
| Cancelled, disconnected, disabled | – | `ink-muted` |

## Typography

- **Sora** (`display`) sets the wordmark and page titles: `display-lg` and `heading-1`, 600 weight, tight tracking. Nothing smaller.
- **The system font** (`sans`) sets everything else. Emails and apps share it, and it needs no download.
- **JetBrains Mono** (`mono`) sets codes, times, counts and identifiers. Use tabular figures wherever numbers line up.
- Reading text is `body` (15px). Web app controls and tables use `body-sm` (13px). Mobile uses 15px for both.
- Never load web fonts in email. The code falls back to Courier New.

## Spacing and layout

- Use `space-1` to `space-8`. App cards take `space-6` padding, `space-4` on mobile. Page gutters are `space-7`.
- The email card is `mail-width` with `space-8` sides. Below `mail-breakpoint` it goes edge to edge with `space-5` sides.
- Web: a `sidebar-width` sidebar beside a page capped at `content-max`. Below 960px the sidebar becomes a drawer. On mobile, a five-tab bar.
- Tables have `line-soft` rules, no stripes, and right-aligned numbers.

## Shape and depth

- `radius-sm` for buttons and inputs, `radius-md` for the code box and media, `radius-lg` for cards and dialogs, `radius-xs` for chips.
- Cards have a `line` border and `shadow-card`. Do not nest cards.
- Only menus, dialogs and toasts use `shadow-float`.

## States and motion

- Hover: primary buttons go to `accent-strong`; other controls get `raised`; table rows get `ground`.
- Focus: a 2px `focus` ring with a 2px offset on every control. It is at least 3:1 on every surface.
- Disabled: `raised` fill and `ink-muted` label, with a line nearby saying what is missing.
- Motion is 120ms ease-out for hover and switches, 200ms for sheets. Turn it off under `prefers-reduced-motion`.

## Iconography

Use **Lucide**, 16px on the web and 20px on mobile, with a 1.75 stroke, in the color of the label beside it. Lucide is a choice made for this system; the source material has no icon set. Name platforms in text, not with logos. Statuses use text glyphs, not icons.

## Files and components

Load `tokens.css`, then `components/bundle.css` (classes prefixed `pi-`), and wrap the screen in `.pi`. Set `data-theme` on `<html>`. There is no JavaScript bundle.

- **Brand:** Logo.
- **Actions, forms, status:** Button, Input, ThemeSwitcher, StatusBadge.
- **Navigation:** Sidebar.
- **Email:** EmailLayout, VerifyEmailLink, VerifyEmailCode, CodeBox. The original template markup is in `email/base.html`, `email/verify-link.html` and `email/verify-code.html`.
- **Views:** Composer, Calendar, DeliveryHistory, JobsConsole, MobileApp. Use them as reference layouts.
