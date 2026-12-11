@TestOn('vm')
library;

import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:llamadart/llamadart.dart';
import 'package:llamadart/src/core/engine/chat_completion_stream_parser.dart';
import 'package:llamadart/src/core/template/handlers/k2_horizon_handler.dart';
import 'package:test/test.dart';

import '../../../support/framed_json_response.dart';
import '../../../support/gbnf_recognizer.dart';

const _think = '</ifm|think>';
const _fast = '</ifm|think_fast>';
const _faster = '</ifm|think_faster>';
const _open = '<ifm|tool_calls>';
const _close = '</ifm|tool_calls>';
const _json = '{"answer":42}';

final _fixture = File(
  'test/fixtures/llama_cpp_templates/IFM-K2-Horizon.jinja',
).readAsStringSync();

const _schema = {
  'type': 'json_schema',
  'json_schema': {
    'schema': {
      'type': 'object',
      'properties': {
        'answer': {'type': 'integer'},
      },
      'required': ['answer'],
      'additionalProperties': false,
    },
  },
};

Map<String, dynamic> _stringSchema({bool root = false}) => {
  'type': 'json_schema',
  'json_schema': {
    'schema': root
        ? {'type': 'string'}
        : {
            'type': 'object',
            'properties': {
              'answer': {'type': 'string'},
            },
            'required': ['answer'],
            'additionalProperties': false,
          },
  },
};

final _special = ToolDefinition(
  name: 'special_function',
  description: 'Handle an integer.',
  parameters: [ToolParam.integer('arg1', required: true)],
);
final _note = ToolDefinition(
  name: 'save_note',
  description: 'Save a note.',
  parameters: [ToolParam.string('text', required: true)],
);
final _emptyArgs = ToolDefinition(
  name: 'empty_args',
  description: 'No arguments.',
  parameters: const [],
);
final _getTime = ToolDefinition(
  name: 'get_time',
  description: 'Time in a city.',
  parameters: [ToolParam.string('city', required: true)],
);
final _twoReqFourOpt = ToolDefinition(
  name: 'tool_2req_4opt',
  description: 'Two required, four optional.',
  parameters: [
    ToolParam.string('req1', required: true),
    ToolParam.integer('req2', required: true),
    ToolParam.string('opt1'),
    ToolParam.integer('opt2'),
    ToolParam.string('opt3'),
    ToolParam.integer('opt4'),
  ],
);
final _rich = ToolDefinition(
  name: 'configure',
  description: 'Typed arguments.',
  parameters: [
    ToolParam.object(
      'meta',
      required: true,
      properties: [ToolParam.string('k', required: true)],
    ),
    ToolParam.array('tags', itemType: ToolParam.string('item')),
    ToolParam.boolean('verbose'),
    ToolParam.number('ratio'),
    ToolParam.enumType('mode', values: ['fast', 'slow']),
  ],
);

/// As llama.cpp's `string_union_tool`: a request refuses a canonical JSON
/// Schema tool for this format, so only the handler takes it.
final _union = ToolDefinition.fromJsonSchema(
  name: 'set_union',
  description: 'Unions with string.',
  schema: {
    'type': 'object',
    'properties': {
      'value': {
        'type': ['string', 'object'],
      },
      'amount': {
        'type': ['string', 'integer'],
      },
    },
    'required': ['value', 'amount'],
  },
);

String _xml(String name, [Map<String, String> arguments = const {}]) =>
    '<ifm|tool_call>$name\n'
    '${arguments.entries.map((e) => '<ifm|arg_key>${e.key}</ifm|arg_key>\n'
        '<ifm|arg_value>${e.value}</ifm|arg_value>\n').join()}'
    '</ifm|tool_call>';

String _section(List<String> calls) => '$_open\n${calls.join('\n')}\n$_close';

LlamaChatTemplateResult _render({
  bool enableThinking = true,
  List<ToolDefinition>? tools,
  ToolChoice toolChoice = ToolChoice.auto,
  bool parallel = false,
  Map<String, dynamic>? responseFormat,
  Map<String, dynamic>? kwargs,
  List<LlamaChatMessage>? messages,
  bool addAssistant = true,
}) => ChatTemplateEngine.render(
  templateSource: _fixture,
  messages:
      messages ??
      const [LlamaChatMessage.fromText(role: LlamaChatRole.user, text: 'Hi')],
  metadata: const {},
  tools: tools,
  toolChoice: toolChoice,
  parallelToolCalls: parallel,
  enableThinking: enableThinking,
  responseFormat: responseFormat,
  chatTemplateKwargs: kwargs,
  addAssistant: addAssistant,
);

/// Whether [rendered]'s grammar takes [output]: all of it when eager, and
/// from the first trigger when lazy.
bool _accepts(LlamaChatTemplateResult rendered, String output) {
  final recognizer = GbnfRecognizer(rendered.grammar!);
  var input = output;
  if (rendered.grammarLazy) {
    final at = output.indexOf(rendered.grammarTriggers.single.value);
    if (at < 0) return false;
    input = output.substring(at);
  }
  return recognizer.accepts(input);
}

/// Grammar accepts [output], the parse is exact, and the stream equals the
/// parse at every two-chunk split and per character.
Future<void> _roundTrip(
  LlamaChatTemplateResult rendered,
  String output, {
  required String content,
  String reasoning = '',
  List<ToolDefinition>? tools,
  List<String> calls = const [],
  bool accepted = true,
}) async {
  if (rendered.grammar != null) {
    expect(_accepts(rendered, output), accepted, reason: 'grammar: $output');
  }
  await expectFramedReplyRoundTrip(
    rendered,
    output,
    content: content,
    reasoning: reasoning,
    tools: tools,
    calls: calls,
    acceptedByGrammar: false,
  );
}

/// Every proper prefix parses to a prefix of the final result.
void _expectPrefixMonotonic(
  LlamaChatTemplateResult rendered,
  String output, {
  List<ToolDefinition>? tools,
}) {
  final parsed = ChatTemplateEngine.parseRendered(
    rendered,
    output,
    parseToolCalls: tools != null,
    tools: tools,
  );
  for (var at = 0; at < output.length; at++) {
    final partial = ChatTemplateEngine.parseRendered(
      rendered,
      output.substring(0, at),
      isPartial: true,
      parseToolCalls: tools != null,
      tools: tools,
    );
    expect(
      parsed.content.startsWith(partial.content.trimRight()),
      isTrue,
      reason: 'content at $at: "${partial.content}" vs "${parsed.content}"',
    );
    expect(
      (parsed.reasoningContent ?? '').startsWith(
        (partial.reasoningContent ?? '').trimRight(),
      ),
      isTrue,
      reason: 'reasoning at $at: "${partial.reasoningContent}"',
    );
    expect(
      partial.toolCalls.length,
      lessThanOrEqualTo(parsed.toolCalls.length),
      reason: 'calls at $at',
    );
  }
}

List<String> _callsOf(ChatParseResult parsed) => [
  for (final call in parsed.toolCalls)
    '${call.function?.name} ${call.function?.arguments}',
];

void main() {
  group('upstream chat parser cases', () {
    const thoughts = "I'm\nthinking";
    const answer = "Hello, world!\nWhat's up?";
    final call = _section([
      _xml('special_function', {'arg1': '1'}),
    ]);
    const callResult = ['special_function {"arg1":1}'];

    test('thought and answer, at every effort and closer', () async {
      for (final (kwargs, closers) in [
        (null, [_think]),
        ({'reasoning_effort': 'medium'}, [_fast, _think]),
        ({'reasoning_effort': 'low'}, [_faster, _think]),
      ]) {
        for (final closer in closers) {
          for (final tools in [
            null,
            [_special],
          ]) {
            await _roundTrip(
              _render(kwargs: kwargs, tools: tools),
              '$thoughts$closer$answer',
              content: answer,
              reasoning: thoughts,
              tools: tools,
              accepted: false,
            );
          }
        }
      }
    });

    test('an unclosed thought is reasoning', () async {
      await _roundTrip(_render(), thoughts, content: '', reasoning: thoughts);
    });

    test('calls in xml, xml_typed and json after the thought', () async {
      final typed = _section([
        '<ifm|tool_call>special_function\n'
            '<ifm|arg_key>arg1</ifm|arg_key>\n'
            '<ifm|arg_type>integer</ifm|arg_type>\n'
            '<ifm|arg_value>1</ifm|arg_value>\n'
            '</ifm|tool_call>',
      ]);
      const json =
          '$_open\n<ifm|tool_call>{"name": "special_function", '
          '"arguments": {"arg1": 1}}</ifm|tool_call>\n$_close';
      for (final (kwargs, output) in [
        (null, call),
        ({'reasoning_effort': 'medium'}, call),
        ({'tool_call_format': 'xml_typed'}, typed),
        // The models leave the type out even when asked for it.
        ({'tool_call_format': 'xml_typed'}, call),
        ({'tool_call_format': 'json'}, json),
      ]) {
        for (final choice in [ToolChoice.auto, ToolChoice.required]) {
          await _roundTrip(
            _render(kwargs: kwargs, tools: [_special], toolChoice: choice),
            '$thoughts$_think$output',
            content: '',
            reasoning: thoughts,
            tools: [_special],
            calls: callResult,
          );
        }
      }
      // xml takes no type element; the parse reads it all the same.
      final xml = _render(tools: [_special]);
      expect(_accepts(xml, '$thoughts$_think$typed'), isFalse);
      await _roundTrip(
        xml,
        '$thoughts$_think$typed',
        content: '',
        reasoning: thoughts,
        tools: [_special],
        calls: callResult,
        accepted: false,
      );
    });

    test('a section that opens inside an unclosed thought ends it', () async {
      for (final kwargs in [
        null,
        {'reasoning_effort': 'medium'},
      ]) {
        await _roundTrip(
          _render(kwargs: kwargs, tools: [_special]),
          '$thoughts$call',
          content: '',
          reasoning: thoughts,
          tools: [_special],
          calls: callResult,
        );
      }
      // The eager grammar makes the model close the thought first.
      expect(
        _accepts(
          _render(tools: [_special], toolChoice: ToolChoice.required),
          '$thoughts$call',
        ),
        isFalse,
      );
    });

    test('no arguments, parallel calls, and required arguments in any '
        'order', () async {
      await _roundTrip(
        _render(tools: [_emptyArgs]),
        '$_think${_section([_xml('empty_args')])}',
        content: '',
        tools: [_emptyArgs],
        calls: ['empty_args {}'],
      );
      final cities = _section([
        _xml('get_time', {'city': 'Paris'}),
        _xml('get_time', {'city': 'Rome'}),
      ]);
      for (final choice in [ToolChoice.auto, ToolChoice.required]) {
        await _roundTrip(
          _render(tools: [_getTime], parallel: true, toolChoice: choice),
          '$_think$cities',
          content: '',
          tools: [_getTime],
          calls: ['get_time {"city":"Paris"}', 'get_time {"city":"Rome"}'],
        );
        // Without parallel calls the grammar takes one; the parse still
        // returns what a model wrote.
        await _roundTrip(
          _render(tools: [_getTime], toolChoice: choice),
          '$_think$cities',
          content: '',
          tools: [_getTime],
          calls: ['get_time {"city":"Paris"}', 'get_time {"city":"Rome"}'],
          accepted: false,
        );
      }
      await _roundTrip(
        _render(tools: [_twoReqFourOpt]),
        '$_think${_section([
          _xml('tool_2req_4opt', {'req2': '7', 'req1': 'hello'}),
        ])}',
        content: '',
        tools: [_twoReqFourOpt],
        calls: ['tool_2req_4opt {"req2":7,"req1":"hello"}'],
      );
      await _roundTrip(
        _render(tools: [_twoReqFourOpt]),
        '$_think${_section([
          // An optional argument may repeat; the last value is kept.
          _xml('tool_2req_4opt', {'req1': 'a', 'req2': '7', 'opt4': '2', 'opt1': 'x'}).replaceFirst('</ifm|tool_call>', '<ifm|arg_key>opt4</ifm|arg_key>\n'
              '<ifm|arg_value>3</ifm|arg_value>\n</ifm|tool_call>'),
        ])}',
        content: '',
        tools: [_twoReqFourOpt],
        calls: ['tool_2req_4opt {"req1":"a","req2":7,"opt4":3,"opt1":"x"}'],
      );
    });

    test('union-typed values (handler only)', () {
      final handler = K2HorizonHandler();
      for (final value in [
        'true',
        '42',
        'null',
        '[]',
        '"quoted"',
        '{not valid json',
      ]) {
        final parsed = handler.parseWithTools(
          '$_think${_section([
            _xml('set_union', {'value': value, 'amount': '42'}),
          ])}',
          tools: [_union],
          thinkingForcedOpen: true,
        );
        expect(parsed.toolCalls.single.function?.name, 'set_union');
        expect(
          ChatTemplateEngine.parse(
            ChatFormat.k2Horizon.index,
            '$_think${_section([
              _xml('set_union', {'value': value, 'amount': '42'}),
            ])}',
            tools: [_union],
            thinkingForcedOpen: true,
          ).toolCalls.single.function?.arguments,
          parsed.toolCalls.single.function?.arguments,
        );
        expect(
          parsed.toolCalls.single.function?.arguments,
          '{"value":${_encode(value)},"amount":42}',
        );
      }
      final parsed = handler.parseWithTools(
        '$_think${_section([
          _xml('set_union', {'value': '{"a": 1}', 'amount': '2 dollars'}),
        ])}',
        tools: [_union],
        thinkingForcedOpen: true,
      );
      expect(
        parsed.toolCalls.single.function?.arguments,
        '{"value":{"a":1},"amount":"2 dollars"}',
      );
    });

    test('a required call, and an answer with tools declared', () async {
      await _roundTrip(
        _render(tools: [_special], toolChoice: ToolChoice.required),
        '$thoughts$_think$call',
        content: '',
        reasoning: thoughts,
        tools: [_special],
        calls: callResult,
      );
      await _roundTrip(
        _render(tools: [_special]),
        '$thoughts$_think$answer',
        content: answer,
        reasoning: thoughts,
        tools: [_special],
        accepted: false,
      );
    });

    test('a response schema after the thought', () async {
      for (final (kwargs, closers) in [
        (null, [_think]),
        ({'reasoning_effort': 'medium'}, [_fast, _think]),
        ({'reasoning_effort': 'low'}, [_faster, _think]),
      ]) {
        final rendered = _render(kwargs: kwargs, responseFormat: _schema);
        for (final closer in closers) {
          await _roundTrip(
            rendered,
            'Let me calculate.$closer$_json',
            content: _json,
            reasoning: 'Let me calculate.',
          );
        }
      }
    });
  });

  group('grammars', () {
    String xmlCall(String value) =>
        '$_think${_section([
          _xml('special_function', {'arg1': value}),
        ])}';

    test('rejections', () {
      for (final choice in [ToolChoice.auto, ToolChoice.required]) {
        final rendered = _render(
          tools: [_special, _twoReqFourOpt],
          toolChoice: choice,
        );
        expect(_accepts(rendered, xmlCall('1')), isTrue);
        for (final output in [
          // Unknown tool.
          '$_think${_section([
            _xml('unknown', {'arg1': '1'}),
          ])}',
          // Wrong JSON type.
          xmlCall('"one"'),
          xmlCall('1.5'),
          // Missing required argument.
          '$_think${_section([_xml('special_function')])}',
          '$_think${_section([
            _xml('tool_2req_4opt', {'req1': 'a'}),
          ])}',
          // A required argument twice.
          '$_think${_section([
            _xml('tool_2req_4opt', {'req1': 'a', 'req2': '1'}).replaceFirst('</ifm|tool_call>', '<ifm|arg_key>req1</ifm|arg_key>\n<ifm|arg_value>b</ifm|arg_value>\n</ifm|tool_call>'),
          ])}',
          // An undeclared argument.
          '$_think${_section([
            _xml('special_function', {'arg1': '1', 'x': '2'}),
          ])}',
          // A second call without parallelToolCalls.
          '$_think${_section([
            _xml('special_function', {'arg1': '1'}),
            _xml('special_function', {'arg1': '2'}),
          ])}',
          // An empty section, a json call in xml, text after the section.
          '$_think$_open\n$_close',
          '$_think$_open\n<ifm|tool_call>{"name": "special_function", '
              '"arguments": {"arg1": 1}}</ifm|tool_call>\n$_close',
          '${xmlCall('1')} trailing',
          // No line break after the name.
          '$_think$_open<ifm|tool_call>special_function<ifm|arg_key>arg1'
              '</ifm|arg_key><ifm|arg_value>1</ifm|arg_value>'
              '</ifm|tool_call>$_close',
        ]) {
          expect(_accepts(rendered, output), isFalse, reason: output);
        }
      }
      final required = _render(
        tools: [_special],
        toolChoice: ToolChoice.required,
      );
      for (final output in [
        // Prose before a required call, no call, no closed thought.
        '${_think}Sure. ${_section([
          _xml('special_function', {'arg1': '1'}),
        ])}',
        '${_think}Hello',
        _section([
          _xml('special_function', {'arg1': '1'}),
        ]),
        // Another effort's closer, or a section opening, inside the thought.
        'a${_fast}b${xmlCall('1')}',
        'a${_faster}b${xmlCall('1')}',
        'a${_open}b${xmlCall('1')}',
        // Another effort's closer ends no thought at this effort.
        xmlCall('1').replaceFirst(_think, _fast),
      ]) {
        expect(_accepts(required, output), isFalse, reason: output);
      }
      // think-space between the thought and the section.
      expect(
        _accepts(required, xmlCall('1').replaceFirst(_think, '$_think\n\n  ')),
        isTrue,
      );
      final closed = _render(
        enableThinking: false,
        tools: [_special],
        toolChoice: ToolChoice.required,
      );
      expect(_accepts(closed, xmlCall('1').substring(_think.length)), isTrue);
      expect(_accepts(closed, xmlCall('1')), isFalse);

      final json = _render(
        tools: [_special],
        toolChoice: ToolChoice.required,
        kwargs: {'tool_call_format': 'json'},
      );
      for (final (output, ok) in [
        (
          '$_think$_open\n<ifm|tool_call>{"name": "special_function", '
              '"arguments": {"arg1": 1}}</ifm|tool_call>\n$_close',
          true,
        ),
        (
          '$_think$_open<ifm|tool_call> { "name" : "special_function" , '
              '"arguments" : { "arg1" : 1 } } </ifm|tool_call>$_close',
          true,
        ),
        (
          '$_think$_open\n<ifm|tool_call>{"name": "unknown", '
              '"arguments": {"arg1": 1}}</ifm|tool_call>\n$_close',
          false,
        ),
        (
          '$_think$_open\n<ifm|tool_call>{"name": "special_function", '
              '"arguments": {"arg1": "1"}}</ifm|tool_call>\n$_close',
          false,
        ),
        (
          '$_think$_open\n<ifm|tool_call>{"arguments": {"arg1": 1}, '
              '"name": "special_function"}</ifm|tool_call>\n$_close',
          false,
        ),
        (xmlCall('1'), false),
      ]) {
        expect(_accepts(json, output), ok, reason: output);
      }

      final response = _render(responseFormat: _schema);
      for (final (output, ok) in [
        ('plan$_think$_json', true),
        ('$_think$_json', true),
        ('plan$_think\n\n  $_json', true),
        (_json, false),
        ('plan$_json', false),
        ('a${_fast}b$_think$_json', false),
        ('a${_open}b$_think$_json', false),
        ('plan$_fast$_json', false),
        ('plan$_think{"answer":"x"}', false),
        ('plan$_think$_json$_think', false),
      ]) {
        expect(_accepts(response, output), ok, reason: output);
      }
      final closedResponse = _render(
        enableThinking: false,
        responseFormat: _schema,
      );
      expect(_accepts(closedResponse, _json), isTrue);
      expect(_accepts(closedResponse, 'plan$_think$_json'), isFalse);
    });
  });

  group('agreement', () {
    test('response schema: markers inside the JSON answer', () async {
      for (final root in [false, true]) {
        for (final value in [
          'a${_open}b',
          _think,
          '$_fast$_faster',
          '$_open<ifm|tool_call>f\\n</ifm|tool_call>$_close',
          '<ifm|think>',
        ]) {
          final answer = root ? '"$value"' : '{"answer":"$value"}';
          await _roundTrip(
            _render(responseFormat: _stringSchema(root: root)),
            'Plan.$_think$answer',
            content: answer,
            reasoning: 'Plan.',
          );
          await _roundTrip(
            _render(
              responseFormat: _stringSchema(root: root),
              kwargs: {'reasoning_effort': 'medium'},
            ),
            'Plan.$_fast$answer',
            content: answer,
            reasoning: 'Plan.',
          );
          await _roundTrip(
            _render(
              enableThinking: false,
              responseFormat: _stringSchema(root: root),
            ),
            answer,
            content: answer,
          );
        }
      }
    });

    test('required, xml: values that hold every closer', () async {
      const hostile =
          'x</ifm|arg_value></ifm|tool_call>$_close$_think'
          '<|ifm|im_end|>y';
      final tools = [_rich, _note];
      for (final typed in [false, true]) {
        for (final enableThinking in [true, false]) {
          final rendered = _render(
            enableThinking: enableThinking,
            tools: tools,
            toolChoice: ToolChoice.required,
            parallel: true,
            kwargs: typed ? {'tool_call_format': 'xml_typed'} : null,
          );
          final type = typed ? '<ifm|arg_type>object</ifm|arg_type>\n' : '';
          final section =
              '$_open\n<ifm|tool_call>configure\n'
              '<ifm|arg_key>meta</ifm|arg_key>\n'
              '$type<ifm|arg_value>{"k":"$hostile"}</ifm|arg_value>\n'
              '<ifm|arg_key>tags</ifm|arg_key>\n'
              '<ifm|arg_value>["$hostile", "b"]</ifm|arg_value>\n'
              '<ifm|arg_key>verbose</ifm|arg_key>\n'
              '<ifm|arg_value>true</ifm|arg_value>\n'
              '<ifm|arg_key>ratio</ifm|arg_key>\n'
              '<ifm|arg_value>1.5</ifm|arg_value>\n'
              '<ifm|arg_key>mode</ifm|arg_key>\n'
              '<ifm|arg_value>other</ifm|arg_value>\n'
              '</ifm|tool_call>\n'
              '<ifm|tool_call>save_note\n'
              '<ifm|arg_key>text</ifm|arg_key>\n'
              '<ifm|arg_value>a</ifm|tool_call>$_close$_think b'
              '</ifm|arg_value>\n'
              '</ifm|tool_call>\n$_close';
          await _roundTrip(
            rendered,
            enableThinking ? 'Plan.$_think$section' : section,
            content: '',
            reasoning: enableThinking ? 'Plan.' : '',
            tools: tools,
            calls: [
              'configure {"meta":{"k":${_encode(hostile)}},'
                  '"tags":[${_encode(hostile)},"b"],"verbose":true,'
                  '"ratio":1.5,"mode":"other"}',
              'save_note {"text":"a</ifm|tool_call>$_close$_think b"}',
            ],
          );
        }
      }
    });

    test('required, json: arguments that hold every closer', () async {
      const hostile = 'x</ifm|tool_call>$_close$_think y';
      for (final enableThinking in [true, false]) {
        final rendered = _render(
          enableThinking: enableThinking,
          tools: [_note, _special],
          toolChoice: ToolChoice.required,
          parallel: true,
          kwargs: {'tool_call_format': 'json'},
        );
        final section =
            '$_open\n<ifm|tool_call>{"name": "save_note", "arguments": '
            '{"text": "$hostile"}}</ifm|tool_call>\n'
            '<ifm|tool_call>{"name": "special_function", "arguments": '
            '{"arg1": 1}}</ifm|tool_call>\n$_close';
        await _roundTrip(
          rendered,
          enableThinking ? 'Plan.$_think$section' : section,
          content: '',
          reasoning: enableThinking ? 'Plan.' : '',
          tools: [_note, _special],
          calls: [
            'save_note {"text":${_encode(hostile)}}',
            'special_function {"arg1":1}',
          ],
        );
      }
    });

    test('auto: the trigger fires in the thought, in content, and after '
        'both', () async {
      final call = _section([
        _xml('special_function', {'arg1': '1'}),
      ]);
      const calls = ['special_function {"arg1":1}'];
      final open = _render(tools: [_special]);
      for (final (output, reasoning, content) in [
        ('$_think$call', '', ''),
        ('Plan.$_think$call', 'Plan.', ''),
        ('Plan.$_think Sure. $call', 'Plan.', 'Sure.'),
        ('Plan. $call', 'Plan.', ''),
        (call, '', ''),
        ('Plan.$_fast$call', 'Plan.', ''),
      ]) {
        await _roundTrip(
          open,
          output,
          content: content,
          reasoning: reasoning,
          tools: [_special],
          calls: calls,
        );
      }
      final closed = _render(enableThinking: false, tools: [_special]);
      for (final (output, content) in [
        (call, ''),
        ('Sure. $call', 'Sure.'),
        // Think tags after a closed prompt thought are text.
        ('<ifm|think>x$_think$call', '<ifm|think>x$_think'),
      ]) {
        await _roundTrip(
          closed,
          output,
          content: content,
          tools: [_special],
          calls: calls,
        );
      }
    });
  });

  group('declared tools', () {
    const lead = "I'm\nthinking${_think}Working.";
    String section(String name, String value) => _section([
      _xml(name, {'arg1': value}),
    ]);

    test('undeclared, malformed and rejected calls stay content', () async {
      final rendered = _render(tools: [_special]);
      Future<void> content(String tail) => _roundTrip(
        rendered,
        '$lead$tail',
        content: 'Working.$tail',
        reasoning: "I'm\nthinking",
        tools: [_special],
        accepted: false,
      );
      // a. declared.
      await _roundTrip(
        rendered,
        '$lead${section('special_function', '1')}',
        content: 'Working.',
        reasoning: "I'm\nthinking",
        tools: [_special],
        calls: ['special_function {"arg1":1}'],
      );
      // b. undeclared name, with and without arguments.
      await content(section('unknown', '1'));
      await content(_section([_xml('unknown', const {})]));
      // c. declared then undeclared: no partial list.
      await content(
        _section([
          _xml('special_function', {'arg1': '1'}),
          _xml('unknown', {'arg1': '1'}),
        ]),
      );
      // d. rejected values, keys and shapes.
      for (final tail in [
        section('special_function', '"one"'),
        section('special_function', 'one'),
        section('special_function', '1 2'),
        section('special_function', '{"a":1}'),
        section('special_function', ''),
        _section([_xml('special_function')]),
        _section([
          _xml('special_function', {'arg1': '1', 'x': '2'}),
        ]),
        _section([
          _xml('special_function', {'x': '2', 'arg1': '1'}),
        ]),
        '$_open\n$_close',
        '$_open\nspecial_function\n$_close',
        '$_open\n<ifm|tool_call>special_function</ifm|tool_call>\n$_close',
        '$_open\n<ifm|tool_call>{"name": "unknown", "arguments": '
            '{"arg1": 1}}</ifm|tool_call>\n$_close',
        '$_open\n<ifm|tool_call>{"name": "special_function", "arguments": '
            '{"arg1": "1"}}</ifm|tool_call>\n$_close',
        '$_open\n<ifm|tool_call>{"name": "special_function", "arguments": '
            '{"arg1": 1}, "id": 1}</ifm|tool_call>\n$_close',
        '$_open\n<ifm|tool_call>{"name": "special_function", "arguments": '
            '{"arg1": 1, "arg1": 2}}</ifm|tool_call>\n$_close',
        '$_open\n<ifm|tool_call>{"name": "special_function", "arguments": '
            '{"arg1": 1}} junk</ifm|tool_call>\n$_close',
        // Cut mid-call: the final parse returns it as content.
        '$_open\n<ifm|tool_call>special_function\n<ifm|arg_key>arg1',
        '${section('special_function', '1').replaceFirst(_close, '')}'
            '</ifm|tool_cal',
      ]) {
        await content(tail);
      }
      // Text after a section is content; a second section is text.
      await _roundTrip(
        rendered,
        '$lead${section('special_function', '1')} Done. '
        '${section('special_function', '2')}',
        content: 'Working. Done. ${section('special_function', '2')}',
        reasoning: "I'm\nthinking",
        tools: [_special],
        calls: ['special_function {"arg1":1}'],
        accepted: false,
      );
    });

    test('without tools or tool parsing a section is text', () {
      final output = '$lead${section('special_function', '1')}';
      for (final parsed in [
        ChatTemplateEngine.parse(
          ChatFormat.k2Horizon.index,
          output,
          thinkingForcedOpen: true,
        ),
        ChatTemplateEngine.parse(
          ChatFormat.k2Horizon.index,
          output,
          thinkingForcedOpen: true,
          tools: [_special],
          parseToolCalls: false,
        ),
      ]) {
        expect(parsed.toolCalls, isEmpty);
        expect(parsed.reasoningContent, "I'm\nthinking");
        expect(parsed.content, 'Working.${section('special_function', '1')}');
      }
      // The thought still ends at a section opening.
      final unclosed = ChatTemplateEngine.parse(
        ChatFormat.k2Horizon.index,
        'Plan.${section('special_function', '1')}',
        thinkingForcedOpen: true,
      );
      expect(unclosed.reasoningContent, 'Plan.');
      expect(unclosed.content, section('special_function', '1'));
      // Nothing is withheld when no section can become calls.
      expect(
        ChatTemplateEngine.parse(
          ChatFormat.k2Horizon.index,
          'Sure. $_open',
          isPartial: true,
        ).content,
        'Sure. $_open',
      );
    });

    test('a partial parse withholds a section until it is whole', () {
      final rendered = _render(tools: [_special]);
      final call = section('special_function', '1');
      for (var cut = 1; cut < call.length; cut++) {
        final partial = ChatTemplateEngine.parseRendered(
          rendered,
          '$lead${call.substring(0, cut)}',
          isPartial: true,
          tools: [_special],
        );
        expect(partial.content, 'Working.', reason: '$cut');
        expect(partial.toolCalls, isEmpty, reason: '$cut');
      }
    });

    test('an undeclared name is content as soon as no declared name can '
        'match', () {
      final rendered = _render(tools: [_special]);
      ChatParseResult partial(String tail) => ChatTemplateEngine.parseRendered(
        rendered,
        '$lead$tail',
        isPartial: true,
        tools: [_special],
      );
      expect(partial('$_open\n<ifm|tool_call>spec').content, 'Working.');
      expect(
        partial('$_open\n<ifm|tool_call>unk').content,
        'Working.$_open\n<ifm|tool_call>unk',
      );
    });

    test('prefix-monotonic partial parses', () {
      final rendered = _render(tools: [_special, _rich], parallel: true);
      final tools = [_special, _rich];
      for (final output in [
        '$lead${section('special_function', '1')}',
        '$lead${section('unknown', '1')}',
        '$lead${section('special_function', '"x"')} tail',
        "I'm thinking ${section('special_function', '1')} tail $_think x",
        'a <ifm|tool_call b </ifm|thin c$_faster d $_open e $_close f',
        '$lead$_open\n<ifm|tool_call>configure\n'
            '<ifm|arg_key>meta</ifm|arg_key>\n'
            '<ifm|arg_type>object</ifm|arg_type>\n'
            '<ifm|arg_value>{"k":"</ifm|arg_value>"}</ifm|arg_value>\n'
            '<ifm|arg_key>mode</ifm|arg_key>\n'
            '<ifm|arg_value>fast</ifm|arg_value>\n'
            '</ifm|tool_call>\n'
            '<ifm|tool_call>{"name": "special_function", "arguments": '
            '{"arg1": 1}}</ifm|tool_call>\n$_close',
      ]) {
        _expectPrefixMonotonic(rendered, output, tools: tools);
        _expectPrefixMonotonic(rendered, output);
      }
      final closed = _render(enableThinking: false, tools: tools);
      _expectPrefixMonotonic(
        closed,
        'Sure. ${section('special_function', '1')} tail',
        tools: tools,
      );
    });
  });

  group('plain chat', () {
    test(
      'prompt-opened and prompt-closed replies stream as they parse',
      () async {
        final open = _render();
        for (final (output, reasoning, content) in [
          ('Unclosed thought', 'Unclosed thought', ''),
          ('plan$_think{"answer": 4}', 'plan', '{"answer": 4}'),
          ('plan$_fast answer $_think more', 'plan', 'answer $_think more'),
          ('<ifm|think>again${_think}Hi', '<ifm|think>again', 'Hi'),
          ('plan${_open}x', 'plan', '${_open}x'),
          ('  plan  $_think  Hi  ', 'plan', 'Hi  '),
          (_think, '', ''),
          ('', '', ''),
        ]) {
          await _roundTrip(
            open,
            output,
            content: content,
            reasoning: reasoning,
          );
          _expectPrefixMonotonic(open, output);
        }
        final closed = _render(enableThinking: false);
        for (final (output, content) in [
          ('Hello', 'Hello'),
          ('<ifm|think>x${_think}Hi', '<ifm|think>x${_think}Hi'),
          ('a${_open}b', 'a${_open}b'),
        ]) {
          await _roundTrip(closed, output, content: content);
          _expectPrefixMonotonic(closed, output);
        }
      },
    );

    test('the stream keeps calls it parsed', () async {
      final rendered = _render(tools: [_getTime], parallel: true);
      final output =
          'Plan.$_think${_section([
            _xml('get_time', {'city': 'Paris'}),
            _xml('get_time', {'city': 'Rome'}),
          ])}';
      final streamed = await ChatCompletionStreamParser.parse(
        tokenStream: Stream.fromIterable(output.split('')),
        templateResult: rendered,
        parseToolCallsEnabled: true,
        tools: [_getTime],
        enableThinking: true,
        modelName: 'k2',
        completionId: 'k2',
      ).collect();
      expect(streamed.thinking, 'Plan.');
      expect(streamed.toolCalls.map((call) => '${call.name} ${call.rawJson}'), [
        'get_time {"city":"Paris"}',
        'get_time {"city":"Rome"}',
      ]);
      expect(
        _callsOf(
          ChatTemplateEngine.parseRendered(rendered, output, tools: [_getTime]),
        ),
        ['get_time {"city":"Paris"}', 'get_time {"city":"Rome"}'],
      );
    });

    test('text that looks like another format\'s call stays content around '
        'a section, in one chunk too', () async {
      final rendered = _render(enableThinking: false, tools: [_getTime]);
      final call = _section([
        _xml('get_time', {'city': 'Paris'}),
      ]);
      for (final output in [
        '<tool_call>hello $call',
        '{"tool_calls": 1} $call after',
        '[TOOL_CALLS] $call',
      ]) {
        final parsed = ChatTemplateEngine.parseRendered(
          rendered,
          output,
          tools: [_getTime],
        );
        expect(_callsOf(parsed), ['get_time {"city":"Paris"}']);
        expect(parsed.content, isNotEmpty);
        for (final tokens in [
          [output],
          output.split(''),
        ]) {
          final streamed = await ChatCompletionStreamParser.parse(
            tokenStream: Stream.fromIterable(tokens),
            templateResult: rendered,
            parseToolCallsEnabled: true,
            tools: [_getTime],
            enableThinking: true,
            modelName: 'k2',
            completionId: 'k2',
          ).collect();
          expect(streamed.text, parsed.content, reason: '$tokens');
          expect(streamed.toolCalls, hasLength(1), reason: '$tokens');
        }
      }
    });
  });

  group('more shapes', () {
    final big = ToolDefinition(
      name: 'big',
      description: 'Seven required.',
      parameters: [
        for (final name in 'abcdefg'.split(''))
          ToolParam.string(name, required: true),
      ],
    );
    final nothing = ToolDefinition(
      name: 'nothing',
      description: 'A null.',
      parameters: [ToolParam.nullType('empty', required: true)],
    );

    test('more than six required arguments keep the declared order', () async {
      final rendered = _render(tools: [big], toolChoice: ToolChoice.required);
      final ordered = {for (final name in 'abcdefg'.split('')) name: name};
      await _roundTrip(
        rendered,
        '$_think${_section([_xml('big', ordered)])}',
        content: '',
        tools: [big],
        calls: [
          'big {"a":"a","b":"b","c":"c","d":"d","e":"e","f":"f","g":"g"}',
        ],
      );
      for (final order in ['bacdefg', 'acbdefg']) {
        final swapped = {for (final name in order.split('')) name: name};
        final section = _section([_xml('big', swapped)]);
        await _roundTrip(
          rendered,
          '$_think$section',
          content: section,
          tools: [big],
          accepted: false,
        );
      }
    });

    test('a null value, and a JSON call with typed arguments', () async {
      await _roundTrip(
        _render(tools: [nothing], toolChoice: ToolChoice.required),
        '$_think${_section([
          _xml('nothing', {'empty': 'null'}),
        ])}',
        content: '',
        tools: [nothing],
        calls: ['nothing {"empty":null}'],
      );
      final json = _render(
        tools: [_rich],
        toolChoice: ToolChoice.required,
        kwargs: {'tool_call_format': 'json'},
      );
      String call(String mode) =>
          '$_think$_open\n<ifm|tool_call>{"name": "configure", "arguments": '
          '{"meta": {"k": "v"}, "tags": ["a"], "verbose": false, '
          '"ratio": 2, "mode": "$mode"}}</ifm|tool_call>\n$_close';
      await _roundTrip(
        json,
        call('fast'),
        content: '',
        tools: [_rich],
        calls: [
          'configure {"meta":{"k":"v"},"tags":["a"],"verbose":false,'
              '"ratio":2,"mode":"fast"}',
        ],
      );
      // In JSON the enum is part of the schema, for grammar and parse alike.
      await _roundTrip(
        json,
        call('other'),
        content: call('other').substring(_think.length),
        tools: [_rich],
        accepted: false,
      );
    });

    test('parses the fixture corpus sample with the declared weather tool', () {
      const sample =
          '$_think$_open\n'
          '<ifm|tool_call>get_weather\n'
          '<ifm|arg_key>location</ifm|arg_key>\n'
          '<ifm|arg_value>Seoul</ifm|arg_value>\n'
          '</ifm|tool_call>\n'
          '$_close';
      final tool = ToolDefinition(
        name: 'get_weather',
        description: 'Get weather',
        parameters: [ToolParam.string('location')],
      );
      // As the corpus test parses it: no tools after the rendered prompt,
      // and with the tool after a prompt without a generation prompt.
      final untyped = ChatTemplateEngine.parse(
        ChatFormat.k2Horizon.index,
        sample,
        thinkingForcedOpen: true,
      );
      expect(untyped.content, contains('get_weather'));
      for (final forcedOpen in [true, false]) {
        final parsed = ChatTemplateEngine.parse(
          ChatFormat.k2Horizon.index,
          sample,
          tools: [tool],
          thinkingForcedOpen: forcedOpen,
        );
        expect(_callsOf(parsed), ['get_weather {"location":"Seoul"}']);
      }
      expect(
        _render(
          addAssistant: false,
          tools: [tool],
          parallel: true,
        ).thinkingForcedOpen,
        isFalse,
      );
    });

    test(
      'stream equals parse with the format metadata used by the engine',
      () async {
        final weather = ToolDefinition(
          name: 'weather',
          description: 'Weather',
          parameters: [ToolParam.string('city', required: true)],
        );
        final call = _section([
          _xml('weather', {'city': 'Seoul'}),
        ]);
        for (final (forcedOpen, output) in [
          (true, 'Plan.${_think}Sunny.'),
          (true, 'Plan.${_fast}Sunny.'),
          (true, 'Plan.${_faster}Sunny.'),
          (true, 'Plan.$_think$call'),
          (true, 'Plan.$call'),
          (true, 'Plan.$_think Checking. $call Done.'),
          (true, 'Unclosed thought'),
          (false, 'Sunny.'),
          (false, 'Checking. $call'),
          (false, '<ifm|think>Plan.${_think}Sunny.'),
          (false, call.replaceFirst('weather', 'unknown')),
        ]) {
          for (final tools in [true, false]) {
            final rendered = LlamaChatTemplateResult(
              prompt: 'prompt',
              format: ChatFormat.k2Horizon.index,
              thinkingForcedOpen: forcedOpen,
            );
            final parsed = ChatTemplateEngine.parseRendered(
              rendered,
              output,
              parseToolCalls: tools,
              tools: tools ? [weather] : null,
            );
            for (final tokens in [
              output.split(''),
              for (var i = 1; i < output.length; i++)
                [output.substring(0, i), output.substring(i)],
            ]) {
              final streamed = await ChatCompletionStreamParser.parse(
                tokenStream: Stream.fromIterable(tokens),
                templateResult: rendered,
                parseToolCallsEnabled: tools,
                tools: tools ? [weather] : null,
                enableThinking: true,
                modelName: 'k2',
                completionId: 'k2',
              ).collect();
              expect(streamed.text, parsed.content, reason: '$tools $tokens');
              expect(
                streamed.thinking,
                parsed.reasoningContent ?? '',
                reason: '$tools $tokens',
              );
              expect(
                streamed.toolCalls.map((c) => '${c.name} ${c.rawJson}'),
                _callsOf(parsed),
                reason: '$tools $tokens',
              );
            }
          }
        }
      },
    );
  });

  group('generated replies', () {
    const fragments = [
      'a',
      ' ',
      '\n',
      '<',
      '>',
      '</ifm|think',
      '</ifm|think_fas',
      '<ifm|think>',
      '<ifm|think_fast>',
      '<ifm|tool_call',
      '<ifm|tool_call>',
      '</ifm|tool_call>',
      '</ifm|tool_calls>',
      '</ifm|arg_value>',
      '<ifm|arg_key>arg1</ifm|arg_key>',
      '{"arg1": 1}',
      'special_function\n',
      '<|ifm|im_end|>',
    ];
    const ends = [_think, _fast, _faster, _open];
    final call = _section([
      _xml('special_function', {'arg1': '1'}),
    ]);

    String body(Random random, List<String> from) => [
      for (var i = random.nextInt(7); i > 0; i--)
        from[random.nextInt(from.length)],
    ].join();

    test('an eager grammar takes a thought exactly when the parse reads it '
        'as that thought', () {
      final random = Random(2987);
      final required = _render(
        tools: [_special],
        toolChoice: ToolChoice.required,
      );
      final medium = _render(
        tools: [_special],
        toolChoice: ToolChoice.required,
        kwargs: {'reasoning_effort': 'medium'},
      );
      final response = _render(responseFormat: _schema);
      var accepted = 0;
      for (var i = 0; i < 400; i++) {
        final thought = body(random, [...fragments, ...ends]);
        final clean = !ends.any(thought.contains);
        for (final (rendered, closers, tail, tools) in [
          (required, [_think], call, [_special]),
          (medium, [_fast, _think], call, [_special]),
          (response, [_think], _json, null),
        ]) {
          for (final closer in closers) {
            final output = '$thought$closer$tail';
            expect(
              GbnfRecognizer(rendered.grammar!).accepts(output),
              clean,
              reason: output,
            );
            if (!clean) continue;
            accepted++;
            final parsed = ChatTemplateEngine.parseRendered(
              rendered,
              output,
              parseToolCalls: tools != null,
              tools: tools,
            );
            expect(
              parsed.reasoningContent ?? '',
              thought.trim(),
              reason: output,
            );
            expect(parsed.content, tools == null ? _json : '', reason: output);
            expect(_callsOf(parsed), [
              if (tools != null) 'special_function {"arg1":1}',
            ], reason: output);
          }
        }
      }
      expect(accepted, greaterThan(200));
    });

    test('a lazy grammar starts where the parse starts the section', () {
      final random = Random(2988);
      final open = _render(tools: [_special]);
      final closed = _render(enableThinking: false, tools: [_special]);
      for (var i = 0; i < 400; i++) {
        final before = body(random, [...fragments, _think, _fast, _faster]);
        final output = '$before$call';
        for (final rendered in [open, closed]) {
          expect(_acceptsQuietly(rendered, output), isTrue, reason: output);
          final parsed = ChatTemplateEngine.parseRendered(
            rendered,
            output,
            tools: [_special],
          );
          expect(_callsOf(parsed), [
            'special_function {"arg1":1}',
          ], reason: output);
          expect(
            '${parsed.reasoningContent ?? ''}${parsed.content}'.contains(_open),
            isFalse,
            reason: output,
          );
        }
      }
    });

    test('replies written from the grammar parse to what they encode', () async {
      final random = Random(2990);
      const spaces = ['', '', ' ', '\n', '\n\n', '\n  ', '\n\n\t '];
      String ws() => spaces[random.nextInt(spaces.length)];
      const hostile = [
        'a',
        ' b ',
        '</ifm|arg_value',
        '</ifm|tool_call>',
        _close,
        _think,
        _open,
        '<ifm|arg_key>',
        '{"x": 1}',
        '42',
        'true',
        '<',
        '>',
        '\n',
      ];
      String text() => [
        for (var i = random.nextInt(4); i > 0; i--)
          hostile[random.nextInt(hostile.length)],
      ].join();
      final tools = [_rich, _note, _special, _twoReqFourOpt, _emptyArgs];
      // The declared properties of each tool: (name, required, kind).
      const properties = {
        'configure': [
          ('meta', true, 'object'),
          ('tags', false, 'array'),
          ('verbose', false, 'boolean'),
          ('ratio', false, 'number'),
          ('mode', false, 'enum'),
        ],
        'save_note': [('text', true, 'string')],
        'special_function': [('arg1', true, 'integer')],
        'tool_2req_4opt': [
          ('req1', true, 'string'),
          ('req2', true, 'integer'),
          ('opt1', false, 'string'),
          ('opt2', false, 'integer'),
          ('opt3', false, 'string'),
          ('opt4', false, 'integer'),
        ],
        'empty_args': <(String, bool, String)>[],
      };
      // A value as XML writes it and as the call returns it.
      (String, Object?) value(String kind, {required bool xml}) {
        switch (kind) {
          case 'integer':
            final n = random.nextInt(2000) - 1000;
            return ('$n', n);
          case 'number':
            final n = random.nextInt(100) + 0.5;
            return ('$n', n);
          case 'boolean':
            final b = random.nextBool();
            return ('$b', b);
          case 'object':
            final v = {'k': text()};
            return (jsonEncode(v), v);
          case 'array':
            final v = [for (var i = random.nextInt(3); i > 0; i--) text()];
            return (jsonEncode(v), v);
          case 'enum':
            // XML takes any text for a string; JSON follows the schema.
            final v = xml && random.nextBool()
                ? text()
                : ['fast', 'slow'][random.nextInt(2)];
            return (v, v);
          default:
            final v = text();
            return (v, v);
        }
      }

      (String, String) xmlCall(bool typed) {
        final name = properties.keys.elementAt(
          random.nextInt(properties.length),
        );
        final declared = properties[name]!;
        final required = [
          for (final p in declared)
            if (p.$2) p,
        ]..shuffle(random);
        final optional = [
          for (final p in declared)
            if (!p.$2) p,
        ];
        final order = [
          ...required,
          for (var i = random.nextInt(4); i > 0 && optional.isNotEmpty; i--)
            optional[random.nextInt(optional.length)],
        ];
        final arguments = <String, Object?>{};
        final buffer = StringBuffer('<ifm|tool_call>$name\n');
        for (final (key, _, kind) in order) {
          var (written, returned) = value(kind, xml: true);
          if (kind == 'string' || kind == 'enum') {
            written = written.replaceAll('</ifm|arg_value>', '');
            returned = written;
          }
          arguments[key] = returned;
          buffer
            ..write('${ws()}<ifm|arg_key>$key</ifm|arg_key>${ws()}')
            ..write(
              typed && random.nextBool()
                  ? '<ifm|arg_type>${text().replaceAll('</ifm|arg_type>', '')}'
                        '</ifm|arg_type>${ws()}'
                  : '',
            )
            ..write('<ifm|arg_value>$written</ifm|arg_value>');
        }
        buffer.write('${ws()}</ifm|tool_call>');
        return (buffer.toString(), '$name ${jsonEncode(arguments)}');
      }

      (String, String) jsonCall() {
        final name = properties.keys.elementAt(
          random.nextInt(properties.length),
        );
        final arguments = <String, Object?>{
          for (final (key, required, kind) in properties[name]!)
            if (required || random.nextBool()) key: value(kind, xml: false).$2,
        };
        return (
          '<ifm|tool_call>${ws()}{${ws()}"name"${ws()}:${ws()}'
              '${jsonEncode(name)}${ws()},${ws()}"arguments"${ws()}:${ws()}'
              '${jsonEncode(arguments)}${ws()}}${ws()}</ifm|tool_call>',
          '$name ${jsonEncode(arguments)}',
        );
      }

      for (var i = 0; i < 240; i++) {
        final callFormat = ['xml', 'xml_typed', 'json'][i % 3];
        final required = random.nextBool();
        final enableThinking = random.nextBool();
        final parallel = random.nextBool();
        final rendered = _render(
          enableThinking: enableThinking,
          tools: tools,
          toolChoice: required ? ToolChoice.required : ToolChoice.auto,
          parallel: parallel,
          kwargs: {'tool_call_format': callFormat},
        );
        final calls = [
          for (var n = parallel ? 1 + random.nextInt(3) : 1; n > 0; n--)
            callFormat == 'json' ? jsonCall() : xmlCall(callFormat != 'xml'),
        ];
        final section =
            '$_open${ws()}${calls.map((c) => c.$1).join(ws())}${ws()}$_close';
        final thought = enableThinking
            ? text().replaceAll(_think, '').replaceAll(_open, '')
            : '';
        final between = required
            ? (enableThinking ? ws() : '')
            : text().replaceAll(_open, '');
        final output = enableThinking
            ? '$thought$_think$between$section'
            : '$between$section';
        expect(
          GbnfRecognizer(
            rendered.grammar!,
          ).accepts(rendered.grammarLazy ? section : output),
          isTrue,
          reason: output,
        );
        _expectPrefixMonotonic(rendered, output, tools: tools);
        final parsed = ChatTemplateEngine.parseRendered(
          rendered,
          output,
          tools: tools,
        );
        expect(_callsOf(parsed), calls.map((c) => c.$2), reason: output);
        expect(parsed.reasoningContent ?? '', thought.trim(), reason: output);
        final content = (required ? '' : between).trim();
        expect(parsed.content, content, reason: output);
        final streamed = await ChatCompletionStreamParser.parse(
          tokenStream: Stream.fromIterable(output.split('')),
          templateResult: rendered,
          parseToolCallsEnabled: true,
          tools: tools,
          enableThinking: true,
          modelName: 'k2',
          completionId: 'k2',
        ).collect();
        expect(streamed.text, parsed.content, reason: output);
        expect(
          streamed.thinking,
          parsed.reasoningContent ?? '',
          reason: output,
        );
        expect(
          streamed.toolCalls.map((c) => '${c.name} ${c.rawJson}'),
          calls.map((c) => c.$2),
          reason: output,
        );
      }
    });

    test('any text parses prefix-monotonically and streams as it '
        'parses', () async {
      final random = Random(2989);
      final all = [...fragments, ...ends, call, _close, '<ifm|tool_call>'];
      for (var i = 0; i < 250; i++) {
        final output = body(random, all);
        for (final enableThinking in [true, false]) {
          for (final tools in [
            null,
            [_special],
          ]) {
            final rendered = _render(
              enableThinking: enableThinking,
              tools: tools,
            );
            _expectPrefixMonotonic(rendered, output, tools: tools);
            final parsed = ChatTemplateEngine.parseRendered(
              rendered,
              output,
              parseToolCalls: tools != null,
              tools: tools,
            );
            final cut = output.isEmpty ? 0 : random.nextInt(output.length);
            for (final tokens in [
              output.split(''),
              [output.substring(0, cut), output.substring(cut)],
            ]) {
              final streamed = await ChatCompletionStreamParser.parse(
                tokenStream: Stream.fromIterable(tokens),
                templateResult: rendered,
                parseToolCallsEnabled: tools != null,
                tools: tools,
                enableThinking: true,
                modelName: 'k2',
                completionId: 'k2',
              ).collect();
              expect(streamed.text, parsed.content, reason: '$tokens');
              expect(
                streamed.thinking,
                parsed.reasoningContent ?? '',
                reason: '$tokens',
              );
              expect(
                streamed.toolCalls.map((c) => '${c.name} ${c.rawJson}'),
                _callsOf(parsed),
                reason: '$tokens',
              );
            }
          }
        }
      }
    });
  });
}

bool _acceptsQuietly(LlamaChatTemplateResult rendered, String output) {
  final at = output.indexOf(rendered.grammarTriggers.single.value);
  return at >= 0 &&
      GbnfRecognizer(rendered.grammar!).accepts(output.substring(at));
}

String _encode(String value) =>
    '"${value.replaceAll(r'\', r'\\').replaceAll('"', r'\"')}"';
