import 'package:dinja/dinja.dart';
import 'package:test/test.dart';

void main() {
  group('Jinja language regressions', () {
    test('supports namespace creation and assignment', () {
      expect(
        Template('{% set ns = namespace(val=1) %}{{ ns.val }}').render(),
        '1',
      );
      expect(
        Template(
          '{% set ns = namespace(val=1) %}'
          '{% set ns.val = 2 %}'
          '{{ ns.val }}',
        ).render(),
        '2',
      );
    });

    test('supports dotted map access for message-like objects', () {
      final result = Template('{{ messages[0].role }}').render({
        'messages': [
          {'role': 'user'},
        ],
      });

      expect(result, 'user');
    });

    test('supports string tests and slices used by chat templates', () {
      final stringTest = Template(
        '{% if content is string %}yes{% else %}no{% endif %}',
      );

      expect(stringTest.render({'content': 'foo'}), 'yes');
      expect(stringTest.render({'content': null}), 'no');
      expect(
        stringTest.render({
          'content': [1, 2, 3],
        }),
        'no',
      );
      expect(Template('{{ value[:3] }}').render({'value': 'hello'}), 'hel');
    });

    test(
      'a wrapper macro can call a recursive macro with a named argument',
      () {
        final template = Template('''
{%- macro format_value(value, label="Val") -%}
  {%- if value is sequence and value is not string -%}
    [{%- for item in value -%}
      {{ format_value(item, label=label) }}
    {%- endfor -%}]
  {%- else -%}
    {{ label }}: {{ value }}
  {%- endif -%}
{%- endmacro -%}
{%- macro format_parameters(value) -%}
  {{ format_value(value) }}
{%- endmacro -%}
{{ format_parameters(["test"]) }}
''');
        expect(template.render(), '[Val: test]');
      },
    );

    test('tojson applies a named indent to nested values', () {
      final result = Template('{{ data | tojson(indent=4) }}').render({
        'data': {
          'key': 'value',
          'list': [1, 2, 3],
        },
      });

      expect(result, contains('    "key": "value"'));
      expect(result, contains('    "list": [\n        1,'));
    });

    test('handles invalid template operations consistently', () {
      expect(
        Template('{{ list.split }}').render({
          'list': [1, 2, 3],
        }),
        '',
      );
      expect(
        Template(
          "{% if 'foo' in content %}yes{% else %}no{% endif %}",
        ).render({'content': null}),
        'no',
      );
    });
  });
}
