// GENERATED CODE - DO NOT MODIFY BY HAND

part of 'publish_request.dart';

// **************************************************************************
// JsonSerializableGenerator
// **************************************************************************

PublishRequest _$PublishRequestFromJson(Map<String, dynamic> json) {
  $checkKeys(
    json,
    allowedKeys: const [
      'at',
      'confirm',
      'dry_run',
      'native_schedule',
      'smaller_copies',
      'targets',
    ],
    requiredKeys: const ['targets'],
    disallowNullValues: const [
      'confirm',
      'dry_run',
      'native_schedule',
      'smaller_copies',
      'targets',
    ],
  );
  return PublishRequest(
    at: !json.containsKey('at') ? null : PublishRequest._read_at(json['at']),
    confirm: json['confirm'] as bool?,
    dryRun: json['dry_run'] as bool?,
    nativeSchedule: json['native_schedule'] as bool?,
    smallerCopies: (json['smaller_copies'] as List<dynamic>?)
        ?.map((e) => SmallerCopyDto.fromJson(e as Map<String, dynamic>))
        .toList(),
    targets: (json['targets'] as List<dynamic>)
        .map((e) => e as String)
        .toList(),
  );
}

Map<String, dynamic> _$PublishRequestToJson(
  PublishRequest instance,
) => <String, dynamic>{
  if (instance.at case final $value?) 'at': PublishRequest._write_at($value),
  'confirm': ?instance.confirm,
  'dry_run': ?instance.dryRun,
  'native_schedule': ?instance.nativeSchedule,
  'smaller_copies': ?instance.smallerCopies?.map((e) => e.toJson()).toList(),
  'targets': instance.targets,
};
