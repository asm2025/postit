import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:postit/ui/widgets/code_point_limit_formatter.dart';

TextEditingValue _value(String text) => TextEditingValue(
  text: text,
  selection: TextSelection.collapsed(offset: text.length),
);

String _apply(CodePointLimitFormatter formatter, String text) =>
    formatter.formatEditUpdate(const TextEditingValue(), _value(text)).text;

void main() {
  test('limits are the server merge and search limits', () {
    expect(mergeValueMaxChars, 256);
    expect(contactSearchMaxChars, 100);
  });

  test('keeps 256 code points and cuts the 257th', () {
    final formatter = CodePointLimitFormatter(mergeValueMaxChars);
    final kept = 'a' * 256;
    expect(_apply(formatter, kept), kept);
    expect(_apply(formatter, '${kept}b'), kept);
    expect(_apply(formatter, 'a' * 300).length, 256);
  });

  test('counts emoji as one code point each', () {
    final formatter = CodePointLimitFormatter(mergeValueMaxChars);
    final emoji = '😀' * 256;
    expect(_apply(formatter, emoji), emoji);
    expect(_apply(formatter, '${emoji}b'), emoji);
    expect(_apply(formatter, emoji).runes.length, 256);
  });

  test('never splits a surrogate pair', () {
    final formatter = CodePointLimitFormatter(mergeValueMaxChars);
    final text = '${'a' * 255}😀b';
    final out = _apply(formatter, text);
    expect(out, '${'a' * 255}😀');
    expect(out.runes.length, 256);
    expect(out.runes.last, 0x1F600);
    for (var i = 0; i < out.length; i++) {
      final unit = out.codeUnitAt(i);
      if (unit >= 0xD800 && unit <= 0xDBFF) {
        expect(i + 1 < out.length, isTrue);
        expect(out.codeUnitAt(i + 1) >= 0xDC00 && out.codeUnitAt(i + 1) <= 0xDFFF, isTrue);
      }
    }
  });

  test('moves the caret to the end of the cut text', () {
    final formatter = CodePointLimitFormatter(contactSearchMaxChars);
    final result = formatter.formatEditUpdate(
      const TextEditingValue(),
      TextEditingValue(text: 'a' * 101, selection: const TextSelection.collapsed(offset: 101)),
    );
    expect(result.text.length, 100);
    expect(result.selection.baseOffset, 100);
  });

  group('at the limit', () {
    TextEditingValue at(String text, int start, [int? end]) => TextEditingValue(
      text: text,
      selection: TextSelection(baseOffset: start, extentOffset: end ?? start),
    );

    test('typing in the middle of a full field changes nothing', () {
      final old = at('abcde', 1);
      expect(CodePointLimitFormatter(5).formatEditUpdate(old, at('aXbcde', 2)), old);
    });

    test('a paste in the middle is cut, never the text after it', () {
      final result = CodePointLimitFormatter(5).formatEditUpdate(at('abc', 1), at('aWXYZbc', 5));
      expect(result.text, 'aWXbc');
      expect(result.selection, const TextSelection.collapsed(offset: 3));
    });

    test('a paste that repeats the text around it goes in at the caret', () {
      expect(CodePointLimitFormatter(3).formatEditUpdate(at('ab', 1), at('abab', 3)).text, 'abb');
    });

    test('replacing a selection keeps the rest', () {
      expect(CodePointLimitFormatter(5).formatEditUpdate(at('abcde', 1, 3), at('aXYZde', 4)).text, 'aXYde');
    });

    test('emoji are never split and the caret lands after what was kept', () {
      final result = CodePointLimitFormatter(4).formatEditUpdate(at('ab', 1), at('a😀😀😀b', 7));
      expect(result.text, 'a😀😀b');
      expect(result.selection.baseOffset, 5);
    });

    test('a stored value already over the limit can still be shortened', () {
      expect(CodePointLimitFormatter(3).formatEditUpdate(at('abcdef', 6), at('abcde', 5)).text, 'abcde');
    });
  });

  test('a tag limit counts each comma-separated tag by itself', () {
    final formatter = CodePointLimitFormatter(5, perTag: true);
    expect(_apply(formatter, 'one,two,three,four'), 'one,two,three,four');
    expect(_apply(formatter, 'one,toolong,six'), 'one,toolo,six');
    expect(_apply(formatter, 'toolong'), 'toolo');
    // The comma that ends a full tag still gets through.
    expect(formatter.formatEditUpdate(_value('three'), _value('three,')).text, 'three,');
  });
}
