// GENERATED CODE - DO NOT MODIFY BY HAND

part of 'update_preferences.dart';

// **************************************************************************
// JsonSerializableGenerator
// **************************************************************************

UpdatePreferences _$UpdatePreferencesFromJson(Map<String, dynamic> json) {
  $checkKeys(
    json,
    allowedKeys: const [
      'checklist_dismissed',
      'comment_digest',
      'device_timezone',
      'email_notifications',
      'locale',
      'setup_completed',
      'store_ai_prompts',
      'switches',
      'timezone',
      'week_starts_on',
      'work_days',
    ],
  );
  return UpdatePreferences(
    checklistDismissed: json['checklist_dismissed'] as bool?,
    commentDigest: json['comment_digest'] as bool?,
    deviceTimezone: json['device_timezone'] as String?,
    emailNotifications: json['email_notifications'] as bool?,
    locale: UpdatePreferences._read_locale(json['locale']),
    setupCompleted: json['setup_completed'] as bool?,
    storeAiPrompts: json['store_ai_prompts'] as bool?,
    switches: (json['switches'] as List<dynamic>?)
        ?.map((e) => KindSwitchUpdate.fromJson(e as Map<String, dynamic>))
        .toList(),
    timezone: json['timezone'] as String?,
    weekStartsOn: UpdatePreferences._read_weekStartsOn(json['week_starts_on']),
    workDays: UpdatePreferences._read_workDays(json['work_days']),
  );
}

Map<String, dynamic> _$UpdatePreferencesToJson(UpdatePreferences instance) =>
    <String, dynamic>{
      'checklist_dismissed': ?instance.checklistDismissed,
      'comment_digest': ?instance.commentDigest,
      'device_timezone': ?instance.deviceTimezone,
      'email_notifications': ?instance.emailNotifications,
      'locale': ?UpdatePreferences._write_locale(instance.locale),
      'setup_completed': ?instance.setupCompleted,
      'store_ai_prompts': ?instance.storeAiPrompts,
      'switches': ?instance.switches?.map((e) => e.toJson()).toList(),
      'timezone': ?instance.timezone,
      'week_starts_on': ?UpdatePreferences._write_weekStartsOn(
        instance.weekStartsOn,
      ),
      'work_days': ?UpdatePreferences._write_workDays(instance.workDays),
    };
