import 'dart:convert';

import 'package:characters/characters.dart';
import 'package:postit/api/exports.dart';
import 'package:unorm_dart/unorm_dart.dart' as unorm;

/*
 * An exact port of `backend/crates/core/src/validation/text.rs` (`measure`) and
 * `backend/crates/core/src/validation/mastodon.rs` (`mastodon_weighted`), and of
 * `backend/crates/core/src/compose.rs` (`post_text`), matching
 * `web/src/components/kit/textMeasure.ts`. The counter only informs; the server decides.
 */

const _xUrlWeight = 23;
const _linkWeight = 23;
const _unclearLinkExtra = 12;
const _maxLinkChars = 2000;

const _commonTlds = {
  'com',
  'org',
  'net',
  'edu',
  'gov',
  'mil',
  'int',
  'info',
  'biz',
  'name',
  'pro',
  'aero',
  'coop',
  'museum',
  'jobs',
  'mobi',
  'travel',
  'cat',
  'tel',
  'asia',
  'post',
  'io',
  'ai',
  'app',
  'dev',
  'tech',
  'online',
  'site',
  'website',
  'blog',
  'shop',
  'store',
  'news',
  'media',
  'social',
  'cloud',
  'host',
  'space',
  'live',
  'world',
  'life',
  'today',
  'email',
  'design',
  'studio',
  'agency',
  'digital',
  'network',
  'solutions',
  'services',
  'systems',
  'software',
  'group',
  'company',
  'center',
  'uk',
  'us',
  'ca',
  'au',
};

const _publicSuffixLabels = {'co', 'com', 'net', 'org', 'gov', 'edu', 'ac', 'ne', 'or', 'go'};

/// Punctuation a sentence puts around a link, which is not part of it (Arabic marks included).
const _aroundALink = {
  0x2E,
  0x2C,
  0x3B,
  0x3A,
  0x21,
  0x3F,
  0x28,
  0x29,
  0x5B,
  0x5D,
  0x3C,
  0x3E,
  0x22,
  0x27,
  0x060C,
  0x061B,
  0x061F,
};

const _urlTrailing = {0x2E, 0x2C, 0x3B, 0x3A, 0x21, 0x3F, 0x29, 0x5D, 0x7D, 0x27, 0x22};

/// `char::is_whitespace` in Rust (Unicode White_Space).
bool _isWhitespaceRune(int c) =>
    (c >= 0x09 && c <= 0x0D) ||
    c == 0x20 ||
    c == 0x85 ||
    c == 0xA0 ||
    c == 0x1680 ||
    (c >= 0x2000 && c <= 0x200A) ||
    c == 0x2028 ||
    c == 0x2029 ||
    c == 0x202F ||
    c == 0x205F ||
    c == 0x3000;

int _runeAt(String s, int index) {
  final unit = s.codeUnitAt(index);
  if (unit >= 0xD800 && unit <= 0xDBFF && index + 1 < s.length) {
    final next = s.codeUnitAt(index + 1);
    if (next >= 0xDC00 && next <= 0xDFFF) {
      return 0x10000 + ((unit - 0xD800) << 10) + (next - 0xDC00);
    }
  }
  return unit;
}

int _runeLength(int rune) => rune > 0xFFFF ? 2 : 1;

int? _runeBefore(String s, int index) {
  if (index <= 0) return null;
  final unit = s.codeUnitAt(index - 1);
  if (unit >= 0xDC00 && unit <= 0xDFFF && index >= 2) {
    final high = s.codeUnitAt(index - 2);
    if (high >= 0xD800 && high <= 0xDBFF) {
      return 0x10000 + ((high - 0xD800) << 10) + (unit - 0xDC00);
    }
  }
  return unit;
}

/// The length of [text] the way a platform counts it.
int measureText(String text, TextMeasure measure) {
  final kind = switch (measure) {
    TextMeasureKnown(:final value) => value,
    TextMeasureUnknown() => null,
  };
  return switch (kind) {
    null || TextMeasureValue.graphemes => text.characters.length,
    TextMeasureValue.xWeighted => _xWeighted(text),
    TextMeasureValue.utf16Units => text.length,
    TextMeasureValue.bytes => utf8.encode(text).length,
    TextMeasureValue.codePoints => text.runes.length,
    TextMeasureValue.mastodonWeighted => _mastodonWeighted(text),
  };
}

bool _hasUrlScheme(String run) {
  if (run.length >= 8 && run.substring(0, 8).toLowerCase() == 'https://') return true;
  if (run.length >= 7 && run.substring(0, 7).toLowerCase() == 'http://') return true;
  return false;
}

int _graphemeWeight(String grapheme) {
  if (_isEmojiSequence(grapheme)) return 2;
  var sum = 0;
  for (final c in grapheme.runes) {
    sum += _charWeight(c);
  }
  return sum;
}

bool _isEmojiSequence(String grapheme) {
  final runes = grapheme.runes.toList();
  if (runes.length < 2) return false;
  return runes.any(
    (c) =>
        c == 0x200D || c == 0xFE0F || c == 0x20E3 || (c >= 0x1F1E6 && c <= 0x1F1FF) || (c >= 0x1F3FB && c <= 0x1F3FF),
  );
}

int _charWeight(int c) =>
    (c <= 0x10FF || (c >= 0x2000 && c <= 0x200D) || (c >= 0x2010 && c <= 0x201F) || (c >= 0x2032 && c <= 0x2037))
    ? 1
    : 2;

int _weightOf(String text) {
  var sum = 0;
  for (final grapheme in text.characters) {
    sum += _graphemeWeight(grapheme);
  }
  return sum;
}

int _xWeighted(String text) {
  final normalized = unorm.nfc(text);
  var total = 0;
  var rest = normalized;
  while (rest.isNotEmpty) {
    final first = _runeAt(rest, 0);
    final whitespace = _isWhitespaceRune(first);
    var end = 0;
    while (end < rest.length) {
      final rune = _runeAt(rest, end);
      if (_isWhitespaceRune(rune) != whitespace) break;
      end += _runeLength(rune);
    }
    final run = rest.substring(0, end);
    final tail = rest.substring(end);
    if (!whitespace && _hasUrlScheme(run)) {
      var trimmedEnd = run.length;
      while (trimmedEnd > 0) {
        final prev = _runeBefore(run, trimmedEnd)!;
        if (!_urlTrailing.contains(prev)) break;
        trimmedEnd -= _runeLength(prev);
      }
      total += _xUrlWeight + _weightOf(run.substring(trimmedEnd));
    } else {
      total += _weightOf(run);
    }
    rest = tail;
  }
  return total;
}

({int len, bool lowercase})? _schemeAt(String text, int at) {
  final rest = text.substring(at);
  if (rest.length >= 8 && rest.substring(0, 8).toLowerCase() == 'https://') {
    return (len: 8, lowercase: rest.startsWith('https://'));
  }
  if (rest.length >= 7 && rest.substring(0, 7).toLowerCase() == 'http://') {
    return (len: 7, lowercase: rest.startsWith('http://'));
  }
  return null;
}

bool _isAsciiAlphanumeric(int c) => (c >= 0x30 && c <= 0x39) || (c >= 0x41 && c <= 0x5A) || (c >= 0x61 && c <= 0x7A);

bool _isRestChar(int c) =>
    _isAsciiAlphanumeric(c) ||
    c == 0x2F ||
    c == 0x5F ||
    c == 0x2D ||
    c == 0x2E ||
    c == 0x3D ||
    c == 0x26 ||
    c == 0x3F ||
    c == 0x25 ||
    c == 0x2B ||
    c == 0x7E ||
    c == 0x23;

bool _restIsClear(String rest) {
  if (rest.isEmpty) return true;
  final runes = rest.runes.toList();
  final first = runes.first;
  if (first != 0x2F && first != 0x3F) return false;
  var previous = first;
  for (final c in runes.skip(1)) {
    if (c == 0x40) {
      if (previous != 0x2F) return false;
    } else if (!_isRestChar(c)) {
      return false;
    }
    previous = c;
  }
  return true;
}

bool _hostIsClear(String host) {
  final labels = host.split('.');
  if (labels.length < 2 || labels.length > 5) return false;
  for (final label in labels) {
    if (label.isEmpty || label.startsWith('-') || label.endsWith('-')) return false;
    for (final c in label.runes) {
      if (!_isAsciiAlphanumeric(c) && c != 0x2D) return false;
    }
    if (label.length >= 4 && label.substring(0, 4).toLowerCase() == 'xn--') return false;
  }
  final last = labels.last.toLowerCase();
  if (!_commonTlds.contains(last)) return false;
  if (labels.length == 2 &&
      labels[1].length == 2 &&
      labels[1].runes.every((c) => (c >= 0x41 && c <= 0x5A) || (c >= 0x61 && c <= 0x7A)) &&
      _publicSuffixLabels.contains(labels[0].toLowerCase())) {
    return false;
  }
  return true;
}

/// The trailing punctuation of a clear link token, or null when the token is not clear.
String? _clearLinkTrailing(String token) {
  final int schemeLen;
  if (token.startsWith('https://')) {
    schemeLen = 8;
  } else if (token.startsWith('http://')) {
    schemeLen = 7;
  } else {
    return null;
  }
  var trimmedEnd = token.length;
  while (trimmedEnd > 0) {
    final prev = _runeBefore(token, trimmedEnd)!;
    if (!_urlTrailing.contains(prev)) break;
    trimmedEnd -= _runeLength(prev);
  }
  final trimmed = token.substring(0, trimmedEnd);
  final trailing = token.substring(trimmedEnd);
  if (trimmed.length < schemeLen) return null;
  final afterScheme = trimmed.substring(schemeLen);
  var authorityEnd = afterScheme.length;
  final slash = afterScheme.indexOf('/');
  final question = afterScheme.indexOf('?');
  if (slash >= 0 && slash < authorityEnd) authorityEnd = slash;
  if (question >= 0 && question < authorityEnd) authorityEnd = question;
  final authority = afterScheme.substring(0, authorityEnd);
  final rest = afterScheme.substring(authorityEnd);
  var host = authority;
  final colon = authority.indexOf(':');
  if (colon >= 0) {
    host = authority.substring(0, colon);
    final portText = authority.substring(colon + 1);
    if (portText.isEmpty || !portText.runes.every((c) => c >= 0x30 && c <= 0x39)) return null;
    final port = int.tryParse(portText);
    if (port == null || port < 1 || port > 65535) return null;
  }
  if (!_hostIsClear(host) || !_restIsClear(rest)) return null;
  final last = _runeBefore(trimmed, trimmed.length)!;
  if (!(_isAsciiAlphanumeric(last) || last == 0x2F)) return null;
  return trailing;
}

/// The end of the whole mention and of its `@user` part, when a mention is clear at [at].
(int end, int userEnd)? _clearMention(String text, int at) {
  final before = _runeBefore(text, at);
  if (before != null && !_isWhitespaceRune(before) && before != 0x28) return null;
  if (_runeAt(text, at) != 0x40) return null;
  var cursor = at + 1;
  final userStart = cursor;
  while (cursor < text.length) {
    final c = text.codeUnitAt(cursor);
    if (!(_isAsciiAlphanumeric(c) || c == 0x5F)) break;
    cursor++;
  }
  final userEnd = cursor;
  if (userEnd == userStart || cursor >= text.length || text.codeUnitAt(cursor) != 0x40) return null;
  cursor++;
  while (true) {
    final wordStart = cursor;
    while (cursor < text.length && _isAsciiAlphanumeric(text.codeUnitAt(cursor))) {
      cursor++;
    }
    if (cursor == wordStart) return null;
    if (cursor + 1 < text.length &&
        (text.codeUnitAt(cursor) == 0x2E || text.codeUnitAt(cursor) == 0x2D) &&
        _isAsciiAlphanumeric(text.codeUnitAt(cursor + 1))) {
      cursor++;
      continue;
    }
    break;
  }
  final end = cursor;
  final rest = text.substring(end);
  var clear = true;
  if (rest.isNotEmpty) {
    final first = _runeAt(rest, 0);
    if (_isWhitespaceRune(first)) {
      clear = true;
    } else if (const {0x2E, 0x2C, 0x21, 0x3F, 0x3B, 0x3A, 0x29, 0x22, 0x27}.contains(first)) {
      final nextIndex = _runeLength(first);
      clear = nextIndex >= rest.length || _isWhitespaceRune(_runeAt(rest, nextIndex));
    } else {
      clear = false;
    }
  }
  return clear ? (end, userEnd) : null;
}

int _mastodonWeighted(String text) {
  var total = 0;
  var plainStart = 0;
  var at = 0;
  while (at < text.length) {
    final scheme = _schemeAt(text, at);
    if (scheme != null) {
      final before = _runeBefore(text, at);
      final boundary = before == null || _isWhitespaceRune(before) || before == 0x28 || before == 0x22;
      var tokenEnd = at;
      while (tokenEnd < text.length) {
        final rune = _runeAt(text, tokenEnd);
        if (_isWhitespaceRune(rune)) break;
        tokenEnd += _runeLength(rune);
      }
      final token = text.substring(at, tokenEnd);
      if (boundary && scheme.lowercase && token.runes.length <= _maxLinkChars) {
        final trailing = _clearLinkTrailing(token);
        if (trailing != null) {
          total += text.substring(plainStart, at).characters.length;
          total += _linkWeight;
          total += trailing.characters.length;
          at = tokenEnd;
          plainStart = tokenEnd;
          continue;
        }
      }
      total += _unclearLinkExtra;
      at += scheme.len;
      continue;
    }
    final mention = _clearMention(text, at);
    if (mention != null) {
      total += text.substring(plainStart, at).characters.length;
      total += text.substring(at, mention.$2).characters.length;
      at = mention.$1;
      plainStart = at;
      continue;
    }
    at += _runeLength(_runeAt(text, at));
  }
  total += text.substring(plainStart).characters.length;
  return total;
}

/// A URL as the server stores it (WHATWG form: a bare host gains `/`); an unparseable one stays
/// as typed. `Uri.parse` differs from the server's `url` crate for a non-ASCII host, which the
/// server turns into punycode, so for such a link the counter is approximate and the server
/// decides.
String _hrefOf(String link) {
  try {
    final uri = Uri.parse(link);
    if (uri.scheme.isEmpty) return link;
    final path = uri.path.isEmpty && uri.host.isNotEmpty ? '/' : uri.path;
    return uri.replace(path: path).toString();
  } on FormatException {
    return link;
  }
}

List<String> _splitWhitespace(String text) {
  final words = <String>[];
  var at = 0;
  while (at < text.length) {
    while (at < text.length) {
      final rune = _runeAt(text, at);
      if (!_isWhitespaceRune(rune)) break;
      at += _runeLength(rune);
    }
    final start = at;
    while (at < text.length) {
      final rune = _runeAt(text, at);
      if (_isWhitespaceRune(rune)) break;
      at += _runeLength(rune);
    }
    if (at > start) words.add(text.substring(start, at));
  }
  return words;
}

String _trimAround(String word) {
  final runes = word.runes.toList();
  var start = 0;
  var end = runes.length;
  while (start < end && _aroundALink.contains(runes[start])) {
    start++;
  }
  while (end > start && _aroundALink.contains(runes[end - 1])) {
    end--;
  }
  var result = runes.sublist(start, end).map(String.fromCharCode).join();
  while (result.endsWith('/')) {
    result = result.substring(0, result.length - 1);
  }
  return result;
}

String _trimTrailingSlashes(String s) {
  var end = s.length;
  while (end > 0 && s.codeUnitAt(end - 1) == 0x2F) {
    end--;
  }
  return s.substring(0, end);
}

bool _holdsLink(String text, String link) {
  final wanted = _trimTrailingSlashes(link);
  return _splitWhitespace(text).any((word) => _trimAround(word) == wanted);
}

final _alphanumericRune = RegExp(r'^[\p{Alphabetic}\p{N}]$', unicode: true);

bool _isAlphanumeric(int rune) => _alphanumericRune.hasMatch(String.fromCharCode(rune));

bool _holdsTag(String lowered, String hashtag) {
  var from = 0;
  while (true) {
    final at = lowered.indexOf(hashtag, from);
    if (at < 0) return false;
    final next = at + hashtag.length;
    if (next >= lowered.length || (!_isAlphanumeric(_runeAt(lowered, next)) && _runeAt(lowered, next) != 0x5F)) {
      return true;
    }
    from = at + hashtag.length;
  }
}

/// The text of a post as a platform with no separate link or tag field shows it: the text,
/// then the link unless the text already holds it, then the `#tags` it does not already hold,
/// each part on its own paragraph. With nothing to add the text comes back unchanged.
String postText({required String text, String? link, required List<String> tags}) {
  final lowered = text.toLowerCase();
  final parts = <String>[];
  if (text.isNotEmpty) parts.add(text);
  if (link != null && link.isNotEmpty) {
    final href = _hrefOf(link);
    if (!_holdsLink(text, href)) parts.add(href);
  }
  final added = <String>[];
  for (final tag in tags) {
    final hashtag = '#$tag';
    final key = hashtag.toLowerCase();
    if (!_holdsTag(lowered, key) && !added.any((t) => t.toLowerCase() == key)) {
      added.add(hashtag);
    }
  }
  if (added.isNotEmpty) parts.add(added.join(' '));
  return parts.join('\n\n');
}

/// The string a platform's limit applies to: the whole post when the platform counts link and
/// tags in it.
String countedText({
  required String text,
  String? link,
  required List<String> tags,
  required bool includesLinkAndTags,
}) => includesLinkAndTags ? postText(text: text, link: link, tags: tags) : text;

List<int> _graphemeEnds(String text, int from, int to) {
  if (to <= from) return const [];
  final ends = <int>[];
  var at = from;
  for (final grapheme in text.substring(from, to).characters) {
    at += grapheme.length;
    ends.add(at);
  }
  return ends;
}

List<int> _mastodonPieceEnds(String text) {
  final ends = <int>[];
  var plainStart = 0;
  var at = 0;
  while (at < text.length) {
    final scheme = _schemeAt(text, at);
    if (scheme != null) {
      final before = _runeBefore(text, at);
      final boundary = before == null || _isWhitespaceRune(before) || before == 0x28 || before == 0x22;
      var tokenEnd = at;
      while (tokenEnd < text.length) {
        final rune = _runeAt(text, tokenEnd);
        if (_isWhitespaceRune(rune)) break;
        tokenEnd += _runeLength(rune);
      }
      final token = text.substring(at, tokenEnd);
      if (boundary && scheme.lowercase && token.runes.length <= _maxLinkChars) {
        final trailing = _clearLinkTrailing(token);
        if (trailing != null) {
          ends.addAll(_graphemeEnds(text, plainStart, at));
          final linkEnd = tokenEnd - trailing.length;
          ends.add(linkEnd);
          ends.addAll(_graphemeEnds(text, linkEnd, tokenEnd));
          at = tokenEnd;
          plainStart = tokenEnd;
          continue;
        }
      }
      at += scheme.len;
      continue;
    }
    final mention = _clearMention(text, at);
    if (mention != null) {
      ends.addAll(_graphemeEnds(text, plainStart, at));
      ends.add(mention.$1);
      at = mention.$1;
      plainStart = at;
      continue;
    }
    at += _runeLength(_runeAt(text, at));
  }
  ends.addAll(_graphemeEnds(text, plainStart, text.length));
  return ends;
}

List<({String run, bool whitespace})> _runsOf(String text) {
  final runs = <({String run, bool whitespace})>[];
  var at = 0;
  while (at < text.length) {
    final start = at;
    final whitespace = _isWhitespaceRune(_runeAt(text, at));
    while (at < text.length) {
      final rune = _runeAt(text, at);
      if (_isWhitespaceRune(rune) != whitespace) break;
      at += _runeLength(rune);
    }
    runs.add((run: text.substring(start, at), whitespace: whitespace));
  }
  return runs;
}

/// Where the overflow of [text] starts, as a UTF-16 index: the end of the longest run of whole
/// graphemes that still fits [max] under [measure]. A text that fits gives its own length.
int overflowStart(
  String text,
  int max,
  TextMeasure measure, {
  String? link,
  List<String> tags = const [],
  bool includesLinkAndTags = false,
}) {
  String counted(String cut) => includesLinkAndTags ? postText(text: cut, link: link, tags: tags) : cut;
  if (measure == TextMeasure.mastodonWeighted) {
    final ends = _mastodonPieceEnds(text);
    if (measureText(counted(text), measure) <= max) return text.length;
    String prefixAt(int k) => k == 0 ? '' : text.substring(0, ends[k - 1]);
    var lo = 0;
    var hi = ends.length;
    while (lo < hi) {
      final mid = (lo + hi + 1) ~/ 2;
      if (measureText(counted(prefixAt(mid)), measure) <= max) {
        lo = mid;
      } else {
        hi = mid - 1;
      }
    }
    return lo == 0 ? 0 : ends[lo - 1];
  }
  final graphemes = text.characters.toList();
  String prefix(int k) => graphemes.take(k).join();
  if (measureText(counted(text), measure) <= max) return text.length;
  var lo = 0;
  var hi = graphemes.length;
  while (lo < hi) {
    final mid = (lo + hi + 1) ~/ 2;
    if (measureText(counted(prefix(mid)), measure) <= max) {
      lo = mid;
    } else {
      hi = mid - 1;
    }
  }
  var at = prefix(lo).length;
  if (measure == TextMeasure.xWeighted) {
    var index = 0;
    for (final (:run, :whitespace) in _runsOf(text)) {
      if (!whitespace && _hasUrlScheme(run)) {
        final runes = run.runes.toList();
        var end = runes.length;
        while (end > 0 && _urlTrailing.contains(runes[end - 1])) {
          end--;
        }
        final link = runes.sublist(0, end).map(String.fromCharCode).join();
        if (index < at && at < index + link.length) at = index;
      }
      index += run.length;
    }
  }
  return at;
}
