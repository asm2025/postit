The postit mark, lockup and app icons. Inline the adaptive files so they follow the theme; in an `<img>` use a fixed file, because an image cannot inherit `currentColor`.

- `postit-mark.svg`, `postit-lockup.svg`: adaptive. Letter ink is `currentColor` (set `color: var(--ink-logo)`), sound lines are `var(--signal, #e0679f)`.
- `postit-mark-on-light.svg`, `postit-lockup-on-light.svg`: ink `#1d1a1c`, lines `#e0679f`. Use these for email exports and READMEs.
- `postit-mark-on-dark.svg`, `postit-lockup-on-dark.svg`: ink `#faf8f7`, lines `#f19cc4`.
- `postit-mark-32.svg`: two thicker lines, for 24 to 40px. `postit-mark-16.svg`: no lines, for the favicon.
- `postit-app-icon-pink.svg`, `postit-app-icon-ink.svg`: 1024px tiles, radius 235. Export store sizes from these.
- `postit-sketch.png`: the original megaphone drawing the mark came from. Reference only; its thin lines disappear below about 200px.
