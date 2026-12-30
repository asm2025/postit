import 'package:material_ui/material_ui.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:postit/l10n/gen/app_localizations.dart';

/// A masked input for a secret: no autocorrect or suggestions, shown only on request, and never
/// filled by the widget itself.
class SecretTextField extends StatefulWidget {
  const SecretTextField({
    super.key,
    this.fieldKey,
    this.toggleKey,
    required this.controller,
    this.labelText,
    this.helperText,
    this.errorText,
    this.maxLength,
    this.textDirection,
    this.enabled = true,
    this.onChanged,
  });

  final Key? fieldKey;
  final Key? toggleKey;
  final TextEditingController controller;
  final String? labelText;
  final String? helperText;
  final String? errorText;
  final int? maxLength;
  final TextDirection? textDirection;
  final bool enabled;
  final ValueChanged<String>? onChanged;

  @override
  State<SecretTextField> createState() => _SecretTextFieldState();
}

class _SecretTextFieldState extends State<SecretTextField> {
  bool _visible = false;

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    return KeyedSubtree(
      key: widget.fieldKey,
      child: TextField(
        controller: widget.controller,
        enabled: widget.enabled,
        obscureText: !_visible,
        autocorrect: false,
        enableSuggestions: false,
        maxLength: widget.maxLength,
        textDirection: widget.textDirection,
        onChanged: widget.onChanged,
        decoration: InputDecoration(
          labelText: widget.labelText,
          helperText: widget.helperText,
          errorText: widget.errorText,
          suffixIcon: SizedBox(
            width: 48,
            height: 48,
            child: IconButton(
              key: widget.toggleKey,
              style: IconButton.styleFrom(minimumSize: const Size(48, 48)),
              tooltip: _visible ? l.schema_secret_hide : l.schema_secret_show,
              onPressed: widget.enabled ? () => setState(() => _visible = !_visible) : null,
              icon: Icon(_visible ? LucideIcons.eyeOff : LucideIcons.eye, size: 20),
            ),
          ),
        ),
      ),
    );
  }
}
