@TestOn('vm')
@Tags(['local-only', 'e2e'])
@Timeout(Duration(minutes: 10))
library;

import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:llamadart/llamadart.dart';
import 'package:test/test.dart';

import '../../support/suite_system_temp.dart';

const _families = <String, String>{
  '181938105e0eefd105961417e8da75903eacda102c4fce9ce90f50b97139a63c':
      'gemma-4-e2b',
  '555579ff2f4fd13379abe69c1c3ab5200f7338bc92471557f1d6614a6e5ab0b4':
      'qwen3-0.6b-legacy',
  'c5f39b4191926786c3e6668b62af4d6eb15248dfc7a5348252a9b406f33f2108':
      'qwen3-0.6b',
};

const _params = GenerationParams(
  maxTokens: 128,
  temp: 0,
  topK: 1,
  topP: 1,
  penalty: 1,
  seed: 42,
  streamBatchTokenThreshold: 1,
  streamBatchByteThreshold: 1,
);

const _adversarialPrompt = 'Say hello in plain text, do not call any tools.';

Future<
  ({
    String content,
    List<({String name, Map<String, dynamic> arguments})> toolCalls,
  })
>
_collect(Stream<LlamaCompletionChunk> stream) async {
  final text = StringBuffer();
  final names = <int, StringBuffer>{};
  final args = <int, StringBuffer>{};
  await for (final chunk in stream) {
    text.write(chunk.text);
    for (final call in chunk.toolCalls) {
      if (call.function?.name case final name?) {
        names.putIfAbsent(call.index, StringBuffer.new).write(name);
      }
      if (call.function?.arguments case final fragment?) {
        args.putIfAbsent(call.index, StringBuffer.new).write(fragment);
      }
    }
  }
  final indices = {...names.keys, ...args.keys}.toList()..sort();
  final calls = [
    for (final index in indices)
      (
        name: names[index]?.toString() ?? '',
        arguments: args[index]?.isNotEmpty == true
            ? (jsonDecode(args[index]!.toString()) as Map<String, dynamic>)
            : const <String, dynamic>{},
      ),
  ];
  return (content: text.toString(), toolCalls: calls);
}

void main() {
  useSuiteSystemTemp();

  test(
    'probe-gated native tool-call constraints on fixed LiteRT-LM models',
    () async {
      final modelPath = Platform.environment['LITERT_LM_MODEL'] ?? '';
      final backendName = (Platform.environment['LITERT_LM_BACKEND'] ?? 'cpu')
          .trim()
          .toLowerCase();
      if (modelPath.isEmpty) {
        fail('LITERT_LM_MODEL must point to a pinned Gemma 4 or Qwen3 bundle.');
      }
      final file = File(modelPath);
      expect(file.existsSync(), isTrue, reason: 'Model file must exist.');
      final digest = (await sha256.bind(file.openRead()).first).toString();
      final family = _families[digest];
      expect(family, isNotNull, reason: 'Unexpected model SHA-256: $digest');
      final device = switch (backendName) {
        'cpu' => ComputeDevice.cpu,
        'gpu' => ComputeDevice.gpu,
        _ => fail('LITERT_LM_BACKEND must be cpu or gpu.'),
      };
      final cacheDir = await Directory.systemTemp.createTemp(
        'litert_tool_constraints_e2e_',
      );
      final engine = LlamaEngine(LlamaBackend());
      try {
        await engine.loadModel(
          modelPath,
          modelParams: ModelParams(
            contextSize: 2048,
            device: device,
            liteRtLmCacheDir: cacheDir.path,
            numberOfThreads: 2,
          ),
        );
        final capabilities = await engine.capabilities;
        expect(capabilities.supportsGrammar, isFalse);

        final setModeTool = ToolDefinition(
          name: 'set_mode',
          description: 'Set the active operating mode.',
          parameters: [
            ToolParam.enumType(
              'mode',
              values: const ['alpha', 'beta'],
              description: 'Mode to select.',
              required: true,
            ),
          ],
        );
        const userMessage = [
          LlamaChatMessage.fromText(
            role: LlamaChatRole.user,
            text: _adversarialPrompt,
          ),
        ];

        for (final tools in <List<ToolDefinition>?>[null, []]) {
          final reply = await engine.complete(
            userMessage,
            params: _params,
            tools: tools,
            toolChoice: ToolChoice.required,
            enableThinking: false,
          );
          expect(reply.text.trim(), isNotEmpty);
          expect(reply.toolCalls, isEmpty);
          final session = ChatSession(engine, maxContextTokens: 1024);
          final sessionReply = await session.send(
            _adversarialPrompt,
            params: _params,
            tools: tools,
            toolChoice: ToolChoice.required,
            enableThinking: false,
          );
          expect(sessionReply.text.trim(), isNotEmpty);
          expect(sessionReply.toolCalls, isEmpty);
        }

        if (family == 'gemma-4-e2b') {
          expect(capabilities.supportsConstrainedToolCalling, isTrue);

          for (final enableThinking in [true, false]) {
            final reply = await _collect(
              engine.create(
                userMessage,
                params: _params,
                tools: [setModeTool],
                toolChoice: ToolChoice.required,
                enableThinking: enableThinking,
              ),
            );
            expect(
              reply.toolCalls,
              isNotEmpty,
              reason: 'enableThinking=$enableThinking must force set_mode call',
            );
            final call = reply.toolCalls.first;
            expect(call.name, 'set_mode');
            expect(call.arguments['mode'], isIn(const ['alpha', 'beta']));
          }

          final autoReply = await _collect(
            engine.create(
              const [
                LlamaChatMessage.fromText(
                  role: LlamaChatRole.user,
                  text: 'Say hello briefly.',
                ),
              ],
              params: _params,
              tools: [setModeTool],
              toolChoice: ToolChoice.auto,
              enableThinking: false,
            ),
          );
          expect(autoReply.content.trim(), isNotEmpty);
          expect(autoReply.toolCalls, isEmpty);

          for (final (name, parameter, diagnostic)
              in <(String, ToolParam, String)>[
                (
                  'bad tool name',
                  ToolParam.string('mode'),
                  'rejected the tool definitions',
                ),
                (
                  'set_"mode',
                  ToolParam.string('mode'),
                  'tool ${jsonEncode('set_"mode')}',
                ),
                (
                  'set_\nmode',
                  ToolParam.string('mode'),
                  'tool ${jsonEncode('set_\nmode')}',
                ),
                (
                  'set_mode',
                  ToolParam.string('mo"de'),
                  'parameter ${jsonEncode('mo"de')}',
                ),
                (
                  'set_mode',
                  ToolParam.string('mo\nde'),
                  'parameter ${jsonEncode('mo\nde')}',
                ),
                (
                  'set_mode',
                  ToolParam.object(
                    'outer',
                    properties: [ToolParam.string('in"ner')],
                  ),
                  jsonEncode('parameters/properties/outer/properties/in"ner'),
                ),
                (
                  'set_mode',
                  ToolParam.array(
                    'entries',
                    itemType: ToolParam.object(
                      'entry',
                      properties: [ToolParam.string('array\nkey')],
                    ),
                  ),
                  jsonEncode(
                    'parameters/properties/entries/items/properties/array\nkey',
                  ),
                ),
              ]) {
            final badTool = ToolDefinition(
              name: name,
              description: 'Sets mode.',
              parameters: [parameter],
            );
            await expectLater(
              engine.create(
                userMessage,
                params: _params,
                tools: [badTool],
                toolChoice: ToolChoice.required,
                enableThinking: false,
              ),
              emitsInOrder([
                emitsError(
                  isA<LlamaUnsupportedException>().having(
                    (error) => error.message,
                    'message',
                    contains(diagnostic),
                  ),
                ),
                emitsDone,
              ]),
            );
          }

          final schemaTool = ToolDefinition.fromJsonSchema(
            name: 'schema_tool',
            description: 'Canonical JSON Schema tool.',
            schema: const {
              'type': 'object',
              'properties': {
                'value': {'type': 'string'},
              },
              'required': ['value'],
              'additionalProperties': false,
            },
          );
          await expectLater(
            engine
                .create(
                  userMessage,
                  params: _params,
                  tools: [schemaTool],
                  toolChoice: ToolChoice.required,
                  enableThinking: false,
                )
                .drain<void>(),
            throwsA(isA<LlamaUnsupportedException>()),
          );
        } else {
          expect(capabilities.supportsConstrainedToolCalling, isFalse);

          final autoReply = await _collect(
            engine.create(
              const [
                LlamaChatMessage.fromText(
                  role: LlamaChatRole.user,
                  text: 'Say hello briefly.',
                ),
              ],
              params: _params,
              tools: [setModeTool],
              toolChoice: ToolChoice.auto,
              enableThinking: false,
            ),
          );
          expect(
            autoReply.content.trim().isNotEmpty ||
                autoReply.toolCalls.isNotEmpty,
            isTrue,
          );

          await expectLater(
            engine
                .create(
                  userMessage,
                  params: _params,
                  tools: [setModeTool],
                  toolChoice: ToolChoice.required,
                  enableThinking: false,
                )
                .drain<void>(),
            throwsA(isA<LlamaUnsupportedException>()),
          );
        }
      } finally {
        await engine.dispose();
        if (cacheDir.existsSync()) {
          await cacheDir.delete(recursive: true);
        }
      }
    },
  );
}
