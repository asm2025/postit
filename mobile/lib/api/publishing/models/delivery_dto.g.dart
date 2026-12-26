// GENERATED CODE - DO NOT MODIFY BY HAND

part of 'delivery_dto.dart';

// **************************************************************************
// JsonSerializableGenerator
// **************************************************************************

DeliveryDto _$DeliveryDtoFromJson(Map<String, dynamic> json) {
  $checkKeys(
    json,
    requiredKeys: const [
      'account_id',
      'attempt_count',
      'id',
      'job_id',
      'operation',
      'post_id',
      'smaller_copies',
      'state',
      'tries',
    ],
    disallowNullValues: const [
      'account_id',
      'attempt_count',
      'id',
      'job_id',
      'operation',
      'post_id',
      'smaller_copies',
      'state',
      'tries',
    ],
  );
  return DeliveryDto(
    accountId: json['account_id'] as String,
    attemptCount: DeliveryDto._read_attemptCount(json['attempt_count']),
    createdBy: json['created_by'] as String?,
    direct: json['direct'] == null
        ? null
        : DirectCountsDto.fromJson(json['direct'] as Map<String, dynamic>),
    id: json['id'] as String,
    jobId: json['job_id'] as String,
    lastError: json['last_error'] == null
        ? null
        : LastErrorDto.fromJson(json['last_error'] as Map<String, dynamic>),
    lastTriedAt: DeliveryDto._read_lastTriedAt(json['last_tried_at']),
    nextAttemptAt: DeliveryDto._read_nextAttemptAt(json['next_attempt_at']),
    operation: DeliveryDto._read_operation(json['operation']),
    parkedReason: DeliveryDto._read_parkedReason(json['parked_reason']),
    postId: json['post_id'] as String,
    remoteId: json['remote_id'] as String?,
    remotePublishAt: DeliveryDto._read_remotePublishAt(
      json['remote_publish_at'],
    ),
    remoteUrl: json['remote_url'] as String?,
    resumesAt: DeliveryDto._read_resumesAt(json['resumes_at']),
    smallerCopies: (json['smaller_copies'] as List<dynamic>)
        .map((e) => PostNotice.fromJson(e as Map<String, dynamic>))
        .toList(),
    state: DeliveryDto._read_state(json['state']),
    tries: DeliveryDto._read_tries(json['tries']),
    additionalProperties:
        DeliveryDto._extras(json, 'additionalProperties') == null
        ? const {}
        : DeliveryDto._readExtras(
            DeliveryDto._extras(json, 'additionalProperties'),
          ),
  );
}

Map<String, dynamic> _$DeliveryDtoToJson(
  DeliveryDto instance,
) => <String, dynamic>{
  'account_id': instance.accountId,
  'attempt_count': ?DeliveryDto._write_attemptCount(instance.attemptCount),
  'created_by': ?instance.createdBy,
  'direct': ?instance.direct?.toJson(),
  'id': instance.id,
  'job_id': instance.jobId,
  'last_error': ?instance.lastError?.toJson(),
  'last_tried_at': ?DeliveryDto._write_lastTriedAt(instance.lastTriedAt),
  'next_attempt_at': ?DeliveryDto._write_nextAttemptAt(instance.nextAttemptAt),
  'operation': ?DeliveryDto._write_operation(instance.operation),
  'parked_reason': ?DeliveryDto._write_parkedReason(instance.parkedReason),
  'post_id': instance.postId,
  'remote_id': ?instance.remoteId,
  'remote_publish_at': ?DeliveryDto._write_remotePublishAt(
    instance.remotePublishAt,
  ),
  'remote_url': ?instance.remoteUrl,
  'resumes_at': ?DeliveryDto._write_resumesAt(instance.resumesAt),
  'smaller_copies': instance.smallerCopies.map((e) => e.toJson()).toList(),
  'state': ?DeliveryDto._write_state(instance.state),
  'tries': ?DeliveryDto._write_tries(instance.tries),
};
