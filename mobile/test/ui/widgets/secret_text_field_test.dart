import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:postit/l10n/gen/app_localizations.dart';
import 'package:postit/ui/theme/app_theme.dart';
import 'package:postit/ui/widgets/secret_text_field.dart';

Future<void> _pump(
  WidgetTester tester,
  TextEditingController controller, {
  TextDirection direction = TextDirection.ltr,
  TextDirection? fieldDirection,
  VoidCallback? onChanged,
}) async {
  await tester.pumpWidget(
    MaterialApp(
      locale: const Locale('en'),
      supportedLocales: AppLocalizations.supportedLocales,
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      theme: buildTheme(Brightness.light),
      home: Directionality(
        textDirection: direction,
        child: Scaffold(
          body: Padding(
            padding: const EdgeInsets.all(16),
            child: SecretTextField(
              fieldKey: const ValueKey('secret-field'),
              toggleKey: const ValueKey('secret-toggle'),
              controller: controller,
              labelText: 'API key',
              helperText: 'Never shown again.',
              maxLength: 30,
              textDirection: fieldDirection,
              onChanged: onChanged == null ? null : (_) => onChanged(),
            ),
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('is masked, empty, and never helps the keyboard learn it', (tester) async {
    final controller = TextEditingController();
    addTearDown(controller.dispose);
    await _pump(tester, controller);
    final field = tester.widget<TextField>(
      find.descendant(of: find.byKey(const ValueKey('secret-field')), matching: find.byType(TextField)),
    );
    expect(field.obscureText, isTrue);
    expect(field.autocorrect, isFalse);
    expect(field.enableSuggestions, isFalse);
    expect(field.maxLength, 30);
    expect(controller.text, isEmpty);
    expect(find.text('API key'), findsOneWidget);
    expect(find.text('Never shown again.'), findsOneWidget);
    expect(find.byTooltip('Show'), findsOneWidget);
  });

  testWidgets('toggle shows and hides the secret and stays a 48px target', (tester) async {
    final controller = TextEditingController(text: 'secret-value');
    addTearDown(controller.dispose);
    await _pump(tester, controller);
    TextField field() => tester.widget<TextField>(
      find.descendant(of: find.byKey(const ValueKey('secret-field')), matching: find.byType(TextField)),
    );
    expect(field().obscureText, isTrue);
    final size = tester.getSize(find.byKey(const ValueKey('secret-toggle')));
    expect(size.width, greaterThanOrEqualTo(48));
    expect(size.height, greaterThanOrEqualTo(48));

    await tester.tap(find.byKey(const ValueKey('secret-toggle')));
    await tester.pump();
    expect(field().obscureText, isFalse);
    expect(field().autocorrect, isFalse);
    expect(field().enableSuggestions, isFalse);
    expect(find.byTooltip('Hide'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('secret-toggle')));
    await tester.pump();
    expect(field().obscureText, isTrue);
    expect(find.byTooltip('Show'), findsOneWidget);
  });

  testWidgets('rows report changes to the controller and callback', (tester) async {
    final controller = TextEditingController();
    addTearDown(controller.dispose);
    var changes = 0;
    await _pump(tester, controller, onChanged: () => changes++);
    await tester.enterText(
      find.descendant(of: find.byKey(const ValueKey('secret-field')), matching: find.byType(TextField)),
      'sk-123',
    );
    await tester.pump();
    expect(controller.text, 'sk-123');
    expect(changes, 1);
  });

  for (final direction in [TextDirection.ltr, TextDirection.rtl]) {
    testWidgets('renders in ${direction.name} and keeps an LTR field left to right', (tester) async {
      final controller = TextEditingController();
      addTearDown(controller.dispose);
      await _pump(tester, controller, direction: direction, fieldDirection: TextDirection.ltr);
      final field = tester.widget<TextField>(
        find.descendant(of: find.byKey(const ValueKey('secret-field')), matching: find.byType(TextField)),
      );
      expect(field.textDirection, TextDirection.ltr);
      expect(tester.takeException(), isNull);
    });
  }
}
