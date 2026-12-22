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
const _longPrompt =
    'Write a numbered list of 100 distinct animals, one per line.';
const _longPromptTokens = 25;
const _outputCap = 128;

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

  for (final device in [
    ComputeDevice.cpu,
    if (Platform.isAndroid) ComputeDevice.gpu,
  ]) {
    testWidgets('native LiteRT-LM ${device.name} per-request usage', (_) async {
      final chat = _ChatObserver();
      final engine = LlamaEngine(LlamaBackend(), observers: [chat]);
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
            text: _longPrompt,
          ),
        ],
        promptTokens: _longPromptTokens,
        cap: _outputCap,
      );

      final session = ChatSession(engine);
      Future<void> resetAndComplete(String name) async {
        session.reset();
        expect(session.history, isEmpty);
        await completed(name, [...session.history, _active], promptTokens: 23);
      }

      _history.forEach(session.addMessage);
      final earlyChunks = <LlamaCompletionChunk>[];
      final early = session
          .create(_active.parts, params: _params, enableThinking: false)
          .map(earlyChunks.add)
          .drain<void>();
      engine.cancelGeneration();
      await expectLater(early, throwsA(isA<LlamaStateException>()));
      final earlyUsage = earlyChunks.map((chunk) => chunk.usage).nonNulls;
      final earlyPerf = await engine.getPerformanceContext();
      record({
        'case': 'cancel_before_dispatch',
        'chunks': earlyChunks.length,
        'text': earlyChunks.map((chunk) => chunk.text).join(),
        'usage': earlyUsage.lastOrNull?.toJson(),
        'native_prompt_eval_tokens': earlyPerf?.promptEvalTokens,
      });
      expect(earlyChunks.map((chunk) => chunk.text).join(), isEmpty);
      expect(earlyUsage, isEmpty);
      expect(earlyPerf, isNull);
      expect(session.history, _history);
      await resetAndComplete('after_pre_dispatch_reset');

      chat.result = null;
      var sawText = false;
      final reply = await session
          .create(
            const [LlamaTextContent(_longPrompt)],
            params: _params.copyWith(
              maxTokens: _outputCap,
              streamBatchTokenThreshold: 1,
            ),
            enableThinking: false,
          )
          .map((chunk) {
            if (!sawText && chunk.text.isNotEmpty) {
              sawText = true;
              expect(chunk.finishReason, isNull);
              engine.cancelGeneration();
            }
            return chunk;
          })
          .collect();
      final usage = reply.usage;
      final visible = await engine.tokenize(reply.text, addSpecial: false);
      record({
        'case': 'cancel_after_first_text',
        'text': reply.text,
        'visible_tokens': visible.length,
        'cancelled': chat.result?.cancelled,
        'usage': usage?.toJson(),
      });
      expect(sawText, isTrue);
      expect(chat.result?.cancelled, isTrue);
      expect(chat.result?.error, isNull);
      expect(
        usage,
        isNotNull,
        reason: 'dispatched cancellation must report usage',
      );
      expect(usage!.promptTokens, _longPromptTokens);
      expect(visible, isNotEmpty);
      // Native decoding can advance while the first text travels to Dart.
      expect(usage.completionTokens, greaterThanOrEqualTo(visible.length));
      expect(usage.completionTokens, lessThan(_outputCap));
      expect(usage.cachedPromptTokens, isNull);
      expect(usage.timeToFirstToken, greaterThan(Duration.zero));
      expect(usage.timeToFirstToken, lessThanOrEqualTo(usage.duration!));
      expect(reply.thinking, isEmpty);
      expect(session.history, hasLength(2));
      await resetAndComplete('after_dispatched_reset');
      expect(await engine.getBackendName(), 'LiteRT-LM ${device.name}');
    });
  }
}

final class _ChatObserver extends LlamaEngineObserver {
  LlamaOperationResult? result;

  @override
  LlamaOperationObserver? onStart(LlamaOperation operation) =>
      operation is LlamaChatOperation ? _ChatResult(this) : null;
}

final class _ChatResult extends LlamaOperationObserver {
  _ChatResult(this.observer);

  final _ChatObserver observer;

  @override
  void onEnd(LlamaOperationResult result) => observer.result = result;
}
