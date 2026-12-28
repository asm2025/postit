import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:postit/l10n/gen/app_localizations.dart';
import 'package:postit/state/user_preferences.dart';
import 'package:postit/ui/i18n/agent_text.dart';
import 'package:postit/ui/theme/tokens.dart';
import 'package:postit/ui/widgets/schema_parser.dart';
import 'package:timezone/timezone.dart' as tz;

/// Draws any agent's schema; knows no platform.
class SchemaForm extends ConsumerWidget {
  const SchemaForm({
    super.key,
    required this.fields,
    required this.values,
    required this.onChanged,
    this.errors = const {},
    this.enabled = true,
  });

  final List<SchemaFieldSpec> fields;
  final Map<String, Object?> values;
  final ValueChanged<Map<String, Object?>> onChanged;
  final Map<String, String> errors;
  final bool enabled;

  void _set(String name, Object? value) {
    final next = Map<String, Object?>.from(values);
    if (value == null) {
      next.remove(name);
    } else {
      next[name] = value;
    }
    onChanged(next);
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final zone = ref.watch(zoneProvider);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final field in fields)
          if (isVisible(field, values))
            Padding(
              padding: const EdgeInsets.only(bottom: 16),
              child: _SchemaField(
                key: ValueKey('schema-field-${field.name}'),
                field: field,
                value: values[field.name],
                error: errors[field.name],
                zone: zone,
                enabled: enabled,
                onChanged: (value) => _set(field.name, value),
              ),
            ),
      ],
    );
  }
}

String _localInputText(String? value, String zone) {
  if (value == null || value.isEmpty) return '';
  final parsed = DateTime.tryParse(value);
  if (parsed == null) return value;
  try {
    ensureTimeZonesInitialized();
    final local = tz.TZDateTime.from(parsed.toUtc(), tz.getLocation(zone));
    String two(int n) => n.toString().padLeft(2, '0');
    return '${local.year.toString().padLeft(4, '0')}-${two(local.month)}-${two(local.day)} '
        '${two(local.hour)}:${two(local.minute)}';
  } on Object {
    return value;
  }
}

class _SchemaField extends StatefulWidget {
  const _SchemaField({
    super.key,
    required this.field,
    required this.value,
    required this.error,
    required this.zone,
    required this.enabled,
    required this.onChanged,
  });

  final SchemaFieldSpec field;
  final Object? value;
  final String? error;
  final String zone;
  final bool enabled;
  final ValueChanged<Object?> onChanged;

  @override
  State<_SchemaField> createState() => _SchemaFieldState();
}

class _SchemaFieldState extends State<_SchemaField> {
  late final TextEditingController _controller;
  bool _secretVisible = false;

  String get _textValue => switch (widget.value) {
    final String s => s,
    final num n => '$n',
    _ => '',
  };

  String get _initialText {
    if (widget.field.secret) return '';
    if (widget.field.kind is DatetimeFieldKind) {
      return _localInputText(widget.value is String ? widget.value! as String : null, widget.zone);
    }
    return _textValue;
  }

  @override
  void initState() {
    super.initState();
    _controller = TextEditingController(text: _initialText);
  }

  @override
  void didUpdateWidget(_SchemaField old) {
    super.didUpdateWidget(old);
    if (old.value != widget.value && widget.field.kind is DatetimeFieldKind) {
      final next = _localInputText(widget.value is String ? widget.value! as String : null, widget.zone);
      if (_controller.text != next) _controller.text = next;
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  Future<void> _pickDateTime() async {
    ensureTimeZonesInitialized();
    tz.TZDateTime initial;
    try {
      final location = tz.getLocation(widget.zone);
      final parsed = widget.value is String ? DateTime.tryParse(widget.value! as String) : null;
      initial = parsed == null ? tz.TZDateTime.now(location) : tz.TZDateTime.from(parsed.toUtc(), location);
    } on Object {
      initial = tz.TZDateTime.now(tz.local);
    }
    final date = await showDatePicker(
      context: context,
      initialDate: DateTime(initial.year, initial.month, initial.day),
      firstDate: DateTime(2000),
      lastDate: DateTime(2100),
    );
    if (date == null || !mounted) return;
    final time = await showTimePicker(
      context: context,
      initialTime: TimeOfDay(hour: initial.hour, minute: initial.minute),
    );
    if (time == null) return;
    try {
      final location = tz.getLocation(widget.zone);
      final local = tz.TZDateTime(location, date.year, date.month, date.day, time.hour, time.minute);
      widget.onChanged(local.toUtc().toIso8601String());
    } on Object {
      final local = DateTime(date.year, date.month, date.day, time.hour, time.minute);
      widget.onChanged(local.toUtc().toIso8601String());
    }
  }

  Widget _keyedInput(String name, Widget child) => KeyedSubtree(key: ValueKey('schema-input-$name'), child: child);

  @override
  Widget build(BuildContext context) {
    final field = widget.field;
    final l = AppLocalizations.of(context);
    final text = Theme.of(context).textTheme;
    final colors = context.tokens;
    final label = agentText(field.label);
    final error = widget.error;
    final help = field.help;

    Widget messages() => Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (help != null)
          Padding(
            padding: const EdgeInsets.only(top: 4),
            child: Text(agentText(help), style: text.bodySmall),
          ),
        if (error != null)
          Padding(
            padding: const EdgeInsets.only(top: 4),
            child: Text(error, style: TextStyle(color: colors.danger, fontSize: 13)),
          ),
      ],
    );

    final kind = field.kind;
    if (kind is BooleanFieldKind && field.consentText != null) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Checkbox(
                key: ValueKey('schema-input-${field.name}'),
                value: widget.value == true,
                onChanged: widget.enabled ? (value) => widget.onChanged(value ?? false) : null,
              ),
              const SizedBox(width: 8),
              Expanded(child: Text(agentText(field.consentText!), style: text.bodyMedium)),
            ],
          ),
          messages(),
        ],
      );
    }

    Widget control;
    if (kind is StringFieldKind ||
        kind is MultilineFieldKind ||
        kind is IntegerFieldKind ||
        kind is DatetimeFieldKind) {
      final isMultiline = kind is MultilineFieldKind;
      final isInteger = kind is IntegerFieldKind;
      final isDatetime = kind is DatetimeFieldKind;
      final isSecret = field.secret;
      final maxLength = switch (kind) {
        StringFieldKind(:final maxLength) => maxLength,
        MultilineFieldKind(:final maxLength) => maxLength,
        _ => null,
      };
      final input = TextField(
        controller: _controller,
        enabled: widget.enabled,
        obscureText: isSecret && !_secretVisible,
        // A shown secret is plain text to the keyboard, which would learn and suggest it.
        autocorrect: !isSecret,
        enableSuggestions: !isSecret,
        readOnly: isDatetime,
        onTap: isDatetime && widget.enabled ? _pickDateTime : null,
        keyboardType: isInteger
            ? const TextInputType.numberWithOptions(signed: true)
            : isMultiline
            ? TextInputType.multiline
            : TextInputType.text,
        maxLines: isMultiline ? 4 : 1,
        maxLength: maxLength,
        onChanged: isDatetime || !widget.enabled
            ? null
            : (value) {
                if (isInteger) {
                  widget.onChanged(int.tryParse(value.trim()));
                } else {
                  widget.onChanged(value);
                }
              },
        decoration: InputDecoration(suffixIcon: isDatetime ? const Icon(LucideIcons.calendar, size: 20) : null),
      );
      control = isSecret
          ? Row(
              children: [
                Expanded(child: _keyedInput(field.name, input)),
                IconButton(
                  key: ValueKey('schema-secret-toggle-${field.name}'),
                  tooltip: _secretVisible ? l.schema_secret_hide : l.schema_secret_show,
                  onPressed: widget.enabled ? () => setState(() => _secretVisible = !_secretVisible) : null,
                  icon: Icon(_secretVisible ? LucideIcons.eyeOff : LucideIcons.eye, size: 20),
                ),
              ],
            )
          : _keyedInput(field.name, input);
    } else if (kind is EnumFieldKind) {
      final current = _textValue;
      control = _keyedInput(
        field.name,
        DropdownButtonFormField<String>(
          initialValue: current.isEmpty ? null : current,
          isExpanded: true,
          items: [
            if (!field.required) DropdownMenuItem(value: '', child: Text(l.schema_unset)),
            for (final value in kind.values) DropdownMenuItem(value: value.value, child: Text(agentText(value.label))),
          ],
          onChanged: widget.enabled ? (value) => widget.onChanged(value == null || value.isEmpty ? null : value) : null,
        ),
      );
    } else if (kind is BooleanFieldKind) {
      control = Row(
        children: [
          Expanded(child: Text('$label${field.required ? ' *' : ''}')),
          Switch(
            key: ValueKey('schema-input-${field.name}'),
            value: widget.value == true,
            onChanged: widget.enabled ? (value) => widget.onChanged(value) : null,
          ),
        ],
      );
    } else {
      control = const SizedBox.shrink();
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (kind is! BooleanFieldKind)
          Padding(
            padding: const EdgeInsets.only(bottom: 6),
            child: Text('$label${field.required ? ' *' : ''}', style: text.titleMedium),
          ),
        control,
        messages(),
      ],
    );
  }
}
