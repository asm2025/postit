# D6c-1 Mobile AI drafting verification

Human checks for `docs/plans/2026-12-29-d6c1-ai-drafting.md`. These need a person, a device, and real credentials; both are due before D6c-1 merges.

## 1. Real AI provider and drafting on a device

- **Development API check 2027-01-01.** In the member workspace, connected a dedicated Mock target and used a fictional book swap prompt. DeepSeek listed two models. `deepseek-v4-flash` produced a 47-character draft. OpenAI rejected its original key as expired (401). With the replacement key, Postit listed 95 models and `gpt-4.1-mini` produced a 120-character draft. Both successful calls returned generation IDs. Neither draft was published. The Hugging Face token passed the identity and model-list checks but lacked permission to call Inference Providers (403). Postit reported both credential failures as `key_rejected`. Removed the temporary providers and verified that no provider rows remained. The Android walkthrough is still open.

- **Item:** On an Android device or emulator against the dev stack (`cargo dev` / dev compose with the mock agent and Papercut) with a real AI provider key: add the provider from a preset, confirm the post-create test runs once and shows the model count, change its address to a wrong one and back and confirm each change is tested, set a typed model ID as the default, open the composer with two mock accounts, draft with AI from the sheet, test "Undo AI draft", try random mode (`Let AI write it`), save and publish; check Generation history with `store_ai_prompts` on and off; confirm an `edit` delegate can draft using the owner's provider without seeing keys, test, or history. In random mode, attach a photo and confirm it is still on the saved post.
- **Why an agent cannot do it:** Needs an Android device or emulator, the running dev stack with mock accounts, a real provider key, and human observation of the full flow.
- **Trigger:** Before merging D6c-1.

- **Partial check 2026-12-31.** All 955 Flutter tests passed and the development debug APK built and installed on Pixel_API_35. The development database had no AI providers or delegations, and no live provider key was configured for testing. The real-provider, delegate and publishing flows remain open.
- **Status 2026-12-31.** Merged into `stage` at the maintainer's request with this check still open.

## 2. Visual and interaction walkthrough

- **Item:** Walk every D6c-1 screen (AI providers, add/detail/history, Composer AI sheet & random mode) in light and dark on a phone and at >= 600px, checking contrast, 48px touch targets, overflow, and RTL mirroring.
- **Why an agent cannot do it:** Requires visual inspection at real display sizes, themes, and reading directions on a device or emulator.
- **Trigger:** Before merging D6c-1.
- **Partial check 2026-12-31.** Temporary Flutter fixtures rendered 48 initial views across the six screens at 360 × 800 and 640 × 800 logical pixels, light and dark, LTR and forced RTL. No layout exceptions or Android 48 px tap-target warnings. Sampled screenshots showed mirrored controls. The fixtures substituted Sora for the system body font and lacked some icon glyphs.
- **Contrast follow-up.** Flutter flagged 20 views. Light-theme Add provider and Choose buttons measured 3.68:1 against a 4.5:1 target. Check the draft sheet's Language, Provider and Model labels in both themes and the light-theme random mode character counter on Android. The fixture measurements need confirmation with device fonts. The full interaction walkthrough remains open.
- **Pixel_API_35, 2026-12-31.** After startup timeouts affecting both Android System UI and postit, the emulator recovered. Signed in through Chrome and checked AI providers, Add an AI provider, empty Generation history and the Write with AI sheet at about 411 and 640 dp in light and dark (English LTR). All four fit with no visible clipping or logged Flutter overflow. The sheet explained that no provider was set up and offered Connect an AI provider. The light primary buttons use the known white-on-accent contrast exception in the design system. Provider detail, configured drafting, random mode and RTL were exercised only in fixtures.
- **Contrast by theme color, 2026-12-31.** Computed from the color tokens, the draft sheet labels (`ink-muted` on `surface`) are 4.76:1 in light and 7.02:1 in dark, and the light random mode counter (`ink-muted` on `ground`) is 4.55:1, all above 4.5:1. The 3.68:1 buttons are the design system's documented white-on-`accent` exception.
- **Status 2026-12-31.** Merged into `stage` at the maintainer's request. Still open on a device: provider detail, configured drafting, random mode, and RTL.
