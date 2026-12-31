import 'dart:math' as math;

import 'package:flutter/services.dart';

/// The most code points a name or a custom field value may hold: the server's
/// `MERGE_VALUE_MAX_CHARS`, since each fills a merge tag in every campaign.
const mergeValueMaxChars = 256;

/// The most code points a contact search or tag filter may hold.
const contactSearchMaxChars = 100;

/// Keeps text to [max] code points, the way the server counts characters, and never splits a
/// surrogate pair. Use this instead of `TextField.maxLength`, which counts grapheme clusters.
///
/// What no longer fits is cut from the text being typed or pasted, never from the text already
/// around it.
class CodePointLimitFormatter extends TextInputFormatter {
  CodePointLimitFormatter(this.max, {this.perTag = false});

  final int max;

  /// Limits each comma-separated tag by itself, for an input that splits a paste into tags.
  final bool perTag;

  @override
  TextEditingValue formatEditUpdate(TextEditingValue oldValue, TextEditingValue newValue) {
    if (perTag && newValue.text.contains(',')) return _limitTags(newValue);
    final next = newValue.text.runes.toList();
    if (next.length <= max) return newValue;

    // The edit is what lies between the start and the end both texts share. The start stops at the
    // old caret, so a paste that repeats the text around it is still found where it was made.
    final old = oldValue.text.runes.toList();
    final caret = oldValue.selection.isValid
        ? oldValue.text.substring(0, oldValue.selection.start).runes.length
        : old.length;
    final shorter = math.min(old.length, next.length);
    var start = 0;
    while (start < math.min(shorter, caret) && old[start] == next[start]) {
      start++;
    }
    var end = 0;
    while (end < shorter - start && old[old.length - 1 - end] == next[next.length - 1 - end]) {
      end++;
    }
    final typed = next.length - start - end;
    // Only text was removed: a stored value over the limit can still be shortened.
    if (typed == 0) return newValue;

    final kept = (max - start - end).clamp(0, typed);
    final head = String.fromCharCodes(next.take(start + kept));
    final text = head + String.fromCharCodes(next.skip(next.length - end));
    if (text == oldValue.text) return oldValue;
    return TextEditingValue(
      text: text,
      selection: TextSelection.collapsed(offset: head.length),
    );
  }

  TextEditingValue _limitTags(TextEditingValue value) {
    final text = [for (final tag in value.text.split(',')) String.fromCharCodes(tag.runes.take(max))].join(',');
    if (text == value.text) return value;
    return TextEditingValue(
      text: text,
      selection: TextSelection.collapsed(offset: text.length),
    );
  }
}
