# Calendar redesign: deferred

Open work from `2026-12-28-calendar-redesign.md` that could not be done inside that plan.

## 1. OpenAPI description placement for nullable weekday fields

- **Issue:** in generated `backend/openapi.json`, the doc comments for `week_starts_on` on both
  `PreferencesDto` and `UpdatePreferences` are emitted inside the first `oneOf` branch (the `$ref` to
  `WeekdayDto`) instead of on the property itself. The property description and the nullable shape are
  otherwise correct, and the Dart and TypeScript clients generate cleanly from the document.
- **Why not now:** the placement comes from utoipa's codegen for nullable enum references; the repository does
  not post-process the generated schema, and editing `backend/openapi.json` by hand fails
  `cargo xtask openapi --check`. Fixing it needs an upstream utoipa change or a deliberate post-processing
  pass over the generated document.
- **Trigger:** a later API/OpenAPI tooling pass or a utoipa upgrade that hoists descriptions for nullable
  reference fields onto the property.
