# AI provider checks (human, deferred)

**All closed 2026-12-21.** Checked with real keys: OpenAI, Gemini, DeepSeek, and NVIDIA. Compared with published docs
or source instead, on the maintainer's decision not to pay only to prove they work: a generate with Anthropic,
RouteLLM, and Moonshot, and everything for Z.ai, llama.cpp, and vLLM. No real draft from those six has been seen.

Moved on 2026-11-30 from `2026-11-27-consolidated-verification.md` ("AI drafter providers (D2)") and
item 2 of `2026-11-28-d4c-ai-verification-done.md`, because they wait for keys, subscriptions, or hardware
the maintainer does not have yet, and should not keep those files open. Each can be done from the UI:
add the provider on `/ai/new`, read the test result on its page, list its models with "Show all
models", and generate from the composer's AI panel. Mark an entry resolved with the date and result;
when every entry is resolved, `git mv` this file to `2026-11-30-ai-providers-verification-deferred-done.md`.

A native `cargo run` keeps `ai.allow_private_endpoints` off, so the local servers (llama.cpp, vLLM,
Ollama) need `POSTIT__AI__ALLOW_PRIVATE_ENDPOINTS=true`.

All need a key, a subscription, or hardware, and send real requests. Trigger for every entry: when the maintainer has a key, subscription, or hardware for it; D4c is merged, so none blocks a merge.

### OpenAI key through the test route
- **Item:** create a provider from the `openai` preset with a funded key, call `POST /ai/providers/{id}/test`, and generate once. Confirms OpenAI takes `max_completion_tokens` and no `temperature`. History: on 2026-11-21 a free-tier key authenticated and `GET /ai/providers/{id}/models` listed models, but generate answered 502 `ai_provider_failed` with `rate_limited` (no credit; the drafter maps every 429 to `rate_limited`).
- **Why an agent cannot:** needs a funded OpenAI key.
- **2026-12-20 (still open):** the maintainer ran `e2e/d4c.spec.ts` with a new key and `POSTIT_E2E_AI_MODEL=gpt-6-luna`
  (`gpt-5-mini` is deprecated). The provider was added and its test ran; generate answered 429 "You have no
  credits remaining", which now shows as `no_credit` instead of `rate_limited`. Waits for credit on the key.
- **Resolved 2026-12-21:** with credit on the key, `d4c.spec.ts` passed 3 of 3 with `gpt-6-luna`: the test route
  answered, and generate (a draft for two accounts, then random mode) worked, so OpenAI takes the drafter's
  request (`max_completion_tokens`, no `temperature`, the answer schema).

### Anthropic key: request shape, paging, schema, temperature
- **Item:** create a provider from the `anthropic` preset with a real key, test it, and generate once. Confirm: the pinned `anthropic-version` `2026-10-21` (`ANTHROPIC_VERSION` in `backend/crates/drafter/src/anthropic.rs`) is current; `output_config.format` with a `json_schema` is accepted with no beta header, and the drafter's answer schema (`output_schema` in `backend/crates/drafter/src/prompt.rs`) is not refused with a 400 (`ai_provider_failed` with `bad_request`); `GET /v1/models` pages with `after_id`, `has_more`, `last_id` (`GET /ai/providers/{id}/models` lists every model); a configured `options.temperature` still succeeds, since the drafter never sends it to Anthropic. Change the one constant if the version moved.
- **Why an agent cannot:** needs a paid Anthropic key.
- **2026-11-29 (still open):** a key with no credit answered `502` `ai_provider_failed` with `bad_request`, so the schema itself is still unconfirmed; the panel's text for `bad_request` ("Try another model, or shorten the prompt.") misleads for a billing refusal. Since 2026-12-21 that refusal is `no_credit`, with its own message.
- **2026-12-21 (still open):** a new key authenticated and "Show all models" listed the live models, but the
  account has no credit: test and generate answer `no_credit`. Schema, temperature and paging past one page are
  still unconfirmed.
- **Closed 2026-12-21 without the check:** the maintainer will not buy credit for this account. Never confirmed against
  the real service: that the answer schema is accepted, that a configured `temperature` is harmless, and paging past
  one page. The version header is accepted (the listing sends it). If a user reports `bad_request` from Anthropic,
  start with the schema.
  Compared with Anthropic's docs the same day, instead of a paid call: `output_config.format` with `json_schema`
  needs no beta header, their sample sends the same `2026-10-21` version, and the answer schema uses only plain
  objects, arrays, strings, and an `enum`, with `additionalProperties: false`. Their `schema_enforcement_failed` stop
  reason (models after Claude 5.5) reads as an unusable answer here and goes to the one repair.

### Gemini accepts the structured-output schema
- **Item:** confirm Gemini's OpenAI-compatible endpoint accepts the drafter's answer schema (a refusal shows as `ai_provider_failed` with `bad_request`; fix by simplifying the schema or setting that preset to `json_object`). The live test `live_gemini_post_mode` passed on 2026-11-20 with `gemini-flash-lite-latest`, so this is likely already confirmed; tick it off if a generate with a schema-bearing request has worked.
- **Why an agent cannot:** needs a Google key.
- **Resolved 2026-11-29:** a schema-bearing generate with `models/gemini-flash-lite-latest` from the composer's AI panel worked (post text and tags, 468 in / 95 out tokens), and random mode worked with the same provider.

### RouteLLM (Abacus AI)
- **Item:** with a paid ChatLLM subscription and credit, run `POST .../test` and generate; then set `modalities.input` to include `image` on a vision model and generate with an image, confirming RouteLLM accepts the OpenAI `image_url` data-URL content array. If it works, consider turning the preset's `images_by_default` on. History: on 2026-11-22 listing worked (OpenAI shape, `route-llm` listed) but test and generate answered `rate_limited` because the monthly credit was spent.
- **Why an agent cannot:** needs a paid subscription with credit.
- **2026-11-29 (still open):** from the composer's AI panel, "Show all models" listed about 140 models (the curated list is empty: the picker shows only "Provider default" until then), and a generate with `route-llm` answered `rate_limited` twice, 20s apart, as on 2026-11-22.
- **2026-12-21 (still open):** listing worked (138 models); test and generate answer `no_credit` ("You have no
  remaining credits to use the LLM apis.").
- **Closed 2026-12-21 without the check:** the maintainer will not buy credit for this account. Never confirmed: a
  generate, and images. The preset keeps `images_by_default` off. Their
  docs describe the same `response_format` (`json_schema` with a name and a schema) the preset sends.

### Moonshot (Kimi) model listing
- **Item:** call `GET {base}/models` with a real key. The preset sets `lists_models: false`; if it answers in the OpenAI shape, turn listing on in `presets.rs`.
- **Why an agent cannot:** needs a Moonshot key.
- **2026-12-21 (still open):** with a key and `kimi-k3`, the test answered `no_credit` (the account is suspended for
  insufficient balance), so generate is unconfirmed too.
- **Resolved 2026-12-21 (the listing):** `GET {base}/models` answers in the OpenAI shape (`kimi-k3`,
  `kimi-k3.1-pro`), so the preset now lists models. Generate was never confirmed, and the maintainer will not buy
  credit for this account. The listing says both models take images; `images_by_default` stays off, untried.
  Their docs say both models take `response_format` `json_schema` with a name and a schema, as the preset sends.
  One thing to watch: these models always reason, at the highest effort by default, and reasoning may count toward
  the drafter's 8,192-token limit, so a long draft could be cut off (`invalid_output`).

### llama.cpp server
- **Item:** confirm which port a current `llama-server` listens on by default (the README says 9931; Docker images often use 8080) and fix the preset's base URL if needed. Generate once and check whether it honors OpenAI `response_format`; the preset sends `Text` and relies on the prompt plus the fenced-JSON parser, so switch to `json_schema` if it works.
- **Why an agent cannot:** needs a model downloaded and served on real hardware.
- **Closed 2026-12-21 from its source, without a run:** the default port is 9931 (`common/common.h`), as the preset
  has. `tools/server/server-common.cpp` reads `response_format` `json_schema` with the schema nested as the drafter
  sends it, so the preset now sends the schema instead of `Text`. `max_tokens`, `GET /v1/models`, and data-URL images
  are supported too. Docker images are usually run on port 8080: the user edits the address.

### NVIDIA NIM, DeepSeek, and Z.ai presets
- **Item:** create a provider from each preset with a real key (NVIDIA's is free at build.nvidia.com), test, and generate once. Confirm: NVIDIA's `GET {base}/models` answers in the OpenAI shape and whether it honors `response_format` (the preset sends `Text`); DeepSeek's `json_object` mode returns parseable drafts; Z.ai's `GET {base}/models` exists (the preset sets `lists_models: false`) and its `json_object` mode works. Fix the base URL, structured-output mode, or listing flag in `presets.rs` and its table test for any that differ.
- **Why an agent cannot:** needs a key for each service.
- **DeepSeek resolved 2026-12-21:** with `deepseek-flash`, listing, the test, a draft for two accounts, and random
  mode all worked, so its `json_object` mode returns parseable drafts.
- **NVIDIA mostly resolved 2026-12-21:** `GET {base}/models` answers in the OpenAI shape (32 models), and
  `nvidia/nemotron-3.5-lightning-30b-a3b` wrote a draft for two accounts in 26s with the preset's `Text` mode.
  Hosted models vary: `minimaxai/minimax-m3.1-flash` and `z-ai/glm-5.3-flash` gave no answer in 120s (`timeout`),
  and `google/gemma-3-12b-it` is listed but answered `model_not_found`. Whether it honors `response_format` was not
  tried; `Text` works, so nothing waits on it.
- **Z.ai closed 2026-12-21 from its docs, without a key:** the address, the bearer key, `max_tokens`, and `json_object`
  match what the preset sends (`json_object` is documented for GLM-5.3 and later). Its finish reasons `sensitive` and
  `model_context_window_exceeded` are now read as a refusal and a cut-off answer. Its no-balance error (429, code 1113)
  already reads as `no_credit`. The docs have no model listing, so `lists_models` stays off and the user types the
  model's name on the provider's page.

### vLLM with images
- **Item:** serve a vision model with vLLM and generate once with an image attached, to confirm it takes the `image_url` data-URL parts. Images are off by default in the preset until confirmed.
- **Why an agent cannot:** needs a GPU host serving a vision model.
- **Closed 2026-12-21 from its docs, without a run:** the chat API takes the `image_url` parts and the `json_schema`
  `response_format` the drafter sends. Images stay off by default, because vLLM also serves text-only models; the
  user turns them on per model (`modalities.input`).
