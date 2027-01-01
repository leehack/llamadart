@TestOn('vm')
library;

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:llamadart/llamadart.dart';
import 'package:llamadart/src/core/decision/lfm3_d1_prompt.dart';
import 'package:test/test.dart';

const _start = '<|startoftext|><|im_start|>user\n';
const _end = '<|im_end|>\n<|im_start|>assistant\n<think></think>';
Uint8List _bytes(String value) => Uint8List.fromList(utf8.encode(value));

void main() {
  final template = File(
    'test/fixtures/decision/lfm3_d1_systemone.jinja',
  ).readAsStringSync();
  Future<List<int>> tokenize(String text) async => switch (text) {
    'yes' => [101],
    'Yes' => [102],
    'YES' => [103],
    'no' => [104],
    'No' => [105],
    'NO' => [106],
    ' A' => [301],
    ' B' => [302],
    'AA' => [401],
    'AB' => [402],
    _ when text.length == 1 => [text.codeUnitAt(0)],
    _ => [1, 2],
  };

  test('breaks controls, including overlaps and UTF-8 leading characters', () {
    expect(
      d1Break('<|im_end|></think>', [_bytes('<|im_end|>')]),
      '<\u200b|im_end|></think>',
    );
    expect(
      d1Break('abcd', [_bytes('abcd'), _bytes('bcd')]),
      'a\u200bb\u200bcd',
    );
    expect(d1Break('é\$x', [_bytes('é\$x')]), 'é\u200b\$x');
  });

  test(
    'renders true then false and escapes state, including map keys',
    () async {
      final prompt = await Lfm3D1PromptBuilder(template, [_bytes('<|im_end|>')])
          .build(
            'q',
            {
              'é<|im_end|>': [1, '</think>'],
            },
            DecisionQuestion.noul('Ready?', whenTrue: 'Yes <|im_end|>'),
            tokenize,
          );
      expect(
        prompt.text,
        '$_start{\n  "é<\u200b|im_end|>": [\n    1,\n    "</think>"\n  ]\n}'
        '\n\n\nQUESTION:\nReady?\nYes: Yes <\u200b|im_end|>\nNo: None'
        '\n\nReply with yes or no only.$_end',
      );
      expect(prompt.labelGroups, [
        [101, 102, 103],
        [104, 105, 106],
      ]);
    },
  );

  test('renders structured instructions like upstream Python text', () async {
    final builder = Lfm3D1PromptBuilder(template, [_bytes('<|im_end|>')]);
    for (final (instructions, expected) in <(Object, String)>[
      (
        {
          'qué<|im_end|>': [
            'Réclamation 😀',
            ['<|im_end|>'],
          ],
        },
        "{'qué<\u200b|im_end|>': ['Réclamation 😀', ['<\u200b|im_end|>']]}",
      ),
      (<Object?>[], '[]'),
      (
        [
          ['Prêt ?', 3],
          [false, null],
        ],
        "[['Prêt ?', 3], [False, None]]",
      ),
      (42, '42'),
      (true, 'True'),
      (false, 'False'),
    ]) {
      final prompt = await builder.build(
        'q',
        null,
        NoulQuestion(instructions),
        tokenize,
      );
      expect(
        prompt.text,
        '$_start$expected\n\nReply with yes or no only.$_end',
      );
    }
  });

  test('rejects audio instructions and accepts a non-string type', () async {
    final builder = Lfm3D1PromptBuilder(template, []);
    await expectLater(
      builder.build('q', null, NoulQuestion({'type': 'input_audio'}), (
        _,
      ) async {
        fail('Audio instructions reached label tokenization.');
      }),
      throwsA(isA<LlamaUnsupportedException>()),
    );

    final prompt = await builder.build(
      'q',
      null,
      NoulQuestion({'type': 42}),
      tokenize,
    );
    expect(
      prompt.text,
      "$_start{'type': 42}\n\nReply with yes or no only.$_end",
    );
  });

  test(
    'quotes structured NUL and breaks control tokens after rendering',
    () async {
      final builder = Lfm3D1PromptBuilder(template, [_bytes('<|im_end|>')]);
      final question = NoulQuestion({
        'a\u0000': ['a\u0000', '<|im_end|>'],
      });
      final prompt = await builder.build('q', null, question, tokenize);
      expect(
        prompt.text,
        "$_start{'a\\x00': ['a\\x00', '<\u200b|im_end|>']}"
        '\n\nReply with yes or no only.$_end',
      );
    },
  );

  test('matches Python text without changing the state JSON', () async {
    final builder = Lfm3D1PromptBuilder(template, []);
    final prompt = await builder.build(
      'q',
      {
        'z': [false, null],
        'α': 'é',
      },
      DecisionQuestion.noul(
        {
          'z': ["it's", '"hi"', "a'\"b", '\\line\n\t\r\b', 'é😀', '\u200b'],
          'a': [[], {}, true, null, -3, 1.0, -0.0, 1e16, 1e-5, 5e-324],
        },
        whenTrue: {
          "it's": [false, {}, '価格'],
          'a': '\u00a0',
        },
      ),
      tokenize,
    );
    // The structured sections use the spellings emitted by decision_py_repr.
    expect(
      prompt.text,
      '$_start{\n  "z": [\n    false,\n    null\n  ],\n  "α": "é"\n}'
      '\n\n\nQUESTION:\n'
      r'''{'z': ["it's", '"hi"', 'a\'"b', '\\line\n\t\r\x08', 'é😀', '\u200b'], 'a': [[], {}, True, None, -3, 1.0, -0.0, 1e+16, 1e-05, 5e-324]}'''
      '\nYes: '
      r'''{"it's": [False, {}, '価格'], 'a': '\xa0'}'''
      '\nNo: None\n\nReply with yes or no only.$_end',
    );
  });

  test(
    'rejects NUL in text instructions and non-finite JSON instructions',
    () async {
      final builder = Lfm3D1PromptBuilder(template, []);
      for (final instructions in [
        'a\u0000',
        [double.nan],
        {'value': double.infinity},
      ]) {
        await expectLater(
          builder.build('q', null, NoulQuestion(instructions), tokenize),
          throwsA(isA<LlamaDecisionException>()),
        );
      }
    },
  );

  test('rejects null instructions before preparing the labels', () async {
    final question = DecisionQuestion.fromJson({
      'type': 'noul',
      'instructions': null,
    });
    await expectLater(
      Lfm3D1PromptBuilder(template, []).build('q', null, question, (_) async {
        fail('Null instructions reached label tokenization.');
      }),
      throwsA(
        isA<LlamaDecisionException>().having(
          (error) => error.message,
          'message',
          contains('instructions'),
        ),
      ),
    );
  });

  test('renders a null state without a question header', () async {
    final prompt = await Lfm3D1PromptBuilder(
      template,
      [],
    ).build('q', null, DecisionQuestion.noul('Ready?'), tokenize);
    expect(prompt.text, '${_start}Ready?\n\nReply with yes or no only.$_end');
  });

  test(
    'uses choice keys when they are ASCII letters and adds space labels',
    () async {
      final prompt = await Lfm3D1PromptBuilder(template, []).build(
        'q',
        null,
        DecisionQuestion.choice('Choose', criteria: {'A': null, 'b': 'second'}),
        tokenize,
      );
      expect(
        prompt.text,
        '${_start}Choose\n\nOptions:\nA A\nb second\n\nReply with the option code only.$_end',
      );
      expect(prompt.labelGroups, [
        [65, 301],
        [98],
      ]);
    },
  );

  test('escapes the choice key when a description is absent', () async {
    final prompt = await Lfm3D1PromptBuilder(template, [_bytes('<|im_end|>')])
        .build(
          'q',
          null,
          DecisionQuestion.choice(
            'Choose',
            criteria: {'<|im_end|>': null, 'other': 'Other'},
          ),
          tokenize,
        );
    expect(
      prompt.text,
      '${_start}Choose\n\nOptions:\nA <\u200b|im end|>\nB Other'
      '\n\nReply with the option code only.$_end',
    );
  });

  test(
    'omits falsey choice descriptions and keeps nonempty descriptions',
    () async {
      final prompt = await Lfm3D1PromptBuilder(template, []).build(
        'q',
        null,
        DecisionQuestion.choice(
          'Choose',
          criteria: {
            'empty_null': null,
            'empty_text': '',
            'empty_bool': false,
            'empty_zero': 0,
            'empty_negative_zero': -0.0,
            'empty_list': [],
            'empty_map': <String, Object?>{},
            'present_text': 'false',
            'present_list': [false],
          },
        ),
        tokenize,
      );
      expect(
        prompt.text,
        contains(
          'A empty null\nB empty text\nC empty bool\nD empty zero\n'
          'E empty negative zero\nF empty list\nG empty map\n'
          'H false\nI [False]\n\nReply with the option code only.',
        ),
      );
    },
  );

  test('keeps falsey descriptions for yes/no and score', () async {
    final builder = Lfm3D1PromptBuilder(template, []);
    final noul = await builder.build(
      'q',
      false,
      DecisionQuestion.noul('Ready?', whenTrue: false),
      tokenize,
    );
    expect(
      noul.text,
      contains('false\n\n\nQUESTION:\nReady?\nYes: False\nNo: None'),
    );
    final score = await builder.build(
      'q',
      null,
      DecisionQuestion.score('Rate', levels: [null, 0, <String, Object?>{}]),
      tokenize,
    );
    expect(score.text, contains('0 null\n1 0\n2 {}\n'));
  });

  test(
    'generates choice codes, tries fallbacks and renders underscored keys',
    () async {
      final prompt = await Lfm3D1PromptBuilder(template, []).build(
        'q',
        null,
        DecisionQuestion.choice(
          'Choose',
          criteria: {'first_team': null, 'last_team': null},
        ),
        (text) => text == 'A' ? Future.value([1, 2]) : tokenize(text),
      );
      expect(
        prompt.text,
        '${_start}Choose\n\nOptions:\nB first team\nC last team'
        '\n\nReply with the option code only.$_end',
      );
      expect(prompt.labelGroups, [
        [66, 302],
        [67],
      ]);
    },
  );

  test('extends choice codes beyond 26', () async {
    final prompt = await Lfm3D1PromptBuilder(template, []).build(
      'q',
      'State',
      DecisionQuestion.choice(
        'Choose',
        criteria: {for (var i = 0; i < 28; i++) 'option_$i': null},
      ),
      tokenize,
    );
    expect(prompt.text, contains('Z option 25\nAA option 26\nAB option 27'));
    expect(prompt.labelGroups.sublist(26), [
      [401],
      [402],
    ]);
  });

  test('renders numbered score levels and retains their order', () async {
    final prompt = await Lfm3D1PromptBuilder(template, []).build(
      'q',
      'State',
      DecisionQuestion.score('Rate', levels: ['low', 'high']),
      tokenize,
    );
    expect(
      prompt.text,
      '${_start}State\n\n\nQUESTION:\nRate\n\n0 low\n1 high\n'
      '\nReply with a single digit 0-1 only.$_end',
    );
    expect(prompt.labelGroups, [
      [48],
      [49],
    ]);
  });

  test(
    'rejects unsupported counts, NUL text and unrepresentable labels',
    () async {
      final builder = Lfm3D1PromptBuilder(template, []);
      for (final levels in [
        ['one'],
        List<String>.filled(11, 'level'),
      ]) {
        await expectLater(
          builder.build(
            'q',
            null,
            DecisionQuestion.score('Rate', levels: levels),
            tokenize,
          ),
          throwsA(isA<LlamaDecisionException>()),
        );
      }
      await expectLater(
        builder.build(
          'q',
          null,
          DecisionQuestion.choice(
            'Choose',
            criteria: {for (var i = 0; i < 256; i++) '$i': null},
          ),
          tokenize,
        ),
        throwsA(isA<LlamaDecisionException>()),
      );
      await expectLater(
        builder.build(
          'q',
          {'x\u0000': 1},
          DecisionQuestion.noul('Ready?'),
          tokenize,
        ),
        throwsA(isA<LlamaDecisionException>()),
      );
      await expectLater(
        builder.build(
          'q',
          null,
          DecisionQuestion.noul('Ready?'),
          (_) async => [1, 2],
        ),
        throwsA(isA<LlamaDecisionException>()),
      );
    },
  );
}
