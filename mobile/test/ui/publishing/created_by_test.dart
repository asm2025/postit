import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:postit/api/exports.dart';
import 'package:postit/l10n/gen/app_localizations.dart';
import 'package:postit/ui/publishing/created_by.dart';

DelegationDto _delegation(String delegateId, String name) => DelegationDto.fromJson({
  'id': 'd1',
  'owner': {'id': 'owner1', 'display_name': 'Olive Owner', 'status': 'active'},
  'delegate': {'id': delegateId, 'display_name': name, 'status': 'active'},
  'level': 'edit',
  'all_accounts': true,
  'account_ids': <String>[],
  'created_at': '2026-11-01T10:00:00Z',
  'updated_at': '2026-11-01T10:00:00Z',
});

void main() {
  testWidgets('names the caller, owner, delegate, or someone with access', (tester) async {
    late BuildContext context;
    await tester.pumpWidget(
      MaterialApp(
        locale: const Locale('en'),
        supportedLocales: AppLocalizations.supportedLocales,
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        home: Builder(
          builder: (ctx) {
            context = ctx;
            return const SizedBox();
          },
        ),
      ),
    );
    final granted = [_delegation('u3', 'Dana Delegate')];
    String label(String? id) =>
        createdByLabel(context, id, meId: 'u1', ownerId: 'u2', ownerName: 'Olive Owner', granted: granted);
    expect(label('u1'), 'You');
    expect(label('u2'), 'Olive Owner');
    expect(label('u3'), 'Dana Delegate');
    expect(label('u9'), 'Someone with access');
    expect(label(null), 'Someone with access');
  });
}
