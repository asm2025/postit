import 'package:postit/api/exports.dart';
import 'package:postit/data/http/api_error.dart';
import 'package:postit/data/repositories/media_repository.dart';

MediaDto fakeMedia(
  String id, {
  MediaKindDto kind = MediaKindDto.image,
  MediaStatusDto status = MediaStatusDto.ready,
  int bytes = 1000,
  bool animated = false,
  bool hasThumbnail = false,
  int? width,
  int? height,
  int? durationMs,
  String? filename,
  DateTime? createdAt,
}) => MediaDto.fromJson({
  'id': id,
  'kind': kind.toJson(),
  'status': status.toJson(),
  'bytes': bytes,
  'animated': animated,
  'has_thumbnail': hasThumbnail,
  'created_at': (createdAt ?? DateTime.utc(2026, 12, 1)).toIso8601String(),
  'original_filename': ?filename,
  'width': ?width,
  'height': ?height,
  'duration_ms': ?durationMs,
});

class FakeMediaRepository implements MediaRepository {
  FakeMediaRepository({List<MediaDto> items = const [], MediaUsageDto? usage})
    : items = [...items],
      usageDto = usage ?? const MediaUsageDto(quotaBytes: 0, usedBytes: 0);

  final List<MediaDto> items;
  MediaUsageDto usageDto;
  final Set<String> inUse = {};
  final calls = <String>[];
  Object? deleteError;

  @override
  Future<PageMediaDto> list({int page = 1, int pageSize = 20}) async {
    calls.add('list $page');
    final start = (page - 1) * pageSize;
    final slice = items.skip(start).take(pageSize).toList();
    return PageMediaDto(data: slice, page: page, pageSize: pageSize, total: items.length);
  }

  @override
  Future<MediaDto> get(String id) async {
    calls.add('get $id');
    for (final item in items) {
      if (item.id == id) return item;
    }
    throw const ApiError(404, 'not_found');
  }

  @override
  Future<MediaUsageDto> usage() async {
    calls.add('usage');
    return usageDto;
  }

  @override
  Future<void> delete(String id) async {
    calls.add('delete $id');
    if (deleteError case final error?) throw error;
    if (inUse.contains(id)) throw const ApiError(409, 'media_in_use');
    items.removeWhere((item) => item.id == id);
  }
}
