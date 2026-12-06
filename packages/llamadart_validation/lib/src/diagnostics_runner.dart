part of 'runner.dart';

/// Optional public diagnostics API boundary for the diagnostics pack.
abstract interface class DiagnosticsValidationEngine {
  /// Applied load report and the loaded model's diagnostic getters.
  Future<Map<String, dynamic>> loadReportSnapshot(String chatMessage);

  /// Engine capabilities, legacy generation capabilities and observers.
  Future<Map<String, dynamic>> capabilitySnapshot();

  /// One request in [mode] (`stream`, `task`, `chat`, `cancel` or `error`)
  /// with its usage, performance counters and observer records.
  Future<Map<String, dynamic>> observedRun(
    String mode,
    String prompt, {
    required int maxTokens,
    String? grammar,
  });
}

final class _DiagnosticsObserver extends LlamaEngineObserver {
  final records = <Map<String, dynamic>>[];
  @override
  LlamaOperationObserver? onStart(LlamaOperation operation) {
    final record = <String, dynamic>{
      'operation': operation.runtimeType.toString(),
      'ended': false,
    };
    records.add(record);
    return _DiagnosticsOperation(record);
  }
}

final class _DiagnosticsOperation extends LlamaOperationObserver {
  _DiagnosticsOperation(this.record);
  final Map<String, dynamic> record;
  @override
  void onEnd(LlamaOperationResult result) => record.addAll({
    'ended': true,
    'cancelled': result.cancelled,
    'error_type': result.error?.runtimeType.toString(),
    'finish_reason': result.finishReason,
    'usage': result.usage?.toJson(),
  });
}

Map<String, dynamic>? _perfJson(BackendPerfContextData? perf) => perf == null
    ? null
    : {
        'load_ms': perf.loadMs,
        'prompt_eval_ms': perf.promptEvalMs,
        'eval_ms': perf.evalMs,
        'sample_ms': perf.sampleMs,
        'prompt_eval_tokens': perf.promptEvalTokens,
        'eval_tokens': perf.evalTokens,
        'speculative_draft_tokens': perf.speculativeDraftTokens,
        'speculative_accepted_draft_tokens':
            perf.speculativeAcceptedDraftTokens,
        'speculative_draft_attempts': perf.speculativeDraftAttempts,
      };

mixin _PublicDiagnosticsValidation implements DiagnosticsValidationEngine {
  LlamaEngine get _engine;
  _DiagnosticsObserver get _diagnosticsObserver;

  @override
  Future<Map<String, dynamic>> loadReportSnapshot(String chatMessage) async {
    final report = await _engine.getLoadReport();
    final vram = await _engine.getVramInfo();
    final fileType = await _engine.getModelFileType();
    final metadata = await _engine.getMetadata();
    final template = await _engine.chatTemplate([
      LlamaChatMessage.fromText(role: LlamaChatRole.user, text: chatMessage),
    ], includeTokenCount: true);
    return {
      'load_report': report == null
          ? null
          : {
              'runtime': report.runtime?.name,
              'requested_device': report.requestedDevice.name,
              'device': report.device.name,
              'backend_name': report.backendName,
              'gpu_layers': report.gpuLayers,
              'context_size': report.contextSize,
              'threads': report.threads,
              'threads_batch': report.threadsBatch,
              'provisional': report.isProvisional,
              'adjustments': [
                for (final adjustment in report.adjustments)
                  adjustment.kind.name,
              ],
            },
      'backend_name': await _engine.getBackendName(),
      'available_backends': await _engine.getAvailableBackends(),
      'context_size': await _engine.getContextSize(),
      'resolved_gpu_layers': await _engine.getResolvedGpuLayers(),
      'vram': {'total': vram.total, 'free': vram.free},
      'gpu_supported': await _engine.isGpuSupported(),
      'gpu_device_backends': [
        for (final device in await _engine.listGpuDevices())
          device.backend.name,
      ],
      'model_file_type': fileType == null
          ? null
          : {'id': fileType.id, 'name': fileType.name},
      'metadata_entries': metadata.length,
      'architecture': metadata['general.architecture'],
      'runtime': _engine.runtime?.name,
      'chat_template': {
        'prompt': template.prompt,
        'token_count': template.tokenCount,
      },
    };
  }

  @override
  Future<Map<String, dynamic>> capabilitySnapshot() async {
    final capabilities = await _engine.capabilities;
    // The deprecated getter remains public inventory until it is removed.
    // ignore: deprecated_member_use
    final generation = await _engine.backendGenerationCapabilities;
    List<String> names(Set<SpeculativeDecodingStrategy> strategies) =>
        [for (final strategy in strategies) strategy.name]..sort();
    return {
      'loaded': _engine.isReady,
      'runtime': _engine.runtime?.name,
      'capabilities': {
        'is_supported': capabilities.isSupported,
        'unsupported_reason': capabilities.unsupportedReason,
        'backend_name': capabilities.backendName,
        'runtime': capabilities.runtime?.name,
        'speculative_strategies': names(
          capabilities.speculativeDecodingStrategies,
        ),
      },
      'generation_speculative_strategies': names(
        generation.speculativeDecodingStrategies,
      ),
      'metadata_entries': _engine.isReady
          ? (await _engine.getMetadata()).length
          : null,
      'observers': _engine.observers.length,
      'observer_registered': _engine.observers.contains(_diagnosticsObserver),
    };
  }

  @override
  Future<Map<String, dynamic>> observedRun(
    String mode,
    String prompt, {
    required int maxTokens,
    String? grammar,
  }) async {
    final start = _diagnosticsObserver.records.length;
    final params = GenerationParams(
      maxTokens: maxTokens,
      temp: 0,
      seed: 1,
      topK: 1,
      penalty: 1,
      reusePromptPrefix: false,
      grammar: grammar,
    );
    final result = <String, dynamic>{'mode': mode};
    try {
      switch (mode) {
        case 'stream' || 'error':
          final stream = _engine.generate(prompt, params: params);
          try {
            result['content'] = await stream.join();
          } finally {
            result['usage'] = rawGenerationUsage(stream)?.toJson();
          }
        case 'task' || 'cancel':
          final task = _engine.generateTask(prompt, params: params);
          if (mode == 'cancel') {
            await task.events.first;
            task.cancel();
          }
          final done = await task.done;
          result['state'] = done.state.name;
          result['content'] = done.partialResult;
          result['usage'] = done.usage?.toJson();
        default:
          final completion = await _engine
              .create(
                [
                  LlamaChatMessage.fromText(
                    role: LlamaChatRole.user,
                    text: prompt,
                  ),
                ],
                params: params,
                enableThinking: false,
              )
              .collect();
          result['content'] = completion.text;
          result['usage'] = completion.usage?.toJson();
      }
    } on LlamaException catch (error) {
      result['error_type'] = error.runtimeType.toString();
      result['llama_exception'] = true;
    }
    result['perf'] = _perfJson(await _engine.getPerformanceContext());
    result['observed'] = [
      for (final record in _diagnosticsObserver.records.skip(start))
        {...record},
    ];
    return result;
  }
}

extension _DiagnosticsValidation on ValidationRunner {
  Future<Map<String, dynamic>> _diagnosticsCase(
    String id,
    String location,
  ) async {
    if (engine is! DiagnosticsValidationEngine) {
      return {'status': 'NOT_RUN', 'reason': 'diagnostics_adapter_unavailable'};
    }
    final adapter = engine as DiagnosticsValidationEngine;
    final diagnostics = await _checked(engine.diagnostics);
    final evidence = <String, dynamic>{
      'diagnostics': diagnostics,
      'web': engine.isWeb,
    };
    _partialCaseEvidence = evidence;
    if (!expectedDiagnosticsProfile(
      profile,
      web: engine.isWeb,
      diagnostics: diagnostics,
    )) {
      return {
        ...evidence,
        'status': 'NOT_RUN',
        'reason': 'diagnostics_profile_or_host_unqualified',
      };
    }
    final fixture = profile.fixtures['diagnostics'] as Map;
    final prompt = fixture['prompt'] as String;
    final maxTokens = fixture['max_tokens'] as int;
    Future<Map<String, dynamic>> run(
      String mode, {
      String? text,
      int? tokens,
      String? grammar,
    }) => _checked(
      () => adapter.observedRun(
        mode,
        text ?? prompt,
        maxTokens: tokens ?? maxTokens,
        grammar: grammar,
      ),
    );
    _operationPhase = 'diagnostics.$id';
    switch (id) {
      case 'O01.load_report':
        evidence.addAll(
          await _checked(
            () => adapter.loadReportSnapshot(fixture['chat_message'] as String),
          ),
        );
      case 'O02.observers_and_usage':
        evidence['stream'] = await run('stream');
        evidence['task'] = await run('task');
        evidence['chat'] = await run(
          'chat',
          text: fixture['chat_message'] as String,
        );
        evidence['cancel'] = await run(
          'cancel',
          tokens: fixture['cancel_max_tokens'] as int,
        );
        evidence['error'] = await run(
          'error',
          grammar: fixture['invalid_grammar'] as String,
        );
        evidence['recovery'] = await run('stream');
        final snapshot = await _checked(adapter.capabilitySnapshot);
        evidence['observers'] = snapshot['observers'];
        evidence['observer_registered'] = snapshot['observer_registered'];
      case 'O03.perf_counters':
        evidence['first'] = await run('stream');
        evidence['second'] = await run(
          'stream',
          text: fixture['second_prompt'] as String,
          tokens: fixture['second_max_tokens'] as int,
        );
        evidence['cancel'] = await run(
          'cancel',
          tokens: fixture['cancel_max_tokens'] as int,
        );
      default:
        evidence['before'] = await _checked(adapter.capabilitySnapshot);
        await _checked(engine.unload);
        evidence['unloaded'] = await _checked(adapter.capabilitySnapshot);
        await _checked(() => engine.load(location, profile));
        evidence['reloaded'] = await _checked(adapter.capabilitySnapshot);
        evidence['recovery'] = await run('stream');
    }
    return {
      ...evidence,
      'status':
          validDiagnosticsCaseEvidence(
            id,
            evidence,
            profile,
            web: engine.isWeb,
            diagnostics: diagnostics,
          )
          ? 'PASS'
          : 'FAIL',
    };
  }
}
