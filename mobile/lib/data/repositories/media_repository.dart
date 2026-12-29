import 'package:dio/dio.dart';
import 'package:postit/api/exports.dart';
import 'package:postit/data/http/api_call.dart';

/// The active workspace's media library.
class MediaRepository {
  MediaRepository(Dio dio) : _api = MediaClient(dio);
  final MediaClient _api;

  Future<PageMediaDto> list({int page = 1, int pageSize = 20}) =>
      apiCall(() => _api.listMedia(page: page, pageSize: pageSize));

  Future<MediaDto> get(String id) => apiCall(() => _api.getMedia(id: id));

  Future<MediaUsageDto> usage() => apiCall(_api.mediaUsage);

  Future<void> delete(String id) => apiCall(() => _api.deleteMedia(id: id));
}
