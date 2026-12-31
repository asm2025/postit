import 'dart:convert';

import 'package:postit/api/exports.dart';
import 'package:postit/data/repositories/posts_repository.dart';

/// One attached file: its media ID and optional alt text.
typedef MediaRef = ({String mediaId, String? altText});

class BaseFields {
  const BaseFields({
    required this.text,
    required this.link,
    required this.tags,
    required this.media,
    required this.discloseAiGenerated,
    required this.campaignId,
  });

  final String text;
  final String? link;
  final List<String> tags;
  final List<MediaRef> media;
  final bool discloseAiGenerated;
  final String? campaignId;
}

/// What one target changes: its own text, link, tags, media subset, or email document, and
/// its publish options. [patch] never carries `options`.
class TargetOverride {
  const TargetOverride({required this.patch, required this.options});
  final Map<String, Object?> patch;
  final Map<String, Object?> options;
}

class BeforeDraft {
  const BeforeDraft({required this.base, required this.overrides, required this.generationId});
  final BaseFields base;
  final Map<String, TargetOverride> overrides;
  final String? generationId;
}

class SavedContent {
  const SavedContent({required this.base, required this.targets, required this.overrides, required this.generationId});
  final BaseFields base;
  final List<String> targets;
  final Map<String, TargetOverride> overrides;
  final String? generationId;
}

/// The unsaved work a conflict keeps: only what the user changed, so putting it back over a
/// newer version keeps what the other tab saved in every field the user did not touch.
class UnsavedSnapshot {
  const UnsavedSnapshot({
    required this.basePatch,
    required this.targets,
    required this.overrides,
    required this.removed,
    required this.generationId,
  });

  /// The fields of the shared post the user changed, keyed as [SetBase]'s patch.
  final Map<String, Object?> basePatch;

  /// The accounts picked, when the user changed them; null when they did not.
  final List<String>? targets;

  /// The overrides the user added or changed, whole.
  final Map<String, TargetOverride> overrides;

  /// Accounts whose override the user removed.
  final List<String> removed;

  final String? generationId;
}

const _unset = Object();

class ComposerState {
  const ComposerState({
    required this.postId,
    required this.etag,
    required this.version,
    required this.status,
    required this.hasLiveHistory,
    required this.base,
    required this.targets,
    required this.overrides,
    required this.generationId,
    required this.beforeDraft,
    required this.saved,
    required this.lastPublished,
  });

  final String? postId;
  final String? etag;
  final int? version;
  final PostStatusDto? status;
  final bool hasLiveHistory;
  final BaseFields base;
  final List<String> targets;
  final Map<String, TargetOverride> overrides;
  final String? generationId;
  final BeforeDraft? beforeDraft;
  final SavedContent? saved;
  final List<LastPublishedDto> lastPublished;

  ComposerState copyWith({Object? beforeDraft = _unset, Object? generationId = _unset, Object? saved = _unset}) =>
      ComposerState(
        postId: postId,
        etag: etag,
        version: version,
        status: status,
        hasLiveHistory: hasLiveHistory,
        base: base,
        targets: targets,
        overrides: overrides,
        generationId: identical(generationId, _unset) ? this.generationId : generationId as String?,
        beforeDraft: identical(beforeDraft, _unset) ? this.beforeDraft : beforeDraft as BeforeDraft?,
        saved: identical(saved, _unset) ? this.saved : saved as SavedContent?,
        lastPublished: lastPublished,
      );
}

sealed class ComposerAction {
  const ComposerAction();
}

class LoadPost extends ComposerAction {
  const LoadPost(this.loaded, this.etag);
  final LoadedPost loaded;
  final String? etag;
}

class SetBase extends ComposerAction {
  const SetBase(this.patch);
  final Map<String, Object?> patch;
}

class SetTargets extends ComposerAction {
  const SetTargets(this.targets);
  final List<String> targets;
}

class SetOverride extends ComposerAction {
  const SetOverride(this.account, this.override);
  final String account;
  final TargetOverride? override;
}

class ApplyDraft extends ComposerAction {
  const ApplyDraft(this.draft, this.generationId, this.sent);
  final AiDraftDto draft;
  final String generationId;
  final List<String> sent;
}

class UndoDraft extends ComposerAction {
  const UndoDraft();
}

class MarkSaved extends ComposerAction {
  const MarkSaved(this.loaded, this.etag);
  final LoadedPost loaded;
  final String? etag;
}

class MarkSavedStep extends ComposerAction {
  const MarkSavedStep.base(this.loaded, this.etag, this.generationId) : account = null;
  const MarkSavedStep.override(this.loaded, this.etag, this.account) : generationId = null;
  final LoadedPost loaded;
  final String? etag;
  final String? account;
  final String? generationId;
}

class OverrideGone extends ComposerAction {
  const OverrideGone(this.account);
  final String account;
}

class ReapplySnapshot extends ComposerAction {
  const ReapplySnapshot(this.snapshot);
  final UnsavedSnapshot snapshot;
}

BaseFields _emptyBase() =>
    const BaseFields(text: '', link: null, tags: [], media: [], discloseAiGenerated: false, campaignId: null);

ComposerState emptyComposerState() => ComposerState(
  postId: null,
  etag: null,
  version: null,
  status: null,
  hasLiveHistory: false,
  base: _emptyBase(),
  targets: const [],
  overrides: const {},
  generationId: null,
  beforeDraft: null,
  saved: null,
  lastPublished: const [],
);

Object? _deepCopyValue(Object? value) {
  if (value is Map) {
    return <String, Object?>{for (final entry in value.entries) entry.key.toString(): _deepCopyValue(entry.value)};
  }
  if (value is List) return [for (final item in value) _deepCopyValue(item)];
  return value;
}

Map<String, Object?> _copyPatch(Map<String, Object?> patch) => _deepCopyValue(patch) as Map<String, Object?>;

TargetOverride _copyOverride(TargetOverride override) => TargetOverride(
  patch: _copyPatch(override.patch),
  options: _deepCopyValue(override.options) as Map<String, Object?>,
);

Map<String, TargetOverride> _copyOverrides(Map<String, TargetOverride> overrides) => {
  for (final entry in overrides.entries) entry.key: _copyOverride(entry.value),
};

BaseFields _copyBase(BaseFields base) => BaseFields(
  text: base.text,
  link: base.link,
  tags: [...base.tags],
  media: [...base.media],
  discloseAiGenerated: base.discloseAiGenerated,
  campaignId: base.campaignId,
);

Object? _canonical(Object? value) {
  if (value is Map) {
    final keys = [
      for (final key in value.keys)
        if (value[key] != null) key.toString(),
    ]..sort();
    return {for (final key in keys) key: _canonical(value[key])};
  }
  if (value is List) return [for (final item in value) _canonical(item)];
  return value;
}

String _stable(Object? value) => jsonEncode(_canonical(value));

bool _sameValue(Object? a, Object? b) => _stable(a) == _stable(b);

List<String> _sorted(Iterable<String> values) {
  final list = [...values];
  list.sort();
  return list;
}

Map<String, Object?> _baseMap(BaseFields base) => {
  'text': base.text,
  'link': base.link,
  'tags': base.tags,
  'media': [
    for (final media in base.media) {'media_id': media.mediaId, 'alt_text': media.altText},
  ],
  'disclose_ai_generated': base.discloseAiGenerated,
  'campaign_id': base.campaignId,
};

Map<String, Object?> _comparable(TargetOverride override) => {
  'patch': override.patch,
  'options': override.options,
  'removesLink': override.patch.containsKey('link') && override.patch['link'] == null,
};

Map<String, Object?> _normalized({
  required BaseFields base,
  required List<String> targets,
  required Map<String, TargetOverride> overrides,
}) => {
  'base': _baseMap(base),
  'targets': _sorted(targets),
  'overrides': {for (final entry in overrides.entries) entry.key: _comparable(entry.value)},
};

Map<String, Object?> _withoutOptions(Map<String, Object?>? patch) {
  if (patch == null) return {};
  final out = _copyPatch(patch)..remove('options');
  return out;
}

Map<String, Object?> _postOverridePatch(PostOverride override) {
  final map = Map<String, Object?>.from(override.toJson())..remove('options');
  return map;
}

Map<String, Object?> _differingFrom(Map<String, Object?> shared, Map<String, Object?> patch) {
  final out = _copyPatch(patch);
  if (out.containsKey('text') && out['text'] == shared['text']) out.remove('text');
  if (out.containsKey('link') && out['link'] == shared['link']) out.remove('link');
  final tags = out['tags'];
  if (tags is List) {
    final sharedTags = (shared['tags'] as List).cast<String>();
    final same =
        tags.length == sharedTags.length &&
        List.generate(tags.length, (i) => tags[i] == sharedTags[i]).every((same) => same);
    if (same) out.remove('tags');
  }
  return out;
}

BaseFields _baseOf(PostDto post) {
  final media = [...post.media]..sort((a, b) => (a.position ?? 0).compareTo(b.position ?? 0));
  return BaseFields(
    text: post.text,
    link: post.link,
    tags: [...post.tags],
    media: [for (final item in media) (mediaId: item.mediaId, altText: item.altText)],
    discloseAiGenerated: post.discloseAiGenerated,
    campaignId: post.campaignId,
  );
}

Map<String, TargetOverride> _overridesOf(LoadedPost loaded) {
  final out = <String, TargetOverride>{};
  for (final override in loaded.post.overrides) {
    out[override.accountId] = TargetOverride(
      patch: _withoutOptions(loaded.overridePatches[override.accountId]),
      options: Map<String, Object?>.from(override.options.additionalProperties),
    );
  }
  return out;
}

ComposerState _fromPost(LoadedPost loaded, String? etag, String? generationId, {BeforeDraft? beforeDraft}) {
  final post = loaded.post;
  final base = _baseOf(post);
  final targets = [...post.targets];
  final overrides = _overridesOf(loaded);
  return ComposerState(
    postId: post.id,
    etag: etag,
    version: post.version,
    status: post.status,
    hasLiveHistory: post.hasLiveHistory,
    base: base,
    targets: targets,
    overrides: overrides,
    generationId: generationId,
    beforeDraft: beforeDraft,
    saved: SavedContent(
      base: _copyBase(base),
      targets: [...targets],
      overrides: _copyOverrides(overrides),
      generationId: generationId,
    ),
    lastPublished: [...post.lastPublished],
  );
}

Map<String, TargetOverride> _prunedMedia(Map<String, TargetOverride> overrides, List<MediaRef> media) {
  final ids = {for (final item in media) item.mediaId};
  final out = <String, TargetOverride>{};
  for (final entry in overrides.entries) {
    final override = entry.value;
    final subset = override.patch['media'];
    if (subset == null || (ids.isNotEmpty && subset is List && subset.every(ids.contains))) {
      out[entry.key] = override;
      continue;
    }
    final patch = _copyPatch(override.patch);
    if (ids.isEmpty) {
      patch.remove('media');
    } else if (subset is List) {
      patch['media'] = [
        for (final id in subset)
          if (ids.contains(id)) id,
      ];
    }
    out[entry.key] = TargetOverride(patch: patch, options: override.options);
  }
  return out;
}

TargetOverride _pinnedTo(BaseFields base) => TargetOverride(
  patch: {
    'text': base.text,
    'tags': [...base.tags],
    'link': base.link,
  },
  options: {},
);

BaseFields _applyBasePatch(BaseFields base, Map<String, Object?> patch) {
  var text = base.text;
  var link = base.link;
  var tags = base.tags;
  var media = base.media;
  var disclose = base.discloseAiGenerated;
  var campaign = base.campaignId;
  if (patch.containsKey('text')) text = patch['text'] as String? ?? '';
  if (patch.containsKey('link')) link = patch['link'] as String?;
  if (patch.containsKey('tags')) tags = List<String>.unmodifiable((patch['tags'] as List).cast<String>());
  if (patch.containsKey('media')) media = List<MediaRef>.unmodifiable((patch['media'] as List).cast<MediaRef>());
  if (patch.containsKey('disclose_ai_generated')) disclose = patch['disclose_ai_generated'] as bool? ?? disclose;
  if (patch.containsKey('campaign_id')) campaign = patch['campaign_id'] as String?;
  return BaseFields(
    text: text,
    link: link,
    tags: tags,
    media: media,
    discloseAiGenerated: disclose,
    campaignId: campaign,
  );
}

ComposerState reduceComposer(ComposerState state, ComposerAction action) {
  switch (action) {
    case LoadPost(:final loaded, :final etag):
      return _fromPost(loaded, etag, null);
    case SetBase(:final patch):
      final base = _applyBasePatch(state.base, patch);
      final overrides = patch.containsKey('media') ? _prunedMedia(state.overrides, base.media) : state.overrides;
      return ComposerState(
        postId: state.postId,
        etag: state.etag,
        version: state.version,
        status: state.status,
        hasLiveHistory: state.hasLiveHistory,
        base: base,
        targets: state.targets,
        overrides: overrides,
        generationId: state.generationId,
        beforeDraft: null,
        saved: state.saved,
        lastPublished: state.lastPublished,
      );
    case SetTargets(:final targets):
      final overrides = {
        for (final entry in state.overrides.entries)
          if (targets.contains(entry.key)) entry.key: entry.value,
      };
      return ComposerState(
        postId: state.postId,
        etag: state.etag,
        version: state.version,
        status: state.status,
        hasLiveHistory: state.hasLiveHistory,
        base: state.base,
        targets: List.unmodifiable(targets),
        overrides: overrides,
        generationId: state.generationId,
        beforeDraft: null,
        saved: state.saved,
        lastPublished: state.lastPublished,
      );
    case SetOverride(:final account, :final override):
      final overrides = Map<String, TargetOverride>.from(state.overrides)..remove(account);
      if (override != null) {
        overrides[account] = TargetOverride(
          patch: _withoutOptions(override.patch),
          options: _deepCopyValue(override.options) as Map<String, Object?>,
        );
      }
      return ComposerState(
        postId: state.postId,
        etag: state.etag,
        version: state.version,
        status: state.status,
        hasLiveHistory: state.hasLiveHistory,
        base: state.base,
        targets: state.targets,
        overrides: overrides,
        generationId: state.generationId,
        beforeDraft: null,
        saved: state.saved,
        lastPublished: state.lastPublished,
      );
    case ApplyDraft(:final draft, :final generationId, :final sent):
      final overrides = _copyOverrides(state.overrides);
      for (final account in state.targets) {
        if (sent.contains(account)) continue;
        // An override that leaves the text, tags, or link to the shared post would take the new ones.
        final pinned = _pinnedTo(state.base);
        final own = overrides[account];
        overrides[account] = TargetOverride(
          patch: {...pinned.patch, ...?own?.patch},
          options: own?.options ?? pinned.options,
        );
      }
      final shared = <String, Object?>{
        'text': draft.post.text,
        'link': draft.post.link,
        'tags': draft.post.tags ?? const <String>[],
      };
      final empty = <String>{};
      for (final entry in draft.overrides.entries) {
        final account = entry.key;
        if (!state.targets.contains(account)) continue;
        final own = TargetOverride(
          patch: _differingFrom(shared, _withoutOptions(_postOverridePatch(entry.value))),
          options: overrides.containsKey(account)
              ? _deepCopyValue(overrides[account]!.options) as Map<String, Object?>
              : {},
        );
        if (own.patch.isNotEmpty || own.options.isNotEmpty) {
          overrides[account] = own;
        } else {
          empty.add(account);
        }
      }
      overrides.removeWhere((account, _) => empty.contains(account));
      return ComposerState(
        postId: state.postId,
        etag: state.etag,
        version: state.version,
        status: state.status,
        hasLiveHistory: state.hasLiveHistory,
        base: BaseFields(
          text: draft.post.text,
          link: draft.post.link,
          tags: List.unmodifiable(draft.post.tags ?? const <String>[]),
          media: state.base.media,
          discloseAiGenerated: true,
          campaignId: state.base.campaignId,
        ),
        targets: state.targets,
        overrides: overrides,
        generationId: generationId,
        beforeDraft: BeforeDraft(
          base: _copyBase(state.base),
          overrides: _copyOverrides(state.overrides),
          generationId: state.generationId,
        ),
        saved: state.saved,
        lastPublished: state.lastPublished,
      );
    case UndoDraft():
      final before = state.beforeDraft;
      if (before == null) return state;
      return ComposerState(
        postId: state.postId,
        etag: state.etag,
        version: state.version,
        status: state.status,
        hasLiveHistory: state.hasLiveHistory,
        base: _copyBase(before.base),
        targets: state.targets,
        overrides: _copyOverrides(before.overrides),
        generationId: before.generationId,
        beforeDraft: null,
        saved: state.saved,
        lastPublished: state.lastPublished,
      );
    case MarkSaved(:final loaded, :final etag):
      return _fromPost(loaded, etag, state.generationId, beforeDraft: state.beforeDraft);
    case MarkSavedStep(:final loaded, :final etag, :final account, :final generationId):
      final server = _fromPost(loaded, etag, null);
      final previous = state.saved;
      final saved =
          previous ??
          const SavedContent(
            base: BaseFields(text: '', link: null, tags: [], media: [], discloseAiGenerated: false, campaignId: null),
            targets: [],
            overrides: {},
            generationId: null,
          );
      final SavedContent next;
      if (account == null) {
        next = SavedContent(
          base: server.base,
          targets: server.targets,
          overrides: saved.overrides,
          generationId: generationId,
        );
      } else {
        final overrides = Map<String, TargetOverride>.from(saved.overrides)..remove(account);
        if (server.overrides[account] case final override?) overrides[account] = override;
        next = SavedContent(
          base: saved.base,
          targets: saved.targets,
          overrides: overrides,
          generationId: saved.generationId,
        );
      }
      return ComposerState(
        postId: loaded.post.id,
        etag: action.etag,
        version: loaded.post.version,
        status: loaded.post.status,
        hasLiveHistory: loaded.post.hasLiveHistory,
        base: state.base,
        targets: state.targets,
        overrides: state.overrides,
        generationId: state.generationId,
        beforeDraft: state.beforeDraft,
        saved: next,
        lastPublished: [...loaded.post.lastPublished],
      );
    case OverrideGone(:final account):
      final saved = state.saved;
      if (saved == null) return state;
      final overrides = Map<String, TargetOverride>.from(saved.overrides)..remove(account);
      return state.copyWith(
        saved: SavedContent(
          base: saved.base,
          targets: saved.targets,
          overrides: overrides,
          generationId: saved.generationId,
        ),
      );
    case ReapplySnapshot(:final snapshot):
      final targets = snapshot.targets ?? state.targets;
      final overrides = <String, TargetOverride>{
        for (final entry in state.overrides.entries)
          if (!snapshot.removed.contains(entry.key)) entry.key: entry.value,
        ..._copyOverrides(snapshot.overrides),
      };
      final base = _applyBasePatch(state.base, snapshot.basePatch);
      return ComposerState(
        postId: state.postId,
        etag: state.etag,
        version: state.version,
        status: state.status,
        hasLiveHistory: state.hasLiveHistory,
        base: base,
        targets: List.unmodifiable(targets),
        overrides: Map.fromEntries(overrides.entries.where((entry) => targets.contains(entry.key))),
        generationId: snapshot.generationId ?? state.generationId,
        beforeDraft: null,
        saved: state.saved,
        lastPublished: state.lastPublished,
      );
  }
}

/// Whether what the user sees differs from what the server holds (or, for a new post, from an
/// empty one).
bool isComposerDirty(ComposerState state) {
  final saved = state.saved;
  final reference = saved == null
      ? _normalized(base: _emptyBase(), targets: const [], overrides: const {})
      : _normalized(base: saved.base, targets: saved.targets, overrides: saved.overrides);
  return !_sameValue(_normalized(base: state.base, targets: state.targets, overrides: state.overrides), reference);
}

/// The overrides to write after the post itself: those new or changed (`put`) and those gone
/// (`remove`).
({List<String> put, List<String> remove}) changedOverrides(ComposerState state) {
  final saved = state.saved?.overrides ?? const <String, TargetOverride>{};
  final put = [
    for (final entry in state.overrides.entries)
      if (state.targets.contains(entry.key) &&
          (saved[entry.key] == null || !_sameValue(_comparable(entry.value), _comparable(saved[entry.key]!))))
        entry.key,
  ];
  final remove = [
    for (final account in saved.keys)
      if (!state.overrides.containsKey(account)) account,
  ];
  return (put: put, remove: remove);
}

/// Whether the shared post or its targets differ from the server's: the part a `PATCH` carries.
bool baseChanged(ComposerState state) {
  final saved = state.saved;
  final savedBase = saved?.base ?? _emptyBase();
  final savedTargets = saved?.targets ?? const <String>[];
  return !_sameValue(_baseMap(state.base), _baseMap(savedBase)) ||
      !_sameValue(_sorted(state.targets), _sorted(savedTargets));
}

/// The fields of [base] that differ from [reference], copied, keyed as [SetBase]'s patch.
Map<String, Object?> changedFields(BaseFields base, BaseFields reference) {
  final out = <String, Object?>{};
  if (!_sameValue(base.text, reference.text)) out['text'] = base.text;
  if (!_sameValue(base.link, reference.link)) out['link'] = base.link;
  if (!_sameValue(base.tags, reference.tags)) out['tags'] = [...base.tags];
  if (!_sameValue(_baseMap(base)['media'], _baseMap(reference)['media'])) out['media'] = [...base.media];
  if (!_sameValue(base.discloseAiGenerated, reference.discloseAiGenerated)) {
    out['disclose_ai_generated'] = base.discloseAiGenerated;
  }
  if (!_sameValue(base.campaignId, reference.campaignId)) out['campaign_id'] = base.campaignId;
  return out;
}

/// What a conflict must not lose: everything unsaved, in a form that can be put back over a
/// newer version.
UnsavedSnapshot snapshotOf(ComposerState state) {
  final changed = changedOverrides(state);
  final saved = state.saved;
  final savedBase = saved?.base ?? _emptyBase();
  final savedTargets = saved?.targets ?? const <String>[];
  return UnsavedSnapshot(
    basePatch: changedFields(state.base, savedBase),
    targets: _sameValue(_sorted(state.targets), _sorted(savedTargets)) ? null : [...state.targets],
    overrides: {for (final account in changed.put) account: _copyOverride(state.overrides[account]!)},
    removed: changed.remove,
    generationId: state.generationId != saved?.generationId ? state.generationId : null,
  );
}

/// The fields of the shared post that differ from the server's, as a `PATCH` body (`null`
/// clears one).
Map<String, Object?> basePatchBody(ComposerState state) {
  final savedBase = state.saved?.base ?? _emptyBase();
  final savedTargets = state.saved?.targets ?? const <String>[];
  final base = state.base;
  final body = <String, Object?>{};
  if (base.text != savedBase.text) body['text'] = base.text;
  if (!_sameValue(base.link, savedBase.link)) body['link'] = base.link;
  if (!_sameValue(base.tags, savedBase.tags)) body['tags'] = base.tags;
  if (!_sameValue(_baseMap(base)['media'], _baseMap(savedBase)['media'])) {
    body['media'] = [
      for (var position = 0; position < base.media.length; position++)
        {'media_id': base.media[position].mediaId, 'position': position, 'alt_text': base.media[position].altText},
    ];
  }
  if (base.discloseAiGenerated != savedBase.discloseAiGenerated) {
    body['disclose_ai_generated'] = base.discloseAiGenerated;
  }
  if (!_sameValue(base.campaignId, savedBase.campaignId)) body['campaign_id'] = base.campaignId;
  if (!_sameValue(_sorted(state.targets), _sorted(savedTargets))) body['targets'] = state.targets;
  if (state.generationId != null && state.generationId != state.saved?.generationId) {
    body['generation_id'] = state.generationId;
  }
  return body;
}
