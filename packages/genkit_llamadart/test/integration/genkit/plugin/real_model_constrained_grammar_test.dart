@Tags(['real-model', 'tool-model'])
@TestOn('vm')
library;

import 'dart:convert';
import 'dart:io';

import 'package:genkit/plugin.dart' as api;
import 'package:genkit_llamadart/genkit_llamadart.dart';
import 'package:genkit_llamadart/src/integration/genkit/converters/constrained_tools.dart';
import 'package:genkit_llamadart/src/integration/genkit/converters/genkit_to_llama.dart';
import 'package:genkit_llamadart/src/integration/genkit/converters/remote_media.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:llamadart/llamadart.dart' as llama;
import 'package:llamadart/src/core/grammar/json_schema_converter.dart';
import 'package:test/test.dart';

import '../test_support/real_model_test_support.dart';
import '../test_support/tool_schema_grammar_validation.dart';

void main() {
  test(
    'native combined schema grammars enforce tool choice, output shape and local references',
    () async {
      final path = await resolveIntegrationToolModelPath();
      if (path == null) return;
      final tools = toLlamaTools([
        api.ToolDefinition(
          name: 'lookup',
          description: 'Lookup',
          inputSchema: {
            'type': 'object',
            'properties': {
              'value': {'type': 'null'},
            },
            'required': ['value'],
          },
        ),
      ]).tools;
      final engine = await llama.LlamaEngine.load(
        llama.LlamaModel(llama.ModelSource.path(path)),
        params: const llama.ModelParams(
          contextSize: 4096,
          device: llama.ComputeDevice.cpu,
        ),
      );
      addTearDown(engine.dispose);
      for (final choice in [llama.ToolChoice.auto, llama.ToolChoice.required]) {
        final schema = constrainedToolSchema(tools, choice, {
          'type': 'object',
          'properties': {
            'answer': {'type': 'string'},
          },
          'required': ['answer'],
          'additionalProperties': false,
        });
        final template = await engine.chatTemplate(
          [llama.LlamaChatMessage(role: 'user', content: 'Look up the value.')],
          tools: tools,
          toolChoice: choice,
          responseFormat: {
            'type': 'json_schema',
            'json_schema': {'schema': schema},
          },
          enableThinking: false,
          includeTokenCount: false,
        );
        expect(template.format, llama.ChatFormat.generic.index);
        expect(template.grammarLazy, isFalse);
        validateCompiledGrammar(path, template.grammar!, {
          '{"tool_call":{"name":"lookup","arguments":{"value":null}}}': true,
          '{"tool_call":{"name":"lookup","arguments":{"value":"null"}}}': false,
          '{"tool_call":{"name":"wrong","arguments":{"value":null}}}': false,
          '{"response":{"answer":"ok"}}': choice == llama.ToolChoice.auto,
          '{"response":{"answer":123}}': false,
          '{"response":{}}': false,
          '{"response":{"answer":"ok"},"extra":true}': false,
          '{"tool_call":{"name":"lookup","arguments":{"value":null}': false,
        });
      }
      const literal =
          '<tool_call>{"name":"lookup","arguments":{"value":null}}</tool_call>';
      final literalSchema = constrainedToolSchema(
        tools,
        llama.ToolChoice.auto,
        {'type': 'string', 'const': literal},
      );
      validateCompiledGrammar(
        path,
        JsonSchemaConverter.convert(literalSchema),
        {
          jsonEncode({'response': literal}): true,
          jsonEncode({'response': 'different text'}): false,
        },
      );
      final schema = constrainedToolSchema(tools, llama.ToolChoice.auto, {
        r'$ref': '#/properties/value',
        'properties': {
          'value': {r'$ref': r'#/$defs/value'},
        },
        r'$defs': {
          'value': {'type': 'integer', 'const': 7},
        },
      });
      validateCompiledGrammar(path, JsonSchemaConverter.convert(schema), {
        '{"response":7}': true,
        '{"response":"7"}': false,
        '{"response":8}': false,
      });
    },
    timeout: const Timeout(Duration(minutes: 5)),
  );

  final model = Platform.environment['LLAMADART_TOOL_AUDIO_MODEL'];
  final projector = Platform.environment['LLAMADART_TOOL_AUDIO_MMPROJ'];
  // CI rejects any skipped test in this suite's required Qwen3 lane.
  if (model == null && projector == null) return;
  test(
    'Gemma 4 required grammar stays strict after resolver-backed audio history',
    () async {
      if (model == null || projector == null) {
        throw StateError(
          'Set both LLAMADART_TOOL_AUDIO_MODEL and LLAMADART_TOOL_AUDIO_MMPROJ.',
        );
      }

      final uri = Uri.parse('https://media.example/recording.wav');
      final client = MockClient((request) async {
        expect(request.url, uri);
        return http.Response.bytes(
          [1, 2, 3],
          200,
          headers: {'content-type': 'audio/wav'},
        );
      });
      addTearDown(client.close);
      final messages = await resolveLlamaMessages(
        [
          api.Message(
            role: api.Role.user,
            content: [
              api.TextPart(
                text:
                    'Call record_audio now and transcribe the recording verbatim.',
              ),
            ],
          ),
          api.Message(
            role: api.Role.model,
            content: [
              api.ToolRequestPart(
                toolRequest: api.ToolRequest(
                  name: 'record_audio',
                  ref: 'call_0',
                  input: {},
                ),
              ),
            ],
          ),
          api.Message(
            role: api.Role.tool,
            content: [
              api.ToolResponsePart(
                toolResponse: api.ToolResponse(
                  name: 'record_audio',
                  ref: 'call_0',
                  content: [
                    {'text': '{"ok":true}'},
                    {
                      'media': {
                        'url': uri.toString(),
                        'contentType': 'audio/wav',
                      },
                    },
                  ],
                ),
              ),
            ],
          ),
        ],
        resolver: HttpLlamaDartMediaResolver(
          client: client,
          allowUri: (target) => target == uri,
        ),
      );
      final engine = await llama.LlamaEngine.load(
        llama.LlamaModel(
          llama.ModelSource.path(model),
          projector: llama.ModelSource.path(projector),
        ),
        params: const llama.ModelParams(
          contextSize: 4096,
          device: llama.ComputeDevice.cpu,
          numberOfThreads: 2,
          numberOfThreadsBatch: 2,
        ),
      );
      addTearDown(engine.dispose);
      final rendered = await engine.chatTemplate(
        messages,
        enableThinking: true,
        includeTokenCount: false,
      );
      // llama-server b10549 /apply-template, plus the Gemma BOS token.
      expect(
        rendered.prompt,
        '<bos><|turn>system\n<|think|>\n<turn|>\n'
        '<|turn>user\nCall record_audio now and transcribe the recording '
        'verbatim.<turn|>\n<|turn>model\n'
        '<|tool_call>call:record_audio{}<tool_call|>'
        '<|tool_response>response:record_audio{value:<|"|>'
        '{"ok":true}<__media__><|"|>}<tool_response|>',
      );
      final tools = toLlamaTools([
        api.ToolDefinition(
          name: 'weather',
          description: 'Look up weather by city.',
          inputSchema: {
            'type': 'object',
            'properties': {
              'city': {'type': 'string'},
            },
            'required': ['city'],
          },
        ),
      ]).tools;
      final template = await engine.chatTemplate(
        messages,
        tools: tools,
        toolChoice: llama.ToolChoice.required,
        enableThinking: false,
        includeTokenCount: false,
      );
      expect(template.prompt, contains('<__media__>'));
      expect(template.format, llama.ChatFormat.gemma4.index);
      expect(template.grammarLazy, isFalse);
      validateCompiledGrammar(model, template.grammar!, {
        '<|tool_call>call:weather{"city":"Seoul"}<tool_call|>': true,
        '<|tool_call>call:unknown{"city":"Seoul"}<tool_call|>': false,
        '<|tool_call>call:weather{}<tool_call|>': false,
        '<|tool_call>call:weather{"city":7}<tool_call|>': false,
        '<|tool_call>call:weather{"city":"Seoul"}': false,
      });
    },
    timeout: const Timeout(Duration(minutes: 5)),
  );
}
