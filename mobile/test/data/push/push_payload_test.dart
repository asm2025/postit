import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:postit/data/push/push_payload.dart';

Uint8List _bytes(Object? json) => Uint8List.fromList(utf8.encode(jsonEncode(json)));

Map<String, Object?> _valid() => {
  'id': '0195f7a0-0000-7000-8000-000000000001',
  'kind': 'delivery_failed',
  'title': 'Post failed',
  'body': 'Your post could not be published.',
  'tag': '0195f7a0-0000-7000-8000-000000000002',
};

void main() {
  group('PushMessagePayload', () {
    test('parses the backend PushPayload JSON', () {
      final payload = PushMessagePayload.tryParseBytes(_bytes(_valid()));

      expect(payload, isNotNull);
      expect(payload!.id, '0195f7a0-0000-7000-8000-000000000001');
      expect(payload.kind.toJson(), 'delivery_failed');
      expect(payload.title, 'Post failed');
      expect(payload.body, 'Your post could not be published.');
      expect(payload.tag, '0195f7a0-0000-7000-8000-000000000002');
    });

    test('parses every field of a different kind', () {
      final payload = PushMessagePayload.tryParseBytes(
        _bytes({
          'id': 'n1',
          'kind': 'user_pending',
          'title': 'New user waiting',
          'body': 'A new user needs approval.',
          'tag': 'n1',
        }),
      );
      expect(payload, isNotNull);
      expect(payload!.kind.toJson(), 'user_pending');
      expect(payload.tag, 'n1');
    });

    test('rejects malformed JSON and non-object values', () {
      expect(PushMessagePayload.tryParseBytes(Uint8List.fromList(utf8.encode('not json'))), isNull);
      expect(PushMessagePayload.tryParseBytes(Uint8List.fromList([0xff, 0xfe, 0xfd])), isNull);
      expect(PushMessagePayload.tryParseBytes(_bytes([1, 2, 3])), isNull);
      expect(PushMessagePayload.tryParseBytes(_bytes('a string')), isNull);
      expect(PushMessagePayload.tryParseBytes(Uint8List(0)), isNull);
    });

    test('rejects missing or malformed fields', () {
      for (final field in ['id', 'kind', 'title', 'body', 'tag']) {
        final json = _valid()..remove(field);
        expect(PushMessagePayload.tryParseBytes(_bytes(json)), isNull, reason: 'missing $field');
      }
      for (final field in ['id', 'kind', 'title', 'body', 'tag']) {
        final json = _valid()..[field] = 42;
        expect(PushMessagePayload.tryParseBytes(_bytes(json)), isNull, reason: '$field wrong type');
      }
      expect(PushMessagePayload.tryParseBytes(_bytes(_valid()..['id'] = '')), isNull);
      expect(PushMessagePayload.tryParseBytes(_bytes(_valid()..['tag'] = '')), isNull);
      expect(PushMessagePayload.tryParseBytes(_bytes(_valid()..['kind'] = '')), isNull);
      expect(PushMessagePayload.tryParseBytes(_bytes(_valid()..['title'] = '')), isNull);
      expect(PushMessagePayload.tryParseBytes(_bytes(_valid()..['body'] = '')), isNull);
    });
  });

  group('notificationIdForTag', () {
    test('same job tag gives the same 31-bit non-negative id', () {
      const tag = '0195f7a0-0000-7000-8000-000000000002';
      final first = notificationIdForTag(tag);
      final second = notificationIdForTag(tag);
      expect(first, second);
      expect(first, greaterThanOrEqualTo(0));
      expect(first, lessThanOrEqualTo(0x7fffffff));
    });

    test('different tags give distinct ids', () {
      final ids = {for (var i = 0; i < 50; i++) notificationIdForTag('tag-$i')};
      expect(ids, hasLength(50));
      for (final id in ids) {
        expect(id, greaterThanOrEqualTo(0));
        expect(id, lessThanOrEqualTo(0x7fffffff));
      }
    });
  });

  group('tap payloads', () {
    test('round-trips an OpenNotification target', () {
      const target = OpenNotification('notice-1');
      final encoded = encodeTapPayload(target);
      expect(decodeTapPayload(encoded), target);
    });

    test('round-trips an OpenAlerts target', () {
      const target = OpenAlerts();
      final encoded = encodeTapPayload(target);
      expect(decodeTapPayload(encoded), target);
    });

    test('decodes unknown or malformed payloads to null', () {
      expect(decodeTapPayload(null), isNull);
      expect(decodeTapPayload(''), isNull);
      expect(decodeTapPayload('garbage'), isNull);
      expect(decodeTapPayload('{"kind":"something-else"}'), isNull);
      expect(decodeTapPayload('{"kind":"notification"}'), isNull);
      expect(decodeTapPayload('{"kind":"notification","id":""}'), isNull);
      expect(decodeTapPayload('{"kind":"alerts","extra":1}'), isA<OpenAlerts>());
    });

    test('two OpenNotification targets with the same id are equal', () {
      expect(const OpenNotification('a'), const OpenNotification('a'));
      expect(const OpenNotification('a'), isNot(const OpenNotification('b')));
      expect(const OpenAlerts(), const OpenAlerts());
      expect(const OpenAlerts(), isNot(const OpenNotification('a')));
    });
  });
}
