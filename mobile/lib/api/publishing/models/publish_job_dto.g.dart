// GENERATED CODE - DO NOT MODIFY BY HAND

part of 'publish_job_dto.dart';

// **************************************************************************
// JsonSerializableGenerator
// **************************************************************************

PublishJobDto _$PublishJobDtoFromJson(Map<String, dynamic> json) {
  $checkKeys(
    json,
    requiredKeys: const [
      'account_ids',
      'created_at',
      'dry_run',
      'id',
      'native_schedule',
      'post_id',
      'post_version',
      'scheduled_at',
      'status',
      'text_head',
      'version',
      'deliveries',
    ],
    disallowNullValues: const [
      'account_ids',
      'created_at',
      'dry_run',
      'id',
      'native_schedule',
      'post_id',
      'post_version',
      'scheduled_at',
      'status',
      'text_head',
      'version',
      'deliveries',
    ],
  );
  return PublishJobDto(
    accountIds: (json['account_ids'] as List<dynamic>)
        .map((e) => e as String)
        .toList(),
    campaignId: json['campaign_id'] as String?,
    canceledAt: PublishJobDto._read_canceledAt(json['canceled_at']),
    createdAt: PublishJobDto._read_createdAt(json['created_at']),
    createdBy: json['created_by'] as String?,
    dryRun: json['dry_run'] as bool,
    id: json['id'] as String,
    nativeSchedule: json['native_schedule'] as bool,
    postId: json['post_id'] as String,
    postVersion: PublishJobDto._read_postVersion(json['post_version']),
    scheduledAt: PublishJobDto._read_scheduledAt(json['scheduled_at']),
    status: PublishJobDto._read_status(json['status']),
    textHead: json['text_head'] as String,
    version: PublishJobDto._read_version(json['version']),
    deliveries: (json['deliveries'] as List<dynamic>)
        .map((e) => DeliveryDto.fromJson(e as Map<String, dynamic>))
        .toList(),
    additionalProperties:
        PublishJobDto._extras(json, 'additionalProperties') == null
        ? const {}
        : PublishJobDto._readExtras(
            PublishJobDto._extras(json, 'additionalProperties'),
          ),
  );
}

Map<String, dynamic> _$PublishJobDtoToJson(PublishJobDto instance) =>
    <String, dynamic>{
      'account_ids': instance.accountIds,
      'campaign_id': ?instance.campaignId,
      'canceled_at': ?PublishJobDto._write_canceledAt(instance.canceledAt),
      'created_at': ?PublishJobDto._write_createdAt(instance.createdAt),
      'created_by': ?instance.createdBy,
      'dry_run': instance.dryRun,
      'id': instance.id,
      'native_schedule': instance.nativeSchedule,
      'post_id': instance.postId,
      'post_version': ?PublishJobDto._write_postVersion(instance.postVersion),
      'scheduled_at': ?PublishJobDto._write_scheduledAt(instance.scheduledAt),
      'status': ?PublishJobDto._write_status(instance.status),
      'text_head': instance.textHead,
      'version': ?PublishJobDto._write_version(instance.version),
      'deliveries': instance.deliveries.map((e) => e.toJson()).toList(),
    };
