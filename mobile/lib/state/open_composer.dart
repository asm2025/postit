import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:postit/state/composer_state.dart';

/// The shared post a forced workspace switch kept for later, in that workspace and for that
/// post only.
typedef KeptDraft = ({String? ownerId, String? postId, BaseFields base});

/// The one open composer, tracked outside any screen so a hidden tab's paused subscriptions
/// never hide unsaved work from the leave guard or a forced workspace switch.
class OpenComposer {
  Object? _token;
  ComposerState Function()? _read;
  bool Function()? _hasPendingInput;
  KeptDraft? _kept;

  void attach(Object token, ComposerState Function() read, {bool Function()? hasPendingInput}) {
    _token = token;
    _read = read;
    _hasPendingInput = hasPendingInput;
  }

  void detach(Object token) {
    if (identical(_token, token)) {
      _token = null;
      _read = null;
      _hasPendingInput = null;
    }
  }

  bool get isDirty {
    final read = _read;
    if (read == null) return false;
    return isComposerDirty(read()) || (_hasPendingInput?.call() ?? false);
  }

  /// Whether the attached composer is editing [postId] (`null` for a post not saved yet).
  bool showsPost(String? postId) {
    final read = _read;
    if (read == null) return false;
    return read().postId == postId;
  }

  /// Keeps the open composer's shared post when it is dirty, before a workspace switch.
  void keepFor(String? ownerId) {
    final read = _read;
    if (read == null) return;
    final state = read();
    if (!isComposerDirty(state)) return;
    _kept = (ownerId: ownerId, postId: state.postId, base: _copyBase(state.base));
  }

  /// Gives the kept draft back once, and only to the same workspace and the same post:
  /// another one neither shows it nor drops it.
  KeptDraft? take({required String? ownerId, required String? postId}) {
    final kept = _kept;
    if (kept == null) return null;
    if (kept.ownerId != ownerId || kept.postId != postId) return null;
    _kept = null;
    return kept;
  }

  /// Drops the open composer and any kept draft, when the session ends or the user discarded it.
  void forget() {
    _token = null;
    _read = null;
    _hasPendingInput = null;
    _kept = null;
  }
}

BaseFields _copyBase(BaseFields base) => BaseFields(
  text: base.text,
  link: base.link,
  tags: [...base.tags],
  media: [...base.media],
  discloseAiGenerated: base.discloseAiGenerated,
  campaignId: base.campaignId,
);

final openComposerProvider = Provider<OpenComposer>((ref) => OpenComposer());
