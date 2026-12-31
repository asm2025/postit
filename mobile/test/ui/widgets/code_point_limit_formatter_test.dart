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
}
