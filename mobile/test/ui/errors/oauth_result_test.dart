import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:postit/l10n/gen/app_localizations.dart';
import 'package:postit/ui/errors/oauth_result.dart';

Future<BuildContext> _context(WidgetTester tester) async {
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
  const codes = [
    'access_denied',
    'provider_error',
    'exchange_failed',
    'scope_missing',
    'discovery_failed',
    'no_accounts',
    'platform_unavailable',
    'state_invalid',
    'account_connected_elsewhere',
    'fetch_failed',
  ];

  testWidgets('every OAuth result code has its own text, and unknown codes use unknown', (tester) async {
    final context = await _context(tester);
    final l = AppLocalizations.of(context);
    final texts = <String>{};
    for (final code in codes) {
      final text = oauthResultMessage(context, code);
      expect(text.trim(), isNotEmpty, reason: code);
      expect(text, isNot(l.oauth_result_unknown), reason: code);
      texts.add(text);
    }
    expect(texts, hasLength(codes.length));

    expect(oauthResultMessage(context, null), l.oauth_result_unknown);
    expect(oauthResultMessage(context, 'something_new'), l.oauth_result_unknown);
    expect(oauthResultMessage(context, 'account_connected_elsewhere'), l.oauth_result_account_connected_elsewhere);
  });
}
