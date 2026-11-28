# Web sidebar pin and resize: deferred

Open work from `2026-11-28-web-sidebar-pin-resize.md` that could not be done inside that plan.

## 1. Resize handle reports the wrong panel's size in right-to-left

- **Issue:** with `dir="rtl"`, `react-resizable-panels` 4.24.1 sets the handle's `aria-valuenow` to the
  content panel's percentage instead of the sidebar's (35% sidebar announced as 65). Dragging and the
  arrow keys move the handle the right way; only the announced value is off. Left-to-right is correct.
- **Why not now:** the value is computed inside the library, and the app ships English only, so no
  user sees a right-to-left layout yet. A fix means a library change upstream or overriding the
  attribute ourselves, which is not worth doing before there is a right-to-left language to test with.
- **Trigger:** adding the first right-to-left language (the RTL machinery is kept for that); check the
  library's release notes first, then report it upstream or set `aria-valuenow` from the sidebar size.
