import 'package:dio/dio.dart';
import 'package:postit/api/exports.dart';
import 'package:postit/data/http/api_call.dart';

class MeRepository {
  // ignore: prefer_initializing_formals
  MeRepository(this._api, {Dio? dio}) : _dio = dio;
  final MeClient _api;
  final Dio? _dio;

  Future<MeDto> get() => apiCall(_api.getMe);

  Future<PreferencesDto> getPreferences() => apiCall(_api.getPreferences);

  /// Saves any subset of the caller's preferences. Null fields are left out of the body.
  Future<PreferencesDto> updatePreferences(UpdatePreferences body) => apiCall(() => _api.putPreferences(body: body));

  /// Saves the interface language ([locale] is an API tag, such as `en-US`).
  Future<PreferencesDto> putPreferences(String locale) =>
      updatePreferences(UpdatePreferences(locale: LocaleDto.fromJson(locale)));

  /// Sends a raw preferences map, so `week_starts_on` and `work_days` can be present with `null`
  /// to return to automatic (the generated DTO leaves null fields out).
  Future<PreferencesDto> updateCalendarWeek(Map<String, Object?> body) async {
    final dio = _dio;
    if (dio == null) throw StateError('MeRepository.updateCalendarWeek needs a Dio');
    return apiCall(() async {
      final response = await dio.put<Map<String, dynamic>>(
        '/api/v1/me/preferences',
        data: body,
        options: Options(contentType: Headers.jsonContentType),
      );
      return PreferencesDto.fromJson(response.data!);
    });
  }

  /// Deletes the caller's account; [displayName] must repeat the current display name.
  Future<void> delete(String displayName) =>
      apiCall(() => _api.deleteMe(body: DeleteMeRequest(displayName: displayName)));
}
