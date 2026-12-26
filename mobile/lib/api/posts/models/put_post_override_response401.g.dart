// GENERATED CODE - DO NOT MODIFY BY HAND

part of 'put_post_override_response401.dart';

// **************************************************************************
// JsonSerializableGenerator
// **************************************************************************

PutPostOverrideResponse401 _$PutPostOverrideResponse401FromJson(
  Map<String, dynamic> json,
) {
  $checkKeys(
    json,
    requiredKeys: const ['code', 'status', 'title', 'type'],
    disallowNullValues: const ['code', 'status', 'title', 'type'],
  );
  return PutPostOverrideResponse401(
    check: json['check'] == null
        ? null
        : ValidationDto.fromJson(json['check'] as Map<String, dynamic>),
    code: PutPostOverrideResponse401._read_code(json['code']),
    detail: json['detail'] as String?,
    field: json['field'] as String?,
    message: json['message'] == null
        ? null
        : Message.fromJson(json['message'] as Map<String, dynamic>),
    missingScopes: (json['missing_scopes'] as List<dynamic>?)
        ?.map((e) => e as String)
        .toList(),
    requestId: json['request_id'] as String?,
    status: PutPostOverrideResponse401._read_status(json['status']),
    title: json['title'] as String,
    type: json['type'] as String,
    violations: (json['violations'] as List<dynamic>?)
        ?.map(
          (e) => PutPostOverrideResponse401ViolationsItem.fromJson(
            e as Map<String, dynamic>,
          ),
        )
        .toList(),
    additionalProperties:
        PutPostOverrideResponse401._extras(json, 'additionalProperties') == null
        ? const {}
        : PutPostOverrideResponse401._readExtras(
            PutPostOverrideResponse401._extras(json, 'additionalProperties'),
          ),
  );
}

Map<String, dynamic> _$PutPostOverrideResponse401ToJson(
  PutPostOverrideResponse401 instance,
) => <String, dynamic>{
  'check': ?instance.check?.toJson(),
  'code': ?PutPostOverrideResponse401._write_code(instance.code),
  'detail': ?instance.detail,
  'field': ?instance.field,
  'message': ?instance.message?.toJson(),
  'missing_scopes': ?instance.missingScopes,
  'request_id': ?instance.requestId,
  'status': ?PutPostOverrideResponse401._write_status(instance.status),
  'title': instance.title,
  'type': instance.type,
  'violations': ?instance.violations?.map((e) => e.toJson()).toList(),
};
