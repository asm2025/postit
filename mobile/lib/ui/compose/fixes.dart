import 'package:postit/api/exports.dart';
import 'package:postit/state/composer_state.dart';

int? _keptCount(Violation violation) {
  final max = violation.params?.additionalProperties['max'];
  if (violation.code == ViolationCode.mediaCount && max is num && max > 0) return max.toInt();
  return null;
}

/// What a fix the user can apply does: an action on the draft, a place to put the cursor, or
/// nothing (`fit` and `trim` stay hints until the media tools arrive).
///
/// `accountId` is the target account, or null for the shared post.
({ComposerAction? action, String? focusAccountId, int? focusMax}) applyViolationFix(
  ComposerState state,
  String? accountId,
  Violation violation,
) {
  final fix = violation.fix;
  if (fix == null) return (action: null, focusAccountId: null, focusMax: null);
  if (fix is RemoveMediaFix) {
    final keep = _keptCount(violation);
    List<T> without<T>(List<T> items) {
      if (fix.index != null) {
        return [
          for (var i = 0; i < items.length; i++)
            if (i != fix.index) items[i],
        ];
      }
      if (keep == null) return [];
      return items.take(keep).toList();
    }

    if (accountId == null) {
      return (action: SetBase({'media': without(state.base.media)}), focusAccountId: null, focusMax: null);
    }
    final own = state.overrides[accountId];
    final rawMedia = own?.patch['media'];
    final ids = rawMedia is List
        ? rawMedia.cast<String>().toList()
        : [for (final media in state.base.media) media.mediaId];
    final next = without(ids);
    final patch = {...?own?.patch, 'media': next};
    return (
      action: SetOverride(accountId, TargetOverride(patch: patch, options: {...?own?.options})),
      focusAccountId: null,
      focusMax: null,
    );
  }
  if (fix is ShortenTextFix) {
    if (accountId == null) {
      return (action: null, focusAccountId: null, focusMax: fix.max);
    }
    final own = state.overrides[accountId];
    if (own != null && own.patch['text'] != null) {
      return (action: null, focusAccountId: accountId, focusMax: fix.max);
    }
    final action = SetOverride(
      accountId,
      TargetOverride(patch: {...?own?.patch, 'text': state.base.text}, options: {...?own?.options}),
    );
    return (action: action, focusAccountId: accountId, focusMax: fix.max);
  }
  return (action: null, focusAccountId: null, focusMax: null);
}
