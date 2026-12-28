import 'package:flutter_test/flutter_test.dart';
import 'package:postit/api/exports.dart';
import 'package:postit/state/composer_state.dart';
import 'package:postit/ui/compose/fixes.dart';

Violation _fixOf(Map<String, Object?> fix, {String code = 'media_count', Map<String, Object?>? params}) =>
    Violation.fromJson({'code': code, 'fix': fix, 'params': ?params});

ComposerState _withMedia() {
  var state = reduceComposer(
    emptyComposerState(),
    const SetBase({
      'text': 'shared',
      'media': [(mediaId: 'm1', altText: null), (mediaId: 'm2', altText: null), (mediaId: 'm3', altText: null)],
    }),
  );
  state = reduceComposer(state, const SetTargets(['a1']));
  return state;
}

void main() {
  test('remove_media drops the file from the shared post', () {
    final result = applyViolationFix(_withMedia(), null, _fixOf({'type': 'remove_media', 'index': 1}));
    final action = result.action! as SetBase;
    final media = (action.patch['media'] as List).cast<MediaRef>();
    expect(media.map((m) => m.mediaId), ['m1', 'm3']);
    expect(result.focusAccountId, isNull);
    expect(result.focusMax, isNull);
  });

  test('remove_media without an index drops every file', () {
    final result = applyViolationFix(_withMedia(), null, _fixOf({'type': 'remove_media'}, code: 'media_required'));
    final action = result.action! as SetBase;
    expect(action.patch['media'], isEmpty);
  });

  test('too many files keep the first ones the format takes, not none', () {
    final tooMany = _fixOf({'type': 'remove_media'}, params: {'min': 0, 'max': 2, 'actual': 3});
    final shared = applyViolationFix(_withMedia(), null, tooMany).action! as SetBase;
    expect((shared.patch['media'] as List).cast<MediaRef>().map((m) => m.mediaId), ['m1', 'm2']);

    final target = applyViolationFix(_withMedia(), 'a1', tooMany).action! as SetOverride;
    expect(target.account, 'a1');
    expect(target.override!.patch, {
      'media': ['m1', 'm2'],
    });
    expect(target.override!.options, isEmpty);
  });

  test('remove_media on a target starts from the post files', () {
    final result = applyViolationFix(_withMedia(), 'a1', _fixOf({'type': 'remove_media', 'index': 0}));
    final action = result.action! as SetOverride;
    expect(action.override!.patch, {
      'media': ['m2', 'm3'],
    });
    expect(action.override!.options, isEmpty);
  });

  test('remove_media on a target that already picked files works on its own list', () {
    final state = reduceComposer(
      _withMedia(),
      const SetOverride(
        'a1',
        TargetOverride(
          patch: {
            'media': ['m3', 'm1'],
            'text': 'own',
          },
          options: {'board': 'b'},
        ),
      ),
    );
    final action = applyViolationFix(state, 'a1', _fixOf({'type': 'remove_media', 'index': 0})).action! as SetOverride;
    expect(action.override!.patch, {
      'media': ['m1'],
      'text': 'own',
    });
    expect(action.override!.options, {'board': 'b'});
  });

  test('shorten_text on the shared post only asks to focus the text', () {
    final result = applyViolationFix(
      _withMedia(),
      null,
      _fixOf({'type': 'shorten_text', 'max': 100}, code: 'text_too_long'),
    );
    expect(result.action, isNull);
    expect(result.focusAccountId, isNull);
    expect(result.focusMax, 100);
  });

  test('shorten_text on a target opens its own text with the shared text copied in', () {
    final result = applyViolationFix(
      _withMedia(),
      'a1',
      _fixOf({'type': 'shorten_text', 'max': 100}, code: 'text_too_long'),
    );
    final action = result.action! as SetOverride;
    expect(action.override!.patch, {'text': 'shared'});
    expect(action.override!.options, isEmpty);
    expect(result.focusAccountId, 'a1');
    expect(result.focusMax, 100);
  });

  test('shorten_text on a target with its own text keeps it and its options', () {
    final state = reduceComposer(
      _withMedia(),
      const SetOverride('a1', TargetOverride(patch: {'text': 'already own'}, options: {'board': 'b'})),
    );
    final result = applyViolationFix(state, 'a1', _fixOf({'type': 'shorten_text', 'max': 5}, code: 'text_too_long'));
    expect(result.action, isNull);
    expect(result.focusAccountId, 'a1');
    expect(result.focusMax, 5);

    final withOptions = reduceComposer(
      _withMedia(),
      const SetOverride('a1', TargetOverride(patch: {}, options: {'board': 'b'})),
    );
    final opened =
        applyViolationFix(withOptions, 'a1', _fixOf({'type': 'shorten_text', 'max': 5}, code: 'text_too_long')).action!
            as SetOverride;
    expect(opened.override!.patch, {'text': 'shared'});
    expect(opened.override!.options, {'board': 'b'});
  });

  test('fit and trim are hints, and no fix is nothing', () {
    for (final fix in [
      _fixOf({'type': 'fit', 'aspect': '1:1'}),
      _fixOf({'type': 'trim', 'max_ms': 1000}),
    ]) {
      final result = applyViolationFix(_withMedia(), null, fix);
      expect(result.action, isNull);
      expect(result.focusAccountId, isNull);
      expect(result.focusMax, isNull);
    }
    final none = Violation.fromJson({'code': 'text_required'});
    expect(applyViolationFix(_withMedia(), null, none).action, isNull);
  });
}
