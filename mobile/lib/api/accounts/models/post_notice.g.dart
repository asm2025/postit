// GENERATED CODE - DO NOT MODIFY BY HAND

part of 'post_notice.dart';

// **************************************************************************
// JsonSerializableGenerator
// **************************************************************************

PostNotice _$PostNoticeFromJson(Map<String, dynamic> json) {
  $checkKeys(
    json,
    requiredKeys: const ['code'],
    disallowNullValues: const ['code', 'params'],
  );
  return PostNotice(
    code: PostNotice._read_code(json['code']),
    params: json['params'] == null
        ? null
        : PostNoticeParams.fromJson(json['params'] as Map<String, dynamic>),
    path: json['path'] as String?,
    additionalProperties:
        PostNotice._extras(json, 'additionalProperties') == null
        ? const {}
        : PostNotice._readExtras(
            PostNotice._extras(json, 'additionalProperties'),
          ),
  );
}

Map<String, dynamic> _$PostNoticeToJson(PostNotice instance) =>
    <String, dynamic>{
      'code': ?PostNotice._write_code(instance.code),
      'params': ?instance.params?.toJson(),
      'path': ?instance.path,
    };
