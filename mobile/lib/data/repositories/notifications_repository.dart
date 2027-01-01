import 'package:dio/dio.dart';
import 'package:postit/api/notifications/notifications_client.dart';
import 'package:postit/api/notifications/models/mark_read_request.dart';
import 'package:postit/data/http/api_call.dart';
import 'package:postit/data/http/api_error.dart';
import 'package:postit/data/http/etag.dart';
import 'package:postit/data/notifications/notice.dart';

class NoticePage {
  const NoticePage({
    required this.items,
    required this.total,
    required this.page,
    required this.pageSize,
    this.moreError,
  });

  final List<Notice> items;
  final int total;
  final int page;
  final int pageSize;
  final Object? moreError;

  bool get hasMore => page * pageSize < total;

  NoticePage copyWith({List<Notice>? items, Object? moreError}) =>
      NoticePage(items: items ?? this.items, total: total, page: page, pageSize: pageSize, moreError: moreError);
}

/// Notifications for the signed-in user. The two reading routes are read as raw JSON through Dio,
/// because the generated payload union throws on delivery, reconnect, and comment payloads.
class NotificationsRepository {
  NotificationsRepository(Dio dio) : _dio = dio, _client = NotificationsClient(dio);

  final Dio _dio;
  final NotificationsClient _client;

  static int _intOf(Object? value, int fallback) =>
      value is int ? value : (value is num && value == value.toInt() ? value.toInt() : fallback);

  Future<NoticePage> list({int page = 1, int pageSize = 20}) async {
    final data = await apiCall(() async {
      final response = await _dio.get<Map<String, dynamic>>(
        '/api/v1/notifications',
        queryParameters: {'page': page, 'page_size': pageSize},
      );
      return response.data ?? const <String, dynamic>{};
    });
    final items = <Notice>[];
    final raw = data['data'];
    if (raw is List) {
      for (final item in raw) {
        if (item is! Map) continue;
        final notice = Notice.fromJson(Map<String, Object?>.from(item));
        if (notice != null) items.add(notice);
      }
    }
    return NoticePage(
      items: items,
      total: _intOf(data['total'], items.length),
      page: _intOf(data['page'], page),
      pageSize: _intOf(data['page_size'], pageSize),
    );
  }

  Future<Notice?> get(String id) async {
    try {
      final data = await apiCall(() async {
        final response = await _dio.get<Map<String, dynamic>>('/api/v1/notifications/$id');
        return response.data;
      });
      if (data == null) return null;
      return Notice.fromJson(Map<String, Object?>.from(data));
    } on ApiError catch (e) {
      if (e.status == 404 || e.code == 'not_found') return null;
      rethrow;
    }
  }

  /// The unread count with the response `ETag`; the background poll coalesces on the same tag.
  Future<WithEtag<int>> unreadState() => apiCall(() async {
    final response = await _dio.get<Object?>('/api/v1/notifications/unread-count');
    final data = response.data;
    final raw = data is Map ? data['count'] : null;
    final count = raw is int ? raw : (raw is num && raw == raw.toInt() ? raw.toInt() : null);
    if (count == null) throw const FormatException('Expected an unread count.');
    return WithEtag(count, readEtag(response));
  });

  Future<int> unreadCount() async => (await unreadState()).data;

  Future<void> markRead({List<String>? ids, bool all = false}) => apiCall(() async {
    await _client.markNotificationsRead(
      body: MarkReadRequest(ids: ids, all: all ? true : null),
    );
  });
}
