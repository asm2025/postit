// GENERATED CODE - DO NOT MODIFY BY HAND

part of 'validate_draft_response500.dart';

// **************************************************************************
// JsonSerializableGenerator
// **************************************************************************

ValidateDraftResponse500 _$ValidateDraftResponse500FromJson(
  Map<String, dynamic> json,
) {
  $checkKeys(
    json,
    requiredKeys: const ['code', 'status', 'title', 'type'],
    disallowNullValues: const ['code', 'status', 'title', 'type'],
  );
  return ValidateDraftResponse500(
    check: json['check'] == null
        ? null
        : ValidationDto.fromJson(json['check'] as Map<String, dynamic>),
    code: ValidateDraftResponse500._read_code(json['code']),
    detail: json['detail'] as String?,
    field: json['field'] as String?,
    message: json['message'] == null
        ? null
        : Message.fromJson(json['message'] as Map<String, dynamic>),
    missingScopes: (json['missing_scopes'] as List<dynamic>?)
        ?.map((e) => e as String)
        .toList(),
    requestId: json['request_id'] as String?,
    status: ValidateDraftResponse500._read_status(json['status']),
    title: json['title'] as String,
    type: json['type'] as String,
    violations: (json['violations'] as List<dynamic>?)
        ?.map(
          (e) => ValidateDraftResponse500ViolationsItem.fromJson(
            e as Map<String, dynamic>,
          ),
        )
        .toList(),
    additionalProperties:
        ValidateDraftResponse500._extras(json, 'additionalProperties') == null
        ? const {}
        : ValidateDraftResponse500._readExtras(
            ValidateDraftResponse500._extras(json, 'additionalProperties'),
          ),
  );
}

Map<String, dynamic> _$ValidateDraftResponse500ToJson(
  ValidateDraftResponse500 instance,
) => <String, dynamic>{
  'check': ?instance.check?.toJson(),
  'code': ?ValidateDraftResponse500._write_code(instance.code),
  'detail': ?instance.detail,
  'field': ?instance.field,
  'message': ?instance.message?.toJson(),
  'missing_scopes': ?instance.missingScopes,
  'request_id': ?instance.requestId,
  'status': ?ValidateDraftResponse500._write_status(instance.status),
  'title': instance.title,
  'type': instance.type,
  'violations': ?instance.violations?.map((e) => e.toJson()).toList(),
};
