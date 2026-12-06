import 'manifest.dart';

const _speculativeModel =
    '61b50d457809a5194818fd22e6724b456cd7bb9a6264c52c8110684c53f3704a';
const _litertRefusalModel =
    'c5f39b4191926786c3e6668b62af4d6eb15248dfc7a5348252a9b406f33f2108';

/// Independent backend oracle: only the sealed LiteRT-LM CPU Qwen3-0.6B bundle,
/// which has no drafter, is expected to report no strategy and refuse
/// llama.cpp strategies; only the sealed native CPU Stories15M profile is
/// expected to draft. Provider capability is never an input.
bool? expectedSpeculativeCapability(
  ValidationProfile profile, {
  required bool web,
  required Map diagnostics,
}) {
  if (web) return null;
  if (profile.runtime == 'litert') {
    return profile.backend == 'cpu' &&
            profile.model['sha256'] == _litertRefusalModel &&
            profile.model['bytes'] == 613722264 &&
            profile.contextSize == 1024 &&
            profile.focusFeatures.contains('speculative_decoding') &&
            diagnostics['backend_name'] == 'LiteRT-LM cpu' &&
            diagnostics['context_size'] == 1024 &&
            diagnostics['reported_gpu_layers'] == 0
        ? false
        : null;
  }
  if (profile.runtime != 'gguf' ||
      profile.backend != 'cpu' ||
      profile.model['sha256'] != _speculativeModel ||
      profile.model['bytes'] != 98357920 ||
      profile.contextSize != 256 ||
      profile.threads != 2 ||
      !profile.focusFeatures.contains('speculative_decoding') ||
      diagnostics['backend_name'] != 'CPU' ||
      diagnostics['context_size'] != 256 ||
      diagnostics['reported_gpu_layers'] != 0) {
    return null;
  }
  return true;
}

bool _content(Object? run) =>
    run is Map &&
    run['error_type'] == null &&
    run['content'] is String &&
    (run['content'] as String).isNotEmpty;

int? _counter(Object? run, String key) {
  final perf = run is Map ? run['perf'] : null;
  final value = perf is Map ? perf[key] : null;
  return value is int ? value : null;
}

/// A speculative run that matches the greedy [baseline] and drafted and
/// accepted tokens, while the baseline itself drafted nothing.
bool _drafted(Object? baseline, Object? speculative) {
  if (!_content(baseline) || !_content(speculative)) return false;
  final baselineDrafts = _counter(baseline, 'speculative_draft_tokens') ?? 0;
  final drafted = _counter(speculative, 'speculative_draft_tokens');
  final accepted = _counter(speculative, 'speculative_accepted_draft_tokens');
  return (baseline as Map)['content'] == (speculative as Map)['content'] &&
      baselineDrafts == 0 &&
      drafted != null &&
      accepted != null &&
      drafted > 0 &&
      accepted > 0 &&
      accepted <= drafted;
}

bool _rejected(Object? run, String type) =>
    run is Map &&
    run['content'] == null &&
    run['error_type'] == type &&
    run['llama_exception'] == true;

/// Reconstructs the speculative-decoding proof from raw observations. This
/// detects inconsistent journals; it is not attestation of a producer or
/// native binary.
bool validSpeculativeCaseEvidence(
  String id,
  Map<String, dynamic> record,
  ValidationProfile profile, {
  required bool web,
  required Map diagnostics,
}) {
  if (record['web'] != web ||
      canonicalJson(record['diagnostics']) != canonicalJson(diagnostics)) {
    return false;
  }
  final expected = expectedSpeculativeCapability(
    profile,
    web: web,
    diagnostics: diagnostics,
  );
  if (expected == null) return false;
  final strategies = record['strategies'];
  if (strategies is! List) return false;
  if (!expected) {
    final rejection = record['ngram_rejection'];
    return id == 'F01.capability' &&
        strategies.isEmpty &&
        _rejected(rejection, 'LlamaUnsupportedException') &&
        (rejection as Map)['unsupported'] == true &&
        _content(record['recovery']);
  }
  if (!strategies.contains('ngramSimple') ||
      !strategies.contains('draftSimple')) {
    return false;
  }
  return switch (id) {
    'F01.capability' => true,
    'F02.ngram' => _drafted(record['baseline'], record['ngram']),
    'F03.draft_model' => _drafted(record['baseline'], record['draft']),
    'F04.guards' =>
      _content(record['baseline']) &&
          _rejected(record['mtp_without_load'], 'LlamaUnsupportedException') &&
          _rejected(record['missing_draft_model'], 'LlamaModelException') &&
          _content(record['recovery']) &&
          (record['recovery'] as Map)['content'] ==
              (record['baseline'] as Map)['content'],
    _ => false,
  };
}
