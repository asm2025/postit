import 'package:postit/api/exports.dart' show Message;

/// The property keywords the form understands; a field with any other is skipped.
const schemaKeywords = <String>{
  'type',
  'format',
  'enum',
  'default',
  'minLength',
  'maxLength',
  'minimum',
  'maximum',
  'x-postit-label',
  'x-postit-help',
  'x-postit-enum-labels',
  'x-postit-multiline',
  'x-postit-no-default',
  'x-postit-secret',
  'x-postit-consent-text',
  'x-postit-depends-on',
};

sealed class SchemaFieldKind {
  const SchemaFieldKind();
}

final class StringFieldKind extends SchemaFieldKind {
  const StringFieldKind({this.minLength, this.maxLength});
  final int? minLength;
  final int? maxLength;
}

final class MultilineFieldKind extends SchemaFieldKind {
  const MultilineFieldKind({this.maxLength});
  final int? maxLength;
}

final class EnumSchemaValue {
  const EnumSchemaValue(this.value, this.label);
  final String value;
  final Message label;
}

final class EnumFieldKind extends SchemaFieldKind {
  const EnumFieldKind(this.values);
  final List<EnumSchemaValue> values;
}

final class BooleanFieldKind extends SchemaFieldKind {
  const BooleanFieldKind();
}

final class IntegerFieldKind extends SchemaFieldKind {
  const IntegerFieldKind({this.minimum, this.maximum});
  final int? minimum;
  final int? maximum;
}

final class DatetimeFieldKind extends SchemaFieldKind {
  const DatetimeFieldKind();
}

class SchemaDependsOn {
  const SchemaDependsOn({required this.field, required this.equals});
  final String field;
  final Object? equals;
}

class SchemaFieldSpec {
  const SchemaFieldSpec({
    required this.name,
    required this.label,
    required this.required,
    required this.kind,
    required this.noDefault,
    required this.secret,
    this.help,
    this.defaultValue,
    this.consentText,
    this.dependsOn,
  });

  final String name;
  final Message label;
  final Message? help;
  final bool required;
  final SchemaFieldKind kind;
  final Object? defaultValue;
  final bool noDefault;
  final bool secret;
  final Message? consentText;
  final SchemaDependsOn? dependsOn;
}

Map<String, Object?>? _asMap(Object? value) => value is Map ? Map<String, Object?>.from(value) : null;

Message? _message(Object? value) {
  final map = _asMap(value);
  if (map == null || map['key'] is! String || map['en'] is! String) return null;
  return Message.fromJson(map);
}

int? _int(Object? value) => value is int ? value : (value is num && value == value.toInt() ? value.toInt() : null);

SchemaFieldKind? _kindOf(Map<String, Object?> raw) {
  switch (raw['type']) {
    case 'boolean':
      return const BooleanFieldKind();
    case 'integer':
      return IntegerFieldKind(minimum: _int(raw['minimum']), maximum: _int(raw['maximum']));
    case 'string':
      if (raw['format'] == 'date-time') return const DatetimeFieldKind();
      final enumRaw = raw['enum'];
      if (enumRaw is List) {
        final labels = raw['x-postit-enum-labels'] is List ? raw['x-postit-enum-labels'] as List : const <Object?>[];
        final values = <EnumSchemaValue>[];
        for (var i = 0; i < enumRaw.length; i++) {
          final value = enumRaw[i];
          if (value is! String) continue;
          final label = i < labels.length ? _message(labels[i]) : null;
          values.add(EnumSchemaValue(value, label ?? Message(key: value, en: value)));
        }
        return EnumFieldKind(List.unmodifiable(values));
      }
      if (raw['x-postit-multiline'] == true) {
        return MultilineFieldKind(maxLength: _int(raw['maxLength']));
      }
      return StringFieldKind(minLength: _int(raw['minLength']), maxLength: _int(raw['maxLength']));
    default:
      return null;
  }
}

/// The fields of an agent's schema, in the order the agent declared them.
List<SchemaFieldSpec> parseSchema(Map<String, Object?> schema) {
  final properties = _asMap(schema['properties']);
  if (properties == null) return [];
  final requiredRaw = schema['required'];
  final required = requiredRaw is List ? requiredRaw.whereType<String>().toSet() : <String>{};
  final fields = <SchemaFieldSpec>[];
  for (final entry in properties.entries) {
    final raw = _asMap(entry.value);
    if (raw == null) continue;
    if (raw.keys.any((key) => !schemaKeywords.contains(key))) continue;
    final label = _message(raw['x-postit-label']);
    final kind = _kindOf(raw);
    if (label == null || kind == null) continue;
    final noDefault = raw['x-postit-no-default'] == true;
    final dependsRaw = _asMap(raw['x-postit-depends-on']);
    fields.add(
      SchemaFieldSpec(
        name: entry.key,
        label: label,
        help: _message(raw['x-postit-help']),
        required: required.contains(entry.key) || noDefault,
        kind: kind,
        defaultValue: raw.containsKey('default') ? raw['default'] : null,
        noDefault: noDefault,
        secret: raw['x-postit-secret'] == true,
        consentText: _message(raw['x-postit-consent-text']),
        dependsOn: dependsRaw == null
            ? null
            : SchemaDependsOn(field: '${dependsRaw['field']}', equals: dependsRaw['equals']),
      ),
    );
  }
  return fields;
}

/// Whether a field is shown: it has no condition, or the field it depends on has that value.
bool isVisible(SchemaFieldSpec field, Map<String, Object?> values) =>
    field.dependsOn == null || values[field.dependsOn!.field] == field.dependsOn!.equals;

/// The values a form starts with: each field's default, and nothing for a secret or a field that
/// must be chosen.
Map<String, Object?> initialValues(List<SchemaFieldSpec> fields) {
  final values = <String, Object?>{};
  for (final f in fields) {
    if (f.noDefault || f.secret || f.defaultValue == null) continue;
    values[f.name] = f.defaultValue;
  }
  return values;
}

/// What goes to the server: shown fields with a value, without empty optional text.
Map<String, Object?> submittedValues(List<SchemaFieldSpec> fields, Map<String, Object?> values) {
  final out = <String, Object?>{};
  for (final f in fields) {
    if (!isVisible(f, values)) continue;
    if (!values.containsKey(f.name)) continue;
    final value = values[f.name];
    if (value == null) continue;
    if (value is String && value.isEmpty && !f.required) continue;
    out[f.name] = value;
  }
  return out;
}
