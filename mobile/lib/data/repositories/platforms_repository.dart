import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:postit/api/exports.dart';
import 'package:postit/data/http/api_call.dart';
import 'package:postit/data/http/api_error.dart';

/// The deployment's platforms catalog and their icons.
class PlatformsRepository {
  PlatformsRepository(Dio dio) : _client = PlatformsClient(dio);

  final PlatformsClient _client;
  final Map<String, Uint8List?> _icons = {};

  Future<List<AgentDescriptor>> list() => apiCall(_client.listPlatforms);

  /// The platform's PNG icon, cached in memory for the app's lifetime; null when it has none. A
  /// failed load is null too, but is not cached, so the next ask tries again.
  Future<Uint8List?> icon(String id) async {
    if (_icons.containsKey(id)) return _icons[id];
    try {
      final bytes = await apiCall(() => _client.getPlatformIcon(id: id));
      final png = Uint8List.fromList(bytes);
      _icons[id] = png;
      return png;
    } on Object catch (e) {
      if (e is ApiError && e.status == 404) _icons[id] = null;
      return null;
    }
  }
}
