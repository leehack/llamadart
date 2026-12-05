import 'dart:convert';
import 'dart:math';

import 'package:llamadart/llamadart.dart';
import 'package:llamadart/src/core/grammar/json_schema_converter.dart';
import 'package:test/test.dart';

import '../../../../support/gbnf_recognizer.dart';

bool _parseAccepts(Map<String, dynamic> schema, String json) {
  final output = LlamaStructuredOutput<Object?>.jsonValueSchema(
    schema: schema,
    decoder: (value) => value,
  );
  try {
    output.parse(json);
    return true;
  } on LlamaInferenceException {
    return false;
  }
}

void main() {
  group('LlamaStructuredOutput', () {
    test(
      'string length property: grammar and parse agree across Unicode alphabets',
      () {
        const alphabets = <(String, List<String>, bool)>[
          ('ASCII', ['a', ' ', r'\"', r'\n', r'\\', r'\t'], true),
          (
            'BMP',
            [
              'é',
              '한',
              r'\u00e9',
              r'\u00E9',
              r'\u0000',
              r'\uA000',
              r'\ua000',
              r'\uCFFF',
              r'\ucfff',
              r'\uD000',
              r'\ud000',
              r'\uD7FF',
              r'\ud7ff',
              r'\uE000',
              r'\ue000',
              r'\uFFFF',
              r'\uffff',
            ],
            true,
          ),
          ('literal astral', ['😀', '𐐷', '\u{10000}', '\u{10FFFF}'], true),
          (
            'escaped pairs',
            [
              r'\uD83D\uDE00',
              r'\ud83d\ude00',
              r'\uD83D\ude00',
              r'\ud83d\uDE00',
              r'\uD800\uDC00',
              r'\ud800\udc00',
              r'\uD900\uDD00',
              r'\uDA00\uDE00',
              r'\uDBFF\uDFFF',
              r'\udbff\udfff',
            ],
            true,
          ),
          (
            'mixed valid',
            ['a', 'é', r'\uD7FF', '😀', r'\uD83D\uDE00', r'\ud800\udc00'],
            true,
          ),
          // Keep high-only and low-only separate so concatenation cannot form a
          // valid high+low surrogate pair.
          (
            'lone-surrogate escapes (high)',
            [r'\uD800', r'\ud800', r'\uD83D', r'\uDBFF', r'\udbff'],
            false,
          ),
          (
            'lone-surrogate escapes (low)',
            [r'\uDC00', r'\udc00', r'\uDE00', r'\uDFFF', r'\udfff'],
            false,
          ),
        ];

        final mismatches = <String>[];
        final grammarParseMismatches = <String, int>{};
        for (final (label, alphabet, validAlphabet) in alphabets) {
          final random = Random(20261205);
          for (var i = 0; i < 60; i++) {
            final a = random.nextInt(4);
            final b = a + random.nextInt(4);
            final shape = i % 3;
            final schema = <String, dynamic>{
              'type': 'string',
              if (shape != 2) 'minLength': a,
              if (shape != 1) 'maxLength': b,
            };
            final min = shape == 2 ? 0 : a;
            final max = shape == 1 ? null : b;
            final grammar = GbnfRecognizer(JsonSchemaConverter.convert(schema));
            final lengths = <int>{
              0,
              if (a > 0) a - 1,
              a,
              a + 1,
              if (b > 0) b - 1,
              b,
              b + 1,
            };
            for (final n in lengths) {
              final json =
                  '"${[for (var k = 0; k < n; k++) alphabet[random.nextInt(alphabet.length)]].join()}"';
              final gOk = grammar.accepts(json);
              final pOk = _parseAccepts(schema, json);
              final expected =
                  (n == 0 || validAlphabet) &&
                  n >= min &&
                  (max == null || n <= max);
              if (gOk != pOk) {
                grammarParseMismatches.update(
                  label,
                  (count) => count + 1,
                  ifAbsent: () => 1,
                );
              }
              if (gOk != pOk || gOk != expected || pOk != expected) {
                mismatches.add(
                  '[$label] $schema n=$n $json: grammar=$gOk parse=$pOk expected=$expected',
                );
              }
            }
          }
        }

        const mixedInvalid = [
          r'"\uDC00\uD800"',
          r'"\uD800a"',
          r'"\uD800\u0061"',
          r'"\uD800\uD7FF"',
          r'"\uD800\uE000"',
          r'"\uD800\uD800"',
          r'"\uD83D\uDE00\uD800"',
          r'"\uDC00\uD83D\uDE00"',
        ];
        for (final schema in const <Map<String, dynamic>>[
          {'type': 'string'},
          {'type': 'string', 'minLength': 1, 'maxLength': 4},
        ]) {
          final grammar = GbnfRecognizer(JsonSchemaConverter.convert(schema));
          for (final json in mixedInvalid) {
            if (grammar.accepts(json) || _parseAccepts(schema, json)) {
              mismatches.add('[mixed-invalid] $schema $json accepted');
            }
          }
        }

        expect(
          mismatches.take(12).toList(),
          isEmpty,
          reason:
              '${mismatches.length} failures, '
              'grammar/parse mismatches by alphabet: $grammarParseMismatches',
        );
      },
    );

    for (final (schema, json, accepted) in [
      (
        {'type': 'string', 'minLength': 1, 'maxLength': 1},
        r'"\uD83D\uDE00"',
        true,
      ),
      ({'type': 'string', 'minLength': 2}, r'"\uD83D\uDE00"', false),
      ({'type': 'string'}, r'"\uD800"', false),
      ({'type': 'string'}, r'"\uDFFF"', false),
    ]) {
      test('escaped string $json with $schema is accepted = $accepted', () {
        final grammar = GbnfRecognizer(JsonSchemaConverter.convert(schema));
        expect(grammar.accepts(json), accepted);
        expect(_parseAccepts(schema, json), accepted);
      });
    }

    for (final (bound, value, accepted) in [
      ('maxLength', '😀a', true),
      ('maxLength', '😀ab', false),
      ('minLength', '😀a', true),
      ('minLength', '😀', false),
    ]) {
      test('astral string length: $bound accepts $value = $accepted', () {
        final schema = {'type': 'string', bound: 2};
        final output = LlamaStructuredOutput<Object?>.jsonValueSchema(
          schema: schema,
          decoder: (json) => json,
        );
        final grammar = GbnfRecognizer(JsonSchemaConverter.convert(schema));
        final json = jsonEncode(value);

        expect(grammar.accepts(json), accepted);
        if (accepted) {
          expect(output.parse(json), value);
        } else {
          expect(
            () => output.parse(json),
            throwsA(isA<LlamaInferenceException>()),
          );
        }
      });
    }

    for (final keyword in ['enum', 'const']) {
      test('accepts an exact $keyword string with an unpaired surrogate', () {
        const literal = 'x\uDC00';
        final schema = {
          'type': 'string',
          keyword: keyword == 'enum' ? [literal, 'ok'] : literal,
        };
        final output = LlamaStructuredOutput<Object?>.jsonValueSchema(
          schema: schema,
          decoder: (json) => json,
        );
        final grammar = GbnfRecognizer(JsonSchemaConverter.convert(schema));

        expect(grammar.accepts(jsonEncode(literal)), isTrue);
        expect(output.parse(r'"x\udc00"'), literal);
        expect(
          () => output.parse(r'"x\udc01"'),
          throwsA(isA<LlamaInferenceException>()),
        );
      });
    }

    for (final (name, schema, document) in <(String, Object, String)>[
      (
        'allOf enum',
        {
          'type': 'string',
          'allOf': [
            {
              'enum': ['x\uDC00', 'ok'],
            },
          ],
        },
        r'"x\udc00"',
      ),
      (
        'typed allOf enum',
        {
          'type': 'string',
          'allOf': [
            {
              'type': 'string',
              'enum': ['x\uDC00'],
            },
          ],
        },
        r'"x\udc00"',
      ),
      (
        'allOf enum intersection',
        {
          'type': 'string',
          'allOf': [
            {
              'enum': ['x\uDC00', 'ok'],
            },
            {
              'enum': ['x\uDC00'],
            },
          ],
        },
        r'"x\udc00"',
      ),
      (
        r'allOf $ref enum',
        {
          'type': 'string',
          'allOf': [
            {r'$ref': r'#/$defs/literal'},
          ],
          r'$defs': {
            'literal': {
              'enum': ['x\uDC00', 'ok'],
            },
          },
        },
        r'"x\udc00"',
      ),
      (
        'property allOf enum',
        {
          'type': 'object',
          'properties': {
            'a': {
              'type': 'string',
              'allOf': [
                {
                  'enum': ['x\uDC00'],
                },
              ],
            },
          },
        },
        r'{"a":"x\udc00"}',
      ),
    ]) {
      test('accepts an exact $name literal with an unpaired surrogate', () {
        final jsonSchema = Map<String, dynamic>.from(schema as Map);
        final output = LlamaStructuredOutput<Object?>.jsonValueSchema(
          schema: jsonSchema,
          decoder: (json) => json,
        );
        final grammar = GbnfRecognizer(JsonSchemaConverter.convert(jsonSchema));

        expect(grammar.accepts(document), isTrue);
        expect(output.parse(document), jsonDecode(document));
        final other = document.replaceFirst('udc00', 'udc01');
        expect(grammar.accepts(other), isFalse);
        expect(
          () => output.parse(other),
          throwsA(isA<LlamaInferenceException>()),
        );
      });
    }

    test(
      'rejects an unpaired surrogate matching only another branch literal',
      () {
        final schema = <String, dynamic>{
          'anyOf': [
            {
              'type': 'string',
              'enum': ['ok'],
            },
            {
              'type': 'string',
              'allOf': [
                {
                  'enum': ['x\uDC00', 'ok'],
                },
              ],
            },
            {'type': 'string', 'maxLength': 3},
          ],
        };
        final output = LlamaStructuredOutput<Object?>.jsonValueSchema(
          schema: schema,
          decoder: (json) => json,
        );

        expect(output.parse(r'"x\udc00"'), 'x\uDC00');
        expect(
          () => output.parse(r'"y\udc00"'),
          throwsA(isA<LlamaInferenceException>()),
        );
      },
    );

    test('builds responseFormat and decodes typed object output', () {
      final output = LlamaStructuredOutput<_Contact>.jsonSchema(
        name: 'contact',
        schema: const {
          'type': 'object',
          'properties': {
            'name': {'type': 'string'},
            'email': {'type': 'string'},
          },
          'required': ['name', 'email'],
          'additionalProperties': false,
        },
        decoder: _Contact.fromJson,
      );

      expect(output.responseFormat['type'], 'json_schema');
      expect(output.responseFormat['json_schema']['name'], 'contact');

      final contact = output.parse(
        '{"name":"Ada Lovelace","email":"ada@example.com"}',
      );

      expect(contact.name, 'Ada Lovelace');
      expect(contact.email, 'ada@example.com');
    });

    test('accepts JSON Schema annotation metadata', () {
      final output = LlamaStructuredOutput<Map<String, dynamic>>.jsonSchema(
        schema: const {
          r'$schema': 'https://json-schema.org/draft/2020-12/schema',
          r'$id': 'https://example.com/contact.schema.json',
          r'$comment': 'Annotations are ignored by constrained decoding.',
          'title': 'Contact',
          'description': 'Extracted contact fields.',
          'type': 'object',
          'properties': {
            'name': {
              'title': 'Name',
              'description': 'Display name.',
              'type': 'string',
              'default': 'Unknown',
              'examples': ['Ada Lovelace'],
            },
          },
          'required': ['name'],
          'additionalProperties': false,
          'readOnly': true,
          'writeOnly': false,
          'deprecated': false,
        },
        decoder: (json) => json,
      );

      expect(output.parse('{"name":"Ada Lovelace"}'), {'name': 'Ada Lovelace'});
      expect(
        output.responseFormat['json_schema']['schema']['properties']['name'],
        containsPair('description', 'Display name.'),
      );
    });

    test('accepts annotation-only siblings on ref schemas', () {
      final output = LlamaStructuredOutput<Map<String, dynamic>>.jsonSchema(
        schema: const {
          'type': 'object',
          'properties': {
            'contact': {
              r'$ref': '#/\$defs/contact',
              'title': 'Contact',
              'description': 'Reference annotations are ignored.',
              r'$comment': 'Safe alongside ref.',
            },
          },
          'required': ['contact'],
          r'$defs': {
            'contact': {
              'type': 'object',
              'properties': {
                'name': {'type': 'string'},
              },
              'required': ['name'],
              'additionalProperties': false,
            },
          },
        },
        decoder: (json) => json,
      );

      expect(output.parse('{"contact":{"name":"Ada Lovelace"}}'), {
        'contact': {'name': 'Ada Lovelace'},
      });
    });

    test('rejects validation siblings on ref schemas', () {
      expect(
        () => LlamaStructuredOutput<Map<String, dynamic>>.jsonSchema(
          schema: const {
            'type': 'object',
            'properties': {
              'contact': {r'$ref': '#/\$defs/contact', 'type': 'object'},
            },
            r'$defs': {
              'contact': {'type': 'object'},
            },
          },
          decoder: (json) => json,
        ),
        throwsA(
          isA<LlamaUnsupportedException>().having(
            (error) => error.message,
            'message',
            contains(r'$ref cannot be combined'),
          ),
        ),
      );
    });

    test('rejects schema that cannot be represented safely', () {
      expect(
        () => LlamaStructuredOutput<List<Object?>>.jsonValueSchema(
          schema: const {
            'type': 'array',
            'items': {'type': 'string'},
            'minItems': 2,
            'maxItems': 1,
          },
          decoder: (value) => value as List<Object?>,
        ),
        throwsA(
          isA<LlamaUnsupportedException>().having(
            (error) => error.message,
            'message',
            contains('Unsupported structured JSON schema'),
          ),
        ),
      );
    });

    for (final testCase in const [
      (
        name: 'minimum',
        keyword: 'minimum',
        schema: {
          'type': 'object',
          'properties': {
            'age': {'type': 'number', 'minimum': 0},
          },
        },
      ),
      (
        name: 'pattern',
        keyword: 'pattern',
        schema: {'type': 'string', 'pattern': r'^\w+$'},
      ),
      (
        name: 'format',
        keyword: 'format',
        schema: {'type': 'string', 'format': 'email'},
      ),
      (
        name: 'uniqueItems',
        keyword: 'uniqueItems',
        schema: {
          'type': 'array',
          'items': {'type': 'string'},
          'uniqueItems': true,
        },
      ),
    ]) {
      test('rejects unsupported schema keyword ${testCase.name}', () {
        expect(
          () => LlamaStructuredOutput<Object?>.jsonValueSchema(
            schema: testCase.schema,
            decoder: (value) => value,
          ),
          throwsA(
            isA<LlamaUnsupportedException>()
                .having(
                  (error) => error.message,
                  'message',
                  contains('Unsupported structured JSON schema'),
                )
                .having(
                  (error) => error.message,
                  'message',
                  contains(testCase.keyword),
                ),
          ),
        );
      });
    }

    for (final testCase in const [
      (name: 'primitive', schema: {'type': 'string'}),
      (
        name: 'array',
        schema: {
          'type': 'array',
          'items': {'type': 'string'},
        },
      ),
    ]) {
      test('rejects ${testCase.name} root schema in jsonSchema', () {
        expect(
          () => LlamaStructuredOutput<Map<String, dynamic>>.jsonSchema(
            schema: testCase.schema,
            decoder: (json) => json,
          ),
          throwsA(
            isA<LlamaUnsupportedException>()
                .having(
                  (error) => error.message,
                  'message',
                  contains('requires a JSON object root schema'),
                )
                .having(
                  (error) => error.message,
                  'message',
                  contains('LlamaStructuredOutput.jsonValueSchema'),
                ),
          ),
        );
      });
    }

    test('decodes primitive jsonValueSchema output', () {
      final output = LlamaStructuredOutput<String>.jsonValueSchema(
        schema: const {
          'type': 'string',
          'enum': ['bug', 'feature'],
        },
        decoder: (value) => value as String,
      );

      expect(output.parse('"bug"'), 'bug');
    });

    test('decodes array jsonValueSchema output', () {
      final output = LlamaStructuredOutput<List<String>>.jsonValueSchema(
        schema: const {
          'type': 'array',
          'items': {'type': 'string'},
          'minItems': 1,
        },
        decoder: (value) => (value as List).cast<String>(),
      );

      expect(output.parse('["red","blue"]'), ['red', 'blue']);
    });

    test('rejects malformed final JSON output', () {
      final output = LlamaStructuredOutput<Map<String, dynamic>>.jsonObject(
        decoder: (json) => json,
      );

      expect(
        () => output.parse('not json'),
        throwsA(
          isA<LlamaInferenceException>().having(
            (error) => error.message,
            'message',
            contains('Malformed structured JSON output'),
          ),
        ),
      );
    });

    test('rejects final JSON that does not match schema', () {
      final output = LlamaStructuredOutput<Map<String, dynamic>>.jsonSchema(
        schema: const {
          'type': 'object',
          'properties': {
            'ok': {'type': 'boolean'},
          },
          'required': ['ok'],
          'additionalProperties': false,
        },
        decoder: (json) => json,
      );

      expect(
        () => output.parse('{"ok":"yes"}'),
        throwsA(
          isA<LlamaInferenceException>().having(
            (error) => error.details,
            'details',
            contains(r'$.ok must be a boolean'),
          ),
        ),
      );
    });

    test('collects streamed chunks before final validation', () async {
      final output = LlamaStructuredOutput<Map<String, dynamic>>.jsonSchema(
        schema: const {
          'type': 'object',
          'properties': {
            'ok': {'type': 'boolean'},
          },
          'required': ['ok'],
        },
        decoder: (json) => json,
      );

      final result = await Stream.fromIterable([
        _chunk('{"ok":'),
        _chunk('true}'),
      ]).parseStructuredJson(output);

      expect(result, {'ok': true});
    });

    test('streams annotation-only and annotated allOf schemas', () async {
      final any = LlamaStructuredOutput<Object?>.jsonValueSchema(
        schema: const {'description': 'Anything'},
        decoder: (value) => value,
      );
      expect(
        await Stream.fromIterable([
          _chunk('[1,'),
          _chunk('"a"]'),
        ]).parseStructuredJson(any),
        [1, 'a'],
      );
      expect(
        await Stream.fromIterable([
          _chunk('nu'),
          _chunk('ll'),
        ]).parseStructuredJson(any),
        isNull,
      );
      await expectLater(
        Stream.fromIterable([_chunk('[1,')]).parseStructuredJson(any),
        throwsA(isA<LlamaInferenceException>()),
      );

      final merged = LlamaStructuredOutput<Map<String, dynamic>>.jsonSchema(
        schema: const {
          'allOf': [
            {'description': 'Base'},
            {
              'type': 'object',
              'properties': {
                'ok': {'type': 'boolean'},
              },
            },
          ],
        },
        decoder: (json) => json,
      );
      expect(
        await Stream.fromIterable([
          _chunk('{"ok":'),
          _chunk('true}'),
        ]).parseStructuredJson(merged),
        {'ok': true},
      );
      await expectLater(
        Stream.fromIterable([
          _chunk('{"ok":'),
          _chunk('1}'),
        ]).parseStructuredJson(merged),
        throwsA(isA<LlamaInferenceException>()),
      );
    });
  });
}

class _Contact {
  const _Contact({required this.name, required this.email});

  final String name;
  final String email;

  static _Contact fromJson(Map<String, dynamic> json) {
    return _Contact(
      name: json['name'] as String,
      email: json['email'] as String,
    );
  }
}

LlamaCompletionChunk _chunk(String content) {
  return LlamaCompletionChunk(
    id: 'chunk',
    object: 'chat.completion.chunk',
    created: 0,
    model: 'test',
    choices: [
      LlamaCompletionChunkChoice(
        index: 0,
        delta: LlamaCompletionChunkDelta(content: content),
      ),
    ],
  );
}
