part of 'runner.dart';

/// Strict JSON schema request issued on the engine already loaded for routing.
typedef LiteRtRoutingSchemaProbe = ({
  Map<String, dynamic> responseFormat,
  String prompt,
  int maxTokens,
  bool thinking,
});

/// Host-owned temporary filenames for a verified bundle. Common and browser
/// code never imports IO.
abstract interface class BundleAliasWorkspace {
  /// Isolated LiteRT-LM cache directory inside the workspace.
  String get cacheDirectory;

  /// Path of a file named [name] that resolves to the verified bundle at
  /// [target]; a repeated call returns the same path. [name] must be one of
  /// the locked routing filenames.
  Future<String> alias(String name, String target);

  /// Removes every alias and cache file; the verified bundle stays in place.
  Future<void> dispose();
}

/// Optional public-engine boundary for the routing packs: each trial loads
/// the bundle in a separate engine under the staged filename.
abstract interface class LiteRtRoutingValidationEngine {
  /// Loads [aliasPath] with the profile's parameters, [chatTemplate] when
  /// given and [cacheDirectory], then answers [prompt], runs [schemaProbe]
  /// when supplied, and disposes the engine.
  Future<Map<String, dynamic>> routedTurn(
    String aliasPath,
    ValidationProfile profile, {
    required String cacheDirectory,
    required String prompt,
    required int maxTokens,
    required bool enableThinking,
    String? chatTemplate,
    LiteRtRoutingSchemaProbe? schemaProbe,
  });
}

mixin _PublicLiteRtRoutingValidation implements LiteRtRoutingValidationEngine {
  LlamaEngine Function()? get _engineFactory;
  LlamaEngine? _routingEngine;

  @override
  Future<Map<String, dynamic>> routedTurn(
    String aliasPath,
    ValidationProfile profile, {
    required String cacheDirectory,
    required String prompt,
    required int maxTokens,
    required bool enableThinking,
    String? chatTemplate,
    LiteRtRoutingSchemaProbe? schemaProbe,
  }) async {
    final llama = _routingEngine =
        _engineFactory?.call() ?? LlamaEngine(LlamaBackend());
    try {
      await llama.setModel(
        LlamaModel(ModelSource.parse(aliasPath)),
        params: (profile.loadParams as LiteRtLmModelParams).copyWith(
          chatTemplate: chatTemplate,
          cacheDir: cacheDirectory,
        ),
      );
      final metadata = await llama.getMetadata();
      final routedTemplate = metadata['tokenizer.chat_template'];
      final completion = await llama
          .create(
            [LlamaChatMessage.fromText(role: LlamaChatRole.user, text: prompt)],
            params: GenerationParams(
              maxTokens: maxTokens,
              temp: 0,
              seed: 1,
              reusePromptPrefix: false,
            ),
            enableThinking: enableThinking,
          )
          .collect();
      return {
        'routed_eos_token': metadata['tokenizer.ggml.eos_token'],
        'routed_template_sha256': routedTemplate == null
            ? null
            : sha256.convert(utf8.encode(routedTemplate)).toString(),
        'backend_name': await llama.getBackendName(),
        'ready': llama.isReady,
        'finish_reason': completion.finishReason?.wireValue,
        'content': completion.text,
        'thinking': completion.thinking,
        if (schemaProbe != null)
          ...await _probeStrictSchema(llama, schemaProbe),
      };
    } finally {
      _routingEngine = null;
      await llama.dispose();
    }
  }

  Future<Map<String, dynamic>> _probeStrictSchema(
    LlamaEngine llama,
    LiteRtRoutingSchemaProbe probe,
  ) async {
    final result = <String, dynamic>{
      'supports_structured_output':
          (await llama.capabilities).supportsStructuredOutput,
      'strict_schema_thinking': probe.thinking,
    };
    try {
      final completion = await llama
          .create(
            [
              LlamaChatMessage.fromText(
                role: LlamaChatRole.user,
                text: probe.prompt,
              ),
            ],
            params: GenerationParams(
              maxTokens: probe.maxTokens,
              temp: 0,
              seed: 1,
              reusePromptPrefix: false,
            ),
            enableThinking: probe.thinking,
            responseFormat: probe.responseFormat,
          )
          .collect();
      return {
        ...result,
        'strict_schema_admitted': true,
        'strict_schema_finish_reason': completion.finishReason?.wireValue,
        'strict_schema_content': completion.text,
        'strict_schema_error_type': null,
      };
    } on LlamaUnsupportedException catch (error) {
      return {
        ...result,
        'strict_schema_admitted': false,
        'strict_schema_finish_reason': null,
        'strict_schema_content': null,
        'strict_schema_error_type': error.runtimeType.toString(),
      };
    }
  }
}

extension _LiteRtRoutingValidation on ValidationRunner {
  Future<Map<String, dynamic>> _litertRoutingCase(
    String id,
    String location,
  ) async {
    final factory = bundleAliasWorkspaceFactory;
    if (engine is! LiteRtRoutingValidationEngine || factory == null) {
      return {'status': 'NOT_RUN', 'reason': 'litert_routing_host_unavailable'};
    }
    final adapter = engine as LiteRtRoutingValidationEngine;
    final diagnostics = await _checked(engine.diagnostics);
    const catalogVersion = validationCatalogVersion;
    final plan = litertRoutingTrials(
      id,
      profile,
      catalogVersion: catalogVersion,
    );
    if (!litertRoutingPackApplies(
          profile,
          diagnostics,
          web: engine.isWeb,
          catalogVersion: catalogVersion,
        ) ||
        plan.isEmpty) {
      return {
        'status': 'NOT_RUN',
        'reason': 'litert_routing_profile_or_host_unqualified',
      };
    }
    final trials = <Map<String, dynamic>>[];
    final evidence = <String, dynamic>{'trials': trials};
    _partialCaseEvidence = evidence;
    final workspace = await factory();
    try {
      for (final spec in plan) {
        _operationPhase = 'litert_routing.${spec.id}';
        final alias = await _checked(
          () => workspace.alias(spec.alias, location),
        );
        final template = spec.template ? liteRtLmQwen3ChatTemplate : null;
        final strict = spec.strictSchema;
        final turn = await _checked(
          () => adapter.routedTurn(
            alias,
            profile,
            cacheDirectory: workspace.cacheDirectory,
            prompt: spec.prompt,
            maxTokens: spec.maxTokens,
            enableThinking: spec.thinking,
            chatTemplate: template,
            schemaProbe: strict == null
                ? null
                : _strictSchemaProbe(strict.thinking),
          ),
        );
        trials.add({
          'id': spec.id,
          'alias': spec.alias,
          'prompt': spec.prompt,
          'max_tokens': spec.maxTokens,
          'enable_thinking': spec.thinking,
          'chat_template_sha256': template == null
              ? null
              : sha256.convert(utf8.encode(template)).toString(),
          ...turn,
        });
      }
    } finally {
      await workspace.dispose();
    }
    evidence['workspace_disposed'] = true;
    return {
      ...evidence,
      'status':
          validLitertRoutingCaseEvidence(
            id,
            evidence,
            profile,
            web: engine.isWeb,
            diagnostics: diagnostics,
            catalogVersion: catalogVersion,
          )
          ? 'PASS'
          : 'FAIL',
    };
  }

  LiteRtRoutingSchemaProbe _strictSchemaProbe(bool thinking) {
    const fixture = litertBundleRoutingStrictFixture;
    final output = LlamaStructuredOutput<Object?>.jsonSchema(
      name: 'routing_verdict',
      schema: fixture['schema'] as Map<String, dynamic>,
      decoder: (value) => value,
    );
    return (
      responseFormat: output.responseFormat,
      prompt: fixture['schema_prompt'] as String,
      maxTokens:
          fixture[thinking ? 'schema_thinking_max_tokens' : 'schema_max_tokens']
              as int,
      thinking: thinking,
    );
  }
}
