import 'package:material_ui/material_ui.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:postit/ui/theme/tokens.dart';

/// The ink color baked into the "post" letters of `postit-f.svg`; swapped for the theme's
/// ink color so the wordmark reads on dark backgrounds while the pink "it" and sparkle keep
/// their own color.
@visibleForTesting
const wordmarkInk = Color(0xFF1D1A1C);

class _InkMapper extends ColorMapper {
  const _InkMapper(this.ink);

  final Color ink;

  @override
  Color substitute(String? id, String elementName, String attributeName, Color color) =>
      color == wordmarkInk ? ink : color;
}

/// The full wordmark in the theme's ink color.
class PostitWordmark extends StatelessWidget {
  const PostitWordmark({super.key, this.height = 28});
  final double height;

  @override
  Widget build(BuildContext context) => SvgPicture.asset(
    'assets/logo/postit-f.svg',
    height: height,
    colorMapper: _InkMapper(context.tokens.inkLogo),
    semanticsLabel: 'postit',
  );
}

/// The square pink badge.
class PostitBadge extends StatelessWidget {
  const PostitBadge({super.key, this.size = 56});
  final double size;

  @override
  Widget build(BuildContext context) =>
      SvgPicture.asset('assets/logo/postit-sp.svg', width: size, height: size, semanticsLabel: 'postit');
}

/// The logo's black, behind the startup screens.
const postitLogoBlack = Color(0xFF231F20);

/// The white "p" and pink strokes without the badge's square, for the logo's black.
class PostitMark extends StatelessWidget {
  const PostitMark({super.key, this.size = 126});
  final double size;

  @override
  Widget build(BuildContext context) =>
      SvgPicture.asset('assets/logo/postit-mark.svg', width: size, height: size, semanticsLabel: 'postit');
}
