import 'package:dio/dio.dart';
import 'package:postit/api/exports.dart';
import 'package:postit/data/http/api_call.dart';
import 'package:postit/data/http/api_error.dart';
import 'package:postit/data/http/etag.dart';

/// AI calls may run up to the server's 125-second budget, past Dio's default 30-second timeout.
const aiRequestTimeout = Duration(seconds: 130);

class AiRepository {
  AiRepository(this._dio) : _api = AiClient(_dio);
  final Dio _dio;
  final AiClient _api;

  /// The preset catalog, or null when the server was built without AI (`404`).
  Future<List<AiPresetDto>?> listPresets() async {
    try {
      return await apiCall(() => _api.listAiPresets());
    } on ApiError catch (e) {
      if (e.status == 404) return null;
      rethrow;
    }
  }

  Future<List<AiProviderDto>> listProviders() => apiCall(() => _api.listAiProviders());

  Future<AiProviderDto> getProvider(String id) => apiCall(() => _api.getAiProvider(id: id));

  Future<AiProviderDto> createFromPreset({required String preset, String? apiKey, String? defaultModel}) =>
      apiCall(() async {
        final body = <String, Object?>{
          'preset': preset,
          if (apiKey != null && apiKey.isNotEmpty) 'api_key': apiKey,
          if (defaultModel != null && defaultModel.isNotEmpty) 'default_model': defaultModel,
        };
        final response = await _dio.post<Map<String, dynamic>>(
          '/api/v1/ai/providers',
          data: body,
          options: Options(contentType: Headers.jsonContentType),
        );
        return AiProviderDto.fromJson(response.data!);
      });

  Future<AiProviderDto> createFromOpencode(Map<String, Object?> opencode) => apiCall(() async {
    final response = await _dio.post<Map<String, dynamic>>(
      '/api/v1/ai/providers',
      data: {'opencode': opencode},
      options: Options(contentType: Headers.jsonContentType),
    );
    return AiProviderDto.fromJson(response.data!);
  });

  Future<AiProviderDto> updateProvider(
    String id, {
    String? name,
    String? apiKey,
    String? baseUrl,
    bool? makeDefault,
    PatchField<String> defaultModel = const PatchField<String>.keep(),
  }) => apiCall(() async {
    final body = <String, Object?>{
      'name': ?name,
      'api_key': ?apiKey,
      'base_url': ?baseUrl,
      'make_default': ?makeDefault,
    };
    writePatchField(body, 'default_model', defaultModel);
    final response = await _dio.patch<Map<String, dynamic>>(
      '/api/v1/ai/providers/${Uri.encodeComponent(id)}',
      data: body,
      options: Options(contentType: Headers.jsonContentType),
    );
    return AiProviderDto.fromJson(response.data!);
  });

  Future<void> deleteProvider(String id) => apiCall(() => _api.deleteAiProvider(id: id));

  Future<AiTestResultDto> testProvider(String id) => apiCall(
    () => _api.testAiProvider(
      id: id,
      options: Options(receiveTimeout: aiRequestTimeout),
    ),
  );

  Future<AiModelListDto> listModels(String id) => apiCall(
    () => _api.listAiModels(
      id: id,
      options: Options(receiveTimeout: aiRequestTimeout),
    ),
  );

  Future<PageAiGenerationDto> listGenerations({int page = 1, int pageSize = 20}) =>
      apiCall(() => _api.listAiGenerations(page: page, pageSize: pageSize));

  Future<GenerationDto> generate(GenerateRequestDto request) => apiCall(() async {
    final response = await _dio.post<Map<String, dynamic>>(
      '/api/v1/ai/generate',
      data: request.toJson(),
      options: Options(contentType: Headers.jsonContentType, receiveTimeout: aiRequestTimeout),
    );
    return GenerationDto.fromJson(response.data!);
  });
}

extension AiProviderView on AiProviderDto {
  String get id => switch (this) {
    AiOwnerProviderDto(:final id) => id,
    AiDelegateProviderDto(:final id) => id,
  };

  String get name => switch (this) {
    AiOwnerProviderDto(:final name) => name,
    AiDelegateProviderDto(:final name) => name,
  };

  String get preset => switch (this) {
    AiOwnerProviderDto(:final preset) => preset,
    AiDelegateProviderDto(:final preset) => preset,
  };

  bool get isDefault => switch (this) {
    AiOwnerProviderDto(:final isDefault) => isDefault,
    AiDelegateProviderDto(:final isDefault) => isDefault,
  };

  bool get listsModels => switch (this) {
    AiOwnerProviderDto(:final listsModels) => listsModels,
    AiDelegateProviderDto(:final listsModels) => listsModels,
  };

  String? get defaultModel => switch (this) {
    AiOwnerProviderDto(:final defaultModel) => defaultModel,
    AiDelegateProviderDto(:final defaultModel) => defaultModel,
  };

  List<AiModelDto> get models => switch (this) {
    AiOwnerProviderDto(:final models) => models,
    AiDelegateProviderDto(:final models) => models,
  };
}
