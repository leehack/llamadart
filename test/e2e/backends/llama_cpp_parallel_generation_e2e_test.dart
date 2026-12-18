@TestOn('vm')
@Tags(['local-only', 'e2e'])
@Timeout(Duration(minutes: 15))
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:llamadart/llamadart.dart';
import 'package:test/test.dart';

/// Runs `ModelParams.maxParallelGenerations` on a real chat GGUF and backend.
///
/// Set `PARALLEL_GENERATION_MODEL` to a GGUF chat model. Optional:
/// `PARALLEL_GENERATION_BACKEND` (default `cpu`), `PARALLEL_GENERATION_SLOTS`
/// (3), `PARALLEL_GENERATION_THREADS` (4) and
/// `PARALLEL_GENERATION_MIN_SPEEDUP` (1.2), the least aggregate-over-solo
/// token rate that the co-batched run must reach.
///
/// GPU co-batched output is not bit-equal to a solo run, so the checks cover
/// completion, finish reasons, cancel isolation and throughput, not text.
void main() {
  final environment = Platform.environment;
  final model = environment['PARALLEL_GENERATION_MODEL'];
  final backendName = environment['PARALLEL_GENERATION_BACKEND'] ?? 'cpu';
  final slots = int.parse(environment['PARALLEL_GENERATION_SLOTS'] ?? '3');
  final threads = int.parse(environment['PARALLEL_GENERATION_THREADS'] ?? '4');
  final minSpeedup = double.parse(
    environment['PARALLEL_GENERATION_MIN_SPEEDUP'] ?? '1.2',
  );
  final backend = GpuBackend.values.byName(backendName);
  const perGenerationContext = 2048;
  const subjects = [
    'a lighthouse keeper',
    'a river that remembers',
    'the last train home',
    'a garden on the moon',
  ];

  late LlamaEngine engine;

  List<LlamaChatMessage> story(int index) => [
    LlamaChatMessage.fromText(
      role: LlamaChatRole.user,
      text: 'Write a long story about ${subjects[index % subjects.length]}.',
    ),
  ];

  GenerationParams params(int maxTokens) => GenerationParams(
    maxTokens: maxTokens,
    temp: 0.7,
    seed: 3,
    ignoreEos: true,
    reusePromptPrefix: false,
    streamBatchTokenThreshold: 1,
  );

  void report(String name, Map<String, Object?> values) => print(
    'PARALLEL_GENERATION_E2E ${jsonEncode({'case': name, 'backend': backendName, 'slots': slots, 'threads': threads, ...values})}',
  );

  setUpAll(() async {
    expect(
      model,
      isNotNull,
      reason: 'Set PARALLEL_GENERATION_MODEL to a GGUF chat model',
    );
    engine = LlamaEngine(LlamaBackend());
    await engine.loadModel(
      model!,
      modelParams: ModelParams(
        contextSize: perGenerationContext * slots,
        gpuLayers: backend == GpuBackend.cpu ? 0 : ModelParams.maxGpuLayers,
        preferredBackend: backend,
        numberOfThreads: threads,
        numberOfThreadsBatch: threads,
        maxParallelGenerations: slots,
      ),
    );
    await engine.create(story(0), params: params(8)).collect();
  });
  tearDownAll(() => engine.dispose());

  test('reports the capability and the per-generation context', () async {
    expect((await engine.capabilities).supportsParallelGeneration, isTrue);
    expect(await engine.getContextSize(), perGenerationContext);
    expect((await engine.getLoadReport())?.contextSize, perGenerationContext);
  });

  test('completes every concurrent generation with its own usage', () async {
    const maxTokens = 64;
    final completions = await Future.wait([
      for (var i = 0; i < slots; i++)
        engine.create(story(i), params: params(maxTokens)).collect(),
    ]);
    for (final completion in completions) {
      expect(completion.text + completion.thinking, isNotEmpty);
      expect(completion.finishReason, LlamaFinishReason.length);
      expect(completion.usage!.completionTokens, maxTokens);
      expect(completion.usage!.promptTokens, greaterThan(0));
    }
    report('completion', {
      'completion_tokens': [
        for (final completion in completions)
          completion.usage!.completionTokens,
      ],
    });
  });

  test('co-batching raises the aggregate token rate', () async {
    const maxTokens = 96;
    final solo = Stopwatch()..start();
    final single = await engine
        .create(story(0), params: params(maxTokens))
        .collect();
    solo.stop();
    final together = Stopwatch()..start();
    final completions = await Future.wait([
      for (var i = 0; i < slots; i++)
        engine.create(story(i), params: params(maxTokens)).collect(),
    ]);
    together.stop();

    final soloRate =
        single.usage!.completionTokens / solo.elapsedMilliseconds * 1000;
    final aggregateRate =
        completions.fold<int>(0, (sum, c) => sum + c.usage!.completionTokens) /
        together.elapsedMilliseconds *
        1000;
    report('throughput', {
      'solo_tokens_per_second': soloRate,
      'aggregate_tokens_per_second': aggregateRate,
      'speedup': aggregateRate / soloRate,
    });
    expect(aggregateRate, greaterThanOrEqualTo(soloRate * minSpeedup));
  });

  test('cancelling one stream does not disturb the others', () async {
    const maxTokens = 160;
    final first = Completer<void>();
    final cancelled = engine.create(story(0), params: params(1000)).listen((_) {
      if (!first.isCompleted) first.complete();
    });
    final others = [
      for (var i = 1; i < slots; i++)
        engine.create(story(i), params: params(maxTokens)).collect(),
    ];
    await first.future;
    await cancelled.cancel();

    final replacement = engine
        .create(story(0), params: params(maxTokens))
        .collect();
    for (final completion in await Future.wait([...others, replacement])) {
      expect(completion.finishReason, LlamaFinishReason.length);
      expect(completion.usage!.completionTokens, maxTokens);
    }
  });

  test('the request beyond the limit fails at once', () async {
    final running = [
      for (var i = 0; i < slots; i++)
        engine.create(story(i), params: params(64)).collect(),
    ];
    await expectLater(
      engine.create(story(slots), params: params(8)).collect(),
      throwsA(
        isA<LlamaStateException>().having(
          (error) => error.message,
          'message',
          contains('maxParallelGenerations=$slots'),
        ),
      ),
    );
    for (final completion in await Future.wait(running)) {
      expect(completion.usage!.completionTokens, 64);
    }
  });

  test('cancelGeneration ends every running stream', () async {
    final started = <Future<void>>[];
    final ended = <Future<void>>[];
    for (var i = 0; i < slots; i++) {
      final first = Completer<void>();
      final done = Completer<void>();
      started.add(first.future);
      ended.add(done.future);
      engine
          .create(story(i), params: params(1000))
          .listen(
            (_) {
              if (!first.isCompleted) first.complete();
            },
            onError: (Object error) {
              if (!first.isCompleted) first.completeError(error);
            },
            onDone: done.complete,
          );
    }
    await Future.wait(started);
    engine.cancelGeneration();
    await Future.wait(ended).timeout(const Duration(seconds: 30));

    final after = await engine.create(story(0), params: params(16)).collect();
    expect(after.usage!.completionTokens, 16);
  });
}
