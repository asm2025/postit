// GENERATED CODE - DO NOT MODIFY BY HAND

part of 'admin_set_publishing_settings_response503.dart';

// **************************************************************************
// JsonSerializableGenerator
// **************************************************************************

AdminSetPublishingSettingsResponse503
_$AdminSetPublishingSettingsResponse503FromJson(Map<String, dynamic> json) {
  $checkKeys(
    json,
    requiredKeys: const ['code', 'status', 'title', 'type'],
    disallowNullValues: const ['code', 'status', 'title', 'type'],
  );
  return AdminSetPublishingSettingsResponse503(
    check: json['check'] == null
        ? null
        : ValidationDto.fromJson(json['check'] as Map<String, dynamic>),
    code: AdminSetPublishingSettingsResponse503._read_code(json['code']),
    detail: json['detail'] as String?,
    field: json['field'] as String?,
    message: json['message'] == null
        ? null
        : Message.fromJson(json['message'] as Map<String, dynamic>),
    missingScopes: (json['missing_scopes'] as List<dynamic>?)
        ?.map((e) => e as String)
        .toList(),
    requestId: json['request_id'] as String?,
    status: AdminSetPublishingSettingsResponse503._read_status(json['status']),
    title: json['title'] as String,
    type: json['type'] as String,
    violations: (json['violations'] as List<dynamic>?)
        ?.map(
          (e) => AdminSetPublishingSettingsResponse503ViolationsItem.fromJson(
            e as Map<String, dynamic>,
          ),
        )
        .toList(),
    additionalProperties:
        AdminSetPublishingSettingsResponse503._extras(
              json,
              'additionalProperties',
            ) ==
            null
        ? const {}
        : AdminSetPublishingSettingsResponse503._readExtras(
            AdminSetPublishingSettingsResponse503._extras(
              json,
              'additionalProperties',
            ),
          ),
  );
}

Map<String, dynamic> _$AdminSetPublishingSettingsResponse503ToJson(
  AdminSetPublishingSettingsResponse503 instance,
) => <String, dynamic>{
  'check': ?instance.check?.toJson(),
  'code': ?AdminSetPublishingSettingsResponse503._write_code(instance.code),
  'detail': ?instance.detail,
  'field': ?instance.field,
  'message': ?instance.message?.toJson(),
  'missing_scopes': ?instance.missingScopes,
  'request_id': ?instance.requestId,
  'status': ?AdminSetPublishingSettingsResponse503._write_status(
    instance.status,
  ),
  'title': instance.title,
  'type': instance.type,
  'violations': ?instance.violations?.map((e) => e.toJson()).toList(),
};
