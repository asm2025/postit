# Sidebar environment placement, unpinned sidebar resize, and Zitadel theme switcher

All work happens away from `c5-bluesky-mastodon`, on branch `ui-sidebar-zitadel-theme` created from `stage` inside `.claude/worktrees/ui-sidebar-zitadel-theme`.

## Changes

### 1. Move environment label below the logo (top-left)

- Remove the environment badge and `useConfig` call from `web/src/components/shell/UserMenu.tsx`.
- Render the environment badge directly below the logo row in `Sidebar` (`web/src/components/Shell.tsx`), outside `sidebar-scroll`, with the same `px-3` inline-start alignment, hidden when `runtime.ENV === 'production'`.
- Update `web/src/components/Shell.test.tsx` to assert placement above `sidebar-scroll` (both docked and in the unpinned overlay) and omission in production.

### 2. Resize the unpinned desktop sidebar

- Add `SIDEBAR_KEY_STEP = 5`, `readSidebarWidth()`, and `writeSidebarWidth(percent)` to `web/src/components/shell/sidebarLayout.ts` with tests in `sidebarLayout.test.ts`.
- Keep live `sidebarWidth` state in `Shell` (`web/src/components/Shell.tsx`), synced with `ResizablePanelGroup`'s `onLayoutChanged` and pushed back via `groupRef.current.setLayout(...)` when docking after an unpinned resize.
- Add an inline-end vertical resize separator (`role="separator"`, logical CSS classes only) to the unpinned desktop `SheetContent` supporting pointer drag (with clamping to `15–90%`, RTL awareness, and persistence to `SIDEBAR_LAYOUT_KEY`) and keyboard arrows / `Home` / `End`.
- Disable transitions during active drag and prevent `onInteractOutside` / auto-hide from closing the overlay while dragging.
- Cover desktop handle presence, mobile omission, pointer drag (LTR/RTL/clamping/auto-hide prevention), keyboard resizing, and resize-then-pin sync in `Shell.test.tsx`.

### 3. Zitadel login theme switcher

- Add `docker/zitadel/login/theme-switcher.css` and `docker/zitadel/login/theme-switcher.js`, styled to match postit's `ThemeToggle` and positioned in the top-end corner (`inset-block-start: 1rem; inset-inline-end: 1.25rem;`, `3.5rem` at `min-width: 48rem`), with zero inline styles/scripts so Zitadel's strict CSP (`style-src 'self' 'nonce-...'`) allows it.
- Use Zitadel's native `mode` cookie (`path=/; SameSite=Lax`, plus `; Secure` on `https:`) as the single source of truth:
  - `mode=light` -> server renders `lgn-light-theme` and Zitadel's `theme.js` keeps it.
  - `mode=dark` -> server renders `lgn-dark-theme` and Zitadel's `theme.js` keeps it.
  - `mode=auto-light` / `mode=auto-dark` -> system mode; `theme.js` and the live `matchMedia` listener keep it synced.
- Switching from `system` to `light` after entering the login name immediately flips the page and sets `Cookie: mode=light`, so submitting the form renders the password step server-side in light theme from the first byte.
- Mount the group directly on `document.body` outside `<form>` with `type="button"` controls using the exact Lucide `Monitor`, `Sun`, and `Moon` icon geometry.
- Inject `theme-switcher.css` and `theme-switcher.js` in `docker/shared/nginx/infra.conf` under `/ui/login/`, update `docs/deployment.md`, and add `web/src/theme/zitadelThemeSwitcher.test.ts` reproducing the mid-login switch flow.

## Verification

- `pnpm typecheck && pnpm lint && pnpm format:check && pnpm test && pnpm build` inside `web/` in the worktree.
- Verify the main checkout remains untouched on `c5-bluesky-mastodon`.
- Note: testing the live Zitadel login page requires serving `docker/shared/nginx/infra.conf` and `docker/zitadel/login/` from this branch (the dev Docker container mounts them from the main checkout).
