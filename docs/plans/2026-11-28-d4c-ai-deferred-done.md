# D4c deferred (agent work)

**All resolved 2026-12-21.**

Defects the D4c human checks found (`2026-11-28-d4c-ai-verification-done.md`, item 3, status 2026-11-29 second
pass) that no fix has picked up yet. Moved here on 2026-12-20, when every item of that verification file had
passed or been skipped, so the defects stay tracked after the file is renamed. Each is agent work.

1. **nginx proxy timeout shorter than the AI timeout.** `docker/shared/nginx/app.conf` was raised to
   `proxy_read_timeout 630s` on 2026-11-29 (D4b); recheck that it stays above `ai.request_timeout` (120s) and
   close this entry if so. Trigger: the next change to `app.conf` or the AI timeout.
   **Resolved 2026-12-21:** `app.conf` has `proxy_read_timeout 630s`, above `ai.request_timeout = "120s"` in
   `backend/config/default.toml`.
2. **A stray `",` in an Ollama draft.** A `qwen3.5:4b` answer ended the post text with `",`: a fragment of the
   JSON answer passed the drafter's parser. Trigger: the next drafter change (parser hardening).
   **Resolved 2026-12-21:** `cut_json_tail` in `backend/crates/drafter/src/output.rs` cuts an unpaired quote followed
   only by JSON punctuation off the end of a drafted text; text with paired quotes is kept.
3. **"Provider default" with no default model.** The Model picker offers it when the provider has none, and
   generating then answers `422`. Hide the choice, or preselect a model. Trigger: the next AI panel change.
   **Resolved 2026-12-21:** the choice shows only when the provider has a default model. Without one the picker says
   "Choose a model" and the write button stays off until one is chosen. Random mode has no picker, so it says that
   the provider has no default model.
4. **RouteLLM's curated model list is empty.** Abacus AI RouteLLM lists only "Provider default" until "Show all
   models". Trigger: the next preset catalog change.
   **Resolved 2026-12-21:** the AI panel reads the service's own list at once for a provider with no configured
   models. No models were added to the preset: a fixed list goes stale.
5. **A billing refusal reads as a bad request.** Anthropic with no credit answered `502 bad_request`; the panel says
   "The provider could not accept this request. Try another model, or shorten the prompt." Map the provider's
   billing errors to their own message. Trigger: the next drafter error-mapping change.
   **Resolved 2026-12-21:** OpenAI's no-credit 429 ("You have no credits remaining", read as "limiting
   requests") hit it too. A new reason `no_credit` (`FailureReason::NoCredit`, `AiFailureReasonDto::NoCredit`)
   covers a 402 and any 4xx whose body says the credit or quota ran out (`NO_CREDIT_MARKERS` in
   `backend/crates/drafter/src/send.rs`); the panel and the provider page say "The provider's account has no
   credit left. Add credit with the provider, or choose another provider."
6. **The rate-limit message does not count down.** "Try again in 1 second." stays as written and never clears.
   Trigger: the next AI panel change.
   **Resolved 2026-12-21:** a wait the server names counts down and the message goes when it is over
   (`ProviderSaid.tsx`); screen readers hear it once.
7. **The drawer's description is read twice.** One `sr-only` copy (the dialog's `aria-describedby`) plus the
   visible one. Trigger: the next AI panel change.
   **Resolved 2026-12-21:** the drawer's description is the one visible copy.
8. **An empty brief after random mode.** Back in the composer, the panel's brief is empty and says "Describe what
   the post should say." under a draft that is already filled. Trigger: the next AI panel change.
   **Resolved 2026-12-21:** the brief written in random mode comes back with its result.
9. **"Show all models" adds nothing where the service has no listing.** For a preset with `lists_models: false`
   (MiniMax, Z.ai) the provider page and the AI panel still offer the button, and pressing it only removes
   it. Tell the web client whether the provider lists models and hide the button, or say that the service has no
   list. Found 2026-12-21. Trigger: the next AI panel or provider page change.
   **Resolved 2026-12-21:** providers answer `lists_models`, and both pages hide the button when it is false.
