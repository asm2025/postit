import 'package:flutter_test/flutter_test.dart';
import 'package:postit/api/exports.dart';
import 'package:postit/data/repositories/posts_repository.dart';
import 'package:postit/state/composer_state.dart';

typedef _Override = ({String account, Map<String, Object?> patch, Map<String, Object?> options});

LoadedPost _loadedPost({
  String id = 'p1',
  int version = 1,
  String text = '',
  List<String> tags = const [],
  String? link,
  String? campaignId,
  bool disclose = false,
  bool hasLive = false,
  String status = 'draft',
  List<Map<String, Object?>> media = const [],
  List<String> targets = const [],
  List<_Override> overrides = const [],
  List<Map<String, Object?>> lastPublished = const [],
}) {
  final post = PostDto.fromJson({
    'id': id,
    'kind': 'post',
    'text': text,
    'tags': tags,
    'link': ?link,
    'campaign_id': ?campaignId,
    'disclose_ai_generated': disclose,
    'has_live_history': hasLive,
    'status': status,
    'version': version,
    'created_at': '2026-12-01T10:00:00Z',
    'updated_at': '2026-12-01T11:00:00Z',
    'last_published': lastPublished,
    'media': media,
    'targets': targets,
    'overrides': [
      for (final override in overrides)
        {
          'account_id': override.account,
          'patch': override.patch,
          'options': override.options,
          'updated_at': '2026-12-01T10:00:00Z',
        },
    ],
  });
  return LoadedPost(post, {
    for (final override in overrides) override.account: Map<String, Object?>.from(override.patch),
  });
}

const _etag = '"v1-abc"';

ComposerState _loaded({
  String text = '',
  List<String> tags = const [],
  String? link,
  String? campaignId,
  bool disclose = false,
  List<Map<String, Object?>> media = const [],
  List<String> targets = const [],
  List<_Override> overrides = const [],
}) => reduceComposer(
  emptyComposerState(),
  LoadPost(
    _loadedPost(
      text: text,
      tags: tags,
      link: link,
      campaignId: campaignId,
      disclose: disclose,
      media: media,
      targets: targets,
      overrides: overrides,
    ),
    _etag,
  ),
);

ComposerState _run(ComposerState state, List<ComposerAction> actions) =>
    actions.fold(state, (current, action) => reduceComposer(current, action));

void main() {
  test('setTargets drops overrides of removed targets', () {
    final state = _run(_loaded(targets: const ['a1', 'a2']), const [
      SetOverride('a1', TargetOverride(patch: {'text': 'one'}, options: {})),
      SetOverride('a2', TargetOverride(patch: {'text': 'two'}, options: {})),
      SetTargets(['a2']),
    ]);
    expect(state.overrides.keys, ['a2']);
  });

  test('a media change prunes removed IDs from override subsets, and drops the subset when no media remains', () {
    final state = _run(emptyComposerState(), const [
      SetBase({
        'media': [(mediaId: 'm1', altText: null), (mediaId: 'm2', altText: null)],
      }),
      SetTargets(['a1', 'a2']),
      SetOverride(
        'a1',
        TargetOverride(
          patch: {
            'media': ['m1'],
            'text': 'own',
          },
          options: {},
        ),
      ),
      SetOverride(
        'a2',
        TargetOverride(
          patch: {
            'media': ['m2'],
          },
          options: {},
        ),
      ),
    ]);
    final fewer = reduceComposer(
      state,
      const SetBase({
        'media': [(mediaId: 'm2', altText: null)],
      }),
    );
    expect(fewer.overrides['a1']!.patch, {'media': <String>[], 'text': 'own'});
    expect(identical(fewer.overrides['a2'], state.overrides['a2']), isTrue);

    final none = reduceComposer(fewer, const SetBase({'media': []}));
    expect(none.overrides['a1']!.patch, {'text': 'own'});
    expect(none.overrides['a2']!.patch, <String, Object?>{});
  });

  test('loads a post with its etag and sorted media and keeps it clean', () {
    final state = _loaded(
      text: 'Hi',
      tags: const ['a'],
      targets: const ['a1'],
      media: const [
        {'media_id': 'm2', 'position': 1, 'alt_text': null},
        {'media_id': 'm1', 'position': 0, 'alt_text': 'cat'},
      ],
    );
    expect(state.etag, _etag);
    expect(state.base.media, [(mediaId: 'm1', altText: 'cat'), (mediaId: 'm2', altText: null)]);
    expect(isComposerDirty(state), isFalse);
    expect(state.generationId, isNull);
  });

  test('a new empty composer is clean, a typed one is dirty, and saved clears it', () {
    expect(isComposerDirty(emptyComposerState()), isFalse);
    final typed = reduceComposer(emptyComposerState(), const SetBase({'text': 'x'}));
    expect(isComposerDirty(typed), isTrue);
    final saved = reduceComposer(typed, MarkSaved(_loadedPost(text: 'x', version: 2), '"v2-def"'));
    expect(isComposerDirty(saved), isFalse);
    expect(saved.etag, '"v2-def"');
    expect(saved.version, 2);
  });

  test('target order does not matter', () {
    final state = _loaded(targets: const ['a1', 'a2']);
    expect(isComposerDirty(reduceComposer(state, const SetTargets(['a2', 'a1']))), isFalse);
  });

  test('changedOverrides lists puts and removes', () {
    final base = _loaded(
      targets: const ['a1', 'a2', 'a3'],
      overrides: const [
        (account: 'a1', patch: {'text': 'keep'}, options: <String, Object?>{}),
        (account: 'a2', patch: {'text': 'old'}, options: <String, Object?>{}),
      ],
    );
    final state = _run(base, const [
      SetOverride('a2', TargetOverride(patch: {'text': 'new'}, options: {})),
      SetOverride('a3', TargetOverride(patch: {}, options: {'board': 'b'})),
      SetOverride('a1', null),
    ]);
    final changed = changedOverrides(state);
    expect(changed.put, ['a2', 'a3']);
    expect(changed.remove, ['a1']);
  });

  test('override patches never carry options', () {
    final state = reduceComposer(
      _loaded(targets: const ['a1']),
      const SetOverride(
        'a1',
        TargetOverride(
          patch: {
            'text': 't',
            'options': {'sneaky': 1},
          },
          options: {'board': 'b'},
        ),
      ),
    );
    expect(state.overrides['a1']!.patch, {'text': 't'});
    expect(state.overrides['a1']!.options, {'board': 'b'});

    final fromServer = _loaded(
      targets: const ['a1'],
      overrides: const [
        (
          account: 'a1',
          patch: {
            'text': 't',
            'options': {'stale': 1},
          },
          options: {'board': 'b'},
        ),
      ],
    );
    expect(fromServer.overrides['a1']!.patch, {'text': 't'});
    expect(fromServer.overrides['a1']!.options, {'board': 'b'});
  });

  test('applyDraft fills base and overrides, marks disclosure, and pins unsent targets', () {
    final state = _run(
      _loaded(text: 'old', tags: const ['t'], link: 'https://x.example/', targets: const ['a1', 'a2', 'a3']),
      const [
        SetOverride('a3', TargetOverride(patch: {'text': 'mine'}, options: {})),
        ApplyDraft(
          AiDraftDto(
            post: Post(kind: PostKind.post, text: 'AI text', tags: ['ai']),
            overrides: {},
          ),
          'g1',
          ['a1'],
        ),
      ],
    );
    expect(state.overrides['a2']!.patch, {
      'text': 'old',
      'tags': ['t'],
      'link': 'https://x.example/',
    });
    expect(state.overrides['a2']!.options, isEmpty);
    expect(state.overrides['a3']!.patch, {
      'text': 'mine',
      'tags': ['t'],
      'link': 'https://x.example/',
    });
    expect(state.overrides.containsKey('a1'), isFalse);
    expect(state.base.text, 'AI text');
    expect(state.base.discloseAiGenerated, isTrue);
    expect(state.generationId, 'g1');
    expect(isComposerDirty(state), isTrue);
  });

  test('applyDraft pins an unsent target whose override holds only options', () {
    final state = _run(_loaded(text: 'Sale on Friday', targets: const ['a1', 'a2']), const [
      SetOverride('a2', TargetOverride(patch: {}, options: {'board': 'b'})),
      ApplyDraft(
        AiDraftDto(
          post: Post(kind: PostKind.post, text: 'AI text', tags: []),
          overrides: {},
        ),
        'g1',
        ['a1'],
      ),
    ]);
    expect(state.overrides['a2']!.patch['text'], 'Sale on Friday');
    expect(state.overrides['a2']!.options, {'board': 'b'});
  });

  test('applyDraft keeps options and strips redundant overrides', () {
    final state = _run(_loaded(text: 'old', targets: const ['a1', 'a2']), const [
      SetOverride('a2', TargetOverride(patch: {}, options: {'board': 'b'})),
      ApplyDraft(
        AiDraftDto(
          post: Post(kind: PostKind.post, text: 'AI text', tags: ['ai']),
          overrides: {
            'a1': PostOverride(text: 'AI text', tags: ['ai']),
            'a2': PostOverride(text: 'for a2'),
          },
        ),
        'g1',
        ['a1', 'a2'],
      ),
    ]);
    expect(state.overrides.containsKey('a1'), isFalse);
    expect(state.overrides['a2']!.patch, {'text': 'for a2'});
    expect(state.overrides['a2']!.options, {'board': 'b'});
    expect(changedOverrides(state).put, ['a2']);
  });

  test('applyDraft skips a target removed while the draft was written', () {
    final state = _run(_loaded(text: 'old', targets: const ['a1', 'a2']), const [
      SetTargets(['a1']),
      ApplyDraft(
        AiDraftDto(
          post: Post(kind: PostKind.post, text: 'AI text', tags: ['ai']),
          overrides: {
            'a1': PostOverride(text: 'for a1'),
            'a2': PostOverride(text: 'for a2'),
          },
        ),
        'g1',
        ['a1', 'a2'],
      ),
    ]);
    expect(state.overrides.containsKey('a2'), isFalse);
    expect(state.overrides['a1']!.patch, {'text': 'for a1'});
    expect(changedOverrides(state).put, ['a1']);
    expect(changedOverrides(state).remove, isEmpty);
  });

  test('undoDraft restores base and overrides and clears beforeDraft', () {
    final before = _run(_loaded(text: 'typed', tags: const ['t'], targets: const ['a1', 'a2']), const [
      SetOverride('a2', TargetOverride(patch: {'text': 'mine'}, options: {'board': 'b'})),
    ]);
    final generated = reduceComposer(
      before,
      const ApplyDraft(
        AiDraftDto(
          post: Post(kind: PostKind.post, text: 'AI text', tags: ['ai']),
          overrides: {
            'a1': PostOverride(text: 'for a1'),
            'a2': PostOverride(text: 'for a2'),
          },
        ),
        'g1',
        ['a1', 'a2'],
      ),
    );
    expect(generated.base.text, 'AI text');
    expect(generated.beforeDraft, isNotNull);

    final undone = reduceComposer(generated, const UndoDraft());
    expect(undone.base.text, 'typed');
    expect(undone.overrides['a2']!.patch, {'text': 'mine'});
    expect(undone.overrides['a2']!.options, {'board': 'b'});
    expect(undone.generationId, isNull);
    expect(undone.beforeDraft, isNull);
    expect(isComposerDirty(undone), isTrue);

    expect(identical(reduceComposer(before, const UndoDraft()), before), isTrue);
  });

  test('an edit after generating clears undo, and an earlier generation comes back on undo', () {
    final first = reduceComposer(
      _loaded(),
      const ApplyDraft(
        AiDraftDto(
          post: Post(kind: PostKind.post, text: 'AI text', tags: ['ai']),
          overrides: {},
        ),
        'g1',
        [],
      ),
    );
    final second = reduceComposer(
      first,
      const ApplyDraft(
        AiDraftDto(
          post: Post(kind: PostKind.post, text: 'AI text 2', tags: []),
          overrides: {},
        ),
        'g2',
        [],
      ),
    );
    expect(reduceComposer(second, const UndoDraft()).generationId, 'g1');

    for (final action in const <ComposerAction>[
      SetBase({'text': 'more'}),
      SetTargets(['a1']),
      SetOverride('a1', null),
    ]) {
      expect(reduceComposer(second, action).beforeDraft, isNull, reason: action.runtimeType.toString());
    }
  });

  test('savedStep keeps finished parts out of the next save', () {
    final state = _run(_loaded(targets: const ['a1']), const [
      SetBase({'text': 'changed'}),
      SetOverride('a1', TargetOverride(patch: {'text': 'own'}, options: {})),
    ]);
    expect(basePatchBody(state), {'text': 'changed'});
    expect(changedOverrides(state).put, ['a1']);

    final afterBase = reduceComposer(
      state,
      MarkSavedStep.base(_loadedPost(text: 'changed', version: 2, targets: const ['a1']), '"v2-a"', null),
    );
    expect(basePatchBody(afterBase), isEmpty);
    expect(changedOverrides(afterBase).put, ['a1']);
    expect(afterBase.etag, '"v2-a"');

    final afterOverride = reduceComposer(
      afterBase,
      MarkSavedStep.override(
        _loadedPost(
          text: 'changed',
          version: 3,
          targets: const ['a1'],
          overrides: const [
            (account: 'a1', patch: {'text': 'own'}, options: <String, Object?>{}),
          ],
        ),
        '"v3-b"',
        'a1',
      ),
    );
    expect(changedOverrides(afterOverride).put, isEmpty);
    expect(changedOverrides(afterOverride).remove, isEmpty);
    expect(isComposerDirty(afterOverride), isFalse);
    expect(afterOverride.etag, '"v3-b"');
  });

  test('a first save that stops halfway continues with only what is left', () {
    final typed = _run(emptyComposerState(), const [
      SetBase({'text': 'new'}),
      SetTargets(['a1']),
      SetOverride('a1', TargetOverride(patch: {'text': 'own'}, options: {})),
    ]);
    final created = reduceComposer(
      typed,
      MarkSavedStep.base(_loadedPost(id: 'p9', text: 'new', targets: const ['a1']), '"v1-a"', null),
    );
    expect(created.postId, 'p9');
    expect(basePatchBody(created), isEmpty);
    expect(changedOverrides(created).put, ['a1']);
  });

  test('an email saved without its empty preview text is clean', () {
    final email = {
      'subject': 'Hi',
      'language': 'en-US',
      'blocks': [
        {'type': 'text', 'text': 'Hello'},
      ],
    };
    final state = reduceComposer(
      _loaded(targets: const ['a1']),
      SetOverride(
        'a1',
        TargetOverride(
          patch: {
            'email': {...email, 'preheader': null},
          },
          options: const {},
        ),
      ),
    );
    final saved = reduceComposer(
      state,
      MarkSavedStep.override(
        _loadedPost(
          version: 2,
          targets: const ['a1'],
          overrides: [
            (account: 'a1', patch: {'email': email}, options: const {}),
          ],
        ),
        '"v2-a"',
        'a1',
      ),
    );
    expect(isComposerDirty(saved), isFalse);
  });

  test('taking the link off an account that already has an override is a change to save', () {
    final before = _loaded(
      targets: const ['a1'],
      link: 'https://x.example/',
      overrides: const [
        (account: 'a1', patch: {'text': 'own'}, options: <String, Object?>{}),
      ],
    );
    final removed = reduceComposer(
      before,
      const SetOverride('a1', TargetOverride(patch: {'text': 'own', 'link': null}, options: {})),
    );
    expect(isComposerDirty(removed), isTrue);
    expect(changedOverrides(removed).put, ['a1']);
    expect(changedOverrides(removed).remove, isEmpty);

    final saved = _loaded(
      targets: const ['a1'],
      link: 'https://x.example/',
      overrides: const [
        (account: 'a1', patch: {'text': 'own', 'link': null}, options: <String, Object?>{}),
      ],
    );
    expect(isComposerDirty(saved), isFalse);
    final back = reduceComposer(saved, const SetOverride('a1', TargetOverride(patch: {'text': 'own'}, options: {})));
    expect(changedOverrides(back).put, ['a1']);
    expect(changedOverrides(back).remove, isEmpty);
  });

  test('reapply puts the snapshot over the reloaded version and is dirty', () {
    final mine = _run(_loaded(text: 'v1', targets: const ['a1', 'a2']), const [
      SetBase({'text': 'my edit'}),
      SetOverride('a1', TargetOverride(patch: {'text': 'my own'}, options: {'board': 'b'})),
    ]);
    final snapshot = snapshotOf(mine);
    expect(snapshot.basePatch, {'text': 'my edit'});
    expect(snapshot.overrides.keys, ['a1']);

    final reloaded = reduceComposer(
      mine,
      LoadPost(_loadedPost(text: 'theirs', version: 2, targets: const ['a1', 'a2']), '"v2-z"'),
    );
    expect(isComposerDirty(reloaded), isFalse);

    final back = reduceComposer(reloaded, ReapplySnapshot(snapshot));
    expect(back.base.text, 'my edit');
    expect(back.overrides['a1']!.patch, {'text': 'my own'});
    expect(back.overrides['a1']!.options, {'board': 'b'});
    expect(back.etag, '"v2-z"');
    expect(isComposerDirty(back), isTrue);
    expect(basePatchBody(back), {'text': 'my edit'});
  });

  test('reapply keeps what the other tab saved in a field I did not touch', () {
    final mine = reduceComposer(
      _loaded(text: 'v1', tags: const ['old'], targets: const ['a1']),
      const SetBase({
        'tags': ['mine'],
      }),
    );
    final snapshot = snapshotOf(mine);
    expect(snapshot.basePatch, {
      'tags': ['mine'],
    });
    expect(snapshot.targets, isNull);

    final reloaded = reduceComposer(
      mine,
      LoadPost(
        _loadedPost(
          text: 'v1',
          tags: const ['old'],
          link: 'https://theirs.example/',
          version: 2,
          targets: const ['a1', 'a2'],
        ),
        '"v2"',
      ),
    );
    final back = reduceComposer(reloaded, ReapplySnapshot(snapshot));
    expect(back.base.tags, ['mine']);
    expect(back.base.link, 'https://theirs.example/');
    expect(back.targets, ['a1', 'a2']);
    expect(basePatchBody(back), {
      'tags': ['mine'],
    });
  });

  test('reapply also replays a removed override', () {
    final withOverride = _loaded(
      targets: const ['a1'],
      overrides: const [
        (account: 'a1', patch: {'text': 'x'}, options: <String, Object?>{}),
      ],
    );
    final mine = reduceComposer(withOverride, const SetOverride('a1', null));
    final snapshot = snapshotOf(mine);
    final back = reduceComposer(withOverride, ReapplySnapshot(snapshot));
    expect(back.overrides['a1'], isNull);
    expect(changedOverrides(back).remove, ['a1']);
  });

  test('basePatchBody sends explicit null to clear a link or campaign and the whole media list', () {
    final state = reduceComposer(
      _loaded(link: 'https://x.example/', campaignId: 'c1'),
      const SetBase({
        'link': null,
        'campaign_id': null,
        'media': [(mediaId: 'm1', altText: 'cat')],
      }),
    );
    expect(basePatchBody(state), {
      'link': null,
      'campaign_id': null,
      'media': [
        {'media_id': 'm1', 'position': 0, 'alt_text': 'cat'},
      ],
    });
  });

  test('generation_id is sent once and survives a conflict snapshot', () {
    final draftFor = reduceComposer(
      _loaded(text: 'old', targets: const ['a1']),
      const ApplyDraft(
        AiDraftDto(
          post: Post(kind: PostKind.post, text: 'AI text', tags: ['ai']),
          overrides: {},
        ),
        'g1',
        ['a1'],
      ),
    );
    expect(basePatchBody(draftFor), containsPair('generation_id', 'g1'));
    expect(snapshotOf(draftFor).generationId, 'g1');

    final saved = reduceComposer(
      draftFor,
      MarkSavedStep.base(
        _loadedPost(text: 'AI text', tags: const ['ai'], disclose: true, version: 2, targets: const ['a1']),
        '"v2-x"',
        'g1',
      ),
    );
    final edited = reduceComposer(saved, const SetBase({'text': 'AI text, edited'}));
    expect(basePatchBody(edited), {'text': 'AI text, edited'});
    expect(snapshotOf(saved).generationId, isNull);
  });

  test('applyDraft keeps an email target options such as lists, tags, and open tracking', () {
    var state = emptyComposerState();
    state = reduceComposer(state, const SetTargets(['a1']));
    state = reduceComposer(
      state,
      const SetOverride(
        'a1',
        TargetOverride(
          patch: {},
          options: {
            'lists': ['l1'],
            'tags': ['t1'],
            'open_tracking': true,
          },
        ),
      ),
    );
    final draft = AiDraftDto.fromJson({
      'post': {'kind': 'post', 'text': 'Hello', 'tags': <String>[]},
      'overrides': {
        'a1': {
          'email': {'subject': 'Hello', 'preheader': '', 'language': 'en-US', 'blocks': <Object?>[]},
        },
      },
    });
    state = reduceComposer(state, ApplyDraft(draft, 'g1', const ['a1']));
    expect(state.overrides['a1']!.options, {
      'lists': ['l1'],
      'tags': ['t1'],
      'open_tracking': true,
    });
    expect(state.overrides['a1']!.patch['email'], isNotNull);
  });
}
