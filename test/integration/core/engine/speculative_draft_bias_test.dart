@TestOn('vm')
@Tags(['local-only'])
@Timeout(Duration(minutes: 10))
library;

import 'dart:io';

import 'package:llamadart/llamadart.dart';
import 'package:test/test.dart';

void main() {
  final model = Platform.environment['LLAMADART_QWEN3_MODEL'];
  final draftModel =
      Platform.environment['LLAMADART_QWEN3_DRAFT_MODEL'] ?? model;
  final backend =
      switch (Platform.environment['LLAMADART_SPECULATIVE_BIAS_BACKEND']) {
        null || 'cpu' => GpuBackend.cpu,
        'metal' => GpuBackend.metal,
        final value => throw ArgumentError.value(
          value,
          'LLAMADART_SPECULATIVE_BIAS_BACKEND',
        ),
      };
  final skip = model == null
      ? 'Set LLAMADART_QWEN3_MODEL to Qwen3-0.6B-Q4_K_M.gguf.'
      : null;
  late LlamaEngine engine;
  late SpeculativeDecodingConfig draft;

  setUpAll(() async {
    if (model == null) return;
    engine = LlamaEngine(LlamaBackend());
    addTearDown(engine.dispose);
    await engine.loadModel(
      model,
      modelParams: ModelParams(
        contextSize: 2048,
        gpuLayers: backend == GpuBackend.metal ? 99 : 0,
        preferredBackend: backend,
        numberOfThreads: 2,
        numberOfThreadsBatch: 2,
      ),
    );
    final activeBackend = await engine.getBackendName();
    expect(activeBackend.toLowerCase(), contains(backend.name));
    draft = SpeculativeDecodingConfig.draftSimple(
      draftModel: ModelSource.path(draftModel!),
      draftTokenMax: 4,
    );
  });

  const messages = [
    LlamaChatMessage.fromText(
      role: LlamaChatRole.user,
      text: 'Reply with exactly: alpha',
    ),
  ];
  const params = GenerationParams(
    maxTokens: 24,
    temp: 0,
    seed: 1,
    reusePromptPrefix: false,
  );

  Future<({String text, String? reason, BackendPerfContextData perf})> run(
    GenerationParams params, {
    List<LlamaChatMessage> messages = messages,
  }) async {
    final chunks = await engine
        .create(messages, params: params, enableThinking: false)
        .toList();
    return (
      text: chunks
          .map((chunk) => chunk.choices.first.delta.content ?? '')
          .join(),
      reason: chunks.last.choices.first.finishReason,
      perf: (await engine.getPerformanceContext())!,
    );
  }

  void report(String name, String? reason, BackendPerfContextData perf) {
    print(
      '${backend.name} $name: reason=$reason eval=${perf.evalTokens} '
      'drafted=${perf.speculativeDraftTokens} '
      'accepted=${perf.speculativeAcceptedDraftTokens}',
    );
  }

  test('ignoreEos keeps the target and draft aligned', skip: skip, () async {
    final (:reason, :perf, text: _) = await run(
      params.copyWith(ignoreEos: true, speculativeDecodingConfig: draft),
    );
    report('ignoreEos', reason, perf);
    expect(reason, 'length');
    expect(perf.evalTokens, params.maxTokens);
    expect(perf.speculativeDraftTokens, greaterThan(0));
    expect(perf.speculativeAcceptedDraftTokens, perf.speculativeDraftTokens);
  });

  test(
    'negative infinity keeps the banned token out of drafts',
    skip: skip,
    () async {
      final unbiased = await run(params);
      final banned = (await engine.tokenize(
        unbiased.text,
        addSpecial: false,
      )).first;
      final biased = params.copyWith(
        logitBias: {banned: double.negativeInfinity},
      );
      final baseline = await run(biased);
      final (:text, :reason, :perf) = await run(
        biased.copyWith(speculativeDecodingConfig: draft),
      );
      report('negative infinity', reason, perf);
      expect(text, baseline.text);
      expect(perf.speculativeDraftTokens, greaterThan(0));
      expect(perf.speculativeAcceptedDraftTokens, perf.speculativeDraftTokens);
    },
  );
}
