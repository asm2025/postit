import 'package:dio/dio.dart';
import 'package:postit/api/exports.dart';
import 'package:postit/data/http/api_call.dart';
import 'package:postit/data/http/etag.dart';

/// A post with the raw JSON `patch` of each override, by account. The generated
/// `PostOverride.link` is a plain `String?`, so a removed link (`null`) and no link change
/// (absent) look the same in it; reading overrides from the DTO would lose the removal on
/// load and undo it on the next save.
class LoadedPost {
  const LoadedPost(this.post, this.overridePatches);
  final PostDto post;
  final Map<String, Map<String, Object?>> overridePatches;
}

Map<String, Map<String, Object?>> _overridePatches(Map<String, Object?> body) {
  final patches = <String, Map<String, Object?>>{};
  final raw = body['overrides'];
  if (raw is List) {
    for (final item in raw) {
      if (item is! Map) continue;
      final accountId = item['account_id'];
      final patch = item['patch'];
      if (accountId is String) {
        patches[accountId] = patch is Map ? Map<String, Object?>.from(patch) : <String, Object?>{};
      }
    }
  }
  return patches;
}

LoadedPost _loadedFrom(Response<Object?> response) {
  final data = response.data;
  final map = Map<String, Object?>.from(data as Map);
  return LoadedPost(PostDto.fromJson(map), _overridePatches(map));
}

/// Posts, their overrides, drafts, and validation. Raw JSON maps keep explicit `null` for a
/// cleared link or campaign, which the generated request models would drop.
class PostsRepository {
  PostsRepository(this._dio) : _api = PostsClient(_dio);
  final Dio _dio;
  final PostsClient _api;

  Future<PagePostSummaryDto> list({PostStatusDto? status, String? campaignId, int page = 1, int pageSize = 20}) =>
      apiCall(
        () =>
            _api.listPosts(status: status, campaignId: campaignId, kind: PostKind.post, page: page, pageSize: pageSize),
      );

  Future<WithEtag<LoadedPost>> get(String id) => apiCall(() async {
    final response = await _dio.get<Object?>('/api/v1/posts/${Uri.encodeComponent(id)}');
    return WithEtag(_loadedFrom(response), readEtag(response));
  });

  Future<WithEtag<LoadedPost>> create(Map<String, Object?> body) => apiCall(() async {
    final response = await _dio.post<Object?>(
      '/api/v1/posts',
      data: body,
      options: Options(contentType: Headers.jsonContentType),
    );
    return WithEtag(_loadedFrom(response), readEtag(response));
  });

  Future<WithEtag<LoadedPost>> patch(String id, Map<String, Object?> body, {required String etag}) => apiCall(() async {
    final response = await _dio.patch<Object?>(
      '/api/v1/posts/${Uri.encodeComponent(id)}',
      data: body,
      options: Options(contentType: Headers.jsonContentType, headers: {'If-Match': etag}),
    );
    return WithEtag(_loadedFrom(response), readEtag(response));
  });

  Future<WithEtag<LoadedPost>> putOverride(
    String id,
    String accountId, {
    required Map<String, Object?> patch,
    required Map<String, Object?> options,
    required String etag,
  }) => apiCall(() async {
    final response = await _dio.put<Object?>(
      '/api/v1/posts/${Uri.encodeComponent(id)}/overrides/${Uri.encodeComponent(accountId)}',
      data: {'patch': patch, 'options': options},
      options: Options(contentType: Headers.jsonContentType, headers: {'If-Match': etag}),
    );
    return WithEtag(_loadedFrom(response), readEtag(response));
  });

  Future<WithEtag<LoadedPost>> deleteOverride(String id, String accountId, {required String etag}) => apiCall(() async {
    final response = await _dio.delete<Object?>(
      '/api/v1/posts/${Uri.encodeComponent(id)}/overrides/${Uri.encodeComponent(accountId)}',
      options: Options(headers: {'If-Match': etag}),
    );
    return WithEtag(_loadedFrom(response), readEtag(response));
  });

  Future<void> delete(String id, {required String etag}) => apiCall(
    () =>
        _dio.delete<Object?>('/api/v1/posts/${Uri.encodeComponent(id)}', options: Options(headers: {'If-Match': etag})),
  );

  Future<ValidationDto> validateDraft(Map<String, Object?> body) => apiCall(() async {
    final response = await _dio.post<Object?>(
      '/api/v1/posts/validate',
      data: body,
      options: Options(contentType: Headers.jsonContentType),
    );
    return ValidationDto.fromJson(Map<String, Object?>.from(response.data as Map));
  });

  Future<ValidationDto> validatePost(String id, Map<String, Object?> body) => apiCall(() async {
    final response = await _dio.post<Object?>(
      '/api/v1/posts/${Uri.encodeComponent(id)}/validate',
      data: body,
      options: Options(contentType: Headers.jsonContentType),
    );
    return ValidationDto.fromJson(Map<String, Object?>.from(response.data as Map));
  });
}
