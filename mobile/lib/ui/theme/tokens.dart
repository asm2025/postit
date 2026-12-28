import 'package:material_ui/material_ui.dart';

/// The design system tokens (`docs/design/system/tokens.json`), for colors Material has no slot for.
@immutable
class PostitTokens extends ThemeExtension<PostitTokens> {
  const PostitTokens({
    required this.ground,
    required this.surface,
    required this.raised,
    required this.line,
    required this.lineSoft,
    required this.lineStrong,
    required this.ink,
    required this.inkBody,
    required this.inkMuted,
    required this.inkFaint,
    required this.inkLogo,
    required this.signal,
    required this.accent,
    required this.onAccent,
    required this.accentStrong,
    required this.accentSoft,
    required this.accentLine,
    required this.focus,
    required this.success,
    required this.warning,
    required this.danger,
  });

  final Color ground, surface, raised;
  final Color line, lineSoft, lineStrong;
  final Color ink, inkBody, inkMuted, inkFaint, inkLogo;
  final Color signal, accent, onAccent, accentStrong, accentSoft, accentLine, focus;
  final Color success, warning, danger;

  static const light = PostitTokens(
    ground: Color(0xFFF8FAFC),
    surface: Color(0xFFFFFFFF),
    raised: Color(0xFFF3F4F6),
    line: Color(0xFFE2E8F0),
    lineSoft: Color(0xFFF1F5F9),
    lineStrong: Color(0xFF6B7280),
    ink: Color(0xFF1F1E24),
    inkBody: Color(0xFF334155),
    inkMuted: Color(0xFF64748B),
    inkFaint: Color(0xFF94A3B8),
    inkLogo: Color(0xFF1F1E24),
    signal: Color(0xFFE0679F),
    accent: Color(0xFFDF528A),
    onAccent: Color(0xFFFFFFFF),
    accentStrong: Color(0xFFC2457F),
    accentSoft: Color(0xFFFDF2F6),
    accentLine: Color(0xFFF9D8E5),
    focus: Color(0xFFDF528A),
    success: Color(0xFF1D7A4F),
    warning: Color(0xFF8A5A00),
    danger: Color(0xFFB42318),
  );

  static const dark = PostitTokens(
    ground: Color(0xFF17161B),
    surface: Color(0xFF1F1E24),
    raised: Color(0xFF2A2930),
    line: Color(0xFF34333B),
    lineSoft: Color(0xFF2A2930),
    lineStrong: Color(0xFF8A8896),
    ink: Color(0xFFF8FAFC),
    inkBody: Color(0xFFD5DAE3),
    inkMuted: Color(0xFFA3A9B6),
    inkFaint: Color(0xFF7F8593),
    inkLogo: Color(0xFFF8FAFC),
    signal: Color(0xFFF19CC4),
    accent: Color(0xFFF19CC4),
    onAccent: Color(0xFF1F1E24),
    accentStrong: Color(0xFFF6B8D5),
    accentSoft: Color(0xFF38262F),
    accentLine: Color(0xFF5F3B4C),
    focus: Color(0xFFF19CC4),
    success: Color(0xFF4CC38A),
    warning: Color(0xFFF2B33D),
    danger: Color(0xFFFF8A75),
  );

  @override
  PostitTokens copyWith() => this;

  /// Themes switch instantly (as on the web), so there is nothing to interpolate.
  @override
  PostitTokens lerp(ThemeExtension<PostitTokens>? other, double t) => other is PostitTokens && t >= 0.5 ? other : this;
}

extension PostitTokensX on BuildContext {
  PostitTokens get tokens => Theme.of(this).extension<PostitTokens>() ?? PostitTokens.light;
}
