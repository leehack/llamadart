part of 'runner.dart';

/// Optional public speculative-decoding API boundary.
abstract interface class SpeculativeValidationEngine {
  /// Names of `LlamaEngineCapabilities.speculativeDecodingStrategies`.
  Future<List<String>> speculativeStrategies();

  /// One greedy request, optionally with [config]: `strategy` names a
  /// [SpeculativeDecodingStrategy]; `ngram_size_n`, `ngram_size_m`,
  /// `draft_model` and `draft_token_max` map to the same-named options.
  /// Records the text, counters and the type of any [LlamaException].
  Future<Map<String, dynamic>> speculativeRun(
    String prompt, {
    required int maxTokens,
    required bool chat,
    Map<String, Object>? config,
  });
}

mixin _PublicSpeculativeValidation implements SpeculativeValidationEngine {
  LlamaEngine get _engine;

  @override
  Future<List<String>> speculativeStrategies() async => [
    for (final strategy
        in (await _engine.capabilities).speculativeDecodingStrategies)
      strategy.name,
  ]..sort();

  @override
  Future<Map<String, dynamic>> speculativeRun(
    String prompt, {
    required int maxTokens,
    required bool chat,
    Map<String, Object>? config,
  }) async {
    final draft = config?['draft_model'] as String?;
    final speculative = config == null
        ? null
        : switch (SpeculativeDecodingStrategy.values.byName(
            config['strategy'] as String,
          )) {
            SpeculativeDecodingStrategy.ngramSimple =>
              SpeculativeDecodingConfig.ngramSimple(
                ngramSizeN: config['ngram_size_n'] as int?,
                ngramSizeM: config['ngram_size_m'] as int?,
              ),
            SpeculativeDecodingStrategy.draftSimple =>
              SpeculativeDecodingConfig.draftSimple(
                draftModel: draft == null ? null : ModelSource.parse(draft),
                draftTokenMax: config['draft_token_max'] as int?,
              ),
            SpeculativeDecodingStrategy.mtp =>
              const SpeculativeDecodingConfig.mtp(),
            final strategy => throw ArgumentError.value(
              strategy,
              'strategy',
              'not exercised by the validation pack',
            ),
          };
    final params = GenerationParams(
      maxTokens: maxTokens,
      temp: 0,
      seed: 1,
      topK: 1,
      penalty: 1,
      speculativeDecodingConfig: speculative,
    );
    final result = <String, dynamic>{};
    try {
      result['content'] = chat
          ? (await _engine
                    .create(
                      [
                        LlamaChatMessage.fromText(
                          role: LlamaChatRole.user,
                          text: prompt,
                        ),
                      ],
                      params: params,
                      enableThinking: false,
                    )
                    .collect())
                .text
          : await _engine.generate(prompt, params: params).join();
      result['perf'] = _perfJson(await _engine.getPerformanceContext());
    } on LlamaException catch (error) {
      result['error_type'] = error.runtimeType.toString();
      result['llama_exception'] = true;
      result['unsupported'] = error is LlamaUnsupportedException;
    }
    return result;
  }
}

extension _SpeculativeValidation on ValidationRunner {
  Future<Map<String, dynamic>> _speculativeCase(
    String id,
    String location,
  ) async {
    if (engine is! SpeculativeValidationEngine) {
      return {'status': 'NOT_RUN', 'reason': 'speculative_adapter_unavailable'};
    }
    final adapter = engine as SpeculativeValidationEngine;
    final diagnostics = await _checked(engine.diagnostics);
    final expected = expectedSpeculativeCapability(
      profile,
      web: engine.isWeb,
      diagnostics: diagnostics,
    );
    final evidence = <String, dynamic>{
      'diagnostics': diagnostics,
      'web': engine.isWeb,
    };
    _partialCaseEvidence = evidence;
    if (expected == null) {
      return {
        ...evidence,
        'status': 'NOT_RUN',
        'reason': 'speculative_profile_or_host_unqualified',
      };
    }
    final fixture = profile.fixtures['speculative_decoding'] as Map;
    final maxTokens = fixture['max_tokens'] as int;
    Future<Map<String, dynamic>> run({
      Map<String, Object>? config,
      String? prompt,
    }) => _checked(
      () => adapter.speculativeRun(
        prompt ?? fixture['prompt'] as String,
        maxTokens: maxTokens,
        chat: !expected,
        config: config,
      ),
    );
    _operationPhase = 'speculative.$id';
    evidence['strategies'] = await _checked(adapter.speculativeStrategies);
    if (!expected) {
      evidence['ngram_rejection'] = await run(
        config: const {'strategy': 'ngramSimple'},
        prompt: _shortPrompt,
      );
      evidence['recovery'] = await run(prompt: _shortPrompt);
    } else if (id != 'F01.capability') {
      evidence['baseline'] = await run();
      switch (id) {
        case 'F02.ngram':
          evidence['ngram'] = await run(
            config: {
              'strategy': 'ngramSimple',
              'ngram_size_n': fixture['ngram_size_n'] as int,
              'ngram_size_m': fixture['ngram_size_m'] as int,
            },
          );
        case 'F03.draft_model':
          evidence['draft'] = await run(
            config: {
              'strategy': 'draftSimple',
              'draft_model': location,
              'draft_token_max': fixture['draft_token_max'] as int,
            },
          );
        default:
          evidence['mtp_without_load'] = await run(
            config: const {'strategy': 'mtp'},
          );
          evidence['missing_draft_model'] = await run(
            config: {
              'strategy': 'draftSimple',
              'draft_model': '$location.missing',
              'draft_token_max': fixture['draft_token_max'] as int,
            },
          );
          evidence['recovery'] = await run();
      }
    }
    return {
      ...evidence,
      'status':
          validSpeculativeCaseEvidence(
            id,
            evidence,
            profile,
            web: engine.isWeb,
            diagnostics: diagnostics,
          )
          ? 'PASS'
          : 'FAIL',
    };
  }
}
