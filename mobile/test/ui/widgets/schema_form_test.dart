import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:postit/l10n/gen/app_localizations.dart';
import 'package:postit/state/user_preferences.dart';
import 'package:postit/ui/theme/app_theme.dart';
import 'package:postit/ui/widgets/schema_parser.dart';
import 'package:postit/ui/widgets/schema_form.dart';

Map<String, Object?> _msg(String key, String en) => {'key': key, 'en': en};

final _schema = <String, Object?>{
  'type': 'object',
  'required': ['name', 'count'],
  'properties': {
    'name': {
      'type': 'string',
      'x-postit-label': _msg('name.label', 'Name'),
      'x-postit-help': _msg('name.help', 'Help name'),
      'minLength': 2,
      'maxLength': 20,
    },
    'bio': {'type': 'string', 'x-postit-multiline': true, 'maxLength': 100, 'x-postit-label': _msg('bio.label', 'Bio')},
    'choice': {
      'type': 'string',
      'enum': ['red', 'blue'],
      'x-postit-enum-labels': [_msg('red', 'Red'), _msg('blue', 'Blue')],
      'x-postit-label': _msg('choice.label', 'Choice'),
    },
    'enabled': {'type': 'boolean', 'x-postit-label': _msg('enabled.label', 'Enabled')},
    'consent': {
      'type': 'boolean',
      'x-postit-label': _msg('consent.label', 'Consent'),
      'x-postit-consent-text': _msg('consent.text', 'I agree to the terms'),
    },
    'count': {
      'type': 'integer',
      'minimum': 1,
      'maximum': 5,
      'x-postit-label': _msg('count.label', 'Count'),
      'default': 2,
    },
    'when': {
      'type': 'string',
      'format': 'date-time',
      'x-postit-label': _msg('when.label', 'When'),
      'default': '2026-12-01T10:30:00Z',
    },
    'token': {
      'type': 'string',
      'x-postit-secret': true,
      'x-postit-label': _msg('token.label', 'Token'),
      'default': 'secret-default',
    },
    'dependent': {
      'type': 'string',
      'x-postit-label': _msg('dependent.label', 'Dependent'),
      'x-postit-depends-on': {'field': 'enabled', 'equals': true},
    },
  },
};

String _inputText(WidgetTester tester, String name) => tester
    .widget<EditableText>(
      find.descendant(of: find.byKey(ValueKey('schema-input-$name')), matching: find.byType(EditableText)),
    )
    .controller
    .text;

void main() {
  final fields = parseSchema(_schema);

  for (final direction in [TextDirection.ltr, TextDirection.rtl]) {
    testWidgets('renders every schema widget, help, and errors in ${direction.name}', (tester) async {
      var values = initialValues(fields);
      await tester.pumpWidget(
        ProviderScope(
          overrides: [zoneProvider.overrideWithValue('Asia/Riyadh')],
          child: MaterialApp(
            locale: const Locale('en'),
            supportedLocales: AppLocalizations.supportedLocales,
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            theme: buildTheme(Brightness.light),
            home: Directionality(
              textDirection: direction,
              child: Scaffold(
                body: SingleChildScrollView(
                  child: StatefulBuilder(
                    builder: (context, setState) => SchemaForm(
                      fields: fields,
                      values: values,
                      errors: const {'name': 'Name is required'},
                      onChanged: (next) => setState(() => values = next),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(Directionality.of(tester.element(find.byType(SchemaForm))), direction);

      for (final name in ['name', 'bio', 'choice', 'enabled', 'consent', 'count', 'when', 'token']) {
        expect(find.byKey(ValueKey('schema-field-$name')), findsOneWidget, reason: name);
      }
      expect(find.text('Name *'), findsOneWidget);
      expect(find.text('Help name'), findsOneWidget);
      expect(find.text('I agree to the terms'), findsOneWidget);
      expect(find.text('Name is required'), findsOneWidget);
      expect(find.byKey(const ValueKey('schema-field-dependent')), findsNothing);

      expect(_inputText(tester, 'count'), '2');
      expect(_inputText(tester, 'when'), '2026-12-01 13:30');
      expect(_inputText(tester, 'token'), '');

      final bioInput = tester.widget<TextField>(
        find.descendant(of: find.byKey(const ValueKey('schema-input-bio')), matching: find.byType(TextField)),
      );
      expect(bioInput.maxLines, greaterThan(1));

      final secretField = find.descendant(
        of: find.byKey(const ValueKey('schema-input-token')),
        matching: find.byType(TextField),
      );
      expect(tester.widget<TextField>(secretField).obscureText, isTrue);
      await tester.ensureVisible(find.byKey(const ValueKey('schema-secret-toggle-token')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('schema-secret-toggle-token')));
      await tester.pump();
      expect(tester.widget<TextField>(secretField).obscureText, isFalse);
      expect(find.text('secret-default'), findsNothing);

      await tester.ensureVisible(find.byKey(const ValueKey('schema-input-enabled')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('schema-input-enabled')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('schema-field-dependent')), findsOneWidget);
      expect(values['enabled'], isTrue);

      await tester.ensureVisible(find.byKey(const ValueKey('schema-input-choice')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('schema-input-choice')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Blue').last);
      await tester.pumpAndSettle();
      expect(values['choice'], 'blue');
    });
  }

  testWidgets('a secret never reaches the keyboard dictionary, shown or hidden', (tester) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: [zoneProvider.overrideWithValue('UTC')],
        child: MaterialApp(
          supportedLocales: AppLocalizations.supportedLocales,
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          theme: buildTheme(Brightness.light),
          home: Scaffold(
            body: SchemaForm(
              fields: parseSchema(_schema).where((f) => f.name == 'token').toList(),
              values: const {},
              onChanged: (_) {},
            ),
          ),
        ),
      ),
    );
    TextField field() => tester.widget<TextField>(find.byType(TextField));
    expect((field().obscureText, field().autocorrect, field().enableSuggestions), (true, false, false));
    expect(find.byTooltip('Show'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('schema-secret-toggle-token')));
    await tester.pump();
    expect((field().obscureText, field().autocorrect, field().enableSuggestions), (false, false, false));
    expect(find.byTooltip('Hide'), findsOneWidget);
  });
}
