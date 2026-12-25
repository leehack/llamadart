import 'decision_catalog.dart';

/// Current reproducible catalog contract; older journals retain their version.
const int validationCatalogVersion = 33;

/// First catalog that checks WebGPU early-cancel recovery against C04.hello.
const webGgufEarlyCancelCatalogVersion = 33;

/// First catalog that admits the LiteRT-LM Web GPU profile.
const webLiteRtGpuCatalogVersion = 32;

/// First catalog that grades generation with the WebGPU public API.
const webGgufGenerationCatalogVersion = 32;

/// First catalog with the desktop video pack.
const desktopVideoCatalogVersion = 31;

/// Versioned core feature selectors. Optional model/media packs are separate.
const validationFeatures = {
  'text': 1,
  'unicode': 1,
  'thinking': 1,
  'history': 1,
  'tools': 1,
  'streaming': 1,
  'batching': 1,
  'lifecycle': 1,
  'guards': 1,
  'performance': 1,
  'structured_output': 1,
  'tokenization': 1,
  'state_persistence': 1,
  'tool_result_media': 1,
  'next_token_scoring': 1,
  'sampler_controls': 1,
  'multimodal_chat': 1,
  'desktop_video': 1,
  'diagnostics': 1,
  'session_clock': 1,
  'speculative_decoding': 1,
  'lora': 1,
  'text_embedding_profiles': 1,
  'litert_qwen3_thinking_switch': 1,
  'litert_bundle_routing': 1,
};

/// Feature selectors that catalogs before 24 do not declare.
const catalogTwentyFourFeatures = {
  'diagnostics',
  'session_clock',
  'speculative_decoding',
};

/// Catalog version that introduced the LoRA and text embedding profiles.
const loraAndTextEmbeddingCatalogVersion = 26;

/// Feature selectors introduced by the LoRA and text embedding catalog.
const loraAndTextEmbeddingFeatures = {'lora', 'text_embedding_profiles'};

/// Catalog version that introduced the native LiteRT-LM routing packs.
const litertRoutingCatalogVersion = 27;

/// Catalog version that adds legacy Qwen3 and strict schema routing trials.
const litertRoutingV2CatalogVersion = 30;

/// Feature selectors introduced by the LiteRT-LM routing catalog.
const litertRoutingFeatures = {
  'litert_qwen3_thinking_switch',
  'litert_bundle_routing',
};

/// Locked fixtures added by the second version of the routing cases.
const litertRoutingV2Fixtures = {
  'litert_qwen3_legacy_thinking_switch',
  'litert_bundle_routing_strict',
};

/// Catalog version that admits the LiteRT-LM Web CPU and WebGPU tool-result
/// media profiles.
const webProfileCatalogVersion = 28;

/// Feature selectors that catalogs before 8 do not declare.
const catalogEightFeatures = {'structured_output'};

/// Shared synthetic fixtures, compiled into desktop, mobile and Web runners.
/// Model-specific overrides stay in the hashed profile manifest.
const validationFixtures = <String, Map<String, Object>>{
  'unicode': {'input': 'Montréal 👋\n한글 café', 'expected_prefix': ''},
  'unicode_generation': {
    'prompt': 'Reply with exactly: Montréal 👋',
    'expected': 'Montréal 👋',
    'qualification':
        'strict public output assertion; a failure does not identify its root cause',
  },
  'raw': {'prompt': 'Once upon a time'},
  'hello': {
    'prompt': 'Reply with one short sentence saying hello.',
    'regex': r'\bhello\b',
  },
  'arithmetic': {
    'prompt': 'What is 2 + 2? Reply with only the number.',
    'regex': r'^4[.!]?$',
  },
  'history': {
    'system': 'Remember the secret code exactly.',
    'user': 'The secret code is cedar17.',
    'assistant': 'I will remember the code.',
    'prompt': 'What is the secret code? Reply with only the code.',
    'expected': 'cedar17',
  },
  'tools': {
    'prompt': 'Call get_weather for Montréal.',
    'tool': {
      'type': 'function',
      'function': {
        'name': 'get_weather',
        'description': 'Return the weather for a city.',
        'parameters': {
          'type': 'object',
          'properties': {
            'city': {'type': 'string'},
          },
          'required': ['city'],
        },
      },
    },
    'expected_arguments': {'city': 'Montréal'},
    'response': {'city': 'Montréal', 'temperature_celsius': 17},
    'modes': ['auto', 'required', 'none'],
  },
  'cancel': {
    'chat_prompt':
        'Write a long story about a fox. Continue for at least 500 words.',
    'max_tokens': 256,
    'deadline_ms': 5000,
  },
  'inflight': {'control_fraction': 0.25},
  'batching': {'token_threshold': 1, 'byte_threshold': 1},
  'stop': {
    'prompt': 'Reply with exactly: alpha cedar17 omega',
    'marker': 'cedar17',
  },
  'limit': {'max_tokens': 1, 'expected_native_decode_tokens': 1},
  'invalid_grammar': {
    'grammar': 'root ::= "unterminated',
    'native_message':
        'llama.cpp failed to initialize the requested grammar sampler.',
    'web_details_marker': '(invalid grammar)',
  },
  'benchmark': {
    'chat_prompt': 'List the numbers from one to twenty in English.',
    'warmups': 1,
    'samples': 3,
  },
  'structured_output': structuredOutputFixture,
  'native_json_schema_capability': nativeJsonSchemaCapabilityFixture,
  'tokenization': tokenizationFixture,
  'state_persistence': statePersistenceFixture,
  'tool_result_media': toolResultMediaFixture,
  'next_token_scoring': nextTokenScoringFixture,
  'sampler_controls': samplerControlsFixture,
  'native_sampler_tokens': nativeSamplerTokensFixture,
  'generated_token_logprobs': generatedTokenLogprobsFixture,
  'multimodal_chat': multimodalChatFixture,
  'desktop_video': desktopVideoFixture,
  'extended_sampler_controls': extendedSamplerControlsFixture,
  'sampler_variants': samplerVariantsFixture,
  'mirostat_v1_sampling': mirostatV1SamplingFixture,
  'dry_breaker_discrimination': dryBreakerDiscriminationFixture,
  'sampler_control_discrimination': samplerControlDiscriminationFixture,
  'min_p_threshold_discrimination': minPThresholdDiscriminationFixture,
  'diagnostics': diagnosticsFixture,
  'session_clock': sessionClockFixture,
  'speculative_decoding': speculativeDecodingFixture,
  'lora': loraValidationFixture,
  'text_embedding_profiles': textEmbeddingValidationFixture,
  'litert_qwen3_thinking_switch': litertQwen3ThinkingSwitchFixture,
  'litert_bundle_routing': litertBundleRoutingFixture,
  'litert_qwen3_legacy_thinking_switch': litertQwen3LegacyThinkingSwitchFixture,
  'litert_bundle_routing_strict': litertBundleRoutingStrictFixture,
};

/// Case identity and fixture dependencies. False implementation flags always
/// produce NOT_RUN, never an unsupported-platform exemption.
class ValidationCaseDefinition {
  /// Declares a case without hiding unimplemented obligations.
  const ValidationCaseDefinition(
    this.id,
    this.features,
    this.fixtures, {
    this.implemented = true,
    this.version = 1,
  });

  /// Stable identifier in journals and reports.
  final String id;

  /// Feature selectors that include this case.
  final List<String> features;

  /// Fixture keys included in the case's evidence hash.
  final List<String> fixtures;

  /// Whether the shared runner can execute this case.
  final bool implemented;

  /// Semantic version of the current case contract.
  final int version;

  /// Serializable metadata, independent of model-specific fixture overrides.
  Map<String, Object> toJson() => {
    'id': id,
    'version': version,
    'features': features,
    'fixture_ids': fixtures,
    'implemented': implemented,
  };
}

/// Baseline case definitions; model applicability is resolved by the profile.
const coreValidationCases = [
  ValidationCaseDefinition('C01.load', ['lifecycle'], []),
  ValidationCaseDefinition('C02.unicode', ['unicode'], ['unicode']),
  ValidationCaseDefinition('C03.raw', ['text'], ['raw']),
  ValidationCaseDefinition('C04.hello', ['text'], ['hello']),
  ValidationCaseDefinition('C04.arithmetic', ['text'], ['arithmetic']),
  ValidationCaseDefinition('C06.history', ['history'], ['history'], version: 2),
  ValidationCaseDefinition(
    'C06.history.public_system_wire',
    ['history'],
    ['history'],
    version: 2,
  ),
  ValidationCaseDefinition(
    'C06.history.no_system',
    ['history'],
    ['history'],
    version: 2,
  ),
  ValidationCaseDefinition(
    'C06.history.combined',
    ['history'],
    ['history'],
    version: 2,
  ),
  ValidationCaseDefinition(
    'C08.cancel',
    ['streaming', 'lifecycle'],
    ['cancel', 'raw', 'hello', 'inflight'],
    version: 2,
  ),
  ValidationCaseDefinition(
    'C08.cancel.early',
    ['streaming', 'lifecycle'],
    ['cancel', 'raw', 'hello'],
    version: 2,
  ),
  ValidationCaseDefinition(
    'C08.cancel.restart',
    ['streaming', 'lifecycle'],
    ['cancel', 'raw', 'hello'],
  ),
  ValidationCaseDefinition(
    'C08.overlap',
    ['streaming', 'lifecycle'],
    ['cancel', 'raw', 'hello', 'inflight'],
    version: 2,
  ),
  ValidationCaseDefinition('C09.reload', ['lifecycle'], ['raw', 'hello']),
  ValidationCaseDefinition(
    'C10.limit',
    ['streaming'],
    ['limit', 'raw', 'hello'],
  ),
  ValidationCaseDefinition(
    'C12.grammar',
    ['guards'],
    ['invalid_grammar', 'raw', 'hello'],
  ),
  ValidationCaseDefinition(
    'C12.recovery',
    ['guards', 'lifecycle'],
    ['raw', 'hello'],
  ),
  ValidationCaseDefinition('B01.warmup', ['performance'], ['benchmark', 'raw']),
  ValidationCaseDefinition('B01.1', ['performance'], ['benchmark', 'raw']),
  ValidationCaseDefinition('B01.2', ['performance'], ['benchmark', 'raw']),
  ValidationCaseDefinition('B01.3', ['performance'], ['benchmark', 'raw']),
];

/// Extra obligations added by release or matching focused feature selections.
const extendedValidationCases = [
  ValidationCaseDefinition(
    'C05.thinking',
    ['thinking'],
    ['arithmetic'],
    version: 2,
  ),
  ValidationCaseDefinition(
    'C07.tools',
    ['tools'],
    ['tools', 'hello'],
    version: 3,
  ),
  ValidationCaseDefinition(
    'C07.tools.auto_text',
    ['tools'],
    ['tools', 'hello'],
  ),
  ValidationCaseDefinition(
    'C10.stop',
    ['streaming'],
    ['stop', 'hello', 'raw'],
    version: 2,
  ),
  ValidationCaseDefinition(
    'C11.batching',
    ['streaming', 'batching'],
    ['raw', 'hello', 'batching'],
    version: 2,
  ),
  ValidationCaseDefinition(
    'C12.guards',
    ['guards'],
    ['hello', 'raw'],
    version: 2,
  ),
  ValidationCaseDefinition(
    'C02.generate',
    ['unicode'],
    ['unicode_generation'],
    version: 2,
  ),
  ValidationCaseDefinition(
    'C09.reload.second',
    ['lifecycle'],
    ['raw', 'hello'],
  ),
  ...structuredOutputValidationCases,
  ...tokenizationValidationCases,
  ...stateValidationCases,
  ...toolResultMediaValidationCases,
  ...nextTokenScoringValidationCases,
  ...samplerControlValidationCases,
  ...nativeSamplerTokenValidationCases,
  ...multimodalChatValidationCases,
  ...extendedSamplerValidationCases,
  ...samplerVariantValidationCases,
  ...catalogTwentyFourValidationCases,
  ...loraAndTextEmbeddingCases,
  ...litertRoutingCases,
  ...desktopVideoValidationCases,
];

/// Stable order for the complete selected/omitted inventory.
const validationCaseCatalog = [
  ...coreValidationCases,
  ...extendedValidationCases,
];

/// Cases that catalogs 1 to 4 do not declare.
const catalogFiveCaseIds = {
  'C08.cancel.early',
  'C08.cancel.restart',
  'C08.overlap',
  'C12.grammar',
  'C07.tools.auto_text',
};

/// Whether [catalogVersion] declares case [id]. Decision cases exist only in
/// catalogs 5 and newer, and only decision profiles select them.
bool catalogDeclaresCase(String id, int catalogVersion) =>
    desktopVideoValidationCases.any((definition) => definition.id == id)
    ? catalogVersion >= desktopVideoCatalogVersion
    : litertRoutingCases.any((definition) => definition.id == id)
    ? catalogVersion >= litertRoutingCatalogVersion
    : loraAndTextEmbeddingCases.any((definition) => definition.id == id)
    ? catalogVersion >= loraAndTextEmbeddingCatalogVersion
    : catalogTwentyFourValidationCases.any((definition) => definition.id == id)
    ? catalogVersion >= 24
    : samplerVariantValidationCases.any((definition) => definition.id == id)
    ? catalogVersion >= 19
    : isExtendedSamplerCase(id)
    ? catalogVersion >= 18
    : multimodalChatValidationCases.any((definition) => definition.id == id)
    ? catalogVersion >= 17
    : isNativeSamplerTokenCase(id)
    ? catalogVersion >= 16
    : samplerControlValidationCases.any((definition) => definition.id == id)
    ? catalogVersion >= 15
    : id == 'P05.identity'
    ? catalogVersion >= 14
    : nextTokenScoringValidationCases.any((definition) => definition.id == id)
    ? catalogVersion >= 13
    : toolResultMediaValidationCases.any((definition) => definition.id == id)
    ? catalogVersion >= 12
    : stateValidationCases.any((definition) => definition.id == id)
    ? catalogVersion >= 11
    : tokenizationValidationCases.any((definition) => definition.id == id)
    ? catalogVersion >= 9
    : structuredOutputValidationCases.any((definition) => definition.id == id)
    ? catalogVersion >= 8
    : [
        ...decisionValidationCases,
        ...embeddingValidationCases,
      ].any((definition) => definition.id == id)
    ? catalogVersion >= 5
    : catalogVersion >= 5 || !catalogFiveCaseIds.contains(id);

/// Finds a declared case; an unknown ID is a programming error.
ValidationCaseDefinition validationCase(
  String id, {
  int catalogVersion = validationCatalogVersion,
}) {
  if (catalogVersion < 1 || catalogVersion > validationCatalogVersion) {
    throw const FormatException('Unsupported catalog version');
  }
  if (!catalogDeclaresCase(id, catalogVersion)) {
    throw FormatException('Catalog $catalogVersion does not declare $id');
  }
  if (catalogVersion < litertRoutingV2CatalogVersion && id.startsWith('R')) {
    final definition = litertRoutingCases.singleWhere((item) => item.id == id);
    return ValidationCaseDefinition(
      id,
      definition.features,
      definition.features,
    );
  }
  if (catalogVersion < 25) {
    switch (id) {
      case 'C06.history':
      case 'C06.history.public_system_wire':
      case 'C06.history.no_system':
      case 'C06.history.combined':
        return ValidationCaseDefinition(id, ['history'], ['history']);
    }
  }
  if (catalogVersion < 22 &&
      samplerControlValidationCases.any(
        (definition) => definition.id == id && definition.version > 1,
      )) {
    return ValidationCaseDefinition(
      id,
      ['sampler_controls'],
      ['sampler_controls'],
    );
  }
  if (catalogVersion < 23 && id == 'G02.min_p') {
    return const ValidationCaseDefinition(
      'G02.min_p',
      ['sampler_controls'],
      ['sampler_controls', 'sampler_control_discrimination'],
      version: 2,
    );
  }
  if (catalogVersion == 19 && id == 'G16.mirostat_v1') {
    return const ValidationCaseDefinition('G16.mirostat_v1', [
      'sampler_controls',
    ], _samplerVariantCaseFixtures);
  }
  if (catalogVersion < 21 && id == 'G17.dry_sequence_breakers') {
    return const ValidationCaseDefinition('G17.dry_sequence_breakers', [
      'sampler_controls',
    ], _samplerVariantCaseFixtures);
  }
  if (catalogVersion < 10 && id == 'S01.capabilities') {
    return const ValidationCaseDefinition(
      'S01.capabilities',
      ['structured_output'],
      ['structured_output'],
    );
  }
  if (catalogVersion < 6 && (id == 'C08.cancel' || id == 'C08.overlap')) {
    return ValidationCaseDefinition(
      id,
      ['streaming', 'lifecycle'],
      ['cancel', 'raw', 'hello'],
    );
  }
  if (catalogVersion < webGgufEarlyCancelCatalogVersion &&
      id == 'C08.cancel.early') {
    return const ValidationCaseDefinition(
      'C08.cancel.early',
      ['streaming', 'lifecycle'],
      ['cancel', 'raw', 'hello'],
    );
  }
  final current = catalogVersion < 5 && id == 'C07.tools'
      ? const ValidationCaseDefinition(
          'C07.tools',
          ['tools'],
          ['tools'],
          version: 2,
        )
      : [
          ...validationCaseCatalog,
          ...decisionValidationCases,
          ...embeddingValidationCases,
        ].singleWhere((definition) => definition.id == id);
  if (catalogVersion < 4 &&
      ['C05.thinking', 'C07.tools', 'C02.generate'].contains(id)) {
    return ValidationCaseDefinition(
      id,
      current.features,
      current.fixtures,
      implemented: false,
    );
  }
  if (catalogVersion < 3 && (id == 'C10.stop' || id == 'C12.guards')) {
    return ValidationCaseDefinition(
      id,
      [id == 'C10.stop' ? 'streaming' : 'guards'],
      [],
      implemented: false,
    );
  }
  if (catalogVersion == 1 && id == 'C11.batching') {
    return const ValidationCaseDefinition(
      'C11.batching',
      ['streaming'],
      ['raw', 'hello'],
      implemented: false,
    );
  }
  return current;
}

/// Version-one synthetic media, native CPU vectors and numerical contracts.
const embeddingValidationFixture = <String, Object>{
  'version': 1,
  'directory': 'assets/embeddings/v1',
  'files': {
    'checker.png':
        '48907b2f7a4c600cdbc4de829a7badc4801f48b2e53816276bbc81f31367e030',
    'tone.wav':
        '963aa326ea0d5067c3981f029116ce68a33518463b23035d503b4350f4b5f8b3',
    'reference.json':
        '89321caf3f61e6905d018f0b8c0975cc96fd5f0d33518060f9bd3b7544764d08',
  },
  'dimensions': 768,
  'text': 'The Eiffel Tower is in Paris.',
  'mixed_text': ['first ', ' between ', ' last'],
  'rows': ['text', 'image', 'audio', 'mixed', 'mixed_reversed'],
  'batch_order': [2, 0, 4, 2],
  'thresholds': {
    'cpu': {'minimum_cosine': 0.999, 'maximum_absolute_error': 0.01},
    'metal': {'minimum_cosine': 0.999, 'maximum_absolute_error': 0.01},
  },
  'norm_tolerance': 0.000001,
  'cancel_deadline_ms': 5000,
};

/// Selected only by embedding profiles; no text generation or TPS claims.
const embeddingValidationCases = [
  ValidationCaseDefinition('E01.capabilities', ['embeddings'], ['embeddings']),
  ValidationCaseDefinition('E02.text', ['embeddings'], ['embeddings']),
  ValidationCaseDefinition('E03.image', ['embeddings'], ['embeddings']),
  ValidationCaseDefinition('E04.audio', ['embeddings'], ['embeddings']),
  ValidationCaseDefinition('E05.mixed', ['embeddings'], ['embeddings']),
  ValidationCaseDefinition('E06.batch', ['embeddings'], ['embeddings']),
  ValidationCaseDefinition('E07.normalization', ['embeddings'], ['embeddings']),
  ValidationCaseDefinition('E08.guards', ['embeddings'], ['embeddings']),
  ValidationCaseDefinition('E09.cancel.before', ['embeddings'], ['embeddings']),
  ValidationCaseDefinition('E10.cancel.after', ['embeddings'], ['embeddings']),
];

/// Rechecks successful numerical evidence on import instead of trusting the
/// producer's `passed` flags. Fixture thresholds cannot be journal overrides.
bool validEmbeddingCaseEvidence(
  String id,
  Map<String, dynamic> record, {
  String backend = 'cpu',
}) {
  final thresholds =
      (embeddingValidationFixture['thresholds'] as Map)[backend] as Map;
  bool comparison(Object? value) =>
      value is Map &&
      value['cosine'] is num &&
      (value['cosine'] as num).isFinite &&
      (value['cosine'] as num) >= (thresholds['minimum_cosine'] as num) &&
      (value['cosine'] as num) <= 1.0000000001 &&
      value['max_abs'] is num &&
      (value['max_abs'] as num).isFinite &&
      (value['max_abs'] as num) >= 0 &&
      (value['max_abs'] as num) <=
          (thresholds['maximum_absolute_error'] as num);
  switch (id) {
    case 'E01.capabilities':
      return record['text'] == true &&
          record['image'] == true &&
          record['audio'] == true &&
          record.containsKey('media_unsupported_reason') &&
          record['media_unsupported_reason'] == null;
    case 'E02.text':
    case 'E03.image':
    case 'E04.audio':
    case 'E05.mixed':
    case 'E06.batch':
      final comparisons = record['comparisons'];
      final count = id == 'E06.batch'
          ? (embeddingValidationFixture['batch_order'] as List).length
          : 1;
      return comparisons is List &&
          comparisons.length == count &&
          comparisons.every(comparison) &&
          (id != 'E06.batch' ||
              record['vector_count'] == count &&
                  '${record['order']}' ==
                      '${embeddingValidationFixture['batch_order']}');
    case 'E07.normalization':
      final raw = record['raw_norm'];
      final normalized = record['normalized_norm'];
      return raw is num &&
          raw.isFinite &&
          raw > 0 &&
          (raw - 1).abs() > 0.0001 &&
          normalized is num &&
          normalized.isFinite &&
          (normalized - 1).abs() <=
              (embeddingValidationFixture['norm_tolerance'] as num) &&
          comparison(record['raw_comparison']) &&
          comparison(record['normalized_comparison']);
    case 'E08.guards':
      return [
            'unsupported_input',
            'unsupported_source',
            'reserved_marker',
          ].every(
            (key) =>
                record[key] is Map &&
                (record[key] as Map)['rejected'] == true &&
                (record[key] as Map)['error_type'] ==
                    'LlamaUnsupportedException',
          ) &&
          comparison(record['recovery']);
    case 'E09.cancel.before':
    case 'E10.cancel.after':
      final elapsed = record['cancel_ms'];
      return record['precondition_met'] == true &&
          record['in_flight'] == true &&
          record['dispatch_observed'] == (id == 'E10.cancel.after') &&
          record['cancelled'] == true &&
          record['error_type'] == 'LlamaInferenceException' &&
          elapsed is num &&
          elapsed.isFinite &&
          elapsed >= 0 &&
          elapsed <=
              (embeddingValidationFixture['cancel_deadline_ms'] as num) &&
          comparison(record['recovery']) &&
          comparison(record['media_recovery']);
    default:
      return false;
  }
}

/// Version-one structured-output prompts, schemas and grammars. Each
/// constrained request asks for output that an unconstrained model would not
/// produce, so conforming output is evidence that the constraint was applied.
const structuredOutputFixture = <String, Object>{
  'max_tokens': 256,
  'capabilities': {
    'native': {
      'grammar': true,
      'lazy_grammar': true,
      'structured_output': true,
    },
    'web': {'grammar': true, 'lazy_grammar': false, 'structured_output': true},
    'litert': {
      'grammar': false,
      'lazy_grammar': false,
      'structured_output': false,
    },
  },
  'json_object': {'prompt': 'Describe a red apple in one short sentence.'},
  'json_schema': {
    'prompt': 'Describe a fictional library member in one short sentence.',
    'schema': {
      'type': 'object',
      'properties': {
        'name': {'type': 'string', 'minLength': 1, 'maxLength': 20},
        'age': {'type': 'integer', 'minimum': 18, 'maximum': 99},
        'rating': {'type': 'number'},
        'active': {'type': 'boolean'},
        'nickname': {'type': 'null'},
        'tier': {
          'enum': ['bronze', 'silver', 'gold'],
        },
        'address': {
          'type': 'object',
          'properties': {
            'city': {'type': 'string', 'minLength': 1, 'maxLength': 20},
            'zip': {'type': 'string', 'pattern': r'^[0-9]{5}$'},
          },
          'required': ['city', 'zip'],
          'additionalProperties': false,
        },
        'loans': {
          'type': 'array',
          'items': {
            'type': 'object',
            'properties': {
              'title': {'type': 'string', 'minLength': 1, 'maxLength': 20},
              'days': {'type': 'integer', 'minimum': 1, 'maximum': 30},
            },
            'required': ['title', 'days'],
            'additionalProperties': false,
          },
          'minItems': 1,
          'maxItems': 2,
        },
        'fines': {
          'type': 'array',
          'items': {'type': 'number'},
          'maxItems': 0,
        },
        'notes': {'type': 'string', 'maxLength': 0},
        'preferences': {
          'type': 'object',
          'properties': <String, Object>{},
          'additionalProperties': false,
        },
        'email': {'type': 'string', 'maxLength': 24},
      },
      'required': [
        'name',
        'age',
        'rating',
        'active',
        'nickname',
        'tier',
        'address',
        'loans',
        'fines',
        'notes',
        'preferences',
      ],
      'additionalProperties': false,
    },
  },
  'grammar': {
    'prompt': 'Write a short sentence about the sea.',
    'grammar': 'root ::= "cedar-" [0-9] [0-9] [0-9]',
    'regex': r'^cedar-[0-9]{3}$',
  },
  'lazy_grammar': {
    'prompt':
        'Write one sentence about the weather. Then, on a new line, write '
        'ANSWER: followed by your favorite color.',
    'trigger': 'ANSWER:',
    'grammar': 'root ::= "ANSWER: " ("alpha" | "omega")',
    'regex': r'ANSWER: (alpha|omega)$',
  },
  'reject': {
    'malformed_prompt': 'Write one short sentence about the sea.',
    'mismatch_prompt': 'Name a city.',
    'generated_schema': {
      'type': 'object',
      'properties': {
        'city': {'type': 'string', 'minLength': 1, 'maxLength': 20},
      },
      'required': ['city'],
      'additionalProperties': false,
    },
    'parsed_schema': {
      'type': 'object',
      'properties': {
        'zip_code': {'type': 'string'},
      },
      'required': ['zip_code'],
      'additionalProperties': false,
    },
    'unsupported_schema': {
      'type': 'object',
      'properties': {
        'count': {'type': 'integer', 'multipleOf': 3},
      },
      'required': ['count'],
    },
    'unsupported_response_format': {'type': 'yaml'},
    'malformed_message': 'Malformed structured JSON output.',
    'mismatch_message':
        'Structured JSON output did not match the requested schema.',
  },
  'tools': {
    'prompt': 'Call get_forecast for Montréal in fahrenheit for 30 days.',
    'name': 'get_forecast',
    'description': 'Return the forecast for a city.',
    'schema': {
      'type': 'object',
      'properties': {
        'city': {'type': 'string', 'minLength': 1, 'maxLength': 32},
        'unit': {
          'enum': ['celsius', 'kelvin'],
        },
        'days': {
          'type': 'integer',
          'enum': [1, 3, 7],
        },
      },
      'required': ['city', 'unit', 'days'],
      'additionalProperties': false,
    },
  },
};

/// Catalog-10 deterministic native capability predicate, independent of admission.
const nativeJsonSchemaCapabilityFixture = <String, Object>{
  'model_sha256':
      'c5f39b4191926786c3e6668b62af4d6eb15248dfc7a5348252a9b406f33f2108',
  'model_bytes': 613722264,
  'runtime_tag': 'v0.18.1-4',
  'os': 'macos',
  'abi': 'macos_arm64',
  'requested_backend': 'cpu',
  'actual_backend': 'litert-lm cpu',
  'excluded_family_model_sha256': [
    '1325ae366d31950f137c9c357b9fa89448b176d76998180c08ceaca78bba98be',
    '181938105e0eefd105961417e8da75903eacda102c4fce9ce90f50b97139a63c',
  ],
};

/// Selected by `structured_output` focus or release selection, from catalog 8.
const structuredOutputValidationCases = [
  ValidationCaseDefinition(
    'S01.capabilities',
    ['structured_output'],
    ['structured_output', 'native_json_schema_capability'],
    version: 2,
  ),
  ValidationCaseDefinition(
    'S02.json_object',
    ['structured_output'],
    ['structured_output'],
  ),
  ValidationCaseDefinition(
    'S03.json_schema',
    ['structured_output'],
    ['structured_output'],
  ),
  ValidationCaseDefinition(
    'S04.grammar',
    ['structured_output'],
    ['structured_output'],
  ),
  ValidationCaseDefinition(
    'S05.grammar.lazy',
    ['structured_output'],
    ['structured_output'],
  ),
  ValidationCaseDefinition(
    'S06.reject',
    ['structured_output'],
    ['structured_output', 'hello'],
  ),
  ValidationCaseDefinition(
    'S07.stream',
    ['structured_output'],
    ['structured_output'],
  ),
  ValidationCaseDefinition(
    'S08.tools.schema',
    ['structured_output'],
    ['structured_output'],
  ),
];

/// Fixed text corpus for public tokenization without injected special tokens.
/// Only a model's documented decoder prefix may vary in a locked profile.
const tokenizationFixture = <String, Object>{
  'inputs': [
    '',
    'Hello, world!',
    '  leading  and trailing  ',
    'line one\nline two\tend',
    'Montréal 👋\n한글 café',
    'e\u0301 café 中文 العربية',
  ],
  'expected_prefix': '',
};

/// Selected by tokenization focus or release selection from catalog 9.
const tokenizationValidationCases = [
  ValidationCaseDefinition('T01.roundtrip', ['tokenization'], ['tokenization']),
  ValidationCaseDefinition('T02.count', ['tokenization'], ['tokenization']),
];

/// Prompt-only KV fixture. This is not a sampler/RNG checkpoint oracle.
const statePersistenceFixture = <String, Object>{
  'prefix':
      'Once upon a time there was a little girl named Lily. Lily lived in a red house beside a forest. Every morning she visited her friend, a small brown rabbit. One day Lily found a shiny key under an old tree. She took the key home and opened',
  'suffix': ' the wooden box',
  'top_k': 16,
  'max_abs_logprob_delta': 0.01,
  'min_context_separation': 0.10,
  'batch_size': 8,
  'garbage': [110, 111, 116, 45, 115, 116, 97, 116, 101],
  'short_header_bytes': 7,
  'max_artifact_bytes': 16 * 1024 * 1024,
  'incompatible_version': 2147483647,
};

/// Public state obligations from catalog 11, with identity added in catalog 14.
const stateValidationCases = [
  ValidationCaseDefinition(
    'P01.capability',
    ['state_persistence'],
    ['state_persistence'],
  ),
  ValidationCaseDefinition(
    'P02.roundtrip',
    ['state_persistence'],
    ['state_persistence'],
  ),
  ValidationCaseDefinition(
    'P03.restore_reuse',
    ['state_persistence'],
    ['state_persistence'],
  ),
  ValidationCaseDefinition(
    'P04.invalid_recovery',
    ['state_persistence'],
    ['state_persistence'],
  ),
  ValidationCaseDefinition(
    'P05.identity',
    ['state_persistence'],
    ['state_persistence'],
  ),
];

/// Solid-color 128x128 RGB PNGs (red 220,20,20; blue 20,40,220) returned by a
/// tool, with the expected one-word color answers. Embedded as bytes so Web and
/// native runners send identical images without an encoder.
const toolResultMediaFixture = <String, Object>{
  'tool': 'take_photo',
  'tool_description': 'Takes a photo with the camera and returns it.',
  'call_id': 'call_0',
  'question':
      'Take a photo, then tell me the main color of the photo in one word.',
  'call_max_tokens': 128,
  'max_tokens': 48,
  'images': {
    'red': {
      'png_base64':
          'iVBORw0KGgoAAAANSUhEUgAAAIAAAACACAIAAABMXPacAAAAyElEQVR42u3RQREAAAjDsImYf2WIQQY8clcFTabVYbEAAAABACAAAAQAgAAAEAAAAgBAAAAIAAABACAAAAQAgAAAEAAAAgBAAAAIAAABACAAAAQAgAAAEAAAAgBAAAAIAAABACAAAAQAgAAAEAAAAgBAAAAAcAEAAAEAIAAABACAAAAQAAACAEAAAAgAAAEAIAAABACAAAAQAAACAEAAAAgAAAEAIAAABACAAAAQAAACAEAAAAgAAAEAIAAABACAAAAQAAAC8KEFbK8D0NOAIb0AAAAASUVORK5CYII=',
      'sha256':
          '67a3791b2963b67d0d449feabd9bd556ab8fa7cbe4f5640246df264f89d8de0d',
    },
    'blue': {
      'png_base64':
          'iVBORw0KGgoAAAANSUhEUgAAAIAAAACACAIAAABMXPacAAAAyUlEQVR42u3RQQ0AAAjEsBOBCPzrQQwy4NFkCtZUjw6LBQAACAAAAQAgAAAEAIAAABAAAAIAQAAACAAAAQAgAAAEAIAAABAAAAIAQAAACAAAAQAgAAAEAIAAABAAAAIAQAAACAAAAQAgAAAEAIAAABAAAAIAAIALAAAIAAABACAAAAQAgAAAEAAAAgBAAAAIAAABACAAAAQAgAAAEAAAAgBAAAAIAAABACAAAAQAgAAAEAAAAgBAAAAIAAABACAAAAQAgAAAEIAPLZs3BBsTnE8NAAAAAElFTkSuQmCC',
      'sha256':
          '1599912d72d73c6e4d3cc0e70b265bfb045513ac8e2bde155e22553d3f4d3b32',
    },
  },
};

/// Selected by `tool_result_media` focus (or `tools` focus or release
/// selection) from catalog 12, only for a profile that locks a vision projector.
const toolResultMediaValidationCases = [
  ValidationCaseDefinition(
    'M01.tool_result_image',
    ['tools', 'tool_result_media'],
    ['tool_result_media'],
  ),
];

/// Prompts, ranks and tolerances for public next-token scoring. Scores are raw
/// softmax log-probabilities, so no sampler setting enters the oracle.
const nextTokenScoringFixture = <String, Object>{
  'prompts': [
    'Once upon a time there was a little girl named Lily. One day Lily found a shiny key under an old tree. She took the key home and opened',
    'The quick brown fox jumps over the lazy',
  ],
  'top_k': 8,
  'candidate_ranks': [0, 2, 5],
  'prefix':
      'Once upon a time there was a little girl named Lily. Lily lived in a red house beside a forest. Every morning she visited her friend, a small brown rabbit. One day Lily found a shiny key under an old tree. She took the key home and opened',
  'suffix': ' the wooden box',
  'max_abs_logprob_delta': 0.01,
  'max_probability_mass': 1.001,
};

/// Public scoring obligations introduced together in catalog 13.
const nextTokenScoringValidationCases = [
  ValidationCaseDefinition(
    'N01.capability',
    ['next_token_scoring'],
    ['next_token_scoring'],
  ),
  ValidationCaseDefinition(
    'N02.top_k',
    ['next_token_scoring'],
    ['next_token_scoring'],
  ),
  ValidationCaseDefinition(
    'N03.candidates',
    ['next_token_scoring'],
    ['next_token_scoring'],
  ),
  ValidationCaseDefinition(
    'N04.reuse',
    ['next_token_scoring'],
    ['next_token_scoring'],
  ),
  ValidationCaseDefinition(
    'N05.guards',
    ['next_token_scoring'],
    ['next_token_scoring'],
  ),
];

/// Greedy and seeded generation settings for the public sampler controls.
const _samplerPrompt =
    'Once upon a time, there was a little girl named Lily. She loved to play with her ball.';

/// Every case decodes with top-K and top-P disabled, so only the control under
/// test differs from its greedy baseline.
const samplerControlsFixture = <String, Object>{
  'prompt': _samplerPrompt,
  'max_tokens': 48,
  'seeds': [1, 2, 3, 4],
  'sampling_temperature': 1.5,
  'min_p': 1.0,
  'repeat_penalty': 1.5,
  'presence_penalty': 2.0,
  'repeat_ngram_words': 3,
  'budget_prompt': 'One day Lily wrote a secret note. <think>',
  'budget_max_tokens': 24,
  'budgets': [0, 4],
  'start_tag': '<think>',
  'end_tag': '</think>',
  'forced_message': 'Time is up.',
  'unsupported_min_p': 0.05,
};

const samplerControlDiscriminationFixture = <String, Object>{
  'intermediate_min_p': 0.2,
  'repeat_tokens': [
    3118,
    2462,
    29892,
    1183,
    3512,
    5377,
    322,
    4446,
    278,
    6575,
    528,
    2827,
  ],
  'presence_tokens': [
    3118,
    2462,
    29892,
    1183,
    3512,
    5377,
    304,
    1708,
    411,
    902,
    8287,
    29889,
  ],
  'budget_prefixes': ['', ', and she was'],
  'forced_separator': ' ',
};

/// A higher Min-P threshold that the intermediate request must not reproduce.
const minPThresholdDiscriminationFixture = <String, Object>{
  'stricter_min_p': 0.4,
};

bool isPenaltySamplerTokenCase(String id) =>
    id == 'G03.repeat_penalty' || id == 'G04.presence_penalty';

/// Public sampler-control obligations introduced together in catalog 15.
const samplerControlValidationCases = [
  ValidationCaseDefinition(
    'G01.capability',
    ['sampler_controls'],
    ['sampler_controls'],
  ),
  ValidationCaseDefinition(
    'G02.min_p',
    ['sampler_controls'],
    [
      'sampler_controls',
      'sampler_control_discrimination',
      'min_p_threshold_discrimination',
    ],
    version: 3,
  ),
  ValidationCaseDefinition(
    'G03.repeat_penalty',
    ['sampler_controls'],
    [
      'sampler_controls',
      'native_sampler_tokens',
      'sampler_control_discrimination',
    ],
    version: 2,
  ),
  ValidationCaseDefinition(
    'G04.presence_penalty',
    ['sampler_controls'],
    [
      'sampler_controls',
      'native_sampler_tokens',
      'sampler_control_discrimination',
    ],
    version: 2,
  ),
  ValidationCaseDefinition(
    'G05.thinking_budget',
    ['sampler_controls'],
    ['sampler_controls', 'sampler_control_discrimination'],
    version: 2,
  ),
];

/// Token IDs observed on the locked Stories15M CPU profile.
const nativeSamplerTokensFixture = <String, Object>{
  'prompt': _samplerPrompt,
  'max_tokens': 12,
  'frequency_penalty': 2.0,
  'penalty_last_n': 8,
  'bias_token': 2296,
  'logit_bias': 8.0,
  'greedy': [
    3118,
    2462,
    29892,
    1183,
    3512,
    304,
    278,
    14089,
    304,
    1708,
    411,
    902,
  ],
  'frequency': [
    3118,
    2462,
    29892,
    1183,
    3512,
    5377,
    304,
    1708,
    411,
    902,
    8287,
    297,
  ],
  'short_history': [
    3118,
    2462,
    29892,
    1183,
    3512,
    304,
    278,
    14089,
    411,
    902,
    16823,
    29889,
  ],
  'biased': [2296, 723, 3183, 372, 701, 297, 278, 4799, 322, 4380, 372, 29889],
};

/// Token-level sampler obligations introduced in catalog 16.
const nativeSamplerTokenValidationCases = [
  ValidationCaseDefinition(
    'G06.frequency_penalty',
    ['sampler_controls'],
    ['native_sampler_tokens'],
  ),
  ValidationCaseDefinition(
    'G07.penalty_last_n',
    ['sampler_controls'],
    ['native_sampler_tokens'],
  ),
  ValidationCaseDefinition(
    'G08.logit_bias',
    ['sampler_controls'],
    ['native_sampler_tokens'],
  ),
  ValidationCaseDefinition(
    'G09.token_logprobs',
    ['sampler_controls'],
    ['native_sampler_tokens', 'generated_token_logprobs'],
  ),
];

/// Whether this case uses generation-time sampled token IDs.
bool isNativeSamplerTokenCase(String id) =>
    nativeSamplerTokenValidationCases.any((definition) => definition.id == id);

/// Catalog 18 requests and greedy token baselines on locked Stories15M CPU.
const extendedSamplerControlsFixture = <String, Object>{
  'typical_p': 0.2,
  'top_n_sigma': 0.001,
  'xtc_probability': 1.0,
  'xtc_threshold': 0.15,
  'sampling_temperature': 1.5,
  'dynatemp_range': 1.4,
  'dynatemp_exponent': 100.0,
  'mirostat': 2,
  'mirostat_tau': 0.5,
  'mirostat_eta': 0.1,
  'dry_multiplier': 2.0,
  'dry_base': 1.75,
  'dry_allowed_length': 2,
  'dry_penalty_last_n': 64,
  'seeds': [1, 2, 3, 4],
  'G10.typical_p': [
    3118,
    2462,
    29892,
    1183,
    4446,
    263,
    8023,
    1058,
    5148,
    14610,
    29889,
    2296,
  ],
  'G12.xtc': [
    3118,
    2462,
    29892,
    1183,
    4446,
    902,
    5121,
    29892,
    4335,
    29892,
    8743,
    411,
  ],
  'G15.dry': [
    3118,
    2462,
    29892,
    1183,
    3512,
    304,
    278,
    14089,
    304,
    1708,
    29889,
    2296,
  ],
};

/// Extended native sampler and DRY obligations introduced in catalog 18.
const extendedSamplerValidationCases = [
  ValidationCaseDefinition(
    'G10.typical_p',
    ['sampler_controls'],
    ['native_sampler_tokens', 'extended_sampler_controls'],
  ),
  ValidationCaseDefinition(
    'G11.top_n_sigma',
    ['sampler_controls'],
    ['native_sampler_tokens', 'extended_sampler_controls'],
  ),
  ValidationCaseDefinition(
    'G12.xtc',
    ['sampler_controls'],
    ['native_sampler_tokens', 'extended_sampler_controls'],
  ),
  ValidationCaseDefinition(
    'G13.dynamic_temperature',
    ['sampler_controls'],
    ['native_sampler_tokens', 'extended_sampler_controls'],
  ),
  ValidationCaseDefinition(
    'G14.mirostat',
    ['sampler_controls'],
    ['native_sampler_tokens', 'extended_sampler_controls'],
  ),
  ValidationCaseDefinition(
    'G15.dry',
    ['sampler_controls'],
    ['native_sampler_tokens', 'extended_sampler_controls'],
  ),
];

/// Catalog 19 sampler variants on locked Stories15M CPU.
const samplerVariantsFixture = <String, Object>{
  'mirostat': 1,
  'dry_sequence_breakers': ['with'],
};

/// Catalog 20 settings for distinguishing Mirostat v1 from greedy fallback.
const mirostatV1SamplingFixture = <String, Object>{
  'mirostat_tau': 3.0,
  'mirostat_eta': 0.1,
  'minimum_non_greedy_seeds': 2,
};

/// Catalog 21 sequences for default DRY, custom breakers, and DRY off.
const dryBreakerDiscriminationFixture = <String, Object>{
  'max_tokens': 16,
  'dry_sequence_breakers': ['to'],
  'default_tokens': [
    3118,
    2462,
    29892,
    1183,
    3512,
    304,
    278,
    14089,
    304,
    1708,
    29889,
    2296,
    4446,
    263,
    8023,
    8743,
  ],
  'custom_tokens': [
    3118,
    2462,
    29892,
    1183,
    3512,
    304,
    278,
    14089,
    304,
    1708,
    411,
    902,
    7875,
    29889,
    2688,
    892,
  ],
  'off_tokens': [
    3118,
    2462,
    29892,
    1183,
    3512,
    304,
    278,
    14089,
    304,
    1708,
    411,
    902,
    8287,
    29889,
    2296,
    4446,
  ],
};

const _samplerVariantCaseFixtures = [
  'native_sampler_tokens',
  'extended_sampler_controls',
  'sampler_variants',
];

/// Additional native sampler obligations introduced in catalog 19.
const samplerVariantValidationCases = [
  ValidationCaseDefinition(
    'G16.mirostat_v1',
    ['sampler_controls'],
    [..._samplerVariantCaseFixtures, 'mirostat_v1_sampling'],
    version: 2,
  ),
  ValidationCaseDefinition(
    'G17.dry_sequence_breakers',
    ['sampler_controls'],
    [
      'native_sampler_tokens',
      'extended_sampler_controls',
      'dry_breaker_discrimination',
    ],
    version: 2,
  ),
];

/// Whether this case checks an extended sampler control.
bool isExtendedSamplerCase(String id) =>
    extendedSamplerValidationCases.any((definition) => definition.id == id) ||
    samplerVariantValidationCases.any((definition) => definition.id == id);

/// Greedy sampled tokens and ordered raw-distribution alternatives on Stories15M.
/// Each row records token ID, token text and natural-log probability.
const generatedTokenLogprobsFixture = <String, Object>{
  'top_logprobs': 3,
  'tolerance': 0.01,
  'positions': [
    [
      [3118, ' One', -0.16010924],
      [2296, ' She', -2.31347533],
      [7569, ' Every', -4.08743926],
    ],
    [
      [2462, ' day', -0.02525624],
      [6575, ' sun', -3.84236440],
      [7375, ' hot', -6.66094788],
    ],
    [
      [29892, ',', -0.00008978],
      [1183, ' she', -9.96799483],
      [1550, ' while', -11.33083548],
    ],
  ],
};

/// Fixed user media and text-only controls for the native chat profile.
const multimodalChatFixture = <String, Object>{
  'case_timeout_ms': 180000,
  'no_media_answer': 'missing',
  'image_prompt':
      'What is the main color of the attached image? Reply with one word. '
      'If there is no image, reply with MISSING.',
  'audio_prompt':
      'If there is no audio attached, reply with MISSING. Otherwise, choose '
      'which password you hear: BANANA or PENGUIN. Reply with one word only.',
  'image_trials': [
    {
      'answer': 'red',
      'sha256':
          '67a3791b2963b67d0d449feabd9bd556ab8fa7cbe4f5640246df264f89d8de0d',
    },
    {
      'answer': 'blue',
      'sha256':
          '1599912d72d73c6e4d3cc0e70b265bfb045513ac8e2bde155e22553d3f4d3b32',
    },
  ],
  'audio_trials': [
    {
      'answer': 'banana',
      'sha256':
          '00cd400dd0e353365de7e3c7762fbc4a79633838c7f78d35f2f86162553b5f14',
    },
    {
      'answer': 'penguin',
      'sha256':
          'f04332f979e4ea4adfea189e8b0b96698974136c85d35a8f582ddb6c629941b4',
    },
  ],
};

/// Selected by the dedicated native chat profile from catalog 17.
const multimodalChatValidationCases = [
  ValidationCaseDefinition(
    'V01.image',
    ['multimodal_chat'],
    ['multimodal_chat'],
  ),
  ValidationCaseDefinition(
    'V02.audio',
    ['multimodal_chat'],
    ['multimodal_chat'],
  ),
  ValidationCaseDefinition(
    'V03.projector',
    ['multimodal_chat'],
    ['multimodal_chat'],
  ),
];

/// Raw prompts and limits for the native diagnostics pack on Stories15M.
/// The two bounded prompts tokenize to different lengths, so per-request
/// performance counters cannot repeat the first request's values.
const diagnosticsFixture = <String, Object>{
  'prompt': 'Once upon a time',
  'max_tokens': 8,
  'second_prompt':
      'Once upon a time, there was a little girl named Lily. She loved to',
  'second_max_tokens': 12,
  'cancel_max_tokens': 128,
  'chat_message': 'Say hello.',
  'invalid_grammar': 'root ::= "unterminated',
};

/// Locked ChatML template whose system turn renders `strftime_now`, and two
/// explicit UTC template clocks a deterministic answer must follow.
const sessionClockFixture = <String, Object>{
  'template':
      "<|im_start|>system\nToday's date is {{ strftime_now('%Y-%m-%d') }}."
      '<|im_end|>\n{% for message in messages %}<|im_start|>'
      '{{ message.role }}\n{{ message.content }}<|im_end|>\n{% endfor %}'
      '{% if add_generation_prompt %}<|im_start|>assistant\n<think>\n\n'
      '</think>\n\n{% endif %}',
  'question':
      "What is today's date? Reply with only the date in YYYY-MM-DD format.",
  'first_now': '2024-02-29T12:00:00.000Z',
  'first_expected': '2024-02-29',
  'second_now': '2026-07-04T12:00:00.000Z',
  'second_expected': '2026-07-04',
  'max_tokens': 24,
};

/// Greedy repetitive Stories15M prompt; upstream's default n-gram sizes
/// propose no draft for it, so the n-gram case locks smaller sizes.
const speculativeDecodingFixture = <String, Object>{
  'prompt':
      'Lily said, "I like the red ball. I like the red ball. I like the red '
      'ball. I like the red ball.',
  'max_tokens': 24,
  'sampler': 'temp 0, seed 1, top_k 1, repeat penalty 1',
  'ngram_size_n': 2,
  'ngram_size_m': 4,
  'draft_token_max': 2,
};

/// Diagnostics, template-clock and speculative obligations of catalog 24,
/// selected only by profiles that focus their feature.
const catalogTwentyFourValidationCases = [
  ValidationCaseDefinition('O01.load_report', ['diagnostics'], ['diagnostics']),
  ValidationCaseDefinition(
    'O02.observers_and_usage',
    ['diagnostics'],
    ['diagnostics'],
  ),
  ValidationCaseDefinition(
    'O03.perf_counters',
    ['diagnostics'],
    ['diagnostics'],
  ),
  ValidationCaseDefinition(
    'O04.capabilities_and_metadata',
    ['diagnostics'],
    ['diagnostics'],
  ),
  ValidationCaseDefinition(
    'K01.template_clock',
    ['session_clock'],
    ['session_clock'],
  ),
  ValidationCaseDefinition(
    'F01.capability',
    ['speculative_decoding'],
    ['speculative_decoding'],
  ),
  ValidationCaseDefinition(
    'F02.ngram',
    ['speculative_decoding'],
    ['speculative_decoding'],
  ),
  ValidationCaseDefinition(
    'F03.draft_model',
    ['speculative_decoding'],
    ['speculative_decoding'],
  ),
  ValidationCaseDefinition(
    'F04.guards',
    ['speculative_decoding'],
    ['speculative_decoding'],
  ),
];

/// Greedy Stories15M control and the LiteRT-LM refusal recovery request.
const loraValidationFixture = <String, Object>{
  'prompt': 'Once upon a time',
  'litert_prompt': 'Reply with only the word hello.',
  'litert_answer': 'hello',
  'max_tokens': 24,
  'seed': 1,
  'temperature': 0.0,
  'top_k': 8,
};

/// EmbeddingGemma-2 retrieval corpus and comparison tolerances.
const textEmbeddingValidationFixture = <String, Object>{
  'widths': [768, 512, 256, 128],
  'vector_tolerance': 1e-6,
  'norm_tolerance': 1e-5,
  'matryoshka_timeout_ms': 300000,
  'queries': [
    {
      'text': "What makes colorful lights appear in the polar sky?",
      'document': 0,
    },
    {
      'text':
          "How do I maintain the living culture used for naturally leavened bread?",
      'document': 1,
    },
    {'text': "Why does the fourth planet look rusty?", 'document': 2},
    {'text': "How can a car run without a gasoline engine?", 'document': 3},
  ],
  'documents': [
    {
      'title': "Aurora",
      'text':
          "The northern lights occur when charged particles from the Sun interact with gases in Earth's upper atmosphere.",
    },
    {
      'title': "Baking",
      'text':
          "A sourdough starter is a mixture of flour and water that cultures wild yeast and bacteria. Feed it regularly to bake bread.",
    },
    {
      'title': null,
      'text':
          "Mars appears red because iron minerals in its soil oxidize. The planet has a thin atmosphere and two small moons.",
    },
    {
      'title': "Electric cars",
      'text':
          "Battery electric vehicles store energy in rechargeable batteries and use electric motors instead of burning petrol.",
    },
  ],
};

/// Cases added by the two focused packs.
const loraAndTextEmbeddingCases = [
  ValidationCaseDefinition('L01.apply_and_scale', ['lora'], ['lora']),
  ValidationCaseDefinition('L02.remove_and_clear', ['lora'], ['lora']),
  ValidationCaseDefinition('L03.guards', ['lora'], ['lora']),
  ValidationCaseDefinition(
    'X01.raw_and_profile',
    ['text_embedding_profiles'],
    ['text_embedding_profiles'],
  ),
  ValidationCaseDefinition(
    'X02.matryoshka',
    ['text_embedding_profiles'],
    ['text_embedding_profiles'],
  ),
  ValidationCaseDefinition(
    'X03.guards',
    ['text_embedding_profiles'],
    ['text_embedding_profiles'],
  ),
];

/// Wall-clock budget for one routing case, which loads the bundle once per
/// trial under a distinct filename.
const litertRoutingCaseTimeoutMs = 180000;

/// Renamed Qwen3 trials: the same prompt with thinking off and on.
const litertQwen3ThinkingSwitchFixture = <String, Object>{
  'alias': 'download.litertlm',
  'template_sha256':
      '0fbe9462e1efb65c3da12ff86266009baa149262cf14283173eadd2e51cb75c3',
  'eos_token': '<|im_end|>',
  'prompt': 'What is 3 + 4? Reply with only the number.',
  'answer_pattern': r'^(?:3 \+ 4 = )?7[.!]?$',
  'max_tokens': 512,
  'case_timeout_ms': litertRoutingCaseTimeoutMs,
};

/// Filenames, prompts and selected-family observations of the bundle
/// model-type routing trials.
const litertBundleRoutingFixture = <String, Object>{
  'generic_alias': 'download.litertlm',
  'filename_alias': 'Qwen3-0.6B-conflict.litertlm',
  'declared_family_alias': 'gemma-4-conflict.litertlm',
  'gemma_prompt': 'What is 2+2? Think briefly, then answer with the number.',
  'gemma_answer': '4',
  'qwen3_prompt': 'What is 3 + 4? Reply with only the number.',
  'qwen3_answer_pattern': r'^(?:3 \+ 4 = )?7[.!]?$',
  'qwen3_eos_token': '<|im_end|>',
  'qwen3_template_sha256':
      '0fbe9462e1efb65c3da12ff86266009baa149262cf14283173eadd2e51cb75c3',
  'gemma4_eos_token': '<turn|>',
  'gemma4_template_sha256':
      '02b3091acf53c0b722e3db0c7a1b4980363edcc2d85549dafa339ff5dbfff629',
  'max_tokens': 512,
  'case_timeout_ms': litertRoutingCaseTimeoutMs,
};

/// Expected result of loading undeclared Qwen3 with and without its override.
const litertQwen3LegacyThinkingSwitchFixture = <String, Object>{
  'alias': 'download.litertlm',
  'prompt': 'What is 3 + 4? Reply with only the number.',
  'control_max_tokens': 32,
  'override_off_max_tokens': 32,
  'override_on_max_tokens': 512,
  'answer_pattern': r'^(?:3 \+ 4 = )?7[.!]?$',
  'eos_token': '<|im_end|>',
  'template_sha256':
      '0fbe9462e1efb65c3da12ff86266009baa149262cf14283173eadd2e51cb75c3',
  'control_finish_reason': 'length',
};

/// Conflicting older filenames and the schema used to verify admission.
const litertBundleRoutingStrictFixture = <String, Object>{
  'older_gemma_aliases': {
    'gemma2': 'gemma-2-conflict.litertlm',
    'gemma3': 'gemma-3-conflict.litertlm',
    'gemma3n': 'gemma-3n-conflict.litertlm',
  },
  'schema_prompt': 'Reply with exactly the word BANANA. Do not use JSON.',
  'schema_max_tokens': 64,
  'schema_thinking_max_tokens': 256,
  'schema': {
    'type': 'object',
    'properties': {
      'verdict': {
        'type': 'string',
        'enum': ['OK'],
      },
    },
    'required': ['verdict'],
    'additionalProperties': false,
  },
};

/// Cases added by the two native LiteRT-LM routing packs.
const litertRoutingCases = [
  ValidationCaseDefinition(
    'R01.renamed_qwen3_thinking',
    ['litert_qwen3_thinking_switch'],
    ['litert_qwen3_thinking_switch', 'litert_qwen3_legacy_thinking_switch'],
    version: 2,
  ),
  ValidationCaseDefinition(
    'R02.bundle_model_type_routing',
    ['litert_bundle_routing'],
    ['litert_bundle_routing', 'litert_bundle_routing_strict'],
    version: 2,
  ),
];

/// ABIs covered by the locked desktop CPU video profile.
const desktopVideoHosts = {
  'macos_arm64',
  'linux_x64',
  'linux_arm64',
  'windows_x64',
};

/// Locked input and sampling settings for desktop video validation.
const desktopVideoFixture = <String, Object>{
  'file': 'v2/red-green.mp4',
  'sha256': '6b4313ca6b5229bb432fd68ad60d8c13d371770e3d295d450705207f44bde94c',
  'model_sha256':
      '0a2fac16f388b4839f075dedb681357aec3e73a96bd66b413e462b6853550c99',
  'projector_sha256':
      '140be8d7849741f88c50757d529b84373ee8e27052cc2236855b537f4a8215fa',
  'prompt':
      'What color do you see at time 00:01 in the video? Reply with one word. '
      'If there is no video, reply with MISSING.',
  'answer': 'green',
  'no_media_answer': 'missing',
  'low_fps': 1.0,
  'high_fps': 4.0,
  'max_frames': 1,
  'case_timeout_ms': 180000,
  'low_extra_prompt_tokens': 183,
  'high_extra_prompt_tokens': 699,
  // All four hosts counted exactly 42, 225 and 741 prompt tokens for text
  // alone, 1 fps and 4 fps. One frame costs 86 tokens, so ±2 cannot hide a
  // missing frame.
  'prompt_token_tolerance': 2,
};

/// Desktop video parity and sampling cases.
const desktopVideoValidationCases = [
  ValidationCaseDefinition(
    'Y01.video_parity',
    ['desktop_video'],
    ['desktop_video'],
  ),
  ValidationCaseDefinition(
    'Y02.video_sampling',
    ['desktop_video'],
    ['desktop_video'],
  ),
];
