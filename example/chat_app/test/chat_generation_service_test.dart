import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:llamadart/llamadart.dart';
import 'package:llamadart_chat_example/models/chat_settings.dart';
import 'package:llamadart_chat_example/services/chat_generation_service.dart';

void main() {
  const service = ChatGenerationService();

  group('ChatGenerationService', () {
    test('builds generation params from settings', () {
      const settings = ChatSettings(
        maxTokens: 1234,
        temperature: 0.4,
        topK: 7,
        topP: 0.8,
        minP: 0.2,
        penalty: 1.3,
      );

      final params = service.buildParams(
        settings,
        capabilities: const LlamaEngineCapabilities(
          isSupported: true,
          runtime: LlamaRuntime.llamaCpp,
          supportsMinP: true,
          supportsPenalty: true,
          supportsStreamBatching: true,
        ),
      );

      expect(params.maxTokens, 1234);
      expect(params.temp, 0.4);
      expect(params.topK, 7);
      expect(params.topP, 0.8);
      expect(params.minP, 0.2);
      expect(params.penalty, 1.3);
      expect(params.stopSequences, isEmpty);
    });

    test('sends the default Min-P when the runtime lacks it', () {
      const defaults = GenerationParams();
      const settings = ChatSettings(minP: 0.2, penalty: 1.3);

      final params = service.buildParams(
        settings,
        capabilities: const LlamaEngineCapabilities(
          isSupported: true,
          runtime: LlamaRuntime.llamaCpp,
          supportsPenalty: true,
        ),
      );

      expect(params.minP, defaults.minP);
      expect(params.penalty, 1.3);
      expect(
        params.streamBatchTokenThreshold,
        defaults.streamBatchTokenThreshold,
      );
    });

    test('flushes every token only on LiteRT-LM', () {
      const defaults = GenerationParams();
      for (final runtime in LlamaRuntime.values) {
        final params = service.buildParams(
          const ChatSettings(),
          capabilities: LlamaEngineCapabilities(
            isSupported: true,
            runtime: runtime,
            supportsStreamBatching: true,
          ),
        );

        expect(
          params.streamBatchTokenThreshold,
          runtime == LlamaRuntime.liteRtLm
              ? 1
              : defaults.streamBatchTokenThreshold,
          reason: runtime.name,
        );
      }
    });

    test('sends defaults before a model loads', () {
      const defaults = GenerationParams();
      const settings = ChatSettings(minP: 0.2, penalty: 1.3);

      final params = service.buildParams(
        settings,
        capabilities: noEngineCapabilities,
      );

      expect(params.minP, defaults.minP);
      expect(params.penalty, defaults.penalty);
    });

    for (final streamBatching in <bool>[true, false]) {
      test('sends only options a LiteRT-LM runtime applies, '
          'stream batching $streamBatching', () {
        const defaults = GenerationParams();
        const settings = ChatSettings(
          maxTokens: 1234,
          temperature: 0.4,
          topK: 7,
          topP: 0.8,
          minP: 0.2,
          penalty: 1.3,
        );

        final params = service.buildParams(
          settings,
          capabilities: LlamaEngineCapabilities(
            isSupported: true,
            runtime: LlamaRuntime.liteRtLm,
            supportsStreamBatching: streamBatching,
          ),
        );

        expect(params.maxTokens, 1234);
        expect(params.temp, 0.4);
        expect(params.topK, 7);
        expect(params.topP, 0.8);
        expect(params.minP, defaults.minP);
        expect(params.penalty, defaults.penalty);
        expect(
          params.streamBatchTokenThreshold,
          streamBatching ? 1 : defaults.streamBatchTokenThreshold,
        );
      });
    }

    test('sends a LiteRT-LM penalty only from 1.0 up', () {
      const defaults = GenerationParams();
      for (final (penalty, expected) in [
        (1.3, 1.3),
        (1.0, 1.0),
        (0.9, defaults.penalty),
      ]) {
        final params = service.buildParams(
          ChatSettings(penalty: penalty),
          capabilities: const LlamaEngineCapabilities(
            isSupported: true,
            runtime: LlamaRuntime.liteRtLm,
            supportsPenalty: true,
          ),
        );

        expect(params.penalty, expected, reason: '$penalty');
      }
    });

    test('accumulates stream updates and metrics', () async {
      final updates = <GenerationStreamUpdate>[];
      final result = await service.consumeStream(
        stream: Stream<LlamaCompletionChunk>.fromIterable(
          <LlamaCompletionChunk>[
            _chunk(content: 'Hel', thinking: 'a'),
            _chunk(content: 'lo', thinking: 'b'),
          ],
        ),
        thinkingEnabled: true,
        uiNotifyIntervalMs: -1,
        cleanResponse: (value) => value,
        shouldContinue: () => true,
        onUpdate: updates.add,
      );

      expect(result.fullResponse, 'Hello');
      expect(result.fullThinking, 'ab');
      expect(result.generatedTokens, 2);
      expect(result.firstTokenLatencyMs, isNotNull);
      expect(result.elapsedMs, greaterThanOrEqualTo(0));
      expect(result.decodeElapsedMs, greaterThanOrEqualTo(0));
      expect(updates.length, greaterThanOrEqualTo(2));
      expect(updates.last.cleanText, 'Hello');
      expect(updates.last.fullThinking, 'ab');
      expect(updates.last.shouldNotify, isTrue);
    });

    test('does not count the whitespace chunk that ends a reply', () async {
      final updates = <GenerationStreamUpdate>[];
      final result = await service.consumeStream(
        stream: Stream<LlamaCompletionChunk>.fromIterable(
          <LlamaCompletionChunk>[
            _chunk(content: '4'),
            _chunk(content: '\n'),
            _chunk(),
          ],
        ),
        thinkingEnabled: true,
        uiNotifyIntervalMs: -1,
        cleanResponse: (value) => value,
        shouldContinue: () => true,
        onUpdate: updates.add,
      );

      expect(result.fullResponse, '4\n');
      expect(updates.last.cleanText, '4\n');
      expect(result.generatedTokens, 2);
      expect(
        updates.fold<int>(0, (sum, update) => sum + update.generatedTokenDelta),
        2,
      );
    });

    test('keeps up with fast streamed bursts before completion', () async {
      const burstGap = Duration(milliseconds: 24);
      const burst = '01234567890123456789😀01234567890123456789';
      const burstCount = 24;
      final chunks = StreamController<LlamaCompletionChunk>();
      final updates = <String>[];
      final consumption = service.consumeStream(
        stream: chunks.stream,
        thinkingEnabled: false,
        uiNotifyIntervalMs: 16,
        cleanResponse: (value) => value,
        shouldContinue: () => true,
        onUpdate: (update) {
          if (update.shouldNotify) updates.add(update.cleanText);
        },
      );

      for (var i = 0; i < burstCount - 1; i++) {
        chunks.add(_chunk(content: burst));
        await Future<void>.delayed(burstGap);
      }
      await Future<void>.delayed(burstGap);
      final visibleBeforeLastBurst = updates.last.length;
      chunks.add(_chunk(content: burst));
      await chunks.close();
      final result = await consumption;

      expect(result.fullResponse, burst * burstCount);
      expect(result.generatedTokens, burstCount);
      expect(updates.first.length, lessThan(burst.length));
      expect(
        result.fullResponse.length - visibleBeforeLastBurst,
        lessThanOrEqualTo(burst.length),
      );
      expect(updates.last, result.fullResponse);
      for (final update in updates) {
        expect(update.codeUnits.last, isNot(inInclusiveRange(0xD800, 0xDBFF)));
      }
    });

    test('publishes the last reveal step while the stream is idle', () async {
      final chunks = StreamController<LlamaCompletionChunk>();
      final revealed = Completer<void>();
      final consumption = service.consumeStream(
        stream: chunks.stream,
        thinkingEnabled: false,
        uiNotifyIntervalMs: 100,
        cleanResponse: (value) => value,
        shouldContinue: () => true,
        onUpdate: (update) {
          if (update.shouldNotify && update.cleanText == 'AB') {
            revealed.complete();
          }
        },
      );

      chunks.add(_chunk(content: 'A'));
      chunks.add(_chunk(content: 'B'));
      try {
        await revealed.future.timeout(const Duration(milliseconds: 500));
      } finally {
        await chunks.close();
        await consumption;
      }
    });

    test('stops revealing when the turn is cancelled', () async {
      var active = true;
      final updates = <GenerationStreamUpdate>[];
      const reply = 'Some text to reveal';
      final result = await service.consumeStream(
        stream: Stream.value(_chunk(content: reply)),
        thinkingEnabled: false,
        uiNotifyIntervalMs: 16,
        cleanResponse: (value) => value,
        shouldContinue: () => active,
        onUpdate: (update) {
          updates.add(update);
          active = false;
        },
      );

      expect(updates.single.cleanText, 'S');
      expect(result.fullResponse, reply);
      expect(result.generatedTokens, 1);
    });

    test('smooths large streamed chunks and flushes final text', () async {
      final longChunk = List<String>.filled(260, 'x').join();
      final updates = <GenerationStreamUpdate>[];

      final result = await service.consumeStream(
        stream: Stream<LlamaCompletionChunk>.fromIterable(
          <LlamaCompletionChunk>[_chunk(content: longChunk)],
        ),
        thinkingEnabled: false,
        uiNotifyIntervalMs: -1,
        cleanResponse: (value) => value,
        shouldContinue: () => true,
        onUpdate: updates.add,
      );

      expect(result.fullResponse, longChunk);
      expect(updates.length, greaterThanOrEqualTo(2));
      expect(updates.first.cleanText.length, lessThan(longChunk.length));
      expect(updates.last.cleanText, longChunk);
      expect(updates.last.shouldNotify, isTrue);
    });
  });
}

LlamaCompletionChunk _chunk({String? content, String? thinking}) {
  return LlamaCompletionChunk(
    id: 'id',
    object: 'chat.completion.chunk',
    created: 1,
    model: 'mock',
    choices: <LlamaCompletionChunkChoice>[
      LlamaCompletionChunkChoice(
        index: 0,
        delta: LlamaCompletionChunkDelta(content: content, thinking: thinking),
      ),
    ],
  );
}
