import 'package:material_ui/material_ui.dart';
import 'package:postit/api/exports.dart';
import 'package:postit/l10n/gen/app_localizations.dart';

/// Who made a job: the caller, a person the page can name, or someone with access it cannot.
String createdByLabel(
  BuildContext context,
  String? createdBy, {
  required String? meId,
  required String? ownerId,
  required String? ownerName,
  required List<DelegationDto> granted,
}) {
  final l = AppLocalizations.of(context);
  if (createdBy == null || createdBy.isEmpty) return l.queue_job_someone;
  if (createdBy == meId) return l.queue_job_you;
  if (createdBy == ownerId && ownerName != null && ownerName.isNotEmpty) return ownerName;
  for (final delegation in granted) {
    if (delegation.delegate.id == createdBy) return delegation.delegate.displayName;
  }
  return l.queue_job_someone;
}
