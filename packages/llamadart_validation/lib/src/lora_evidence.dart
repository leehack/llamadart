import 'case_catalog.dart';
import 'manifest.dart';

const _ggufModelHash =
    'c7aa6863f9a4b3cdf19716e2c95622dcbd3bd06989324bf1ac8e60486ef8e881';
const _adapterHash =
    'd1e0617d7e10de960639d18a4620ec8c6bb56343f45692830d3634a1a3e1fe1a';
const _liteRtModelHash =
    'c5f39b4191926786c3e6668b62af4d6eb15248dfc7a5348252a9b406f33f2108';

/// The measured CPU controls are specific to these model and adapter bytes.
bool loraPackApplies(
  ValidationProfile profile,
  Map diagnostics, {
  required bool web,
}) {
  if (web ||
      !profile.focusFeatures.contains('lora') ||
      profile.backend != 'cpu' ||
      profile.threads != 2 ||
      diagnostics['reported_gpu_layers'] != 0 ||
      diagnostics['context_size'] != profile.contextSize) {
    return false;
  }
  return profile.runtime == 'litert'
      ? profile.modelHash == _liteRtModelHash &&
            profile.model['bytes'] == 613722264 &&
            diagnostics['backend_name'] == 'LiteRT-LM cpu'
      : profile.modelHash == _ggufModelHash &&
            profile.model['bytes'] == 39390272 &&
            profile.loraAdapter?['sha256'] == _adapterHash &&
            profile.loraAdapter?['bytes'] == 16364896 &&
            diagnostics['backend_name'] == 'CPU';
}

/// Checks the artifact preparation recorded in the manifest.
bool validLoraPreparation(Map? lock, Object? preparation) => lock == null
    ? preparation == null
    : preparation is Map &&
          preparation['verified'] == true &&
          preparation['sha256'] == lock['sha256'] &&
          preparation['bytes'] == lock['bytes'];

bool _snapshot(Object? value, {required bool scores}) {
  if (value is! Map ||
      value['text'] is! String ||
      (value['text'] as String).isEmpty) {
    return false;
  }
  if (!scores) return true;
  final top = value['top'];
  if (top is! List || top.length != loraValidationFixture['top_k']) {
    return false;
  }
  final ids = <int>{};
  num previous = 0;
  for (final token in top) {
    if (token is! Map) return false;
    final id = token['id'];
    final score = token['logprob'];
    if (id is! int ||
        id < 0 ||
        !ids.add(id) ||
        score is! num ||
        !score.isFinite ||
        score > previous ||
        token['token'] is! String) {
      return false;
    }
    previous = score;
  }
  return true;
}

bool _same(Object? left, Object? right) =>
    canonicalJson(left) == canonicalJson(right);

bool _typedRefusal(Object? value, String type, {required bool ready}) =>
    value is Map && value['error_type'] == type && value['ready'] == ready;

/// Recomputes each LoRA result using the observations and the locked runtime.
bool validLoraCaseEvidence(
  String id,
  Map event,
  ValidationProfile profile, {
  required bool web,
  required Map diagnostics,
}) {
  if (!loraPackApplies(profile, diagnostics, web: web)) return false;
  final liteRt = profile.runtime == 'litert';
  final scores = id != 'L03.guards';
  final baseline = event['baseline'];
  if ((liteRt && scores) || !_snapshot(baseline, scores: scores)) return false;
  final baselineText = (baseline as Map)['text'];
  switch (id) {
    case 'L01.apply_and_scale':
      final adapted = event['scale_one'];
      return _snapshot(adapted, scores: true) &&
          (adapted as Map)['text'] != baselineText &&
          !_same(adapted['top'], baseline['top']) &&
          _same(event['scale_zero'], baseline) &&
          _same(event['repeat_scale_one'], adapted);
    case 'L02.remove_and_clear':
      final cycles = event['cycles'];
      const operations = ['removeLoraSource', 'removeLora', 'clearLoras'];
      if (cycles is! List || cycles.length != operations.length) return false;
      for (var i = 0; i < operations.length; i++) {
        final row = cycles[i];
        if (row is! Map ||
            row['operation'] != operations[i] ||
            !_snapshot(row['adapted'], scores: true) ||
            (row['adapted'] as Map)['text'] == baselineText ||
            !_same(row['recovery'], baseline)) {
          return false;
        }
      }
      return true;
    case 'L03.guards':
      final runtimeType = liteRt
          ? 'LlamaUnsupportedException'
          : 'LlamaModelException';
      for (final key in ['missing', 'corrupt']) {
        final trial = event[key];
        if (trial is! Map ||
            !_typedRefusal(trial['refusal'], runtimeType, ready: true) ||
            !_same(trial['recovery'], baseline)) {
          return false;
        }
      }
      if (!liteRt) return event['load_time'] == null;
      final loadTime = event['load_time'];
      return baselineText == loraValidationFixture['litert_answer'] &&
          loadTime is Map &&
          _typedRefusal(
            loadTime['refusal'],
            'LlamaUnsupportedException',
            ready: false,
          ) &&
          loadTime['ready_after_reload'] == true &&
          _same(loadTime['recovery'], baseline);
  }
  return false;
}
