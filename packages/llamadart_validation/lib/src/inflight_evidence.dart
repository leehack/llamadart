/// Evidence predicates shared by execution and catalog-6 journal import.
/// Timer delivery alone never proves that native decoding was interrupted.
bool cancellationObserved(
  Map evidence, {
  bool allowAbort = false,
  bool useWebUsage = false,
}) {
  final control = evidence['uncancelled_control'];
  if (control is! Map) return false;
  final content = evidence['content'];
  final fullContent = control['content'];
  if (content is! String ||
      fullContent is! String ||
      !fullContent.startsWith(content)) {
    return false;
  }
  if (useWebUsage) {
    final full = _webCompletionTokens(control);
    final cancelled = _webCompletionTokens(evidence);
    return full != null &&
        cancelled != null &&
        evidence['prompt'] is String &&
        evidence['prompt'] == control['prompt'] &&
        evidence['max_tokens'] == control['max_tokens'] &&
        cancelled < full;
  }
  final controlMetrics = control['metrics'];
  final metrics = evidence['metrics'];
  final full = controlMetrics is Map
      ? controlMetrics['native_decode_tokens']
      : null;
  final cancelled = metrics is Map ? metrics['native_decode_tokens'] : null;
  final nativeInterruption =
      full is num &&
      full.isFinite &&
      cancelled is num &&
      cancelled.isFinite &&
      cancelled > 0 &&
      cancelled < full;
  // EOF-gated output may be empty after real decoding. Zero decoded tokens,
  // a cancelled timer or a shortened wall duration cannot qualify that case.
  return nativeInterruption ||
      allowAbort &&
          content.isNotEmpty &&
          evidence['cancel_abort_observed'] == true;
}

bool _cleanEnd(Object? value, {bool requireText = false}) =>
    value is Map &&
    value['error_type'] == null &&
    value['stream_completed'] == true &&
    value['completion_order_valid'] == true &&
    value['content'] is String &&
    (!requireText || (value['content'] as String).trim().isNotEmpty) &&
    value['tool_call_deltas'] is List &&
    (value['tool_call_deltas'] as List).isEmpty;

/// The second request must be issued and settle before the first stream ends.
bool overlapWindowObserved(Map evidence) {
  final timeline = evidence['timeline_ms'];
  if (timeline is! Map) return false;
  final issued = timeline['second_issued'];
  final ended = timeline['second_ended'];
  final firstEnded = timeline['first_ended'];
  return evidence['second_issued'] == true &&
      evidence['first_ended_before_second_issued'] == false &&
      evidence['first_cancelled_before_second_issued'] == false &&
      issued is num &&
      issued.isFinite &&
      issued >= 0 &&
      ended is num &&
      ended.isFinite &&
      ended >= issued &&
      firstEnded is num &&
      firstEnded.isFinite &&
      ended <= firstEnded;
}

/// Rejects unsupported success claims without reinterpreting older catalogs.
bool validInflightEvidence(
  String id,
  Map evidence, {
  required num deadlineMs,
  bool allowAbort = false,
  bool useWebUsage = false,
}) {
  final recovery = evidence['recovery'];
  if (!_cleanEnd(recovery, requireText: true) ||
      (recovery as Map)['cancel_requested'] != false) {
    return false;
  }
  if (id == 'C08.cancel') {
    final duration = evidence['cancel_to_done_ms'];
    return evidence['cancel_requested'] == true &&
        cancellationObserved(
          evidence,
          allowAbort: allowAbort,
          useWebUsage: useWebUsage,
        ) &&
        _cleanEnd(evidence['uncancelled_control'], requireText: true) &&
        (evidence['uncancelled_control'] as Map)['cancel_requested'] == false &&
        (_cleanEnd(evidence) ||
            allowAbort && evidence['cancel_abort_observed'] == true) &&
        duration is num &&
        duration.isFinite &&
        duration >= 0 &&
        duration <= deadlineMs;
  }
  if (id == 'C08.overlap') {
    final second = evidence['second'];
    final deltas = evidence['first_deltas_after_second_ended'];
    return overlapWindowObserved(evidence) &&
        second is Map &&
        second['state_exception'] == true &&
        second['error_type'] == 'LlamaStateException' &&
        second['content'] == '' &&
        second['stream_completed'] == false &&
        deltas is int &&
        deltas >= 1 &&
        _cleanEnd(evidence['first']);
  }
  return false;
}

const webUsageTokenSource = 'public usage.completionTokens';

/// Collects a count only when the stream ends with consistent public usage.
class WebCompletionUsage {
  int? _last;
  int? _seen;
  bool _conflict = false;

  void add(int? count) {
    _last = count;
    if (count == null) return;
    _conflict |= _seen != null && _seen != count;
    _seen = count;
  }

  int? get count => _conflict ? null : _last;
}

int? _webCompletionTokens(Map evidence) {
  final metrics = evidence['metrics'];
  final max = evidence['max_tokens'];
  if (metrics is! Map ||
      metrics['public_usage_token_source'] != webUsageTokenSource) {
    return null;
  }
  final count = metrics['public_usage_completion_tokens'];
  return count is int && max is int && count > 0 && count <= max ? count : null;
}

bool validWebTokenLimit(
  Map evidence, {
  required int maxTokens,
  required bool raw,
}) =>
    evidence['max_tokens'] == maxTokens &&
    _webCompletionTokens(evidence) == maxTokens &&
    _cleanEnd(evidence, requireText: true) &&
    evidence['cancel_requested'] == false &&
    _sameFinish(evidence['finish_reasons'], raw ? const [] : const ['length']);

bool validWebGenerationQueue(
  Map evidence, {
  required bool restart,
  required String firstPrompt,
  required String secondPrompt,
}) {
  final first = evidence['first'];
  final second = evidence['second'];
  final timeline = evidence['timeline_ms'];
  if (first is! Map || second is! Map || timeline is! Map) return false;
  final secondTimeline = second['timeline_ms'];
  final firstTimeline = first['timeline_ms'];
  if (secondTimeline is! Map || firstTimeline is! Map) return false;
  final issued = _timestamp(timeline['second_issued']);
  final firstDelta = _timestamp(firstTimeline['first_delta']);
  final firstEnded = _timestamp(timeline['first_ended']);
  final secondDelta = _timestamp(secondTimeline['first_delta']);
  final secondEnded = _timestamp(timeline['second_ended']);
  if (issued == null ||
      firstDelta == null ||
      firstEnded == null ||
      secondDelta == null ||
      secondEnded == null ||
      firstDelta > issued ||
      issued >= firstEnded ||
      firstEnded > secondDelta ||
      secondDelta > secondEnded ||
      evidence['second_issued'] != true ||
      evidence['first_ended_before_second_issued'] != false ||
      evidence['cancel_first'] != restart ||
      evidence['first_deltas_after_second_ended'] != 0 ||
      first['prompt'] != firstPrompt ||
      second['prompt'] != secondPrompt ||
      !_cleanEnd(first, requireText: true) ||
      !_cleanEnd(second, requireText: true) ||
      first['cancel_requested'] != restart ||
      second['cancel_requested'] != false) {
    return false;
  }
  if (restart) {
    final cancelled = _timestamp(timeline['first_cancel']);
    return cancelled != null &&
        firstDelta <= cancelled &&
        cancelled <= issued &&
        evidence['first_cancelled_before_second_issued'] == true;
  }
  return timeline['first_cancel'] == null &&
      evidence['first_cancelled_before_second_issued'] == false &&
      firstPrompt != secondPrompt &&
      first['content'] != second['content'] &&
      _matchesSolo(first, evidence['uncancelled_control']) &&
      _matchesSolo(second, evidence['second_control']);
}

num? _timestamp(Object? value) =>
    value is num && value.isFinite && value >= 0 ? value : null;

bool _matchesSolo(Map output, Object? control) =>
    control is Map &&
    _cleanEnd(control, requireText: true) &&
    control['cancel_requested'] == false &&
    output['prompt'] == control['prompt'] &&
    output['max_tokens'] == control['max_tokens'] &&
    output['content'] == control['content'] &&
    output['thinking'] == control['thinking'] &&
    _sameFinish(output['finish_reasons'], control['finish_reasons']);

bool _sameFinish(Object? actual, Object? expected) =>
    actual is List &&
    expected is List &&
    actual.length == expected.length &&
    (actual.isEmpty || actual.length == 1 && actual.single == expected.single);
