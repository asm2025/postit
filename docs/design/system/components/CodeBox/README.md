The one-time code box from the verification email: `pi-code`.

**The consumer provides:** the code as plain text, with no spaces or separators added, so it copies cleanly.

- 26px bold mono, 6px letter spacing, `ink` on `accent-soft` with an `accent-line` border and `radius-md`.
- Center it in the body with `space-5` above and below. One per message.
- In email, write the fallback `'Courier New', Courier, monospace`: JetBrains Mono does not load there.

**Don't** use it for request ids or error codes; those are `label-mono`.
