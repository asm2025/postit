import 'package:flutter/widgets.dart';
import 'package:postit/l10n/gen/app_localizations.dart';

/// The translated sentence for an OAuth callback's `code`, or the generic one for unknown/missing.
/// These codes are not [ErrorCode]s, so `messageFor` cannot translate them.
String oauthResultMessage(BuildContext context, String? code) {
  final l = AppLocalizations.of(context);
  return switch (code) {
    'access_denied' => l.oauth_result_access_denied,
    'provider_error' => l.oauth_result_provider_error,
    'exchange_failed' => l.oauth_result_exchange_failed,
    'scope_missing' => l.oauth_result_scope_missing,
    'discovery_failed' => l.oauth_result_discovery_failed,
    'no_accounts' => l.oauth_result_no_accounts,
    'platform_unavailable' => l.oauth_result_platform_unavailable,
    'state_invalid' => l.oauth_result_state_invalid,
    'account_connected_elsewhere' => l.oauth_result_account_connected_elsewhere,
    'fetch_failed' => l.oauth_result_fetch_failed,
    _ => l.oauth_result_unknown,
  };
}
