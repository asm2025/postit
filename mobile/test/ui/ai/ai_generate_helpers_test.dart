import 'package:flutter_test/flutter_test.dart';
import 'package:postit/state/composer_state.dart';
import 'package:postit/ui/ai/ai_generate_helpers.dart';

import '../../helpers/ai_harness.dart';

ComposerState _state({
  String text = '',
  List<String> targets = const [],
  Map<String, TargetOverride> overrides = const {},
}) => ComposerState(
  postId: null,
  etag: null,
  version: null,
  status: null,
  hasLiveHistory: false,
  base: BaseFields(
    text: text,
    link: null,
    tags: const [],
    media: const [],
    discloseAiGenerated: false,
    campaignId: null,
  ),
  targets: targets,
  overrides: overrides,
  generationId: null,
  beforeDraft: null,
  saved: null,
  lastPublished: const [],
);

void main() {
  group('wouldReplaceDraft', () {
    test('is false for an empty draft and ignores unsent targets', () {
      expect(wouldReplaceDraft(_state(targets: ['a1']), ['a1']), isFalse);
      expect(wouldReplaceDraft(_state(targets: ['a1']), const []), isFalse);
      final withText = _state(text: 'Mine', targets: ['a1', 'a2']);
      expect(wouldReplaceDraft(withText, ['a1']), isTrue);
      expect(wouldReplaceDraft(withText, const []), isFalse);
    });

    test('detects override text and shared text when there is no override', () {
      expect(
        wouldReplaceDraft(
          _state(
            targets: ['a1', 'a2'],
            overrides: {
              'a1': const TargetOverride(patch: {'text': 'Own'}, options: {}),
            },
          ),
          ['a1'],
        ),
        isTrue,
      );
      expect(
        wouldReplaceDraft(
          _state(
            targets: ['a1', 'a2'],
            overrides: {
              'a1': const TargetOverride(patch: {'text': 'Own'}, options: {}),
            },
          ),
          ['a2'],
        ),
        isFalse,
      );
      expect(
        wouldReplaceDraft(
          _state(
            targets: ['a1'],
            overrides: {
              'a1': const TargetOverride(patch: {'text': '  '}, options: {}),
            },
          ),
          ['a1'],
        ),
        isFalse,
      );
    });

    test('detects an email document with subject, preheader, or blocks, but not an empty one', () {
      for (final email in [
        {'subject': 'Hello', 'blocks': <Object?>[]},
        {'preheader': 'Peek', 'blocks': <Object?>[]},
        {
          'subject': '',
          'blocks': [
            {'type': 'paragraph', 'text': 'Hi'},
          ],
        },
      ]) {
        expect(
          wouldReplaceDraft(
            _state(
              targets: ['a1'],
              overrides: {
                'a1': TargetOverride(patch: {'email': email}, options: {}),
              },
            ),
            ['a1'],
          ),
          isTrue,
          reason: '$email',
        );
      }
      expect(
        wouldReplaceDraft(
          _state(
            targets: ['a1'],
            overrides: {
              'a1': const TargetOverride(
                patch: {
                  'email': {'subject': ' ', 'preheader': '', 'blocks': <Object?>[]},
                },
                options: {},
              ),
            },
          ),
          ['a1'],
        ),
        isFalse,
      );
    });

    test('detects other meaningful override keys', () {
      for (final patch in [
        {'link': 'https://example.test'},
        {
          'tags': ['a'],
        },
        {
          'media': ['m1'],
        },
      ]) {
        expect(
          wouldReplaceDraft(
            _state(
              targets: ['a1'],
              overrides: {'a1': TargetOverride(patch: patch, options: {})},
            ),
            ['a1'],
          ),
          isTrue,
          reason: '$patch',
        );
      }
      expect(
        wouldReplaceDraft(
          _state(
            targets: ['a1'],
            overrides: {
              'a1': const TargetOverride(patch: {'tags': <String>[]}, options: {}),
            },
          ),
          ['a1'],
        ),
        isFalse,
      );
    });
  });

  group('checkGenerateRequest', () {
    AiRequestProblem? check({
      String prompt = 'Write',
      List<String> targets = const ['a1'],
      List<String> media = const [],
      String? link,
      String? providerId = 'p1',
      String model = 'm1',
    }) => checkGenerateRequest(
      prompt: prompt,
      targets: targets,
      mediaIds: media,
      link: link,
      providerId: providerId,
      model: model,
    );

    test('counts code points the way the server does', () {
      expect(check(prompt: 'a' * 8000), isNull);
      expect(check(prompt: 'a' * 8001), isA<AiPromptTooLong>().having((p) => p.over, 'over', 1));
      expect(check(prompt: '😀' * 8000), isNull);
      expect(check(prompt: '😀' * 8001), isA<AiPromptTooLong>().having((p) => p.over, 'over', 1));
      expect(check(prompt: '   '), isA<AiEmptyPrompt>());
    });

    test('checks targets and media counts', () {
      expect(check(targets: const []), isA<AiNoTargets>());
      expect(check(targets: [for (var i = 0; i < 20; i++) 'a$i']), isNull);
      expect(check(targets: [for (var i = 0; i < 21; i++) 'a$i']), isA<AiTooManyTargets>());
      expect(check(media: [for (var i = 0; i < 10; i++) 'm$i']), isNull);
      expect(check(media: [for (var i = 0; i < 11; i++) 'm$i']), isA<AiTooManyMedia>());
    });

    test('checks the link, provider, and model', () {
      for (final bad in ['not a url', 'ftp://x.test', 'https://', 'example.test']) {
        expect(check(link: bad), isA<AiInvalidLink>(), reason: bad);
      }
      expect(check(link: 'https://example.test/a'), isNull);
      expect(check(link: 'http://localhost:11434/v1'), isNull);
      expect(check(link: ' '), isNull);
      expect(check(providerId: null), isA<AiNoProvider>());
      expect(check(providerId: ''), isA<AiNoProvider>());
      expect(check(model: ''), isA<AiNoModel>());
    });
  });

  group('buildGenerateRequest', () {
    test('omits automatic language and a blank link or model', () {
      final request = buildGenerateRequest(
        prompt: 'Write',
        targets: const ['a1'],
        language: null,
        mediaIds: const ['m1'],
        link: ' ',
        providerId: 'p1',
        model: null,
      );
      final json = request.toJson();
      expect(json['mode'], 'post');
      expect(json['prompt'], 'Write');
      expect(json.containsKey('language'), isFalse);
      expect(json.containsKey('link'), isFalse);
      expect(json.containsKey('model'), isFalse);
      expect(json['media_ids'], ['m1']);
      expect(json['provider_id'], 'p1');
    });

    test('keeps a chosen language, link, and model', () {
      final json = buildGenerateRequest(
        prompt: 'Write',
        targets: const ['a1'],
        language: 'fr',
        mediaIds: const [],
        link: 'https://example.test/a',
        providerId: 'p1',
        model: 'm1',
      ).toJson();
      expect(json['language'], 'fr');
      expect(json['link'], 'https://example.test/a');
      expect(json['model'], 'm1');
    });
  });

  test('orderedModels puts text models first and keeps their order', () {
    final models = [
      aiModel(id: 'other-1', kind: 'other'),
      aiModel(id: 'text-1'),
      aiModel(id: 'other-2', kind: 'other'),
      aiModel(id: 'text-2'),
    ];
    expect(orderedModels(models).map((m) => m.id), ['text-1', 'text-2', 'other-1', 'other-2']);
  });

  test('AiDraftChoices tracks unticked targets, media, and model choices', () {
    final choices = AiDraftChoices();
    expect(choices.isTargetSelected('a1'), isTrue);
    choices.setTargetSelected('a1', false);
    expect(choices.isTargetSelected('a1'), isFalse);
    choices.setTargetSelected('a1', true);
    expect(choices.isTargetSelected('a1'), isTrue);
    choices.setMediaSelected('m1', false);
    expect(choices.isMediaSelected('m1'), isFalse);
    choices.setModel('p1', 'm1');
    expect(choices.modelFor('p1'), 'm1');
    choices.setModel('p1', null);
    expect(choices.modelFor('p1'), isNull);
  });
}
