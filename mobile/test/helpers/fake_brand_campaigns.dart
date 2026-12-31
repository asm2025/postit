import 'dart:async';

import 'package:postit/api/exports.dart';
import 'package:postit/data/http/etag.dart';
import 'package:postit/data/repositories/brand_profile_repository.dart';
import 'package:postit/data/repositories/campaigns_repository.dart';

BrandProfileDto fakeBrandProfile({
  String description = '',
  String audience = '',
  String offerings = '',
  List<String> avoidWords = const [],
  String? defaultLanguage,
  List<String> examples = const [],
  String? id,
  DateTime? updatedAt,
}) => BrandProfileDto.fromJson({
  'description': description,
  'audience': audience,
  'offerings': offerings,
  'avoid_words': avoidWords,
  'default_language': defaultLanguage,
  'examples': examples,
  'id': ?id,
  'updated_at': ?updatedAt?.toIso8601String(),
});

CampaignDto fakeCampaign(
  String id, {
  String name = 'Launch',
  bool archived = false,
  String? startsOn,
  String? endsOn,
  String? color,
}) => CampaignDto.fromJson({
  'id': id,
  'name': name,
  'archived': archived,
  'starts_on': ?startsOn,
  'ends_on': ?endsOn,
  'color': ?color,
  'created_at': '2026-12-01T10:00:00Z',
  'updated_at': '2026-12-01T10:00:00Z',
});

class FakeBrandProfileRepository implements BrandProfileRepository {
  FakeBrandProfileRepository([BrandProfileDto? profile]) : profile = profile ?? fakeBrandProfile();
  BrandProfileDto profile;
  Object? getError;
  Object? putError;
  final puts = <Map<String, Object?>>[];

  @override
  Future<BrandProfileDto> get() async {
    if (getError case final error?) throw error;
    return profile;
  }

  @override
  Future<BrandProfileDto> put({
    required String description,
    required String audience,
    required String offerings,
    required List<String> avoidWords,
    String? defaultLanguage,
    required List<String> examples,
  }) async {
    if (putError case final error?) throw error;
    final call = <String, Object?>{
      'description': description,
      'audience': audience,
      'offerings': offerings,
      'avoid_words': avoidWords,
      'default_language': defaultLanguage,
      'examples': examples,
    };
    puts.add(call);
    profile = BrandProfileDto.fromJson({...call, 'id': profile.id ?? 'b1', 'updated_at': '2026-12-29T00:00:00Z'});
    return profile;
  }
}

/// Records brand profile reads and writes, with optional gates to hold them open.
class CountedBrandProfileRepository extends FakeBrandProfileRepository {
  CountedBrandProfileRepository([super.profile]);

  int gets = 0;
  Completer<void>? getGate;
  Completer<void>? putGate;

  @override
  Future<BrandProfileDto> get() async {
    gets++;
    if (getGate case final gate?) await gate.future;
    return super.get();
  }

  @override
  Future<BrandProfileDto> put({
    required String description,
    required String audience,
    required String offerings,
    required List<String> avoidWords,
    String? defaultLanguage,
    required List<String> examples,
  }) async {
    if (putGate case final gate?) await gate.future;
    return super.put(
      description: description,
      audience: audience,
      offerings: offerings,
      avoidWords: avoidWords,
      defaultLanguage: defaultLanguage,
      examples: examples,
    );
  }
}

class FakeCampaignsRepository implements CampaignsRepository {
  FakeCampaignsRepository([List<CampaignDto>? campaigns]) : items = [...?campaigns];
  final List<CampaignDto> items;
  Object? listError;
  Object? createError;
  Object? patchError;
  Object? deleteError;
  final listCalls = <({bool includeArchived, int page})>[];
  final creates = <({String name, String? startsOn, String? endsOn, String? color})>[];
  final patches =
      <
        ({
          String id,
          PatchField<String> name,
          PatchField<String> startsOn,
          PatchField<String> endsOn,
          PatchField<String> color,
          PatchField<bool> archived,
        })
      >[];
  final deletes = <String>[];

  @override
  Future<PageCampaignDto> list({bool includeArchived = false, int page = 1, int pageSize = 20}) async {
    listCalls.add((includeArchived: includeArchived, page: page));
    if (listError case final error?) throw error;
    final visible = [
      for (final item in items)
        if (includeArchived || !item.archived) item,
    ];
    final start = (page - 1) * pageSize;
    final slice = visible.skip(start).take(pageSize).toList();
    return PageCampaignDto(data: slice, page: page, pageSize: pageSize, total: visible.length);
  }

  @override
  Future<CampaignDto> create({required String name, String? startsOn, String? endsOn, String? color}) async {
    creates.add((name: name, startsOn: startsOn, endsOn: endsOn, color: color));
    if (createError case final error?) throw error;
    final campaign = fakeCampaign('c${items.length + 1}', name: name, startsOn: startsOn, endsOn: endsOn, color: color);
    items.insert(0, campaign);
    return campaign;
  }

  @override
  Future<CampaignDto> patch(
    String id, {
    PatchField<String> name = const PatchField<String>.keep(),
    PatchField<String> startsOn = const PatchField<String>.keep(),
    PatchField<String> endsOn = const PatchField<String>.keep(),
    PatchField<String> color = const PatchField<String>.keep(),
    PatchField<bool> archived = const PatchField<bool>.keep(),
  }) async {
    patches.add((id: id, name: name, startsOn: startsOn, endsOn: endsOn, color: color, archived: archived));
    if (patchError case final error?) throw error;
    final index = items.indexWhere((item) => item.id == id);
    final map = {...items[index].toJson()};
    if (name is PatchFieldSet<String>) map['name'] = name.value;
    if (startsOn is PatchFieldSet<String>) {
      map['starts_on'] = startsOn.value;
    } else if (startsOn is PatchFieldClear<String>) {
      map['starts_on'] = null;
    }
    if (endsOn is PatchFieldSet<String>) {
      map['ends_on'] = endsOn.value;
    } else if (endsOn is PatchFieldClear<String>) {
      map['ends_on'] = null;
    }
    if (color is PatchFieldSet<String>) {
      map['color'] = color.value;
    } else if (color is PatchFieldClear<String>) {
      map['color'] = null;
    }
    if (archived is PatchFieldSet<bool>) map['archived'] = archived.value;
    final updated = CampaignDto.fromJson(map);
    items[index] = updated;
    return updated;
  }

  @override
  Future<void> delete(String id) async {
    deletes.add(id);
    if (deleteError case final error?) throw error;
    items.removeWhere((item) => item.id == id);
  }
}
