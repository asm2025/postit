# D6c-2 Mobile contacts and email campaigns Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** The second third of the D6c slice: a mobile user manages contacts, lists, and suppressions (without CSV import/export), and edits plain-text email campaigns or views read-only server-rendered previews of web-authored email documents, with an audience picker and owner test send.

**Architecture:** All work lives inside `mobile/` with zero backend changes and zero new pub dependencies, in the existing `data/` -> `state/` -> `ui/` layers. A hand-written raw-map PATCH wrapper uses `PatchField<T>` where the generated model drops explicit `null` (`UpdateContactRequest`); `EmailTargetSection` plugs into D6b's `TargetOverrideSection.directContentBuilder` hook; the preview shows the server's own rendering as native text.

**Tech Stack:** Flutter 3.50.1, Dart ^3.14.0, Riverpod 3, go_router 18, Dio 5, `shared_preferences`, `intl`, `lucide_icons_flutter`, `timezone`, `url_launcher` (no new dependencies).

**Spec:** `docs/specs/2026-12-27-d6-mobile-publishing-ui-design.md` (read with `docs/contracts/03. publishing roadmap.md` Phases D2, C1, C2, D4c, D4d, and D6, "As built (D4c)" and "As built (D4d)", and `docs/design/system/README.md`, `components/MobileApp/README.md`, `components/MobileApp/preview.html`).

**Order:** needs `2026-12-29-d6c1-ai-drafting.md` merged (`ApiError.limit` and `ApiError.reason`, the harness's `aiPresets`). Independent of `2026-12-29-d6c3-first-run-setup.md`.

**Work branch:** `feat/mobile-contacts-email`. Every subagent dispatch names it.

## Global Constraints

- US English in code, ARB keys, copy, docs, and commits.
- Run Flutter commands from `mobile/` in PowerShell:
  - `flutter gen-l10n` after editing `mobile/lib/l10n/app_en.arb`
  - `dart format --output=none --set-exit-if-changed lib/main.dart lib/data lib/state lib/ui test integration_test`
  - `flutter analyze`
  - `flutter test <paths>` for the files a task names, plus every existing test file covering a file the task changed. Any task that edits `app_en.arb` also runs `test/ui/l10n_test.dart`. No task runs the whole suite; it runs once in "Finishing the branch".
- Never edit `mobile/lib/api/` by hand.
- No platform ID literal and no AI preset key literal (`gemini`, `openai`, `anthropic`, `openrouter`, `routellm`, `minimax`, `moonshot`, `nvidia`, `deepseek`, `zai`, `ollama`, `llamacpp`, `vllm`, `lmstudio`) in `mobile/lib/` outside tests; `mobile/test/ui/no_platform_ids_test.dart` must stay green (it also refuses `== 'email'` and `case 'email':` anywhere in `lib/`, a form field's name included: look names up in a map). Preset names, guide links, notes, and local availability come from `GET /api/v1/ai/presets`; direct/email behavior comes from `AgentDescriptor.kind == AgentKind.direct` and `FormatId.htmlEmail`, never from a platform ID.
- **No contact data on disk or in logs.** Contact details stay in memory only (never `SharedPreferences`, logs, or route paths other than IDs).
- **Long-running route timeout.** Dio defaults to a 30s `receiveTimeout` (`dio_factory.dart`), while the server allows 120s for `test-email`. That call passes `Options(receiveTimeout: const Duration(seconds: 130))`.
- **Generated enums are sealed classes.** `FooDto` has `FooDtoKnown(value)` and `FooDtoUnknown(rawValue)`; the Dart enum with `.values` is `FooDtoValue`. There is no `FooDto.values`. Every label, tone, and icon function handles the unknown case with a generic fallback.
- **Generated free-form objects are wrappers, not maps.** `ContactDto.fields` (`ContactDtoFields`), `CreateContactRequest.fields` (`CreateContactRequestFields`), and `EmailPreviewRequest.options` (`EmailPreviewRequestOptions`) hold their map in `.additionalProperties`.
- **Count characters as the server does.** Limits are code points (`chars().count()` in Rust): use `measureText(text, TextMeasure.codePoints)` from `mobile/lib/ui/compose/text_measure.dart`. Never use `text.length` (UTF-16 units), `text.characters.length`, or `TextField.maxLength` (both graphemes) for a server limit.
- **The web app is the behavioral reference.** Each task names the web files it ports and their tests. Read them first. Where this plan is silent, do what the web does; where they differ, this plan wins.
- **User content keeps its own direction.** Display contact emails/names/tags/custom fields, list names, and email subjects/preheaders with `AutoDirectionText` (or `isolate` inside translated sentences), and set `textDirection: contentDirection(text)` on free-text inputs. An email document preview follows its `EmailDocument.language` direction (`en-US` -> LTR), regardless of app direction.
- **Non-goals:** no email block editor, contact CSV import, or contact CSV export.
- **Avoid Riverpod cycles and paused-tab surprises.** `apiDioProvider` never reads a provider that depends on `apiDioProvider`. Workspace-scoped providers watch `activeWorkspaceOwnerIdProvider`.
- Touch targets >= 48px; motion respects `MediaQuery.disableAnimationsOf(context)`; test direction-sensitive widgets/screens in both `TextDirection.ltr` and `TextDirection.rtl`, and gate-sensitive screens across all 5 access levels (`owner`, `view`, `edit`, `publish`, limited account scope).
- Commit trailer: `Co-Authored-By: <model that did the work> <noreply@anthropic.com>`.

## Review Focus

1. **Clearing nullable PATCH fields and enforcing contact rules:** `UpdateContactRequest` carries `includeIfNull: false`, so clearing `first_name`, `last_name`, or `locale` must send explicit JSON `null` via raw maps; names and custom field values stop at 256 code points; a delegate trying to subscribe an owner-unsubscribed contact sees the `owner_only` explanation; `409 contact_limit_exceeded` displays `error.limit`. (Tasks 1, 2)
2. **Contacts the mail system locked:** a `bounced` or `complained` contact opens for editing without a status picker, and saving another field never sends `status`; untouched custom fields keep their JSON type. (Task 2)
3. **Suppressions:** only the owner sees Remove, and only on `bounced` entries; every other entry explains why it stays. (Task 2)
4. **Web-authored vs plain-text email targets and clean initial state:** opening a post with an email target never dispatches `SetOverride` (`isComposerDirty` stays `false`); a web-authored `EmailDocument` (any heading, image, button, divider, or raw HTML block) stays strictly read-only and unmodified on mobile while still allowing audience editing, server preview (`429` pause, `422 reason == 'account_disconnected'`), owner test send, and publishing; an AI-drafted text-only email (`blocks.every((b) => b is EmailTextBlock)`) stays editable on mobile. (Task 3)
5. **Preview under the rate limit:** a `429` keeps the last preview, says how long it waits, and then shows the latest text without another edit. (Task 3)

## Deferred items pulled in

- None. Every `docs/plans/*-deferred.md` file was checked: all D6-triggered entries (B3 CSV import, B4 media streaming, B6 delegation PATCH, C1/C2 DNS findings mobile half, C3 connection guide mobile half) were resolved in D6a and D6b.

## Decisions taken in this plan

- **Routes** under `/profile`: `/profile/contacts` (Contacts list, optional `?list=<id>`), `/profile/contacts/lists` (Contact lists), `/profile/contacts/suppressions` (Suppressions), `/profile/contacts/:id` (Contact detail; declared after the fixed `lists` and `suppressions` segments). The last three are child routes of `/profile/contacts`, so Back returns to the contacts, and `ContactsScreen` stays mounted beneath them. Open them with `context.go`, never `push`: `go` rebuilds the parent with the child's URL, so its `?list=` is gone while a child is open and the same list tapped again arrives as a change. Every access level may open them; `view` reads only.
- **Workspace switch:** `_keepOnSwitch` in `mobile/lib/ui/workspace_paths.dart` adds `/profile/contacts`, `/profile/contacts/lists`, and `/profile/contacts/suppressions`. `locationAfterSwitch` strips both `post` and `list` query parameters so `/profile/contacts?list=<id>` never filters workspace B by a list of workspace A. `/profile/contacts/:id` goes to `/home`.
- **Email preview without a WebView:** this plan adds zero new pub dependencies. `POST /api/v1/accounts/{id}/email-preview` returns `EmailPreviewDto { subject, preheader, html, text, violations }` produced by the server's `DirectSender::preview` renderer (sample contact Alex Rivera, footer, unsubscribe line, all blocks including derived plain text of headings/images/buttons/raw HTML). `EmailPreviewCard` renders `preview.subject`, `preview.preheader`, and `preview.text` in a native Flutter framed card with `Directionality(textDirection: emailDirection(doc.language))` plus `ViolationList` for `preview.violations` (and a note when the document has rich blocks that recipients receive the full HTML layout). This avoids WebView security/CSP surface and works identically on Android, iOS, and widget tests.
- **Plain-text vs web-authored email detection:** an `EmailDocument` is editable on mobile when absent or when `blocks.every((b) => b is EmailTextBlock)` (which includes single-block mobile emails and multi-paragraph AI-drafted emails from `backend/crates/drafter/src/output.rs`). Multiple text blocks join with `'\n\n'` in the body field and save back as a single `EmailTextBlock` only once edited; opening an untouched document never writes to the override. Any document containing `EmailHeadingBlock`, `EmailImageBlock`, `EmailButtonBlock`, `EmailDividerBlock`, or `EmailHtmlBlock` renders read-only on mobile. A stored email the app cannot read (`EmailBlock.fromJson` throws on a block type a newer server added) is never treated as absent: absent is editable, unreadable is read-only. Today such a post already stops at the composer's load error, because `PostDto.fromJson` parses the same document; the helpers keep the two cases apart so that no later change to loading can turn the email into an empty editor that overwrites it.

## File Structure

| Area | Files |
|---|---|
| Contacts data, state & screens | `mobile/lib/data/repositories/contacts_repository.dart`, `mobile/lib/state/contacts.dart`, `mobile/lib/ui/widgets/{code_point_limit_formatter,contact_form_sheet}.dart`, `mobile/lib/ui/screens/{contacts,contact_detail,contact_lists,suppressions}_screen.dart` |
| Email targets & preview | `mobile/lib/data/repositories/accounts_repository.dart`, `mobile/lib/ui/email/email_document_helpers.dart`, `mobile/lib/state/email_preview.dart`, `mobile/lib/ui/widgets/{audience_picker,email_preview_card,email_target_section}.dart` |
| Integration & routing | `mobile/lib/ui/{router,workspace_paths,labels}.dart`, `mobile/lib/ui/widgets/violation_list.dart`, `mobile/lib/ui/screens/{composer,home,profile}_screen.dart`, `mobile/lib/l10n/app_en.arb` |

---

### Task 1: Contacts, contact lists, and suppressions repository & state

**Files:**
- Create: `mobile/lib/data/repositories/contacts_repository.dart`, `mobile/lib/state/contacts.dart`
- Modify: `mobile/lib/ui/labels.dart` (`contactStatusLabel`, `contactStatusTone`, `suppressionReasonLabel`), `mobile/lib/l10n/app_en.arb`, `mobile/test/ui/l10n_test.dart`
- Test: `mobile/test/data/repositories/contacts_repository_test.dart`, `mobile/test/state/contacts_state_test.dart`, `mobile/test/ui/labels_test.dart`

**Port from:** `web/src/features/contacts/{queries,contactsServer}.ts`.

**Interfaces:**
- Consumes: `PatchField` / `writePatchField` (D6b), `apiDioProvider`, `activeWorkspaceOwnerIdProvider`, `ContactsClient`.
- Produces in `contacts_repository.dart`:
  - `class ContactsRepository(Dio dio)`:
    - `Future<PageContactDto> list({String? listId, String? tag, ContactStatusDto? status, String? q, int page = 1, int pageSize = 20})`
    - `Future<ContactDto> get(String id)`
    - `Future<List<ContactListDto>> listsOf(String id)` (`GET /api/v1/contacts/$id/lists`)
    - `Future<ContactDto> create(CreateContactRequest body)`
    - `Future<ContactDto> update(String id, {PatchField<String> firstName = const PatchField.keep(), PatchField<String> lastName = const PatchField.keep(), PatchField<String> locale = const PatchField.keep(), String? consentSource, DateTime? consentAt, ContactStatusDto? status, List<String>? tags, Map<String, Object?>? fields})` — sends raw JSON map to `PATCH /api/v1/contacts/$id` via `writePatchField` so clearing `first_name`, `last_name`, or `locale` sends explicit JSON `null`.
    - `Future<void> delete(String id)`
    - `Future<PageContactListDto> listContactLists({int page = 1, int pageSize = 20})`
    - `Future<List<ContactListDto>> allContactLists()` (pages through all pages, `pageSize: 100`, matching `allActiveCampaignsProvider`).
    - `Future<ContactListDto> createList(String name)`
    - `Future<ContactListDto> renameList(String id, String name)`
    - `Future<void> deleteList(String id)`
    - `Future<void> addMember(String listId, String contactId)`
    - `Future<void> removeMember(String listId, String contactId)`
    - `Future<PageSuppressionDto> listSuppressions({int page = 1, int pageSize = 20})`
    - `Future<void> deleteSuppression(String id)`
    - No CSV import or export methods (web-only per spec).
- Produces in `state/contacts.dart`:
  - `contactsRepositoryProvider` (workspace-scoped), `ContactsQuery` (value-equality filter: `q`, `listId`, `tag`, `status`), `contactsListProvider(ContactsQuery)` (paginated with `refresh()` and `loadMore()`), `contactDetailProvider(id)`, `contactListsOfProvider(id)`, `contactListsProvider` (paginated), `allContactListsProvider`, `suppressionsProvider` (paginated).
  - Refreshing, because tab branches stay alive: `void refreshContacts(WidgetRef ref, {bool contactDeleted = false})` invalidates `contactsListProvider`, `contactDetailProvider`, `contactListsOfProvider`, `contactListsProvider`, `allContactListsProvider` (the composer's audience picker reads it), and `suppressionsProvider`, whole families at a time. Every successful change calls it: contact create, update, and delete; list create, rename, and delete; membership add and remove; suppression removal, which also changes the contact's status. After a contact delete, `contactDeleted: true` leaves out `contactDetailProvider` and `contactListsOfProvider`, so the page that is closing does not reload into a `404`.
- Produces in `labels.dart`:
  - `contactStatusLabel(BuildContext, ContactStatusDto)` + `contactStatusTone(ContactStatusDto)` (`subscribed` -> `success`, `unsubscribed` -> `muted`, `bounced` -> `warning`, `complained` -> `danger`).
  - `suppressionReasonLabel(BuildContext, SuppressionReasonDto)` (`unsubscribed`, `bounced`, `complained`, `manual`).

- [ ] **Step 1: Write failing tests.** In `contacts_repository_test.dart` (`ScriptedAdapter`), test: `list` sends `q`, `list_id`, `tag`, `status`; `listsOf` calls `/api/v1/contacts/$id/lists`; `update` omits `PatchField.keep()` fields and sends explicit `"first_name": null`, `"last_name": null`, `"locale": null` for `PatchField.clear()`; `allContactLists` fetches multiple pages; `addMember`/`removeMember`/`deleteSuppression` hit exact routes. In `contacts_state_test.dart`, test workspace switch invalidates contacts, lists, and suppressions providers, and `refreshContacts` reloads every watched contacts provider, `allContactListsProvider` included, and with `contactDeleted: true` leaves the detail and its lists alone. In `labels_test.dart` and `l10n_test.dart`, add OpenAPI completeness checks for `ContactStatusDto` (`contact_status_<code>`) and `SuppressionReasonDto` (`suppression_reason_<code>`) plus unknown-value fallbacks.
- [ ] **Step 2: Run** `flutter test test/data/repositories/contacts_repository_test.dart test/state/contacts_state_test.dart test/ui/labels_test.dart test/ui/l10n_test.dart`. Expected: FAIL.
- [ ] **Step 3: Implement** ARB keys + `flutter gen-l10n`, `contacts_repository.dart`, `state/contacts.dart`, and `labels.dart`.
- [ ] **Step 4: Run** the tests above plus `flutter analyze`. Expected: PASS.
- [ ] **Step 5: Commit** `feat(mobile): add contacts, lists, and suppressions repository and state`.

---

### Task 2: Contacts, contact lists, and suppressions screens

**Files:**
- Create: `mobile/lib/ui/widgets/code_point_limit_formatter.dart`, `mobile/lib/ui/widgets/contact_form_sheet.dart`, `mobile/lib/ui/screens/contacts_screen.dart`, `mobile/lib/ui/screens/contact_detail_screen.dart`, `mobile/lib/ui/screens/contact_lists_screen.dart`, `mobile/lib/ui/screens/suppressions_screen.dart`
- Modify: `mobile/lib/ui/router.dart` (`/profile/contacts`, `/profile/contacts/lists`, `/profile/contacts/suppressions`, `/profile/contacts/:id`), `mobile/lib/ui/workspace_paths.dart` (keep `/profile/contacts`, `/profile/contacts/lists`, `/profile/contacts/suppressions`; strip `list` query param in `locationAfterSwitch`), `mobile/lib/ui/screens/{profile,home}_screen.dart` (Contacts link), `mobile/lib/l10n/app_en.arb`
- Test: `mobile/test/ui/widgets/code_point_limit_formatter_test.dart`, `mobile/test/ui/screens/contacts_screen_test.dart`, `mobile/test/ui/screens/contact_detail_screen_test.dart`, `mobile/test/ui/screens/contact_lists_screen_test.dart`, `mobile/test/ui/screens/suppressions_screen_test.dart`, `mobile/test/ui/workspace_paths_test.dart`

**Port from:** `web/src/features/contacts/{ContactsPage,ContactPage,ContactDialog,ListsPage,ListMembers,SuppressionsPage}.tsx` and their tests (skip `import/` and `ExportButton.tsx`).

**Interfaces:**
- Consumes: D6c-1 (`ApiError.limit`), Task 1 (`ContactsRepository`, `contactsListProvider`, `contactDetailProvider`, `contactListsOfProvider`, `contactListsProvider`, `allContactListsProvider`, `suppressionsProvider`, `refreshContacts`, `contactStatusLabel`, `contactStatusTone`, `suppressionReasonLabel`), `validationSchedulerProvider` (300ms search debounce seam), `workspaceAccessProvider`, `zoneProvider`, `StatusBadge`, `AutoDirectionText`, `confirmAction`.
- Produces (every successful write on these screens calls `refreshContacts`):
  - `const mergeValueMaxChars = 256; const contactSearchMaxChars = 100;` (code points)
  - `class CodePointLimitFormatter extends TextInputFormatter` in `mobile/lib/ui/widgets/code_point_limit_formatter.dart`: `CodePointLimitFormatter(int max)` cuts the text after `max` code points, never inside a surrogate pair. Names, custom field values, and the search field use it in place of `maxLength`.
  - `showContactFormSheet(BuildContext, {ContactDto? existing}) -> Future<ContactDto?>`:
    - Create mode: email (required, LTR, hint "If this address is already a contact, its details are updated"), first name & last name (max 256 chars), locale, consent source (required), optional consent date picker, tags chip editor, custom fields key/value rows (each value max 256 chars). The picked consent day is sent as `DateTime.utc(y, m, d)`, and an edit prefills it from `consentAt.toUtc()`, so no time zone moves it by a day.
    - Edit mode: email displayed read-only; sends only what changed, and closes without a request when nothing did. First name/last name/locale send `PatchField.clear()` when cleared. `fields` is sent only when a row changed, a value that is not a string shows as `jsonEncode(value)` (here and on the detail screen), and an untouched row keeps its original JSON value, because `PATCH` replaces the whole map and a number must not turn into a string. A blank consent source leaves the stored one.
    - Status: a picker (`subscribed` / `unsubscribed`) only when the contact is one of those two; selecting `unsubscribed` displays "postit will not email this address again until you set it back to subscribed". A `bounced`, `complained`, or unknown status shows its label and "The mail system set this status, so it can't be changed here." with no picker, and the patch never carries `status`.
    - Error handling: `409 contact_limit_exceeded` displays `error.limit` when set; `403 owner_only` when subscribing shows "Only the owner can subscribe a contact the owner unsubscribed."; `409 status_not_settable` and `409 suppressed` show their translated messages; `422 validation_failed` marks the input that a `Map<String, ...>` keyed by API field name gives for `error.field`, never an `==` or `case` on the name (`no_platform_ids_test.dart`); a field without an input shows as the form's error.
  - `ContactsScreen({String? initialListId})` (`/profile/contacts?list=...`): takes the list filter from `initialListId` in `initState` and again in `didUpdateWidget` whenever it changes to a non-null value, because the screen is already mounted when a list is tapped on `/profile/contacts/lists`; sub-navigation chips for Contacts / Lists / Suppressions, search input (`q`, max 100 chars, debounced 300ms via `validationSchedulerProvider`), list filter dropdown (the list ID may not be in `allContactListsProvider`: while the lists load the dropdown is disabled, and a list missing once they are loaded, such as one just deleted, clears the filter), status filter chips, tag filter input (max 100 chars, trimmed, the same 300ms debounce); while a list filters, a header "Members of <name>" with its member count and "Show all contacts", which clears the filter (`ListMembers.tsx`); list rows with email & name (`AutoDirectionText`), `StatusBadge`, tags; pull-to-refresh + pagination; "Add contact" button (`atLeast(edit)`), opening `/profile/contacts/${created.id}` on create; NO CSV import or export actions.
  - `ContactDetailScreen({required String id})` (`/profile/contacts/:id`): facts (email, names, locale, status, consent source/date in `zoneProvider`, tags, custom fields, and when the status changed, the contact was created, and it was last updated), a "not found" message with a link to `/profile/contacts` on `404`, "Edit" button (`edit`), Lists card (`contactListsOfProvider(id)`) with Add list picker & Remove icon (`edit`), Delete behind `confirmAction` (`edit`), which returns to `/profile/contacts`.
  - `ContactListsScreen` (`/profile/contacts/lists`): paginated list with name (`AutoDirectionText`) and member count; Create / Rename dialogs (`edit`); Delete behind `confirmAction` ("Contacts stay; they just leave the list."); tapping a list opens `/profile/contacts?list=${list.id}`.
  - `SuppressionsScreen` (`/profile/contacts/suppressions`): paginated entries showing email (`AutoDirectionText`) or "Address not kept", `suppressionReasonLabel`, timestamp in `zoneProvider`. Remove button ONLY when `entry.reason == SuppressionReasonDto.bounced && access.own`, behind `confirmAction`; a delegate sees "Only the workspace owner can remove this." on a bounced entry instead. Non-bounced entries show plain-language explanation ("Only the contact can opt back in." / "Complaints cannot be removed." / "Set the contact back to subscribed to email them again."). Shows `error_suppression_not_removable` on 409.

- [ ] **Step 1: Write failing tests.** In `code_point_limit_formatter_test.dart`, test 256 code points kept, the 257th cut, emoji counted as code points, and no split surrogate pair. In `contacts_screen_test.dart`, test: debounced `q` search (100-char limit), list/status/tag filters, `initialListId` from `?list=` on first open, typing a tag sends one request after 300ms, the list header shows the name and count and clears the filter, a filter on a list that was just deleted clears without an exception, tapping a list on the Lists screen filters the already mounted contacts by it, and so does tapping a second list, or the same one after its filter was cleared, create contact requires consent source and shows update-if-exists hint, `409 contact_limit_exceeded` displays `limit`, `view` delegate cannot add, no Import/Export controls exist, and LTR/RTL. In `contact_detail_screen_test.dart`, test: shows contact's lists from `GET /contacts/:id/lists`, add/remove list membership, edit clears `first_name` sending explicit `null`, email is read-only, setting `unsubscribed` shows warning, delegate subscribing sees `owner_only` message, 256-char cap enforced on names/custom fields, a `bounced` and a `complained` contact opens the form without a status picker and saves a name change without `status`, changing only a name sends neither `fields` nor `status`, a numeric custom field stays a number when another row changes, an object value shows as JSON, a consent day picked in a zone behind and ahead of UTC is sent and shown again as that day, a `422` on the email field marks the email input, a `404` shows "not found", a saved edit shows on the contacts list without a pull to refresh, Delete confirms, returns to the list without the contact, and sends no further `GET` for it, and `view` is read-only. In `contact_lists_screen_test.dart`, test: create, rename, delete confirmation wording, each of them reloading an already loaded `allContactListsProvider`, tap navigates to `/profile/contacts?list=:id`, `view` read-only. In `suppressions_screen_test.dart`, test: "Address not kept" fallback, Remove only for `bounced` and owner, non-bounced explanations, `409 suppression_not_removable`, a removal reloads the contacts list, delegate sees no Remove. Update `workspace_paths_test.dart` (`locationAfterSwitch` strips `list` param and keeps the three contact list paths).
- [ ] **Step 2: Run** `flutter test test/ui/widgets/code_point_limit_formatter_test.dart test/ui/screens/contacts_screen_test.dart test/ui/screens/contact_detail_screen_test.dart test/ui/screens/contact_lists_screen_test.dart test/ui/screens/suppressions_screen_test.dart test/ui/workspace_paths_test.dart`. Expected: FAIL.
- [ ] **Step 3: Implement** ARB keys + `flutter gen-l10n`, `ContactFormSheet`, all four screens, routes, workspace paths, and Profile/Home links.
- [ ] **Step 4: Run** the tests above plus `flutter test test/ui/screens/profile_screen_test.dart test/ui/screens/home_screen_test.dart test/ui/no_platform_ids_test.dart test/ui/l10n_test.dart && flutter analyze`. Expected: PASS.
- [ ] **Step 5: Commit** `feat(mobile): add contacts, contact lists, and suppressions screens`.

---

### Task 3: Email target editor, read-only web-document preview, audience picker, and test send

**Files:**
- Create: `mobile/lib/ui/email/email_document_helpers.dart`, `mobile/lib/state/email_preview.dart`, `mobile/lib/ui/widgets/audience_picker.dart`, `mobile/lib/ui/widgets/email_preview_card.dart`, `mobile/lib/ui/widgets/email_target_section.dart`
- Modify: `mobile/lib/data/repositories/accounts_repository.dart` (`previewEmail`, `testEmail` with 130s `receiveTimeout`), `mobile/lib/ui/screens/composer_screen.dart` (pass `directContentBuilder` to `TargetOverrideSection`), `mobile/lib/ui/widgets/violation_list.dart` (readable labels for `email.subject`, `email.preheader`, the whole-document `email.blocks`, and one block, `^email\.blocks\[(\d+)\](?:\..+)?$`, since the renderer also names a part of it: `.text`, `.html`, `.link`, `.label`, `.url`), `mobile/lib/l10n/app_en.arb` (`target_direct_placeholder` still says "Email content arrives in a later version."; it now shows only for a direct account without `html_email`, so it becomes "This account's content can't be edited in the app yet.")
- Test: `mobile/test/ui/email/email_document_helpers_test.dart`, `mobile/test/state/email_preview_test.dart`, `mobile/test/ui/widgets/audience_picker_test.dart`, `mobile/test/ui/widgets/email_target_section_test.dart`, `mobile/test/data/repositories/accounts_repository_test.dart` (all new)

**Port from:** `web/src/features/email/{EmailPreview,TestSendButton,AudiencePicker}.tsx`, `web/src/features/email/{queries,blocks}.ts`, and their tests (`EmailEditor.tsx` stays web-only).

**Interfaces:**
- Consumes: D6c-1 (`ApiError.reason`), Task 1 (`allContactListsProvider`), `ComposerState`/`TargetOverride`/`SetOverride` (D6b), `brandProfileProvider` (D6b), `effectiveFormats` (D6b), `ViolationList` (D6b), `workspaceAccessProvider`, `clockProvider`, `validationSchedulerProvider`.
- Produces in `accounts_repository.dart`:
  - `Future<EmailPreviewDto> previewEmail(String id, {required EmailDocument email, Map<String, Object?> options = const {}})` (`POST /api/v1/accounts/$id/email-preview`).
  - `Future<void> testEmail(String id, {required EmailDocument email})` (`POST /api/v1/accounts/$id/test-email`, passing `Options(receiveTimeout: testEmailTimeout)` with `const testEmailTimeout = Duration(seconds: 130)`).
- Produces in `email_document_helpers.dart`:
  - `EmailDocument? parseEmailFromPatch(Map<String, Object?> patch)` (returns `null` if absent or unreadable; `hasUnreadableEmail` tells the two apart).
  - `bool hasUnreadableEmail(Map<String, Object?> patch)` (`patch['email'] != null && parseEmailFromPatch(patch) == null`).
  - `bool hasRichBlocks(EmailDocument doc)` (`doc.blocks.any((b) => b is! EmailTextBlock)`).
  - `bool isMobileEditableEmail(Map<String, Object?> patch)`: takes the patch, not the document, so an unreadable email cannot pass for an absent one. `false` when `hasUnreadableEmail(patch)`, else `true` when the email is absent or has no rich blocks.
  - `String plainBodyOf(EmailDocument? doc)` (joins `EmailTextBlock.text` with `'\n\n'`).
  - `EmailDocument buildPlainTextEmail({required String subject, String? preheader, required String body, required EmailLanguage language})`: an empty `preheader` becomes `null` and any other is kept as typed, never trimmed, as `EmailEditor.tsx` does: trimming on each edit would take away the space the user just typed; `blocks` holds `[EmailTextBlock(text: body)]` when `body.isNotEmpty`, else `[]`.
  - `EmailLanguage defaultEmailLanguage(BrandProfileDto? brand)`: the `EmailLanguageValue` whose `value` equals `brand?.defaultLanguage`, as an `EmailLanguage`, else `EmailLanguage.enUs`. A tag the app does not know is never written into a new document.
  - `TextDirection emailDirection(EmailLanguage language)`: `Bidi.isRtlLanguage(language.toJson())` from `intl` decides, so `EmailLanguageUnknown` (a language a newer server added) works too.
- Produces in `state/email_preview.dart`:
  - `const emailPreviewDelay = Duration(milliseconds: 600);`
  - `emailPreviewSchedulerProvider` (defaults to `validationSchedulerProvider`, injectable in tests).
  - `EmailPreviewState { EmailPreviewDto? preview, bool loading, Object? error, int pausedSeconds, bool stale }`.
  - `EmailPreviewController` (autoDispose family keyed by `(Object token, String accountId)`, watching `activeWorkspaceOwnerIdProvider`): debounced `schedulePreview(EmailDocument doc, Map<String, Object?> options)` + immediate `refreshNow(...)`; drops out-of-order responses; `429 rate_limited` keeps previous `preview`, surfaces `pausedSeconds` from `retryAfter`, and pauses auto-requests until elapsed, then sends one request by itself for the latest document and options (none when they are the ones already shown); only a `422 validation_failed` with violations marks `stale: true`, keeping the previous `preview` dimmed; every other error, a `422` without violations included, is stored in `error` and leaves the preview as it is.
- Produces in `audience_picker.dart`:
  - `AudiencePicker({required List<String> selectedListIds, required List<String> tags, required bool editable, List<Violation> violations = const [], required void Function(List<String> lists, List<String> tags) onChanged})`: checkboxes over `allContactListsProvider` with member counts (required label; empty state "Create a contact list first" button opening `/profile/contacts/lists` with a plain `context.go` for `edit`: the New tab keeps the draft, so there is no discard prompt), plus optional tag filter chips. It shows the violations whose path is `options.lists` or `options.tags` beside the inputs, so a missing audience is named where it is fixed.
- Produces in `email_target_section.dart` & `email_preview_card.dart`:
  - `EmailTargetSection({required Object composerToken, required AccountDto account, required AgentDescriptor platform, required ComposerState state, List<Violation> violations = const [], required void Function(TargetOverride?) onChanged})` (`violations`: this target's, from the composer's validation, handed on to `AudiencePicker`):
    - Always renders `AudiencePicker` reading/writing `options['lists']` and `options['tags']` (omitting each when empty) while preserving every other key in `override.options` (`open_tracking`, etc.). When that leaves both `patch` and `options` empty, calls `onChanged(null)`, so ticking and unticking a list leaves the composer clean.
    - Checks whether `effectiveFormats(account, platform)` declares `FormatId.htmlEmail`. If NOT, renders `l.target_direct_placeholder` under `AudiencePicker`.
    - If `htmlEmail` is declared:
      - Editable mode (`isMobileEditableEmail(override.patch)`): Subject (required), Preheader (optional), and Body (multiline), each a `TextField` with `textDirection: contentDirection(text)`, language selector hidden while `EmailLanguageValue.values.length <= 1`; an edit keeps the document's own language. When `doc == null`, displays empty inputs WITHOUT calling `onChanged` (opening a post with an email target never dirties the composer); the first edit writes the complete `EmailDocument` into `override.patch['email']`. Until then there is no preview request, the preview card reads "Write the email to see its preview.", and "Send test email" is disabled. Read-only below `edit`.
      - Read-only mode (`doc != null && hasRichBlocks(doc)`): info banner explaining layout blocks are edited on the web while audience, preview, test send, and publish work here; never mutates `override.patch['email']`.
      - Unreadable mode (`hasUnreadableEmail(override.patch)`): a notice that this email needs a newer version of the app or the web to view and edit; no inputs, no preview, and no test send. `AudiencePicker` stays, and an audience change keeps `override.patch['email']` exactly as it is.
      - `EmailPreviewCard` (built only for `atLeast(edit)`, since the route needs it): stays mounted while the document is still absent, so it can tell a document that was there when it opened (previewed at once with `refreshNow`) from one the user starts typing (the first character included, 600ms after the last change with `schedulePreview`); renders `preview.subject`, `preview.preheader`, and `preview.text` inside `Directionality(textDirection: emailDirection(doc.language))` (dimmed when `stale`), rich-layout note when `hasRichBlocks(doc)`, `ViolationList` for `preview.violations`, `429` pause message, and renderer `422` violations. Any other error shows `messageFor(context, error)`, and a `422` without violations adds a line: the disconnected message when `error.reason == 'account_disconnected'`, else that the preview is unavailable.
      - "Send test email" button (owner only: `access.own`): disabled while sending (spinner), sends current `EmailDocument`, handles `204` ("Sent to your verified email address."), `409 email_address_missing`, `409 live_publish_disabled`, `409 test_send_refused` (with detail), `409 platform_disabled`, `503 platform_unavailable`, `408 request_timeout`, `422 credentials_invalid` (with link to `/profile/accounts/${account.id}`), `422 validation_failed` (violations), `429 rate_limited` (the wait when `(error.retryAfter?.inSeconds ?? 0) > 0`, else `messageFor`).

- [ ] **Step 1: Write failing tests.** In `email_document_helpers_test.dart`, test parsing, single-block build, multi-paragraph AI email editability, rich block detection (heading/image/button/divider/html), an absent email editable but one with an unknown block type unreadable and not editable, default language from brand profile (an unknown tag falls back to `en-US`), direction for `en-US`, an unknown LTR tag, and an unknown RTL tag, and a preheader ending in a space kept as typed. In `accounts_repository_test.dart`, verify `previewEmail` payload and `testEmail` 130s `receiveTimeout`. In `email_preview_test.dart`, test 600ms debounce, dropping stale answers, `429` keeping last preview and pausing, one request with the latest document when the pause ends after edits made during it, no request when nothing changed, `422` renderer violations dimming the previous preview, and a `422 account_disconnected`, a `422` with neither violations nor reason, and a `503` leaving it undimmed. In `violation_list_test.dart`, test the labels of `email.blocks`, `email.blocks[1]`, and `email.blocks[1].text`. In `audience_picker_test.dart`, test selecting lists and tags preserves `open_tracking`, an `option_required` on `options.lists` shows beside the lists while other violations do not, empty lists link opens `/profile/contacts/lists` without a discard prompt while the composer is dirty, `view` read-only, and LTR/RTL. In `email_target_section_test.dart`, test: opening untouched email target does NOT call `onChanged` (`isComposerDirty == false`), sends no preview request, and keeps "Send test email" disabled; ticking and unticking a list, and adding and removing a tag, leave `isComposerDirty == false`; editing subject/body writes single-block `EmailDocument`; typing the first characters of a new email sends one preview request, 600ms after the last, while an email already on the post is previewed at once; web-authored doc (e.g., heading + image + html) renders read-only banner and server preview without editing blocks; an email with an unknown block type shows the unreadable notice with no inputs, preview, or test send, and an audience change leaves its raw JSON unchanged; AI-drafted multi-text-block doc stays editable; `EmailPreviewCard` keeps `en-US` document LTR inside RTL app; Test send button is owner-only, guards double-tap, and renders each status/error message (`204`, `email_address_missing`, `live_publish_disabled`, `test_send_refused`, `credentials_invalid`, `request_timeout`, `429`); direct platform without `html_email` keeps placeholder under `AudiencePicker`. In `composer_screen_test.dart`, test that a post whose stored email has an unknown block type shows the load error with retry and sends no write.
- [ ] **Step 2: Run** `flutter test test/ui/email/ test/state/email_preview_test.dart test/ui/widgets/audience_picker_test.dart test/ui/widgets/email_target_section_test.dart test/data/repositories/accounts_repository_test.dart`. Expected: FAIL.
- [ ] **Step 3: Implement** ARB keys + `flutter gen-l10n`, `AccountsRepository` methods, helpers, `email_preview.dart`, widgets, `ViolationList` email labels, and `directContentBuilder` wiring in `ComposerScreen`.
- [ ] **Step 4: Run** the tests above plus `flutter test test/ui/screens/composer_screen_test.dart test/ui/widgets/target_override_section_test.dart test/ui/widgets/violation_list_test.dart test/ui/no_platform_ids_test.dart test/ui/l10n_test.dart && flutter analyze`. Expected: PASS.
- [ ] **Step 5: Commit** `feat(mobile): add email target editor, read-only preview, audience picker, and test send`.

---

### Task 4: D6c-2 access matrix

**Files:**
- Create: `mobile/test/ui/screens/d6c2_access_test.dart` (follow `d6b_access_test.dart`)
- Modify: any screen/route if an access check fails

**Interfaces:**
- Matrix test across all 5 callers (`owner`, `view`, `edit`, `publish`, and limited `publish` delegate):
  - Contacts list, detail, lists, and suppressions (`edit`+ can add/edit/delete contacts & lists & membership; `view` is read-only; only `owner` can remove `bounced` suppressions; no CSV import or export anywhere).
  - Email target (`AudiencePicker`, plain-text editor, read-only web-document preview, `email-preview` for `edit`+ inside account limit, `test-email` owner-only, out-of-scope email account not offered to limited delegate).

- [ ] **Step 1: Write `d6c2_access_test.dart`** covering the full matrix above.
- [ ] **Step 2: Run** `flutter test test/ui/screens/d6c2_access_test.dart`. Expected: PASS if all gates hold; fix any failing gate in its owning screen/route.
- [ ] **Step 3: Run** `flutter test test/ui/screens/d6c2_access_test.dart test/ui/no_platform_ids_test.dart test/ui/l10n_test.dart && flutter analyze`. Expected: PASS.
- [ ] **Step 4: Commit** `test(mobile): add D6c-2 five-caller access matrix`.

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
- [ ] **Step 2: Write `docs/plans/2026-12-29-d6c2-contacts-email-verification.md`** with the human checks (item, why an agent cannot do it, trigger):
  1. From the Android build, create a contact list, add and edit contacts (clearing an optional name), verify search and filters, check suppressions (bounce removal as owner, explanation on opt-out); compose a plain-text email campaign to that list, inspect the live preview, send a test email and verify it arrives in Papercut, then publish live; also open a rich block email authored on the web and confirm mobile shows the read-only preview banner and server preview without altering its blocks, while still allowing audience changes, test send, and publishing. Trigger: before merging D6c-2.
  2. Walk every D6c-2 screen (Contacts, detail, lists, suppressions, Email target & preview) in light and dark on a phone and at >= 600px, checking contrast, 48px touch targets, overflow, and RTL mirroring. Trigger: before merging D6c-2.
- [ ] **Step 3: Update docs.** Update `AGENTS.md` ("Project state": record D6c-2) and `docs/contracts/03. publishing roadmap.md` (add an "As built (D6c-2)" note under Phase D6: contacts, lists, and suppressions; plain-text and read-only web email targets with server preview and test send).
- [ ] **Step 4: Write `docs/plans/2026-12-29-d6c2-contacts-email-deferred.md`** only if an issue truly cannot be fixed in this slice. Do not list D6d items already assigned in the D6 spec.
- [ ] **Step 5: Commit** `docs(plans): record D6c-2 verification and as-built notes`.

---

## Verification

- All D6c-2 unit, widget, LTR/RTL, access matrix, OpenAPI enum completeness (`ContactStatusDto`, `SuppressionReasonDto`), and `no_platform_ids` tests pass.
- `dart format`, `flutter analyze`, `flutter test`, and the development debug APK build succeed.
