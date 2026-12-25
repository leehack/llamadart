import 'dart:math' as math;

import 'manifest.dart';

/// Evidence predicates shared by execution and catalog-6 journal import.
/// Timer delivery alone never proves that native decoding was interrupted.
bool cancellationObserved(Map evidence, {bool allowAbort = false}) {
  final control = evidence['uncancelled_control'];
  if (control is! Map) return false;
  final content = evidence['content'];
  final fullContent = control['content'];
  if (content is! String ||
      fullContent is! String ||
      !fullContent.startsWith(content)) {
    return false;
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
}) {
  final recovery = evidence['recovery'];
  if (!_cleanEnd(recovery, requireText: true) ||
      (recovery as Map)['cancel_requested'] != false) {
    return false;
  }
  if (id == 'C08.cancel') {
    final duration = evidence['cancel_to_done_ms'];
    return evidence['cancel_requested'] == true &&
        cancellationObserved(evidence, allowAbort: allowAbort) &&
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
const visibleOutputTokenSource =
    'retokenized visible output; not stream chunks';
const nativeTimingSource = 'getPerformanceContext per-request counters';

const webGgufGenerationCases = {
  'C08.cancel',
  'C08.cancel.restart',
  'C08.overlap',
  'C10.limit',
};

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

/// Removes at most one incomplete final character emitted at cancellation.
String webCancelledVisibleText(String text) {
  if (text.isEmpty) return text;
  final last = text.codeUnitAt(text.length - 1);
  return last == 0xfffd || last >= 0xd800 && last <= 0xdbff
      ? text.substring(0, text.length - 1)
      : text;
}

/// The early-cancel probe must save a quarter of the control and at least two tokens.
int webCancellationMaximum(int controlCount) =>
    controlCount - math.max(2, (controlCount + 3) ~/ 4);

String? _usageProblem(
  Map evidence,
  String label, {
  int maxEstimateShortfall = 1,
}) {
  final metrics = evidence['metrics'];
  final limit = evidence['max_tokens'];
  if (metrics is! Map ||
      metrics['public_usage_token_source'] != webUsageTokenSource) {
    return '$label lacks the public completion-token source';
  }
  final count = metrics['public_usage_completion_tokens'];
  if (count is! int || count <= 0) {
    return '$label lacks a positive public completion-token count';
  }
  if (limit is! int || limit <= 0) {
    return '$label lacks a positive token budget';
  }
  if (count > limit) return '$label used $count tokens. Its budget was $limit';
  final estimate = metrics['estimated_output_tokens'];
  if (estimate is! int ||
      estimate <= 0 ||
      metrics['token_count_source'] != visibleOutputTokenSource) {
    return '$label lacks a retokenized estimate of the visible reply';
  }
  if (count - estimate > maxEstimateShortfall || estimate - count > 1) {
    return '$label used $count public completion tokens but its visible estimate was $estimate';
  }
  final native = metrics['native_decode_tokens'];
  if (native != null) {
    if (native is! int ||
        metrics['native_timing_source'] != nativeTimingSource ||
        metrics['missing_native_metrics_reason'] != null) {
      return '$label has a native count without native performance evidence';
    }
    if (native != count) {
      return '$label used $count public completion tokens but its native count was $native';
    }
  }
  return null;
}

int _usageCount(Map evidence) =>
    (evidence['metrics'] as Map)['public_usage_completion_tokens'] as int;

/// Grades the versioned browser controls identically during execution and import.
String? webGgufCaseProblem(
  String id,
  Map evidence, {
  required ValidationProfile profile,
  required Map? hello,
}) {
  final raw = !profile.isChat;
  final shortPrompt = profile.fixtureText(raw ? 'raw' : 'hello', 'prompt');
  if (hello == null || hello['status'] != 'PASS') {
    return 'No passing C04.hello baseline was recorded before cancellation';
  }
  if (hello['prompt'] != shortPrompt ||
      hello['max_tokens'] != profile.maxTokens ||
      hello['content'] is! String ||
      !RegExp(
        profile.fixtureText('hello', 'regex'),
        caseSensitive: false,
      ).hasMatch((hello['content'] as String).trim())) {
    return 'C04.hello baseline does not match the locked hello check';
  }
  final helloProblem = _replyProblem(hello, 'C04.hello baseline');
  if (helloProblem != null) return helloProblem;
  final cancelPrompt = profile.fixtureText('cancel', 'chat_prompt');
  final cancel = profile.fixtures['cancel'] as Map;
  final longLimit = cancel['max_tokens'] as int;
  final deadline = cancel['deadline_ms'] as num;
  switch (id) {
    case 'C08.cancel.early':
      return _matchingReplyProblem(
        evidence['uncancelled_control'],
        hello,
        'Early-cancel recovery reply',
        'C04.hello',
      );
    case 'C10.limit':
      final limit = (profile.fixtures['limit'] as Map)['max_tokens'] as int;
      if (evidence['prompt'] != shortPrompt) {
        return 'Limit request does not match the locked hello prompt';
      }
      final problem = _limitProblem(
        evidence,
        'Limit reply',
        limit: limit,
        raw: raw,
      );
      if (problem != null) return problem;
      final estimate =
          (evidence['metrics'] as Map)['estimated_output_tokens'] as int;
      if (estimate > limit) {
        return 'Limit reply retokenized to $estimate tokens. The budget was $limit';
      }
      final text = evidence['content'] as String;
      final full = hello['content'] as String;
      if (!full.startsWith(text) ||
          text == full && _usageCount(hello) > limit) {
        return 'Limit reply does not match the expected prefix of C04.hello';
      }
      return null;
    case 'C08.cancel':
      return _cancelProblem(
            evidence,
            evidence['uncancelled_control'],
            prompt: raw ? shortPrompt : cancelPrompt,
            limit: longLimit,
            deadline: deadline,
            raw: raw,
          ) ??
          _matchingReplyProblem(
            evidence['recovery'],
            hello,
            'Recovery reply',
            'C04.hello',
          );
    case 'C08.cancel.restart':
    case 'C08.overlap':
      return _queueProblem(
        evidence,
        hello,
        restart: id == 'C08.cancel.restart',
        firstPrompt: cancelPrompt,
        longLimit: longLimit,
        deadline: deadline,
        raw: raw,
      );
  }
  return 'Unknown WebGPU generation check';
}

String? _replyProblem(
  Map evidence,
  String label, {
  int maxEstimateShortfall = 1,
}) {
  if (!_cleanEnd(evidence, requireText: true)) {
    return '$label did not complete with ordered visible text';
  }
  if (evidence['cancel_requested'] != false ||
      evidence['cancel_abort_observed'] != false) {
    return '$label was cancelled or aborted';
  }
  if (evidence['thinking'] != '') {
    return '$label contains unexpected thinking text';
  }
  return _usageProblem(
    evidence,
    label,
    maxEstimateShortfall: maxEstimateShortfall,
  );
}

String? _limitProblem(
  Map evidence,
  String label, {
  required int limit,
  required bool raw,
  bool control = false,
}) {
  if (evidence['max_tokens'] != limit) {
    return '$label does not have its locked $limit-token budget';
  }
  final problem = _replyProblem(
    evidence,
    label,
    maxEstimateShortfall: control ? 2 : 1,
  );
  if (problem != null) return problem;
  final count = _usageCount(evidence);
  if (count != limit) {
    return '$label ended at $count tokens before its $limit-token budget';
  }
  if (!_sameFinish(
    evidence['finish_reasons'],
    raw ? const [] : const ['length'],
  )) {
    return '$label used $count tokens without the expected budget finish';
  }
  return null;
}

String? _cancelProblem(
  Map cancelled,
  Object? control, {
  required String prompt,
  required int limit,
  required num deadline,
  required bool raw,
}) {
  if (control is! Map || control['prompt'] != prompt) {
    return 'Uncancelled control is missing or uses the wrong prompt';
  }
  final controlProblem = _limitProblem(
    control,
    'Uncancelled control',
    limit: limit,
    raw: raw,
    control: true,
  );
  if (controlProblem != null) return controlProblem;
  if (cancelled['prompt'] != prompt || cancelled['max_tokens'] != limit) {
    return 'Cancelled request does not match the control prompt and $limit-token budget';
  }
  if (cancelled['cancel_requested'] != true ||
      cancelled['cancel_abort_observed'] != false ||
      !_cleanEnd(cancelled)) {
    return 'Cancelled reply lacks an observed cancel and a clean, ordered end';
  }
  if (cancelled['thinking'] != '') {
    return 'Cancelled reply contains unexpected thinking text';
  }
  if (!_sameFinish(
    cancelled['finish_reasons'],
    raw ? const [] : const ['stop'],
  )) {
    return 'Cancelled reply lacks the expected cancellation finish';
  }
  final duration = _timestamp(cancelled['cancel_to_done_ms']);
  if (duration == null) return 'Cancelled reply lacks cancellation latency';
  if (duration > deadline) {
    return 'Cancelled reply took $duration ms to stop; at most $deadline ms allowed';
  }
  final original = cancelled['content'] as String;
  final short = webCancelledVisibleText(original);
  final full = control['content'] as String;
  if (short.trim().isEmpty ||
      full.length <= short.length ||
      !full.startsWith(short)) {
    return 'Cancelled reply is not a non-empty strict prefix of the control reply';
  }
  final next = full.codeUnitAt(short.length);
  final multibyte = next >= 0x80;
  final removedTail = short.length != original.length;
  if (removedTail &&
      original.codeUnitAt(short.length) != 0xfffd &&
      original.codeUnitAt(short.length) != next) {
    return 'Cancelled reply has an incomplete character that does not match the control';
  }
  final usageProblem = _usageProblem(
    cancelled,
    'Cancelled reply',
    maxEstimateShortfall: removedTail || multibyte ? 2 : 1,
  );
  if (usageProblem != null) return usageProblem;
  final count = _usageCount(cancelled);
  final maximum = webCancellationMaximum(limit);
  return count <= maximum
      ? null
      : 'Cancelled reply used $count of $limit tokens. At most $maximum allowed';
}

String? _queueProblem(
  Map evidence,
  Map hello, {
  required bool restart,
  required String firstPrompt,
  required int longLimit,
  required num deadline,
  required bool raw,
}) {
  final first = evidence['first'];
  final second = evidence['second'];
  final timeline = evidence['timeline_ms'];
  if (first is! Map || second is! Map || timeline is! Map) {
    return 'Queued generation lacks one of its two replies or the queue timeline';
  }
  final secondTimeline = second['timeline_ms'];
  final firstTimeline = first['timeline_ms'];
  if (secondTimeline is! Map || firstTimeline is! Map) {
    return 'Queued replies lack stream timing';
  }
  final issued = _timestamp(timeline['second_issued']);
  final firstDelta = _timestamp(firstTimeline['first_delta']);
  final firstEnded = _timestamp(timeline['first_ended']);
  final secondDelta = _timestamp(secondTimeline['first_delta']);
  final secondEnded = _timestamp(timeline['second_ended']);
  if (issued == null ||
      firstDelta == null ||
      firstEnded == null ||
      secondDelta == null ||
      secondEnded == null) {
    return 'Queue timeline lacks dispatch, first-delta or end times';
  }
  if (firstDelta > issued ||
      issued >= firstEnded ||
      evidence['second_issued'] != true ||
      evidence['first_ended_before_second_issued'] != false) {
    return 'Second request was issued at $issued ms. The first stream ran from $firstDelta to $firstEnded ms';
  }
  if (firstEnded > secondDelta ||
      secondDelta > secondEnded ||
      evidence['first_deltas_after_second_ended'] != 0) {
    return 'Queued streams did not finish in order: first end $firstEnded ms, second first delta $secondDelta ms, second end $secondEnded ms';
  }
  if (evidence['cancel_first'] != restart ||
      first['cancel_requested'] != restart) {
    return 'First request cancellation does not match the queue scenario';
  }
  final secondProblem =
      _matchingReplyProblem(second, hello, 'Second reply', 'C04.hello') ??
      _matchingReplyProblem(
        evidence['second_control'],
        hello,
        'Solo second reply',
        'C04.hello',
      );
  if (secondProblem != null) return secondProblem;
  final firstControl = evidence['uncancelled_control'];
  if (restart) {
    final cancelled = _timestamp(timeline['first_cancel']);
    if (cancelled == null ||
        cancelled < firstDelta ||
        cancelled > issued ||
        evidence['first_cancelled_before_second_issued'] != true) {
      return 'First cancellation was not recorded between its first delta and the second dispatch';
    }
    return _cancelProblem(
      first,
      firstControl,
      prompt: firstPrompt,
      limit: longLimit,
      deadline: deadline,
      raw: raw,
    );
  }
  final laterDelta = _timestamp(timeline['first_delta_after_second_issue']);
  if (laterDelta == null || laterDelta <= issued || laterDelta > firstEnded) {
    return 'No first-stream delta was observed after second dispatch at $issued ms and by first end at $firstEnded ms';
  }
  if (timeline['first_cancel'] != null ||
      evidence['first_cancelled_before_second_issued'] != false) {
    return 'Uncancelled overlap recorded a first request cancellation';
  }
  if (firstControl is! Map ||
      firstControl['prompt'] != firstPrompt ||
      firstPrompt == hello['prompt'] ||
      first['content'] == second['content']) {
    return 'Overlap does not contain distinct first and hello replies for the locked prompts';
  }
  return _limitProblem(
        firstControl,
        'Uncancelled control',
        limit: longLimit,
        raw: raw,
        control: true,
      ) ??
      _matchingReplyProblem(
        first,
        firstControl,
        'First queued reply',
        'its solo control',
        control: true,
      );
}

num? _timestamp(Object? value) =>
    value is num && value.isFinite && value >= 0 ? value : null;

String? _matchingReplyProblem(
  Object? reply,
  Map expected,
  String label,
  String baseline, {
  bool control = false,
}) {
  if (reply is! Map) return '$label is missing';
  final problem = _replyProblem(
    reply,
    label,
    maxEstimateShortfall: control ? 2 : 1,
  );
  if (problem != null) return problem;
  if (reply['prompt'] != expected['prompt'] ||
      reply['max_tokens'] != expected['max_tokens']) {
    return '$label request does not match $baseline';
  }
  if (reply['content'] != expected['content'] ||
      !_sameFinish(reply['finish_reasons'], expected['finish_reasons'])) {
    return '$label does not match the visible output and finish of $baseline';
  }
  final count = _usageCount(reply);
  final expectedCount = _usageCount(expected);
  return count == expectedCount
      ? null
      : '$label used $count tokens. Tokens used by $baseline: $expectedCount';
}

bool _sameFinish(Object? actual, Object? expected) =>
    actual is List &&
    expected is List &&
    actual.length == expected.length &&
    (actual.isEmpty || actual.length == 1 && actual.single == expected.single);
