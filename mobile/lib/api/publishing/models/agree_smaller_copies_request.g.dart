// GENERATED CODE - DO NOT MODIFY BY HAND

part of 'agree_smaller_copies_request.dart';

// **************************************************************************
// JsonSerializableGenerator
// **************************************************************************

AgreeSmallerCopiesRequest _$AgreeSmallerCopiesRequestFromJson(
  Map<String, dynamic> json,
) {
  $checkKeys(
    json,
    allowedKeys: const ['confirm', 'media_ids'],
    disallowNullValues: const ['confirm', 'media_ids'],
  );
  return AgreeSmallerCopiesRequest(
    confirm: json['confirm'] as bool?,
    mediaIds: (json['media_ids'] as List<dynamic>?)
        ?.map((e) => e as String)
        .toList(),
  );
}

Map<String, dynamic> _$AgreeSmallerCopiesRequestToJson(
  AgreeSmallerCopiesRequest instance,
) => <String, dynamic>{
  'confirm': ?instance.confirm,
  'media_ids': ?instance.mediaIds,
};
