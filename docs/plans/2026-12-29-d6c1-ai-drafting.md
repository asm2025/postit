# D6c-1 Mobile AI drafting Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** The first third of the D6c slice: a mobile user manages AI providers (hosted presets, available local presets, or pasted opencode entries) and generation history, and drafts posts with AI from the composer sheet or random mode.

**Architecture:** All work lives inside `mobile/` with zero backend changes and zero new pub dependencies, in the existing `data/` -> `state/` -> `ui/` layers. A hand-written raw-map PATCH wrapper uses `PatchField<T>` where the generated model drops explicit `null` (`UpdateAiProviderDto$Request.defaultModel`); AI calls override Dio's 30s `receiveTimeout`; the workspace-independent `aiPresetsProvider` -> `aiAvailableProvider` gates every piece of AI UI. The sheet and random mode both work on the one composer session.

**Tech Stack:** Flutter 3.50.1, Dart ^3.14.0, Riverpod 3, go_router 18, Dio 5, `shared_preferences`, `intl`, `lucide_icons_flutter`, `timezone`, `url_launcher` (no new dependencies).

**Spec:** `docs/specs/2026-12-27-d6-mobile-publishing-ui-design.md` (read with `docs/contracts/03. publishing roadmap.md` Phases D2, C1, C2, D4c, D4d, and D6, "As built (D4c)" and "As built (D4d)", and `docs/design/system/README.md`, `components/MobileApp/README.md`, `components/MobileApp/preview.html`).

**Order:** first of three D6c plans. `2026-12-29-d6c2-contacts-email.md` and `2026-12-29-d6c3-first-run-setup.md` both need this one merged; after that they are independent of each other.

**Work branch:** `feat/mobile-ai-drafting`. Every subagent dispatch names it.

## Global Constraints

- US English in code, ARB keys, copy, docs, and commits.
- Run Flutter commands from `mobile/` in PowerShell:
  - `flutter gen-l10n` after editing `mobile/lib/l10n/app_en.arb`
  - `dart format --output=none --set-exit-if-changed lib/main.dart lib/data lib/state lib/ui test integration_test`
  - `flutter analyze`
  - `flutter test <paths>` for the files a task names, plus every existing test file covering a file the task changed. Any task that edits `app_en.arb` also runs `test/ui/l10n_test.dart`. No task runs the whole suite; it runs once in "Finishing the branch".
- Never edit `mobile/lib/api/` by hand.
- No platform ID literal and no AI preset key literal (`gemini`, `openai`, `anthropic`, `openrouter`, `routellm`, `minimax`, `moonshot`, `nvidia`, `deepseek`, `zai`, `ollama`, `llamacpp`, `vllm`, `lmstudio`) in `mobile/lib/` outside tests; `mobile/test/ui/no_platform_ids_test.dart` must stay green. Preset names, guide links, notes, and local availability come from `GET /api/v1/ai/presets`; direct/email behavior comes from `AgentDescriptor.kind == AgentKind.direct` and `FormatId.htmlEmail`, never from a platform ID.
- **No secrets on disk or in logs.** AI API keys live in local widget state only, are trimmed of whitespace/newlines, sent once, and cleared as soon as the create or replace succeeds (before the test after a create runs) and when the form closes; a refused request keeps the input, so it can be corrected (never in `SharedPreferences`, files, logs, router URLs, or persistent state).
- **Per-user AI bucket hygiene.** `POST /ai/generate`, `POST /ai/providers/{id}/test`, and `GET /ai/providers/{id}/models` charge `rate_limit.ai_requests`. Never auto-fetch live models when opening the composer or provider screen (only on explicit "Show all models" tap, or when the AI sheet opens on a provider that has zero configured models and lists models); invalidating a watched `aiModelsProvider(id)` is such a fetch too; run the test after a create or an address change once, in the submit handler (never in `initState` or a build effect); disable Generate/Test while pending.
- **Long-running route timeouts.** Dio defaults to a 30s `receiveTimeout` (`dio_factory.dart`), while the server allows up to 125s for AI calls (`ai.request_timeout + 5s`). Every `generate`, `test`, and `models` call must pass `Options(receiveTimeout: const Duration(seconds: 130))`.
- **AI may be absent from the server.** A server built without the `ai` feature answers `404` on `/api/v1/ai/presets`. Gate every piece of AI UI (Profile/Home links, `/profile/ai*` routes, `store_ai_prompts`, composer AI sheet and random-mode switch, `?mode=ai`) on `aiAvailableProvider == true`, never on a build flag.
- **Generated enums are sealed classes.** `FooDto` has `FooDtoKnown(value)` and `FooDtoUnknown(rawValue)`; the Dart enum with `.values` is `FooDtoValue`. There is no `FooDto.values`. Every label, tone, and icon function handles the unknown case with a generic fallback.
- **Count characters as the server does.** Limits are code points (`chars().count()` in Rust): use `measureText(text, TextMeasure.codePoints)` from `mobile/lib/ui/compose/text_measure.dart`. Never use `text.length` (UTF-16 units), `text.characters.length`, or `TextField.maxLength` (both graphemes) for a server limit.
- **The web app is the behavioral reference.** Each task names the web files it ports and their tests. Read them first. Where this plan is silent, do what the web does; where they differ, this plan wins.
- **User content keeps its own direction.** Display prompts, generated variants, and provider names with `AutoDirectionText` (or `isolate` inside translated sentences), and set `textDirection: contentDirection(text)` on free-text inputs.
- **Avoid Riverpod cycles and paused-tab surprises.** `apiDioProvider` never reads a provider that depends on `apiDioProvider`. Workspace-scoped providers watch `activeWorkspaceOwnerIdProvider`; `aiPresetsProvider` watches `activeServerUrlProvider` and `sessionStateProvider` only (never `activeWorkspaceOwnerIdProvider`, since `GET /ai/presets` is workspace-independent and excluded from `X-Postit-Act-As` in `act_as.dart`).
- Touch targets >= 48px; motion respects `MediaQuery.disableAnimationsOf(context)`; test direction-sensitive widgets/screens in both `TextDirection.ltr` and `TextDirection.rtl`, and gate-sensitive screens across all 5 access levels (`owner`, `view`, `edit`, `publish`, limited account scope).
- Commit trailer: `Co-Authored-By: <model that did the work> <noreply@anthropic.com>`.

## Review Focus

1. **AI keys, timeouts, and AI bucket discipline:** a pasted API key with spaces or newlines is trimmed, masked, never prefilled, cleared on success and on close, and never persisted to storage or route state; `generate`, `test`, and `models` set `receiveTimeout: 130s` so slow providers do not fail at 30s; creating a provider runs `test` exactly once from the submit flow (never from a lifecycle effect); opening the composer never calls `/models` until "Show all models" is tapped. (Tasks 1, 2, 3)
2. **Server without AI (`404` on `/api/v1/ai/presets`):** no AI link in Profile or Home, no `store_ai_prompts` switch in Preferences, no AI sheet button or random-mode switch in Composer (`?mode=ai` ignored), and `/profile/ai*` shows an unavailable screen rather than crashing. A failed presets request offers retry instead. (Tasks 1, 2, 3, 4)
3. **Generating over existing work (broadcast or email) and stale responses:** `wouldReplaceDraft` detects both typed broadcast text/overrides and non-empty `patch['email']`; unsent targets keep their text (pinned by `ApplyDraft`); email targets keep their `options.lists`, `options.tags`, and `options.open_tracking`; a generation arriving after the server's version replaced the draft (a reload, or a `412` during a save) is dropped; "Undo AI draft" restores the pre-generation state even after a save and clears on any later edit or reload; a failed generation leaves the draft untouched. (Task 3)
4. **Random mode keeps what was picked:** accounts and files picked there are on the post after the draft is applied, saved, and undone. (Task 3)
5. **Provider errors reach the user:** `provider_message` and the `Retry-After` wait survive `ApiError.fromDio`, and clearing `default_model` sends an explicit JSON `null`. (Tasks 1, 2)

## Deferred items pulled in

- None. Every `docs/plans/*-deferred.md` file was checked: all D6-triggered entries (B3 CSV import, B4 media streaming, B6 delegation PATCH, C1/C2 DNS findings mobile half, C3 connection guide mobile half) were resolved in D6a and D6b.

## Decisions taken in this plan

- **Routes** under `/profile`: `/profile/ai` (Providers list; owner and `edit` delegates, with a needs-edit text for `view`), `/profile/ai/new` (owner-only), `/profile/ai/history` (owner-only), `/profile/ai/:id` (owner-only; declared after the fixed `new` and `history` segments).
- **Workspace switch:** `_keepOnSwitch` in `mobile/lib/ui/workspace_paths.dart` adds `/profile/ai`; the other three go to `/home`.

## File Structure

| Area | Files |
|---|---|
| HTTP errors & shared widgets | `mobile/lib/data/http/api_error.dart`, `mobile/lib/ui/widgets/{secret_text_field,schema_form,confirm_dialog}.dart` |
| AI data, state & errors | `mobile/lib/data/repositories/ai_repository.dart`, `mobile/lib/state/ai.dart`, `mobile/lib/ui/ai/{ai_failures,ai_languages,ai_generate_helpers}.dart` |
| AI screens & composer UI | `mobile/lib/ui/screens/{ai_providers,ai_add_provider,ai_provider_detail,ai_history}_screen.dart`, `mobile/lib/ui/widgets/{ai_model_list,ai_draft_sheet,ai_random_mode}.dart` |
| Integration & routing | `mobile/lib/state/{composer,gate,user_preferences}.dart`, `mobile/lib/ui/{router,workspace_paths}.dart`, `mobile/lib/ui/screens/{composer,home,profile,preferences}_screen.dart`, `mobile/lib/l10n/app_en.arb`, `mobile/test/helpers/harness.dart` |

---

### Task 1: Extended `ApiError`, `AiRepository`, `aiAvailableProvider`, and AI failure catalog

**Files:**
- Modify: `mobile/lib/data/http/api_error.dart`, `mobile/lib/l10n/app_en.arb`, `mobile/test/ui/l10n_test.dart`, `mobile/test/data/http/api_error_test.dart`, `mobile/test/helpers/harness.dart`
- Create: `mobile/lib/data/repositories/ai_repository.dart`, `mobile/lib/state/ai.dart`, `mobile/lib/ui/ai/ai_failures.dart`, `mobile/lib/ui/ai/ai_languages.dart`
- Test: `mobile/test/data/repositories/ai_repository_test.dart`, `mobile/test/state/ai_state_test.dart`, `mobile/test/ui/ai/ai_failures_test.dart`

**Port from:** `web/src/features/ai/{queries,failures,languages}.ts` and their tests, `web/src/features/ai/ProviderSaid.tsx`.

**Interfaces:**
- Produces in `api_error.dart`:
  - `ApiError` gains three trailing optional positional fields (preserving existing positional calls): `String? providerMessage` (from `body['provider_message']`), `int? limit` (from `body['limit']` when finite integer `num`), and `String? reason` (from `body['reason']`). `ApiError.fromDio` rebuilds the error field by field, and every API failure goes through it, so it must forward all three.
- Produces in `test/helpers/harness.dart`:
  - `pumpApp` gains `Future<List<AiPresetDto>?> Function()? aiPresets` and overrides `aiPresetsProvider` with it. Omitted means `() async => null`: a server without AI, so existing tests make no new request and see no AI UI. A test passes `() async => [...]` for a server with AI, a throwing function for an error, and `() => Completer<List<AiPresetDto>?>().future` for still loading.
- Produces in `ai_repository.dart`:
  - `const aiRequestTimeout = Duration(seconds: 130);`
  - `class AiRepository(Dio dio)`:
    - `Future<List<AiPresetDto>?> listPresets()`: calls `GET /api/v1/ai/presets`; returns `null` when status is `404` (`ApiError.status == 404`), rethrows any other error.
    - `Future<List<AiProviderDto>> listProviders()`
    - `Future<AiProviderDto> getProvider(String id)`
    - `Future<AiProviderDto> createFromPreset({required String preset, String? apiKey, String? defaultModel})` (raw JSON map to `POST /api/v1/ai/providers`, omitting null/empty optional keys).
    - `Future<AiProviderDto> createFromOpencode(Map<String, Object?> opencode)` (raw JSON map `{'opencode': opencode}` to `POST /api/v1/ai/providers`).
    - `Future<AiProviderDto> updateProvider(String id, {String? name, String? apiKey, String? baseUrl, bool? makeDefault, PatchField<String> defaultModel = const PatchField.keep()})` (raw JSON map to `PATCH /api/v1/ai/providers/$id` via `writePatchField` so `PatchField.clear()` sends explicit `"default_model": null`).
    - `Future<void> deleteProvider(String id)`
    - `Future<AiTestResultDto> testProvider(String id)` (passes `Options(receiveTimeout: aiRequestTimeout)`).
    - `Future<AiModelListDto> listModels(String id)` (passes `Options(receiveTimeout: aiRequestTimeout)`).
    - `Future<PageAiGenerationDto> listGenerations({int page = 1, int pageSize = 20})`
    - `Future<GenerationDto> generate(GenerateRequestDto request)` (posts `request.toJson()` with the repository's own `Dio` and `Options(receiveTimeout: aiRequestTimeout)`; the generated `AiClient` encodes the body to a JSON string first, which a `ScriptedAdapter` test cannot read as a map).
  - `extension AiProviderView on AiProviderDto`: `id`, `name`, `preset`, `isDefault`, `listsModels`, `defaultModel`, and `models`, each an exhaustive switch over `AiOwnerProviderDto` and `AiDelegateProviderDto`. The generated sealed class declares none of them.
- Produces in `state/ai.dart`:
  - `aiRepositoryProvider`: `Provider<AiRepository>` over `apiDioProvider` (workspace-scoped for workspace calls; `aiPresetsProvider` creates a workspace-independent `AiRepository(ref.watch(apiDioProvider))` because `ActAsInterceptor` already omits `X-Postit-Act-As` for `/api/v1/ai/presets`).
  - `aiPresetsProvider`: `FutureProvider<List<AiPresetDto>?>` watching `activeServerUrlProvider` and `sessionStateProvider.select((s) => s.status)` (NOT `activeWorkspaceOwnerIdProvider`). Returns `null` on `404` or when not signed in, checking the session before it reads the server URL or `apiDioProvider`. Existing tests that mount a screen in a bare `ProviderScope` need no change: a missing override ends as an `AsyncError`, so they see no AI UI.
  - `aiAvailableProvider`: `Provider<bool?>` returning `true` when `aiPresetsProvider` has non-null `AsyncData`, `false` when `AsyncData(null)`, and `null` while loading or on error.
  - `aiProvidersProvider`: workspace-scoped `FutureProvider.autoDispose<List<AiProviderDto>>` (watches `activeWorkspaceOwnerIdProvider`).
  - `aiProviderDetailProvider`: workspace-scoped `FutureProvider.autoDispose.family<AiProviderDto, String>`.
  - `aiModelsProvider`: workspace-scoped `FutureProvider.autoDispose.family<AiModelListDto, String>` (`ref.keepAlive()` whose link a 10-minute timer closes; the timer never invalidates, which would fetch again under a watching screen, and `ref.onDispose` cancels it, so no test ends with a pending timer; never watched until the user requests live models).
  - `aiGenerationsProvider`: workspace-scoped paginated `AsyncNotifierProvider.autoDispose` (`pageSize = 20`, `refresh()`, `loadMore()`).
  - Refreshing, because tab branches stay alive: after a create, update, or delete, the caller invalidates `aiProvidersProvider`; after an update, also `aiProviderDetailProvider(id)`; after every `generate`, failed ones included, `aiGenerationsProvider`.
  - A new key or address can list other models, so those two updates (and no other) also drop `aiModelsProvider(id)`. Invalidating it while it is watched fetches at once and charges the bucket, and so does invalidating it in the same call as the `setState` that stops watching. The order is: `setState(() => _showAll = false)`, `await WidgetsBinding.instance.endOfFrame`, then invalidate, on a container taken before the `await`.
  - After a delete, go to `/profile/ai` first, and invalidate `aiProviderDetailProvider(id)` and `aiModelsProvider(id)` after that frame, so the closing page does not reload into a `404`.
- Produces in `ui/ai/ai_failures.dart`:
  - `AiFailureReasonDto? problemReason(Object? error)` (parses `error.detail` on `ai_provider_failed` against known `AiFailureReasonDto` values; `AiFailureReasonDto.fromJson` never fails on an unknown string but returns `AiFailureReasonDtoUnknown`, so this returns `null` unless the result is `AiFailureReasonDtoKnown`).
  - `String? providerMessageOf(Object? error)` (`error.providerMessage` on `ai_provider_failed`).
  - `int? waitSecondsOf(Object? error)` (`error.retryAfter?.inSeconds`, as `retryAfter` is a `Duration?`, when `rate_limited` or `problemReason == rateLimited`).
  - `String failureText(BuildContext context, AiFailureReasonDto reason, {int? retryAfterSeconds})` (an unknown reason reads `l.error_ai_provider_failed`) covering every known `AiFailureReasonDto` (`key_rejected`, `model_not_found`, `rate_limited` + wait variant, `no_credit`, `bad_request`, `unavailable`, `timeout`, `address_refused`, `invalid_response`, `invalid_output`).
  - `String aiErrorText(BuildContext context, Object error, {int? leftSeconds})`: reason sentence, own `rate_limited` wait sentence, `request_timeout` AI sentence, else `messageFor(context, error)`.
  - `String presetName(BuildContext context, String presetKey, List<AiPresetDto>? presets)`: returns matching preset's `name` from catalog, else `l.ai_custom_preset` ("Custom provider") — never compares against preset key literals.
  - `String aiModeLabel(BuildContext context, AiModeDto mode)` and `String aiOutcomeLabel(BuildContext context, AiGenerationOutcomeDto outcome)` + `PostitStatusTone aiOutcomeTone(AiGenerationOutcomeDto outcome)`.
  - `AiErrorBanner({required Object? error})` widget rendering `aiErrorText` + optional quoted `providerMessage` in `AutoDirectionText`. When `waitSecondsOf(error)` is set, it counts the seconds down through `leftSeconds` and disappears when they are over; a new error starts its own wait, and the timer is canceled on dispose. Screen readers hear the sentence once, not every second.
- Produces in `ui/ai/ai_languages.dart`:
  - `const generationLanguages = ['en', 'es', 'fr', 'de', 'pt', 'it', 'nl', 'tr', 'id', 'ar', 'hi', 'ja', 'ko', 'zh'];`
  - `String generationLanguageLabel(String tag)` (native endonym map: English, Español, Français, Deutsch, Português, Italiano, Nederlands, Türkçe, Bahasa Indonesia, العربية, हिन्दी, 日本語, 한국어, 中文; fallback `tag`).

- [ ] **Step 1: Write failing tests.** In `api_error_test.dart`, test `ApiError.from` extracts `provider_message`, integer `limit`, and `reason` (ignoring malformed types), and that all three survive `ApiError.fromDio` together with `Retry-After`. In `ai_repository_test.dart` (`ScriptedAdapter`), test: `listPresets` returns `null` on `404` and list on `200`; `createFromPreset` omits blank key/model; `createFromOpencode` wraps `{'opencode': ...}`; `updateProvider` with `PatchField.clear()` sends explicit `"default_model": null` while `PatchField.keep()` omits it, and with `baseUrl` sends only `base_url`; `generate`, `testProvider`, and `listModels` set `receiveTimeout == Duration(seconds: 130)`; the `AiProviderView` getters answer for an owner and a delegate provider. In `ai_state_test.dart`, test: `aiAvailableProvider` is `false` on `404`, `true` on `200`, `null` on `500` or loading; `aiPresetsProvider` survives a workspace switch without refetching; `aiProvidersProvider` reloads on workspace switch. In `ai_failures_test.dart`, test every `AiFailureReasonDto` sentence, `rate_limited` with and without `retryAfter`, `no_credit`, `request_timeout`, `providerMessageOf`, `presetName` fallback without preset literals, and `AiErrorBanner` in LTR and RTL, counting a wait down, disappearing at zero, restarting for a new error, and leaving no timer pending after dispose. In `l10n_test.dart`, add OpenAPI completeness checks for `AiFailureReasonDto` (`ai_failure_<code>`), `AiModeDto` (`ai_mode_<code>`), and `AiGenerationOutcomeDto` (`ai_outcome_<code>`).
- [ ] **Step 2: Run** `flutter test test/data/http/api_error_test.dart test/data/repositories/ai_repository_test.dart test/state/ai_state_test.dart test/ui/ai/ai_failures_test.dart test/ui/l10n_test.dart`. Expected: FAIL.
- [ ] **Step 3: Implement** ARB keys + `flutter gen-l10n`, `api_error.dart`, `ai_repository.dart`, `state/ai.dart`, `ai_failures.dart`, and `ai_languages.dart`.
- [ ] **Step 4: Run** the tests above plus `flutter test test/ui/no_platform_ids_test.dart && flutter analyze`. Expected: PASS.
- [ ] **Step 5: Commit** `feat(mobile): add AI repository, availability provider, failure catalog, and ApiError fields`.

---

### Task 2: `SecretTextField`, AI providers CRUD, model list, generation history, and `store_ai_prompts`

**Files:**
- Create: `mobile/lib/ui/widgets/secret_text_field.dart`, `mobile/lib/ui/widgets/ai_model_list.dart`, `mobile/lib/ui/screens/ai_providers_screen.dart`, `mobile/lib/ui/screens/ai_add_provider_screen.dart`, `mobile/lib/ui/screens/ai_provider_detail_screen.dart`, `mobile/lib/ui/screens/ai_history_screen.dart`
- Modify: `mobile/lib/ui/widgets/schema_form.dart` (reuse `SecretTextField`), `mobile/lib/state/user_preferences.dart` (`updateStoreAiPrompts`), `mobile/lib/ui/screens/preferences_screen.dart` (`store_ai_prompts` switch gated on `aiAvailableProvider == true`), `mobile/lib/ui/screens/profile_screen.dart` & `home_screen.dart` (AI providers link gated on `aiAvailableProvider == true && access.atLeast(edit)`), `mobile/lib/state/gate.dart` (every path under `/profile/ai/` redirects to `/profile/ai` when `!ownWorkspace`), `mobile/lib/ui/router.dart`, `mobile/lib/ui/workspace_paths.dart` (`/profile/ai` in `_keepOnSwitch`), `mobile/lib/l10n/app_en.arb`
- Test: `mobile/test/ui/widgets/secret_text_field_test.dart`, `mobile/test/ui/screens/ai_providers_screen_test.dart`, `mobile/test/ui/screens/ai_add_provider_screen_test.dart`, `mobile/test/ui/screens/ai_provider_detail_screen_test.dart`, `mobile/test/ui/screens/ai_history_screen_test.dart`, `mobile/test/ui/screens/preferences_screen_test.dart`, `mobile/test/state/gate_test.dart`, `mobile/test/ui/workspace_paths_test.dart`

**Port from:** `web/src/features/ai/{ProvidersPage,AddProviderPage,CustomProviderForm,PresetCard,ProviderPage,ModelList,HistoryPage,RequireAi}.tsx`, `web/src/features/ai/{providerForm,models}.ts`, `web/src/features/me/AiPromptsSetting.tsx`, and their tests.

**Interfaces:**
- Consumes: Task 1 (`AiRepository`, `aiPresetsProvider`, `aiAvailableProvider`, `aiProvidersProvider`, `aiProviderDetailProvider`, `aiModelsProvider`, `aiGenerationsProvider`, `AiErrorBanner`, `failureText`, `presetName`, `aiModeLabel`, `aiOutcomeLabel`, `aiOutcomeTone`), `createdByLabel` (D6b), `openComposerAt` (D6b), `confirmAction`, `StatusBadge`, `AutoDirectionText`, `ViolationList`, `workspaceAccessProvider`, `zoneProvider`.
- Produces:
  - `SecretTextField({Key? fieldKey, Key? toggleKey, required TextEditingController controller, String? labelText, String? helperText, String? errorText, int? maxLength, TextDirection? textDirection, bool enabled = true, ValueChanged<String>? onChanged})`: masked by default, `autocorrect: false`, `enableSuggestions: false`, show/hide toggle with 48px target; never prefilled. `SchemaForm` passes its field's `maxLength` and keeps its present keys; the API key fields pass `TextDirection.ltr`.
  - `AiModelList({required AiModelListDto list, String? selectedModelId, ValueChanged<String>? onSelect})`: renders `AiModelKindDto.text` models first, then a "Probably not for writing posts" section for `AiModelKindDto.other` (still selectable, showing `ai_models_other_warning` when selected), each showing its ID left to right (`TextDirection.ltr`), source label (`config`/`remote`/`both`), and an images indicator; an empty list shows an empty state; when `list.remoteError != null`, shows `failureText` + `remoteMessage` banner ("Showing configured models only.").
  - `AiProvidersScreen` (`/profile/ai`): while `aiPresetsProvider` loads, shows a spinner; on its error, `LoadError` with retry; when `aiAvailableProvider == false`, a localized unavailable message (the four `/profile/ai*` screens share this gate). Below `edit`, shows "You need edit access to see this workspace's AI providers." and never watches `aiProvidersProvider`: the page stays open on a workspace switch, and the server answers `403 capability_required` to a `view` delegate. Owner sees `AiOwnerProviderDto` rows (name in `AutoDirectionText`, `presetName`, default badge, key-set status, model count, tap -> `/profile/ai/${p.id}`) plus "Add provider" (`/profile/ai/new`) and "Generation history" (`/profile/ai/history`). `edit` delegate sees `AiDelegateProviderDto` rows (name, default badge, configured models) with "The workspace owner manages these providers." and no actions. Distinct owner vs delegate empty states.
  - `AiAddProviderScreen` (`/profile/ai/new`, owner-only):
    - Step 1: hosted presets first (`!p.local`), then local presets only when `p.local && p.available` ("Runs on your own machine"), plus a "Custom provider" card. Each preset card shows name, protocol, "Get your key" (`launchUrl` on `guideUrl`), and `subscriptionNote` warning when true.
    - Step 2 (Preset form): `SecretTextField` (required unless `preset.local`, trimmed with `replaceAll(RegExp(r'\s+'), '')` before sending), optional default model (LTR), Submit (disabled while pending, and while a required key is blank). On `422 validation_failed`, shows every violation with its path (and `field == 'preset'` error).
    - Step 2 (Custom opencode form): multiline LTR JSON `TextField` validated in-app via `jsonDecode` and `is Map<String, Object?>` (a list, a string, or `null` is refused like bad JSON: "This is not valid JSON") before sending `{'opencode': parsed}`; shows all server `violations` (including `{env:...}`/`{file:...}` `agent_rule` messages) above the field.
    - Step 2 has "Choose another provider", which goes back to step 1 and drops the typed key and the error.
    - On create success: immediately clears the key/opencode controller, invalidates `aiProvidersProvider`, runs `testProvider(created.id)` **once** in the submit callback (never in `initState`), and, only while still mounted, navigates to `/profile/ai/${created.id}` passing the `AiTestResultDto?` in `extra` (`null` when the test request itself failed). D6c-3 adds the return to setup here.
  - `AiProviderDetailScreen` (`/profile/ai/:id`, owner-only, optional `AiTestResultDto? initialTest`): facts card (`presetName`, protocol, base URL, key set, header names), "Test connection" button (`ok` with `modelsFound` or "The provider answered.", or `failureText` + `providerMessage`), "Make default" button when `!isDefault`, Rename input + Save, Replace key (`SecretTextField`, sends only `apiKey`, clears controller on success), Address (below), Default model (below), "Show all models" button loading `aiModelsProvider(id)` on demand into `AiModelList`, Delete in danger zone behind `confirmAction`.
    - A `404`, or a provider that is not an `AiOwnerProviderDto`, shows "not found" with a link back to `/profile/ai`. A test request that itself fails (`429`, `408`, `422`) shows `AiErrorBanner`. A replaced key shows "The key was replaced." until the field changes. "Show all models" is hidden when `!provider.listsModels`; before it is tapped, `AiModelList` shows the configured models.
    - Address: an LTR URL field prefilled with `baseUrl`, Save disabled while pending, blank, or unchanged. It sends only `baseUrl` (trimmed) and shows the server's violations under the field. On success it drops `initialTest` and any earlier test result, which say nothing about the new address, and runs `testProvider` once from the submit callback. When the provider's preset is `local` and the address names this machine (`Uri.host` is `localhost`, `127.0.0.1`, or `::1`: Dart drops the brackets that JavaScript keeps), a hint says that inside Docker `localhost` is postit's own container and offers the same address on `host.docker.internal` with "Use this address", which saves it the same way.
    - Default model: a dropdown of the configured and loaded live models (`text` first, then `other` with its warning), always including the current `defaultModel` even when neither list has it (a typed ID, or a live model once the live list is gone; `DropdownButtonFormField` asserts on a value without an item), plus "None (choose each time)" sending `PatchField.clear()` and "Another model", which opens an LTR model ID field with Save (trimmed, disabled when blank). With no known models only the ID field shows, so a provider that lists none can still get a default model.
  - `AiHistoryScreen` (`/profile/ai/history`, owner-only): paginated list of `AiGenerationDto` (timestamp in `zoneProvider`, `l.ai_history_actor_gone` ("Someone who no longer has access") when `actor == null`, else `createdByLabel`, mode label, provider name or "Deleted provider", model, `StatusBadge` for outcome, token counts when present, expandable prompt in `AutoDirectionText` or "Not kept", and "Open post" calling `openComposerAt(context, ref, '/compose/${item.postId}')` when `postId != null`).
  - `UserPreferencesNotifier.updateStoreAiPrompts(bool on)` + `PreferencesScreen` switch ("Keep AI prompts in generation history", help line stating it applies to your own workspace and its delegates, shown ONLY when `aiAvailableProvider == true`).

- [ ] **Step 1: Write failing tests.** In `secret_text_field_test.dart`, verify masking, toggle, `autocorrect: false`, `enableSuggestions: false`, and LTR/RTL. In `ai_providers_screen_test.dart`, test owner vs `edit` delegate views, a `view` delegate seeing the needs-edit text with no request to `/ai/providers`, empty states, unavailable state when `aiAvailableProvider == false`, and retry after a presets error. In `ai_add_provider_screen_test.dart`, test hosted before local, unavailable local hidden, `subscriptionNote` shown, key trimmed of spaces/newlines and cleared immediately on success, exactly 1 `test` request fired after create, invalid JSON and JSON that is not an object caught before sending, a refused key left in the field, "Choose another provider" dropping the key, server `violations` displayed with paths, and no key written to `PreferencesRepository`. In `ai_provider_detail_screen_test.dart`, test `initialTest` displayed without firing another test, manual Test ok/failure with `providerMessage`, Make default, Replace key sends only `api_key` and clears field, clearing default model sends `"default_model": null`, a typed model ID is saved both through "Another model" and when the provider has no models, saving the address sends only `base_url`, replaces the earlier test result, and runs exactly one test, a refused address shows its violation and runs none, the `host.docker.internal` hint shows only for a local preset on a loopback address, "Show all models" loads live list on demand with `other` warning and `remoteError`, Delete confirms, replacing the key or changing the address drops the loaded live models **without another `/models` request**, making a live model the default keeps them, a default model in neither list is shown, a delete sends no further `GET` for the provider, `http://[::1]:11434/v1` gets the Docker hint, a `404` shows "not found", a failed test request shows its error, "Show all models" is hidden when the provider lists none, and LTR/RTL. In `ai_history_screen_test.dart`, test pagination, deleted actor/provider labels, every outcome badge, expandable prompt vs "Not kept", and post link through `openComposerAt`. Update `preferences_screen_test.dart` (`store_ai_prompts` visible and saves when AI available, hidden when `aiAvailableProvider != true`; its `_pumpPreferences` gains an `aiPresetsProvider` override, and its `_FakeMe.updatePreferences` applies `body.storeAiPrompts`), `gate_test.dart` (owner-only AI routes), and `workspace_paths_test.dart` (`/profile/ai` kept on switch, detail routes go home).
- [ ] **Step 2: Run** `flutter test test/ui/widgets/secret_text_field_test.dart test/ui/screens/ai_providers_screen_test.dart test/ui/screens/ai_add_provider_screen_test.dart test/ui/screens/ai_provider_detail_screen_test.dart test/ui/screens/ai_history_screen_test.dart test/ui/screens/preferences_screen_test.dart test/state/gate_test.dart test/ui/workspace_paths_test.dart`. Expected: FAIL.
- [ ] **Step 3: Implement** ARB keys + `flutter gen-l10n`, `SecretTextField` (and migrate `SchemaForm`), `AiModelList`, the four AI screens, `PreferencesScreen`/`UserPreferencesNotifier` update, Profile/Home links, router/gate/workspace_paths updates.
- [ ] **Step 4: Run** the tests above plus `flutter test test/ui/widgets/schema_form_test.dart test/ui/screens/profile_screen_test.dart test/ui/screens/home_screen_test.dart test/ui/no_platform_ids_test.dart test/ui/l10n_test.dart && flutter analyze`. Expected: PASS.
- [ ] **Step 5: Commit** `feat(mobile): add AI providers CRUD, model list, generation history, and store_ai_prompts`.

---

### Task 3: Composer AI drafting bottom sheet and random mode

**Files:**
- Create: `mobile/lib/ui/ai/ai_generate_helpers.dart`, `mobile/lib/ui/widgets/ai_draft_sheet.dart`, `mobile/lib/ui/widgets/ai_random_mode.dart`
- Modify: `mobile/lib/ui/widgets/confirm_dialog.dart` (`destructive` parameter), `mobile/lib/state/composer.dart` (add `int loadCount` on `ComposerSession` and its `copyWith`, incremented every time a loaded post replaces the draft. None of these sites goes through `dispatch()`: each builds its state with `reduceComposer` and must add one itself: both branches of `load` (`'new'` included), `reload`, and the `version_conflict` branch of `save()`; a normal save does not change it), `mobile/lib/ui/screens/composer_screen.dart` (AI sheet button, Undo AI draft & result banner, random mode toggle & `?mode=ai` support), `mobile/lib/ui/router.dart` (pass `mode` query param to `ComposerScreen`), `mobile/lib/l10n/app_en.arb`
- Test: `mobile/test/ui/ai/ai_generate_helpers_test.dart`, `mobile/test/ui/widgets/ai_draft_sheet_test.dart`, `mobile/test/ui/widgets/ai_random_mode_test.dart`, `mobile/test/ui/screens/composer_screen_test.dart`, `mobile/test/state/composer_lifecycle_test.dart`

**Port from:** `web/src/features/ai/{useAiGenerate,generateRequest}.ts`, `web/src/features/ai/{AiPanel,RandomMode,ProviderRequired}.tsx`, `loadCount` in `web/src/features/compose/ComposerProvider.tsx`, and `AiPanel.test.tsx`, `RandomMode.test.tsx` (which also holds the mode switch and `?mode=ai` tests).

**Interfaces:**
- Consumes: Task 1 (`AiRepository.generate`, `aiAvailableProvider`, `aiProvidersProvider`, `aiModelsProvider`, `AiErrorBanner`, `generationLanguages`), `ComposerSessionController` & `ComposerState` (`ApplyDraft`, `UndoDraft`, `BeforeDraft`, `SetTargets`), `applyViolationFix`, `ViolationList`, `MediaPickerSheet`, `TargetPickerSheet`, `agentText`, `confirmAction`, `workspaceAccessProvider`.
- Produces in `confirm_dialog.dart`: `confirmAction` gains `bool destructive = true`; `false` keeps the theme's button color. The two questions of this task pass `false`.
- Produces in `ai_generate_helpers.dart`:
  - `class AiDraftChoices`: a plain mutable holder of the prompt, unticked targets, language, unticked media, provider, and model per provider. `ComposerScreen` owns one per `_token`, so another post starts empty. The sheet and random mode both read and write it, because `showModalBottomSheet` throws its widget state away on close: a reopened sheet still has the prompt, random mode's included. "Show all models" is not in it, so reopening never loads a live list by itself.
  - `const aiPromptMaxChars = 8000; const aiTargetsMax = 20; const aiMediaMax = 10;`
  - `bool wouldReplaceDraft(ComposerState state, List<String> sent)`: returns `true` if any target in `sent` has non-blank override text, non-blank shared text (when no text override), any non-empty override patch key (excluding an empty email document), OR a `patch['email']` with non-blank subject/preheader or non-empty blocks.
  - `sealed class AiRequestProblem` (`emptyPrompt`, `promptTooLong(int over)`, `noTargets`, `tooManyTargets`, `tooManyMedia`, `invalidLink`, `noProvider`, `noModel`).
  - `AiRequestProblem? checkGenerateRequest({required String prompt, required List<String> targets, required List<String> mediaIds, required String? link, required String? providerId, required String model})` (counts the prompt with `measureText(prompt, TextMeasure.codePoints)`, checks link via `Uri.tryParse` requiring `http`/`https` scheme and non-empty host when non-blank).
  - `GenerateRequestDto buildGenerateRequest({required String prompt, required List<String> targets, required String? language, required List<String> mediaIds, required String? link, required String providerId, required String? model})` (`mode: AiModeDto.post`; omits `language` when null/empty, omits `link` when null/blank, omits `model` when null/empty).
  - `List<AiModelDto> orderedModels(List<AiModelDto> models)`: `text` models first, then `other` models, preserving relative order.
- Produces in `ai_draft_sheet.dart`:
  - `showAiDraftSheet(BuildContext, {required Object composerToken, required AiDraftChoices choices, required void Function(GenerationDto) onApplied})`: modal bottom sheet over `composerSessionProvider(composerToken)`:
    - When `aiProvidersProvider` is empty (or `409 ai_provider_required`): owner sees "Add an AI provider" button, which closes the sheet and opens `/profile/ai/new` with a plain `context.go` (the New tab keeps the draft, so there is no discard prompt); delegate sees "Ask the workspace owner to add an AI provider."
    - While `aiProvidersProvider` loads, a spinner; when it fails, its error with retry.
    - Prompt (a `TextField` with `textDirection: contentDirection(text)`, counter against 8,000 code points), target checkboxes (over composer's targets), language dropdown (default "Automatic" -> `null`), attached media checkboxes (only `ready` media checkable; non-ready shown disabled with "Not ready yet"), provider dropdown (default preselected), model dropdown ("Provider default" when `defaultModel != null`, then configured models, `other` models under section with warning; with no default and no model to pick, the `noDefaultModel` text naming the provider; "Show all models" button, hidden when `!provider.listsModels`, loads `aiModelsProvider(provider.id)` on demand; opening the sheet loads NO live model list unless `provider.models.isEmpty && provider.listsModels`; `images == false` warning when media selected).
    - Generate button disabled while `problem != null` (with reason shown below) or pending (spinner; cannot double-submit).
    - On `200 GenerationDto`: captures `startLoads = session.loadCount` before request; drops result if `current.loadCount != startLoads`; filters `sent` to targets still in `current.targets`; if `wouldReplaceDraft(current, still)`, asks via `confirmAction` ("Replace the text for {count} accounts?", naming unsent targets as "kept as they are"); on confirm (re-checking `loadCount`), dispatches `ApplyDraft(result.draft, result.generationId, still)` and calls `onApplied(result)`.
    - On error: `422 validation_failed` shows violations; other errors show `AiErrorBanner`; draft untouched.
- Produces in `ai_random_mode.dart`:
  - `AiRandomModeView({required Object composerToken, required AiDraftChoices choices, required void Function(GenerationDto) onGenerated, required VoidCallback onBack})`: prompt + `MediaPickerSheet` + `TargetPickerSheet` + Generate, as `RandomMode.tsx`. It has no language, provider, or model picker: it sends the default provider (else the first), that provider's `defaultModel`, and no language. A provider without a default model disables Generate and shows the `noDefaultModel` text; the sheet is where a model is picked. It never loads a live model list.
    - There is always a way back. When the providers loaded empty, or generating answers `409 ai_provider_required`, the form is replaced by the sheet's owner/delegate provider message plus "Back to editor" (`onBack`). When the providers fail to load, it shows the error with retry, and the header switch stays.
    - It edits the same draft as controlled mode and keeps no copy of the targets or media. A pick dispatches at once: `SetTargets(picked)` for accounts, `SetBase({'media': [...]})` for files (keeping the alt text of files already attached). `ApplyDraft` keeps `state.base.media` and skips accounts that are not targets, so a pick held back until Generate would lose the files.
    - Sends the current targets and the `ready` media only. Uses the same `loadCount` guard as the sheet: a result for a replaced draft is dropped. On success filters the sent accounts to those still targeted, dispatches only `ApplyDraft(result.draft, result.generationId, still)` without asking before replacing (the switch into random mode already asked), so Undo restores the state from just before the draft with its targets and media, and calls `onGenerated` which switches `ComposerScreen` back to controlled mode with the result banner and Undo visible.
- Updates in `ComposerScreen` & `router.dart`:
  - `ComposerScreen({super.key, this.postId, this.initialMode})`: random mode is derived in `build`, never settled in `initState`: the user's own choice when they made one, else `initialMode == 'ai'`, and in both cases only while `aiAvailableProvider == true && canEdit`. So `?mode=ai` takes effect once a slow presets request answers. `didUpdateWidget` drops the user's choice when `initialMode` or the post changes, except on the first save's own move from `/compose/new`. `aiProvidersProvider` is watched only when `aiAvailableProvider == true && canEdit`, so a `view` delegate or a server without AI sends no request for it. Preserves `?mode=ai` in `onCreated` (`/compose/$id?mode=ai`) when still in random mode.
  - Header mode switch ("Write it myself" / "Let AI write it") shown only when `aiAvailableProvider == true && canEdit` and either there are providers or random mode is on and they failed to load. Switching to random mode asks once via `confirmAction` when there is any text AI would write over, saved or not: `state.base.text.trim().isNotEmpty || wouldReplaceDraft(state, state.targets)`. Never use `isComposerDirty` for this: it misses the text of a saved post, and it asks when only accounts or files were picked.
  - Controlled mode shows: "Draft with AI" button (`aiAvailableProvider == true && canEdit`), plus when a generation result is active or `state.beforeDraft != null`, a compact AI result card with `ViolationList` (wired to `applyViolationFix`), repair `notes` (`agentText`), token usage, and "Undo AI draft" button (`UndoDraft`). The violations are those of the moment the draft arrived, so "Hide this list" removes them and leaves the rest. The result goes away on Undo, when a new generation starts, on switching into random mode, and whenever `loadCount` grows (a reload or another post).

- [ ] **Step 1: Write failing tests.** In `ai_generate_helpers_test.dart`, test `wouldReplaceDraft` (empty, broadcast text, override text, email document with subject/blocks, unsent target ignored), `checkGenerateRequest` (8,000 code points accepted and 8,001 refused, with a multi-code-point emoji counted as the server counts it, 0/21 targets, 11 media, bad link, missing model), `buildGenerateRequest` (omits Automatic language and blank link). In `ai_draft_sheet_test.dart`, test: fills targets and marks `discloseAiGenerated`; unsent targets keep their text; asks before replacing typed text or existing email document; language omitted by default; violations + fixes and repair `notes` (`agentText`) render; failed request leaves draft unchanged; the generation history reloads after a success and after a failure; `ai_provider_required` links owner (without a discard prompt, and the draft is still there on return) and tells delegate to ask; `429`/`ai_provider_failed`/`request_timeout` display `AiErrorBanner`; opening sheet loads NO live model list until "Show all models" tapped; `other` model warning and `ignoresImages` warning; `loadCount` drop when post reloaded mid-request; double-tap disabled while pending; a closed and reopened sheet keeps the prompt and picks and sends no `/models` request; failed providers offer retry; "Provider default", the no-default-model text, and no "Show all models" for a provider that lists none; LTR and RTL. In `ai_random_mode_test.dart`, test: no language, provider, or model picker, and the request carries the default provider's default model and no language; a provider without a default model disables Generate and says why; the prompt is in the sheet afterward; picked targets and media are in the composer state before Generate, stay on the post after the draft is applied, and are in the first save's body; Undo then restores the earlier text and overrides and keeps those picks; a result after a reload is dropped; generating returns to controlled mode with Undo; switching to random mode asks once with unsaved text, **with the text of a saved, unchanged post**, and with only one account's own text or email, and Generate does not ask again; picked accounts or files without text do not ask; the switch is hidden without providers or without AI on server; `?mode=ai` with no providers shows the provider message, and "Back to editor" returns to controlled mode with the draft unchanged; `?mode=ai` with a failed providers request keeps the switch and offers retry; `?mode=ai` ignored when AI unavailable, and entered once presets that were still loading answer. In `composer_screen_test.dart`, test: `generation_id` sent on create and first `PATCH` after generating, not resent on second save; Undo restores pre-generation state even after save and clears on edit or reload; `?mode=ai` preserved across first save; the result card goes away on Undo, on switching to random mode, and on a reload, and "Hide this list" hides only the violations; a `view` delegate and a server without AI send no `/ai/providers` request. In `composer_lifecycle_test.dart`, test: `loadCount` grows on `load` (`'new'` and an existing post), on `reload`, and when `save()` meets a `412 version_conflict`, and not on a successful save; a generation that answers after such a conflict is dropped and the server's version stays.
- [ ] **Step 2: Run** `flutter test test/ui/ai/ test/ui/widgets/ai_draft_sheet_test.dart test/ui/widgets/ai_random_mode_test.dart test/ui/screens/composer_screen_test.dart test/state/composer_lifecycle_test.dart`. Expected: FAIL.
- [ ] **Step 3: Implement** ARB keys + `flutter gen-l10n`, `loadCount`, `ai_generate_helpers.dart`, `ai_draft_sheet.dart`, `ai_random_mode.dart`, and wire into `ComposerScreen` and `router.dart`.
- [ ] **Step 4: Run** the tests above plus `flutter test test/state/composer_state_test.dart test/state/open_composer_test.dart test/ui/compose/leave_guard_test.dart test/ui/no_platform_ids_test.dart test/ui/l10n_test.dart && flutter analyze`. Expected: PASS.
- [ ] **Step 5: Commit** `feat(mobile): add composer AI draft sheet and random mode`.

---

### Task 4: D6c-1 access matrix

**Files:**
- Create: `mobile/test/ui/screens/d6c1_access_test.dart` (follow `d6b_access_test.dart`)
- Modify: any screen/route if an access check fails

**Interfaces:**
- Matrix test across all 5 callers (`owner`, `view`, `edit`, `publish`, and limited `publish` delegate):
  - AI providers list: owner CRUD; `edit` and `publish` read-only; `view` sees the needs-edit text and no link.
  - Owner-only routes (`/profile/ai/new`, `/profile/ai/history`, `/profile/ai/:id`) redirect every delegate to `/profile/ai`.
  - `store_ai_prompts`: a self preference, shown to every caller while AI is available.
  - Composer AI sheet and random mode: `edit` and above, hidden for `view`; the limited delegate is offered only accounts inside their limit.
  - Every caller again with presets answering `404`: no AI UI anywhere.

- [ ] **Step 1: Write `d6c1_access_test.dart`** covering the full matrix above.
- [ ] **Step 2: Run** `flutter test test/ui/screens/d6c1_access_test.dart`. Expected: PASS if all gates hold; fix any failing gate in its owning screen/route.
- [ ] **Step 3: Run** `flutter test test/ui/screens/d6c1_access_test.dart test/ui/no_platform_ids_test.dart test/ui/l10n_test.dart && flutter analyze`. Expected: PASS.
- [ ] **Step 4: Commit** `test(mobile): add D6c-1 five-caller access matrix`.

---

## Finishing the branch

Done once by whoever runs the plan, after Task 4 and the final review. Never inside a subagent task.

- [ ] **Step 1: Run the full mobile gate** from `mobile/` in PowerShell:
  ```powershell
  dart format --output=none --set-exit-if-changed lib/main.dart lib/data lib/state lib/ui test integration_test
  flutter analyze
  flutter test
  flutter build apk --debug --flavor development --dart-define-from-file=config/development.json
  ```
  Expected: all four exit 0.
- [ ] **Step 2: Write `docs/plans/2026-12-29-d6c1-ai-drafting-verification-done.md`** with the human checks (item, why an agent cannot do it, trigger):
  1. On an Android device or emulator against the dev stack (`cargo dev` / dev compose with mock agent and Papercut) with a real AI provider key: add the provider from a preset, confirm the post-create test runs once and shows the model count, change its address to a wrong one and back and confirm each change is tested, set a typed model ID as the default, open the composer with two mock accounts, draft with AI from the sheet, test "Undo AI draft", try random mode (`Let AI write it`), save and publish; check Generation history with `store_ai_prompts` on and off; confirm an `edit` delegate can draft using the owner's provider without seeing keys, test, or history. In random mode, attach a photo and confirm it is still on the saved post. Trigger: before merging D6c-1.
  2. Walk every D6c-1 screen (AI providers, add/detail/history, Composer AI sheet & random mode) in light and dark on a phone and at >= 600px, checking contrast, 48px touch targets, overflow, and RTL mirroring. Trigger: before merging D6c-1.
- [ ] **Step 3: Update docs.** Update `AGENTS.md` ("Project state": record D6c-1) and `docs/contracts/03. publishing roadmap.md` (add an "As built (D6c-1)" note under Phase D6: AI availability & providers, generation history, composer AI sheet & random mode).
- [ ] **Step 4: Write `docs/plans/2026-12-29-d6c1-ai-drafting-deferred.md`** only if an issue truly cannot be fixed in this slice. Do not list D6d items already assigned in the D6 spec.
- [ ] **Step 5: Commit** `docs(plans): record D6c-1 verification and as-built notes`.

---

## Verification

- All D6c-1 unit, widget, LTR/RTL, access matrix, OpenAPI enum completeness (`AiFailureReasonDto`, `AiModeDto`, `AiGenerationOutcomeDto`), and `no_platform_ids` (platforms + AI preset keys) tests pass.
- `dart format`, `flutter analyze`, `flutter test`, and the development debug APK build succeed.
