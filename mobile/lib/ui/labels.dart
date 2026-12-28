import 'package:flutter/widgets.dart';
import 'package:postit/api/exports.dart';
import 'package:postit/l10n/gen/app_localizations.dart';

String statusLabel(BuildContext context, StatusDto s) {
  final l = AppLocalizations.of(context);
  return switch (s) {
    StatusDto.pending => l.user_status_pending,
    StatusDto.active => l.user_status_active,
    StatusDto.disabled => l.user_status_disabled,
    StatusDto.deleting => l.user_status_deleting,
    _ => l.user_status_unknown,
  };
}

String accountStatusLabel(BuildContext context, AccountStatusDto s) {
  final l = AppLocalizations.of(context);
  return switch (s) {
    AccountStatusDto.active => l.account_status_active,
    AccountStatusDto.needsReconnect => l.account_status_needs_reconnect,
    AccountStatusDto.revoked => l.account_status_revoked,
    AccountStatusDto.disconnected => l.account_status_disconnected,
    _ => l.account_status_unknown,
  };
}

String roleLabel(BuildContext context, RoleDto r) {
  final l = AppLocalizations.of(context);
  return r == RoleDto.admin ? l.role_admin : l.role_member;
}
