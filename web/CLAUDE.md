# web/

Web client (from `web/`, Node per `.nvmrc`, pnpm only — never npm):

```sh
pnpm install
pnpm dev            # https://postit.local:44315 (dev certificate required)
pnpm typecheck && pnpm lint && pnpm format:check && pnpm test && pnpm build
```

Pages build from the shared kit in `src/components/kit/` (`DataTable`, `TablePagination`, `PageHeader`, `OptionSelect`, `DangerZone`, …) over the shadcn/Radix primitives in `src/components/ui/`; list filters and paging live in the URL through `useListParams`. `kitGuard.test.ts` fails when a page renders its own `<table>` or `<select>`. Add or extend a kit component rather than copying markup into a page.

Pages that are not top level (not in the sidebar, the account menu, or the jobs tabs) carry their breadcrumb trail in the route's `handle` in `routes.tsx`, drawn by `Shell`: a fixed `trail` of i18n keys, or a `Trail` component for a name that comes from the page's data. A trail reads the query cache and never fetches (`use…Cached` next to each query hook). Pages draw no "Back to …" links; `routes.test.tsx` and `backLinkGuard.test.ts` enforce both.

The email editor's preview (`features/email/EmailPreview.tsx`) draws the server's render in a sandboxed `srcdoc` iframe (`sandbox=""`, no referrer) that inherits the app's CSP: it loads images only from the app and the media origin, and never widen `img-src` or `frame-src` for it. jsdom applies no CSP, so `e2e/d4d.spec.ts` is the check against the served policy.
