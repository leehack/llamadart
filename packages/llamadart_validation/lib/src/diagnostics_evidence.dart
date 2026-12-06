import 'manifest.dart';

const _diagnosticsModel =
    '61b50d457809a5194818fd22e6724b456cd7bb9a6264c52c8110684c53f3704a';

/// What llama.cpp reports for the locked Stories15M file: no `general.file_type`
/// key, so it guesses all F32 (`LLAMA_FTYPE_GUESSED | LLAMA_FTYPE_ALL_F32`).
const _diagnosticsFileType = {'id': 1024, 'name': '(guessed) all F32'};

/// Independent oracle: only the sealed native CPU Stories15M profile is
/// qualified for the diagnostics pack; other hosts and profiles stay NOT_RUN.
bool expectedDiagnosticsProfile(
  ValidationProfile profile, {
  required bool web,
  required Map diagnostics,
}) =>
    !web &&
    profile.runtime == 'gguf' &&
    profile.backend == 'cpu' &&
    profile.model['sha256'] == _diagnosticsModel &&
    profile.model['bytes'] == 98357920 &&
    profile.contextSize == 256 &&
    profile.threads == 2 &&
    profile.focusFeatures.contains('diagnostics') &&
    diagnostics['backend_name'] == 'CPU' &&
    diagnostics['context_size'] == 256 &&
    diagnostics['reported_gpu_layers'] == 0;

bool _same(Object? left, Object? right) =>
    canonicalJson(left) == canonicalJson(right);

bool _count(Object? value) => value is int && value > 0;

bool _ms(Object? value) => value is num && value.isFinite && value >= 0;

/// Token counts of a usage record that adds up, or null.
({int prompt, int completion})? _usage(Object? usage) {
  if (usage is! Map ||
      !_count(usage['prompt_tokens']) ||
      !_count(usage['completion_tokens']) ||
      usage['total_tokens'] !=
          (usage['prompt_tokens'] as int) +
              (usage['completion_tokens'] as int)) {
    return null;
  }
  return (
    prompt: usage['prompt_tokens'] as int,
    completion: usage['completion_tokens'] as int,
  );
}

/// The single observer record of one run.
Map? _observed(Map run, String operation) {
  final observed = run['observed'];
  if (observed is! List || observed.length != 1 || observed.single is! Map) {
    return null;
  }
  final entry = observed.single as Map;
  return entry['operation'] == operation && entry['ended'] == true
      ? entry
      : null;
}

/// A clean bounded run whose observer, completion and raw usage agree.
({int prompt, int completion})? _completedRun(
  Object? value,
  String operation,
  int maxTokens,
) {
  if (value is! Map ||
      value['error_type'] != null ||
      value['content'] is! String ||
      (value['content'] as String).isEmpty) {
    return null;
  }
  final usage = _usage(value['usage']);
  final observed = _observed(value, operation);
  if (usage == null ||
      usage.completion != maxTokens ||
      observed == null ||
      observed['cancelled'] != false ||
      observed['error_type'] != null ||
      observed['finish_reason'] != 'length' ||
      !_same(_tokenCounts(observed['usage']), _tokenCounts(value['usage']))) {
    return null;
  }
  return usage;
}

Map? _tokenCounts(Object? usage) => usage is Map
    ? {
        'prompt_tokens': usage['prompt_tokens'],
        'completion_tokens': usage['completion_tokens'],
        'total_tokens': usage['total_tokens'],
      }
    : null;

/// Performance counters that are well formed and describe [usage].
bool _perf(Object? perf, {int? prompt, int? eval}) =>
    perf is Map &&
    perf['prompt_eval_tokens'] is int &&
    perf['eval_tokens'] is int &&
    [
      'prompt_eval_ms',
      'eval_ms',
      'sample_ms',
      'load_ms',
    ].every((key) => _ms(perf[key])) &&
    (prompt == null || perf['prompt_eval_tokens'] == prompt) &&
    (eval == null || perf['eval_tokens'] == eval);

bool _loadReport(Map record, ValidationProfile profile) {
  final report = record['load_report'];
  final template = record['chat_template'];
  final vram = record['vram'];
  final fileType = record['model_file_type'];
  final name = record['backend_name'];
  final message =
      (profile.fixtures['diagnostics'] as Map)['chat_message'] as String;
  return report is Map &&
      report['runtime'] == 'llamaCpp' &&
      report['device'] == 'cpu' &&
      report['backend_name'] == name &&
      name == (record['diagnostics'] as Map)['backend_name'] &&
      report['gpu_layers'] == 0 &&
      report['context_size'] == profile.contextSize &&
      report['threads'] == profile.threads &&
      report['threads_batch'] == profile.threads &&
      report['provisional'] == false &&
      report['adjustments'] is List &&
      record['context_size'] == profile.contextSize &&
      record['resolved_gpu_layers'] == 0 &&
      record['runtime'] == 'llamaCpp' &&
      record['available_backends'] is String &&
      (record['available_backends'] as String).contains(name as String) &&
      vram is Map &&
      vram['total'] is int &&
      vram['free'] is int &&
      (vram['free'] as int) >= 0 &&
      (vram['total'] as int) >= (vram['free'] as int) &&
      record['gpu_supported'] is bool &&
      record['gpu_device_backends'] is List &&
      _same(fileType, _diagnosticsFileType) &&
      _count(record['metadata_entries']) &&
      record['architecture'] == 'llama' &&
      template is Map &&
      template['prompt'] is String &&
      (template['prompt'] as String).contains(message) &&
      _count(template['token_count']);
}

bool _observersAndUsage(Map record, Map fixture) {
  final maxTokens = fixture['max_tokens'] as int;
  final cancelMax = fixture['cancel_max_tokens'] as int;
  final stream = _completedRun(
    record['stream'],
    'LlamaTextCompletionOperation',
    maxTokens,
  );
  final task = _completedRun(
    record['task'],
    'LlamaTextCompletionOperation',
    maxTokens,
  );
  final chat = _completedRun(record['chat'], 'LlamaChatOperation', maxTokens);
  final recovery = _completedRun(
    record['recovery'],
    'LlamaTextCompletionOperation',
    maxTokens,
  );
  final cancel = record['cancel'];
  final error = record['error'];
  if (stream == null ||
      task == null ||
      chat == null ||
      recovery == null ||
      cancel is! Map ||
      error is! Map ||
      (record['task'] as Map)['state'] != 'completed' ||
      task != stream ||
      recovery != stream ||
      (record['task'] as Map)['content'] !=
          (record['stream'] as Map)['content'] ||
      (record['recovery'] as Map)['content'] !=
          (record['stream'] as Map)['content']) {
    return false;
  }
  final cancelObserved = _observed(cancel, 'LlamaTextCompletionOperation');
  final cancelUsage = cancel['usage'];
  final partial = cancelUsage == null ? null : _usage(cancelUsage);
  if (cancel['state'] != 'cancelled' ||
      cancelObserved == null ||
      cancelObserved['cancelled'] != true ||
      cancelObserved['finish_reason'] != null ||
      cancelObserved['error_type'] != null ||
      (cancelUsage != null &&
          (partial == null || partial.completion >= cancelMax)) ||
      !_same(
        _tokenCounts(cancelObserved['usage']),
        _tokenCounts(cancelUsage),
      )) {
    return false;
  }
  final errorObserved = _observed(error, 'LlamaTextCompletionOperation');
  return error['llama_exception'] == true &&
      error['error_type'] is String &&
      error['usage'] == null &&
      errorObserved != null &&
      errorObserved['error_type'] == error['error_type'] &&
      errorObserved['cancelled'] == false &&
      errorObserved['usage'] == null &&
      _count(record['observers']) &&
      record['observer_registered'] == true;
}

bool _perfCounters(Map record, Map fixture) {
  final first = record['first'];
  final second = record['second'];
  final cancel = record['cancel'];
  if (first is! Map || second is! Map || cancel is! Map) return false;
  final firstUsage = _usage(first['usage']);
  final secondUsage = _usage(second['usage']);
  if (firstUsage == null ||
      secondUsage == null ||
      firstUsage.completion != fixture['max_tokens'] ||
      secondUsage.completion != fixture['second_max_tokens'] ||
      firstUsage.prompt == secondUsage.prompt) {
    return false;
  }
  final cancelPerf = cancel['perf'];
  return _perf(
        first['perf'],
        prompt: firstUsage.prompt,
        eval: firstUsage.completion,
      ) &&
      _perf(
        second['perf'],
        prompt: secondUsage.prompt,
        eval: secondUsage.completion,
      ) &&
      cancel['state'] == 'cancelled' &&
      _perf(cancelPerf, prompt: firstUsage.prompt) &&
      (cancelPerf as Map)['eval_tokens'] as int >= 1 &&
      (cancelPerf['eval_tokens'] as int) <
          (fixture['cancel_max_tokens'] as int);
}

bool _capabilities(Map record) {
  final before = record['before'];
  final unloaded = record['unloaded'];
  final reloaded = record['reloaded'];
  final recovery = record['recovery'];
  bool loaded(Object? snapshot) {
    if (snapshot is! Map) return false;
    final capabilities = snapshot['capabilities'];
    return snapshot['loaded'] == true &&
        snapshot['runtime'] == 'llamaCpp' &&
        capabilities is Map &&
        capabilities['is_supported'] == true &&
        capabilities['unsupported_reason'] == null &&
        capabilities['backend_name'] ==
            (record['diagnostics'] as Map)['backend_name'] &&
        capabilities['runtime'] == 'llamaCpp' &&
        _same(
          capabilities['speculative_strategies'],
          snapshot['generation_speculative_strategies'],
        ) &&
        _count(snapshot['metadata_entries']);
  }

  if (unloaded is! Map) return false;
  final capabilities = unloaded['capabilities'];
  return loaded(before) &&
      loaded(reloaded) &&
      _same(before, reloaded) &&
      unloaded['loaded'] == false &&
      unloaded['runtime'] == null &&
      capabilities is Map &&
      capabilities['is_supported'] == false &&
      capabilities['unsupported_reason'] is String &&
      (capabilities['unsupported_reason'] as String).trim().isNotEmpty &&
      capabilities['backend_name'] == null &&
      capabilities['runtime'] == null &&
      _same(capabilities['speculative_strategies'], const []) &&
      recovery is Map &&
      recovery['content'] is String &&
      (recovery['content'] as String).isNotEmpty;
}

/// Reconstructs the diagnostics proof from raw observations. This detects
/// inconsistent journals; it is not attestation of a producer or native binary.
bool validDiagnosticsCaseEvidence(
  String id,
  Map<String, dynamic> record,
  ValidationProfile profile, {
  required bool web,
  required Map diagnostics,
}) {
  if (record['web'] != web ||
      !_same(record['diagnostics'], diagnostics) ||
      !expectedDiagnosticsProfile(
        profile,
        web: web,
        diagnostics: diagnostics,
      )) {
    return false;
  }
  final fixture = profile.fixtures['diagnostics'] as Map;
  return switch (id) {
    'O01.load_report' => _loadReport(record, profile),
    'O02.observers_and_usage' => _observersAndUsage(record, fixture),
    'O03.perf_counters' => _perfCounters(record, fixture),
    'O04.capabilities_and_metadata' => _capabilities(record),
    _ => false,
  };
}
