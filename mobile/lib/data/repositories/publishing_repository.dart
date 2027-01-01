import 'package:dio/dio.dart';
import 'package:postit/api/exports.dart';
import 'package:postit/data/http/api_call.dart';
import 'package:postit/data/http/etag.dart';

Map<String, Object?> _map(Object? data) => Map<String, Object?>.from(data as Map);

/// Jobs, deliveries, and the publish call. Raw JSON maps keep `If-Match` and omit fields the
/// generated request models cannot leave out.
class PublishingRepository {
  PublishingRepository(this._dio) : _api = PublishingClient(_dio);
  final Dio _dio;
  final PublishingClient _api;

  Future<PagePublishJobSummaryDto> listJobs({
    JobPhaseDto? phase,
    JobStatus? status,
    String? campaignId,
    String? postId,
    bool? dryRun,
    DateTime? from,
    DateTime? to,
    int page = 1,
    int pageSize = 20,
  }) => apiCall(
    () => _api.listPublishJobs(
      phase: phase,
      status: status,
      campaignId: campaignId,
      postId: postId,
      dryRun: dryRun,
      from: from?.toUtc().toIso8601String(),
      to: to?.toUtc().toIso8601String(),
      page: page,
      pageSize: pageSize,
    ),
  );

  /// The calendar's jobs in `[from, to)`. Raw JSON is read item by item so an
  /// entry of another kind (which may lack fields `CalendarItemDto` requires) is
  /// skipped before decoding; a malformed job still throws.
  Future<List<CalendarItemDto>> getCalendar({required DateTime from, required DateTime to}) => apiCall(() async {
    final response = await _dio.get<Object?>(
      '/api/v1/calendar',
      queryParameters: {'from': from.toUtc().toIso8601String(), 'to': to.toUtc().toIso8601String()},
    );
    final data = _map(response.data);
    final raw = data['items'];
    if (raw is! List) throw const FormatException('calendar response has no items list');
    final items = <CalendarItemDto>[];
    for (final entry in raw) {
      if (entry is! Map) continue;
      final map = Map<String, Object?>.from(entry);
      if (map['kind'] != 'job') continue;
      items.add(CalendarItemDto.fromJson(map));
    }
    items.sort((a, b) {
      final byTime = a.scheduledAt.compareTo(b.scheduledAt);
      return byTime != 0 ? byTime : a.jobId.compareTo(b.jobId);
    });
    return items;
  });

  Future<WithEtag<PublishJobDto>> getJob(String id) => apiCall(() async {
    final response = await _dio.get<Object?>('/api/v1/publish-jobs/${Uri.encodeComponent(id)}');
    return WithEtag(PublishJobDto.fromJson(_map(response.data)), readEtag(response));
  });

  Future<PublishJobDto> publish(
    String postId, {
    required List<String> targets,
    ScheduleInput? at,
    bool nativeSchedule = false,
    bool dryRun = false,
    bool confirm = false,
    List<SmallerCopyDto> smallerCopies = const [],
    required String etag,
  }) => apiCall(() async {
    final body = <String, Object?>{'targets': targets, 'native_schedule': nativeSchedule, 'dry_run': dryRun};
    if (at != null) body['at'] = at.toJson();
    if (!dryRun) {
      if (confirm) body['confirm'] = true;
      if (smallerCopies.isNotEmpty) {
        body['smaller_copies'] = [for (final copy in smallerCopies) copy.toJson()];
      }
    }
    final response = await _dio.post<Object?>(
      '/api/v1/posts/${Uri.encodeComponent(postId)}/publish',
      data: body,
      options: Options(contentType: Headers.jsonContentType, headers: {'If-Match': etag}),
    );
    return PublishJobDto.fromJson(_map(response.data));
  });

  Future<RescheduleOutcomeDto> reschedule(String jobId, {required ScheduleInput at, required String etag}) =>
      apiCall(() async {
        final response = await _dio.patch<Object?>(
          '/api/v1/publish-jobs/${Uri.encodeComponent(jobId)}',
          data: {'at': at.toJson()},
          options: Options(contentType: Headers.jsonContentType, headers: {'If-Match': etag}),
        );
        return RescheduleOutcomeDto.fromJson(_map(response.data));
      });

  Future<CancelReportDto> cancelJob(String jobId) => apiCall(() async {
    final response = await _dio.post<Object?>('/api/v1/publish-jobs/${Uri.encodeComponent(jobId)}/cancel');
    return CancelReportDto.fromJson(_map(response.data));
  });

  Future<CancelReportDto> cancelDelivery(String deliveryId) => apiCall(() async {
    final response = await _dio.post<Object?>('/api/v1/deliveries/${Uri.encodeComponent(deliveryId)}/cancel');
    return CancelReportDto.fromJson(_map(response.data));
  });

  Future<DeliveryDto> retryDelivery(
    String deliveryId, {
    required bool confirm,
    bool acknowledgeOutcomeUnknown = false,
  }) => apiCall(() async {
    final response = await _dio.post<Object?>(
      '/api/v1/deliveries/${Uri.encodeComponent(deliveryId)}/retry',
      data: {'confirm': confirm, 'acknowledge_outcome_unknown': acknowledgeOutcomeUnknown},
      options: Options(contentType: Headers.jsonContentType),
    );
    return DeliveryDto.fromJson(_map(response.data));
  });

  Future<DeliveryDto> resolveDelivery(String deliveryId, ResolvedOutcome outcome) => apiCall(() async {
    final response = await _dio.post<Object?>(
      '/api/v1/deliveries/${Uri.encodeComponent(deliveryId)}/resolve',
      data: {'outcome': outcome.toJson()},
      options: Options(contentType: Headers.jsonContentType),
    );
    return DeliveryDto.fromJson(_map(response.data));
  });

  Future<DeliveryDto> agreeSmallerCopies(String deliveryId, {required bool confirm, required List<String> mediaIds}) =>
      apiCall(() async {
        final response = await _dio.post<Object?>(
          '/api/v1/deliveries/${Uri.encodeComponent(deliveryId)}/agree-smaller-copies',
          data: {'confirm': confirm, 'media_ids': mediaIds},
          options: Options(contentType: Headers.jsonContentType),
        );
        return DeliveryDto.fromJson(_map(response.data));
      });
}
