// GENERATED CODE - DO NOT MODIFY BY HAND

part of 'smaller_copy_dto.dart';

// **************************************************************************
// JsonSerializableGenerator
// **************************************************************************

SmallerCopyDto _$SmallerCopyDtoFromJson(Map<String, dynamic> json) {
  $checkKeys(
    json,
    allowedKeys: const ['account_id', 'media_id'],
    requiredKeys: const ['account_id', 'media_id'],
    disallowNullValues: const ['account_id', 'media_id'],
  );
  return SmallerCopyDto(
    accountId: json['account_id'] as String,
    mediaId: json['media_id'] as String,
  );
}

Map<String, dynamic> _$SmallerCopyDtoToJson(SmallerCopyDto instance) =>
    <String, dynamic>{
      'account_id': instance.accountId,
      'media_id': instance.mediaId,
    };
