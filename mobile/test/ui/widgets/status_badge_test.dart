import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:postit/ui/theme/tokens.dart';
import 'package:postit/ui/widgets/status_badge.dart';

void main() {
  const cases = [
    (PostitStatusTone.draft, '○', 'Draft'),
    (PostitStatusTone.scheduled, '◇', 'Scheduled'),
    (PostitStatusTone.publishing, '◆', 'Publishing'),
    (PostitStatusTone.success, '●', 'Published'),
    (PostitStatusTone.warning, '▲', 'Needs reconnecting'),
    (PostitStatusTone.danger, '✕', 'Failed'),
    (PostitStatusTone.muted, '–', 'Disconnected'),
  ];

  for (final direction in [TextDirection.ltr, TextDirection.rtl]) {
    for (final (tone, glyph, label) in cases) {
      testWidgets('${tone.name} shows $glyph and $label in ${direction.name}', (tester) async {
        await tester.pumpWidget(
          MaterialApp(
            theme: buildThemeForTest(),
            home: Directionality(
              textDirection: direction,
              child: Scaffold(
                body: StatusBadge(tone: tone, label: label),
              ),
            ),
          ),
        );
        expect(find.text(glyph), findsOneWidget);
        expect(find.text(label), findsOneWidget);
      });
    }
  }
}

ThemeData buildThemeForTest() =>
    ThemeData(colorScheme: const ColorScheme.light(), extensions: const [PostitTokens.light]);
