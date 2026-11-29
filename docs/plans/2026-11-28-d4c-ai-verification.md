# D4c verification (human checks)

Checks only a person can do, because they need a provider key, a subscription, hardware, the Zitadel
passwords, or a signed-in browser on the dev stack. Each entry says why an agent cannot do it and when
it is due.

Still open from earlier slices, and waiting for you: the D4a file
`2026-11-27-d4a-workspace-accounts-verification.md`, the D4b file
`2026-11-28-d4b-compose-publish-verification.md`, and every "AI drafter providers (D2)" entry of
`2026-11-27-consolidated-verification.md` (entry 2 below).

## 1. Run the D4c end-to-end spec

- **Item:** from `web/`, with the dev stack up (`cargo dev` from `backend/`, so the mock platforms exist,
  and `pnpm dev`), run
  `POSTIT_E2E=1 POSTIT_ADMIN_PASSWORD=... POSTIT_E2E_AI_PRESET="<a preset's display name>" POSTIT_E2E_AI_KEY=... pnpm exec playwright test e2e/d4c.spec.ts`.
  A free tier works (the NVIDIA build key, or Gemini). The spec walks: the owner connects two mock accounts,
  adds the provider from the preset and sees its first test; drafts for both accounts in the composer's AI
  panel, edits one variant by hand, saves, dry-runs, and publishes live; the history lists the generation
  with its post; then random mode makes a draft that is saved.
- **Why an agent cannot do it:** it needs a provider key and the Zitadel passwords, neither of which an
  agent is given. The spec was written and parsed (`playwright test --list`) but never run, and its
  selectors were checked against the components only by reading them.
- **Trigger:** before merging D4c. Like the D4a and D4b specs it shares the dev stack's state and is not
  re-runnable on one database (it connects `e2e-ai-one` and `e2e-ai-two`).

## 2. The D2 provider checks, now from the AI providers screen

- **Item:** every entry under "AI drafter providers (D2)" in `2026-11-27-consolidated-verification.md`
  (OpenAI, Anthropic, Gemini, RouteLLM, Moonshot, llama.cpp, NVIDIA NIM / DeepSeek / Z.ai, vLLM with
  images). Each can now be done from the UI: add the provider on `/ai/new`, read the test result on its
  page, list its models with "Show all models", and generate from the composer's AI panel. When you
  confirm one, mark it resolved in that file with the date and the result.
- **Why an agent cannot do it:** keys, subscriptions, and hardware only the maintainer holds.
- **Trigger:** D4c, as that file says.

## 3. Walk the AI screens as people use them

- **Item:** sign in as the owner and as a delegate with `edit` and check, by eye: the AI providers list and
  the add, edit, and history pages in both directions (the RTL check can use a throwaway locale or the
  browser's forced direction); the panel as a drawer on a phone-width window; "Undo AI draft" after a
  confirmed replace; a rate limit message with its wait (generate repeatedly until the per-user AI bucket
  answers `429`); a local server preset on a deployment with `ai.allow_private_endpoints` off (the preset
  is not offered) and on (a stopped server shows "postit may not reach this address" or its own reason).
- **Why an agent cannot do it:** it needs a signed-in browser on the dev stack and a real provider; the
  automated tests cover the states with mocked answers.
- **Trigger:** before merging D4c.
- **Status 2026-11-29 (open, partly done):** an agent walked Chrome on the Docker `-App` stack
  (which sets `POSTIT__AI__ALLOW_PRIVATE_ENDPOINTS=true`) as the member and the owner. Passed:
  as the delegate (`publish`) `/ai` reads "The workspace owner manages these providers." and
  `/ai/new` is owner-only; in the member's own workspace the add page lists hosted and "On your own
  machine" presets; adding Ollama (local) (`localhost:11434`, nothing listening in the container)
  tests to "The provider is not available right now. Try again in a few minutes." (`unavailable`,
  the server's own reason), and "Show all models" says the same and falls back to the settings;
  the list, provider, add, and history pages with `dir="rtl"` forced put the sidebar on the right
  with no overflow and headings at `start`, and `web/src/features/ai` has no physical left/right
  classes; at 386px wide the panel opens as a right-side drawer (290px, full height) with its
  close button. Not done: "Undo AI draft", the 429 wait, and a drawer with variants (need a
  provider that answers); the private-endpoints-off half (needs a restart without the override).
  Findings: local presets label their guide link "Get your key" (it points to ollama.com/download
  and the like); neither the add nor the edit page lets a local preset's address be changed, so in
  Docker `localhost` is the container and a server on the host is unreachable except through a
  custom provider. Left behind: an "Ollama (local)" provider in the member's workspace.
- **Fixed 2026-11-29 (branch `web-sidebar-ai-fixes`):** the provider page now changes the address
  (a local preset on `localhost` shows the `host.docker.internal` form to use in Docker), and the
  default model can be typed when no models are known or the one wanted is not listed (the
  maintainer found it could not be edited after adding a provider). The add page still takes the
  preset's address as is; change it on the provider page after adding.
- **Fixed 2026-11-29 (branch `provider-ollama-defaults`):** the maintainer's Ollama stayed
  unreachable because the address was still `localhost` (from the container,
  `host.docker.internal:11434` answered with the model list). The Docker hint now has a "Use this
  address" button, and any saved address is tested at once. The default model can be cleared
  ("No default model"; the API takes `default_model: null`), after which each request names its
  model.

## 4. A server built without AI

- **Item:** run a server built with `--no-default-features --features email` and open the web app: there
  is no "AI providers" item, no AI panel or mode switch in the composer, no prompts switch on the profile
  page, and `/ai` says AI is not available. Nothing fails on screen.
- **Why an agent cannot do it:** it needs a second server build running next to the web client. The
  backend test `routes_absent_without_ai_feature` and the web tests cover the `404` and the hiding.
- **Trigger:** before merging D4c, or when D4d adds its setup step (which must also wait for the same check).
