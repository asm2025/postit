import 'package:material_ui/material_ui.dart';
import 'package:postit/ui/theme/tokens.dart';

/// Hover and switch motion, or none when the OS asks for reduced motion.
Duration motionFast(BuildContext context) =>
    MediaQuery.disableAnimationsOf(context) ? Duration.zero : const Duration(milliseconds: 120);

/// Sheet motion, or none when the OS asks for reduced motion.
Duration motionSheet(BuildContext context) =>
    MediaQuery.disableAnimationsOf(context) ? Duration.zero : const Duration(milliseconds: 200);

/// The platform's page transition, or none when the OS asks for reduced motion.
class ReducedMotionTransitions extends PageTransitionsBuilder {
  const ReducedMotionTransitions();

  @override
  Widget buildTransitions<T>(
    PageRoute<T> route,
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
    Widget child,
  ) => MediaQuery.disableAnimationsOf(context)
      ? child
      // A PageTransitionsTheme without builders applies the platform defaults.
      : const PageTransitionsTheme().buildTransitions(route, context, animation, secondaryAnimation, child);
}

/// Variable fonts need the weight axis set as well as [FontWeight].
TextStyle weighted(TextStyle base, int weight) => base.copyWith(
  fontWeight: FontWeight.values[(weight ~/ 100 - 1).clamp(0, 8)],
  fontVariations: [FontVariation.weight(weight.toDouble())],
);

ThemeData buildTheme(Brightness brightness) {
  final t = brightness == Brightness.light ? PostitTokens.light : PostitTokens.dark;
  final scheme = ColorScheme(
    brightness: brightness,
    primary: t.accent,
    onPrimary: t.onAccent,
    secondary: t.accentStrong,
    onSecondary: t.surface,
    error: t.danger,
    onError: t.surface,
    surface: t.surface,
    onSurface: t.ink,
    onSurfaceVariant: t.inkMuted,
    surfaceContainerLowest: t.surface,
    surfaceContainerLow: t.surface,
    surfaceContainer: t.raised,
    surfaceContainerHigh: t.raised,
    surfaceContainerHighest: t.raised,
    outline: t.lineStrong,
    outlineVariant: t.line,
  );
  final base = ThemeData(
    useMaterial3: true,
    colorScheme: scheme,
    scaffoldBackgroundColor: t.ground,
    materialTapTargetSize: MaterialTapTargetSize.padded,
    extensions: [t],
  );
  TextStyle display(TextStyle? s, {required double size, required double line, double tracking = -0.02, int w = 600}) =>
      weighted(
        (s ?? const TextStyle()).copyWith(
          fontFamily: 'Sora',
          color: t.ink,
          fontSize: size,
          height: line / size,
          letterSpacing: size * tracking,
        ),
        w,
      );
  TextStyle mono(
    TextStyle? s, {
    required double size,
    required double line,
    double tracking = 0,
    int w = 500,
    Color? color,
  }) => weighted(
    (s ?? const TextStyle()).copyWith(
      fontFamily: 'JetBrainsMono',
      color: color ?? t.inkMuted,
      fontSize: size,
      height: line / size,
      letterSpacing: tracking,
      fontFeatures: const [FontFeature.tabularFigures()],
    ),
    w,
  );
  TextStyle sans(TextStyle? s, {required double size, required double line, int w = 400, Color? color}) => weighted(
    (s ?? const TextStyle()).copyWith(color: color ?? t.inkBody, fontSize: size, height: line / size, letterSpacing: 0),
    w,
  );
  final text = base.textTheme;
  final buttonText = sans(text.labelLarge, size: 15, line: 24, w: 600, color: t.onAccent);
  final buttonShape = RoundedRectangleBorder(borderRadius: BorderRadius.circular(6));
  return base.copyWith(
    progressIndicatorTheme: ProgressIndicatorThemeData(color: t.accentStrong, linearTrackColor: t.line),
    textTheme: text.copyWith(
      displayLarge: display(text.displayLarge, size: 34, line: 42),
      displayMedium: display(text.displayMedium, size: 30, line: 38),
      displaySmall: mono(text.displaySmall, size: 24, line: 32, tracking: -0.01, w: 600, color: t.ink),
      headlineLarge: display(text.headlineLarge, size: 28, line: 36),
      headlineMedium: display(text.headlineMedium, size: 24, line: 32),
      headlineSmall: display(text.headlineSmall, size: 20, line: 32),
      titleLarge: sans(text.titleLarge, size: 16, line: 24, w: 600, color: t.ink),
      titleMedium: sans(text.titleMedium, size: 15, line: 24, w: 600, color: t.ink),
      titleSmall: sans(text.titleSmall, size: 15, line: 24, w: 600, color: t.ink),
      bodyLarge: sans(text.bodyLarge, size: 15, line: 24),
      bodyMedium: sans(text.bodyMedium, size: 15, line: 24),
      bodySmall: sans(text.bodySmall, size: 13, line: 20, color: t.inkMuted),
      labelLarge: sans(text.labelLarge, size: 15, line: 24, w: 600, color: t.ink),
      labelMedium: sans(text.labelMedium, size: 13, line: 20, w: 600, color: t.ink),
      labelSmall: mono(text.labelSmall, size: 12, line: 16),
    ),
    cardTheme: CardThemeData(
      color: t.surface,
      elevation: 0,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: BorderSide(color: t.line),
      ),
    ),
    dialogTheme: DialogThemeData(
      backgroundColor: t.surface,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: BorderSide(color: t.line),
      ),
    ),
    bottomSheetTheme: BottomSheetThemeData(
      backgroundColor: t.surface,
      modalBackgroundColor: t.surface,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(12))),
    ),
    dividerTheme: DividerThemeData(color: t.line, thickness: 1),
    pageTransitionsTheme: PageTransitionsTheme(
      builders: {for (final p in TargetPlatform.values) p: const ReducedMotionTransitions()},
    ),
    focusColor: t.accentSoft,
    filledButtonTheme: FilledButtonThemeData(
      style: FilledButton.styleFrom(
        backgroundColor: t.accent,
        foregroundColor: t.onAccent,
        minimumSize: const Size(48, 48),
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
        textStyle: buttonText,
        shape: buttonShape,
      ),
    ),
    outlinedButtonTheme: OutlinedButtonThemeData(
      style: OutlinedButton.styleFrom(
        foregroundColor: t.ink,
        side: BorderSide(color: t.lineStrong),
        minimumSize: const Size(48, 48),
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
        textStyle: weighted(buttonText.copyWith(color: t.ink), 600),
        shape: buttonShape,
      ),
    ),
    textButtonTheme: TextButtonThemeData(
      style: TextButton.styleFrom(
        foregroundColor: t.accentStrong,
        minimumSize: const Size(48, 48),
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
        textStyle: weighted(buttonText.copyWith(color: t.accentStrong), 600),
        shape: buttonShape,
      ),
    ),
    iconButtonTheme: IconButtonThemeData(style: IconButton.styleFrom(minimumSize: const Size(48, 48))),
    navigationBarTheme: NavigationBarThemeData(
      backgroundColor: t.surface,
      indicatorColor: t.accentSoft,
      iconTheme: WidgetStateProperty.resolveWith(
        (states) => IconThemeData(size: 20, color: states.contains(WidgetState.selected) ? t.accentStrong : t.inkMuted),
      ),
      labelTextStyle: WidgetStateProperty.resolveWith(
        (states) => sans(
          text.bodySmall,
          size: 12,
          line: 16,
          w: states.contains(WidgetState.selected) ? 600 : 400,
          color: states.contains(WidgetState.selected) ? t.ink : t.inkMuted,
        ),
      ),
    ),
    navigationRailTheme: NavigationRailThemeData(
      backgroundColor: t.surface,
      indicatorColor: t.accentSoft,
      selectedIconTheme: IconThemeData(size: 20, color: t.accentStrong),
      unselectedIconTheme: IconThemeData(size: 20, color: t.inkMuted),
      selectedLabelTextStyle: sans(text.bodySmall, size: 12, line: 16, w: 600, color: t.ink),
      unselectedLabelTextStyle: sans(text.bodySmall, size: 12, line: 16, color: t.inkMuted),
    ),
    inputDecorationTheme: InputDecorationTheme(
      filled: true,
      fillColor: t.surface,
      hintStyle: TextStyle(color: t.inkMuted),
      labelStyle: TextStyle(color: t.inkMuted),
      border: OutlineInputBorder(
        borderRadius: BorderRadius.circular(6),
        borderSide: BorderSide(color: t.lineStrong),
      ),
      enabledBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(6),
        borderSide: BorderSide(color: t.lineStrong),
      ),
      focusedBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(6),
        borderSide: BorderSide(color: t.focus, width: 2),
      ),
    ),
  );
}
