// GENERATED CODE - DO NOT MODIFY BY HAND

part of 'email_preview_dto.dart';

// **************************************************************************
// JsonSerializableGenerator
// **************************************************************************

EmailPreviewDto _$EmailPreviewDtoFromJson(Map<String, dynamic> json) {
  $checkKeys(
    json,
    requiredKeys: const ['html', 'subject', 'text', 'violations'],
    disallowNullValues: const ['html', 'subject', 'text', 'violations'],
  );
  return EmailPreviewDto(
    html: json['html'] as String,
    preheader: json['preheader'] as String?,
    subject: json['subject'] as String,
    text: json['text'] as String,
    violations: (json['violations'] as List<dynamic>)
        .map((e) => Violation.fromJson(e as Map<String, dynamic>))
        .toList(),
    additionalProperties:
        EmailPreviewDto._extras(json, 'additionalProperties') == null
        ? const {}
        : EmailPreviewDto._readExtras(
            EmailPreviewDto._extras(json, 'additionalProperties'),
          ),
  );
}

Map<String, dynamic> _$EmailPreviewDtoToJson(EmailPreviewDto instance) =>
    <String, dynamic>{
      'html': instance.html,
      'preheader': ?instance.preheader,
      'subject': instance.subject,
      'text': instance.text,
      'violations': instance.violations.map((e) => e.toJson()).toList(),
    };
