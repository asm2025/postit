The verification email with a one-time code. Source markup: `email/verify-code.html`.

**The consumer provides:** `{{ .Code }}`, and `{{ .PreferredLoginName }}`, which falls back to "there".

- The code sits centered in `pi-code`, the only centered element in the message.
- Close with the expiry and the warning not to share it. State the real expiry time if you have it.

**Don't** put a button in the same message as a code.
