# D4c verification (human checks)

Checks only a person can do, because they need a provider key, a subscription, hardware, the Zitadel
passwords, or a signed-in browser on the dev stack. Each entry says why an agent cannot do it and when
it is due.

Still open from earlier slices, and waiting for you: the D4a file
`2026-11-27-d4a-workspace-accounts-verification-done.md` and the D4b file
`2026-11-28-d4b-compose-publish-verification-done.md`. The provider checks (entry 2 below) moved to
`2026-11-30-ai-providers-verification-deferred-done.md`.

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
- **Resolved 2026-11-29:** the maintainer ran it against the Docker `-App` stack with the Gemini
  preset: 3 passed (provider added and tested; drafts for two accounts, one variant edited, dry run
  and live publish; random mode saved). Two fixes first: `e2e/support.ts` now fills the password
  with an exact `Password` label (Zitadel's "Show password" toggle also matched `/password/i`), and
  the spec turns on only "Mock" (it never connects through OAuth, and dev builds register no Mock
  OAuth).

## 2. The D2 provider checks, now from the AI providers screen

- **Moved 2026-11-30** to `2026-11-30-ai-providers-verification-deferred-done.md`: they wait for provider
  keys and no longer block this file.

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
- **Status 2026-11-29, second pass (open, more done):** an agent walked Chrome as the delegate
  (`publish`) in the owner's workspace, with the maintainer's providers: Google Gemini
  (`models/gemini-flash-lite-latest`), Ollama (`host.docker.internal`, `qwen3.5:4b`), Anthropic
  (no credit), and Abacus AI RouteLLM. Passed: Gemini drafts from the panel (text and tags); a
  confirmed replace ("Replace the text for 1 account? ... You can undo this right after.") fills
  the draft and turns "Say this was made with AI" on, and "Undo AI draft" puts back the earlier
  text, removes the per-account copy, and turns the switch off (seen twice); parallel generates
  answered `429` with `Retry-After: 3`, and the panel said "You are using AI faster than allowed.
  Try again in 1 second."; random mode ("Let AI write it", then "Switch") drafted with the default
  provider (Gemini) and came back to the composer with the draft filled; at 390px wide the drawer
  (290px, full height, focus inside, no sideways overflow) generates and fills the draft. The
  delegation covers one account, so a drawer with two variants was not seen.
  Findings:
  - nginx's `proxy_read_timeout 90s` (`docker/shared/nginx/app.conf`) is shorter than the
    drafter's `request_timeout` (120s). A cold Ollama call failed after about 100s with nginx's
    504, which has no CORS headers, so the browser reported a CORS error and the panel said
    "Something went wrong. Try again." The warm retry answered in under 30s. The proxy timeout
    should be above the AI timeout, or the AI timeout below the proxy's.
  - One Ollama (`qwen3.5:4b`) draft ended with a stray `",` in the post text, so a fragment of
    the JSON answer got through the parser.
  - With no default model the Model picker still offers "Provider default"; generating then
    answers `422` and the panel says "Choose a model, or set a default model for this provider."
  - For Abacus AI RouteLLM the Model picker lists only "Provider default" until "Show all models"
    (then about 140 models).
  - Anthropic with no credit answered `502` `bad_request`, and the panel said "The provider could
    not accept this request. Try another model, or shorten the prompt.", which misleads for a
    billing refusal.
  - Abacus `route-llm` answered "The provider is limiting requests. Wait a little and try again."
    twice, 20s apart (`rate_limited`, as on 2026-11-22; likely no credit).
  - The rate-limit message is fixed text: it does not count down or clear when the wait ends.
  - The drawer's text holds its description line twice (one copy may be screen-reader only;
    check by eye).
  - After random mode returns to the composer, the panel's brief is empty and shows "Describe what
    the post should say." under a draft that is already filled.
  Not done: the owner's provider pages (Test connection, "Show all models") and `/ai/history`
  (need the owner's window), and the private-endpoints-off half. Left behind: an unsaved new post
  in the delegate's tab (not saved, nothing published).
- **Status 2026-11-30 (open, more done):** an agent walked Chrome as the owner against a native
  `cargo run` (no mock agent, `ai.allow_private_endpoints` at its `false` default) and `pnpm dev`.
  Passed, the private-endpoints-off half: `/ai/new` offers no "On your own machine" presets (none of
  Ollama, llama.cpp, vLLM); the existing "Ollama (local)" provider's Test connection says "postit
  may not reach this address. Local servers need the deployment to allow private addresses.", and
  "Show all models" says the same, adds "Showing the models from the settings only.", and keeps the
  settings' list. Passed, the owner's provider pages: Google Gemini's Test connection says "The
  provider answered and lists 65 models." and "Show all models" lists them; `/ai/history` lists six
  generations (the owner's two with "Open the post", the delegate's four, one with Ollama), with
  pagination. Not done: a drawer with two variants. At 388px (a same-origin frame; the maximized
  window would not resize) the drawer opened at 291px for `e2e-ai-one` and `e2e-ai-two`, but each
  account answered "This account's platform is not available on this server." because the build has
  no mock agent; run it under `cargo dev`. The doubled description line is one `sr-only` copy (the
  dialog's `aria-describedby`) plus the visible one, so a screen reader hears it twice.
- **Resolved 2026-11-30, under `cargo dev`:** the last part, a drawer with two variants. In a
  388px same-origin frame, as the owner with `e2e-ai-one` and `e2e-ai-two` ticked, the drawer
  (291 by 738px, no sideways overflow) wrote with Gemini ("568 in, 181 out tokens"), said "The draft
  is filled in. Read each account's text before you publish." with "Undo AI draft", and each account
  got its own text ("Good news for early risers! ..." and "We are opening our doors earlier on
  weekdays! ..."). Every part of this item has now passed. The findings above stay open as defects
  to fix (nginx timeout, the stray `",`, "Provider default" with no default model, RouteLLM's empty
  curated list, the billing message, the fixed rate-limit text, the description read twice, the
  empty brief after random mode). The unsaved draft was left (not saved).

## 4. A server built without AI

- **Item:** run a server built with `--no-default-features --features email` and open the web app: there
  is no "AI providers" item, no AI panel or mode switch in the composer, no prompts switch on the profile
  page, and `/ai` says AI is not available. Nothing fails on screen.
- **Why an agent cannot do it:** it needs a second server build running next to the web client. The
  backend test `routes_absent_without_ai_feature` and the web tests cover the `404` and the hiding.
- **Trigger:** before merging D4c, or when D4d adds its setup step (which must also wait for the same check).
- **Skipped 2026-11-30:** the maintainer chose not to run this check; the backend test and the web
  tests stand for it.
