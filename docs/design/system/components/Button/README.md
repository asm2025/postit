Buttons for every action: `pi-btn` plus one variant class.

**The consumer provides:** a `<button>` (or `<a>` in email), a verb label in sentence case and, optionally, a 16px Lucide icon before it.

| Variant | Class | Use |
| --- | --- | --- |
| Primary | `pi-btn--primary` | The one main action of a view: Schedule post, Publish now, Approve. |
| Secondary | `pi-btn--secondary` | Other actions that change something: Save draft, Retry. |
| Ghost | `pi-btn--ghost` | Low-weight actions: Cancel, Clear filters. |
| Danger | `pi-btn--danger` | Disconnect, delete, cancel a job. Always confirm, naming the object. |

Sizes: 36px default, `pi-btn--sm` 28px in table rows, `pi-btn--icon` square with an `aria-label`, `pi-btn--lg` (12px by 28px padding, 15px label) for email and mobile.

In light, white on `accent` is 3.7:1, below the 4.5:1 text minimum. It is the pair in the source email template; keep the label at 600 weight.

**Don't** place two primary buttons side by side, or use a primary button for something destructive. While work runs, disable the button and say what is happening ("Publishing…").
