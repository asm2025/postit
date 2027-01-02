import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:material_ui/material_ui.dart';
import 'package:postit/ui/widgets/forward_chevron.dart';

void main() {
  for (final direction in TextDirection.values) {
    testWidgets('the chevron points onward in ${direction.name}', (tester) async {
      await tester.pumpWidget(Directionality(textDirection: direction, child: const ForwardChevron()));
      final onward = direction == TextDirection.rtl ? LucideIcons.chevronLeft : LucideIcons.chevronRight;
      expect(find.byIcon(onward), findsOneWidget);
    });
  }

  test('no widget hard-codes a chevron that would point backward in RTL', () {
    final fixed = RegExp(r'const Icon\(LucideIcons\.chevron(Left|Right)\b');
    final offenders = [
      for (final file in Directory('lib/ui').listSync(recursive: true).whereType<File>())
        if (file.path.endsWith('.dart') && fixed.hasMatch(file.readAsStringSync())) file.path,
    ];
    expect(offenders, isEmpty, reason: 'Use ForwardChevron, or pick the icon from the text direction.');
  });
}
