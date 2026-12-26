// GENERATED CODE - DO NOT MODIFY BY HAND

part of 'agree_smaller_copies_response500.dart';

// **************************************************************************
// JsonSerializableGenerator
// **************************************************************************

AgreeSmallerCopiesResponse500 _$AgreeSmallerCopiesResponse500FromJson(
  Map<String, dynamic> json,
) {
  $checkKeys(
    json,
    requiredKeys: const ['code', 'status', 'title', 'type'],
    disallowNullValues: const ['code', 'status', 'title', 'type'],
  );
  return AgreeSmallerCopiesResponse500(
    check: json['check'] == null
        ? null
        : ValidationDto.fromJson(json['check'] as Map<String, dynamic>),
    code: AgreeSmallerCopiesResponse500._read_code(json['code']),
    detail: json['detail'] as String?,
    field: json['field'] as String?,
    message: json['message'] == null
        ? null
        : Message.fromJson(json['message'] as Map<String, dynamic>),
    missingScopes: (json['missing_scopes'] as List<dynamic>?)
        ?.map((e) => e as String)
        .toList(),
    requestId: json['request_id'] as String?,
    status: AgreeSmallerCopiesResponse500._read_status(json['status']),
    title: json['title'] as String,
    type: json['type'] as String,
    violations: (json['violations'] as List<dynamic>?)
        ?.map(
          (e) => AgreeSmallerCopiesResponse500ViolationsItem.fromJson(
            e as Map<String, dynamic>,
          ),
        )
        .toList(),
    additionalProperties:
        AgreeSmallerCopiesResponse500._extras(json, 'additionalProperties') ==
            null
        ? const {}
        : AgreeSmallerCopiesResponse500._readExtras(
            AgreeSmallerCopiesResponse500._extras(json, 'additionalProperties'),
          ),
  );
}

Map<String, dynamic> _$AgreeSmallerCopiesResponse500ToJson(
  AgreeSmallerCopiesResponse500 instance,
) => <String, dynamic>{
  'check': ?instance.check?.toJson(),
  'code': ?AgreeSmallerCopiesResponse500._write_code(instance.code),
  'detail': ?instance.detail,
  'field': ?instance.field,
  'message': ?instance.message?.toJson(),
  'missing_scopes': ?instance.missingScopes,
  'request_id': ?instance.requestId,
  'status': ?AgreeSmallerCopiesResponse500._write_status(instance.status),
  'title': instance.title,
  'type': instance.type,
  'violations': ?instance.violations?.map((e) => e.toJson()).toList(),
};
