Form controls: `pi-field` wraps a label, a `pi-input` and a `pi-help` line; `pi-check` and `pi-switch` for choices.

**The consumer provides:** a visible `<label>` tied to the control, and help or error text linked with `aria-describedby`.

- Borders use `line-strong` so the field is visible at rest. On focus the border turns `focus`.
- For an error set `data-invalid` on `pi-input` and `aria-invalid` on the control, and put the fix in `pi-help pi-help--err`.
- Use a checkbox to pick items (target accounts). Use a switch only for settings that apply at once (email notifications, dry run).

**Don't** use the placeholder as the label.
