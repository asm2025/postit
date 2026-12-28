import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:postit/l10n/gen/app_localizations.dart';
import 'package:postit/state/workspace.dart';
import 'package:postit/ui/theme/app_theme.dart';
import 'package:postit/ui/widgets/workspace_banner.dart';
import 'package:postit/ui/widgets/workspace_switcher.dart';

import '../../helpers/fake_workspaces.dart';

void main() {
  final workspaces = [
    ownWorkspace(),
    delegatedWorkspace('a1', name: 'Ada', level: 'edit', allAccounts: false, accountIds: ['acc1']),
  ];

  Widget wrap(Widget child, {required TextDirection direction}) => ProviderScope(
    overrides: [workspacesProvider.overrideWith((ref) async => workspaces)],
    child: MaterialApp(
      locale: const Locale('en'),
      supportedLocales: AppLocalizations.supportedLocales,
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      theme: buildTheme(Brightness.light),
      home: Directionality(
        textDirection: direction,
        child: Scaffold(body: child),
      ),
    ),
  );

  for (final direction in [TextDirection.ltr, TextDirection.rtl]) {
    testWidgets('WorkspaceSwitcher shows and switches workspaces in ${direction.name}', (tester) async {
      await tester.pumpWidget(wrap(const WorkspaceSwitcher(), direction: direction));
      await tester.pumpAndSettle();
      expect(Directionality.of(tester.element(find.byType(WorkspaceSwitcher))), direction);
      expect(find.text('Workspace'), findsOneWidget);
      expect(find.text('My workspace'), findsOneWidget);

      await tester.tap(find.byType(DropdownButton<String>));
      await tester.pumpAndSettle();
      expect(find.text("Ada's workspace · Can edit · 1 account"), findsOneWidget);
      await tester.tap(find.text("Ada's workspace · Can edit · 1 account"));
      await tester.pumpAndSettle();

      final container = ProviderScope.containerOf(tester.element(find.byType(WorkspaceSwitcher)));
      expect(container.read(activeWorkspaceOwnerIdProvider), 'a1');
      expect(find.textContaining("Ada's workspace"), findsOneWidget);
    });

    testWidgets('WorkspaceSwitcher hides when only the own workspace exists in ${direction.name}', (tester) async {
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            workspacesProvider.overrideWith((ref) async => [ownWorkspace()]),
          ],
          child: MaterialApp(
            locale: const Locale('en'),
            supportedLocales: AppLocalizations.supportedLocales,
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            home: Directionality(
              textDirection: direction,
              child: const Scaffold(body: WorkspaceSwitcher()),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byType(DropdownButton<String>), findsNothing);
    });

    testWidgets('WorkspaceBanner shows the delegated workspace and return button in ${direction.name}', (tester) async {
      await tester.pumpWidget(wrap(const WorkspaceBanner(), direction: direction));
      await tester.pumpAndSettle();
      final element = tester.element(find.byType(WorkspaceBanner));
      final container = ProviderScope.containerOf(element);
      container.read(activeWorkspaceOwnerIdProvider.notifier).switchTo('a1');
      await tester.pumpAndSettle();
      expect(Directionality.of(tester.element(find.byType(WorkspaceBanner))), direction);
      expect(find.text("You are working in Ada's workspace (Can edit)"), findsOneWidget);
      expect(find.text('Return to my workspace'), findsOneWidget);

      await tester.tap(find.text('Return to my workspace'));
      await tester.pumpAndSettle();
      expect(container.read(activeWorkspaceOwnerIdProvider), isNull);
      expect(find.textContaining("You are working in Ada's workspace"), findsNothing);

      container.read(workspaceNoticeProvider.notifier).show();
      await tester.pumpAndSettle();
      expect(find.text('Your access to that workspace ended. You are back in your own workspace.'), findsOneWidget);
      await tester.tap(find.text('Dismiss'));
      await tester.pumpAndSettle();
      expect(container.read(workspaceNoticeProvider), isFalse);
      expect(find.text('Your access to that workspace ended. You are back in your own workspace.'), findsNothing);
    });
  }
}
