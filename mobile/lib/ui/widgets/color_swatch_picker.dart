import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:material_ui/material_ui.dart';
import 'package:postit/l10n/gen/app_localizations.dart';
import 'package:postit/ui/theme/tokens.dart';

/// The fixed campaign palette, matching the web client's swatches.
const campaignSwatches = <({String id, String hex})>[
  (id: 'red', hex: '#E5484D'),
  (id: 'orange', hex: '#F76B15'),
  (id: 'amber', hex: '#FFB224'),
  (id: 'green', hex: '#30A46C'),
  (id: 'teal', hex: '#12A594'),
  (id: 'blue', hex: '#0091FF'),
  (id: 'violet', hex: '#6E56CF'),
  (id: 'pink', hex: '#D6409F'),
];

String _swatchLabel(AppLocalizations l, String id) => switch (id) {
  'red' => l.campaigns_color_red,
  'orange' => l.campaigns_color_orange,
  'amber' => l.campaigns_color_amber,
  'green' => l.campaigns_color_green,
  'teal' => l.campaigns_color_teal,
  'blue' => l.campaigns_color_blue,
  'violet' => l.campaigns_color_violet,
  _ => l.campaigns_color_pink,
};

Color? campaignColor(String? value) {
  if (value == null) return null;
  final raw = value.replaceFirst('#', '');
  if (raw.length != 6) return null;
  final parsed = int.tryParse(raw, radix: 16);
  return parsed == null ? null : Color(0xFF000000 | parsed);
}

/// Eight fixed campaign colors plus "None", each with a 48px touch target.
class ColorSwatchPicker extends StatelessWidget {
  const ColorSwatchPicker({super.key, required this.value, required this.onChanged});

  final String? value;
  final ValueChanged<String?> onChanged;

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final tokens = context.tokens;
    Widget chip({
      required Key key,
      required String label,
      required bool selected,
      required Widget child,
      required VoidCallback onTap,
    }) => Semantics(
      button: true,
      selected: selected,
      label: label,
      child: InkWell(
        key: key,
        borderRadius: BorderRadius.circular(24),
        onTap: onTap,
        child: SizedBox.square(dimension: 48, child: Center(child: child)),
      ),
    );
    return Wrap(
      spacing: 4,
      runSpacing: 4,
      children: [
        for (final swatch in campaignSwatches)
          chip(
            key: ValueKey('campaigns-color-${swatch.hex}'),
            label: _swatchLabel(l, swatch.id),
            selected: value == swatch.hex,
            onTap: () => onChanged(swatch.hex),
            child: Container(
              width: 32,
              height: 32,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: campaignColor(swatch.hex),
                border: Border.all(
                  color: value == swatch.hex ? tokens.accentStrong : tokens.lineStrong,
                  width: value == swatch.hex ? 3 : 1,
                ),
              ),
              child: value == swatch.hex ? const Icon(LucideIcons.check, size: 18, color: Colors.white) : null,
            ),
          ),
        chip(
          key: const ValueKey('campaigns-color-none'),
          label: l.campaigns_color_none,
          selected: value == null,
          onTap: () => onChanged(null),
          child: Container(
            width: 32,
            height: 32,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: tokens.surface,
              border: Border.all(
                color: value == null ? tokens.accentStrong : tokens.lineStrong,
                width: value == null ? 3 : 1,
              ),
            ),
            child: Icon(LucideIcons.ban, size: 16, color: tokens.inkMuted),
          ),
        ),
      ],
    );
  }
}
