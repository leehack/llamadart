import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:llamadart/llamadart.dart';

import 'case_catalog.dart';
import 'decision_catalog.dart';
import 'npu_profile_policy.dart' as npu_policy;

/// Canonical encoding for stable experiment identity.
String canonicalJson(Object? value) {
  Object? ordered(Object? value) {
    if (value is Map) {
      final keys = value.keys.cast<String>().toList()..sort();
      return {for (final key in keys) key: ordered(value[key])};
    }
    if (value is List) return value.map(ordered).toList();
    return value;
  }

  return jsonEncode(ordered(value));
}

/// SHA256 identity of a JSON-compatible value.
Object? freezeJson(Object? value) => value is Map
    ? Map<String, dynamic>.unmodifiable(
        value.map((key, item) => MapEntry(key as String, freezeJson(item))),
      )
    : value is List
    ? List<dynamic>.unmodifiable(value.map(freezeJson))
    : value;

/// SHA256 identity of a JSON-compatible value.
String jsonHash(Object? value) =>
    sha256.convert(utf8.encode(canonicalJson(value))).toString();

/// A profile rejection whose [message] names the offending field but never
/// carries a profile-supplied value, so reports may surface it verbatim.
class ValidationProfileException extends FormatException {
  /// Creates a rejection; [message] must not interpolate profile values.
  const ValidationProfileException(super.message);
}

/// Locked model and inference selection shared by every host adapter.
class ValidationProfile {
  /// Validates an immutable model/profile manifest before use.
  ValidationProfile.fromJson(Map<String, dynamic> input)
    : data = freezeJson(jsonDecode(jsonEncode(input))) as Map<String, dynamic> {
    if (data['schema_version'] != 1) {
      throw const ValidationProfileException(
        'Unsupported validation schema_version',
      );
    }
    if (!RegExp(r'^[a-z][a-z0-9-]{0,63}$').hasMatch(id)) {
      throw const ValidationProfileException('Invalid profile id');
    }
    if (!const ['gguf', 'litert'].contains(runtime)) {
      throw const ValidationProfileException('runtime must be gguf or litert');
    }
    final validBackends = runtime == 'litert'
        ? ['cpu', 'gpu', 'npu', 'auto', 'web_cpu', 'web_gpu']
        : [...GpuBackend.values.map((value) => value.name), 'webgpu'];
    if (!validBackends.contains(backend)) {
      throw ValidationProfileException('Invalid $runtime backend');
    }
    if (!RegExp(r'^[0-9a-f]{64}$').hasMatch(modelHash) ||
        !RegExp(
          r'^[0-9a-f]{40}$',
        ).hasMatch(model['revision'] as String? ?? '')) {
      throw const ValidationProfileException(
        'Model requires SHA256 and immutable revision',
      );
    }
    final uri = Uri.parse(model['url'] as String);
    if (uri.scheme != 'https' ||
        uri.userInfo.isNotEmpty ||
        uri.hasQuery ||
        !uri.path.contains('/${model['revision']}/')) {
      throw const ValidationProfileException(
        'Use a public, immutable HTTPS model URL',
      );
    }
    if (!filename.endsWith(runtime == 'gguf' ? '.gguf' : '.litertlm') ||
        !RegExp(r'^[a-zA-Z0-9_.-]+$').hasMatch(filename) ||
        (model['bytes'] as int) <= 0) {
      throw const ValidationProfileException(
        'Invalid model filename, format or size',
      );
    }
    if (!const [
      'raw',
      'chat',
      'decision',
      'embedding',
    ].contains(model['kind'])) {
      throw const ValidationProfileException(
        'Model kind must be raw, chat, decision or embedding',
      );
    }
    if (isDecision != data.containsKey('decision') ||
        (isDecision &&
            (runtime != 'gguf' ||
                selection != 'quick' ||
                data.containsKey('fixtures') ||
                data['history_controls'] == true ||
                data['execution_path'] == 'native_c_api'))) {
      throw const ValidationProfileException(
        'A decision model needs a decision head lock and a quick public GGUF '
        'profile without fixture overrides',
      );
    }
    if (isDecision) {
      final decision = data['decision'];
      if (decision is! Map ||
          decision.keys.any((key) => key != 'head' && key != 'config') ||
          !_isArtifact(decision['head'], '.safetensors') ||
          (decision.containsKey('config') &&
              !_isArtifact(decision['config'], '.json'))) {
        throw const ValidationProfileException(
          'Decision head and config need immutable HTTPS locks',
        );
      }
    }
    if (isTextEmbedding &&
        (model['kind'] != 'embedding' ||
            runtime != 'gguf' ||
            backend != 'cpu' ||
            selection != 'focused' ||
            focusFeatures.length != 1 ||
            data.containsKey('fixtures') ||
            data['history_controls'] == true ||
            nativeReference ||
            contextSize != 2048 ||
            threads != 2)) {
      throw const ValidationProfileException(
        'Text embeddings require a focused native CPU GGUF embedding model, '
        'context 2048, two threads and no overrides',
      );
    }
    if (isEmbedding != data.containsKey('embedding') ||
        (isEmbedding &&
            (runtime != 'gguf' ||
                !['cpu', 'metal'].contains(backend) ||
                selection != 'quick' ||
                data.containsKey('fixtures') ||
                data['history_controls'] == true ||
                nativeReference ||
                contextSize != 2048 ||
                threads != 4))) {
      throw const ValidationProfileException(
        'Embedding pack requires a quick native CPU/Metal GGUF profile, context 2048, four threads and no overrides',
      );
    }
    if (isEmbedding) {
      final embedding = data['embedding'];
      if (embedding is! Map ||
          embedding.length != 2 ||
          embedding['case_timeout_ms'] is! int ||
          embedding['case_timeout_ms'] != 300000 ||
          !_isArtifact(embedding['projector'], '.gguf') ||
          embedding['projector']['revision'] != model['revision']) {
        throw const ValidationProfileException(
          'Embedding pack requires a matching immutable GGUF projector lock and case_timeout_ms 300000',
        );
      }
    }
    if (contextSize < 128 ||
        contextSize > 8192 ||
        maxTokens < 1 ||
        maxTokens > 512 ||
        threads < 1 ||
        threads > 32) {
      throw const ValidationProfileException(
        'Profile exceeds bounded core limits',
      );
    }
    final reloadTimeout = data['engine_create_case_timeout_ms'];
    if (data.containsKey('engine_create_case_timeout_ms') &&
        (reloadTimeout is! int ||
            reloadTimeout < 60000 ||
            reloadTimeout > 300000 ||
            !(runtime == 'litert'
                ? backend == 'gpu' || backend == 'cpu' || backend == 'web_gpu'
                : backend == 'webgpu'))) {
      throw const ValidationProfileException(
        'engine_create_case_timeout_ms requires a LiteRT native CPU/GPU, '
        'LiteRT Web GPU or GGUF WebGPU profile and an integer from 60000 to 300000',
      );
    }
    final cleanupTimeout = data['cleanup_timeout_ms'];
    if (data.containsKey('cleanup_timeout_ms') &&
        (cleanupTimeout is! int ||
            cleanupTimeout < 10000 ||
            cleanupTimeout > 60000 ||
            runtime != 'litert' ||
            backend != 'gpu')) {
      throw const ValidationProfileException(
        'cleanup_timeout_ms requires a LiteRT GPU profile and an integer '
        'from 10000 to 60000',
      );
    }
    final inflightTimeout = data['inflight_case_timeout_ms'];
    final supportsInflightTimeout =
        (runtime == 'litert' && backend == 'cpu') ||
        (runtime == 'gguf' && backend == 'vulkan');
    if (data.containsKey('inflight_case_timeout_ms') &&
        (inflightTimeout is! int ||
            inflightTimeout < 60000 ||
            inflightTimeout > 180000 ||
            !supportsInflightTimeout)) {
      throw const ValidationProfileException(
        'inflight_case_timeout_ms requires a LiteRT CPU or GGUF Vulkan profile and an '
        'integer from 60000 to 180000',
      );
    }
    if (!const ['quick', 'focused', 'release'].contains(selection)) {
      throw const ValidationProfileException(
        'selection must be quick, focused or release',
      );
    }
    final focus = data['focus_features'] ?? const [];
    if (focus is! List ||
        focus.any((feature) => !validationFeatures.containsKey(feature)) ||
        focus.toSet().length != focus.length ||
        (selection != 'focused' && data.containsKey('focus_features')) ||
        (selection == 'focused') != focus.isNotEmpty) {
      throw const ValidationProfileException(
        'Only focused selection requires a nonempty unique focus_features list '
        'of catalog feature IDs',
      );
    }
    final lora = focusFeatures.contains('lora');
    if (data.containsKey('lora') != (lora && runtime == 'gguf') ||
        (data.containsKey('lora') && !_isArtifact(data['lora'], '.gguf')) ||
        (lora &&
            (focusFeatures.length != 1 ||
                nativeReference ||
                backend != 'cpu' ||
                (runtime == 'litert' ? !isChat : model['kind'] != 'raw')))) {
      throw const ValidationProfileException(
        'LoRA requires a dedicated public CPU profile with a GGUF adapter '
        'lock for raw GGUF or a chat LiteRT-LM model',
      );
    }
    if (focusFeatures.any(litertRoutingFeatures.contains) &&
        (!focusFeatures.every(litertRoutingFeatures.contains) ||
            runtime != 'litert' ||
            backend != 'cpu' ||
            !isChat ||
            selection != 'focused' ||
            threads != 2 ||
            data.containsKey('fixtures') ||
            data['history_controls'] == true ||
            nativeReference)) {
      throw const ValidationProfileException(
        'LiteRT-LM routing needs a dedicated focused public CPU chat profile '
        'with two threads and no overrides',
      );
    }
    if (isLiteRtWeb &&
        (!isChat ||
            selection != 'focused' ||
            focusFeatures.join(',') != 'history,tools' ||
            (backend == 'web_cpu'
                ? data['enable_thinking'] != true
                : data['enable_thinking'] is! bool) ||
            data.containsKey('threads') ||
            data['history_controls'] == true ||
            nativeReference)) {
      throw const ValidationProfileException(
        'LiteRT-LM Web needs a focused history and tools chat profile with an '
        'explicit thinking setting and no thread count. Web CPU requires thinking enabled.',
      );
    }
    if (data.containsKey('projector') !=
            (focusFeatures.contains('tool_result_media') ||
                isMultimodalChat ||
                isDesktopVideo) ||
        (data.containsKey('projector') &&
            (runtime != 'gguf' ||
                ![
                  'cpu',
                  'metal',
                  if (!isMultimodalChat && !isDesktopVideo) 'webgpu',
                ].contains(backend) ||
                !isChat ||
                nativeReference ||
                !_isArtifact(data['projector'], '.gguf') ||
                data['projector']['revision'] != model['revision']))) {
      throw const ValidationProfileException(
        'Chat media needs a native CPU/Metal GGUF chat profile with a matching '
        'immutable projector lock and a chat media '
        'focus; WebGPU admits tool_result_media only',
      );
    }
    if (isMultimodalChat &&
        (focusFeatures.length != 1 ||
            backend != 'cpu' ||
            contextSize != 4096 ||
            maxTokens != 24 ||
            threads != 4 ||
            enableThinking)) {
      throw const ValidationProfileException(
        'Multimodal chat needs a dedicated CPU profile with context 4096, '
        '24 output tokens, four threads and thinking disabled',
      );
    }
    if (isDesktopVideo &&
        (focusFeatures.length != 1 ||
            selection != 'focused' ||
            backend != 'cpu' ||
            contextSize != 4096 ||
            maxTokens != 24 ||
            threads != 2 ||
            enableThinking ||
            model['sha256'] != desktopVideoFixture['model_sha256'] ||
            chatProjector?['sha256'] !=
                desktopVideoFixture['projector_sha256'] ||
            data.containsKey('fixtures'))) {
      throw const ValidationProfileException(
        'Desktop video needs the locked Gemma 4 CPU chat model and projector '
        'with two threads, context 4096, 24 output tokens and thinking disabled',
      );
    }
    final overrides = data['fixtures'];
    if (overrides != null &&
        (overrides is! Map ||
            overrides.entries.any(
              (entry) =>
                  !validationFixtures.containsKey(entry.key) ||
                  entry.value is! Map ||
                  (const {
                        'native_json_schema_capability',
                        'state_persistence',
                        'tool_result_media',
                        'next_token_scoring',
                        'sampler_controls',
                        'native_sampler_tokens',
                        'extended_sampler_controls',
                        'sampler_variants',
                        'mirostat_v1_sampling',
                        'dry_breaker_discrimination',
                        'sampler_control_discrimination',
                        'min_p_threshold_discrimination',
                        'generated_token_logprobs',
                        'multimodal_chat',
                        'desktop_video',
                        ...catalogTwentyFourFeatures,
                        ...loraAndTextEmbeddingFeatures,
                        ...litertRoutingFeatures,
                        ...litertRoutingV2Fixtures,
                      }.contains(entry.key) &&
                      (entry.value as Map).isNotEmpty) ||
                  (entry.value as Map).entries.any(
                    (field) =>
                        !validationFixtures[entry.key]!.containsKey(
                          field.key,
                        ) ||
                        // Core overrides are synthetic text/predicate fixtures;
                        // tool/media schemas need their own qualified pack.
                        field.value is! String ||
                        validationFixtures[entry.key]![field.key] is! String,
                  ),
            ))) {
      throw const ValidationProfileException('Invalid core fixture override');
    }
    for (final key in ['enable_thinking', 'history_controls']) {
      if (data.containsKey(key) && data[key] is! bool) {
        throw ValidationProfileException('$key must be a boolean');
      }
    }
    if (data['history_controls'] == true &&
        (runtime != 'litert' || backend != 'cpu' || !isChat)) {
      throw const ValidationProfileException(
        'Optional history controls require a LiteRT CPU chat profile',
      );
    }
    if (!const [
          'public_api',
          'native_c_api',
        ].contains(data['execution_path'] ?? 'public_api') ||
        (nativeReference && backend != 'npu')) {
      throw const ValidationProfileException(
        'Native C API controls require an explicit NPU profile',
      );
    }
    if (backend == 'npu') {
      npu_policy.npuModelDelivery(data['npu_target'] as Map? ?? const {});
      if (npuEvidence == npu_policy.placementAbi1) {
        npu_policy.npuLockedRuntimeTag(data['npu_target'] as Map);
        if (nativeReference) {
          throw const ValidationProfileException(
            'placement_abi_1 requires public_api',
          );
        }
      }
    }
    if (nativeReference && !enableThinking) {
      throw const ValidationProfileException(
        'Native C API controls currently require thinking enabled',
      );
    }
  }

  /// JSON definition; callers receive a defensive copy through [toJson].
  final Map<String, dynamic> data;

  /// Stable profile identifier.
  String get id => data['id'] as String;

  /// Model format/runtime identity.
  String get runtime => data['runtime'] as String;

  /// Explicit runtime selector.
  String get backend => data['backend'] as String;

  /// Immutable model definition.
  Map<String, dynamic> get model => data['model'] as Map<String, dynamic>;

  /// Expected bytes SHA256.
  String get modelHash => model['sha256'] as String;

  /// Safe local model basename.
  String get filename => model['filename'] as String;

  /// Whether semantic chat cases apply.
  bool get isChat => model['kind'] == 'chat';

  /// Whether the model is a decision encoder that runs only decision cases.
  bool get isDecision => model['kind'] == 'decision';

  /// Whether this is a multimodal embedding-only pack.
  bool get isEmbedding => model['kind'] == 'embedding' && !isTextEmbedding;

  /// Whether the profile selects projector-free text embedding cases.
  bool get isTextEmbedding =>
      data['focus_features'] is List &&
      (data['focus_features'] as List).contains('text_embedding_profiles');

  /// Immutable GGUF LoRA adapter definition, present only for GGUF LoRA runs.
  Map<String, dynamic>? get loraAdapter =>
      data['lora'] as Map<String, dynamic>?;

  /// Immutable matching projector definition.
  Map<String, dynamic> get embeddingProjector =>
      (data['embedding'] as Map)['projector'] as Map<String, dynamic>;

  /// Whether the profile selects the dedicated user-media chat pack.
  bool get isMultimodalChat => focusFeatures.contains('multimodal_chat');

  /// Whether the profile selects the desktop video pack.
  bool get isDesktopVideo => focusFeatures.contains('desktop_video');

  /// Locked projector for a chat media profile, if any.
  Map<String, dynamic>? get chatProjector =>
      data['projector'] as Map<String, dynamic>?;

  /// Locked vision projector of a tool-result media profile, if any.
  Map<String, dynamic>? get toolResultProjector =>
      isMultimodalChat || isDesktopVideo ? null : chatProjector;

  /// Whether this profile selects the browser LiteRT-LM text-history adapter.
  bool get isLiteRtWeb => backend == 'web_cpu' || backend == 'web_gpu';

  /// Whether this journal uses the WebGPU generation contracts.
  bool usesWebGgufCaseEvidence(int version, {required bool web}) =>
      web &&
      runtime == 'gguf' &&
      backend == 'webgpu' &&
      version >= webGgufGenerationCatalogVersion;

  /// Whether load cases record the Web pack capability receipt.
  bool get isWebPackProfile =>
      isLiteRtWeb || (backend == 'webgpu' && chatProjector != null);

  /// Locked decision head and optional config, keyed `head` and `config`.
  Map<String, dynamic> get decisionArtifacts =>
      data['decision'] as Map<String, dynamic>? ?? const {};

  static bool _isArtifact(Object? value, String extension) {
    if (value is! Map ||
        value.keys.any(
          (key) =>
              !['filename', 'revision', 'sha256', 'bytes', 'url'].contains(key),
        )) {
      return false;
    }
    final filename = value['filename'];
    final revision = value['revision'];
    final url = value['url'];
    final bytes = value['bytes'];
    if (filename is! String ||
        revision is! String ||
        url is! String ||
        bytes is! int) {
      return false;
    }
    final uri = Uri.tryParse(url);
    return uri != null &&
        uri.scheme == 'https' &&
        uri.userInfo.isEmpty &&
        !uri.hasQuery &&
        !uri.hasFragment &&
        uri.path.endsWith('/$revision/$filename') &&
        RegExp(r'^[0-9a-f]{40}$').hasMatch(revision) &&
        RegExp(r'^[0-9a-f]{64}$').hasMatch('${value['sha256']}') &&
        RegExp(r'^[a-zA-Z0-9_.-]+$').hasMatch(filename) &&
        filename.endsWith(extension) &&
        bytes > 0;
  }

  /// Context token budget.
  int get contextSize => data['context_size'] as int? ?? 1024;

  /// Maximum generation length.
  int get maxTokens => data['max_tokens'] as int? ?? 32;

  /// Native inference threads.
  int get threads => data['threads'] as int? ?? 4;

  /// Deadline for cases that include an engine create, when overridden.
  Duration? get engineCreateCaseTimeout {
    final value = data['engine_create_case_timeout_ms'] as int?;
    return value == null ? null : Duration(milliseconds: value);
  }

  /// Bound on engine disposal during cleanup, when overridden.
  Duration? get cleanupTimeout {
    final value = data['cleanup_timeout_ms'] as int?;
    return value == null ? null : Duration(milliseconds: value);
  }

  /// Deadline for the cases that run the uncancelled in-flight control, when
  /// overridden.
  Duration? get inflightCaseTimeout {
    final value = data['inflight_case_timeout_ms'] as int?;
    return value == null ? null : Duration(milliseconds: value);
  }

  /// Locked phone-sized deadline for the embedding pack, including load.
  Duration? get embeddingCaseTimeout => isEmbedding
      ? Duration(
          milliseconds: (data['embedding'] as Map)['case_timeout_ms'] as int,
        )
      : null;

  /// Per-generation execution evidence required by this NPU profile.
  String get npuEvidence =>
      npu_policy.npuEvidenceKind(data['npu_target'] as Map? ?? const {});

  /// How the Android host receives the locked NPU model.
  String get npuModelDelivery =>
      npu_policy.npuModelDelivery(data['npu_target'] as Map? ?? const {});

  /// Catalog selection; release includes explicit uncovered obligations.
  String get selection => data['selection'] as String? ?? 'quick';

  /// Canonical feature set used only by focused runs.
  List<String> get focusFeatures =>
      List<String>.from(data['focus_features'] as List? ?? const [])..sort();

  /// Separate direct-C-API controls from public-package qualification.
  bool get nativeReference => data['execution_path'] == 'native_c_api';

  /// Explicit model setting; preserves existing NPU and Qwen pilot defaults.
  bool get enableThinking =>
      data['enable_thinking'] as bool? ?? backend == 'npu';

  /// Adds the same seeded, literal-system, no-system and combined diagnostics.
  bool get historyControls =>
      nativeReference || data['history_controls'] == true;

  List<String> _quickCaseIds(int catalogVersion) => isEmbedding
      ? [
          'C01.load',
          for (final definition in embeddingValidationCases) definition.id,
        ]
      : isLiteRtWeb
      ? ['C01.load', 'C06.history', 'C09.reload', 'C12.recovery']
      : isMultimodalChat ||
            isDesktopVideo ||
            isTextEmbedding ||
            focusFeatures.contains('lora') ||
            focusFeatures.any(litertRoutingFeatures.contains)
      ? ['C01.load']
      : isDecision
      ? [
          'C01.load',
          for (final definition in decisionValidationCases) definition.id,
        ]
      : [
          'C01.load',
          if (!nativeReference) ...['C02.unicode', 'C03.raw'],
          if (isChat) ...['C04.hello', 'C04.arithmetic'],
          if (isChat) 'C06.history',
          if (historyControls && isChat) ...[
            'C06.history.public_system_wire',
            'C06.history.no_system',
            'C06.history.combined',
          ],
          if (!nativeReference) 'C08.cancel',
          if (!nativeReference && catalogVersion >= 5) ...[
            'C08.cancel.early',
            if (runtime == 'gguf' || catalogVersion >= 7) ...[
              'C08.cancel.restart',
              'C08.overlap',
            ],
          ],
          'C09.reload',
          if (!nativeReference) ...[
            'C10.limit',
            if (catalogVersion >= 5 && runtime == 'gguf') 'C12.grammar',
            'C12.recovery',
          ],
          'B01.warmup',
          'B01.1',
          'B01.2',
          'B01.3',
        ];

  /// Original journal-v1 obligations, retained for existing report imports.
  List<String> get legacyCaseIds => [
    ..._quickCaseIds(1),
    if (selection == 'release') ...[
      'C05.thinking',
      'C07.tools',
      'C10.stop',
      'C11.batching',
      'C12.guards',
    ],
  ];

  /// Expanded obligations; a focused run adds relevant cases to the quick core.
  List<String> get caseIds => caseIdsForCatalog(validationCatalogVersion);

  /// Obligations that catalog [version] derived from this profile.
  List<String> caseIdsForCatalog(int version) => [
    ..._quickCaseIds(version),
    for (final definition in extendedValidationCases)
      if (catalogDeclaresCase(definition.id, version) &&
          _structuredOmission(definition.id) == null &&
          !(definition.id.startsWith('T') && nativeReference) &&
          _stateOmission(definition.id) == null &&
          _mediaOmission(definition.id) == null &&
          _scoringOmission(definition.id) == null &&
          _samplerOmission(definition.id) == null &&
          _multimodalChatOmission(definition.id) == null &&
          _desktopVideoOmission(definition.id) == null &&
          _catalogTwentyFourOmission(definition.id) == null &&
          _loraOmission(definition.id) == null &&
          _textEmbeddingOmission(definition.id) == null &&
          _litertRoutingOmission(definition.id) == null &&
          (selection == 'release' ||
              (selection == 'focused' &&
                  definition.features.any(focusFeatures.contains))))
        definition.id,
  ];

  /// Resolved synthetic fixtures, including explicit model-specific overrides.
  Map<String, dynamic> get fixtures {
    final overrides = data['fixtures'] as Map? ?? const {};
    return {
      for (final entry in validationFixtures.entries)
        entry.key: {...entry.value, ...?overrides[entry.key] as Map?},
      if (isDecision) 'decision': {...decisionValidationFixture},
      if (isEmbedding) 'embeddings': {...embeddingValidationFixture},
    };
  }

  Map<String, dynamic> _fixturesForVersion(int version) {
    final resolved = fixtures;
    if (version < desktopVideoCatalogVersion) resolved.remove('desktop_video');
    if (version < litertRoutingV2CatalogVersion) {
      litertRoutingV2Fixtures.forEach(resolved.remove);
    }
    if (version < litertRoutingCatalogVersion) {
      litertRoutingFeatures.forEach(resolved.remove);
    }
    if (version < loraAndTextEmbeddingCatalogVersion) {
      loraAndTextEmbeddingFeatures.forEach(resolved.remove);
    }
    if (version < 24) catalogTwentyFourFeatures.forEach(resolved.remove);
    if (version < 23) resolved.remove('min_p_threshold_discrimination');
    if (version < 22) resolved.remove('sampler_control_discrimination');
    if (version < 21) resolved.remove('dry_breaker_discrimination');
    if (version < 20) resolved.remove('mirostat_v1_sampling');
    if (version < 19) resolved.remove('sampler_variants');
    if (version < 18) resolved.remove('extended_sampler_controls');
    if (version < 17) resolved.remove('multimodal_chat');
    if (version < 16) {
      resolved.remove('native_sampler_tokens');
      resolved.remove('generated_token_logprobs');
    }
    if (version < 15) resolved.remove('sampler_controls');
    if (version < 13) resolved.remove('next_token_scoring');
    if (version < 12) resolved.remove('tool_result_media');
    if (version < 11) resolved.remove('state_persistence');
    if (version < 10) resolved.remove('native_json_schema_capability');
    if (version < 9) resolved.remove('tokenization');
    if (version < 8) resolved.remove('structured_output');
    if (version < 6) resolved.remove('inflight');
    if (version < 5) resolved.remove('invalid_grammar');
    if (version < 4) {
      final tools = resolved['tools'] as Map;
      final tool = tools['tool'] as Map;
      final function = tool['function'] as Map;
      resolved['tools'] = {
        ...tools,
        'tool': {
          ...tool,
          'function': {
            ...function,
            'parameters': {
              ...function['parameters'] as Map,
              'additionalProperties': false,
            },
          },
        },
      };
      resolved['unicode_generation'] = {
        ...resolved['unicode_generation'] as Map,
        'qualification':
            (data['fixtures']
                as Map?)?['unicode_generation']?['qualification'] ??
            'requires an exact-model reference before execution',
      };
    }
    return resolved;
  }

  /// Text read by the runner and included in the replay catalog.
  String fixtureText(String fixture, String field) =>
      (fixtures[fixture] as Map)[field] as String;

  /// The resolved fixtures whose identity is bound to one case record.
  Map<String, dynamic> caseFixtures(
    String id, {
    int catalogVersion = validationCatalogVersion,
  }) => {
    for (final key in validationCase(
      id,
      catalogVersion: catalogVersion,
    ).fixtures)
      key: _fixturesForVersion(catalogVersion)[key],
  };

  /// Current selected/omitted inventory with reproducible fixture contents.
  Map<String, dynamic> get catalog =>
      catalogForVersion(validationCatalogVersion);

  /// Reconstructs a supported historical catalog without inventing new evidence.
  Map<String, dynamic> catalogForVersion(int version) {
    validationCase('C11.batching', catalogVersion: version);
    if ((isDecision || isEmbedding) && version < 5) {
      throw const ValidationProfileException(
        'Decision and embedding cases require catalog version 5 or newer',
      );
    }
    if (version == 1 &&
        (focusFeatures.contains('batching') ||
            (data['fixtures'] as Map?)?.containsKey('batching') == true)) {
      throw const ValidationProfileException(
        'Batching selection requires catalog version 2',
      );
    }
    final overrides = data['fixtures'] as Map?;
    if (version < desktopVideoCatalogVersion &&
        (isDesktopVideo || overrides?.containsKey('desktop_video') == true)) {
      throw const ValidationProfileException(
        'Desktop video requires catalog $desktopVideoCatalogVersion or newer',
      );
    }
    if (version < webLiteRtGpuCatalogVersion && backend == 'web_gpu') {
      throw const ValidationProfileException(
        'LiteRT-LM Web GPU requires catalog $webLiteRtGpuCatalogVersion or newer',
      );
    }
    if (version < webGgufGenerationCatalogVersion &&
        id == 'gemma4-gguf-webgpu') {
      throw const ValidationProfileException(
        'Gemma 4 GGUF WebGPU requires catalog $webGgufGenerationCatalogVersion or newer',
      );
    }
    if (version < webProfileCatalogVersion && isWebPackProfile) {
      throw const ValidationProfileException(
        'LiteRT-LM Web CPU and WebGPU tool-result media profiles require '
        'catalog $webProfileCatalogVersion or newer',
      );
    }
    if (version < litertRoutingCatalogVersion &&
        (focusFeatures.any(litertRoutingFeatures.contains) ||
            litertRoutingFeatures.any(
              (key) => overrides?.containsKey(key) == true,
            ))) {
      throw const ValidationProfileException(
        'LiteRT-LM routing selections require catalog '
        '$litertRoutingCatalogVersion or newer',
      );
    }
    if (version < litertRoutingV2CatalogVersion &&
        (focusFeatures.join(',') == 'litert_qwen3_thinking_switch' ||
            litertRoutingV2Fixtures.any(
              (key) => overrides?.containsKey(key) == true,
            ))) {
      throw const ValidationProfileException(
        'Legacy Qwen3 routing selection or new routing fixtures require '
        'catalog $litertRoutingV2CatalogVersion or newer',
      );
    }
    if (version < loraAndTextEmbeddingCatalogVersion &&
        (focusFeatures.any(loraAndTextEmbeddingFeatures.contains) ||
            loraAndTextEmbeddingFeatures.any(
              (key) => overrides?.containsKey(key) == true,
            ))) {
      throw const ValidationProfileException(
        'LoRA and text embedding selections require catalog '
        '$loraAndTextEmbeddingCatalogVersion or newer',
      );
    }
    if (version < 24 &&
        (focusFeatures.any(catalogTwentyFourFeatures.contains) ||
            catalogTwentyFourFeatures.any(
              (key) => overrides?.containsKey(key) == true,
            ))) {
      throw const FormatException(
        'Diagnostics, session clock and speculative decoding selections or '
        'fixtures require catalog version 24',
      );
    }
    if (version < 23 &&
        overrides?.containsKey('min_p_threshold_discrimination') == true) {
      throw const FormatException(
        'Min-P threshold discrimination fixture requires catalog 23',
      );
    }
    if (version < 22 &&
        overrides?.containsKey('sampler_control_discrimination') == true) {
      throw const ValidationProfileException(
        'Sampler control discrimination fixture requires catalog 22',
      );
    }
    if (version < 21 &&
        overrides?.containsKey('dry_breaker_discrimination') == true) {
      throw const ValidationProfileException(
        'DRY breaker discrimination fixture requires catalog 21',
      );
    }
    if (version < 20 &&
        overrides?.containsKey('mirostat_v1_sampling') == true) {
      throw const ValidationProfileException(
        'Mirostat v1 sampling fixture requires catalog 20',
      );
    }
    if (version < 19 && overrides?.containsKey('sampler_variants') == true) {
      throw const ValidationProfileException(
        'Sampler variant fixtures require catalog 19',
      );
    }
    if (version < 18 &&
        overrides?.containsKey('extended_sampler_controls') == true) {
      throw const ValidationProfileException(
        'Extended sampler fixtures require catalog 18',
      );
    }
    if (version < 16 &&
        (overrides?.containsKey('native_sampler_tokens') == true ||
            overrides?.containsKey('generated_token_logprobs') == true)) {
      throw const ValidationProfileException(
        'Sampler token fixtures require catalog 16',
      );
    }
    if (version < 17 &&
        (isMultimodalChat ||
            overrides?.containsKey('multimodal_chat') == true)) {
      throw const ValidationProfileException(
        'Multimodal chat selection or fixture requires catalog version 17',
      );
    }
    if (version < 15 &&
        (focusFeatures.contains('sampler_controls') ||
            (data['fixtures'] as Map?)?.containsKey('sampler_controls') ==
                true)) {
      throw const ValidationProfileException(
        'Sampler-control selection or fixture requires catalog version 15',
      );
    }
    if (version < 13 &&
        (focusFeatures.contains('next_token_scoring') ||
            (data['fixtures'] as Map?)?.containsKey('next_token_scoring') ==
                true)) {
      throw const ValidationProfileException(
        'Next-token scoring selection or fixture requires catalog version 13',
      );
    }
    if (version < 12 &&
        (focusFeatures.contains('tool_result_media') ||
            (data['fixtures'] as Map?)?.containsKey('tool_result_media') ==
                true)) {
      throw const ValidationProfileException(
        'Tool-result media selection or fixture requires catalog version 12',
      );
    }
    if (version < 11 &&
        (focusFeatures.contains('state_persistence') ||
            (data['fixtures'] as Map?)?.containsKey('state_persistence') ==
                true)) {
      throw const ValidationProfileException(
        'State selection or fixture requires catalog version 11',
      );
    }
    if (version < 9 &&
        (focusFeatures.contains('tokenization') ||
            (data['fixtures'] as Map?)?.containsKey('tokenization') == true)) {
      throw const ValidationProfileException(
        'Tokenization selection or fixture requires catalog version 9',
      );
    }
    if (version < 8 && focusFeatures.any(catalogEightFeatures.contains)) {
      throw const ValidationProfileException(
        'Structured-output selection requires catalog version 8',
      );
    }
    if (version < 6 &&
        (data['fixtures'] as Map?)?.containsKey('inflight') == true) {
      throw const ValidationProfileException(
        'In-flight fixture requires catalog version 6',
      );
    }
    if (version < 5 &&
        (data['fixtures'] as Map?)?.containsKey('invalid_grammar') == true) {
      throw const ValidationProfileException(
        'Invalid grammar fixture requires catalog version 5',
      );
    }
    final selected = caseIdsForCatalog(version);
    return {
      'version': version,
      'features': {
        for (final entry in validationFeatures.entries)
          if ((version != 1 || entry.key != 'batching') &&
              (version >= 8 || !catalogEightFeatures.contains(entry.key)) &&
              (version >= 9 || entry.key != 'tokenization') &&
              (version >= 11 || entry.key != 'state_persistence') &&
              (version >= 12 || entry.key != 'tool_result_media') &&
              (version >= 13 || entry.key != 'next_token_scoring') &&
              (version >= 15 || entry.key != 'sampler_controls') &&
              (version >= 17 || entry.key != 'multimodal_chat') &&
              (version >= desktopVideoCatalogVersion ||
                  entry.key != 'desktop_video') &&
              (version >= 24 ||
                  !catalogTwentyFourFeatures.contains(entry.key)) &&
              (version >= loraAndTextEmbeddingCatalogVersion ||
                  !loraAndTextEmbeddingFeatures.contains(entry.key)) &&
              (version >= litertRoutingCatalogVersion ||
                  !litertRoutingFeatures.contains(entry.key)))
            entry.key: entry.value,
        if (isDecision) 'decision': 1,
        if (isEmbedding) 'embeddings': 1,
      },
      'selection': selection,
      'focus_features': focusFeatures,
      'fixtures': {
        for (final entry in _fixturesForVersion(version).entries)
          if ((version != 1 || entry.key != 'batching') &&
              (version >= 3 || entry.key != 'stop'))
            entry.key: entry.value,
      },
      'cases': [
        for (final definition in [
          ...validationCaseCatalog,
          if (isDecision) ...decisionValidationCases,
          if (isEmbedding) ...embeddingValidationCases,
        ])
          if (catalogDeclaresCase(definition.id, version))
            {
              ...validationCase(
                definition.id,
                catalogVersion: version,
              ).toJson(),
              'selected': selected.contains(definition.id),
              if (!selected.contains(definition.id))
                'omission_reason': _omissionReason(definition.id),
            },
      ],
    };
  }

  /// Why this profile cannot run structured-output case [id], or null.
  /// Runtimes without a constraint keep only the capability contract case.
  String? _structuredOmission(String id) {
    if (!id.startsWith('S')) return null;
    if (nativeReference) return 'outside_native_reference_scope';
    if (id == 'S01.capabilities') return null;
    if (runtime == 'litert') return 'litert_grammar_unsupported';
    if (backend == 'webgpu' && id == 'S05.grammar.lazy') {
      return 'webgpu_lazy_grammar_unsupported';
    }
    return null;
  }

  String? _stateOmission(String id) {
    if (!id.startsWith('P')) return null;
    if (nativeReference) return 'outside_native_reference_scope';
    if (id == 'P01.capability' || id == 'P05.identity') return null;
    if (runtime != 'gguf' || backend != 'cpu') {
      return 'outside_initial_native_cpu_state_scope';
    }
    return null;
  }

  String? _scoringOmission(String id) {
    if (!id.startsWith('N')) return null;
    if (nativeReference) return 'outside_native_reference_scope';
    if (id == 'N01.capability') return null;
    if (runtime != 'gguf' || backend != 'cpu') {
      return 'outside_initial_native_cpu_scoring_scope';
    }
    return null;
  }

  String? _samplerOmission(String id) {
    if (!id.startsWith('G')) return null;
    if (nativeReference) return 'outside_native_reference_scope';
    if (id == 'G01.capability') return null;
    if ((isNativeSamplerTokenCase(id) || isExtendedSamplerCase(id)) &&
        this.id != 'sampler-gguf-cpu') {
      return 'outside_locked_sampler_token_profile';
    }
    if (runtime != 'gguf' || backend != 'cpu') {
      return 'outside_initial_native_cpu_sampler_scope';
    }
    return null;
  }

  /// Why this profile cannot run tool-result media case [id], or null.
  String? _mediaOmission(String id) {
    if (!id.startsWith('M')) return null;
    if (nativeReference) return 'outside_native_reference_scope';
    if (toolResultProjector == null) return 'no_vision_projector_locked';
    return null;
  }

  String? _multimodalChatOmission(String id) =>
      id.startsWith('V') && !isMultimodalChat
      ? 'outside_locked_multimodal_chat_scope'
      : null;

  String? _desktopVideoOmission(String id) =>
      id.startsWith('Y') && !isDesktopVideo
      ? 'outside_locked_desktop_video_scope'
      : null;

  /// Why this profile cannot run a diagnostics, template-clock or
  /// speculative case [id], or null. Each pack runs only on a profile that
  /// focuses it; LiteRT-LM runs only the speculative capability refusal.
  String? _catalogTwentyFourOmission(String id) {
    final feature = id.startsWith('O')
        ? 'diagnostics'
        : id.startsWith('K')
        ? 'session_clock'
        : id.startsWith('F')
        ? 'speculative_decoding'
        : null;
    if (feature == null) return null;
    if (!focusFeatures.contains(feature)) {
      return 'outside_locked_${feature}_profile';
    }
    if (nativeReference) return 'outside_native_reference_scope';
    if (feature == 'speculative_decoding' && runtime == 'litert') {
      return id == 'F01.capability' ? null : 'litert_speculative_unsupported';
    }
    if (runtime != 'gguf' || backend != 'cpu') {
      return 'outside_initial_native_cpu_${feature}_scope';
    }
    return null;
  }

  String? _loraOmission(String id) {
    if (!id.startsWith('L')) return null;
    if (!focusFeatures.contains('lora')) return 'outside_locked_lora_profile';
    if (runtime == 'litert' && id != 'L03.guards') {
      return 'litert_lora_unsupported';
    }
    return null;
  }

  String? _textEmbeddingOmission(String id) =>
      id.startsWith('X') && !isTextEmbedding
      ? 'outside_locked_text_embedding_profile'
      : null;

  String? _litertRoutingOmission(String id) {
    if (!id.startsWith('R')) return null;
    final feature = id == 'R01.renamed_qwen3_thinking'
        ? 'litert_qwen3_thinking_switch'
        : 'litert_bundle_routing';
    return focusFeatures.contains(feature)
        ? null
        : 'outside_locked_${feature}_profile';
  }

  String _omissionReason(String id) {
    if (isDecision) return 'decision_model_has_no_text_generation';
    if (isEmbedding) return 'embedding_model_has_no_text_generation';
    final packOmission =
        _loraOmission(id) ??
        _textEmbeddingOmission(id) ??
        _litertRoutingOmission(id) ??
        _desktopVideoOmission(id);
    if (packOmission != null) return packOmission;
    if (isTextEmbedding) return 'text_embedding_model_has_no_text_generation';
    final catalogTwentyFour = _catalogTwentyFourOmission(id);
    if (catalogTwentyFour != null) return catalogTwentyFour;
    final multimodalChat = _multimodalChatOmission(id);
    if (multimodalChat != null) return multimodalChat;
    final media = _mediaOmission(id);
    if (media != null) return media;
    final scoring = _scoringOmission(id);
    if (scoring != null) return scoring;
    final sampler = _samplerOmission(id);
    if (sampler != null) return sampler;
    final state = _stateOmission(id);
    if (state != null) return state;
    if (id.startsWith('T') && nativeReference) {
      return 'outside_native_reference_scope';
    }
    final structured = _structuredOmission(id);
    if (structured != null) return structured;
    if (id.startsWith('C06.history.') && !historyControls) {
      return 'history_controls_disabled';
    }
    if (!isChat && (id.startsWith('C04.') || id.startsWith('C06.'))) {
      return 'raw_model_has_no_chat_oracle';
    }
    if (nativeReference &&
        const [
          'C02.unicode',
          'C03.raw',
          'C08.cancel',
          'C08.cancel.early',
          'C08.cancel.restart',
          'C08.overlap',
          'C10.limit',
          'C12.grammar',
          'C12.recovery',
        ].contains(id)) {
      return 'outside_native_reference_scope';
    }
    if (isLiteRtWeb) {
      return switch (id) {
        'C02.unicode' => 'litert_web_tokenize_unsupported',
        'C12.grammar' => 'litert_grammar_unsupported',
        _ => 'outside_litert_web_history_tools_scope',
      };
    }
    if (runtime == 'litert' &&
        const ['C08.cancel.restart', 'C08.overlap'].contains(id)) {
      return 'litert_restart_contract_undefined';
    }
    if (runtime == 'litert' && id == 'C12.grammar') {
      return 'litert_grammar_unsupported';
    }
    return 'outside_selected_features';
  }

  /// Accelerator evidence is mandatory for an explicit accelerator selection.
  bool get requiresAcceleratorProof =>
      !['cpu', 'auto', 'blas', 'web_cpu'].contains(backend);

  /// NPU candidates require the installed Android host to verify the kit first.
  /// `webgpu` profiles run only on the [web] host, which runs decision
  /// profiles only on WebGPU.
  void requireRunnable({
    bool verifiedAndroidNpuHost = false,
    bool web = false,
  }) {
    if (backend == 'npu' && !verifiedAndroidNpuHost) {
      throw LlamaUnsupportedException(
        'NPU validation needs installed-app vendor packaging, SoC checks and '
        'per-generation execution proof. Use validation.dart npu-preflight '
        'to inspect the locked inputs without downloading or loading a model.',
      );
    }
    if (isDesktopVideo && web) {
      throw LlamaUnsupportedException(
        'Video input validation requires desktop llama.cpp and FFmpeg.',
      );
    }
    if (isMultimodalChat && web) {
      throw LlamaUnsupportedException(
        'Multimodal chat validation needs the desktop runner to prepare '
        'the locked projector and synthetic media. Use validation.dart local.',
      );
    }
    if (toolResultProjector != null && web && backend != 'webgpu') {
      throw LlamaUnsupportedException(
        'Tool-result media pack runs only on native desktop: the Web host '
        'does not prepare the locked vision projector.',
      );
    }
    if (web && (isTextEmbedding || focusFeatures.contains('lora'))) {
      throw LlamaUnsupportedException(
        'LoRA and text embedding profiles require the native validation CLI. '
        'Use validation.dart local.',
      );
    }
    if (web && focusFeatures.any(litertRoutingFeatures.contains)) {
      throw LlamaUnsupportedException(
        'LiteRT-LM routing profiles need native bundle metadata and host '
        'filename aliases; LiteRT-LM Web matches the filename only. Use '
        'validation.dart local.',
      );
    }
    if (isEmbedding && web) {
      throw LlamaUnsupportedException(
        'Embedding pack Web artifact/reference adapter is unqualified; keep Web NOT_RUN.',
      );
    }
    if (isLiteRtWeb && !web) {
      throw LlamaUnsupportedException(
        'The $backend backend runs only in the Web validation host.',
      );
    }
    if (backend == 'webgpu' && !web) {
      throw LlamaUnsupportedException(
        'The webgpu backend runs only in the Web validation host.',
      );
    }
    if (web && isDecision && backend != 'webgpu') {
      throw LlamaUnsupportedException(
        'Web decision validation runs only on WebGPU: decision cases on the '
        'WASM CPU exceed the case deadline '
        '(doc/cross_platform_validation.md#decision-profiles). Use '
        'decision-gguf-webgpu.',
      );
    }
  }

  /// Configuration actually passed to the public model loader.
  ModelParams get loadParams {
    final device = switch (backend) {
      'web_cpu' => ComputeDevice.cpu,
      'web_gpu' => ComputeDevice.gpu,
      _ when runtime == 'litert' => ComputeDevice.values.byName(backend),
      _ => ComputeDevice.auto,
    };
    final gpuLayers = backend == 'cpu' || backend == 'web_cpu'
        ? 0
        : ModelParams.maxGpuLayers;
    if (runtime == 'litert') {
      return LiteRtLmModelParams(
        contextSize: contextSize,
        device: device,
        gpuLayers: gpuLayers,
        preferredBackend: device == ComputeDevice.cpu
            ? GpuBackend.cpu
            : GpuBackend.auto,
        // LiteRT-LM rejects a thread count for any backend but CPU.
        numberOfThreads: device == ComputeDevice.cpu && backend != 'web_cpu'
            ? threads
            : 0,
      );
    }
    final modelBytes = model['bytes'] as int;
    return LlamaCppModelParams(
      contextSize: contextSize,
      // Match the WebGPU backend's memory64 threshold and preserve small loads.
      modelBytesHint:
          backend == 'webgpu' && modelBytes >= 2 * 1024 * 1024 * 1024
          ? modelBytes
          : null,
      gpuLayers: gpuLayers,
      preferredBackend: backend == 'webgpu'
          ? GpuBackend.auto
          : GpuBackend.values.byName(backend),
      batchSize: isEmbedding || isTextEmbedding
          ? 2048
          : focusFeatures.contains('state_persistence')
          ? 8
          : 0,
      microBatchSize: isEmbedding || isTextEmbedding
          ? 2048
          : focusFeatures.contains('state_persistence')
          ? 8
          : 0,
      numberOfThreads: threads,
      numberOfThreadsBatch: threads,
    );
  }

  /// Requested sampler; NPU retains compiled runtime defaults instead.
  GenerationParams get generationParams => GenerationParams(
    maxTokens: maxTokens,
    temp: 0,
    seed: 1,
    topK: 40,
    topP: 0.9,
    minP: 0,
    penalty: 1.1,
    presencePenalty: 0,
    reusePromptPrefix: false,
  );

  /// Expanded options and explicit defaults for replay and cohort matching.
  Map<String, Object?> get effectiveConfig => {
    if (focusFeatures.any(litertRoutingFeatures.contains))
      'litert_routing_case_timeout_ms': litertRoutingCaseTimeoutMs,
    if (isTextEmbedding)
      'matryoshka_case_timeout_ms':
          textEmbeddingValidationFixture['matryoshka_timeout_ms'],
    if (focusFeatures.contains('lora'))
      'lora_adapter_sha256': loraAdapter?['sha256'],
    if (isEmbedding)
      'embedding_case_timeout_ms': embeddingCaseTimeout!.inMilliseconds,
    if (focusFeatures.contains('state_persistence')) ...{
      'state_batch_size': 8,
      'state_micro_batch_size': 8,
    },
    'context_size': contextSize,
    'threads': isLiteRtWeb ? 0 : threads,
    'batch_threads': runtime == 'litert' ? 0 : threads,
    'backend': backend,
    'gpu_layers_hint': loadParams.gpuLayers,
    'max_tokens': maxTokens,
    'sampling_application': backend == 'npu'
        ? 'runtime_defaults_requested_sampler_not_applied'
        : 'requested_sampler',
    'effective_npu_sampler': null,
    'temperature': 0,
    'seed': 1,
    'top_k': 40,
    'top_p': 0.9,
    'min_p': 0,
    'repeat_penalty': 1.1,
    'presence_penalty': 0,
    'stop_sequences': <String>[],
    'enable_thinking': enableThinking,
    'execution_path': nativeReference ? 'native_c_api' : 'public_api',
    'reuse_prompt_prefix': false,
    'stream_batch_tokens': generationParams.streamBatchTokenThreshold,
    'stream_batch_bytes': generationParams.streamBatchByteThreshold,
    'speculative_decoding': false,
    'grammar': null,
    'thinking_budget': null,
    'activation_type': null,
    'prefill_chunk_size': null,
    'dispatch_dir': backend == 'npu' ? 'android.nativeLibraryDir' : null,
    'batch_size': isEmbedding || isTextEmbedding ? 2048 : 0,
    'micro_batch_size': isEmbedding || isTextEmbedding ? 2048 : 0,
    'flash_attention': 'auto',
    'cache_type_k': 'f16',
    'cache_type_v': 'f16',
    'kv_unified': null,
    'use_mmap': true,
    'use_mlock': false,
    'load_mtp': false,
    'split_mode': 'layer',
    'main_gpu': 0,
    'loras': <String>[],
    'max_parallel_sequences': 1,
    'speculative_rollback_token_max': 0,
    'rope_frequency_base': null,
    'rope_frequency_scale': null,
    'prefer_memory64': null,
    'parallel_file_section_loading': null,
    'runtime_defaults': 'resolved by the recorded runtime artifact',
    'native_log_level': 'info',
    'cache_behavior': 'fresh request; runtime cache unknown',
  };

  /// Detached serialized definition.
  Map<String, dynamic> toJson() =>
      jsonDecode(jsonEncode(data)) as Map<String, dynamic>;
}
