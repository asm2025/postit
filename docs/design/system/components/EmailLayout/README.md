The frame around every postit email: a logo header, the message, and a footer, on a 560px card.

**The consumer provides:** the message body, and a hosted logo image. Send `email/base.html`, which carries its own CSS; `pi-mail` classes exist to preview messages in the browser.

- Outer `ground`, card `surface` with a `line` border, `radius-lg` and `shadow-card`, `space-8` above and below.
- Padding: header 32/40/24, body 0/40/32, footer 24/40/32. Below `mail-breakpoint` the sides drop to 20px and the card loses its border and corners.
- Emails are light only. Use the `-on-light` lockup, exported as PNG at 240px and shown at 120px, because several mail clients do not show SVG.
- Fonts are the `sans` stack. Do not load web fonts in email.
- Footer text is `ink-faint` (2.6:1). For new templates use `ink-muted`.
- The footer says why this message was sent. "To confirm your email address" fits verification only; change it for every other message.
- Before deploying, check the placeholders in `email/base.html` against your Zitadel version. Zitadel's API documents message texts as separate fields (title, greeting, text, button text, footer text), and `{{ .Content }}` is not among them.
