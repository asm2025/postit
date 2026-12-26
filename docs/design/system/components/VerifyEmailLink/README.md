The verification email with a button. Source markup: `email/verify-link.html`.

**The consumer provides:** `{{ .URL }}`, and `{{ .PreferredLoginName }}`, which falls back to "there".

- One title, a greeting, one sentence, one `pi-btn--lg` button, then the same link as text for clients that block buttons.
- The raw link breaks anywhere (`word-break: break-all`) so it never widens the card.

Use this as the pattern for any email with a single action. **Don't** add a second button.
