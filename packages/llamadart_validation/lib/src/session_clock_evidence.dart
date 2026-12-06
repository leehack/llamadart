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

/// Every journal entry of one request records [now], in call order: exactly
/// one budget render, whose prompt shows [date] and not [other] when given,
/// then the one `create` call. A budget after `create` means the request
/// decoded a prompt its context preparation never sized. A second budget is
/// work the turn did not need, such as a render an earlier turn's callback
/// queued for this one. A missing `template_now` is not the wall turn's
/// explicit null.
bool _rendersAt(Object? renders, String? now, {String? date, String? other}) {
  if (renders is! List) return false;
  var budget = 0;
  var generation = 0;
  for (final render in renders) {
    if (render is! Map ||
        !render.containsKey('template_now') ||
        render['template_now'] != now ||
        generation > 0) {
      return false;
    }
    switch (render['kind']) {
      case 'budget':
        final prompt = render['prompt'];
        if (prompt is! String ||
            (date != null && !prompt.contains(date)) ||
            (other != null && prompt.contains(other))) {
          return false;
        }
        budget++;
      case 'generation':
        generation++;
      default:
        return false;
    }
  }
  return budget == 1 && generation == 1;
}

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
  final firstNow = fixture['first_now'] as String;
  final secondNow = fixture['second_now'] as String;
  final wall = record['wall'];
  final candidates = record['wall_candidates'];
  if (wall is! String ||
      candidates is! List ||
      candidates.isEmpty ||
      !candidates.every(_date)) {
    return false;
  }
  final firstAnswer = record['first'];
  final secondAnswer = record['second'];
  return _rendersAt(
        record['first_renders'],
        firstNow,
        date: first,
        other: second,
      ) &&
      _rendersAt(
        record['second_renders'],
        secondNow,
        date: second,
        other: first,
      ) &&
      _rendersAt(record['wall_renders'], null, date: wall.trim()) &&
      firstAnswer is String &&
      secondAnswer is String &&
      firstAnswer.trim() == first &&
      secondAnswer.trim() == second &&
      record['changed_before_listen'] == true &&
      record['changed_before_generation'] == true &&
      record['template_now_after_first'] == secondNow &&
      record['template_now_after_reset'] == secondNow &&
      record['history_after_reset'] == 0 &&
      record['unattributed_calls'] == 0 &&
      candidates.contains(wall.trim());
}
