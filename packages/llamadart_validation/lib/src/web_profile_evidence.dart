import 'package:llamadart/llamadart.dart';

import 'manifest.dart';

/// The refusal LiteRT-LM Web gives a `ToolChoice.required` request.
const liteRtWebRequiredToolRefusal =
    'LiteRT-LM Web @litert-lm/core@0.21.0 exposes neither '
    'ToolChoice.required enforcement nor a parallel tool-call switch.';

final _liteRtWebRequiredToolRefusalPattern = RegExp(
  r'LiteRT-LM Web @litert-lm/core@0\.(?:20\.[01]|21\.0) exposes neither '
  r'ToolChoice\.required enforcement nor a parallel tool-call switch\.',
);

/// The public capability report each catalog 28 Web pack profile's engine
/// must give after a load.
Map<String, Object?> webPackCapabilities(ValidationProfile profile) =>
    profile.isLiteRtWeb
    ? {
        'runtime': 'liteRtLm',
        'backend_name':
            'LiteRT-LM web ${profile.backend == 'web_gpu' ? 'gpu' : 'cpu'}',
        'supports_multi_turn_chat': true,
        'supports_tool_calling': true,
        'supports_vision': false,
        'tool_result_media': <String>[],
      }
    : {
        'runtime': 'llamaCpp',
        'backend_name': 'WebGPU, CPU',
        'supports_multi_turn_chat': true,
        'supports_tool_calling': true,
        'supports_vision': true,
        'tool_result_media': ['image'],
      };

/// Load diagnostics that identify the route each Web pack profile's engine
/// took: the backend and the metadata the loaded runtime reports.
Map<String, Object?> webPackDiagnostics(ValidationProfile profile) =>
    profile.isLiteRtWeb
    ? {
        'backend_name':
            'LiteRT-LM web ${profile.backend == 'web_gpu' ? 'gpu' : 'cpu'}',
        'context_size': profile.contextSize,
        'llamadart.backend': 'LiteRT-LM web',
        'litert_lm.backend': profile.backend == 'web_gpu' ? 'gpu' : 'cpu',
        'llamadart.litert_lm_web.chat_scope':
            'system-user-assistant-text-and-tools',
        'llamadart.litert_lm_web.structured_chat': 'true',
        'litert_lm.model_url': profile.model['url'],
        'general.name': profile.filename,
      }
    : {
        'backend_name': 'WebGPU, CPU',
        'context_size': profile.contextSize,
        'general.architecture': 'qwen3vl',
        'llamadart.webgpu.backends': 'WebGPU,CPU',
        'llamadart.webgpu.n_gpu_layers': '${ModelParams.maxGpuLayers}',
        'llamadart.webgpu.model_bytes': '${profile.model['bytes']}',
        'llamadart.webgpu.mmproj_loaded': '1',
        'llamadart.webgpu.supports_vision': '1',
      };

/// Whether a PASS [record] of Web pack [profile] case [id] is supported by
/// what the browser engine recorded. Cases without a Web-specific contract
/// keep the runner's own checks.
bool validWebPackCaseEvidence(
  String id,
  Map<String, dynamic> record,
  ValidationProfile profile, {
  required bool web,
}) {
  if (!web || !profile.isWebPackProfile) return false;
  if (record['diagnostics'] != null || record['capabilities'] != null) {
    if (!_validLoad(record, profile)) return false;
  }
  return switch (id) {
    'C01.load' || 'C09.reload' || 'C12.recovery' => _validLoad(record, profile),
    'C06.history' => _validHistory(record, profile),
    'C07.tools' => _validTools(record, profile),
    'C07.tools.auto_text' => _validAutoText(record, profile),
    _ => true,
  };
}

bool _validLoad(Map<String, dynamic> record, ValidationProfile profile) {
  final diagnostics = record['diagnostics'];
  final capabilities = record['capabilities'];
  if (diagnostics is! Map || capabilities is! Map) return false;
  final metadata = diagnostics['model_metadata'];
  if (metadata is! Map) return false;
  for (final MapEntry(:key, :value) in webPackDiagnostics(profile).entries) {
    final actual = diagnostics.containsKey(key)
        ? diagnostics[key]
        : metadata[key];
    if (actual != value) return false;
  }
  return canonicalJson(capabilities) ==
      canonicalJson(webPackCapabilities(profile));
}

bool _completedText(Object? output, ValidationProfile profile) =>
    output is Map &&
    output['stream_completed'] == true &&
    output['completion_order_valid'] == true &&
    output['enable_thinking'] == profile.enableThinking &&
    output['tool_call_deltas'] is List &&
    (output['tool_call_deltas'] as List).isEmpty &&
    canonicalJson(output['finish_reasons']) == canonicalJson(['stop']);

bool _validHistory(Map<String, dynamic> record, ValidationProfile profile) {
  final fixture = profile.fixtures['history'] as Map;
  return _completedText(record, profile) &&
      canonicalJson(record['messages']) ==
          canonicalJson([
            {'role': 'system', 'content': fixture['system']},
            {'role': 'user', 'content': fixture['user']},
            {'role': 'assistant', 'content': fixture['assistant']},
            {'role': 'user', 'content': fixture['prompt']},
          ]) &&
      '${record['content']}'.trim().toLowerCase() ==
          '${fixture['expected']}'.toLowerCase();
}

bool _validAutoText(Map<String, dynamic> record, ValidationProfile profile) =>
    _completedText(record, profile) &&
    record['prompt'] == profile.fixtureText('hello', 'prompt') &&
    record['tool_choice'] == 'auto' &&
    canonicalJson(record['tools']) ==
        canonicalJson([(profile.fixtures['tools'] as Map)['tool']]) &&
    RegExp(
      profile.fixtureText('hello', 'regex'),
      caseSensitive: false,
    ).hasMatch('${record['content']}');

bool _validTools(Map<String, dynamic> record, ValidationProfile profile) {
  final fixture = profile.fixtures['tools'] as Map;
  final tools = canonicalJson([fixture['tool']]);
  final trials = record['trials'];
  if (trials is! List ||
      trials.length != 3 ||
      record['required_documented_web_rejection'] != true) {
    return false;
  }
  final [auto, required, none] = trials;
  if (auto is! Map ||
      auto['tool_choice'] != 'auto' ||
      auto['prompt'] != fixture['prompt'] ||
      canonicalJson(auto['tools']) != tools ||
      auto['enable_thinking'] != profile.enableThinking ||
      auto['stream_completed'] != true ||
      auto['completion_order_valid'] != true ||
      canonicalJson(auto['finish_reasons']) != canonicalJson(['tool_calls']) ||
      auto['reconstructed_name'] != 'get_weather' ||
      canonicalJson(auto['reconstructed_arguments']) !=
          canonicalJson(fixture['expected_arguments'])) {
    return false;
  }
  final followup = auto['tool_result_followup'];
  final response = fixture['response'] as Map;
  if (!_completedText(followup, profile) ||
      (followup as Map)['tool_choice'] != 'none' ||
      '${followup['content']}'.trim() != '${response['temperature_celsius']}') {
    return false;
  }
  final messages = followup['messages'];
  if (messages is! List ||
      messages.length != 4 ||
      (messages[2] as Map?)?['role'] != 'tool' ||
      canonicalJson((messages[2] as Map)['content']) !=
          canonicalJson(response)) {
    return false;
  }
  if (required is! Map ||
      required['tool_choice'] != 'required' ||
      required['documented_web_rejection'] != true ||
      required['message'] is! String ||
      !_liteRtWebRequiredToolRefusalPattern.hasMatch(
        required['message'] as String,
      )) {
    return false;
  }
  if (none is! Map ||
      none['tool_choice'] != 'none' ||
      canonicalJson(none['tools']) != tools ||
      none['enable_thinking'] != profile.enableThinking ||
      none['stream_completed'] != true ||
      none['completion_order_valid'] != true ||
      none['tool_call_deltas'] is! List ||
      (none['tool_call_deltas'] as List).isNotEmpty ||
      '${none['content']}'.trim().isEmpty) {
    return false;
  }
  final recovery = record['recovery'];
  return _completedText(recovery, profile) &&
      (recovery as Map)['tools'] == null &&
      RegExp(
        profile.fixtureText('hello', 'regex'),
        caseSensitive: false,
      ).hasMatch('${recovery['content']}');
}
