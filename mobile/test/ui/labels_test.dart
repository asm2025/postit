import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:postit/api/exports.dart';
import 'package:postit/l10n/gen/app_localizations.dart';
import 'package:postit/ui/labels.dart';

Future<BuildContext> _pump(WidgetTester tester) async {
  late BuildContext captured;
  await tester.pumpWidget(
    MaterialApp(
      locale: const Locale('en'),
      supportedLocales: AppLocalizations.supportedLocales,
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      home: Builder(
        builder: (context) {
          captured = context;
          return const SizedBox();
        },
      ),
    ),
  );
  return captured;
}

void main() {
  testWidgets('an unknown user status gets its own label, not Deleting', (tester) async {
    final context = await _pump(tester);
    final l = AppLocalizations.of(context);
    expect(statusLabel(context, const StatusDtoUnknown('suspended')), l.user_status_unknown);
    expect(statusLabel(context, const StatusDtoUnknown('suspended')), isNot(l.user_status_deleting));
    expect(statusLabel(context, StatusDto.deleting), l.user_status_deleting);
  });

  testWidgets('account statuses have labels and an unknown one falls back', (tester) async {
    final context = await _pump(tester);
    final l = AppLocalizations.of(context);
    expect(accountStatusLabel(context, AccountStatusDto.active), l.account_status_active);
    expect(accountStatusLabel(context, AccountStatusDto.needsReconnect), l.account_status_needs_reconnect);
    expect(accountStatusLabel(context, AccountStatusDto.revoked), l.account_status_revoked);
    expect(accountStatusLabel(context, AccountStatusDto.disconnected), l.account_status_disconnected);
    expect(accountStatusLabel(context, const AccountStatusDtoUnknown('paused')), l.account_status_unknown);
  });
}
