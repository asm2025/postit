// GENERATED CODE - DO NOT MODIFY BY HAND

part of 'legal_pages_dto.dart';

// **************************************************************************
// JsonSerializableGenerator
// **************************************************************************

LegalPagesDto _$LegalPagesDtoFromJson(Map<String, dynamic> json) {
  $checkKeys(
    json,
    requiredKeys: const ['data_deletion', 'privacy', 'terms'],
    disallowNullValues: const ['data_deletion', 'privacy', 'terms'],
  );
  return LegalPagesDto(
    dataDeletion: json['data_deletion'] as bool,
    privacy: json['privacy'] as bool,
    terms: json['terms'] as bool,
    additionalProperties:
        LegalPagesDto._extras(json, 'additionalProperties') == null
        ? const {}
        : LegalPagesDto._readExtras(
            LegalPagesDto._extras(json, 'additionalProperties'),
          ),
  );
}

Map<String, dynamic> _$LegalPagesDtoToJson(LegalPagesDto instance) =>
    <String, dynamic>{
      'data_deletion': instance.dataDeletion,
      'privacy': instance.privacy,
      'terms': instance.terms,
    };
