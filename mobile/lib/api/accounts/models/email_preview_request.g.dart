// GENERATED CODE - DO NOT MODIFY BY HAND

part of 'email_preview_request.dart';

// **************************************************************************
// JsonSerializableGenerator
// **************************************************************************

EmailPreviewRequest _$EmailPreviewRequestFromJson(Map<String, dynamic> json) {
  $checkKeys(
    json,
    allowedKeys: const ['email', 'options'],
    requiredKeys: const ['email'],
    disallowNullValues: const ['email', 'options'],
  );
  return EmailPreviewRequest(
    email: EmailDocument.fromJson(json['email'] as Map<String, dynamic>),
    options: json['options'] == null
        ? null
        : EmailPreviewRequestOptions.fromJson(
            json['options'] as Map<String, dynamic>,
          ),
  );
}

Map<String, dynamic> _$EmailPreviewRequestToJson(
  EmailPreviewRequest instance,
) => <String, dynamic>{
  'email': instance.email.toJson(),
  'options': ?instance.options?.toJson(),
};
