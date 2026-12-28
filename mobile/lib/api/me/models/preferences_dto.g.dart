// GENERATED CODE - DO NOT MODIFY BY HAND

part of 'preferences_dto.dart';

// **************************************************************************
// JsonSerializableGenerator
// **************************************************************************

PreferencesDto _$PreferencesDtoFromJson(Map<String, dynamic> json) {
  $checkKeys(
    json,
    requiredKeys: const [
      'checklist_dismissed',
      'comment_digest',
      'email_notifications',
      'locale',
      'store_ai_prompts',
      'switches',
    ],
    disallowNullValues: const [
      'checklist_dismissed',
      'comment_digest',
      'email_notifications',
      'locale',
      'store_ai_prompts',
      'switches',
    ],
  );
  return PreferencesDto(
    checklistDismissed: json['checklist_dismissed'] as bool,
    commentDigest: json['comment_digest'] as bool,
    emailNotifications: json['email_notifications'] as bool,
    locale: PreferencesDto._read_locale(json['locale']),
    setupCompletedAt: PreferencesDto._read_setupCompletedAt(
      json['setup_completed_at'],
    ),
    storeAiPrompts: json['store_ai_prompts'] as bool,
    switches: (json['switches'] as List<dynamic>)
        .map((e) => KindSwitchDto.fromJson(e as Map<String, dynamic>))
        .toList(),
    timezone: json['timezone'] as String?,
    weekStartsOn: PreferencesDto._read_weekStartsOn(json['week_starts_on']),
    workDays: PreferencesDto._read_workDays(json['work_days']),
    additionalProperties:
        PreferencesDto._extras(json, 'additionalProperties') == null
        ? const {}
        : PreferencesDto._readExtras(
            PreferencesDto._extras(json, 'additionalProperties'),
          ),
  );
}

Map<String, dynamic> _$PreferencesDtoToJson(
  PreferencesDto instance,
) => <String, dynamic>{
  'checklist_dismissed': instance.checklistDismissed,
  'comment_digest': instance.commentDigest,
  'email_notifications': instance.emailNotifications,
  'locale': ?PreferencesDto._write_locale(instance.locale),
  'setup_completed_at': ?PreferencesDto._write_setupCompletedAt(
    instance.setupCompletedAt,
  ),
  'store_ai_prompts': instance.storeAiPrompts,
  'switches': instance.switches.map((e) => e.toJson()).toList(),
  'timezone': ?instance.timezone,
  'week_starts_on': ?PreferencesDto._write_weekStartsOn(instance.weekStartsOn),
  'work_days': ?PreferencesDto._write_workDays(instance.workDays),
};
