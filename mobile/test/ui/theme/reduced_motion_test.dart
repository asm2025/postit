import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:postit/ui/theme/app_theme.dart';

void main() {
  // MaterialApp reads MediaQuery from the view, so the OS setting is faked on the dispatcher.
  Future<void> pushSecond(WidgetTester tester, {required bool reduce}) async {
    tester.platformDispatcher.accessibilityFeaturesTestValue = FakeAccessibilityFeatures(disableAnimations: reduce);
    addTearDown(tester.platformDispatcher.clearAccessibilityFeaturesTestValue);
    final nav = GlobalKey<NavigatorState>();
    await tester.pumpWidget(
      MaterialApp(navigatorKey: nav, theme: buildTheme(Brightness.light), home: const Text('first')),
    );
    nav.currentState!.push(MaterialPageRoute<void>(builder: (_) => const Text('second')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 16));
  }

  testWidgets('reduced motion shows the next page without a transition', (tester) async {
    await pushSecond(tester, reduce: true);
    // The route's controller still ticks; what matters is that nothing on screen moves.
    final second = tester.getTopLeft(find.text('second'));
    await tester.pump(const Duration(milliseconds: 100));
    expect(tester.getTopLeft(find.text('second')), second);
  });

  testWidgets('otherwise the platform transition runs', (tester) async {
    await pushSecond(tester, reduce: false);
    expect(tester.hasRunningAnimations, isTrue);
  });

  testWidgets('motion helpers use 120ms and 200ms unless animations are disabled', (tester) async {
    late BuildContext full;
    late BuildContext reduced;
    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: Column(
          children: [
            MediaQuery(
              data: const MediaQueryData(disableAnimations: false),
              child: Builder(
                builder: (context) {
                  full = context;
                  return const SizedBox();
                },
              ),
            ),
            MediaQuery(
              data: const MediaQueryData(disableAnimations: true),
              child: Builder(
                builder: (context) {
                  reduced = context;
                  return const SizedBox();
                },
              ),
            ),
          ],
        ),
      ),
    );
    expect(motionFast(full), const Duration(milliseconds: 120));
    expect(motionSheet(full), const Duration(milliseconds: 200));
    expect(motionFast(reduced), Duration.zero);
    expect(motionSheet(reduced), Duration.zero);
  });
}
