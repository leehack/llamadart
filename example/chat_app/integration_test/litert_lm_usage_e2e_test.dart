@Tags(['local-only', 'e2e'])
@Timeout(Duration(minutes: 20))
library;

import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:llamadart/llamadart.dart';
import 'package:path_provider/path_provider.dart';

const _modelName = 'gemma-4-E2B-it.litertlm';
const _modelHash =
    '181938105e0eefd105961417e8da75903eacda102c4fce9ce90f50b97139a63c';
const _active = LlamaChatMessage.fromText(
  role: LlamaChatRole.user,
  text: 'What is 2 + 2? Reply with only the number.',
);
const _history = [
  LlamaChatMessage.fromText(
    role: LlamaChatRole.user,
    text: 'What color is grass?',
  ),
  LlamaChatMessage.fromText(role: LlamaChatRole.assistant, text: 'Green.'),
  LlamaChatMessage.fromText(
    role: LlamaChatRole.user,
    text: 'How many wheels does a bicycle have?',
  ),
  LlamaChatMessage.fromText(role: LlamaChatRole.assistant, text: 'Two.'),
];
const _params = GenerationParams(maxTokens: 32, temp: 0, topK: 1, seed: 1);

void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  final records = <Map<String, Object?>>[];
  binding.reportData = {'model_sha256': _modelHash, 'turns': records};

  late File model;
  setUpAll(() async {
    final nativeLevel = LlamaLogging.nativeLevel;
    addTearDown(() => LlamaLogging.configure(nativeLevel: nativeLevel));
    await LlamaLogging.configure(nativeLevel: LlamaLogLevel.info);
    const path = String.fromEnvironment('LITERT_LM_MODEL');
    final support = await getApplicationSupportDirectory();
    model = File(
      path.isNotEmpty
          ? path
          : '${support.path}/validation/models/$_modelHash/$pid/$_modelName',
    );
    expect(await model.length(), 2588147712);
    expect((await sha256.bind(model.openRead()).first).toString(), _modelHash);
  });

  for (final device in [ComputeDevice.cpu, ComputeDevice.gpu]) {
    testWidgets('native LiteRT-LM ${device.name} per-request usage', (_) async {
      final engine = LlamaEngine(LlamaBackend());
      addTearDown(engine.dispose);
      await engine.setModel(
        LlamaModel(ModelSource.path(model.path)),
        params: ModelParams(
          device: device,
          contextSize: 1024,
          numberOfThreads: device == ComputeDevice.cpu ? 2 : 0,
        ),
      );

      void record(Map<String, Object?> turn) {
        final entry = {'device': device.name, ...turn};
        records.add(entry);
        debugPrintSynchronously('LITERT_USAGE ${jsonEncode(entry)}');
      }

      Future<void> completed(
        String name,
        List<LlamaChatMessage> messages, {
        required int promptTokens,
        int? cap,
      }) async {
        final reply = await engine
            .create(
              messages,
              params: _params.copyWith(maxTokens: cap),
              enableThinking: false,
            )
            .collect();
        final visible = await engine.tokenize(reply.text, addSpecial: false);
        final usage = reply.usage;
        record({
          'case': name,
          'text': reply.text,
          'finish': reply.finishReason?.name,
          'visible_tokens': visible.length,
          'usage': usage?.toJson(),
        });
        expect(usage, isNotNull, reason: '$name requires native usage ABI 1');
        expect(usage!.promptTokens, promptTokens);
        expect(usage.completionTokens, visible.length);
        expect(usage.cachedPromptTokens, isNull);
        expect(usage.timeToFirstToken, greaterThan(Duration.zero));
        expect(usage.timeToFirstToken, lessThanOrEqualTo(usage.duration!));
        expect(reply.thinking, isEmpty);
        if (cap == null) {
          expect(reply.finishReason, LlamaFinishReason.stop);
          expect(reply.text.trim(), '4');
        } else {
          expect(reply.finishReason, LlamaFinishReason.length);
          expect(usage.completionTokens, cap);
        }
      }

      await completed('completed', [_active], promptTokens: 23);
      await completed('one_history_pair', [
        ..._history.skip(2),
        _active,
      ], promptTokens: 43);
      await completed('two_history_pairs', [
        ..._history,
        _active,
      ], promptTokens: 60);
      await completed(
        'max_tokens',
        const [
          LlamaChatMessage.fromText(
            role: LlamaChatRole.user,
            text:
                'Write a numbered list of 100 distinct animals, one per line.',
          ),
        ],
        promptTokens: 25,
        cap: 128,
      );

      final session = ChatSession(engine);
      _history.forEach(session.addMessage);
      final cancelled = session
          .create(
            const [
              LlamaTextContent('What is 2 + 2? Reply with only the number.'),
            ],
            params: _params,
            enableThinking: false,
          )
          .map((chunk) {
            expect(chunk.usage, isNull);
            expect(chunk.text, isEmpty);
            return chunk;
          })
          .drain<void>();
      engine.cancelGeneration();
      await expectLater(cancelled, throwsA(isA<LlamaStateException>()));
      expect(session.history, _history);
      session.reset();
      record({
        'case': 'cancel_and_reset',
        'history_length': session.history.length,
        'usage': null,
      });
      expect(session.history, isEmpty);
      await completed('after_reset', [
        ...session.history,
        _active,
      ], promptTokens: 23);
      expect(await engine.getBackendName(), 'LiteRT-LM ${device.name}');
    });
  }
}
