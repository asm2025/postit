import 'dart:math' as math;

import 'package:flutter/services.dart';

/// The most code points a name or a custom field value may hold: the server's
/// `MERGE_VALUE_MAX_CHARS`, since each fills a merge tag in every campaign.
const mergeValueMaxChars = 256;

/// The most code points a contact search or tag filter may hold.
const contactSearchMaxChars = 100;

/// Cuts text after [max] code points, the way the server counts characters, and never inside a
/// surrogate pair. Use this instead of `TextField.maxLength`, which counts grapheme clusters.
class CodePointLimitFormatter extends TextInputFormatter {
  CodePointLimitFormatter(this.max);

  final int max;

  @override
  TextEditingValue formatEditUpdate(TextEditingValue oldValue, TextEditingValue newValue) {
    final text = newValue.text;
    final runes = text.runes;
    if (runes.length <= max) return newValue;
    final cut = String.fromCharCodes(runes.take(max));
    final selection = newValue.selection;
    final offset = selection.isValid ? math.min(selection.baseOffset, cut.length) : cut.length;
    return TextEditingValue(
      text: cut,
      selection: TextSelection.collapsed(offset: offset),
      composing: TextRange.empty,
    );
  }
}
