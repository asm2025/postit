import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:postit/ui/theme/app_theme.dart';
import 'package:postit/ui/theme/tokens.dart';
import 'package:postit/ui/widgets/text_counter.dart';

void main() {
  Widget wrap(Widget child, {TextDirection direction = TextDirection.ltr}) => MaterialApp(
    locale: const Locale('en'),
    theme: buildTheme(Brightness.light),
    home: Directionality(
      textDirection: direction,
      child: Scaffold(body: Center(child: child)),
    ),
  );

  testWidgets('renders count / max in tabular mono and announces changes', (tester) async {
    await tester.pumpWidget(wrap(const TextCounter(count: 5, max: 280, label: 'Post text length')));
    expect(find.text('5 / 280'), findsOneWidget);
    final text = tester.widget<Text>(find.text('5 / 280'));
    expect(text.style?.fontFamily, 'JetBrainsMono');
    expect(text.style?.fontFeatures?.any((f) => f.feature == 'tnum'), isTrue);
    final semantics = tester.widgetList<Semantics>(find.byType(Semantics));
    expect(semantics.any((s) => s.properties.liveRegion == true && s.properties.label == 'Post text length'), isTrue);
  });

  testWidgets('turns warning at 90 percent and danger over the limit', (tester) async {
    await tester.pumpWidget(wrap(const TextCounter(count: 8, max: 10)));
    expect(tester.widget<Text>(find.text('8 / 10')).style?.color, PostitTokens.light.inkMuted);

    await tester.pumpWidget(wrap(const TextCounter(count: 9, max: 10)));
    expect(tester.widget<Text>(find.text('9 / 10')).style?.color, PostitTokens.light.warning);

    await tester.pumpWidget(wrap(const TextCounter(count: 10, max: 10)));
    expect(tester.widget<Text>(find.text('10 / 10')).style?.color, PostitTokens.light.warning);

    await tester.pumpWidget(wrap(const TextCounter(count: 11, max: 10)));
    expect(tester.widget<Text>(find.text('11 / 10')).style?.color, PostitTokens.light.danger);
  });

  testWidgets('renders in RTL', (tester) async {
    await tester.pumpWidget(wrap(const TextCounter(count: 12, max: 20), direction: TextDirection.rtl));
    expect(find.text('12 / 20'), findsOneWidget);
  });
}
