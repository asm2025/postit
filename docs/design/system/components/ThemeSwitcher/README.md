A three-way segmented control for System, Light and Dark: `pi-seg`.

**The consumer provides:** the current choice as `aria-pressed="true"` on one button, and a group label.

- System is the default and follows `prefers-color-scheme`. Set the result as `data-theme="light"` or `"dark"` on `<html>`.
- It lives on the Profile page in both apps.
- Reuse `pi-seg` for two to four short, exclusive views (Month, Week, Agenda). Use a select for more.
