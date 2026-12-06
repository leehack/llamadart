import 'manifest.dart';

const _clockModel =
    '57d1997790d1744fba5b40a7317df71ea5e2acee28c47e78f0cce39c0703f8cf';

/// Independent oracle: only the sealed native CPU Qwen3.5 0.8B profile, whose
/// load locks the clock template, is qualified for the template-clock pack.
bool expectedSessionClockProfile(
  ValidationProfile profile, {
  required bool web,
  required Map diagnostics,
}) =>
    !web &&
    profile.runtime == 'gguf' &&
    profile.backend == 'cpu' &&
    profile.model['sha256'] == _clockModel &&
    profile.model['bytes'] == 563036064 &&
    profile.contextSize == 1024 &&
    profile.threads == 4 &&
    profile.focusFeatures.contains('session_clock') &&
    diagnostics['backend_name'] == 'CPU' &&
    diagnostics['context_size'] == 1024 &&
    diagnostics['reported_gpu_layers'] == 0;

bool _date(Object? value) =>
    value is String && RegExp(r'^\d{4}-\d{2}-\d{2}$').hasMatch(value);

/// Reconstructs the template-clock proof from raw observations. This detects
/// inconsistent journals; it is not attestation of a producer or native binary.
bool validSessionClockCaseEvidence(
  String id,
  Map<String, dynamic> record,
  ValidationProfile profile, {
  required bool web,
  required Map diagnostics,
}) {
  if (id != 'K01.template_clock' ||
      record['web'] != web ||
      canonicalJson(record['diagnostics']) != canonicalJson(diagnostics) ||
      !expectedSessionClockProfile(
        profile,
        web: web,
        diagnostics: diagnostics,
      )) {
    return false;
  }
  final fixture = profile.fixtures['session_clock'] as Map;
  final first = fixture['first_expected'] as String;
  final second = fixture['second_expected'] as String;
  final secondNow = fixture['second_now'] as String;
  final renderedFirst = record['rendered_first'];
  final renderedSecond = record['rendered_second'];
  final wall = record['wall'];
  final candidates = record['wall_candidates'];
  if (renderedFirst is! String ||
      renderedSecond is! String ||
      wall is! String ||
      candidates is! List ||
      candidates.isEmpty ||
      !candidates.every(_date)) {
    return false;
  }
  final firstAnswer = record['first'];
  final secondAnswer = record['second'];
  return renderedFirst.contains(first) &&
      !renderedFirst.contains(second) &&
      renderedSecond.contains(second) &&
      !renderedSecond.contains(first) &&
      firstAnswer is String &&
      secondAnswer is String &&
      firstAnswer.trim() == first &&
      secondAnswer.trim() == second &&
      firstAnswer.trim() != secondAnswer.trim() &&
      record['changed_during_first'] == true &&
      record['template_now_after_first'] == secondNow &&
      record['template_now_after_reset'] == secondNow &&
      record['history_after_reset'] == 0 &&
      candidates.contains(wall.trim());
}
