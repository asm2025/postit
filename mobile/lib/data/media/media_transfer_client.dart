import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:postit/api/exports.dart';
import 'package:postit/data/http/act_as.dart';
import 'package:postit/state/providers.dart';

/// Where a resumable upload stands, from a `HEAD` on the session.
class UploadStatus {
  const UploadStatus({required this.offset, this.length});
  final int offset;
  final int? length;
}

/// Hand-written streaming client for the bearer media routes. The generated `MediaClient`
/// cannot carry file bytes, stream progress, or read response headers, so every upload and
/// authenticated media byte goes through here instead. Every request is pinned to [ownerId]'s
/// workspace.
class MediaTransferClient {
  MediaTransferClient(this._dio, {required this.ownerId});

  final Dio _dio;
  final String? ownerId;

  Options _options({
    String? method,
    Map<String, Object?>? headers,
    String? contentType,
    ResponseType? responseType,
    Duration? receiveTimeout,
  }) => Options(
    method: method,
    headers: headers,
    contentType: contentType,
    responseType: responseType,
    receiveTimeout: receiveTimeout,
    extra: pinnedWorkspace(ownerId),
  );

  Future<UploadSessionDto> startSession({
    required String filename,
    required int size,
    required String idempotencyKey,
    CancelToken? cancelToken,
  }) async {
    final response = await _dio.post<Object?>(
      '/api/v1/media/uploads',
      data: {'filename': filename, 'size': size},
      options: _options(headers: {'Idempotency-Key': idempotencyKey}),
      cancelToken: cancelToken,
    );
    return UploadSessionDto.fromJson(Map<String, Object?>.from(response.data as Map));
  }

  Future<UploadStatus> status(String id, {CancelToken? cancelToken}) async {
    final response = await _dio.request<Object?>(
      '/api/v1/media/uploads/${Uri.encodeComponent(id)}',
      options: _options(method: 'HEAD'),
      cancelToken: cancelToken,
    );
    final offset = int.tryParse(response.headers.value('upload-offset')?.trim() ?? '');
    final length = int.tryParse(response.headers.value('upload-length')?.trim() ?? '');
    return UploadStatus(offset: offset ?? 0, length: length);
  }

  Future<UploadOffsetDto> appendChunk(
    String id, {
    required int offset,
    required int total,
    required Stream<List<int>> bytes,
    required int length,
    CancelToken? cancelToken,
    ProgressCallback? onSendProgress,
  }) async {
    final end = offset + length - 1;
    final response = await _dio.put<Object?>(
      '/api/v1/media/uploads/${Uri.encodeComponent(id)}',
      data: bytes,
      options: _options(
        contentType: 'application/octet-stream',
        headers: {'Content-Range': 'bytes $offset-$end/$total', 'Content-Length': '$length'},
      ),
      cancelToken: cancelToken,
      onSendProgress: onSendProgress,
    );
    return UploadOffsetDto.fromJson(Map<String, Object?>.from(response.data as Map));
  }

  Future<MediaDto> complete(String id, {CancelToken? cancelToken}) async {
    final response = await _dio.post<Object?>(
      '/api/v1/media/uploads/${Uri.encodeComponent(id)}/complete',
      options: _options(receiveTimeout: const Duration(minutes: 10)),
      cancelToken: cancelToken,
    );
    return MediaDto.fromJson(Map<String, Object?>.from(response.data as Map));
  }

  Future<Uint8List> fetchThumbnail(String id, {CancelToken? cancelToken}) async {
    final response = await _dio.get<List<int>>(
      '/api/v1/media/${Uri.encodeComponent(id)}/thumbnail',
      options: _options(responseType: ResponseType.bytes),
      cancelToken: cancelToken,
    );
    final data = response.data;
    if (data is Uint8List) return data;
    return Uint8List.fromList(data ?? const []);
  }

  Future<MediaDto> media(String id, {CancelToken? cancelToken}) async {
    final response = await _dio.get<Object?>(
      '/api/v1/media/${Uri.encodeComponent(id)}',
      options: _options(),
      cancelToken: cancelToken,
    );
    return MediaDto.fromJson(Map<String, Object?>.from(response.data as Map));
  }

  Future<void> delete(String id, {CancelToken? cancelToken}) async {
    await _dio.delete<Object?>(
      '/api/v1/media/${Uri.encodeComponent(id)}',
      options: _options(),
      cancelToken: cancelToken,
    );
  }
}

final mediaTransferProvider = Provider.family<MediaTransferClient, String?>(
  (ref, ownerId) => MediaTransferClient(ref.watch(apiDioProvider), ownerId: ownerId),
);
