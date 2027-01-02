import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:postit/api/exports.dart';
import 'package:postit/data/http/api_error.dart';
import 'package:postit/data/repositories/posts_repository.dart';
import 'package:postit/state/composer_state.dart';
import 'package:postit/state/open_composer.dart';
import 'package:postit/state/providers.dart';
import 'package:postit/state/workspace.dart';

final postsRepositoryProvider = Provider<PostsRepository>((ref) {
  ref.watch(activeWorkspaceOwnerIdProvider);
  return PostsRepository(ref.watch(apiDioProvider));
});

class PostsListState {
  const PostsListState({required this.items, required this.total, required this.status, required this.campaignId});
  final List<PostSummaryDto> items;
  final int total;
  final PostStatusDto? status;
  final String? campaignId;
}

class PostsListNotifier extends AsyncNotifier<PostsListState> {
  static const _pageSize = 20;
  PostStatusDto? _status = PostStatusDto.draft;
  String? _campaignId;
  int _page = 1;
  bool _loadingMore = false;

  @override
  Future<PostsListState> build() async {
    ref.watch(activeWorkspaceOwnerIdProvider);
    final repo = ref.watch(postsRepositoryProvider);
    final page = await repo.list(status: _status, campaignId: _campaignId, page: 1, pageSize: _pageSize);
    _page = 1;
    _loadingMore = false;
    return PostsListState(items: page.data, total: page.total, status: _status, campaignId: _campaignId);
  }

  Future<void> setStatus(PostStatusDto? status) async {
    _status = status;
    ref.invalidateSelf();
    await future;
  }

  Future<void> setCampaign(String? campaignId) async {
    _campaignId = campaignId;
    ref.invalidateSelf();
    await future;
  }

  Future<void> refresh() async {
    ref.invalidateSelf();
    await future;
  }

  Future<void> loadMore() async {
    if (_loadingMore) return;
    final current = state.value;
    if (current == null || current.items.length >= current.total) return;
    _loadingMore = true;
    try {
      final next = await ref
          .read(postsRepositoryProvider)
          .list(status: _status, campaignId: _campaignId, page: _page + 1, pageSize: _pageSize);
      if (!ref.mounted) return;
      _page++;
      state = AsyncData(
        PostsListState(
          items: [...current.items, ...next.data],
          total: next.total,
          status: _status,
          campaignId: _campaignId,
        ),
      );
    } on Object {
      // Keep the current page; the next scroll tries again.
    } finally {
      _loadingMore = false;
    }
  }
}

final postsListProvider = AsyncNotifierProvider.autoDispose<PostsListNotifier, PostsListState>(PostsListNotifier.new);

const _unset = Object();

/// What the composer screen reads from [ComposerSessionController].
class ComposerSession {
  const ComposerSession({
    required this.state,
    this.loading = false,
    this.saving = false,
    this.conflict,
    this.lockedPostId,
    this.statusNotice,
    this.loadError,
    this.saveError,
    this.loadCount = 0,
    this.pendingInput = false,
  });

  final ComposerState state;
  final bool loading;
  final bool saving;
  final UnsavedSnapshot? conflict;
  final String? lockedPostId;
  final ({String text, String? jobId})? statusNotice;
  final Object? loadError;
  final Object? saveError;

  /// How many times a loaded post replaced the draft (a reload or a conflict). A generation started
  /// at one count and answered at another belongs to a draft that is gone.
  final int loadCount;

  /// Whether a field holds text that is not in the draft yet. It counts as an unsaved change.
  final bool pendingInput;

  ComposerSession copyWith({
    ComposerState? state,
    bool? loading,
    bool? saving,
    Object? conflict = _unset,
    Object? lockedPostId = _unset,
    Object? statusNotice = _unset,
    Object? loadError = _unset,
    Object? saveError = _unset,
    int? loadCount,
    bool? pendingInput,
  }) => ComposerSession(
    state: state ?? this.state,
    loading: loading ?? this.loading,
    saving: saving ?? this.saving,
    conflict: identical(conflict, _unset) ? this.conflict : conflict as UnsavedSnapshot?,
    lockedPostId: identical(lockedPostId, _unset) ? this.lockedPostId : lockedPostId as String?,
    statusNotice: identical(statusNotice, _unset) ? this.statusNotice : statusNotice as ({String text, String? jobId})?,
    loadError: identical(loadError, _unset) ? this.loadError : loadError,
    saveError: identical(saveError, _unset) ? this.saveError : saveError,
    loadCount: loadCount ?? this.loadCount,
    pendingInput: pendingInput ?? this.pendingInput,
  );
}

class ComposerSessionController extends Notifier<ComposerSession> {
  ComposerSessionController(this.token);

  final Object token;
  void Function(String id)? onCreated;

  final _pendingInputs = <({bool Function() hasText, void Function() commit})>{};

  /// Registers a field whose text enters the draft only when it is committed, such as a tag input:
  /// [hasText] says whether something is waiting in it, and [commit] puts that into the draft.
  /// [save] commits first, so nothing the user typed is left out. The field calls
  /// [pendingInputChanged] whenever its text changes. Returns the call that unregisters it.
  void Function() trackPendingInput({required bool Function() hasText, required void Function() commit}) {
    final input = (hasText: hasText, commit: commit);
    _pendingInputs.add(input);
    return () {
      _pendingInputs.remove(input);
      // A field unregisters while widgets are being built or removed, when state must not change.
      Future.microtask(pendingInputChanged);
    };
  }

  void pendingInputChanged() {
    if (!ref.mounted) return;
    final pending = _pendingInputs.any((input) => input.hasText());
    if (pending != state.pendingInput) state = state.copyWith(pendingInput: pending);
  }

  void commitPendingInputs() {
    for (final input in [..._pendingInputs]) {
      if (input.hasText()) input.commit();
    }
    pendingInputChanged();
  }

  @override
  ComposerSession build() {
    final open = ref.read(openComposerProvider);
    open.attach(token, () => state.state, hasPendingInput: () => state.pendingInput);
    ref.onDispose(() => open.detach(token));
    return ComposerSession(state: emptyComposerState());
  }

  void dispatch(ComposerAction action) {
    state = state.copyWith(state: reduceComposer(state.state, action), saveError: null);
  }

  /// Loads [postId], or starts a new post for `'new'`. Takes a kept draft for this workspace and
  /// this post into [ComposerSession.conflict] when one exists.
  Future<void> load(String postId) async {
    state = state.copyWith(loading: true, loadError: null, saveError: null, conflict: null, lockedPostId: null);
    if (postId == 'new') {
      final fresh = emptyComposerState();
      final owner = ref.read(activeWorkspaceOwnerIdProvider);
      final kept = ref.read(openComposerProvider).take(ownerId: owner, postId: null);
      UnsavedSnapshot? conflict;
      if (kept != null) {
        final patch = changedFields(kept.base, fresh.base);
        if (patch.isNotEmpty) {
          conflict = UnsavedSnapshot(
            basePatch: patch,
            targets: null,
            overrides: const {},
            removed: const [],
            generationId: null,
          );
        }
      }
      state = state.copyWith(
        state: fresh,
        loading: false,
        conflict: conflict,
        loadError: null,
        loadCount: state.loadCount + 1,
      );
      return;
    }
    try {
      final fetched = await ref.read(postsRepositoryProvider).get(postId);
      if (!ref.mounted) return;
      final loaded = reduceComposer(emptyComposerState(), LoadPost(fetched.data, fetched.etag));
      final owner = ref.read(activeWorkspaceOwnerIdProvider);
      final kept = ref.read(openComposerProvider).take(ownerId: owner, postId: postId);
      UnsavedSnapshot? conflict;
      if (kept != null) {
        final patch = changedFields(kept.base, loaded.base);
        if (patch.isNotEmpty) {
          conflict = UnsavedSnapshot(
            basePatch: patch,
            targets: null,
            overrides: const {},
            removed: const [],
            generationId: null,
          );
        }
      }
      state = state.copyWith(
        state: loaded,
        loading: false,
        conflict: conflict,
        loadError: null,
        loadCount: state.loadCount + 1,
      );
    } on Object catch (e) {
      if (!ref.mounted) return;
      state = state.copyWith(loading: false, loadError: e);
    }
  }

  /// Reads the server's version again, keeping any conflict card shown.
  Future<void> reload() async {
    final id = state.state.postId;
    if (id == null) return;
    try {
      final fresh = await ref.read(postsRepositoryProvider).get(id);
      if (!ref.mounted) return;
      state = state.copyWith(
        state: reduceComposer(state.state, LoadPost(fresh.data, fresh.etag)),
        saveError: null,
        loadError: null,
        loadCount: state.loadCount + 1,
      );
    } on Object catch (e) {
      if (!ref.mounted) return;
      state = state.copyWith(saveError: e);
    }
  }

  Map<String, Object?> _createBody(ComposerState s) {
    final base = s.base;
    return {
      'kind': 'post',
      'text': base.text,
      'link': base.link,
      'tags': base.tags,
      'media': [
        for (var position = 0; position < base.media.length; position++)
          {'media_id': base.media[position].mediaId, 'position': position, 'alt_text': base.media[position].altText},
      ],
      'disclose_ai_generated': base.discloseAiGenerated,
      'campaign_id': base.campaignId,
      'targets': s.targets,
      'generation_id': s.generationId,
    };
  }

  /// Saves what is unsaved step by step: the shared post first, then each changed override. A
  /// failure keeps every finished step recorded, so the next save sends only what remains.
  Future<bool> save() async {
    if (state.saving) return false;
    commitPendingInputs();
    final first = state.state;
    state = state.copyWith(saving: true, saveError: null, lockedPostId: null);
    var ok = false;
    try {
      final repo = ref.read(postsRepositoryProvider);
      if (first.postId == null) {
        final created = await repo.create(_createBody(first));
        if (!ref.mounted) return false;
        dispatch(MarkSavedStep.base(created.data, created.etag, first.generationId));
      } else {
        final body = basePatchBody(first);
        if (body.isNotEmpty) {
          final pushed = await repo.patch(first.postId!, body, etag: first.etag ?? '');
          if (!ref.mounted) return false;
          dispatch(MarkSavedStep.base(pushed.data, pushed.etag, first.generationId));
        }
      }
      final id = state.state.postId!;
      final changed = changedOverrides(state.state);
      for (final account in changed.put) {
        final now = state.state;
        final override = now.overrides[account]!;
        final put = await repo.putOverride(
          id,
          account,
          patch: override.patch,
          options: override.options,
          etag: now.etag ?? '',
        );
        if (!ref.mounted) return false;
        dispatch(MarkSavedStep.override(put.data, put.etag, account));
      }
      for (final account in changed.remove) {
        try {
          final deleted = await repo.deleteOverride(id, account, etag: state.state.etag ?? '');
          if (!ref.mounted) return false;
          dispatch(MarkSavedStep.override(deleted.data, deleted.etag, account));
        } on ApiError catch (e) {
          if (!ref.mounted) return false;
          if (e.status == 404) {
            dispatch(OverrideGone(account));
          } else {
            rethrow;
          }
        }
      }
      ok = true;
      state = state.copyWith(conflict: null, saveError: null);
    } on ApiError catch (e) {
      if (!ref.mounted) return false;
      if (e.code == 'version_conflict') {
        final snapshot = snapshotOf(state.state);
        try {
          final fresh = await ref.read(postsRepositoryProvider).get(state.state.postId ?? '');
          if (!ref.mounted) return false;
          state = state.copyWith(
            state: reduceComposer(state.state, LoadPost(fresh.data, fresh.etag)),
            conflict: snapshot,
            saveError: null,
            loadCount: state.loadCount + 1,
          );
        } on Object catch (reloadError) {
          if (!ref.mounted) return false;
          state = state.copyWith(saveError: reloadError);
        }
      } else if (e.code == 'post_locked') {
        state = state.copyWith(lockedPostId: state.state.postId);
      } else {
        state = state.copyWith(saveError: e);
      }
    } on Object catch (e) {
      if (!ref.mounted) return false;
      state = state.copyWith(saveError: e);
    } finally {
      if (ref.mounted) {
        state = state.copyWith(saving: false);
        // Drafts stays mounted behind the composer. Refresh once even if a later override failed.
        if (state.state.version != first.version) ref.invalidate(postsListProvider);
        if (first.postId == null && state.state.postId != null) {
          onCreated?.call(state.state.postId!);
        }
      }
    }
    return ok;
  }

  void reapplyConflict() {
    final snapshot = state.conflict;
    if (snapshot == null) return;
    state = state.copyWith(
      state: reduceComposer(state.state, ReapplySnapshot(snapshot)),
      conflict: null,
      saveError: null,
    );
  }

  void clearConflict() => state = state.copyWith(conflict: null);

  Future<bool> deletePost() async {
    final current = state.state;
    final id = current.postId;
    if (id == null) return false;
    try {
      await ref.read(postsRepositoryProvider).delete(id, etag: current.etag ?? '');
      if (!ref.mounted) return false;
      state = state.copyWith(conflict: null, saveError: null);
      return true;
    } on Object catch (e) {
      if (!ref.mounted) return false;
      state = state.copyWith(saveError: e);
      return false;
    }
  }

  void setStatusNotice(({String text, String? jobId})? notice) => state = state.copyWith(statusNotice: notice);
}

final composerSessionProvider = NotifierProvider.autoDispose.family<ComposerSessionController, ComposerSession, Object>(
  ComposerSessionController.new,
);
