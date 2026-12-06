import 'case_catalog.dart';
import 'manifest.dart';

const _qwen3ModelHash =
    'c5f39b4191926786c3e6668b62af4d6eb15248dfc7a5348252a9b406f33f2108';
const _gemma4ModelHash =
    '181938105e0eefd105961417e8da75903eacda102c4fce9ce90f50b97139a63c';
final _sha256Pattern = RegExp(r'^[0-9a-f]{64}$');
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
    this.routedTemplateSha256,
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
  final String eosToken;

  /// SHA-256 of the chat template the loaded engine reports as selected, or
  /// null when the bundle's own template is selected: then any reported
  /// template digest is accepted but one must exist.
  final String? routedTemplateSha256;
}

/// Trials the locked profile runs for case [id]; empty for any other pair.
List<LiteRtRoutingTrial> litertRoutingTrials(
  String id,
  ValidationProfile profile,
) {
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
    return [
      LiteRtRoutingTrial(
        'declared_over_gemma4_filename',
        fixture['declared_family_alias'] as String,
        prompt: fixture['qwen3_prompt'] as String,
        maxTokens: fixture['max_tokens'] as int,
        template: false,
        thinking: true,
        reasons: true,
        answer: RegExp(fixture['qwen3_answer_pattern'] as String),
        eosToken: fixture['qwen3_eos_token'] as String,
        routedTemplateSha256: fixture['qwen3_template_sha256'] as String,
      ),
    ];
  }
  final answer = RegExp(
    '^${RegExp.escape(fixture['gemma_answer'] as String)}\$',
  );
  return [
    for (final (id, alias, reasons, family) in [
      (
        'declared_gemma4_generic',
        fixture['generic_alias'] as String,
        true,
        'gemma4',
      ),
      (
        'qwen3_filename_retained',
        fixture['filename_alias'] as String,
        false,
        'qwen3',
      ),
    ])
      LiteRtRoutingTrial(
        id,
        alias,
        prompt: fixture['gemma_prompt'] as String,
        maxTokens: fixture['max_tokens'] as int,
        template: false,
        thinking: true,
        reasons: reasons,
        answer: answer,
        eosToken: fixture['${family}_eos_token'] as String,
        routedTemplateSha256: fixture['${family}_template_sha256'] as String?,
      ),
  ];
}

/// The measured routing is specific to these bundle bytes and CPU backend.
bool litertRoutingPackApplies(
  ValidationProfile profile,
  Map diagnostics, {
  required bool web,
}) {
  if (web ||
      diagnostics['reported_gpu_layers'] != 0 ||
      diagnostics['context_size'] != profile.contextSize ||
      diagnostics['backend_name'] != 'LiteRT-LM cpu') {
    return false;
  }
  final focus = profile.focusFeatures.join(',');
  return profile.modelHash == _qwen3ModelHash
      ? profile.model['bytes'] == 613722264 &&
            focus == 'litert_bundle_routing,litert_qwen3_thinking_switch'
      : profile.modelHash == _gemma4ModelHash &&
            profile.model['bytes'] == 2588147712 &&
            focus == 'litert_bundle_routing';
}

bool _trialMatches(Object? value, LiteRtRoutingTrial spec) {
  if (value is! Map ||
      value.length != _trialKeys.length ||
      !_trialKeys.every(value.containsKey) ||
      value['id'] != spec.id ||
      value['alias'] != spec.alias ||
      value['prompt'] != spec.prompt ||
      value['max_tokens'] != spec.maxTokens ||
      value['enable_thinking'] != spec.thinking ||
      value['backend_name'] != 'LiteRT-LM cpu' ||
      value['ready'] != true ||
      value['finish_reason'] != 'stop' ||
      value['routed_eos_token'] != spec.eosToken) {
    return false;
  }
  final routed = value['routed_template_sha256'];
  if (spec.routedTemplateSha256 case final expected?) {
    if (routed != expected) return false;
  } else if (routed is! String || !_sha256Pattern.hasMatch(routed)) {
    return false;
  }
  final content = value['content'];
  final thinking = value['thinking'];
  if (content is! String || thinking is! String) return false;
  return spec.answer.hasMatch(content.trim()) &&
      thinking.trim().isNotEmpty == spec.reasons;
}

/// Recomputes each routing result using the observations and the locked bundle.
bool validLitertRoutingCaseEvidence(
  String id,
  Map event,
  ValidationProfile profile, {
  required bool web,
  required Map diagnostics,
}) {
  if (!litertRoutingPackApplies(profile, diagnostics, web: web)) return false;
  final plan = litertRoutingTrials(id, profile);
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
    if (hash !=
        (plan[i].template
            ? litertQwen3ThinkingSwitchFixture['template_sha256']
            : null)) {
      return false;
    }
  }
  return true;
}
