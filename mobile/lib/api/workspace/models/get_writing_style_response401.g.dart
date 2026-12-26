// GENERATED CODE - DO NOT MODIFY BY HAND

part of 'get_writing_style_response401.dart';

// **************************************************************************
// JsonSerializableGenerator
// **************************************************************************

GetWritingStyleResponse401 _$GetWritingStyleResponse401FromJson(
  Map<String, dynamic> json,
) {
  $checkKeys(
    json,
    requiredKeys: const ['code', 'status', 'title', 'type'],
    disallowNullValues: const ['code', 'status', 'title', 'type'],
  );
  return GetWritingStyleResponse401(
    check: json['check'] == null
        ? null
        : ValidationDto.fromJson(json['check'] as Map<String, dynamic>),
    code: GetWritingStyleResponse401._read_code(json['code']),
    detail: json['detail'] as String?,
    field: json['field'] as String?,
    message: json['message'] == null
        ? null
        : Message.fromJson(json['message'] as Map<String, dynamic>),
    missingScopes: (json['missing_scopes'] as List<dynamic>?)
        ?.map((e) => e as String)
        .toList(),
    requestId: json['request_id'] as String?,
    status: GetWritingStyleResponse401._read_status(json['status']),
    title: json['title'] as String,
    type: json['type'] as String,
    violations: (json['violations'] as List<dynamic>?)
        ?.map(
          (e) => GetWritingStyleResponse401ViolationsItem.fromJson(
            e as Map<String, dynamic>,
          ),
        )
        .toList(),
    additionalProperties:
        GetWritingStyleResponse401._extras(json, 'additionalProperties') == null
        ? const {}
        : GetWritingStyleResponse401._readExtras(
            GetWritingStyleResponse401._extras(json, 'additionalProperties'),
          ),
  );
}

Map<String, dynamic> _$GetWritingStyleResponse401ToJson(
  GetWritingStyleResponse401 instance,
) => <String, dynamic>{
  'check': ?instance.check?.toJson(),
  'code': ?GetWritingStyleResponse401._write_code(instance.code),
  'detail': ?instance.detail,
  'field': ?instance.field,
  'message': ?instance.message?.toJson(),
  'missing_scopes': ?instance.missingScopes,
  'request_id': ?instance.requestId,
  'status': ?GetWritingStyleResponse401._write_status(instance.status),
  'title': instance.title,
  'type': instance.type,
  'violations': ?instance.violations?.map((e) => e.toJson()).toList(),
};
