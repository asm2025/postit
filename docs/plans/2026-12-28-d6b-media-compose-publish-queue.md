# D6b Media, composer, publish, queue, and history Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** The second D6 slice: a mobile user uploads media from camera, gallery, or files (resuming across disconnects and app restarts), manages their media library, brand profile, and campaigns, composes a post in controlled mode with per-target overrides, generic options, live counter, and server validation with fixes and smaller-copy notices, publishes or schedules it through an explicit confirmation bottom sheet, follows it in Home, Queue, History, and Job detail with adaptive polling and delivery actions, as owner and as a `publish` delegate.

**Architecture:** All work lives inside `mobile/` with zero backend changes. Follow the existing `data/` -> `state/` -> `ui/` layers established in D6a: hand-written wrappers over `apiDioProvider` where generated Retrofit clients drop headers (`ETag`/`If-Match`), drop `null`s on PATCH (`PatchField<T>`), or cannot stream file bytes (`MediaTransferClient`); workspace-scoped Riverpod providers watching `activeWorkspaceOwnerIdProvider` and `workspaceAccessProvider`; a pure immutable composer reducer ready for D6c's AI drafting and email targets; and UI built on `PostitTokens`, `StatusBadge`, `PlatformBadge`, `SchemaForm`, and `AutoDirectionText`. Every workspace screen nests inside a tab branch of `ShellScreen` so the tab bar and `WorkspaceBanner` remain visible.

**Tech Stack:** Flutter 3.50.1, Dart ^3.14.0, Riverpod 3, go_router 18, Dio 5, `shared_preferences`, `intl`, `lucide_icons_flutter`, `file_picker`, `timezone`, `url_launcher`, plus new direct dependencies `image_picker` (Apache-2.0), `characters` and `path_provider` (both BSD-3-Clause, already transitive), and `unorm_dart` (MIT, Dart 3 Unicode NFC for `x_weighted`).

**Spec:** `docs/specs/2026-12-27-d6-mobile-publishing-ui-design.md` (read with `docs/contracts/03. publishing roadmap.md` Phase D6, "Publishing", "Delivery states", "Rescheduling, canceling, and retrying", "Media", "Formats and validation", and `docs/design/system/README.md`, `components/MobileApp/README.md`, `components/MobileApp/preview.html`).

## Global Constraints

- US English in code, ARB keys, copy, docs, and commits.
- Run Flutter commands from `mobile/` in PowerShell:
  - `flutter gen-l10n` after editing `mobile/lib/l10n/app_en.arb`
  - `dart format --output=none --set-exit-if-changed lib/main.dart lib/data lib/state lib/ui test integration_test`
  - `flutter analyze`
  - `flutter test <paths>` for the files a task names, plus every existing test file covering a file the task changed. Any task that edits `app_en.arb` also runs `test/ui/l10n_test.dart`. No task runs the whole suite; it runs once in "Finishing the branch".
- Never edit `mobile/lib/api/` by hand.
- No platform ID literal or AI preset key in `mobile/lib/` outside tests; `mobile/test/ui/no_platform_ids_test.dart` must stay green. Formats, limits, options, native scheduling, and names come from `GET /platforms` and `AccountDto.formats`.
- **ETags are opaque.** Post and publish-job ETags are `"v{version}-{hash}"`; store the `ETag` response header and send it back as `If-Match`, never build one from `version`.
- **No secrets on disk or in logs.** Never persist tokens, signed media URLs, or credentials to `SharedPreferences`, files, logs, or route paths. Persisted upload state holds only non-secret values (`sessionId`, `serverUrl`, `userId`, `ownerId`, the file's name in the app's own `uploads/` folder, `chunkMax`, `expiresAt`, `idempotencyKey`). It and the files are wiped on sign-out and server switch, and what another user left behind is wiped when a different user signs in.
- **Off-screen providers are paused.** Riverpod 3 pauses the subscriptions of a widget in a tab that is not showing, and with them the `ref.listen`s of a provider only that widget uses. Anything that must react while its tab is hidden (the upload queue, keeping an unsaved draft) is driven from the app root or called directly, never from a listener inside a screen's own provider.
- **Avoid Riverpod cycles.** `apiDioProvider` must never read a provider that depends on `apiDioProvider`; callbacks invoked per request go through `ref.container` (see `mobile/lib/state/providers.dart`).
- **User content keeps its own direction.** Display user-entered text (post text, overrides, tags, media filenames, campaign names, brand fields, `text_head`) with `AutoDirectionText` (or `isolate` inside translated sentences), and set `textDirection: contentDirection(text)` on multiline/free-text inputs.
- Every workspace screen nests under a shell branch so the tab bar and `WorkspaceBanner` stay visible; touch targets >= 48px; motion respects `MediaQuery.disableAnimationsOf(context)`.
- Test direction-sensitive widgets and screens in both `TextDirection.ltr` and `TextDirection.rtl`, and gate-sensitive screens across all access levels (`owner`, `view`, `edit`, `publish`, limited account scope).
- Commit trailer: `Co-Authored-By: <model that did the work> <noreply@anthropic.com>`.

## Review Focus

1. **Resumable upload interrupted by disconnect, workspace switch, server switch, or app restart:** a chunk `PUT` fails mid-file, the app restarts, or the user switches workspaces/servers mid-upload. Chunks stream from disk without buffering large videos; `Content-Range` end is inclusive; a disconnect resumes from `HEAD`'s `Upload-Offset`; `409 upload_offset_mismatch` re-reads `HEAD` once and fails on a second consecutive mismatch; a timed-out `complete` checks `GET /media/{id}` before retrying; every upload request is pinned to its item's workspace, so a workspace switch, which cancels the active `CancelToken` and stalls the old owner's items, can never send workspace A's chunks as workspace B; a server switch or sign-out clears all stored sessions and files; a session that expired under user A is never restored for user B. (Tasks 1, 2)
2. **iOS HEIC images and hidden metadata:** the server refuses HEIC with `415 unsupported_media_type` and strips hidden metadata on upload. `MediaPicker` requests JPEG on iOS only (`imageQuality: 95`, `requestFullMetadata: false`; on Android the same setting would flatten an animated GIF to one frame) and sets iOS usage descriptions in `Info.plist`; `MediaLibraryScreen` displays the cleaning notice ("postit removes location, camera, and other hidden data from files you upload."). (Tasks 2, 3)
3. **Editing in two places and partial saves:** a `412 version_conflict` on save or publish reloads the server's version and preserves every unsaved field and changed override in a visible "Your unsaved changes" panel (with "Reapply my changes" and Copy) without resending blindly; an override failing after the base `PATCH` keeps the finished step recorded so the next save sends only what remains; `PATCH` clearing `link`/`campaign_id` or campaign dates/color, and `PUT` override clearing `patch.link`, send explicit JSON `null` (never dropped by `includeIfNull: false`); an override's removed link survives loading (the generated `PostOverride` cannot tell `null` from absent) and counts as a change. (Tasks 1, 5, 6, 7, 9)
4. **Live counter agrees with core and per-account limits:** `measureText` and `postText` port all six `TextMeasure` modes (`graphemes`, `x_weighted` with NFC, `utf16_units`, `bytes`, `code_points`, `mastodon_weighted`) and `compose.rs` verbatim, pinned against core's test vectors; format selection prefers `AccountDto.formats` over `AgentDescriptor.formats`. (Tasks 4, 8)
5. **Deliberate live publishing and `smaller_copies`:** no single-tap live publish; confirmation checkbox resets whenever targets, schedule time, native toggle, dry-run toggle, post ETag, or shown `smaller_copies` notices change; `edit` delegates are locked to dry-run; `409 smaller_copies_not_confirmed` adopts `ApiError.check` and refreshes the notices without losing dialog inputs; `schedule_time_ambiguous` offers both offsets and resends as an exact RFC 3339 instant. (Tasks 1, 4, 9)
6. **Delivery actions, `agree-smaller-copies`, and polling hygiene:** `smaller_copy_not_agreed` offers "Send smaller copy" instead of Retry; `outcome_unknown` and `outcome_unresolvable` retry requires both confirm and acknowledgment ticks; cancel summarizes `200 CancelReportDto` (including `not_cancelable` reasons) and never expects `409`; job polling backs off 5s -> 10s -> 20s -> 30s, pauses while backgrounded, and stays idle for `scheduled` jobs more than 2 minutes away until 2 minutes before due. (Task 10)
7. **Leaving the composer with unsaved work:** every way out asks first: Back, tapping the New tab again, opening another post, every workspace switch the user makes (switcher, banner, an alert, a delegation), signing out, and changing server; a switch nobody can be asked about (`403 delegation_invalid`, a grant gone from the workspace list, an OAuth return) keeps the unsaved shared post in memory for that workspace and that post only; deleting a post gates on `hasLiveHistory` (`publish` when true, `edit` when false), never on `status`. (Tasks 6, 7)

## Deferred items pulled in

- `docs/plans/2026-10-26-b4-media-deferred.md` — "The generated mobile client cannot send file bytes" (Task 1; the last open entry in that file, so mark it resolved, `git mv` it to `docs/plans/2026-10-26-b4-media-deferred-done.md`, and update every link to the old name).

## Decisions taken in this plan

- **Routes:**
  - Under `/home`: `/home/queue`, `/home/history`, `/home/publish-jobs/:id`.
  - Under `/compose`: `/compose` (Drafts list) and one editor route `/compose/:postId`, where the value `new` means a post not saved yet (IDs are UUIDs, so it never clashes). go_router keys a page by its path pattern, so one route keeps the composer's `State` when the first save moves `/compose/new` to `/compose/<id>`; two routes would destroy it. The same rule keeps the `State` when `/compose/A` becomes `/compose/B`, so the screen must start a new session when the post changes (Task 7).
  - Under `/alerts`: `/alerts/publish-jobs/:id` (replaces `PublishJobPlaceholderScreen`; notification links from D6a already target this path).
  - Under `/profile`: `/profile/media`, `/profile/campaigns`, `/profile/brand`.
  - `keepsOnSwitch` (`mobile/lib/ui/workspace_paths.dart`) adds `/home/queue`, `/home/history`, `/profile/media`, `/profile/campaigns`, `/profile/brand`. Detail/editor routes (`/compose/:postId`, `*/publish-jobs/:id`) return to `/home` on switch. A kept page loses its `post` query parameter, so `/home/queue?post=<id>` never filters workspace B by a post of A.
- **One upload code path:** every file upload uses resumable sessions (`POST /media/uploads` -> `PUT` chunks of `chunk_max` -> `POST /complete`), matching D4b so small and large files share one tested path.
- **The app owns the files it uploads:** pickers hand out cache copies that the OS may evict, that get a new name and modification time on every pick, and that `CsvPicker` wipes with `FilePicker.clearTemporaryFiles()`. A picked file is therefore moved into `<application support>/uploads/<uuid>/` before it is queued and deleted when its upload ends. A resume needs no second pick, so there is no "pick the same file" flow.
- **Animated GIFs over HEIC on Android:** Android's picker re-encodes every image once `imageQuality` is below 100, which turns an animated GIF into a still. Android therefore uploads what was picked: a HEIC photo gets the server's `415` with its translated message. iOS asks for JPEG.
- **Direct-account composer hook:** for an account whose platform `kind == AgentKind.direct`, the target override section renders a localized placeholder ("Email content arrives in a later version.") via an optional `directContentBuilder` parameter on `TargetOverrideSection`, so D6c plugs in the mobile email editor/preview cleanly.
- **Composer AI hooks:** `ComposerState` and `reduce` include `generationId`, `beforeDraft`, `ApplyDraft`, and `UndoDraft` (matching D4b's reducer), unused by D6b UI until D6c wires the AI sheet and random mode.
- **Authenticated media bytes:** Flutter `Image` widgets load `/api/v1/media/{id}/thumbnail` through `apiDioProvider` (bearer auth + `ActAsInterceptor`, as plan 03 "Media" permits), cached in memory keyed by `(serverUrl, ownerId, mediaId)` so workspace or server switches never leak cached thumbnails. Nothing in D6b shows a whole file, so there is no `/content` client: reading one into memory would break the rule that large media is never fully buffered.
- **Campaign colors:** fixed palette of 8 `#RRGGBB` swatches (`ColorSwatchPicker`) plus "None", matching D4b.

## File Structure

| Area | Files |
|---|---|
| HTTP & ETag helpers | `mobile/lib/data/http/{etag,api_error,act_as}.dart` |
| Media transfer & uploads | `mobile/lib/data/media/{media_transfer_client,upload_session_store,upload_files,media_picker}.dart`, `mobile/lib/data/repositories/media_repository.dart`, `mobile/lib/state/{media_uploads,media}.dart`, `mobile/lib/ui/widgets/{media_thumb,upload_progress_list,media_picker_sheet}.dart`, `mobile/lib/ui/screens/media_library_screen.dart` |
| Text measure, formats & kit | `mobile/lib/ui/compose/{text_measure,formats,fixes}.dart`, `mobile/lib/ui/widgets/{text_counter,violation_list,notice_list,schedule_input,color_swatch_picker,campaign_selector}.dart` |
| Brand & campaigns | `mobile/lib/data/repositories/{brand_profile,campaigns}_repository.dart`, `mobile/lib/state/{brand_profile,campaigns}.dart`, `mobile/lib/ui/screens/{brand_profile,campaigns}_screen.dart` |
| Composer & drafts | `mobile/lib/data/repositories/posts_repository.dart`, `mobile/lib/state/{open_composer,composer_state,composer,publish_options,validation}.dart`, `mobile/lib/ui/compose/leave_guard.dart`, `mobile/lib/ui/widgets/{unsaved_conflict_card,target_picker_sheet,target_override_section}.dart`, `mobile/lib/ui/screens/{drafts_screen,composer_screen}.dart` |
| Publish & queue | `mobile/lib/data/repositories/publishing_repository.dart`, `mobile/lib/state/publishing.dart`, `mobile/lib/ui/publishing/{delivery_states,created_by}.dart`, `mobile/lib/ui/screens/{publish_sheet,queue_screen,history_screen,publish_job_screen}.dart`, `mobile/lib/ui/widgets/{job_filters_bar,delivery_row,delivery_actions_sheet,reschedule_sheet}.dart` |
| Shell, Home, Profile & config | `mobile/pubspec.yaml`, `mobile/ios/Runner/Info.plist`, `mobile/lib/ui/{router,workspace_paths}.dart`, `mobile/lib/ui/screens/{home,profile,placeholder}_screens.dart`, `mobile/lib/ui/app.dart`, `mobile/lib/ui/screens/{shell,alerts,delegations}_screen.dart`, `mobile/lib/ui/screens/server_picker_sheet.dart`, `mobile/lib/ui/widgets/{workspace_switcher,workspace_banner}.dart`, `mobile/lib/state/{server,workspace}.dart`, `mobile/lib/l10n/app_en.arb` |

---

### Task 1: ETag/PatchField helpers, `ApiError.check`, and `MediaTransferClient`

Resolves `docs/plans/2026-10-26-b4-media-deferred.md`.

**Files:**
- Create: `mobile/lib/data/http/etag.dart`, `mobile/lib/data/media/media_transfer_client.dart`
- Modify: `mobile/lib/data/http/api_error.dart`, `mobile/lib/data/http/act_as.dart`, `docs/plans/2026-10-26-b4-media-deferred.md` (renamed to `2026-10-26-b4-media-deferred-done.md`)
- Test: `mobile/test/data/http/etag_test.dart`, `mobile/test/data/http/api_error_test.dart`, `mobile/test/data/http/act_as_test.dart`, `mobile/test/data/media/media_transfer_client_test.dart`

**Interfaces:**
- Produces in `etag.dart`:
  - `class WithEtag<T> { const WithEtag(this.data, this.etag); final T data; final String? etag; }`
  - `String? readEtag(Response<Object?> response)` (reads `headers.value('etag')`, null if empty).
  - `sealed class PatchField<T>` with `const PatchField.keep()`, `const PatchField.clear()`, `const PatchField.set(T value)`, plus `void writePatchField<T>(Map<String, Object?> map, String key, PatchField<T> field, [Object? Function(T)? encode])` (`keep` omits key, `clear` writes `null`, `set` writes value).
- Produces in `api_error.dart`:
  - `ApiError` gains optional `ValidationDto? check` (parsed from `body['check']` when it is a valid map; malformed shapes drop to `null`, never throw).
- Produces in `act_as.dart`:
  - `Map<String, Object?> pinnedWorkspace(String? ownerId)`: the request `extra` that `ActAsInterceptor` already keeps when it is present, so a request goes to that workspace (`null` = the user's own) whichever one is active when it leaves.
- Produces in `media_transfer_client.dart`:
  - `class UploadStatus { const UploadStatus({required this.offset, this.length}); final int offset; final int? length; }`
  - `class MediaTransferClient { MediaTransferClient(Dio dio, {required String? ownerId}); ... }`; every request carries `pinnedWorkspace(ownerId)`. `final mediaTransferProvider = Provider.family<MediaTransferClient, String?>(...)` builds one per workspace over `apiDioProvider`.
    - `Future<UploadSessionDto> startSession({required String filename, required int size, required String idempotencyKey, CancelToken? cancelToken})` (`POST /api/v1/media/uploads` with `Idempotency-Key` header).
    - `Future<UploadStatus> status(String id, {CancelToken? cancelToken})` (`HEAD /api/v1/media/uploads/$id`, parses `Upload-Offset` and `Upload-Length` headers).
    - `Future<UploadOffsetDto> appendChunk(String id, {required int offset, required int total, required Stream<List<int>> bytes, required int length, CancelToken? cancelToken, ProgressCallback? onSendProgress})` (`PUT /api/v1/media/uploads/$id` with `Content-Type: application/octet-stream`, `Content-Range: bytes $offset-${offset + length - 1}/$total`, `Content-Length: $length`).
    - `Future<MediaDto> complete(String id, {CancelToken? cancelToken})` (`POST /api/v1/media/uploads/$id/complete` with `receiveTimeout: const Duration(minutes: 10)`).
    - `Future<Uint8List> fetchThumbnail(String id, {CancelToken? cancelToken})` (`GET /api/v1/media/$id/thumbnail`, `ResponseType.bytes`).
    - `Future<MediaDto> media(String id, {CancelToken? cancelToken})` (`GET /api/v1/media/$id`, the check after a lost `complete`).
    - `Future<void> delete(String id, {CancelToken? cancelToken})` (`DELETE /api/v1/media/$id`).

- [ ] **Step 1: Write failing tests.** In `etag_test.dart`, test `readEtag` extracts opaque tags and handles absence, and `writePatchField` omits `keep`, writes explicit `null` for `clear`, and writes encoded value for `set`. In `api_error_test.dart`, test `ApiError.from` parses `check` on `409 smaller_copies_not_confirmed` and ignores malformed `check`. In `media_transfer_client_test.dart` (using `ScriptedAdapter`), test `startSession` sends `Idempotency-Key`, `status` parses `Upload-Offset`/`Upload-Length`, `appendChunk` sends raw `application/octet-stream` stream with inclusive `Content-Range` and `Content-Length` equal to `end - start + 1`, `complete` sets 10-minute `receiveTimeout`, `fetchThumbnail` returns raw `Uint8List` bytes, and every request of a client built for workspace A carries A's `X-Postit-Act-As` (none for `null`) while B is active. In `act_as_test.dart`, test that a pinned request ignores the active workspace.
- [ ] **Step 2: Run** `flutter test test/data/http/etag_test.dart test/data/http/api_error_test.dart test/data/http/act_as_test.dart test/data/media/media_transfer_client_test.dart`. Expected: FAIL.
- [ ] **Step 3: Implement** `etag.dart`, extend `api_error.dart` and `act_as.dart`, and write `media_transfer_client.dart`. Mark the open entry in `docs/plans/2026-10-26-b4-media-deferred.md` resolved in D6b Task 1, `git mv` it to `docs/plans/2026-10-26-b4-media-deferred-done.md`, and update every link to the old name (`git grep -n b4-media-deferred`).
- [ ] **Step 4: Run** `flutter test test/data/http/ test/data/media/ && flutter analyze`. Expected: PASS.
- [ ] **Step 5: Commit** `feat(mobile): add ETag/PatchField helpers, ApiError.check, and MediaTransferClient`.

---

### Task 2: Resumable upload queue, restart persistence, and media picker

**Files:**
- Modify: `mobile/pubspec.yaml` (add `image_picker`, and `path_provider` as a direct dependency), `mobile/ios/Runner/Info.plist` (add `NSCameraUsageDescription`, `NSPhotoLibraryUsageDescription`, `NSMicrophoneUsageDescription`), `mobile/lib/data/repositories/preferences_repository.dart`, `mobile/lib/state/server.dart`, `mobile/lib/ui/app.dart`, `mobile/lib/ui/screens/shell_screen.dart`
- Create: `mobile/lib/data/media/upload_session_store.dart`, `mobile/lib/data/media/upload_files.dart`, `mobile/lib/data/media/media_picker.dart`, `mobile/lib/state/media_uploads.dart`
- Test: `mobile/test/data/media/upload_session_store_test.dart`, `mobile/test/data/media/upload_files_test.dart`, `mobile/test/data/media/media_picker_test.dart`, `mobile/test/state/media_uploads_test.dart`, `mobile/test/state/server_switch_test.dart`

**Interfaces:**
- Consumes: `MediaTransferClient` (Task 1), `PreferencesRepository`, `activeServerUrlProvider`, `activeWorkspaceOwnerIdProvider`, `meProvider`, `sessionStateProvider`, `clockProvider`.
- Produces in `upload_session_store.dart`:
  - `class StoredUploadSession { sessionId, serverUrl, userId, ownerId, storedFile, fileName, size, chunkMax, expiresAtMs, idempotencyKey }` (JSON serializable; no secrets or URLs). `userId` is the signed-in user: `ownerId` is `null` for everybody's own workspace, so it cannot tell two users of one device apart. `storedFile` is the path relative to the `uploads/` folder, because iOS changes the container's absolute path on an app update.
  - `class UploadSessionStore` over `PreferencesRepository` (`postit.uploadSessions`, with in-memory fallback when storage is unavailable): `listFor({required String serverUrl, required String userId, required DateTime now})` (every workspace of that user; drops expired sessions), `save(StoredUploadSession)`, `remove(String sessionId)`, `dropOtherUsers(String userId)`, `clearAll()`.
- Produces in `upload_files.dart`:
  - `class UploadFiles` over `getApplicationSupportDirectory()` (injectable root for tests): `Future<OwnedUploadFile> adopt(PickedMediaFile file)` moves the picker's copy into `uploads/<uuid>/<name>` (rename, else a streamed copy and a delete of the source only when `ownedTempCopy`), `File resolve(String storedFile)`, `delete(String storedFile)` (ignores a missing file), `sweep(Set<String> keep)` (removes folders no item or stored session names), `clearAll()`.
- Produces in `media_picker.dart`:
  - `class PickedMediaFile { const PickedMediaFile({required this.path, required this.name, required this.size, required this.ownedTempCopy}); ... }`
  - `abstract class MediaPicker`: `pickFromCameraPhoto()`, `pickFromCameraVideo()`, `pickFromGallery({bool allowMultiple = true})`, `pickFiles()`, `retrieveLost()`: Android can end the app while the camera or gallery is open; the next start gets the photo back through `ImagePicker.retrieveLostData()` (empty list on iOS).
  - Default `DeviceMediaPicker` uses `ImagePicker` passing `imageQuality: 95, requestFullMetadata: false` on photo picks when `platformProvider` is iOS (so it transcodes HEIC to JPEG) and no `imageQuality` on Android (it would flatten animated GIFs), and `FilePicker` for general files.
  - `final mediaPickerProvider = Provider<MediaPicker>((ref) => DeviceMediaPicker(ref.watch(platformProvider)));`
- Produces in `media_uploads.dart`:
  - `String newIdempotencyKey([math.Random? random])` (UUID v4 via `Random.secure()`).
  - `enum UploadItemState { queued, uploading, stalled, failed, done }`
  - `class UploadItem { id, storedFile, fileName, ownerId, serverUrl, sessionId, state, sentBytes, totalBytes, error, media }`
  - `final uploadDelayProvider = Provider<Future<void> Function(Duration)>((ref) => Future<void>.delayed);` (overridden in tests so backoff tests run instantaneously).
  - `final uploadQueueProvider = NotifierProvider<UploadQueueNotifier, List<UploadItem>>(UploadQueueNotifier.new);`
    - `build()` reads no `apiDioProvider`, `sessionManagerProvider`, or `meProvider`: the first-launch server screen calls `clearAll()` before any session exists, and `apiDioProvider` throws then. The transfer client is read when a request is about to be sent.
    - `PostitApp` keeps the queue alive with an empty `ref.listen`, so an upload goes on, and a workspace switch stops it, whichever tab is showing.
    - Runs 1 upload at a time, through `mediaTransferProvider(item.ownerId)`: chunks, `HEAD`, `complete`, the media check, and `DELETE` always go to the item's own workspace.
    - `restore(String userId)`: called from `PostitApp` once `/me` has loaded. Drops the stored sessions and files of other users first, then restores this user's non-expired sessions whose file still exists with the stored size as `stalled` items (all workspaces; only the active one's can resume), and sweeps unreferenced files. The result replaces the list in memory, so signing in again neither doubles an item nor shows another user's.
    - `recoverLostPick()`: called once per app run from `ShellScreen` after the first frame. It and `enqueue` wait for `restore` to end, so its sweep never removes a file being added. Before opening the camera or gallery, `pick(...)` saves `postit.pendingPick` (`serverUrl`, `userId`, `ownerId`) and clears it when the picker returns; a recovered file goes to that workspace, `stalled` when it is not the active one, and is dropped when the server or user differs.
    - Methods: `enqueue(List<PickedMediaFile>)` (reads the workspace first, then adopts the files, so a switch while a large file is copied does not move it), `retry(String itemId)` (no-op if `item.ownerId != activeOwner`), `cancel(String itemId)` (aborts the `CancelToken`, waits for the running request to end, deletes the server session if one was started, also from another workspace since the request is pinned, then drops the store entry and the file; a refused or unreachable `DELETE` is ignored, the server expires the session), `dismissDone(String itemId)`, `stallAll()`, `clearAll()` (aborts active uploads, clears the store, the files, and `postit.pendingPick`).
    - The file is deleted when its item is done, canceled, or dismissed. A `failed` item keeps it, so Retry works once the cause is gone (space freed, video uploads back); after a restart `restore` sweeps it.
    - Retry & error rules:
      - Start sends `Idempotency-Key` reused across start retries.
      - Network error, `5xx`, or `408 request_timeout` on chunk `PUT` waits `1s, 2s, 4s ...` capped at `30s` with full jitter (via `uploadDelayProvider`) and re-reads `HEAD` before resending; `429 rate_limited` waits `ApiError.retryAfter` (default `5s`).
      - After 8 consecutive failures: transitions to `stalled` and keeps the stored session.
      - `409 upload_offset_mismatch`: re-reads `HEAD` and continues without incrementing failure count; a second mismatch in a row transitions to `stalled` with error.
      - `HEAD` or `PUT` `404`: the server no longer has the session; drops the entry and starts a new one from the same file, once.
      - `POST /complete` network/`5xx`/`408`: reads `GET /api/v1/media/{id}`; if status is `ready` or `processing`, completes with that `MediaDto`, else retries `complete` under the same backoff.
      - `413 storage_quota_exceeded`, `413 payload_too_large`, `415 unsupported_media_type`, `422 media_not_cleanable`, `503 video_uploads_unavailable`: transitions to `failed` immediately and removes the stored session. `503 video_uploads_unavailable` is matched by code before the general `5xx` rule.
      - Workspace switch (`activeWorkspaceOwnerIdProvider` changes): cancels active `CancelToken`, marks active and queued items of the old owner `stalled` (keeping their stored sessions); the pinned client guarantees workspace A's chunks are never sent as workspace B, even for a request already past the check.
      - Server switch (`ServerSwitcherController.switchTo`, before it signs out): `clearAll()`.
      - Session end, in `PostitApp`'s existing listener when the status leaves `signedIn`: `clearAll()` when the user signed out (`notice == null`), `stallAll()` when the session expired, so the same user can resume after signing in again and `restore` wipes it for anyone else. This one place covers every sign-out button.

- [ ] **Step 1: Write failing tests.** In `upload_session_store_test.dart`, test save/load/remove/clearAll, expiry filtering, listing by `(serverUrl, userId)`, and `dropOtherUsers`. In `upload_files_test.dart` (temporary directory), test `adopt` moves the copy, falls back to copy when a rename fails, and deletes a source only when `ownedTempCopy`; `sweep` keeps referenced files; a file survives its source folder being wiped (what `CsvPicker` does to the `file_picker` cache). In `media_picker_test.dart`, test `DeviceMediaPicker` passes `imageQuality: 95` and `requestFullMetadata: false` to a fake `ImagePickerPlatform` on iOS and no `imageQuality` on Android, and that `retrieveLost` returns the lost files. In `media_uploads_test.dart` (with `ScriptedAdapter` tracking per-session byte offsets and instant `uploadDelayProvider`), test: chunked upload of `chunk_max` completes and deletes the file; dropped chunk resumes from `HEAD` offset; `409 upload_offset_mismatch` re-reads once and succeeds, while two consecutive mismatches stop; persisted session restores on fresh container and resumes remaining bytes only; **a session left by user A after an expiry is not restored for user B: no request is sent for it, and its entry and file are gone**; the same user gets it back after signing in again; expired session (`HEAD 404` or past `expiresAt`) starts fresh; `413`/`415`/`422 media_not_cleanable`/`503 video_uploads_unavailable` fail immediately and drop session; 8 consecutive failures stall keeping session; `408` and `429` retry with `Retry-After`; `Idempotency-Key` reused on start retry; timed-out `complete` checks `GET /media/{id}` and finishes when `ready`/`processing`; cancel aborts and calls `DELETE /media/{id}`; canceling an item of workspace A while B is active sends the `DELETE` with A's header; queue runs 1 at a time; workspace switch aborts the active upload and every request of an A item carries A's act-as header; a lost pick goes to the workspace it was started in. In `server_switch_test.dart`, verify `switchTo` clears stored upload sessions and files, and that it works on first launch with no session.
- [ ] **Step 2: Run** `flutter test test/data/media/ test/state/media_uploads_test.dart test/state/server_switch_test.dart`. Expected: FAIL.
- [ ] **Step 3: Implement** `pubspec.yaml` (`image_picker`, `path_provider`), `Info.plist` usage descriptions, `PreferencesRepository` upload sessions and pending pick getters/setters, `upload_session_store.dart`, `upload_files.dart`, `media_picker.dart`, `media_uploads.dart`, and wire `clearAll()` into `ServerSwitcherController.switchTo`, the keep-alive, `restore`, and session-end calls into `PostitApp`, and `recoverLostPick()` into `ShellScreen`.
- [ ] **Step 4: Run** the tests above plus `flutter test test/ui/screens/shell_screen_test.dart test/ui/screens/server_picker_test.dart test/data/repositories/preferences_repository_test.dart && flutter analyze`. Expected: PASS.
- [ ] **Step 5: Commit** `feat(mobile): add resumable upload queue, restart persistence, and media picker`.

---

### Task 3: Media library screen, authenticated `MediaThumb`, and `MediaPickerSheet`

**Files:**
- Create: `mobile/lib/data/repositories/media_repository.dart`, `mobile/lib/state/media.dart`, `mobile/lib/ui/widgets/media_thumb.dart`, `mobile/lib/ui/widgets/upload_progress_list.dart`, `mobile/lib/ui/widgets/media_picker_sheet.dart`, `mobile/lib/ui/screens/media_library_screen.dart`
- Modify: `mobile/lib/ui/router.dart` (`/profile/media`), `mobile/lib/ui/workspace_paths.dart` (`/profile/media` in `_keepOnSwitch`), `mobile/lib/l10n/app_en.arb`
- Test: `mobile/test/ui/widgets/media_thumb_test.dart`, `mobile/test/ui/screens/media_library_screen_test.dart`, `mobile/test/ui/widgets/media_picker_sheet_test.dart`

**Interfaces:**
- Consumes: `MediaTransferClient` (Task 1), `uploadQueueProvider` & `mediaPickerProvider` (Task 2), `workspaceAccessProvider`, `activeWorkspaceOwnerIdProvider`, `activeServerUrlProvider`.
- Produces:
  - `MediaRepository`: `list({page, pageSize})`, `get(id)`, `usage()`, `delete(id)`.
  - Workspace-scoped `mediaListProvider` (paginated, pull-to-refresh, auto-invalidated when an upload finishes), `mediaUsageProvider`, `mediaItemProvider(id)`, and `mediaThumbnailBytesProvider(id)` (workspace- and server-scoped `FutureProvider.autoDispose.family<Uint8List?, String>` fetching through `MediaTransferClient`, returning `null` on 404).
  - `MediaThumb({required MediaDto media, double? size, bool selected = false, VoidCallback? onTap})`: renders thumbnail bytes when `hasThumbnail` (fallback kind icon for image/video), `StatusBadge` overlay for `uploading`/`processing`/`failed`, video duration chip (`mm:ss` in mono), and filename in `AutoDirectionText`.
  - `UploadProgressList({required List<UploadItem> items})`: progress bar per upload, filename (`AutoDirectionText`), sent/total bytes, state label, Retry (disabled with hint when `item.ownerId != activeOwner`), Cancel.
  - `MediaLibraryScreen`: privacy notice banner ("postit removes location, camera, and other hidden data from files you upload."), storage usage bar (`usedBytes` of `quotaBytes`, "Unlimited" when `quotaBytes == 0`), Upload menu (Camera photo, Camera video, Photo/video gallery, Pick file — hidden below `edit`), `UploadProgressList`, responsive thumbnail grid (2 columns phone, 4 columns >= 600px) with pagination. An `uploading` asset that no item in the queue is uploading (its file is gone, or it was started elsewhere) shows its status only, with Delete for `edit`. Tapping a tile opens a detail bottom sheet (facts: kind, size, dimensions, duration, filename, created; Delete behind `ConfirmDialog` for `edit`, showing `error_media_in_use` on 409 while keeping the item).
  - `showMediaPickerSheet(BuildContext, {required List<String> selected, List<MediaKindDto>? kinds}) -> Future<List<String>?>`: modal bottom sheet showing `ready` assets only (filtered by `kinds` if set), multi-select preserving selection order, and an inline Upload button for `edit`.

- [ ] **Step 1: Write failing tests.** In `media_thumb_test.dart`, verify thumbnail rendering via bearer route, video duration overlay, status badges for `uploading`/`processing`/`failed`, and LTR/RTL layout. In `media_library_screen_test.dart`, test: cleaning notice visible; usage bar formats bytes and shows "Unlimited" at 0; `owner` and `edit` see Upload and Delete, `view` sees neither; tapping Delete confirms and `409 media_in_use` shows message and keeps item; an `uploading` asset with no queue item can be deleted; workspace switch reloads media for the new owner without leaking thumbnails. In `media_picker_sheet_test.dart`, verify only `ready` media appear, selection returns IDs in chosen order, and LTR/RTL rendering works.
- [ ] **Step 2: Run** `flutter test test/ui/widgets/media_thumb_test.dart test/ui/screens/media_library_screen_test.dart test/ui/widgets/media_picker_sheet_test.dart`. Expected: FAIL.
- [ ] **Step 3: Implement** ARB keys + `flutter gen-l10n`, repository, providers, widgets, screen, and `/profile/media` route.
- [ ] **Step 4: Run** the tests above plus `flutter test test/ui/l10n_test.dart test/ui/workspace_paths_test.dart && flutter analyze`. Expected: PASS.
- [ ] **Step 5: Commit** `feat(mobile): add media library screen, MediaThumb, and MediaPickerSheet`.

---

### Task 4: Exact `TextMeasure` & `post_text` port, `effectiveFormats`, `ViolationList`, `NoticeList`, and `ScheduleInput`

**Files:**
- Modify: `mobile/pubspec.yaml` (add `characters`, `unorm_dart`), `mobile/lib/l10n/app_en.arb`, `mobile/test/ui/l10n_test.dart`
- Create: `mobile/lib/ui/compose/text_measure.dart`, `mobile/lib/ui/compose/formats.dart`, `mobile/lib/ui/widgets/text_counter.dart`, `mobile/lib/ui/widgets/violation_list.dart`, `mobile/lib/ui/widgets/notice_list.dart`, `mobile/lib/ui/widgets/schedule_input.dart`
- Test: `mobile/test/ui/compose/text_measure_test.dart`, `mobile/test/ui/compose/formats_test.dart`, `mobile/test/ui/widgets/{text_counter,violation_list,notice_list,schedule_input}_test.dart`

**Interfaces:**
- Produces in `text_measure.dart` (exact port of `backend/crates/core/src/validation/text.rs`, `mastodon.rs`, `compose.rs`, and `web/src/components/kit/textMeasure.ts`):
  - `int measureText(String text, TextMeasure measure)` handling all 6 `TextMeasureValue`s (`graphemes` via `package:characters`, `xWeighted` with `unorm_dart.nfc`, `utf16Units`, `bytes` via `utf8.encode`, `codePoints` via `text.runes.length`, `mastodonWeighted` with exact 2,000-char link cap, TLD/public-suffix/mention/unclear-link rules; unknown measure falls back to `graphemes`).
  - `String postText({required String text, String? link, required List<String> tags})` (normalizes link via `Uri.parse` adding `/` to a bare host, to match the server's WHATWG `Url::to_string()`; `Uri.parse` differs from it for a non-ASCII host, which the server turns into punycode, so for such a link the counter is approximate and the server decides; say so in a code comment; trims `AROUND_A_LINK` including Arabic marks `،؛؟`, deduplicates tags case-insensitively, joins parts with `'\n\n'`).
  - `String countedText({required String text, String? link, required List<String> tags, required bool includesLinkAndTags})`.
  - `int overflowStart(String text, int max, TextMeasure measure, {String? link, List<String> tags = const [], bool includesLinkAndTags = false})`.
- Produces in `formats.dart`:
  - `List<FormatSpec> effectiveFormats(AccountDto account, AgentDescriptor platform)` (returns `account.formats` when non-null and non-empty, else `platform.formats`).
  - `FormatSpec? selectedFormat(List<FormatSpec> formats, Map<String, Object?> options, List<MediaKind> mediaKinds)` (exact port of `web/src/features/compose/formats.ts`).
- Produces in `text_counter.dart`:
  - `TextCounter({required int count, required int max, String? label})` (`"{count} / {max}"` in tabular mono; `warning` at >= 90%, `danger` when `count > max`, semantic live region).
- Produces in `violation_list.dart`:
  - `ViolationList({required List<Violation> violations, List<TargetReportDto> targets = const [], required List<AccountDto> accounts, required List<AgentDescriptor> platforms, void Function(String? accountId, Violation violation)? onFix})`: schedule-level violations first, then per-target groups with `PlatformBadge` and account name. `ShortenTextFix` and `RemoveMediaFix` render action buttons calling `onFix` when `onFix != null`; `FitFix` and `TrimFix` render localized hints only (never buttons until E4).
- Produces in `notice_list.dart`:
  - `String? noticeMessage(BuildContext context, PostNotice notice, {required String platformName})` (for `NoticeCode.imageWillShrink`, decimal bytes 1 MB = 1,000,000 bytes or megapixels when `max_bytes` absent and `max_pixels` present, photo number from `media[n]`).
  - `NoticeLines({required List<PostNotice> notices, required String? platformName})` and `NoticeList({required List<TargetReportDto> targets, required List<AccountDto> accounts, required List<AgentDescriptor> platforms})`.
- Produces in `schedule_input.dart`:
  - `sealed class ScheduleValue`: `ScheduleLocal({required String local, required String zone})` (`local` always `YYYY-MM-DDTHH:MM:SS`) and `ScheduleInstant(String rfc3339)`.
  - `ScheduleInput toScheduleInput(ScheduleValue value)` (converts `ScheduleLocal` -> `ScheduleInputObject`, `ScheduleInstant` -> `ScheduleInputString(DateTime.parse(rfc3339).toUtc())`).
  - `ScheduleValue resolveAmbiguous(String local, String offset)` (normalizes `local` to seconds if `HH:MM`, appends `offset` -> `ScheduleInstant`).
  - `DateTime? scheduleInstant(ScheduleValue? value)` (resolves instant in UTC using `package:timezone` for lead-window checks; returns `null` if local time is invalid/non-existent).
  - `ScheduleInputWidget({required ScheduleValue? value, required ValueChanged<ScheduleValue?> onChange, required String zone, DateTime? min})`: 48px date + time pickers showing the active zone name clearly beside the time.

- [ ] **Step 1: Write failing tests.** In `text_measure_test.dart`, copy every vector from `backend/crates/core/src/validation/text.rs` (`measures_table` across all 4 measures, `x_weighted` Hebrew niqqud/URL/trailing punctuation/bare domain, `code_points`, all 40 `mastodon_weighted_vectors` + the 2,000-char link limit) and every vector from `backend/crates/core/src/compose.rs` (`composes_text_link_and_tags`, `only_a_whole_link_or_tag_counts_as_already_there`, `repeated_tags_appear_once`). Add link vectors for an uppercase host, a default port, dot segments, and a non-ASCII path, with the values the `url` crate gives. In `formats_test.dart`, verify `effectiveFormats` prefers `account.formats` over `platform.formats` and `selectedFormat` matches `selectedBy` and infers text vs media. In `l10n_test.dart`, add a completeness test asserting every `NoticeCode` in `../backend/openapi.json` has a non-empty `notice_<code>` ARB entry. Write widget tests for `TextCounter`, `ViolationList`, `NoticeList`, and `ScheduleInputWidget` in both `TextDirection.ltr` and `TextDirection.rtl`.
- [ ] **Step 2: Run** `flutter test test/ui/compose/ test/ui/widgets/text_counter_test.dart test/ui/widgets/violation_list_test.dart test/ui/widgets/notice_list_test.dart test/ui/widgets/schedule_input_test.dart test/ui/l10n_test.dart`. Expected: FAIL.
- [ ] **Step 3: Implement** `pubspec.yaml` (`characters`, `unorm_dart`), ARB entries + `flutter gen-l10n`, and all six files.
- [ ] **Step 4: Run** the tests above plus `flutter analyze`. Expected: PASS.
- [ ] **Step 5: Commit** `feat(mobile): add TextMeasure port, effective formats, ViolationList, NoticeList, and ScheduleInput`.

---

### Task 5: Brand profile and Campaigns

**Files:**
- Create: `mobile/lib/data/repositories/{brand_profile,campaigns}_repository.dart`, `mobile/lib/state/{brand_profile,campaigns}.dart`, `mobile/lib/ui/widgets/{color_swatch_picker,campaign_selector}.dart`, `mobile/lib/ui/screens/{brand_profile,campaigns}_screen.dart`
- Modify: `mobile/lib/ui/router.dart` (`/profile/brand`, `/profile/campaigns`), `mobile/lib/ui/workspace_paths.dart`, `mobile/lib/l10n/app_en.arb`
- Test: `mobile/test/data/repositories/campaigns_repository_test.dart`, `mobile/test/ui/screens/{brand_profile,campaigns}_screen_test.dart`

**Interfaces:**
- Consumes: `PatchField` (Task 1), `workspaceAccessProvider`, `AppLocale`.
- Produces:
  - `BrandProfileRepository` (`get`, `put`) and workspace-scoped `brandProfileProvider`.
  - `CampaignsRepository` (`list({includeArchived, page, pageSize})`, `create`, `patch(id, {PatchField<String> name, PatchField<String> startsOn, PatchField<String> endsOn, PatchField<String> color, PatchField<bool> archived})` sending raw JSON map so `clear()` sends explicit `null`, `delete(id)`).
  - Workspace-scoped `campaignsProvider` (with `includeArchived` toggle) and `allActiveCampaignsProvider` (`allPages` for selectors).
  - `ColorSwatchPicker({required String? value, required ValueChanged<String?> onChanged})`: 8 fixed `#RRGGBB` swatches + "None", 48px touch targets.
  - `CampaignSelector({required String? value, required ValueChanged<String?> onChanged, bool allowNone = true, bool enabled = true})`: dropdown over active campaigns (plus current archived campaign if selected), used by Composer and Queue/History filters.
  - `BrandProfileScreen` (`/profile/brand`): description, audience, offerings (`AutoDirectionText` fields), words to avoid (add/remove chips), default language (`AppLocale` values + "None"), up to 5 examples ("Add example" disabled at 5); read-only below `edit`.
  - `CampaignsScreen` (`/profile/campaigns`): "Show archived" switch, list with color dot, name (`AutoDirectionText`), date range, archived `StatusBadge`; create/edit bottom sheet (`422 validation_failed` with `field: 'ends_on'` marks end date); archive/restore; delete behind `ConfirmDialog` ("Posts in this campaign stay; they just leave it."); edit actions hidden below `edit`.

- [ ] **Step 1: Write failing tests.** In `campaigns_repository_test.dart` (`ScriptedAdapter`), verify `patch` omits `keep` fields and sends explicit `"starts_on": null`, `"ends_on": null`, `"color": null` for `clear()`. In `brand_profile_screen_test.dart`, test saving every field, disabling 6th example, and view-only mode. In `campaigns_screen_test.dart`, test create with dates and color, `ends_on` field error, clearing a date/color on edit, archive toggle, delete confirmation text, view-only hiding edit actions, and LTR/RTL.
- [ ] **Step 2: Run** `flutter test test/data/repositories/campaigns_repository_test.dart test/ui/screens/brand_profile_screen_test.dart test/ui/screens/campaigns_screen_test.dart`. Expected: FAIL.
- [ ] **Step 3: Implement** ARB entries + `flutter gen-l10n`, repositories, providers, widgets, screens, and routes (`/profile/brand`, `/profile/campaigns`).
- [ ] **Step 4: Run** the tests above plus `flutter test test/ui/l10n_test.dart test/ui/workspace_paths_test.dart && flutter analyze`. Expected: PASS.
- [ ] **Step 5: Commit** `feat(mobile): add brand profile and campaigns screens`.

---

### Task 6: Posts repository, Composer state machine, leave guard, and Drafts list

**Files:**
- Create: `mobile/lib/data/repositories/posts_repository.dart`, `mobile/lib/state/open_composer.dart`, `mobile/lib/state/composer_state.dart`, `mobile/lib/state/composer.dart`, `mobile/lib/ui/compose/leave_guard.dart`, `mobile/lib/ui/screens/drafts_screen.dart`
- Modify: `mobile/lib/ui/router.dart` (`/compose`), `mobile/lib/state/workspace.dart` (keep the draft on a switch), `mobile/lib/ui/app.dart` (forget it on session end), `mobile/lib/ui/widgets/{workspace_switcher,workspace_banner}.dart`, `mobile/lib/ui/screens/{shell_screen,alerts_screen,delegations_screen,profile_screen,server_picker_sheet}.dart`, `mobile/lib/l10n/app_en.arb`
- Test: `mobile/test/data/repositories/posts_repository_test.dart`, `mobile/test/state/composer_state_test.dart`, `mobile/test/state/open_composer_test.dart`, `mobile/test/ui/compose/leave_guard_test.dart`, `mobile/test/ui/screens/drafts_screen_test.dart`

**Interfaces:**
- Consumes: `WithEtag`, `PatchField` (Task 1), `workspaceAccessProvider`, `CampaignSelector` (Task 5).
- Produces in `posts_repository.dart`:
  - `class LoadedPost { final PostDto post; final Map<String, Map<String, Object?>> overridePatches; }`: the post with each override's `patch` as the raw JSON map, by account. The generated `PostOverride.link` is a plain `String?`, so a removed link (`null`) and no link change (absent) look the same in it; reading overrides from the DTO would lose the removal on load and undo it on the next save. Every method below that answers a post parses both from the response body.
  - `PostsRepository(Dio dio)`:
    - `list({PostStatusDto? status, String? campaignId, int page = 1, int pageSize = 20})` — always passes `kind: PostKind.post`.
    - `Future<WithEtag<LoadedPost>> get(String id)`
    - `Future<WithEtag<LoadedPost>> create(Map<String, Object?> body)` (`POST /api/v1/posts`)
    - `Future<WithEtag<LoadedPost>> patch(String id, Map<String, Object?> body, {required String etag})` (`PATCH /api/v1/posts/$id` with `If-Match: etag`; raw JSON map preserves explicit `null` for `link`/`campaign_id`).
    - `Future<WithEtag<LoadedPost>> putOverride(String id, String accountId, {required Map<String, Object?> patch, required Map<String, Object?> options, required String etag})` (`PUT /api/v1/posts/$id/overrides/$accountId` with `If-Match: etag`; preserves explicit `"link": null` in `patch`, never places `options` inside `patch`).
    - `Future<WithEtag<LoadedPost>> deleteOverride(String id, String accountId, {required String etag})` (`DELETE /api/v1/posts/$id/overrides/$accountId` with `If-Match: etag`).
    - `Future<void> delete(String id, {required String etag})` (`DELETE /api/v1/posts/$id` with `If-Match: etag`).
    - `Future<ValidationDto> validateDraft(Map<String, Object?> body)` (`POST /api/v1/posts/validate`).
    - `Future<ValidationDto> validatePost(String id, Map<String, Object?> body)` (`POST /api/v1/posts/$id/validate`).
- Produces in `composer_state.dart` (Dart port of `web/src/features/compose/state.ts`; keep its rules and tests):
  - `BaseFields { text, link, tags, media: List<({String mediaId, String? altText})>, discloseAiGenerated, campaignId }`
  - `TargetOverride { patch: Map<String, Object?>, options: Map<String, Object?> }` (`patch` never holds `'options'`; an explicit `'link': null` entry in `patch` removes the shared link). When overrides are compared, a `null` elsewhere counts as missing (the server leaves out empty optional fields, such as an email's `preheader`), but `'link': null` at the top of `patch` differs from no `link`. Web gets the same rule on branch `fix/web-override-removed-link`; port it with the fix, not from before it.
  - `UnsavedSnapshot { basePatch, targets, overrides, removed, generationId }`
  - `ComposerState { postId, etag, version, status, hasLiveHistory, base, targets, overrides, generationId, beforeDraft, saved, lastPublished }`
  - Pure functions: `emptyComposerState()`, `reduceComposer(state, action)` (actions: `LoadPost(LoadedPost, etag)`, `SetBase`, `SetTargets`, `SetOverride`, `ApplyDraft`, `UndoDraft`, `MarkSaved`, `MarkSavedStep`, `OverrideGone`, `ReapplySnapshot`), `isComposerDirty(state)`, `changedOverrides(state) -> ({List<String> put, List<String> remove})`, `baseChanged(state)`, `basePatchBody(state) -> Map<String, Object?>`, `snapshotOf(state) -> UnsavedSnapshot`.
- Produces in `open_composer.dart`:
  - `typedef KeptDraft = ({String? ownerId, String? postId, BaseFields base});` (`postId` is `null` for a post not saved yet).
  - `class OpenComposer` (a plain object behind `final openComposerProvider = Provider<OpenComposer>((ref) => OpenComposer());`, so it depends on nothing and can be read from anywhere without a cycle or a paused listener): `attach(Object token, ComposerState Function() read)`, `detach(Object token)`, `bool get isDirty`, `keepFor(String? ownerId)` (stores a `KeptDraft` when the open composer is dirty), `KeptDraft? take({required String? ownerId, required String? postId})` (gives it once, and only to the same workspace **and** the same post: text of post A is never offered in post B; another one neither shows it nor drops it), `forget()` (drops the open composer and the kept draft).
  - `ActiveWorkspaceController` changes `state` in one private method, used by `switchTo`, `resetToOwn`, and the workspace-list listener; when the owner changes, it calls `openComposer.keepFor(oldOwner)` first. That covers `403 delegation_invalid`, a grant gone from the list, leaving a delegation, and the OAuth return, none of which can ask.
  - `PostitApp` calls `forget()` when the session leaves `signedIn`, after its `resetToOwn()`, so nothing passes to the next user.
- Produces in `leave_guard.dart`:
  - `Future<bool> confirmLeaveComposer(BuildContext context, WidgetRef ref)`: `true` when no composer is dirty or the user confirms "Discard unsaved changes?".
  - `Future<void> openComposerAt(BuildContext context, WidgetRef ref, String location)`: guard, then `go`; when that post (or `/compose/new`) is already open in the New tab it only shows it, without asking. The only way to open `/compose/...` from anywhere: `go()` replaces the page in the New tab without asking its `PopScope`.
  - `Future<void> switchWorkspace(BuildContext context, WidgetRef ref, String? ownerId, {String? location})`: guard, then `forget()` (the user chose to discard), then the optional `workspaceSwitchTargetProvider` location, then `switchTo`.
- Produces in `composer.dart`:
  - `postsListProvider` (workspace-scoped paginated list with status filter defaulting to `PostStatusDto.draft` and optional campaign filter).
- Produces in `drafts_screen.dart`:
  - `/compose`: status filter chips (`Draft`, `Scheduled`, `Publishing`, `Published`, `Partial`, `Failed`, `All`), `CampaignSelector`, "New post" FAB/button (hidden below `edit`, opens `/compose/new`), list of posts showing first line (`AutoDirectionText`, fallback "No text"), `StatusBadge`, campaign swatch, relative updated time; tap opens `/compose/${post.id}`.
- Where the guard goes:
  - `switchWorkspace` in `WorkspaceSwitcher`, `WorkspaceBanner`, `AlertsScreen._open` (an alert of another workspace), and "Open workspace" in `DelegationsScreen`.
  - `confirmLeaveComposer` in `ShellScreen`'s `go(i)` when the New tab is tapped while it is showing (`goBranch(initialLocation: true)` drops the page), in Profile's Sign out, and in `ServerPickerSheet` before it switches. Going to another tab does not ask: the composer stays as it is there.
  - Leaving a delegation and the OAuth return do not ask; the draft is kept.

- [ ] **Step 1: Write failing tests.** In `posts_repository_test.dart` (`ScriptedAdapter`), test `list` always sends `kind=post`, `get`/`create`/`patch`/`putOverride`/`deleteOverride` return opaque `ETag` headers, `patch` sends `If-Match` and explicit `null` when clearing `link`/`campaign_id`, and `putOverride` keeps `options` top-level and explicit `"link": null` in `patch`, and a post loaded with `"link": null` in an override still has it in `overridePatches`. In `composer_state_test.dart`, test all reducer rules: `SetTargets` drops removed target overrides; `SetBase` media change prunes removed media IDs from override subsets; `ApplyDraft` pins unsent targets to old shared text and strips redundant overrides; `UndoDraft` restores `beforeDraft`; `TargetOverride.patch` never retains `options`; **removing the link from an override that already has its own text makes the state dirty and lists the account in `changedOverrides().put`**, the saved result is clean, and giving the link back is a change again; `MarkSavedStep` keeps finished parts out of the next save; `ReapplySnapshot` applies only user-changed fields over reloaded server version and stays dirty; `basePatchBody` sends explicit `null` when clearing `link` or `campaign_id`. In `open_composer_test.dart`, test a dirty draft is kept on `resetToOwn` and when its grant leaves the workspace list, is given back once and only for the same workspace and post, and is gone after the session ends. In `leave_guard_test.dart`, test with a dirty composer that each guarded place asks, that Cancel changes nothing, that switching to another tab does not ask, and that it still works with the composer in a hidden tab; scan `lib/` so no file but `leave_guard.dart`, the router, and the composer itself navigates to `/compose/`. In `drafts_screen_test.dart`, verify default `draft` filter, `kind=post` query, `edit` sees New post while `view` does not, and tapping opens `/compose/:id`.
- [ ] **Step 2: Run** `flutter test test/data/repositories/posts_repository_test.dart test/state/composer_state_test.dart test/state/open_composer_test.dart test/ui/compose/leave_guard_test.dart test/ui/screens/drafts_screen_test.dart`. Expected: FAIL.
- [ ] **Step 3: Implement** ARB keys + `flutter gen-l10n`, `posts_repository.dart`, `composer_state.dart`, `open_composer.dart`, `composer.dart`, `leave_guard.dart`, `drafts_screen.dart`, router `/compose`, and the guard in every place listed above.
- [ ] **Step 4: Run** the tests above plus `flutter test test/ui/widgets/workspace_switcher_test.dart test/state/workspace_test.dart test/ui/workspace_paths_test.dart test/ui/screens/shell_screen_test.dart test/ui/screens/alerts_screen_test.dart test/ui/screens/delegations_screen_test.dart test/ui/screens/profile_screen_test.dart test/ui/screens/server_picker_test.dart test/ui/l10n_test.dart && flutter analyze`. Expected: PASS.
- [ ] **Step 5: Commit** `feat(mobile): add posts repository, composer reducer, leave guard, and drafts list`.

---

### Task 7: Composer screen — shared post editor, media attachments, save/conflict flow, and leave guard

**Files:**
- Create: `mobile/lib/ui/widgets/unsaved_conflict_card.dart`, `mobile/lib/ui/screens/composer_screen.dart`
- Modify: `mobile/lib/state/composer.dart` (`ComposerSessionController`), `mobile/lib/ui/router.dart` (`/compose/:postId`, where `new` is a post not saved yet), `mobile/lib/l10n/app_en.arb`
- Test: `mobile/test/ui/screens/composer_screen_test.dart`

**Interfaces:**
- Consumes: `PostsRepository`, `ComposerState`/`reduceComposer` (Task 6), `MediaPickerSheet` & `MediaThumb` (Task 3), `TextCounter` (Task 4), `CampaignSelector` (Task 5), `workspaceAccessProvider`, `openComposerProvider` and `confirmLeaveComposer` (Task 6).
- Produces:
  - `composerSessionProvider = NotifierProvider.autoDispose.family<ComposerSessionController, ComposerSession, Object>(...)`, keyed by a token the screen's `State` makes, one per post opened. The screen's `didUpdateWidget` compares the new route value with the session's own `postId`: equal means the first save just moved the address, so everything stays; different means another post, so it makes a new token and loads that post.
  - `ComposerSessionController`: owns `ComposerState`, attaches to `openComposerProvider` while it lives (its reader gives the newest state, so nothing depends on a listener that a hidden tab pauses), `saving`, `conflict: UnsavedSnapshot?`, `lockedPostId: String?`, `statusNotice: ({String text, String? jobId})?`; implements `load(String postId)`, `reload()`, `save()` (step-by-step: `POST /posts` on new post -> `MarkSavedStep(base)`, or `PATCH /posts/{id}` with `If-Match` when `baseChanged` -> `MarkSavedStep(base)`, then sequential `PUT`/`DELETE` overrides each using the newest `ETag` -> `MarkSavedStep(account)`; `404` on `DELETE` override dispatches `OverrideGone` and continues; `412 version_conflict` captures `snapshotOf`, reloads post, sets `conflict`; `409 post_locked` sets `lockedPostId`; on first create calls `onCreated(post.id)` so the screen goes from `/compose/new` to `/compose/$id`, also when a later step failed and the draft is still dirty; it is the same page, so nothing is lost and nothing asks), `reapplyConflict()`, `clearConflict()`, `deletePost()`.
  - `UnsavedConflictCard`: displays "Your unsaved changes" naming shared post and any changed override accounts, with "Reapply my changes", "Copy text" (`Clipboard.setData`), and "Dismiss".
  - `ComposerScreen({String? postId})`:
    - Shared post editor: text field (`TextDirection` from `contentDirection`, tightest-first `TextCounter`s from targets' `effectiveFormats`), link field, tag chip editor (add/remove without leading `#`), attached media list (`MediaThumb`, move up/down buttons for reordering, per-item alt text field, remove, "Add media" -> `MediaPickerSheet`), AI disclosure switch, `CampaignSelector`.
    - Actions: "Save draft" (enabled when `atLeast(edit)` and dirty), "Check" (Task 8), "Publish" / "Save & publish" (Task 9), "Delete" (enabled when `postId != null` and `hasLiveHistory ? atLeast(publish) : atLeast(edit)`, behind `ConfirmDialog`).
    - `PopScope(canPop: !isDirty)` calling `confirmLeaveComposer` for Back; every other way out goes through Task 6's guard.
    - Below `edit`: all inputs disabled/read-only and mutating buttons hidden.
    - On open, takes the `KeptDraft` of this workspace and this post, if any, and shows the fields that differ in `UnsavedConflictCard`.

- [ ] **Step 1: Write failing tests.** In `composer_screen_test.dart`, test: first save creates post via `POST /posts` and updates route to `/compose/:id` keeping state, focus, and unsaved overrides (also when an override failed); going from `/compose/a` to `/compose/b` shows b's text and never saves a's fields to b; next save sends `PATCH` with `If-Match` from opaque `ETag` header; changed overrides send `PUT` after `PATCH` with the newer `ETag` and `options` top-level; an override failing mid-save resumes next save with only the remaining override; `412 version_conflict` reloads server version, shows `UnsavedConflictCard`, and "Reapply my changes" + save sends the new `ETag`; `409 post_locked` shows link to `/home/queue?post=:id`; back navigation when dirty asks before discarding; switching workspace when dirty asks; a forced switch preserves the shared post into the recovery card of the same post, and another post of that workspace does not show it; Delete requires `publish` when `hasLiveHistory == true` even if `status == draft`; `view` level is read-only; media reorder up/down and alt text persist on save; LTR and RTL render cleanly.
- [ ] **Step 2: Run** `flutter test test/ui/screens/composer_screen_test.dart`. Expected: FAIL.
- [ ] **Step 3: Implement** ARB keys + `flutter gen-l10n`, `ComposerSessionController`, `UnsavedConflictCard`, `ComposerScreen`, and the `/compose/:postId` route.
- [ ] **Step 4: Run** the tests above plus `flutter test test/ui/compose/leave_guard_test.dart test/ui/l10n_test.dart && flutter analyze`. Expected: PASS.
- [ ] **Step 5: Commit** `feat(mobile): add composer screen with save steps, conflict recovery, and leave guard`.

---

### Task 8: Composer targets, per-target overrides, publish options `SchemaForm`, and debounced validation with fixes

**Files:**
- Create: `mobile/lib/state/publish_options.dart`, `mobile/lib/ui/compose/fixes.dart`, `mobile/lib/state/validation.dart`, `mobile/lib/ui/widgets/target_picker_sheet.dart`, `mobile/lib/ui/widgets/target_override_section.dart`
- Modify: `mobile/lib/data/repositories/accounts_repository.dart` (`publishOptions(id)`), `mobile/lib/ui/screens/composer_screen.dart`, `mobile/lib/l10n/app_en.arb`
- Test: `mobile/test/ui/compose/fixes_test.dart`, `mobile/test/state/validation_test.dart`, `mobile/test/ui/widgets/{target_picker_sheet,target_override_section}_test.dart`

**Interfaces:**
- Consumes: `accountsProvider`, `targetGroupsProvider`, `platformsProvider` (D6a), `SchemaForm`/`parseSchema`/`initialValues`/`submittedValues` (D6a), `effectiveFormats`/`selectedFormat`/`TextCounter`/`ViolationList`/`NoticeList` (Task 4), `ComposerSessionController` (Task 7).
- Produces:
  - `AccountsRepository.publishOptions(String id)` (`GET /api/v1/accounts/$id/publish-options` -> `OptionsSchema`) and workspace-scoped `publishOptionsProvider(id)`.
  - `TargetPickerSheet`: lists accounts in `access.inLimit` (active accounts checkable; `needs_reconnect`/`revoked` rows shown disabled with status label) and target group chips at top (tapping a group adds its visible active accounts).
  - `TargetOverrideSection({required AccountDto account, required AgentDescriptor platform, required ComposerState state, required void Function(TargetOverride?) onChanged, Widget Function(AccountDto)? directContentBuilder})`:
    - Header with `PlatformBadge`, account name (`AutoDirectionText`), and selected format hint.
    - When `platform.kind == AgentKind.direct`: renders `directContentBuilder?.call(account)` or localized placeholder ("Email content arrives in a later version.") instead of broadcast content fields.
    - Otherwise: toggle "Use shared post" vs "Customize for this account"; when customized, text field with that target's `effectiveFormats` `TextCounter`, link field (with explicit "Remove link" toggle sending `patch['link'] = null`), tags editor, and media subset checkboxes keeping post order.
    - Generic publish options from `publishOptionsProvider(account.id)` rendered via `SchemaForm`; `onChanged` merges `submittedValues` for schema keys into `override.options` while preserving any non-schema keys (`lists`, `tags`).
  - `fixes.dart`: `applyViolationFix(ComposerState state, String? accountId, Violation violation) -> ({ComposerAction? action, String? focusAccountId, int? focusMax})`: `RemoveMediaFix` removes the file at its index from the target override or shared post; with no index it keeps the first `params['max']` files of a `media_count` violation (the server sends no index when there are too many) and removes all of them for any other code, as `keptCount` in `web/src/features/compose/fixes.ts` does; `ShortenTextFix` ensures target override exists with shared text copied in and returns focus target + max; `FitFix` and `TrimFix` return no action.
  - `ValidationController` (`validation.dart`): runs `POST /posts/validate` (when unsaved or dirty, with `overrides` keyed by account) or `POST /posts/{id}/validate` (when saved and clean). After the first manual check, subsequent edits debounce `800ms` (injectable timer/clock seam); stale responses for older state revisions are dropped; `429 rate_limited` keeps the last result, surfaces pause countdown from `ApiError.retryAfter`, and suppresses auto re-checks until the pause expires.
  - Wire `TargetPickerSheet`, per-target `TargetOverrideSection`s, `ViolationList` (with `onFix`), and `NoticeList` (`image_will_shrink`) into `ComposerScreen`.

- [ ] **Step 1: Write failing tests.** In `fixes_test.dart`, test `RemoveMediaFix` (with index, without index on `media_count` keeping the first `max` files, and without index on another code removing all, each on shared post and on target override), `ShortenTextFix` (opens override copying shared text and returns focus limit), and `FitFix`/`TrimFix` returning null action. In `validation_test.dart`, test unsaved draft vs saved clean routes, 800ms debounce after first check, dropping stale out-of-order responses, and `429 rate_limited` keeping last result and pausing auto-checks until `Retry-After`. In `target_picker_sheet_test.dart`, test target group expansion, disabled `needs_reconnect` rows, and limited-delegate filtering. In `target_override_section_test.dart`, test per-account `formats` counter, preserving non-schema keys (`lists`) when schema options change, direct-account placeholder + `directContentBuilder`, consent checkbox from schema, media subset keeping post order, and LTR/RTL.
- [ ] **Step 2: Run** `flutter test test/ui/compose/fixes_test.dart test/state/validation_test.dart test/ui/widgets/target_picker_sheet_test.dart test/ui/widgets/target_override_section_test.dart`. Expected: FAIL.
- [ ] **Step 3: Implement** ARB keys + `flutter gen-l10n`, `publishOptions`, `fixes.dart`, `validation.dart`, widgets, and integrate into `ComposerScreen`.
- [ ] **Step 4: Run** the tests above plus `flutter test test/ui/screens/composer_screen_test.dart test/ui/no_platform_ids_test.dart test/ui/l10n_test.dart && flutter analyze`. Expected: PASS.
- [ ] **Step 5: Commit** `feat(mobile): add composer targets, overrides, publish options, and debounced validation`.

---

### Task 9: Publish bottom sheet

**Files:**
- Create: `mobile/lib/data/repositories/publishing_repository.dart`, `mobile/lib/ui/screens/publish_sheet.dart`
- Modify: `mobile/lib/ui/screens/composer_screen.dart` ("Publish" / "Save & publish" button + post-publish inline status banner linking to `/home/publish-jobs/:id`), `mobile/lib/l10n/app_en.arb`
- Test: `mobile/test/data/repositories/publishing_repository_test.dart`, `mobile/test/ui/screens/publish_sheet_test.dart`

**Interfaces:**
- Consumes: `WithEtag` & `ApiError.check` (Task 1), `ScheduleInputWidget`/`toScheduleInput`/`resolveAmbiguous`/`scheduleInstant`, `ViolationList`, `NoticeLines` (Task 4), `ComposerSessionController` (Task 7), `publishOptionsProvider` (Task 8), `zoneProvider`, `workspaceAccessProvider`, `platformsProvider`, `accountsProvider`.
- Produces in `publishing_repository.dart`:
  - `PublishingRepository(Dio dio)`:
    - `listJobs({JobPhaseDto? phase, JobStatus? status, String? campaignId, String? postId, bool? dryRun, DateTime? from, DateTime? to, int page = 1, int pageSize = 20})`
    - `Future<WithEtag<PublishJobDto>> getJob(String id)`
    - `Future<PublishJobDto> publish(String postId, {required List<String> targets, ScheduleInput? at, bool nativeSchedule = false, bool dryRun = false, bool confirm = false, List<SmallerCopyDto> smallerCopies = const [], required String etag})` (`POST /api/v1/posts/$postId/publish` with `If-Match: etag`, omitting `at` when null and `confirm`/`smaller_copies` on dry runs).
    - `Future<RescheduleOutcomeDto> reschedule(String jobId, {required ScheduleInput at, required String etag})` (`PATCH /api/v1/publish-jobs/$jobId` with `If-Match: etag`).
    - `Future<CancelReportDto> cancelJob(String jobId)`
    - `Future<CancelReportDto> cancelDelivery(String deliveryId)`
    - `Future<DeliveryDto> retryDelivery(String deliveryId, {required bool confirm, bool acknowledgeOutcomeUnknown = false})`
    - `Future<DeliveryDto> resolveDelivery(String deliveryId, ResolvedOutcome outcome)`
    - `Future<DeliveryDto> agreeSmallerCopies(String deliveryId, {required bool confirm, required List<String> mediaIds})`
- Produces in `publish_sheet.dart`:
  - `showPublishSheet(BuildContext, {required ComposerSessionController controller, required void Function(PublishJobDto) onPublished})`: modal bottom sheet opened only on a saved, clean post ("Save & publish" saves first, aborts opening if save fails).
  - Sections matching `MobileApp/README.md` & `preview.html`:
    - **When:** Now vs Later (`ScheduleInputWidget` in `zoneProvider`).
    - **Native scheduling:** shown when Later is selected and any chosen target's platform has `nativeSchedule != null` and `capabilities` contains `'native_scheduler'`; toggle + per-target "Held by {platform}" (when `scheduleInstant` falls inside `[minLeadSecs, maxLeadSecs]`) vs "Sent by postit at that time".
    - **Dry run:** switch; locked ON for `edit` delegates with explanation ("You can test posts; publishing needs the publish level.").
    - **Targets:** post's visible targets, each checkable (at least one).
    - **Validation:** calls `POST /posts/{id}/validate` for `{targets, at, native_schedule}` on open and debounced 800ms on change (with `429` pause). `schedule_time_ambiguous` shows both offset buttons (`resolveAmbiguous`). Violations render in `ViolationList`. The check's answer is stored with the request and post ETag it was for, and submit is enabled only while the newest answer is `valid`, is for exactly what the sheet shows now, and (live) the box is ticked; so it is off during the debounce, a running check, a failed one, and a `429` pause.
    - **Summary:** per chosen target — `PlatformBadge`, account name, format label, `NoticeLines` (`image_will_shrink`), checked `consentText` lines from the target's options schema, and warning when `lastPublished` has `accountId` at `state.version`.
    - **Confirmation:** checkbox "I understand this publishes for real to {count} accounts" for live runs; automatically unchecks whenever `(targets, at, native, dry, etag, shownSmallerCopies)` changes. Submit sends `confirm: true` and `smaller_copies` only for live runs.
    - **Error handling:** `412 version_conflict` reloads composer post, clears confirmation, shows message; `409 smaller_copies_not_confirmed` adopts `ApiError.check` as the answer for the request sent (updating notices, dropped if the sheet has changed since) and clears confirmation; `409 post_locked` shows link to `/home/queue?post=$postId`; `422 validation_failed` renders violations.

- [ ] **Step 1: Write failing tests.** In `publishing_repository_test.dart` (`ScriptedAdapter`), test `publish` sends `If-Match`, omits `confirm`/`smaller_copies` on dry run, sends them on live run; `getJob` extracts `ETag`; `reschedule` sends `If-Match`; `agreeSmallerCopies` sends `confirm` and `media_ids`. In `publish_sheet_test.dart`, test: live publish requires confirmation tick and resets tick when target/time/dry/notices change; submit stays disabled from a change until the check of that change answers, and an answer for an older request never enables it; `edit` delegate locked to dry-run; already-published warning names account and date; `consent_text` lines appear in summary; `image_will_shrink` notices appear and populate `smaller_copies`; `409 smaller_copies_not_confirmed` updates notices from `ApiError.check` and resets tick; `schedule_time_ambiguous` offset buttons resend exact instant; native scheduling shows held vs sent-by-postit per lead window; `412 version_conflict` reloads post and resets tick; `409 post_locked` links to queue; `201` closes sheet and shows composer status banner linking to job; LTR and RTL render cleanly.
- [ ] **Step 2: Run** `flutter test test/data/repositories/publishing_repository_test.dart test/ui/screens/publish_sheet_test.dart`. Expected: FAIL.
- [ ] **Step 3: Implement** ARB keys + `flutter gen-l10n`, `publishing_repository.dart`, `publish_sheet.dart`, and wire into `ComposerScreen`.
- [ ] **Step 4: Run** the tests above plus `flutter test test/ui/screens/composer_screen_test.dart test/ui/l10n_test.dart && flutter analyze`. Expected: PASS.
- [ ] **Step 5: Commit** `feat(mobile): add publish confirmation bottom sheet and publishing repository`.

---

### Task 10: Queue, History, and Job detail with adaptive polling and delivery actions

**Files:**
- Create: `mobile/lib/state/publishing.dart`, `mobile/lib/ui/publishing/delivery_states.dart`, `mobile/lib/ui/publishing/created_by.dart`, `mobile/lib/ui/widgets/{job_filters_bar,delivery_row,delivery_actions_sheet,reschedule_sheet}.dart`, `mobile/lib/ui/screens/{queue_screen,history_screen,publish_job_screen}.dart`
- Modify: `mobile/lib/ui/router.dart` (`/home/queue`, `/home/history`, `/home/publish-jobs/:id`, `/alerts/publish-jobs/:id`), `mobile/lib/ui/workspace_paths.dart` (the two list pages, and `String locationAfterSwitch(Uri previous)`, which the router uses instead of `keepsOnSwitch`: `/home` for a page that is not kept, else the page without its `post` parameter), `mobile/lib/l10n/app_en.arb`, `mobile/test/ui/l10n_test.dart`, `mobile/test/ui/workspace_paths_test.dart`
- Test: `mobile/test/ui/publishing/{delivery_states,created_by}_test.dart`, `mobile/test/state/publishing_polling_test.dart`, `mobile/test/ui/screens/{queue_screen,history_screen,publish_job_screen}_test.dart`

**Interfaces:**
- Consumes: `PublishingRepository` (Task 9), `ScheduleInputWidget`/`ViolationList`/`NoticeLines` (Task 4), `CampaignSelector` (Task 5), `accountsProvider` (including disconnected), `platformsProvider`, `delegationsProvider`, `meProvider`, `workspacesProvider`, `zoneProvider`, `clockProvider`, `workspaceAccessProvider`, `StatusBadge`.
- Produces in `delivery_states.dart` (exact Dart port of `web/src/features/queue/deliveryStates.ts`):
  - `bool isTerminalDelivery(DeliveryStateDto state)` (`published`, `failed`, `dead_letter`, `canceled`, `simulated`).
  - `DeliveryActionsModel actionsForDelivery(DeliveryDto d)` (`cancel`, `retry`, `agree`, `resolve`, `acknowledgeUnknown`): `smaller_copy_not_agreed` sets `agree = true` and `retry = false`; `pending` with non-empty `smallerCopies` sets `agree = true`; `outcome_unknown` and `outcome_unresolvable` set `acknowledgeUnknown = true` and `resolve = true`; `dead_letter` sets `resolve = true` and `retry = true` without the acknowledgment.
  - `List<String> cancelSummaryLines(BuildContext context, CancelReportDto report, List<DeliveryDto> deliveries)`.
  - `PostitStatusTone jobStatusTone(JobStatus)` and `PostitStatusTone deliveryStateTone(DeliveryStateDto)` plus localized labels for every `JobStatus`, `DeliveryStateDto`, `ParkReason`, and `LastErrorDto.class2` (with OpenAPI enum completeness checks in `l10n_test.dart`).
- Produces in `created_by.dart`:
  - `String createdByLabel(BuildContext context, String? createdBy, {required String? meId, required String? ownerId, required String? ownerName, required List<DelegationDto> granted})` -> "You", owner's name, delegate's name, or "Someone with access".
- Produces in `publishing.dart`:
  - `canActOnJobProvider`: `access.atLeast(DelegatedLevel.publish) && (access.own || access.allAccounts)`.
  - `Duration? nextJobPollDelay(PublishJobDto job, {required DateTime now, required DateTime pollingStartedAt})`: returns `null` when all deliveries are terminal; when `status == scheduled` and `scheduledAt.difference(now) > const Duration(minutes: 2)`, returns `scheduledAt.difference(now) - const Duration(minutes: 2)`; otherwise `5s` for first minute, `10s` for minute 2, `20s` for minute 3, then `30s`, counted from the later of `pollingStartedAt` and two minutes before `scheduledAt`, so a page opened an hour early still reads every 5s when the post goes out.
  - Workspace-scoped `publishJobsProvider` (paginated, filtered by `phase`, `status`, `campaignId`, `dryRun`, `from`/`to`, `postId`; 30s foreground poll for `open` paused on background) and `publishJobProvider(id)` (ETag-preserving, adaptive polling paused on background via `AppLifecycleListener`, injectable timer seam for tests).
- Produces screens:
  - `QueueScreen` (`/home/queue`, `?post=<id>` filter chip): `phase=open`, `JobFiltersBar`, rows showing `textHead` (`AutoDirectionText`, fallback "No text"), target `PlatformBadge`s, scheduled time in `zoneProvider`, `StatusBadge`, test-run badge, campaign swatch; empty state offers "New post" (`edit`, through `openComposerAt`).
  - `HistoryScreen` (`/home/history`): `phase=finished`, same filters and row layout.
  - `PublishJobScreen` (`/home/publish-jobs/:id` and `/alerts/publish-jobs/:id`): header with `textHead` link to `/compose/${job.postId}` (through `openComposerAt`), `StatusBadge`, scheduled time in `zoneProvider`, dry-run / native badges, created by; job actions (when `canActOnJobProvider`): **Reschedule** (`status == scheduled`, `RescheduleSheet` sending `If-Match`, handling `schedule_time_ambiguous` and `RescheduleOutcomeDto.failed` native-held count, refetching job for new `ETag`) and **Cancel job** (`ConfirmDialog`, showing `cancelSummaryLines`); per-delivery `DeliveryRow` with `PlatformBadge`, account name, `StatusBadge`, `remoteUrl` (`url_launcher`), `parkedReason` + `resumesAt` vs "waits for owner" hint, `lastError.message` (`agentText`) or class + mono `code`, `nextAttemptAt`, `tries > 1` + `lastTriedAt`, `remotePublishAt`, direct-send progress (`sent` of `audience`, failed/bounced/skipped), `smallerCopies` `NoticeLines`, and `DeliveryActionsSheet` (Cancel, Retry with confirm + optional outcome-unknown acknowledge, Send smaller copy with confirm, Resolve published/failed; `409` refreshes job once and shows error).

- [ ] **Step 1: Write failing tests.** In `l10n_test.dart`, assert every `JobStatus`, `DeliveryStateDto`, and `ParkReason` in `../backend/openapi.json` has a non-empty ARB entry. In `delivery_states_test.dart`, write a table test covering every `DeliveryStateDto` and `ParkReason` (`smaller_copy_not_agreed`, `outcome_unresolvable`, `pending` with `smaller_copies`, `dead_letter` resolvable), plus `cancelSummaryLines`. In `created_by_test.dart`, test You / owner / delegate / someone fallback. In `publishing_polling_test.dart`, test `nextJobPollDelay` backoff (5s -> 10s -> 20s -> 30s), scheduled >2 min away waiting until 2 min before due, a page opened an hour early polling at 5s once the job wakes and just after it starts publishing, terminal returning null, and background pause. In `queue_screen_test.dart` and `history_screen_test.dart`, test `phase=open` vs `phase=finished`, filters, `?post=<id>` chip and that a workspace switch keeps `/home/queue` but drops the filter (while `/profile/delegations?tab=received` keeps its tab), empty `textHead` fallback, and limited delegate visibility. In `publish_job_screen_test.dart`, test Reschedule with `If-Match` + ambiguous offset + native-held failure count, Cancel job report, Cancel delivery report, Retry confirm + outcome-unknown double tick, Send smaller copy (`agree-smaller-copies`), Resolve, `409` single refresh, `tries > 1`, `resumesAt`, `lastError.message`, direct-send counts, view-only and limited-delegate gating, and LTR/RTL.
- [ ] **Step 2: Run** `flutter test test/ui/l10n_test.dart test/ui/publishing/ test/state/publishing_polling_test.dart test/ui/screens/queue_screen_test.dart test/ui/screens/history_screen_test.dart test/ui/screens/publish_job_screen_test.dart`. Expected: FAIL.
- [ ] **Step 3: Implement** ARB keys + `flutter gen-l10n`, state, helpers, widgets, screens, and routes (replacing `PublishJobPlaceholderScreen` on `/alerts/publish-jobs/:id`).
- [ ] **Step 4: Run** the tests above plus `flutter test test/ui/notifications/notification_links_test.dart test/ui/workspace_paths_test.dart && flutter analyze`. Expected: PASS.
- [ ] **Step 5: Commit** `feat(mobile): add queue, history, and publish job detail with delivery actions`.

---

### Task 11: Home "Up next" & "Needs you", Profile navigation, placeholder cleanup, and access sweep

**Files:**
- Modify: `mobile/lib/ui/screens/home_screen.dart`, `mobile/lib/ui/screens/profile_screen.dart`, `mobile/lib/ui/screens/placeholder_screens.dart` (remove `ComposePlaceholderScreen` and `PublishJobPlaceholderScreen`; keep only `CalendarPlaceholderScreen`), `mobile/lib/l10n/app_en.arb`, `mobile/test/ui/screens/profile_screen_test.dart`
- Create: `mobile/test/ui/screens/home_screen_test.dart` (Home has no test file yet), `mobile/test/ui/screens/d6b_access_test.dart`

**Interfaces:**
- Consumes: `publishJobsProvider` (Task 10), `accountsProvider` (D6a), `workspaceAccessProvider`, `zoneProvider`, `StatusBadge`.
- Home layout matching `docs/design/system/components/MobileApp/preview.html`:
  - Greeting + date in `zoneProvider` + `WorkspaceSwitcher`.
  - Admin warning / pending users card (unchanged for admins).
  - **"Up next"**: next 3 open jobs (`phase=open`, `pageSize=3`) showing `textHead`, account count, `StatusBadge`, and time in `zoneProvider`; tap -> `/home/publish-jobs/:id`; "See all" -> `/home/queue`; when empty, shows "Nothing scheduled yet" + "New post" button (`atLeast(edit)`, through `openComposerAt`).
  - **"Needs you"**: accounts in `needs_reconnect` or `revoked` (tap -> `/profile/accounts/:id`) plus the 3 newest `failed` or `partial` live jobs due in the last 7 days (tap -> `/home/publish-jobs/:id`); section omitted when empty. `GET /publish-jobs` takes one `status`, so this is two requests (`failed`, `partial`; `dryRun: false`, `from` 7 days ago, `pageSize: 3`) merged by `scheduledAt`; the age limit keeps an old failure from staying on Home for good.
  - Quick links card: Queue (`/home/queue`), History (`/home/history`), Media (`/profile/media`), Campaigns (`/profile/campaigns`), Brand profile (`/profile/brand`), Accounts (`/profile/accounts`), Target groups (`/profile/target-groups`).
- Profile screen adds links under workspace settings: Media library (`/profile/media`), Campaigns (`/profile/campaigns`), Brand profile (`/profile/brand`).
- `d6b_access_test.dart`: matrix test across `owner`, `view`, `edit`, `publish`, and limited `publish` delegate verifying gated actions across Media, Brand, Campaigns, Drafts, Composer, Publish sheet, Queue, History, and Job detail.

- [ ] **Step 1: Write failing tests.** Create `home_screen_test.dart` for the greeting and admin card as they are now, "Up next" (3 items + empty state + "See all"), "Needs you" (`needs_reconnect` account + the newest 3 of both `failed` and `partial` jobs, no dry runs, nothing older than 7 days, hidden when none), and pull-to-refresh invalidating jobs and accounts. Update `profile_screen_test.dart` for Media, Campaigns, and Brand profile links. Write `d6b_access_test.dart` verifying the 5-caller access matrix across every D6b screen.
- [ ] **Step 2: Run** `flutter test test/ui/screens/home_screen_test.dart test/ui/screens/profile_screen_test.dart test/ui/screens/d6b_access_test.dart`. Expected: FAIL.
- [ ] **Step 3: Implement** ARB keys + `flutter gen-l10n`, Home "Up next"/"Needs you", Profile links, and `placeholder_screens.dart` cleanup.
- [ ] **Step 4: Run** the tests above plus `flutter test test/ui/no_platform_ids_test.dart test/ui/l10n_test.dart && flutter analyze`. Expected: PASS.
- [ ] **Step 5: Commit** `feat(mobile): add Home Up next and Needs you lists, Profile links, and D6b access tests`.

---

## Finishing the branch

Done once by whoever runs the plan, after Task 11 and the final review. Never inside a subagent task.

- [ ] **Step 1: Run the full mobile gate** from `mobile/` in PowerShell:
  ```powershell
  dart format --output=none --set-exit-if-changed lib/main.dart lib/data lib/state lib/ui test integration_test
  flutter analyze
  flutter test
  flutter build apk --debug --flavor development --dart-define-from-file=config/development.json
  ```
  Expected: all four exit 0.
- [ ] **Step 2: Write `docs/plans/2026-12-28-d6b-media-compose-publish-queue-verification.md`** with the human checks (item, why an agent cannot do it, trigger):
  1. On an Android device or emulator against the dev stack (`cargo dev` / dev compose with mock agent), capture a photo with the camera and pick a large file from gallery/files; turn on airplane mode mid-upload, turn it back off, and confirm the upload resumes and completes; force-stop the app mid-upload, relaunch, and confirm Resume finishes the same session. With "Don't keep activities" on in the developer options, take a photo with the camera and confirm it is still added. Upload an animated GIF from the gallery and confirm it stays animated. Trigger: before merging D6b.
  2. From the Android build, compose a post with media and tags to the mock account, run a dry run, schedule a live post 2 minutes ahead with confirmation, watch it move from Home "Up next" / Queue to History with a remote link; then switch to a `publish` delegate workspace and publish live there too. Trigger: before merging D6b.
  3. Walk every D6b screen (Home Up next/Needs you, Media library, Brand profile, Campaigns, Drafts, Composer, Target picker, Publish sheet, Queue, History, Job detail) in light and dark on a phone and at >= 600px, checking contrast, 48px touch targets, overflow, and RTL mirroring. Trigger: before merging D6b.
  4. On an iOS device or simulator, pick a HEIC photo from the library and confirm it uploads as JPEG without `415 unsupported_media_type`, and capture a photo/video with the camera (verifying `Info.plist` prompts). Trigger: when a Mac is available, D6d at the latest.
- [ ] **Step 3: Update docs.** Update `AGENTS.md` ("Project state": record D6b) and `docs/contracts/03. publishing roadmap.md` (add "As built (D6b)" note under Phase D6 summarizing `MediaTransferClient`, upload session persistence, exact `TextMeasure` port, composer reducer, publish sheet, and adaptive polling).
- [ ] **Step 4: Write `docs/plans/2026-12-28-d6b-media-compose-publish-queue-deferred.md`** only if an issue truly cannot be fixed in this slice. Do not list D6c or D6d items already assigned in the D6 spec.
- [ ] **Step 5: Commit** `docs(plans): record D6b verification and as-built notes`.

---

## Verification

- All D6b unit, widget, LTR/RTL, 5-caller access matrix, Rust `text.rs`/`compose.rs` vector parity, OpenAPI enum completeness (`JobStatus`, `DeliveryStateDto`, `ParkReason`, `NoticeCode`), and `no_platform_ids` tests pass.
- `dart format`, `flutter analyze`, `flutter test`, and the development debug APK build succeed.
- `docs/plans/2026-10-26-b4-media-deferred-done.md` exists and `git grep b4-media-deferred.md` (outside this plan) finds no stale links.
- Human checks are recorded in `docs/plans/2026-12-28-d6b-media-compose-publish-queue-verification.md`.
