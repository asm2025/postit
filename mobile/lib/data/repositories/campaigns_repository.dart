import 'package:dio/dio.dart';
import 'package:postit/api/exports.dart';
import 'package:postit/data/http/api_call.dart';
import 'package:postit/data/http/etag.dart';

/// The active workspace's campaigns.
class CampaignsRepository {
  CampaignsRepository(Dio dio) : _dio = dio, _api = WorkspaceClient(dio);
  final Dio _dio;
  final WorkspaceClient _api;

  Future<PageCampaignDto> list({bool includeArchived = false, int page = 1, int pageSize = 20}) =>
      apiCall(() => _api.listCampaigns(includeArchived: includeArchived ? true : null, page: page, pageSize: pageSize));

  Future<CampaignDto> create({required String name, String? startsOn, String? endsOn, String? color}) => apiCall(
    () => _api.createCampaign(
      body: CreateCampaignRequest(name: name, startsOn: startsOn, endsOn: endsOn, color: color),
    ),
  );

  /// Sends only the fields that are set or cleared; `clear` sends an explicit JSON `null` so the
  /// server removes a date or color.
  Future<CampaignDto> patch(
    String id, {
    PatchField<String> name = const PatchField<String>.keep(),
    PatchField<String> startsOn = const PatchField<String>.keep(),
    PatchField<String> endsOn = const PatchField<String>.keep(),
    PatchField<String> color = const PatchField<String>.keep(),
    PatchField<bool> archived = const PatchField<bool>.keep(),
  }) => apiCall(() async {
    final body = <String, Object?>{};
    writePatchField(body, 'name', name);
    writePatchField(body, 'starts_on', startsOn);
    writePatchField(body, 'ends_on', endsOn);
    writePatchField(body, 'color', color);
    writePatchField(body, 'archived', archived);
    final response = await _dio.patch<Map<String, dynamic>>(
      '/api/v1/campaigns/${Uri.encodeComponent(id)}',
      data: body,
      options: Options(contentType: Headers.jsonContentType),
    );
    return CampaignDto.fromJson(response.data!);
  });

  Future<void> delete(String id) => apiCall(() => _api.deleteCampaign(id: id));
}
