import 'package:flutter_test/flutter_test.dart';
import 'package:postit/ui/widgets/schema_parser.dart';

Map<String, Object?> _msg(String key, String en) => {'key': key, 'en': en};

final _label = _msg('field.label', 'Field');
final _help = _msg('field.help', 'Some help');

Map<String, Object?> _schema(Map<String, Object?> properties, {List<String>? required}) => {
  'type': 'object',
  'properties': properties,
  'required': ?required,
};

Map<String, Object?> _prop({String type = 'string', Map<String, Object?>? extra}) => {
  'type': type,
  'x-postit-label': _label,
  ...?extra,
};

void main() {
  test('every keyword in schemaKeywords is accepted and unknown keywords skip the field', () {
    expect(schemaKeywords, hasLength(16));
    final values = <String, Object?>{
      'type': 'string',
      'format': 'date-time',
      'enum': ['a', 'b'],
      'default': 'a',
      'minLength': 1,
      'maxLength': 10,
      'minimum': 1,
      'maximum': 10,
      'x-postit-label': _label,
      'x-postit-help': _help,
      'x-postit-enum-labels': [_msg('a', 'A')],
      'x-postit-multiline': true,
      'x-postit-no-default': true,
      'x-postit-secret': true,
      'x-postit-consent-text': _msg('consent', 'I agree'),
      'x-postit-depends-on': {'field': 'other', 'equals': true},
    };
    for (final keyword in schemaKeywords) {
      final fields = parseSchema(
        _schema({
          'f': _prop(extra: {keyword: values[keyword]}),
        }),
      );
      expect(fields, hasLength(1), reason: keyword);
    }

    final skipped = parseSchema(
      _schema({
        'bad': _prop(extra: {'pattern': 'x'}),
        'good': _prop(),
      }),
    );
    expect(skipped.map((f) => f.name), ['good']);
  });

  test('parses every field kind, labels, help, consent, defaults, and skips unsupported fields', () {
    final fields = parseSchema(
      _schema(
        required: ['str'],
        {
          'str': _prop(extra: {'minLength': 2, 'maxLength': 20, 'x-postit-help': _help, 'default': 'hi'}),
          'multi': _prop(extra: {'x-postit-multiline': true, 'maxLength': 100}),
          'choice': _prop(
            extra: {
              'enum': ['red', 'blue'],
              'x-postit-enum-labels': [_msg('choice.red', 'Red')],
            },
          ),
          'flag': {'type': 'boolean', 'x-postit-label': _label, 'x-postit-consent-text': _msg('consent', 'I agree')},
          'count': _prop(type: 'integer', extra: {'minimum': 1, 'maximum': 5}),
          'when': _prop(extra: {'format': 'date-time'}),
          'notObj': 3,
          'noLabel': {'type': 'string'},
          'badType': {'type': 'object', 'x-postit-label': _label},
        },
      ),
    );
    expect(fields.map((f) => f.name), ['str', 'multi', 'choice', 'flag', 'count', 'when']);
    final byName = {for (final f in fields) f.name: f};

    expect(byName['str']!.required, isTrue);
    expect(byName['str']!.label.key, 'field.label');
    expect(byName['str']!.help?.en, 'Some help');
    expect(byName['str']!.defaultValue, 'hi');
    final strKind = byName['str']!.kind as StringFieldKind;
    expect((strKind.minLength, strKind.maxLength), (2, 20));

    final multiKind = byName['multi']!.kind as MultilineFieldKind;
    expect(multiKind.maxLength, 100);

    final enumKind = byName['choice']!.kind as EnumFieldKind;
    expect(enumKind.values.map((v) => v.value), ['red', 'blue']);
    expect(enumKind.values[0].label.en, 'Red');
    expect(enumKind.values[1].label, isNotNull);
    expect(enumKind.values[1].label.en, 'blue');

    expect(byName['flag']!.kind, isA<BooleanFieldKind>());
    expect(byName['flag']!.consentText?.en, 'I agree');

    final intKind = byName['count']!.kind as IntegerFieldKind;
    expect((intKind.minimum, intKind.maximum), (1, 5));

    expect(byName['when']!.kind, isA<DatetimeFieldKind>());
  });

  test('noDefault makes the field required and skips its default; secret skips its default', () {
    final fields = parseSchema(
      _schema({
        'chosen': _prop(extra: {'x-postit-no-default': true, 'default': 'preset'}),
        'token': _prop(extra: {'x-postit-secret': true, 'default': 'preset'}),
        'plain': _prop(extra: {'default': 'ok'}),
        'empty': _prop(),
      }),
    );
    final byName = {for (final f in fields) f.name: f};
    expect(byName['chosen']!.required, isTrue);
    expect(byName['chosen']!.noDefault, isTrue);
    expect(byName['token']!.secret, isTrue);

    final initial = initialValues(fields);
    expect(initial, {'plain': 'ok'});
  });

  test('dependsOn controls visibility', () {
    final fields = parseSchema(
      _schema({
        'a': _prop(type: 'boolean'),
        'b': _prop(
          extra: {
            'x-postit-depends-on': {'field': 'a', 'equals': true},
          },
        ),
      }),
    );
    final b = fields.last;
    expect(b.dependsOn?.field, 'a');
    expect(isVisible(b, {'a': true}), isTrue);
    expect(isVisible(b, {'a': false}), isFalse);
    expect(isVisible(b, const {}), isFalse);
    expect(isVisible(fields.first, const {}), isTrue);
  });

  test('submittedValues omits hidden, missing, and empty optional fields', () {
    final fields = parseSchema(
      _schema(
        required: ['requiredText'],
        {
          'requiredText': _prop(),
          'optionalText': _prop(),
          'number': _prop(type: 'integer'),
          'toggle': _prop(type: 'boolean'),
          'hidden': _prop(
            extra: {
              'x-postit-depends-on': {'field': 'toggle', 'equals': true},
            },
          ),
        },
      ),
    );
    final values = <String, Object?>{
      'requiredText': '',
      'optionalText': '',
      'number': 3,
      'toggle': false,
      'hidden': 'nope',
    };
    expect(submittedValues(fields, values), {'requiredText': '', 'number': 3, 'toggle': false});
    expect(submittedValues(fields, {'requiredText': 'x', 'toggle': true, 'hidden': 'yes'}), {
      'requiredText': 'x',
      'toggle': true,
      'hidden': 'yes',
    });
    expect(submittedValues(fields, {'requiredText': 'x', 'optionalText': null}), {'requiredText': 'x'});
  });
}
