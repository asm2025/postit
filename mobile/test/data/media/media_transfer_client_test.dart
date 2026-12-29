import 'dart:async';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:postit/data/http/act_as.dart';
import 'package:postit/data/http/dio_factory.dart';
import 'package:postit/data/media/media_transfer_client.dart';

import '../../helpers/scripted_adapter.dart';

void main() {
  late Future<ResponseBody> Function(RequestOptions) respond;
  late ScriptedAdapter adapter;
  late Dio dio;

  setUp(() {
    respond = (_) async => ScriptedAdapter.json(200, {});
    adapter = ScriptedAdapter((o) => respond(o));
    dio = createDio(Uri.parse('https://api.test'))..httpClientAdapter = adapter;
  });

  test('startSession posts multipart-free JSON with Idempotency-Key', () async {
    respond = (_) async => ScriptedAdapter.json(201, {
      'id': 'up-1',
      'chunk_max': 1024,
      'offset': 0,
      'size': 4096,
      'expires_at': '2026-12-28T12:00:00Z',
    });
    final client = MediaTransferClient(dio, ownerId: null);

    final session = await client.startSession(filename: 'a.png', size: 4096, idempotencyKey: 'key-1');

    expect(session.id, 'up-1');
    expect(session.chunkMax, 1024);
    expect(session.expiresAt, DateTime.utc(2026, 12, 28, 12));
    final sent = adapter.requests.single;
    expect(sent.method, 'POST');
    expect(sent.uri.path, '/api/v1/media/uploads');
    expect(sent.headers['Idempotency-Key'], 'key-1');
    expect(sent.data, {'filename': 'a.png', 'size': 4096});
  });

  test('status parses Upload-Offset and Upload-Length headers', () async {
    respond = (_) async => ResponseBody.fromString(
      '',
      200,
      headers: {
        'upload-offset': ['512'],
        'upload-length': ['4096'],
      },
    );
    final client = MediaTransferClient(dio, ownerId: null);

    final status = await client.status('up-1');

    expect(status.offset, 512);
    expect(status.length, 4096);
    final sent = adapter.requests.single;
    expect(sent.method, 'HEAD');
    expect(sent.uri.path, '/api/v1/media/uploads/up-1');
  });

  test('status tolerates a missing Upload-Length', () async {
    respond = (_) async => ResponseBody.fromString(
      '',
      200,
      headers: {
        'upload-offset': ['0'],
      },
    );
    final status = await MediaTransferClient(dio, ownerId: null).status('up-1');
    expect(status.offset, 0);
    expect(status.length, isNull);
  });

  test('appendChunk streams raw bytes with inclusive Content-Range and exact Content-Length', () async {
    respond = (_) async => ScriptedAdapter.json(200, {'offset': 8});
    final client = MediaTransferClient(dio, ownerId: null);
    final stream = Stream<List<int>>.fromIterable([
      [1, 2, 3],
      [4, 5, 6, 7, 8],
    ]);

    final result = await client.appendChunk('up-1', offset: 4, total: 20, bytes: stream, length: 5);

    expect(result.offset, 8);
    final sent = adapter.requests.single;
    expect(sent.method, 'PUT');
    expect(sent.uri.path, '/api/v1/media/uploads/up-1');
    expect(sent.contentType, contains('application/octet-stream'));
    expect(sent.headers['Content-Range'], 'bytes 4-8/20');
    expect(sent.headers['Content-Length'], '5');
    // The body is handed to dio as a stream, never buffered.
    expect(sent.data, isA<Stream<List<int>>>());
    final bytes = <int>[];
    await for (final chunk in sent.data as Stream<List<int>>) {
      bytes.addAll(chunk);
    }
    expect(bytes, [1, 2, 3, 4, 5, 6, 7, 8]);
  });

  test('complete sets a ten minute receive timeout', () async {
    respond = (_) async => ScriptedAdapter.json(201, mediaJson('m-1', 'ready'));
    final client = MediaTransferClient(dio, ownerId: null);

    final media = await client.complete('up-1');

    expect(media.id, 'm-1');
    final sent = adapter.requests.single;
    expect(sent.method, 'POST');
    expect(sent.uri.path, '/api/v1/media/uploads/up-1/complete');
    expect(sent.receiveTimeout, const Duration(minutes: 10));
  });

  test('fetchThumbnail returns raw bytes', () async {
    respond = (_) async => ResponseBody.fromBytes(
      [0xFF, 0xD8, 0xFF, 0xE0],
      200,
      headers: {
        Headers.contentTypeHeader: ['image/jpeg'],
      },
    );

    final bytes = await MediaTransferClient(dio, ownerId: null).fetchThumbnail('m-1');

    expect(bytes, Uint8List.fromList([0xFF, 0xD8, 0xFF, 0xE0]));
    final sent = adapter.requests.single;
    expect(sent.method, 'GET');
    expect(sent.uri.path, '/api/v1/media/m-1/thumbnail');
    expect(sent.responseType, ResponseType.bytes);
  });

  test('media fetches one asset and delete removes it', () async {
    respond = (options) async {
      if (options.method == 'DELETE') return ResponseBody.fromString('', 204);
      return ScriptedAdapter.json(200, mediaJson('m-2', 'processing'));
    };
    final client = MediaTransferClient(dio, ownerId: null);

    final media = await client.media('m-2');
    expect(media.id, 'm-2');
    expect(adapter.requests.last.uri.path, '/api/v1/media/m-2');

    await client.delete('m-2');
    expect(adapter.requests.last.method, 'DELETE');
    expect(adapter.requests.last.uri.path, '/api/v1/media/m-2');
  });

  test('every request of a client built for workspace A carries A as act-as while B is active', () async {
    respond = (options) async {
      if (options.method == 'HEAD') {
        return ResponseBody.fromString(
          '',
          200,
          headers: {
            'upload-offset': ['0'],
            'upload-length': ['4'],
          },
        );
      }
      if (options.method == 'GET' && options.path.endsWith('/thumbnail')) {
        return ResponseBody.fromBytes([1], 200);
      }
      if (options.method == 'GET') return ScriptedAdapter.json(200, mediaJson('m-1', 'ready'));
      if (options.method == 'DELETE') return ResponseBody.fromString('', 204);
      if (options.path.endsWith('/complete')) return ScriptedAdapter.json(201, mediaJson('m-1', 'ready'));
      if (options.uri.path.endsWith('/media/uploads/up-1')) {
        return ScriptedAdapter.json(200, {'offset': 4});
      }
      return ScriptedAdapter.json(201, {'id': 'up-1', 'chunk_max': 4, 'offset': 0, 'size': 4});
    };
    var owner = 'B';
    dio.interceptors.add(ActAsInterceptor(owner: () => owner, onDelegationInvalid: () {}));
    final client = MediaTransferClient(dio, ownerId: 'A');

    await client.startSession(filename: 'a.png', size: 4, idempotencyKey: 'k');
    await client.status('up-1');
    await client.appendChunk('up-1', offset: 0, total: 4, bytes: Stream.value([1, 2, 3, 4]), length: 4);
    await client.complete('up-1');
    await client.fetchThumbnail('m-1');
    await client.media('m-1');
    await client.delete('m-1');

    expect(adapter.requests, hasLength(7));
    expect(adapter.requests.map((r) => r.headers['X-Postit-Act-As']), everyElement('A'));

    // A client for the own workspace never sends the header, even while B is active.
    final own = MediaTransferClient(dio, ownerId: null);
    await own.media('m-1');
    expect(adapter.requests.last.headers.containsKey('X-Postit-Act-As'), isFalse);
    owner = 'C';
    await own.media('m-1');
    expect(adapter.requests.last.headers.containsKey('X-Postit-Act-As'), isFalse);
  });
}

Map<String, Object?> mediaJson(String id, String status) => {
  'id': id,
  'kind': 'image',
  'status': status,
  'bytes': 10,
  'animated': false,
  'has_thumbnail': true,
  'created_at': '2026-12-28T10:00:00Z',
};
