import 'package:flutter_test/flutter_test.dart';
import 'package:postit/api/exports.dart';
import 'package:postit/ui/compose/formats.dart';

Map<String, Object?> _rules({List<Object?> kinds = const ['image'], int min = 1, int max = 4}) => {
  'aspect_ratios': <Object?>[],
  'kinds': kinds,
  'max_count': max,
  'min_count': min,
  'mime_types': <Object?>[],
  'safe_zones': <Object?>[],
};

Map<String, Object?> _textRules() => {'max': 280, 'measure': 'graphemes', 'required': true};

FormatSpec _format(String id, {Map<String, Object?>? media, Map<String, Object?>? selectedBy}) =>
    FormatSpec.fromJson({'id': id, 'media': media ?? _rules(), 'text': _textRules(), 'selected_by': ?selectedBy});

AgentDescriptor _descriptor(List<FormatSpec> formats) => AgentDescriptor.fromJson({
  'platform': 'p1',
  'display_name': 'Social One',
  'brand_color': '#336699',
  'kind': 'broadcast',
  'connect': {'method': 'credentials', 'schema': <String, Object?>{}},
  'formats': [for (final f in formats) f.toJson()],
  'capabilities': <Object?>[],
  'config_schema_version': 1,
  'quota_buckets': <Object?>[],
  'options_schema': {'type': 'object', 'properties': <String, Object?>{}},
  'guide': {'steps': <Object?>[], 'url': null},
});

AccountDto _account({List<FormatSpec>? formats}) => AccountDto.fromJson({
  'id': 'a1',
  'platform': 'p1',
  'display_name': 'Shop',
  'remote_account_id': 'r1',
  'status': 'active',
  'test_account': false,
  'created_at': '2026-10-01T10:00:00Z',
  'updated_at': '2026-10-01T10:00:00Z',
  'formats': ?formats?.map((f) => f.toJson()).toList(),
});

void main() {
  final formats = [
    _format('text', media: _rules(kinds: const [], min: 0, max: 0)),
    _format('image'),
    _format('video', media: _rules(kinds: const ['video'], max: 1)),
    _format(
      'reel',
      media: _rules(kinds: const ['video'], max: 1),
      selectedBy: {'option': 'kind', 'value': 'reel'},
    ),
  ];
  final descriptor = _descriptor(formats);

  test('effectiveFormats prefers account formats when present and non-empty', () {
    final accountFormats = [_format('text', media: _rules(kinds: const [], min: 0, max: 0))];
    final account = _account(formats: accountFormats);
    expect(effectiveFormats(account, descriptor), hasLength(1));
    expect(effectiveFormats(account, descriptor).single.id, FormatId.text);
    expect(effectiveFormats(_account(formats: const []), descriptor), descriptor.formats);
    expect(effectiveFormats(_account(), descriptor), descriptor.formats);
  });

  group('selectedFormat', () {
    test('is text without media', () {
      expect(selectedFormat(formats, const {}, const [])?.id, FormatId.text);
    });

    test('infers the first format whose media rules take the files', () {
      expect(
        selectedFormat(formats, const {}, const [MediaKind.image, MediaKind.image])?.id,
        const FormatIdKnown(FormatIdValue.image),
      );
      expect(selectedFormat(formats, const {}, const [MediaKind.video])?.id, const FormatIdKnown(FormatIdValue.video));
    });

    test('is none when no format takes the files', () {
      expect(selectedFormat(formats, const {}, const [MediaKind.video, MediaKind.video]), isNull);
      expect(selectedFormat(formats, const {}, const [MediaKind.image, MediaKind.video]), isNull);
    });

    test('uses the format an option selects, over inference', () {
      expect(selectedFormat(formats, const {'kind': 'reel'}, const [MediaKind.video])?.id.toJson(), 'reel');
      expect(selectedFormat(formats, const {'kind': 'other'}, const [MediaKind.video])?.id.toJson(), 'video');
    });

    test('falls back to a format whose min_count is zero without media', () {
      final noText = [_format('image', media: _rules(min: 0, max: 1))];
      expect(selectedFormat(noText, const {}, const [])?.id.toJson(), 'image');
      expect(selectedFormat([_format('image')], const {}, const []), isNull);
    });
  });
}
