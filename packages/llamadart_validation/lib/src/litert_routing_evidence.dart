import 'case_catalog.dart';
import 'manifest.dart';
import 'structured_output_evidence.dart';

const _qwen3ModelHash =
    'c5f39b4191926786c3e6668b62af4d6eb15248dfc7a5348252a9b406f33f2108';
const _legacyQwen3ModelHash =
    '555579ff2f4fd13379abe69c1c3ab5200f7338bc92471557f1d6614a6e5ab0b4';
const _gemma4ModelHash =
    '181938105e0eefd105961417e8da75903eacda102c4fce9ce90f50b97139a63c';
const _trialKeys = {
  'id',
  'alias',
  'prompt',
  'max_tokens',
  'enable_thinking',
  'chat_template_sha256',
  'routed_eos_token',
  'routed_template_sha256',
  'backend_name',
  'ready',
  'finish_reason',
  'content',
  'thinking',
};
const _strictSchemaKeys = {
  'supports_structured_output',
  'strict_schema_thinking',
  'strict_schema_admitted',
  'strict_schema_finish_reason',
  'strict_schema_content',
  'strict_schema_error_type',
};

/// One load of a locked bundle under a staged filename.
class LiteRtRoutingTrial {
  /// Describes a trial; [thinking] is requested and [reasons] is expected.
  const LiteRtRoutingTrial(
    this.id,
    this.alias, {
    required this.prompt,
    required this.maxTokens,
    required this.template,
    required this.thinking,
    required this.reasons,
    required this.answer,
    required this.eosToken,
    required this.routedTemplateSha256,
    this.finishReason = 'stop',
    this.strictSchema,
  });

  /// Stable name in the journal.
  final String id;

  /// Staged filename that the model loads under.
  final String alias;

  /// Single user message.
  final String prompt;

  /// Generation limit.
  final int maxTokens;

  /// Whether the public Qwen3 chat template overrides the bundle.
  final bool template;

  /// Whether the request enables thinking.
  final bool thinking;

  /// Whether separated reasoning text must be present, not merely allowed.
  final bool reasons;

  /// Pattern the trimmed visible answer must match in full.
  final RegExp answer;

  /// End-of-turn token of the family the loaded engine reports as selected.
  final String? eosToken;

  /// SHA-256 of the chat template the loaded engine reports as selected.
  final String? routedTemplateSha256;

  /// Required finish reason for the unconstrained chat turn.
  final String finishReason;

  /// Thinking mode and expected admission of the subsequent strict request.
  final ({bool thinking, bool admitted})? strictSchema;
}

List<LiteRtRoutingTrial> _legacyQwen3Trials() {
  const fixture = litertQwen3LegacyThinkingSwitchFixture;
  return [
    for (final (mode, template, thinking) in [
      ('control', false, false),
      ('override_off', true, false),
      ('override_on', true, true),
    ])
      LiteRtRoutingTrial(
        template ? 'legacy_$mode' : 'legacy_control_off',
        fixture['alias'] as String,
        prompt: fixture['prompt'] as String,
        maxTokens: fixture['${mode}_max_tokens'] as int,
        template: template,
        thinking: thinking,
        reasons: thinking,
        answer: RegExp(template ? fixture['answer_pattern'] as String : r'^$'),
        eosToken: template ? fixture['eos_token'] as String : null,
        routedTemplateSha256: template
            ? fixture['template_sha256'] as String
            : null,
        finishReason: template
            ? 'stop'
            : fixture['control_finish_reason'] as String,
      ),
  ];
}

/// Trials the locked profile runs for case [id]; empty for any other pair.
List<LiteRtRoutingTrial> litertRoutingTrials(
  String id,
  ValidationProfile profile, {
  int catalogVersion = validationCatalogVersion,
}) {
  final v2 = catalogVersion >= litertRoutingV2CatalogVersion;
  if (id == 'R01.renamed_qwen3_thinking' &&
      v2 &&
      profile.modelHash == _legacyQwen3ModelHash) {
    return _legacyQwen3Trials();
  }
  final qwen3 = profile.modelHash == _qwen3ModelHash;
  if (id == 'R01.renamed_qwen3_thinking' && qwen3) {
    final fixture = litertQwen3ThinkingSwitchFixture;
    LiteRtRoutingTrial trial(
      String id, {
      required bool template,
      bool on = false,
    }) => LiteRtRoutingTrial(
      id,
      fixture['alias'] as String,
      prompt: fixture['prompt'] as String,
      maxTokens: fixture['max_tokens'] as int,
      template: template,
      thinking: on,
      reasons: on,
      answer: RegExp(fixture['answer_pattern'] as String),
      eosToken: fixture['eos_token'] as String,
      routedTemplateSha256: fixture['template_sha256'] as String,
    );
    return [
      trial('control_off', template: false),
      trial('override_off', template: true),
      trial('override_on', template: true, on: true),
    ];
  }
  if (id != 'R02.bundle_model_type_routing') return const [];
  final fixture = litertBundleRoutingFixture;
  if (qwen3) {
    LiteRtRoutingTrial trial(String id, {required bool thinking}) =>
        LiteRtRoutingTrial(
          id,
          fixture['declared_family_alias'] as String,
          prompt: fixture['qwen3_prompt'] as String,
          maxTokens: fixture['max_tokens'] as int,
          template: false,
          thinking: thinking,
          reasons: thinking,
          answer: RegExp(fixture['qwen3_answer_pattern'] as String),
          eosToken: fixture['qwen3_eos_token'] as String,
          routedTemplateSha256: fixture['qwen3_template_sha256'] as String,
          strictSchema: v2 ? (thinking: !thinking, admitted: thinking) : null,
        );
    return [
      trial('declared_over_gemma4_filename', thinking: true),
      if (v2)
        trial(
          'declared_over_gemma4_filename_schema_thinking_refused',
          thinking: false,
        ),
    ];
  }
  if (profile.modelHash != _gemma4ModelHash) return const [];
  final answer = RegExp(
    '^${RegExp.escape(fixture['gemma_answer'] as String)}\$',
  );
  return [
    for (final (id, alias, family, strictThinking) in [
      (
        'declared_gemma4_generic',
        fixture['generic_alias'] as String,
        'gemma4',
        true,
      ),
      if (v2)
        for (final entry
            in (litertBundleRoutingStrictFixture['older_gemma_aliases']
                    as Map<String, String>)
                .entries)
          (
            'declared_gemma4_over_${entry.key}_filename',
            entry.value,
            'gemma4',
            false,
          ),
      (
        'qwen3_filename_retained',
        fixture['filename_alias'] as String,
        'qwen3',
        true,
      ),
    ])
      LiteRtRoutingTrial(
        id,
        alias,
        prompt: fixture['gemma_prompt'] as String,
        maxTokens: fixture['max_tokens'] as int,
        template: false,
        thinking: true,
        reasons: family == 'gemma4',
        answer: answer,
        eosToken: fixture['${family}_eos_token'] as String,
        routedTemplateSha256: fixture['${family}_template_sha256'] as String,
        strictSchema: v2
            ? (thinking: strictThinking, admitted: family == 'gemma4')
            : null,
      ),
  ];
}

/// The measured routing is specific to these bundle bytes and CPU backend.
bool litertRoutingPackApplies(
  ValidationProfile profile,
  Map diagnostics, {
  required bool web,
  int catalogVersion = validationCatalogVersion,
}) {
  if (web ||
      diagnostics['reported_gpu_layers'] != 0 ||
      diagnostics['context_size'] != profile.contextSize ||
      diagnostics['backend_name'] != 'LiteRT-LM cpu') {
    return false;
  }
  final focus = profile.focusFeatures.join(',');
  if (profile.modelHash == _legacyQwen3ModelHash) {
    return catalogVersion >= litertRoutingV2CatalogVersion &&
        profile.model['bytes'] == 614236160 &&
        focus == 'litert_qwen3_thinking_switch';
  }
  return profile.modelHash == _qwen3ModelHash
      ? profile.model['bytes'] == 613722264 &&
            focus == 'litert_bundle_routing,litert_qwen3_thinking_switch'
      : profile.modelHash == _gemma4ModelHash &&
            profile.model['bytes'] == 2588147712 &&
            focus == 'litert_bundle_routing';
}

bool _trialMatches(Object? value, LiteRtRoutingTrial spec) {
  final strict = spec.strictSchema;
  if (value is! Map ||
      value.length !=
          _trialKeys.length + (strict == null ? 0 : _strictSchemaKeys.length) ||
      !_trialKeys.every(value.containsKey) ||
      value['id'] != spec.id ||
      value['alias'] != spec.alias ||
      value['prompt'] != spec.prompt ||
      value['max_tokens'] != spec.maxTokens ||
      value['enable_thinking'] != spec.thinking ||
      value['backend_name'] != 'LiteRT-LM cpu' ||
      value['ready'] != true ||
      value['finish_reason'] != spec.finishReason ||
      value['routed_eos_token'] != spec.eosToken ||
      value['routed_template_sha256'] != spec.routedTemplateSha256) {
    return false;
  }
  final content = value['content'];
  final thinking = value['thinking'];
  if (content is! String || thinking is! String) return false;
  return spec.answer.hasMatch(content.trim()) &&
      thinking.trim().isNotEmpty == spec.reasons &&
      (strict == null || _strictSchemaMatches(value, strict));
}

bool _strictSchemaMatches(Map value, ({bool thinking, bool admitted}) spec) {
  if (!_strictSchemaKeys.every(value.containsKey) ||
      value['supports_structured_output'] != true ||
      value['strict_schema_thinking'] != spec.thinking ||
      value['strict_schema_admitted'] != spec.admitted) {
    return false;
  }
  final finish = value['strict_schema_finish_reason'];
  final content = value['strict_schema_content'];
  final error = value['strict_schema_error_type'];
  if (!spec.admitted) {
    return finish == null &&
        content == null &&
        error == 'LlamaUnsupportedException';
  }
  return finish == 'stop' &&
      error == null &&
      content is String &&
      conformsToFixtureSchema(
        decodeJsonOr(content, null),
        litertBundleRoutingStrictFixture['schema'] as Map,
      );
}

/// Recomputes each routing result using the observations and the locked bundle.
bool validLitertRoutingCaseEvidence(
  String id,
  Map event,
  ValidationProfile profile, {
  required bool web,
  required Map diagnostics,
  int catalogVersion = validationCatalogVersion,
}) {
  if (!litertRoutingPackApplies(
    profile,
    diagnostics,
    web: web,
    catalogVersion: catalogVersion,
  )) {
    return false;
  }
  final plan = litertRoutingTrials(id, profile, catalogVersion: catalogVersion);
  final trials = event['trials'];
  if (plan.isEmpty ||
      event['workspace_disposed'] != true ||
      trials is! List ||
      trials.length != plan.length) {
    return false;
  }
  for (var i = 0; i < plan.length; i++) {
    if (!_trialMatches(trials[i], plan[i])) return false;
    final hash = (trials[i] as Map)['chat_template_sha256'];
    if (hash != (plan[i].template ? plan[i].routedTemplateSha256 : null)) {
      return false;
    }
  }
  return true;
}
