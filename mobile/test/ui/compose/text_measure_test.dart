import 'package:flutter_test/flutter_test.dart';
import 'package:postit/api/exports.dart';
import 'package:postit/ui/compose/text_measure.dart';

void main() {
  group('measureText', () {
    // Every row of core's `measures_table` (validation/text.rs):
    // [graphemes, x_weighted, utf16_units, bytes].
    const table = <(String, List<int>)>[
      ('Hello', [5, 5, 5, 5]),
      ('שלום', [4, 4, 4, 8]),
      ('你好', [2, 4, 2, 6]),
      ('👨\u200D👩\u200D👧', [1, 2, 8, 18]),
      ('e\u0301', [1, 1, 2, 3]),
      ('see https://example.com/a/very/long/path', [40, 27, 40, 40]),
      ('🇺🇸', [1, 2, 4, 8]),
      ('1\uFE0F\u20E3', [1, 2, 3, 7]),
    ];
    const measures = [TextMeasure.graphemes, TextMeasure.xWeighted, TextMeasure.utf16Units, TextMeasure.bytes];
    for (final (input, expected) in table) {
      for (var i = 0; i < measures.length; i++) {
        test('${measures[i].toJson()} counts ${input.runes.take(8).toList()}', () {
          expect(measureText(input, measures[i]), expected[i]);
        });
      }
    }

    test('x_weighted 280 ascii fits', () {
      expect(measureText('a' * 280, TextMeasure.xWeighted), 280);
    });

    test('Hebrew with niqqud counts code points', () {
      const text = 'שָׁלוֹם';
      expect(measureText(text, TextMeasure.graphemes), 4);
      expect(measureText(text, TextMeasure.xWeighted), 7);
    });

    test('a URL costs 23 wherever it sits', () {
      expect(measureText('https://a.example/x', TextMeasure.xWeighted), 23);
      expect(measureText('a https://a.example/x b', TextMeasure.xWeighted), 1 + 1 + 23 + 1 + 1);
      expect(measureText('http://a.example\nnext', TextMeasure.xWeighted), 23 + 1 + 4);
    });

    test('URL scheme is case-insensitive and trailing punctuation is text', () {
      expect(measureText('HTTPS://a.example/x', TextMeasure.xWeighted), 23);
      expect(measureText('https://a.example.', TextMeasure.xWeighted), 23 + 1);
      expect(measureText('https://a.example/x?!', TextMeasure.xWeighted), 23 + 2);
      expect(measureText('https://a.example/x)', TextMeasure.xWeighted), 23 + 1);
    });

    test('a bare domain counts as text', () {
      expect(measureText('example.com', TextMeasure.xWeighted), 11);
    });

    test('code_points counts code points', () {
      expect(measureText('👩\u200D👩\u200D👧', TextMeasure.codePoints), 5);
      expect(measureText('e\u0301', TextMeasure.codePoints), 2);
      expect(measureText('a', TextMeasure.codePoints), 1);
    });

    test('an unknown measure falls back to graphemes', () {
      expect(measureText('👨\u200D👩\u200D👧', const TextMeasureUnknown('new_measure')), 1);
    });
  });

  group('mastodon_weighted', () {
    const table = <(String, int)>[
      ('hello', 5),
      ('👩\u200D👩\u200D👧', 1),
      ('https://example.com/a/very/long/path/that/goes/on', 23),
      ('(https://example.com/x).', 26),
      ('see example.com', 15),
      ('https://example.com。あと', 34),
      ('https://foo.invalidtld/x', 36),
      ('HTTPS://EXAMPLE.COM', 31),
      ('https://medium.com/@ann/how-we-grew', 23),
      ('https://mastodon.social/@ann@example.social', 55),
      ('https://a..com/abcdefghijklmnopqrstuvwxyz', 53),
      ('https://-a.com/x', 28),
      ('https://example.com:99999/x', 39),
      ('https://a.b.c.d.e.com/x', 35),
      ('https://co.uk/x', 27),
      ('@ann@example.social hi', 7),
      ('@ann@пример.рф', 14),
      ('mail@ann@example.social', 23),
      ('@ann@example.social.', 5),
      ('hi @ann@example.social.', 8),
      ('@ann@example.social, hi', 8),
      ('@ann@example.social!', 5),
      ('@ann@example.social?', 5),
      ('@ann@example.social;', 5),
      ('@ann@example.social:', 5),
      ('@ann@example.social)', 5),
      ('@ann@example.social"', 5),
      ("@ann@example.social'", 5),
      ('@ann@example.social).', 21),
      ('(https://example.com/x)', 25),
      ('"https://example.com/x"', 25),
      ('"https://example.com/x".', 26),
      ('xhttps://example.com/x', 34),
      ('https://example.com:443/x', 23),
      ('https://example.com:65535/x', 23),
      ('https://example.com:0/x', 35),
      ('https://xn--bcher-kva.com/x', 39),
      ('https://a.home/x', 28),
      ('http://\u0301', 19),
      ('http://\uFE0F', 19),
    ];
    for (final (input, want) in table) {
      test('$input -> $want', () {
        expect(measureText(input, TextMeasure.mastodonWeighted), want);
      });
    }

    test('the link token limit is 2,000 characters', () {
      const base = 'https://example.com/';
      final atLimit = '$base${'a' * 1980}';
      expect(atLimit.length, 2000);
      expect(measureText(atLimit, TextMeasure.mastodonWeighted), 23);
      final over = '$base${'a' * 1981}';
      expect(measureText(over, TextMeasure.mastodonWeighted), 2013);
    });
  });

  group('postText', () {
    const a = 'https://a.example/';
    test('composes the text, the link, and the tags, each on its own paragraph', () {
      expect(postText(text: 'hi', tags: const []), 'hi');
      expect(postText(text: 'hi', link: a, tags: const []), 'hi\n\nhttps://a.example/');
      expect(postText(text: 'see https://a.example/ ok', link: a, tags: const []), 'see https://a.example/ ok');
      expect(postText(text: 'hi', tags: const ['one', 'two']), 'hi\n\n#one #two');
      expect(postText(text: 'hi', link: a, tags: const ['one']), 'hi\n\nhttps://a.example/\n\n#one');
      expect(postText(text: 'I like #Rust', tags: const ['rust', 'go']), 'I like #Rust\n\n#go');
      expect(postText(text: '', link: a, tags: const []), 'https://a.example/');
      expect(postText(text: 'שלום עולם', tags: const []), 'שלום עולם');
    });

    test('counts only a whole link or tag as already there', () {
      const page = 'https://a.example/page';
      expect(postText(text: 'Our #rustacean meetup', tags: const ['rust']), 'Our #rustacean meetup\n\n#rust');
      expect(
        postText(text: 'See https://a.example/page2', link: page, tags: const []),
        'See https://a.example/page2\n\nhttps://a.example/page',
      );
      expect(
        postText(text: 'See (https://a.example/page).', link: page, tags: const []),
        'See (https://a.example/page).',
      );
      expect(
        postText(text: 'See https://a.example', link: 'https://a.example/', tags: const []),
        'See https://a.example',
      );
      expect(postText(text: '#rust, always', tags: const ['rust']), '#rust, always');
    });

    test('adds a repeated tag once, whatever its case', () {
      expect(postText(text: 'hi', tags: const ['a', 'A']), 'hi\n\n#a');
    });

    test('treats a tag held in other case as held, and one followed by an underscore as longer', () {
      expect(postText(text: 'Love #RUST', tags: const ['rust']), 'Love #RUST');
      expect(postText(text: 'Love #rust_lang', tags: const ['rust']), 'Love #rust_lang\n\n#rust');
    });

    test('counts a bare-host link with the slash the server adds', () {
      expect(postText(text: 'hi', link: 'https://a.example', tags: const []), 'hi\n\nhttps://a.example/');
    });

    test('trims the Arabic marks the server trims around a link, and no others', () {
      const link = 'https://a.example/page';
      expect(
        postText(text: 'انظر https://a.example/page،', link: link, tags: const []),
        'انظر https://a.example/page،',
      );
      expect(
        postText(text: 'انظر «https://a.example/page»', link: link, tags: const []),
        'انظر «https://a.example/page»\n\nhttps://a.example/page',
      );
    });

    test('normalizes links the way the server stores them', () {
      expect(postText(text: 'hi', link: 'https://A.EXAMPLE/Path', tags: const []), 'hi\n\nhttps://a.example/Path');
      expect(postText(text: 'hi', link: 'https://a.example:443/x', tags: const []), 'hi\n\nhttps://a.example/x');
      expect(postText(text: 'hi', link: 'https://a.example/a/../b/./c', tags: const []), 'hi\n\nhttps://a.example/b/c');
      expect(postText(text: 'hi', link: 'https://a.example/café', tags: const []), 'hi\n\nhttps://a.example/caf%C3%A9');
    });
  });

  group('countedText', () {
    test('counts the whole post when the platform counts link and tags in it', () {
      expect(
        countedText(text: 'hi', link: 'https://a.example/', tags: const ['one'], includesLinkAndTags: true),
        'hi\n\nhttps://a.example/\n\n#one',
      );
      expect(countedText(text: 'hi', link: 'https://a.example', tags: const ['one'], includesLinkAndTags: false), 'hi');
    });
  });

  group('overflowStart', () {
    test('is the UTF-16 index where the text first goes past the limit, in the format own measure', () {
      const family = '\u{1F469}\u200D\u{1F469}\u200D\u{1F467}';
      expect(
        overflowStart(
          'abc$family'
          'def',
          4,
          TextMeasure.graphemes,
        ),
        3 + family.length,
      );
      expect(overflowStart('ééé', 3, TextMeasure.bytes), 1);
      expect(overflowStart('ab https://example.com/long', 5, TextMeasure.xWeighted), 3);
      expect(overflowStart('你好世界', 5, TextMeasure.xWeighted), 2);
      expect(overflowStart('ab https://example.com/x). more text here', 26, TextMeasure.xWeighted), 24);
      expect(overflowStart('ab https://example.com/x more', 25, TextMeasure.mastodonWeighted), 3);
      expect(overflowStart('ab https://example.com/x', 26, TextMeasure.mastodonWeighted), 24);
      expect(overflowStart('(https://example.com/x).', 25, TextMeasure.mastodonWeighted), 23);
      expect(overflowStart('(https://example.com/x).', 24, TextMeasure.mastodonWeighted), 22);
    });

    test('is the whole text when it fits', () {
      expect(overflowStart('short', 280, TextMeasure.graphemes), 5);
      expect(overflowStart('', 10, TextMeasure.bytes), 0);
    });

    test('counts the link and tags a platform adds to the text', () {
      expect(
        overflowStart('hello world', 12, TextMeasure.graphemes, tags: const ['tag'], includesLinkAndTags: true),
        6,
      );
      expect(overflowStart('hello world', 12, TextMeasure.graphemes), 11);
      expect(
        overflowStart('hello world', 12, TextMeasure.mastodonWeighted, tags: const ['tag'], includesLinkAndTags: true),
        6,
      );
      expect(overflowStart('hello world', 12, TextMeasure.mastodonWeighted), 11);
    });
  });
}
