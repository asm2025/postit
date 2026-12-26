The web app's left navigation: lockup, environment, New post, the member's pages, the admin pages and the signed-in user.

**The consumer provides:** the current route (`aria-current="page"`), the environment from `/config.json`, the pending-user and failed-job counts, and the user from `GET /me`.

- `sidebar-width` on `surface` with a `line` edge. Below 960px it becomes a drawer.
- The active item has an `accent-soft` fill, a 600 `ink` label and an `accent-strong` icon.
- Render the Admin group only for `role = admin`. The mobile app never shows it.
- Pending and disabled users do not get a sidebar; they see a single centered card.
- When someone works in another person's workspace, show the `pi-acting` bar across the top of every page: whose workspace, the level, and a way back.
