import 'package:flutter/widgets.dart' show TextDirection;
import 'package:flutter_test/flutter_test.dart';
import 'package:postit/api/exports.dart';
import 'package:postit/ui/email/email_document_helpers.dart';

import '../../helpers/fake_brand_campaigns.dart';

Map<String, Object?> _docJson({
  String subject = 'Spring sale',
  String? preheader,
  String language = 'en-US',
  List<Object?> blocks = const [
    {'type': 'text', 'text': 'Our sale starts today.'},
  ],
}) => {'subject': subject, 'preheader': ?preheader, 'language': language, 'blocks': blocks};

EmailDocument _doc({
  String subject = 'Spring sale',
  String? preheader,
  String language = 'en-US',
  List<Object?> blocks = const [
    {'type': 'text', 'text': 'Our sale starts today.'},
  ],
}) => EmailDocument.fromJson(_docJson(subject: subject, preheader: preheader, language: language, blocks: blocks));

void main() {
  group('parseEmailFromPatch and hasUnreadableEmail', () {
    test('reads a stored document and returns null when the email is absent or unreadable', () {
      expect(parseEmailFromPatch(const {}), isNull);
      expect(parseEmailFromPatch(const {'email': null}), isNull);
      expect(parseEmailFromPatch(const {'email': 'nope'}), isNull);

      final parsed = parseEmailFromPatch({'email': _docJson(subject: 'Hello')});
      expect(parsed, isNotNull);
      expect(parsed!.subject, 'Hello');
      expect(parsed.language, EmailLanguage.enUs);
      expect(parsed.blocks, hasLength(1));
      expect((parsed.blocks.single as EmailTextBlock).text, 'Our sale starts today.');
    });

    test('tells an absent email apart from a stored one it cannot read', () {
      expect(hasUnreadableEmail(const {}), isFalse);
      expect(hasUnreadableEmail(const {'email': null}), isFalse);
      expect(hasUnreadableEmail({'email': _docJson()}), isFalse);

      final unknown = {
        'email': {
          ..._docJson(),
          'blocks': [
            {'type': 'video', 'url': 'https://example.com/v.mp4'},
          ],
        },
      };
      expect(parseEmailFromPatch(unknown), isNull);
      expect(hasUnreadableEmail(unknown), isTrue);
    });
  });

  group('hasRichBlocks', () {
    test('is false for an empty body and text blocks only', () {
      expect(hasRichBlocks(_doc(blocks: const [])), isFalse);
      expect(
        hasRichBlocks(
          _doc(
            blocks: const [
              {'type': 'text', 'text': 'One'},
              {'type': 'text', 'text': 'Two'},
            ],
          ),
        ),
        isFalse,
      );
    });

    test('is true for heading, image, button, divider, and html blocks', () {
      final richBlocks = <Map<String, Object?>>[
        {'type': 'heading', 'level': 'h1', 'text': 'Hello'},
        {'type': 'image', 'asset': 'm1', 'alt': 'A cat'},
        {'type': 'button', 'label': 'Buy', 'url': 'https://example.com'},
        {'type': 'divider'},
        {'type': 'html', 'html': '<p>Hi</p>'},
      ];
      for (final block in richBlocks) {
        expect(hasRichBlocks(_doc(blocks: [block])), isTrue, reason: '${block['type']} is a rich block');
      }
    });
  });

  group('isMobileEditableEmail', () {
    test('an absent email and text-only emails are editable', () {
      expect(isMobileEditableEmail(const {}), isTrue);
      expect(isMobileEditableEmail({'email': _docJson()}), isTrue);
      expect(
        isMobileEditableEmail({
          'email': _docJson(
            blocks: const [
              {'type': 'text', 'text': 'Para 1'},
              {'type': 'text', 'text': 'Para 2'},
            ],
          ),
        }),
        isTrue,
      );
    });

    test('a rich document and an unreadable one are not editable', () {
      expect(
        isMobileEditableEmail({
          'email': _docJson(
            blocks: const [
              {'type': 'heading', 'level': 'h1', 'text': 'Hello'},
              {'type': 'text', 'text': 'Body'},
            ],
          ),
        }),
        isFalse,
      );
      expect(
        isMobileEditableEmail({
          'email': {
            ..._docJson(),
            'blocks': [
              {'type': 'video', 'url': 'https://example.com/v.mp4'},
            ],
          },
        }),
        isFalse,
      );
    });
  });

  group('plainBodyOf', () {
    test('joins the text blocks with a blank line and reads null as empty', () {
      expect(plainBodyOf(null), '');
      expect(
        plainBodyOf(
          _doc(
            blocks: const [
              {'type': 'text', 'text': 'First paragraph'},
              {'type': 'text', 'text': 'Second paragraph'},
            ],
          ),
        ),
        'First paragraph\n\nSecond paragraph',
      );
    });
  });

  group('buildPlainTextEmail', () {
    test('builds a single text block and treats an empty preheader as absent', () {
      final built = buildPlainTextEmail(
        subject: 'Hello',
        preheader: '',
        body: 'Body text',
        language: EmailLanguage.enUs,
      );
      expect(built.subject, 'Hello');
      expect(built.preheader, isNull);
      expect(built.language, EmailLanguage.enUs);
      expect(built.blocks, hasLength(1));
      expect(built.blocks.single, isA<EmailTextBlock>());
      expect((built.blocks.single as EmailTextBlock).text, 'Body text');
    });

    test('an empty body has no blocks', () {
      final built = buildPlainTextEmail(subject: 'Hello', preheader: null, body: '', language: EmailLanguage.enUs);
      expect(built.blocks, isEmpty);
    });

    test('a preheader ending in a space is kept as typed, and the language is kept', () {
      final language = EmailLanguage.fromJson('fr-FR');
      final built = buildPlainTextEmail(subject: 'Bonjour', preheader: 'Hi ', body: 'Texte', language: language);
      expect(built.preheader, 'Hi ');
      expect(built.language, language);
    });
  });

  group('defaultEmailLanguage', () {
    test('is the brand default when the app knows it, else en-US', () {
      expect(defaultEmailLanguage(null), EmailLanguage.enUs);
      expect(defaultEmailLanguage(fakeBrandProfile(defaultLanguage: 'en-US')), EmailLanguage.enUs);
      expect(defaultEmailLanguage(fakeBrandProfile(defaultLanguage: 'de-DE')), EmailLanguage.enUs);
      expect(defaultEmailLanguage(fakeBrandProfile()), EmailLanguage.enUs);
    });
  });

  group('emailDirection', () {
    test('en-US, an unknown LTR tag, and an unknown RTL tag', () {
      expect(emailDirection(EmailLanguage.enUs), TextDirection.ltr);
      expect(emailDirection(EmailLanguage.fromJson('fr-FR')), TextDirection.ltr);
      expect(emailDirection(EmailLanguage.fromJson('ar-SA')), TextDirection.rtl);
      expect(emailDirection(EmailLanguage.fromJson('he-IL')), TextDirection.rtl);
    });
  });
}
