part of 'runner.dart';

/// Optional public sampler-control boundary; reference adapters need not
/// expose raw generation parameters.
abstract interface class SamplerValidationEngine {
  /// The loaded engine's reported generation controls.
  Future<LlamaEngineCapabilities> samplerCapabilities();

  /// Streams raw [prompt] with exactly [params] and returns the joined text.
  Future<String> generateSampled(String prompt, GenerationParams params);
}

/// Optional generation-time token records for the native sampler cases.
abstract interface class SamplerTokenValidationEngine {
  /// Returns the original stream's token records after raw generation ends.
  Future<List<LlamaGeneratedTokenLogprobs>?> generateSampledTokens(
    String prompt,
    GenerationParams params,
  );
}

mixin _PublicSamplerValidation
    implements SamplerValidationEngine, SamplerTokenValidationEngine {
  LlamaEngine get _engine;

  @override
  Future<LlamaEngineCapabilities> samplerCapabilities() => _engine.capabilities;

  @override
  Future<String> generateSampled(
    String prompt,
    GenerationParams params,
  ) async => (await _engine.generate(prompt, params: params).toList()).join();

  @override
  Future<List<LlamaGeneratedTokenLogprobs>?> generateSampledTokens(
    String prompt,
    GenerationParams params,
  ) async {
    final stream = _engine.generate(prompt, params: params);
    await stream.drain<void>();
    return rawTokenLogprobs(stream);
  }
}

extension _SamplerValidation on ValidationRunner {
  Future<Map<String, dynamic>> _samplerCase(String id) async {
    if (engine is! SamplerValidationEngine) {
      return {'status': 'NOT_RUN', 'reason': 'sampler_adapter_unavailable'};
    }
    final sampler = engine as SamplerValidationEngine;
    final diagnostics = await _checked(engine.diagnostics);
    final capabilities = await _checked(sampler.samplerCapabilities);
    final expected = expectedSamplerCapabilities(
      profile,
      web: engine.isWeb,
      diagnostics: diagnostics,
    );
    final evidence = <String, dynamic>{
      'reported': {
        'penalty': capabilities.supportsPenalty,
        'presence_penalty': capabilities.supportsPresencePenalty,
        'min_p': capabilities.supportsMinP,
        'thinking_budget': capabilities.supportsThinkingBudget,
      },
      'diagnostics': diagnostics,
      'web': engine.isWeb,
    };
    _partialCaseEvidence = evidence;
    if (expected == null) {
      return {
        ...evidence,
        'status': 'NOT_RUN',
        'reason': 'sampler_profile_or_host_unqualified',
      };
    }
    final fixture = profile.fixtures['sampler_controls'] as Map;
    final base = profile.generationParams.copyWith(
      maxTokens: fixture['max_tokens'] as int,
      temp: 0,
      topK: 0,
      topP: 1,
      minP: 0,
      penalty: 1,
      presencePenalty: 0,
    );
    final prompt = fixture['prompt'] as String;
    final budgetPrompt = fixture['budget_prompt'] as String;
    ThinkingBudget budget(int tokens, {bool tagged = true}) => ThinkingBudget(
      maxTokens: tokens,
      startTag: tagged ? fixture['start_tag'] as String : null,
      endTag: tagged ? fixture['end_tag'] as String : null,
      forcedMessage: fixture['forced_message'] as String,
    );
    Future<String> run(String text, GenerationParams params) =>
        _checked(() => sampler.generateSampled(text, params));
    Future<String> rejection(GenerationParams params) async {
      try {
        await sampler.generateSampled(prompt, params);
        return 'accepted';
      } catch (error) {
        return error.runtimeType.toString();
      }
    }

    _operationPhase = 'sampler.$id';
    if (id == 'G01.capability') {
      final probes = <String, GenerationParams>{
        'penalty': base.copyWith(penalty: fixture['repeat_penalty'] as double),
        'presence_penalty': base.copyWith(
          presencePenalty: fixture['presence_penalty'] as double,
        ),
        'min_p': base.copyWith(minP: fixture['unsupported_min_p'] as double),
        'thinking_budget': base.copyWith(
          thinkingBudget: budget((fixture['budgets'] as List).last as int),
        ),
      };
      final rejections = <String, String>{
        for (final flag in samplerCapabilityFlags)
          if (expected[flag] == false) flag: await rejection(probes[flag]!),
      };
      evidence['rejections'] = rejections;
      if (rejections.isNotEmpty) {
        evidence['recovery'] = await _checked(
          () => engine.generate(_shortPrompt, profile, raw: !profile.isChat),
        );
      }
      return {
        ...evidence,
        'status': _validSampler(id, evidence, diagnostics) ? 'PASS' : 'FAIL',
      };
    }
    if (expected.values.any((flag) => flag != true) ||
        (evidence['reported'] as Map).values.any((flag) => flag != true)) {
      return {
        ...evidence,
        'status': 'FAIL',
        'reason': 'required_sampler_capability_missing',
      };
    }
    evidence['model_sha256'] = profile.model['sha256'];
    evidence['config_hash'] = jsonHash(profile.effectiveConfig);
    if (isPenaltySamplerTokenCase(id) ||
        isNativeSamplerTokenCase(id) ||
        isExtendedSamplerCase(id)) {
      final tokenSampler = engine;
      if (tokenSampler is! SamplerTokenValidationEngine) {
        return {
          ...evidence,
          'status': 'NOT_RUN',
          'reason': 'sampler_token_adapter_unavailable',
        };
      }
      await _observeSamplerTokens(
        id,
        tokenSampler as SamplerTokenValidationEngine,
        capabilities,
        base,
        evidence,
      );
      return {
        ...evidence,
        'status': _validSampler(id, evidence, diagnostics) ? 'PASS' : 'FAIL',
      };
    }
    switch (id) {
      case 'G02.min_p':
        final seeds = (fixture['seeds'] as List).cast<int>();
        final sampled = base.copyWith(
          temp: fixture['sampling_temperature'] as double,
        );
        evidence['seeds'] = seeds;
        evidence['greedy'] = await run(prompt, base);
        evidence['filtered'] = [
          for (final seed in seeds)
            await run(
              prompt,
              sampled.copyWith(seed: seed, minP: fixture['min_p'] as double),
            ),
        ];
        evidence['control'] = [
          for (final seed in seeds)
            await run(prompt, sampled.copyWith(seed: seed)),
        ];
        final discrimination =
            profile.fixtures['sampler_control_discrimination'] as Map;
        final intermediate = sampled.copyWith(
          minP: discrimination['intermediate_min_p'] as double,
        );
        for (final key in ['intermediate', 'intermediate_repeat']) {
          evidence[key] = [
            for (final seed in seeds)
              await run(prompt, intermediate.copyWith(seed: seed)),
          ];
        }
        final threshold =
            profile.fixtures['min_p_threshold_discrimination'] as Map;
        evidence['stricter'] = [
          for (final seed in seeds)
            await run(
              prompt,
              sampled.copyWith(
                seed: seed,
                minP: threshold['stricter_min_p'] as double,
              ),
            ),
        ];
      default:
        final budgeted = base.copyWith(
          maxTokens: fixture['budget_max_tokens'] as int,
        );
        evidence['free'] = await run(budgetPrompt, budgeted);
        final trials = <Map<String, dynamic>>[];
        evidence['trials'] = trials;
        for (final tokens in (fixture['budgets'] as List).cast<int>()) {
          trials.add({
            'budget': tokens,
            'prefix': tokens == 0
                ? ''
                : await run(budgetPrompt, budgeted.copyWith(maxTokens: tokens)),
            'output': await run(
              budgetPrompt,
              budgeted.copyWith(thinkingBudget: budget(tokens)),
            ),
          });
        }
        try {
          await sampler.generateSampled(
            budgetPrompt,
            budgeted.copyWith(
              thinkingBudget: budget(
                trials.last['budget'] as int,
                tagged: false,
              ),
            ),
          );
          evidence['untagged_rejection'] = 'accepted';
        } catch (error) {
          evidence['untagged_rejection'] = error.runtimeType.toString();
        }
        evidence['recovery'] = await run(
          budgetPrompt,
          budgeted.copyWith(
            thinkingBudget: budget(trials.last['budget'] as int),
          ),
        );
    }
    return {
      ...evidence,
      'status': _validSampler(id, evidence, diagnostics) ? 'PASS' : 'FAIL',
    };
  }

  Future<void> _observeSamplerTokens(
    String id,
    SamplerTokenValidationEngine sampler,
    LlamaEngineCapabilities capabilities,
    GenerationParams base,
    Map<String, dynamic> evidence,
  ) async {
    final fixture = profile.fixtures['native_sampler_tokens'] as Map;
    final prompt = fixture['prompt'] as String;
    Future<List<LlamaGeneratedTokenLogprobs>?> sample(
      GenerationParams params,
    ) => _checked(() => sampler.generateSampledTokens(prompt, params));

    if (id == 'G09.token_logprobs') {
      evidence['capability_reported'] = capabilities.supportsTokenLogprobs;
      if (!capabilities.supportsTokenLogprobs) {
        evidence['reason'] = 'required_sampler_token_capability_missing';
        return;
      }
      final baseline = profile.fixtures['generated_token_logprobs'] as Map;
      final params = base.copyWith(
        maxTokens: (baseline['positions'] as List).length,
        topLogprobs: baseline['top_logprobs'] as int,
      );
      final trials = <Object?>[];
      evidence['trials'] = trials;
      for (var i = 0; i < 2; i++) {
        final tokens = await sample(params);
        trials.add(tokens?.map((record) => record.toJson()).toList());
      }
      return;
    }

    final dryBreakers = id == 'G17.dry_sequence_breakers'
        ? profile.fixtures['dry_breaker_discrimination'] as Map
        : null;
    final greedy = base.copyWith(
      maxTokens: (dryBreakers?['max_tokens'] ?? fixture['max_tokens']) as int,
      topLogprobs: 0,
    );
    Future<List<int>?> sampleIds(GenerationParams params) async {
      final records = await sample(params);
      return records?.map((record) => record.sampled.token).toList();
    }

    if (isExtendedSamplerCase(id)) {
      await _observeExtendedSampler(
        id,
        capabilities,
        greedy,
        evidence,
        sampleIds,
        dryBreakers,
      );
      return;
    }
    final frequency = greedy.copyWith(
      frequencyPenalty: fixture['frequency_penalty'] as double,
    );
    final controls = profile.fixtures['sampler_controls'] as Map;
    final (control, baseline, variant) = switch (id) {
      'G03.repeat_penalty' => (
        null,
        greedy,
        greedy.copyWith(penalty: controls['repeat_penalty'] as double),
      ),
      'G04.presence_penalty' => (
        null,
        greedy,
        greedy.copyWith(
          presencePenalty: controls['presence_penalty'] as double,
        ),
      ),
      'G06.frequency_penalty' => (
        SamplerControl.frequencyPenalty,
        greedy,
        frequency,
      ),
      'G07.penalty_last_n' => (
        SamplerControl.penaltyLastN,
        frequency,
        frequency.copyWith(penaltyLastN: fixture['penalty_last_n'] as int),
      ),
      'G08.logit_bias' => (
        SamplerControl.logitBias,
        greedy,
        greedy.copyWith(
          logitBias: {
            fixture['bias_token'] as int: fixture['logit_bias'] as double,
          },
        ),
      ),
      _ => throw StateError('Unknown native sampler case: $id'),
    };
    if (!_requireSamplerTokenCapability(control, capabilities, evidence)) {
      return;
    }
    evidence['control_tokens'] = await sampleIds(baseline);
    evidence['applied_tokens'] = await sampleIds(variant);
    evidence['repeat_tokens'] = await sampleIds(variant);
  }

  Future<void> _observeExtendedSampler(
    String id,
    LlamaEngineCapabilities capabilities,
    GenerationParams greedy,
    Map<String, dynamic> evidence,
    Future<List<int>?> Function(GenerationParams) sampleIds,
    Map? dryBreakers,
  ) async {
    final fixture = profile.fixtures['extended_sampler_controls'] as Map;
    final variants = profile.fixtures['sampler_variants'] as Map;
    final sampled = greedy.copyWith(
      temp: fixture['sampling_temperature'] as double,
    );
    final mirostatV1 = id == 'G16.mirostat_v1';
    final mirostatSettings = mirostatV1
        ? profile.fixtures['mirostat_v1_sampling'] as Map
        : fixture;
    GenerationParams mirostat(int mode) => sampled.copyWith(
      mirostat: mode,
      mirostatTau: mirostatSettings['mirostat_tau'] as double,
      mirostatEta: mirostatSettings['mirostat_eta'] as double,
    );
    GenerationParams dry() => greedy.copyWith(
      dryMultiplier: fixture['dry_multiplier'] as double,
      dryBase: fixture['dry_base'] as double,
      dryAllowedLength: fixture['dry_allowed_length'] as int,
      dryPenaltyLastN: fixture['dry_penalty_last_n'] as int,
    );

    final (control, baseline, variant) = switch (id) {
      'G10.typical_p' => (
        SamplerControl.typicalP,
        greedy,
        greedy.copyWith(typicalP: fixture['typical_p'] as double),
      ),
      'G11.top_n_sigma' => (
        SamplerControl.topNSigma,
        sampled,
        sampled.copyWith(topNSigma: fixture['top_n_sigma'] as double),
      ),
      'G12.xtc' => (
        SamplerControl.xtc,
        greedy,
        greedy.copyWith(
          xtcProbability: fixture['xtc_probability'] as double,
          xtcThreshold: fixture['xtc_threshold'] as double,
        ),
      ),
      'G13.dynamic_temperature' => (
        SamplerControl.dynamicTemperature,
        sampled,
        sampled.copyWith(
          dynatempRange: fixture['dynatemp_range'] as double,
          dynatempExponent: fixture['dynatemp_exponent'] as double,
        ),
      ),
      'G14.mirostat' => (
        SamplerControl.mirostat,
        sampled,
        mirostat(fixture['mirostat'] as int),
      ),
      'G15.dry' => (SamplerControl.dry, greedy, dry()),
      'G16.mirostat_v1' => (
        SamplerControl.mirostat,
        sampled,
        mirostat(variants['mirostat'] as int),
      ),
      'G17.dry_sequence_breakers' => (
        SamplerControl.dry,
        dry(),
        dry().copyWith(
          drySequenceBreakers: (dryBreakers!['dry_sequence_breakers'] as List)
              .cast<String>(),
        ),
      ),
      _ => throw StateError('Unknown extended sampler case: $id'),
    };
    if (!_requireSamplerTokenCapability(control, capabilities, evidence)) {
      return;
    }

    Future<Map<String, Object?>> trial(
      GenerationParams disabled,
      GenerationParams enabled,
    ) async => {
      'control_tokens': await sampleIds(disabled),
      'applied_tokens': await sampleIds(enabled),
      'repeat_tokens': await sampleIds(enabled),
    };

    if (baseline.temp == 0) {
      evidence.addAll(await trial(baseline, variant));
      if (dryBreakers != null) {
        evidence['dry_off_tokens'] = await sampleIds(greedy);
      }
      return;
    }
    if (id == 'G11.top_n_sigma' || mirostatV1) {
      evidence['greedy_tokens'] = await sampleIds(greedy);
    }
    final trials = <Map<String, Object?>>[];
    evidence['trials'] = trials;
    for (final seed in (fixture['seeds'] as List).cast<int>()) {
      trials.add({
        'seed': seed,
        ...await trial(
          baseline.copyWith(seed: seed),
          variant.copyWith(seed: seed),
        ),
        if (mirostatV1)
          'mirostat_v2_tokens': await sampleIds(
            mirostat(fixture['mirostat'] as int).copyWith(seed: seed),
          ),
      });
    }
  }

  bool _requireSamplerTokenCapability(
    SamplerControl? control,
    LlamaEngineCapabilities capabilities,
    Map<String, dynamic> evidence,
  ) {
    final supported =
        capabilities.supportsTokenLogprobs &&
        (control == null || capabilities.samplerControls.contains(control));
    evidence['capability_reported'] = supported;
    if (!supported) {
      evidence['reason'] = 'required_sampler_token_capability_missing';
    }
    return supported;
  }

  bool _validSampler(
    String id,
    Map<String, dynamic> evidence,
    Map diagnostics,
  ) => validSamplerCaseEvidence(
    id,
    evidence,
    profile,
    web: engine.isWeb,
    diagnostics: diagnostics,
  );
}
