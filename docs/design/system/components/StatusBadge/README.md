One status vocabulary for posts, deliveries, accounts, users and jobs: `pi-status` with a `data-s` value, plus `pi-chip` for identifiers.

**The consumer provides:** the state and its word. The glyph comes from `data-s`, so color is never the only signal.

| `data-s` | Glyph | Token | Posts | Elsewhere |
| --- | --- | --- | --- | --- |
| `draft` | ○ | `ink-muted` | Draft | Job queued |
| `scheduled` | ◇ | `ink-body` | Scheduled | Job scheduled |
| `publishing` | ◆ | `accent-strong` | Publishing | Job running |
| `ok` | ● | `success` | Published | Active account or user, job succeeded |
| `warn` | ▲ | `warning` | Partly published | Needs reconnecting, pending approval |
| `failed` | ✕ | `danger` | Failed | Job dead |
| `off` | – | `ink-muted` | Cancelled | Disconnected, disabled |

`pi-chip` holds platform ids (`x`, `youtube`, `facebook`, `instagram`, `tiktok`), job types and the environment. Production uses `pi-chip--prod`.

**Don't** color a platform chip in the platform's own brand color.
