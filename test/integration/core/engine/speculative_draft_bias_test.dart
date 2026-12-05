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
      // At most three tokens per verification call keeps CPU on the
      // single-token decode kernels.
      draftTokenMax: 2,
    );
  });

  const params = GenerationParams(
    maxTokens: 24,
    temp: 0,
    seed: 1,
    // The drafter does not apply repetition penalties.
    penalty: 1.0,
    reusePromptPrefix: false,
  );

  Future<({String text, String? reason, BackendPerfContextData perf})> run(
    String prompt,
    GenerationParams params,
  ) async {
    final chunks = await engine
        .create(
          [LlamaChatMessage.fromText(role: LlamaChatRole.user, text: prompt)],
          params: params,
          enableThinking: false,
        )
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

  Future<BackendPerfContextData> checkDraft(
    String name,
    String prompt,
    GenerationParams params,
  ) async {
    final baseline = backend == GpuBackend.cpu
        ? await run(prompt, params)
        : null;
    final (:text, :reason, :perf) = await run(
      prompt,
      params.copyWith(speculativeDecodingConfig: draft),
    );
    report(name, reason, perf);
    if (baseline != null) {
      expect(text, baseline.text);
      expect(reason, 'length');
      expect(perf.evalTokens, params.maxTokens);
      expect(perf.speculativeDraftTokens, greaterThan(0));
      expect(perf.speculativeAcceptedDraftTokens, perf.speculativeDraftTokens);
    }
    return perf;
  }

  test('ignoreEos keeps the target and draft aligned', skip: skip, () async {
    final perf = await checkDraft(
      'ignoreEos',
      'Reply with exactly: alpha',
      params.copyWith(ignoreEos: true),
    );
    if (backend == GpuBackend.metal) {
      final acceptance =
          perf.speculativeAcceptedDraftTokens! / perf.speculativeDraftTokens!;
      expect(
        acceptance >= 0.8,
        isTrue,
        reason: 'Draft acceptance: $acceptance',
      );
    }
  });

  test(
    'negative infinity keeps a later banned token out of drafts',
    skip: skip,
    () async {
      const prompt = 'Write three short sentences about the ocean.';
      final longer = params.copyWith(maxTokens: 32);
      final unbiased = await run(prompt, longer);
      final tokens = await engine.tokenize(unbiased.text, addSpecial: false);
      // The target samples the first token before the drafter can propose it.
      await checkDraft(
        'late negative infinity',
        prompt,
        longer.copyWith(logitBias: {tokens[2]: double.negativeInfinity}),
      );
    },
  );
}
