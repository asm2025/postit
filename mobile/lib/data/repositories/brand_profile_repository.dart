import 'package:dio/dio.dart';
import 'package:postit/api/exports.dart';
import 'package:postit/data/http/api_call.dart';

/// The active workspace's brand profile, written by the owner for the drafter.
class BrandProfileRepository {
  BrandProfileRepository(Dio dio) : _dio = dio, _api = WorkspaceClient(dio);
  final Dio _dio;
  final WorkspaceClient _api;

  Future<BrandProfileDto> get() => apiCall(_api.getBrandProfile);

  /// Replaces the profile. Sends `default_language` explicitly so clearing it reaches the server.
  Future<BrandProfileDto> put({
    required String description,
    required String audience,
    required String offerings,
    required List<String> avoidWords,
    String? defaultLanguage,
    required List<String> examples,
  }) => apiCall(() async {
    final response = await _dio.put<Map<String, dynamic>>(
      '/api/v1/brand-profile',
      data: {
        'description': description,
        'audience': audience,
        'offerings': offerings,
        'avoid_words': avoidWords,
        'default_language': defaultLanguage,
        'examples': examples,
      },
      options: Options(contentType: Headers.jsonContentType),
    );
    return BrandProfileDto.fromJson(response.data!);
  });
}
