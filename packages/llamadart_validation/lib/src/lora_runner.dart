part of 'runner.dart';

extension _PublicLoraValidation on PublicValidationEngine {
  Future<Map<String, dynamic>> _loraRefusal(
    Future<void> Function() attempt,
  ) async {
    try {
      await attempt();
      return {'ready': _engine.isReady};
    } on LlamaException catch (error) {
      return {
        'error_type': error.runtimeType.toString(),
        'ready': _engine.isReady,
      };
    }
  }
}

extension _LoraValidation on ValidationRunner {
  Future<Map<String, dynamic>> _loraSnapshot(
    LlamaEngine llama, {
    required bool scores,
  }) async {
    final fixture = profile.fixtures['lora'] as Map;
    final liteRt = profile.runtime == 'litert';
    final prompt = fixture[liteRt ? 'litert_prompt' : 'prompt'] as String;
    final params = GenerationParams(
      maxTokens: fixture['max_tokens'] as int,
      temp: fixture['temperature'] as double,
      seed: fixture['seed'] as int,
      reusePromptPrefix: false,
    );
    final text = await _checked(
      () async => liteRt
          ? (await llama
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
          : await llama.generate(prompt, params: params).join(),
    );
    return {
      'text': text,
      if (scores)
        'top': [
          for (final entry in (await _checked(
            () => llama.scoreNextToken(
              prompt,
              topK: fixture['top_k'] as int,
              reusePromptPrefix: false,
            ),
          )).top)
            entry.toJson(),
        ],
    };
  }

  Future<Map<String, dynamic>> _loraCase(String id, String location) async {
    final adapter = engine;
    if (adapter is! PublicValidationEngine) {
      return {'status': 'NOT_RUN', 'reason': 'lora_adapter_unavailable'};
    }
    final diagnostics = await _checked(engine.diagnostics);
    if (!loraPackApplies(profile, diagnostics, web: engine.isWeb) ||
        !validLoraPreparation(
          profile.loraAdapter,
          _structuredPreparation['lora'],
        )) {
      return {
        'status': 'NOT_RUN',
        'reason': 'lora_profile_or_artifact_unverified',
      };
    }
    final guardPaths = loraGuardPaths;
    if (id == 'L03.guards' && guardPaths == null) {
      return {'status': 'NOT_RUN', 'reason': 'lora_guard_files_unavailable'};
    }
    final llama = adapter._engine;
    Future<Map<String, dynamic>> snapshot() =>
        _loraSnapshot(llama, scores: id != 'L03.guards');
    final evidence = <String, dynamic>{'baseline': await snapshot()};
    _partialCaseEvidence = evidence;
    switch (id) {
      case 'L01.apply_and_scale':
        final source = ModelSource.path(adapter.loraPath!);
        try {
          for (final (label, scale) in [
            ('scale_one', 1.0),
            ('scale_zero', 0.0),
            ('repeat_scale_one', 1.0),
          ]) {
            _operationPhase = 'lora.$label';
            await _checked(() => llama.setLoraSource(source, scale: scale));
            evidence[label] = await snapshot();
          }
        } finally {
          await _checked(llama.clearLoras);
        }
      case 'L02.remove_and_clear':
        final path = adapter.loraPath!;
        final source = ModelSource.path(path);
        final cycles = <Map<String, dynamic>>[];
        evidence['cycles'] = cycles;
        try {
          for (final operation in [
            'removeLoraSource',
            'removeLora',
            'clearLoras',
          ]) {
            _operationPhase = 'lora.$operation';
            if (operation == 'removeLora') {
              // ignore: deprecated_member_use
              await _checked(() => llama.setLora(path));
            } else {
              await _checked(() => llama.setLoraSource(source));
            }
            final adapted = await snapshot();
            await _checked(switch (operation) {
              'removeLoraSource' => () => llama.removeLoraSource(source),
              // ignore: deprecated_member_use
              'removeLora' => () => llama.removeLora(path),
              _ => llama.clearLoras,
            });
            cycles.add({
              'operation': operation,
              'adapted': adapted,
              'recovery': await snapshot(),
            });
          }
        } finally {
          await _checked(llama.clearLoras);
        }
      case 'L03.guards':
        for (final (label, path) in [
          ('missing', guardPaths!.missing),
          ('corrupt', guardPaths.corrupt),
        ]) {
          _operationPhase = 'lora.$label';
          final refusal = await _checked(
            () => adapter._loraRefusal(
              () => llama.setLoraSource(ModelSource.path(path)),
            ),
          );
          evidence[label] = {
            'refusal': refusal,
            if (llama.isReady) 'recovery': await snapshot(),
          };
        }
        if (profile.runtime == 'litert') {
          _operationPhase = 'lora.load_time_refusal';
          final model = LlamaModel(ModelSource.parse(location));
          final params = profile.loadParams as LiteRtLmModelParams;
          final refusal = await _checked(
            () => adapter._loraRefusal(
              () => llama.setModel(
                model,
                params: params.copyWith(
                  loras: [
                    LoraAdapterConfig.source(
                      ModelSource.path(guardPaths.corrupt),
                    ),
                  ],
                ),
              ),
            ),
          );
          _operationPhase = 'lora.load_time_recovery';
          await _checked(() => adapter.load(location, profile));
          evidence['load_time'] = {
            'refusal': refusal,
            'ready_after_reload': llama.isReady,
            'recovery': await snapshot(),
          };
        }
    }
    return {
      ...evidence,
      'status':
          validLoraCaseEvidence(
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
