import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:postit/data/http/etag.dart';

void main() {
  final req = RequestOptions(path: '/api/v1/posts/x');

  group('readEtag', () {
    test('reads the opaque ETag header', () {
      final response = Response<Object?>(
        requestOptions: req,
        statusCode: 200,
        headers: Headers.fromMap({
          'etag': ['"v3-a1b2c3"'],
        }),
      );
      expect(readEtag(response), '"v3-a1b2c3"');
    });

    test('keeps weak tag text exactly as sent', () {
      final response = Response<Object?>(
        requestOptions: req,
        headers: Headers.fromMap({
          'etag': ['W/"v1-deadbeef"'],
        }),
      );
      expect(readEtag(response), 'W/"v1-deadbeef"');
    });

    test('is null when the header is absent or empty', () {
      expect(readEtag(Response<Object?>(requestOptions: req)), isNull);
      expect(
        readEtag(
          Response<Object?>(
            requestOptions: req,
            headers: Headers.fromMap({
              'etag': [''],
            }),
          ),
        ),
        isNull,
      );
    });
  });

  group('PatchField', () {
    test('keep omits the key', () {
      final map = <String, Object?>{};
      writePatchField(map, 'name', const PatchField<String>.keep());
      expect(map.containsKey('name'), isFalse);
    });

    test('clear writes an explicit null', () {
      final map = <String, Object?>{};
      writePatchField(map, 'ends_on', const PatchField<String>.clear());
      expect(map.containsKey('ends_on'), isTrue);
      expect(map['ends_on'], isNull);
    });

    test('set writes the value, encoded when an encoder is given', () {
      final plain = <String, Object?>{};
      writePatchField(plain, 'name', const PatchField<String>.set('Spring'));
      expect(plain['name'], 'Spring');

      final encoded = <String, Object?>{};
      writePatchField(
        encoded,
        'starts_on',
        PatchField<DateTime>.set(DateTime.utc(2026, 1, 2)),
        (dt) => dt.toIso8601String(),
      );
      expect(encoded['starts_on'], '2026-01-02T00:00:00.000Z');
    });
  });
}
