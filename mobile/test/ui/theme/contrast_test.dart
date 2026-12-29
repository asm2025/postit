import 'dart:math';
import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:postit/ui/theme/app_theme.dart';
import 'package:postit/ui/theme/tokens.dart';

double contrast(Color a, Color b) {
  final la = a.computeLuminance();
  final lb = b.computeLuminance();
  return (max(la, lb) + 0.05) / (min(la, lb) + 0.05);
}

void main() {
  for (final (name, t) in [('light', PostitTokens.light), ('dark', PostitTokens.dark)]) {
    test('$name progress is distinct from its track', () {
      final progress = buildTheme(name == 'light' ? Brightness.light : Brightness.dark).progressIndicatorTheme;
      expect(contrast(progress.color!, progress.linearTrackColor!), greaterThanOrEqualTo(3));
    });

    test('$name text meets WCAG AA on ground and surface', () {
      for (final bg in [t.ground, t.surface]) {
        for (final fg in [t.ink, t.inkBody, t.inkMuted, t.accentStrong, t.success, t.warning, t.danger]) {
          expect(contrast(fg, bg), greaterThanOrEqualTo(4.5));
        }
      }
    });

    test('$name primary text meets WCAG AA on raised', () {
      for (final fg in [t.ink, t.inkBody]) {
        expect(contrast(fg, t.raised), greaterThanOrEqualTo(4.5));
      }
    });

    test('$name focus and strong lines reach 3:1 on every surface', () {
      for (final bg in [t.ground, t.surface, t.raised]) {
        expect(contrast(t.focus, bg), greaterThanOrEqualTo(3));
        expect(contrast(t.lineStrong, bg), greaterThanOrEqualTo(3));
      }
    });
  }

  // Documented source exceptions in the light theme, kept from the email templates
  // (docs/design/system/README.md). Do not add new uses of either.
  test('light source exceptions stay within their documented limits', () {
    final t = PostitTokens.light;
    expect(contrast(t.onAccent, t.accent), closeTo(3.7, 0.05));
    expect(contrast(t.inkFaint, t.surface), closeTo(2.6, 0.05));
  });

  test('the logo ink follows the theme ink', () {
    expect(PostitTokens.light.inkLogo, PostitTokens.light.ink);
    expect(PostitTokens.dark.inkLogo, PostitTokens.dark.ink);
  });
}
