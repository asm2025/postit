# D6c-1 Mobile AI drafting verification

Human checks for `docs/plans/2026-12-29-d6c1-ai-drafting.md`. These need a person, a device, and real credentials; they are not merge blockers per the plan's trigger below.

## 1. Real AI provider and drafting on a device

- **Item:** On an Android device or emulator against the dev stack (`cargo dev` / dev compose with the mock agent and Papercut) with a real AI provider key: add the provider from a preset, confirm the post-create test runs once and shows the model count, change its address to a wrong one and back and confirm each change is tested, set a typed model ID as the default, open the composer with two mock accounts, draft with AI from the sheet, test "Undo AI draft", try random mode (`Let AI write it`), save and publish; check Generation history with `store_ai_prompts` on and off; confirm an `edit` delegate can draft using the owner's provider without seeing keys, test, or history. In random mode, attach a photo and confirm it is still on the saved post.
- **Why an agent cannot do it:** Needs an Android device or emulator, the running dev stack with mock accounts, a real provider key, and human observation of the full flow.
- **Trigger:** Before merging D6c-1.

## 2. Visual and interaction walkthrough

- **Item:** Walk every D6c-1 screen (AI providers, add/detail/history, Composer AI sheet & random mode) in light and dark on a phone and at >= 600px, checking contrast, 48px touch targets, overflow, and RTL mirroring.
- **Why an agent cannot do it:** Requires visual inspection at real display sizes, themes, and reading directions on a device or emulator.
- **Trigger:** Before merging D6c-1.
