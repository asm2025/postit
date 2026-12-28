import 'package:flutter/widgets.dart';
import 'package:postit/data/auth/not_signed_in.dart';
import 'package:postit/data/http/api_error.dart';
import 'package:postit/l10n/gen/app_localizations.dart';
import 'package:postit/ui/errors/violations.dart';
import 'package:postit/ui/i18n/agent_text.dart';

/// The user-facing message for an error, in the language on screen. An unknown code gets the
/// generic message: the server's `detail` is English for developers and is never shown.
String messageFor(BuildContext context, Object error) {
  final l = AppLocalizations.of(context);
  if (error is AuthUnavailable) return l.error_network;
  if (error is ApiError) {
    if (error.code == 'network') return l.error_network;
    return {
          'unauthenticated': l.error_unauthenticated,
          'account_pending': l.error_account_pending,
          'account_disabled': l.error_account_disabled,
          'forbidden': l.error_forbidden,
          'not_found': l.error_not_found,
          'validation_failed': l.error_validation_failed,
          'last_admin': l.error_last_admin,
          'user_deleting': l.error_user_deleting,
          'rate_limited': l.error_rate_limited,
          'version_conflict': l.error_version_conflict,
          'confirmation_required': l.error_confirmation_required,
          'acknowledgment_required': l.error_acknowledgment_required,
          'not_reschedulable': l.error_not_reschedulable,
          'not_retryable': l.error_not_retryable,
          'agreement_required': l.error_agreement_required,
          'smaller_copies_not_confirmed': l.error_smaller_copies_not_confirmed,
          'not_resolvable': l.error_not_resolvable,
          'post_locked': l.error_post_locked,
          'rotation_in_progress': l.error_rotation_in_progress,
          'precondition_required': l.error_precondition_required,
          'idempotency_key_reused': l.error_idempotency_key_reused,
          'idempotency_in_progress': l.error_idempotency_in_progress,
          'request_timeout': l.error_request_timeout,
          'payload_too_large': l.error_payload_too_large,
          'job_action_not_allowed': l.error_job_action_not_allowed,
          'owner_only': l.error_owner_only,
          'capability_required': l.error_capability_required,
          'delegation_invalid': l.error_delegation_invalid,
          'account_not_in_scope': l.error_account_not_in_scope,
          'delegation_exists': l.error_delegation_exists,
          'credentials_invalid': l.error_credentials_invalid,
          'platform_disabled': l.error_platform_disabled,
          'platform_unavailable': l.error_platform_unavailable,
          'capability_unsupported': l.error_capability_unsupported,
          'sending_method_exists': l.error_sending_method_exists,
          'import_not_waiting': l.error_import_not_waiting,
          'job_active': l.error_job_active,
          'media_in_use': l.error_media_in_use,
          'upload_offset_mismatch': l.error_upload_offset_mismatch,
          'storage_quota_exceeded': l.error_storage_quota_exceeded,
          'return_to_invalid': l.error_return_to_invalid,
          'push_disabled': l.error_push_disabled,
          'push_endpoint_invalid': l.error_push_endpoint_invalid,
          'contact_limit_exceeded': l.error_contact_limit_exceeded,
          'suppressed': l.error_suppressed,
          'suppression_not_removable': l.error_suppression_not_removable,
          'status_not_settable': l.error_status_not_settable,
          'consent_attestation_required': l.error_consent_attestation_required,
          'csv_invalid': l.error_csv_invalid,
          'csv_too_large': l.error_csv_too_large,
          'email_address_missing': l.error_email_address_missing,
          'live_publish_disabled': l.error_live_publish_disabled,
          'ai_provider_required': l.error_ai_provider_required,
          'ai_provider_failed': l.error_ai_provider_failed,
          'test_send_refused': l.error_test_send_refused,
          'unsupported_media_type': l.error_unsupported_media_type,
          'media_not_cleanable': l.error_media_not_cleanable,
          'video_uploads_unavailable': l.error_video_uploads_unavailable,
          'unavailable': l.error_unavailable,
          'internal': l.error_internal,
        }[error.code] ??
        l.error_generic;
  }
  return l.error_generic;
}

/// Per-field error texts for a form: `options.<field>` violations, and a `credentials_invalid`
/// field with the agent's own message (or a general refusal when it gave none).
Map<String, String> fieldErrors(BuildContext context, ApiError error) {
  final out = <String, String>{};
  if (error.code == 'validation_failed') {
    for (final violation in error.violations) {
      final path = violation.path;
      if (path == null || !path.startsWith('options.')) continue;
      final field = path.substring('options.'.length);
      if (field.isEmpty) continue;
      out.putIfAbsent(field, () => violationMessage(context, violation));
    }
  } else if (error.code == 'credentials_invalid') {
    final field = error.field;
    if (field != null && field.isNotEmpty) {
      final message = error.agentMessage;
      out[field] = message != null ? agentText(message) : AppLocalizations.of(context).field_value_not_accepted;
    }
  }
  return out;
}
