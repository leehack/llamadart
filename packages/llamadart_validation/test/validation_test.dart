import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:fake_async/fake_async.dart';
import 'package:llamadart/llamadart.dart';
import 'package:llamadart_validation/io.dart';
import 'package:llamadart_validation/llamadart_validation.dart';
import 'package:llamadart_validation/src/inflight_evidence.dart';
import 'package:llamadart_validation/src/placement.dart';
import 'package:test/test.dart';

import 'support/legacy_npu_profile.dart';

ValidationProfile profile({String backend = 'cpu', bool release = false}) {
  final json =
      jsonDecode(
            File('assets/profiles/chat-litert-cpu.json').readAsStringSync(),
          )
          as Map<String, dynamic>;
  json['backend'] = backend;
  if (backend != 'cpu') json.remove('inflight_case_timeout_ms');
  json['selection'] = release ? 'release' : 'quick';
  return ValidationProfile.fromJson(json);
}

class FakeEngine implements ValidationEngine, StructuredValidationEngine {
  @override
  bool isWeb = false;

  /// Models the excluded-platform LiteRT contract; unprofiled hosts remain
  /// incomplete in catalog 10.
  @override
  Future<LlamaEngineCapabilities> structuredCapabilities() async =>
      const LlamaEngineCapabilities(isSupported: true);
  @override
  Future<Map<String, dynamic>> generateStructured(
    String prompt,
    ValidationProfile profile, {
    required int maxTokens,
    Map<String, dynamic>? responseFormat,
    LlamaStructuredOutput<Object?>? parseWith,
    String? grammar,
    bool grammarLazy = false,
    List<GenerationGrammarTrigger> grammarTriggers = const [],
    List<ToolDefinition>? tools,
    ToolChoice? toolChoice,
  }) => throw UnimplementedError('LiteRT profiles omit constrained cases');
  @override
  Future<Map<String, dynamic>> createStructuredJson(
    String prompt,
    ValidationProfile profile,
    LlamaStructuredOutput<Object?> output, {
    required int maxTokens,
  }) => throw UnimplementedError('LiteRT profiles omit constrained cases');
  bool rejectBatching = false;
  String? batchingFault;
  bool _batchingSeen = false;
  var disposed = false;
  var cancelled = false;
  var loads = 0;
  var ready = false;
  bool ignoresReadiness = false;
  bool ignoresStop = false;
  int? failOnLoad;
  var disposeCalls = 0;
  Duration? disposeDelay;
  var generated = 0;
  var wrongArithmetic = false;
  String? historyOutput;
  final requests = <Map<String, dynamic>>[];
  var ignoresCancellation = false;
  String? cancellationFault;
  String backendName = 'LiteRT-LM CPU';
  Map<String, dynamic> metadata = {};
  int? switchAfterLoad;
  Completer<void>? pauseReload;
  var timeout = false;
  bool tokenizeTimeout = false;
  Duration? tokenizeDelay;

  /// Delay of the uncancelled 256-token control that C08 runs first.
  Duration? controlDelay;
  Iterator<Duration>? generationDelays;
  String? featureFault;
  bool toolsSeen = false;
  var cleanupFails = false;
  String? earlyFault;
  num earlyCancelMs = 1;
  bool _earlyCancelSeen = false;
  bool _grammarSeen = false;
  String? overlapFault;
  final overlapCalls = <bool>[];
  String? grammarFault;
  String? requiredFault;
  @override
  Future<void> load(String location, ValidationProfile profile) async {
    if (location.endsWith('.missing')) {
      throw LlamaModelException('missing model');
    }
    loads++;
    ready = true;
    if (loads == failOnLoad) throw LlamaModelException('reload failed');
    if (loads == 2) await pauseReload?.future;
  }

  @override
  Future<void> unload() async {
    ready = false;
  }

  @override
  Future<void> dispose() async {
    disposeCalls++;
    disposed = true;
    final delay = disposeDelay;
    if (delay != null) await Future<void>.delayed(delay);
    if (cleanupFails) throw StateError('cleanup failure');
  }

  @override
  void cancel() {
    cancelled = true;
  }

  @override
  Future<Map<String, dynamic>> diagnostics() async => {
    'model_metadata': metadata,
    'backend_name': switchAfterLoad != null && loads >= switchAfterLoad!
        ? 'Metal'
        : backendName,
  };
  @override
  Future<List<int>> tokenize(String text) async {
    if (tokenizeTimeout) await Completer<void>().future;
    if (tokenizeDelay != null) await Future<void>.delayed(tokenizeDelay!);
    return utf8.encode(text);
  }

  @override
  Future<String> detokenize(List<int> tokens) async => utf8.decode(tokens);
  @override
  Future<Map<String, dynamic>> generate(
    String prompt,
    ValidationProfile profile, {
    bool raw = false,
    int? maxTokens,
    int? streamBatchTokens,
    int? streamBatchBytes,
    bool cancelAfterFirst = false,
    bool cancelOnListen = false,
    int? cancelAfterMs,
    List<LlamaChatMessage>? history,
    List<String>? stopSequences,
    bool? enableThinking,
    List<ToolDefinition>? tools,
    ToolChoice? toolChoice,
    String? grammar,
  }) async {
    generated++;
    final delays = generationDelays;
    if (delays != null && delays.moveNext()) {
      await Future<void>.delayed(delays.current);
    }
    if (controlDelay != null &&
        maxTokens == 256 &&
        !cancelAfterFirst &&
        !cancelOnListen &&
        cancelAfterMs == null) {
      await Future<void>.delayed(controlDelay!);
    }
    if (grammar != null) {
      _grammarSeen = true;
      final fixture = profile.fixtures['invalid_grammar'] as Map;
      switch (grammarFault) {
        case 'accepted':
          break;
        case 'wrong_type':
          throw LlamaStateException(fixture['native_message'] as String);
        case 'wrong_message':
          throw LlamaInferenceException('Generation failed', 'other failure');
        default:
          throw isWeb
              ? LlamaInferenceException(
                  'Generation failed',
                  'Failed to start generation: Failed to initialize sampler '
                      'chain (invalid grammar): unexpected end of input',
                )
              : LlamaInferenceException(fixture['native_message'] as String);
      }
    }
    if (requiredFault != null && toolChoice == ToolChoice.required) {
      throw LlamaUnsupportedException(
        requiredFault == 'documented'
            ? 'ToolChoice.required for Qwen3-Coder XML tool calling needs a '
                  'lazy tool-call grammar, but the active backend applies '
                  'grammars from the first token (for example, WebGPU).'
            : 'ToolChoice.required is unsupported',
      );
    }
    if (cancelOnListen) {
      _earlyCancelSeen = true;
      final output = earlyFault == 'output';
      return {
        'content': output ? 'hello' : '',
        'thinking': '',
        'chunks': output ? 1 : 0,
        'finish_reasons': raw ? [] : ['stop'],
        'tool_call_deltas': [],
        'stream_completed': true,
        'completion_order_valid': true,
        'cancel_requested': true,
        'cancel_on_listen': true,
        'chunks_before_cancel': earlyFault == 'late_cancel' ? 1 : 0,
        'cancel_to_done_ms': earlyCancelMs,
        'metrics': {'native_decode_tokens': output ? 8 : null},
      };
    }
    if ((_earlyCancelSeen && earlyFault == 'lingering') ||
        (_grammarSeen && grammarFault == 'recovery')) {
      _grammarSeen = false;
      _earlyCancelSeen = false;
      return {
        'content': '',
        'thinking': '',
        'chunks': 0,
        'finish_reasons': raw ? [] : ['stop'],
        'tool_call_deltas': [],
        'stream_completed': true,
        'completion_order_valid': true,
        'cancel_requested': false,
        'metrics': {'native_decode_tokens': null},
      };
    }
    final badEarlyRecovery = _earlyCancelSeen && earlyFault == 'wrong_reply';
    _earlyCancelSeen = false;
    if (featureFault == 'tool_followup_error' &&
        prompt.contains('temperature_celsius from the tool result')) {
      throw StateError('synthetic tool followup failure');
    }
    if (tools != null) toolsSeen = true;
    if (!ready && !ignoresReadiness) throw LlamaContextException('Not loaded');
    final adjusted = streamBatchTokens != null || streamBatchBytes != null;
    requests.add({
      'prompt': prompt,
      'history': history,
      'batch_tokens': streamBatchTokens,
      'batch_bytes': streamBatchBytes,
      'stop_sequences': stopSequences,
    });
    if (adjusted && rejectBatching) {
      _batchingSeen = true;
      if (batchingFault == 'wrong_error') throw StateError('failed');
      throw LlamaUnsupportedException(
        batchingFault == 'wrong_option'
            ? 'unrelated option'
            : 'streamBatchTokenThreshold streamBatchByteThreshold',
      );
    }
    final recovering = _batchingSeen && !adjusted;
    if (adjusted) _batchingSeen = true;
    if (timeout) return Completer<Map<String, dynamic>>().future;
    final webGguf = isWeb && profile.backend == 'webgpu';
    final cancelText = profile.fixtureText('cancel', 'chat_prompt');
    final cancelPrompt = prompt == cancelText;
    final badHello =
        webGguf &&
        prompt == profile.fixtureText('hello', 'prompt') &&
        (overlapFault == 'web_double_wrong' && overlapCalls.isNotEmpty ||
            cancellationFault == 'web_bad_recovery' &&
                requests.any((request) => request['prompt'] == cancelText));
    final ignoredWebCancel =
        webGguf && cancelAfterFirst && cancellationFault == 'web_ignored';
    final webCount = cancelPrompt && !cancelAfterFirst
        ? maxTokens ?? profile.maxTokens
        : cancelAfterFirst
        ? 4
        : 1;
    return {
      'enable_thinking': featureFault == 'thinking_config'
          ? false
          : enableThinking ?? profile.enableThinking,
      'tools': tools?.map((t) => t.toJson()).toList(),
      'tool_choice': featureFault == 'tool_config' ? null : toolChoice?.name,
      'stop_sequences': stopSequences ?? const <String>[],
      if (webGguf) 'max_tokens': maxTokens ?? profile.maxTokens,
      'content': badEarlyRecovery || badHello
          ? 'xxxx'
          : webGguf && cancelPrompt
          ? cancelAfterFirst && !ignoredWebCancel
                ? 'The fox'
                : 'The fox went home.'
          : webGguf && maxTokens == 1 && cancellationFault == 'web_long_limit'
          ? 'Hello! How can I help you today?'
          : cancelAfterMs != null && cancellationFault == 'empty'
          ? ''
          : cancelAfterMs != null && cancellationFault == 'prefix'
          ? 'wrong'
          : prompt.contains('temperature_celsius from the tool result')
          ? featureFault == 'tool_followup'
                ? '18'
                : '17'
          : prompt == profile.fixtureText('unicode_generation', 'prompt')
          ? switch (featureFault) {
              'unicode' => 'Montréal �',
              'unicode_suffix' => 'Montréal 👋 Montréal',
              _ => profile.fixtureText('unicode_generation', 'expected'),
            }
          : prompt.contains('alpha cedar17 omega')
          ? stopSequences != null && !ignoresStop
                ? 'alpha '
                : 'alpha cedar17 omega'
          : (adjusted && batchingFault == 'content') ||
                (recovering && batchingFault == 'recovery')
          ? 'corrupted'
          : history != null ||
                prompt.contains(profile.fixtureText('history', 'user'))
          ? historyOutput ?? profile.fixtureText('history', 'expected')
          : prompt.contains('3 + 4')
          ? wrongArithmetic
                ? '2'
                : '3 + 4 = 7'
          : prompt.contains('2 + 2')
          ? wrongArithmetic
                ? '2'
                : '4'
          : 'hello',
      'thinking': featureFault == 'thinking_leak'
          ? 'leaked'
          : enableThinking == true && featureFault != 'thinking_missing'
          ? 'Two plus two is four.'
          : adjusted && batchingFault == 'thinking'
          ? 'changed'
          : '',
      'chunks': adjusted ? 32 : 5,
      'stream_batch_tokens': batchingFault == 'config'
          ? 8
          : streamBatchTokens ?? 8,
      'stream_batch_bytes': streamBatchBytes ?? 512,
      'stream_completed':
          !(adjusted && batchingFault == 'incomplete') &&
          !(recovering && batchingFault == 'recovery'),
      'completion_order_valid': !(adjusted && batchingFault == 'order'),
      'tool_call_deltas':
          featureFault == 'tool_recovery' && toolsSeen && tools == null
          ? [
              {
                'index': featureFault == 'tool_index' ? 1 : 0,
                'function': {'name': 'get_weather'},
              },
            ]
          : _callsTool(profile, prompt, tools, toolChoice)
          ? [
              {
                'index': featureFault == 'tool_index' ? 1 : 0,
                'function': {
                  'name': 'get_weather',
                  'arguments': featureFault == 'tool_malformed'
                      ? '{broken'
                      : featureFault == 'tool_arguments'
                      ? '{"city":"Paris"}'
                      : '{"city":"Montréal"}',
                },
              },
            ]
          : adjusted && batchingFault == 'tools'
          ? [
              {'index': 0},
            ]
          : [],
      'finish_reasons': _callsTool(profile, prompt, tools, toolChoice)
          ? [featureFault == 'tool_finish' ? 'length' : 'tool_calls']
          : raw
          ? []
          : [
              (adjusted && batchingFault == 'finish') ||
                      (webGguf && maxTokens == 1) ||
                      (webGguf && cancelPrompt && !cancelAfterFirst) ||
                      (featureFault == 'tool_text_length' &&
                          toolsSeen &&
                          (tools == null || toolChoice == ToolChoice.none) &&
                          !prompt.contains(
                            'temperature_celsius from the tool result',
                          ))
                  ? 'length'
                  : 'stop',
            ],
      'prompt': prompt,
      'cancel_requested': cancelAfterFirst || cancelAfterMs != null,
      'cancel_on_listen': false,
      if (webGguf) 'cancel_abort_observed': false,
      'cancel_after_ms': cancelAfterMs,
      'chunks_before_cancel': cancelAfterFirst ? 1 : null,
      'cancel_to_done_ms': cancelAfterFirst || cancelAfterMs != null ? 1 : null,
      'metrics': {
        if (webGguf) ...{
          'public_usage_completion_tokens': webCount,
          'public_usage_token_source': webUsageTokenSource,
          'estimated_output_tokens':
              maxTokens == 1 && cancellationFault == 'web_long_limit'
              ? 9
              : cancelAfterFirst
              ? 3
              : webCount,
          'token_count_source': visibleOutputTokenSource,
        },
        'native_decode_tokens': webGguf
            ? null
            : maxTokens == 1 ||
                  ((cancelAfterFirst || cancelAfterMs != null) &&
                      !ignoresCancellation)
            ? cancellationFault == 'zero'
                  ? 0
                  : 1
            : 8,
        'wall_ms': 16,
        'native_decode_tps': 12,
        'estimated_wall_tps': 10,
        'ttfa_ms': 5,
      },
    };
  }

  bool _callsTool(
    ValidationProfile profile,
    String prompt,
    List<ToolDefinition>? tools,
    ToolChoice? toolChoice,
  ) =>
      tools != null &&
      (prompt == profile.fixtureText('tools', 'prompt')
          ? toolChoice != ToolChoice.none || featureFault == 'tool_none'
          : featureFault == 'auto_text_tool');

  @override
  Future<Map<String, dynamic>> generateOverlapping(
    String first,
    String second,
    ValidationProfile profile, {
    required bool raw,
    required int firstMaxTokens,
    required bool cancelFirst,
    int? secondAfterMs,
  }) async {
    generated++;
    overlapCalls.add(cancelFirst);
    final fault = overlapFault;
    Map<String, dynamic> completed(String content, num firstDelta, num ended) =>
        {
          'content': content,
          'thinking': '',
          'chunks': 2,
          'finish_reasons': raw ? [] : ['stop'],
          'tool_call_deltas': [],
          'stream_completed': true,
          'completion_order_valid': true,
          'cancel_requested': false,
          'timeline_ms': {'first_delta': firstDelta, 'ended': ended},
        };
    Map<String, dynamic> failed(String type, {required bool state}) => {
      'error_type': type,
      'state_exception': state,
      'message': 'LlamaException: generation is already in progress',
      'content': '',
      'chunks': 0,
      'stream_completed': false,
    };
    if (isWeb && profile.backend == 'webgpu') {
      final ignoredCancel = cancelFirst && fault == 'web_ignored_cancel';
      final interrupted = cancelFirst && !ignoredCancel;
      Map<String, dynamic> usage(int count, int estimate) => {
        'public_usage_completion_tokens': count,
        'public_usage_token_source': webUsageTokenSource,
        'estimated_output_tokens': estimate,
        'token_count_source': visibleOutputTokenSource,
      };
      return {
        'first': {
          ...completed(interrupted ? 'The fox' : 'The fox went home.', 1, 3),
          'prompt': first,
          'max_tokens': firstMaxTokens,
          'cancel_requested': cancelFirst,
          'cancel_abort_observed': false,
          'cancel_to_done_ms': cancelFirst ? 2 : null,
          'finish_reasons': raw ? [] : [interrupted ? 'stop' : 'length'],
          'metrics': interrupted
              ? usage(4, 3)
              : usage(firstMaxTokens, firstMaxTokens),
        },
        'second': {
          ...completed(
            fault == 'web_double_wrong'
                ? 'xxxx'
                : cancelFirst && fault == 'web_restart_mixed'
                ? 'The foxhello'
                : 'hello',
            4,
            5,
          ),
          'prompt': second,
          'max_tokens': profile.maxTokens,
          'cancel_abort_observed': false,
          'metrics': usage(1, 1),
        },
        'cancel_first': cancelFirst,
        'second_issued': true,
        'first_ended_before_second_issued': false,
        'first_cancelled_before_second_issued': cancelFirst,
        'first_deltas_after_second_ended': 0,
        'timeline_ms': {
          'first_cancel': cancelFirst ? 1 : null,
          'second_issued': 2,
          'second_ended': 5,
          'first_ended': 3,
          if (!cancelFirst) 'first_delta_after_second_issue': 2.5,
        },
      };
    }
    if (cancelFirst) {
      return {
        'first': completed('Once', 1, 3),
        'second': fault == 'restart_error'
            ? failed('LlamaInferenceException', state: false)
            : fault == 'restart_empty'
            ? completed('', 4, 5)
            : completed('hello', fault == 'restart_interleave' ? 2 : 4, 5),
        'cancel_first': true,
        'second_issued': true,
        'first_ended_before_second_issued': fault == 'restart_late',
        'first_cancelled_before_second_issued': true,
        'first_deltas_after_second_ended': 0,
        'timeline_ms': {
          'first_cancel': 1,
          'second_issued': 1,
          'second_ended': 5,
          'first_ended': 3,
        },
      };
    }
    return {
      'first': completed('hello', 1, fault == 'overlap_late' ? 1.5 : 4),
      'second': fault == 'overlap_accepted'
          ? completed('hello', 2, 3)
          : failed(
              fault == 'overlap_wrong_type'
                  ? 'LlamaInferenceException'
                  : 'LlamaStateException',
              state: fault != 'overlap_wrong_type',
            ),
      'cancel_first': false,
      'second_issued': true,
      'first_ended_before_second_issued': false,
      'first_cancelled_before_second_issued': false,
      'first_deltas_after_second_ended': fault == 'overlap_stalled' ? 0 : 1,
      'timeline_ms': {
        'first_cancel': 3,
        'second_issued': 1,
        'second_ended': 2,
        'first_ended': fault == 'overlap_late' ? 1.5 : 4,
      },
    };
  }
}

/// Release-selection double includes the new public token-count boundary.
class CountingFakeEngine extends FakeEngine
    implements
        TokenCountValidationEngine,
        StateValidationEngine,
        SamplerValidationEngine {
  @override
  Future<LlamaEngineCapabilities> samplerCapabilities() async =>
      const LlamaEngineCapabilities(isSupported: true, supportsPenalty: true);
  @override
  Future<String> generateSampled(String prompt, GenerationParams params) async {
    if (params.minP != 0) {
      throw LlamaUnsupportedException('LiteRT Min-P unsupported');
    }
    throw UnimplementedError();
  }

  @override
  Future<LlamaStateIdentity> stateIdentity() async =>
      throw LlamaUnsupportedException('Identity outside this fake');

  @override
  Future<int> getTokenCount(String text) async => (await tokenize(text)).length;
  @override
  bool get supportsStatePersistence => false;
  @override
  bool get supportsNextTokenScoring => false;
  @override
  Future<List<int>> tokenizeStatePrompt(String text) =>
      throw UnimplementedError();
  @override
  Future<Map<String, dynamic>> scoreStatePrompt(
    String text, {
    List<int> candidates = const [],
    int topK = 0,
    required bool reuse,
  }) async => throw LlamaUnsupportedException('LiteRT scoring unsupported');
  @override
  Future<bool> saveState(String path, List<int> tokens) async =>
      throw LlamaUnsupportedException('LiteRT state unsupported');
  @override
  Future<List<int>> loadState(String path, int capacity) async =>
      throw LlamaUnsupportedException('LiteRT state unsupported');
  @override
  Future<Map<String, dynamic>> generateStatePrompt(
    String text, {
    required bool reuse,
  }) => throw UnimplementedError();
}

/// Removes the records that catalog [version] did not derive for [selected],
/// renumbering events as that catalog's runner would have written them.
void dropUndeclared(
  List<Map<String, dynamic>> events,
  ValidationProfile selected,
  int version,
) {
  final inventory = version == 0
      ? selected.legacyCaseIds
      : selected.caseIdsForCatalog(version);
  events.removeWhere(
    (e) =>
        (e['type'] == 'case' || e['type'] == 'case_start') &&
        !inventory.contains(e['case_id']),
  );
  if (version > 0) {
    for (final event in events.where((e) => e['type'] == 'case')) {
      final id = event['case_id'] as String;
      event['case_version'] = validationCase(
        id,
        catalogVersion: version,
      ).version;
      event['fixture_hash'] = jsonHash(
        selected.caseFixtures(id, catalogVersion: version),
      );
    }
  }
  var sequence = 0;
  for (final event in events.skip(1)) {
    event['sequence'] = sequence++;
  }
  events.first['case_ids'] = inventory;
}

Future<({ValidationReport report, List<Map<String, dynamic>> events})> run(
  FakeEngine engine, {
  ValidationProfile? selected,
  Map<String, dynamic> environment = const {},
}) async {
  final events = <Map<String, dynamic>>[];
  await ValidationRunner(
    profile: selected ?? profile(),
    engine: engine,
    emit: (event) async {
      events.add(event);
    },
    caseTimeout: const Duration(milliseconds: 30),
  ).run(
    'model.litertlm',
    runId: 'test-run',
    preparation: {
      'verified': true,
      'sha256': (selected ?? profile()).modelHash,
      'bytes': (selected ?? profile()).model['bytes'],
    },
    environment: {
      'source_commit': List.filled(40, 'a').join(),
      'source_dirty': false,
      'hook_sha256': List.filled(64, 'b').join(),
      'native_tag': 'v0.4.0',
      'litert_tag': '0.17.0-3',
      ...environment,
    },
  );
  return (
    report: ValidationReport.parse(events.map(jsonEncode).join('\n')),
    events: events,
  );
}

void main() {
  test(
    'the runner marks only WebGPU recovery loads after the missing-model probe',
    () async {
      final webgpu = ValidationProfile.fromJson(
        jsonDecode(
              File('assets/profiles/chat-gguf-webgpu.json').readAsStringSync(),
            )
            as Map<String, dynamic>,
      );
      final browser = await run(
        FakeEngine()..isWeb = true,
        selected: webgpu,
        environment: {'web': true},
      );
      final recovery = browser.events.where(
        (event) => event['case_id'] == 'C12.recovery',
      );
      expect(recovery.map((event) => event['type']), [
        'case_start',
        'load_start',
        'case',
      ]);
      expect(recovery.last['rejected_error_type'], 'LlamaModelException');

      final native = await run(FakeEngine());
      expect(
        native.events.where((event) => event['type'] == 'load_start'),
        isEmpty,
      );
    },
  );

  test(
    'new journals record nullable device counters and still import v2',
    () async {
      final result = await run(FakeEngine()..isWeb = true);
      final manifest = result.events.first;
      expect(manifest['schema_version'], 3);
      expect(
        manifest['environment'],
        containsPair('device_memory_bytes', null),
      );
      expect(manifest['environment'], containsPair('page_size_bytes', null));
      expect(result.report.toJson()['schema_version'], 3);
      expect(result.report.problems, isEmpty);
      final cold = result.report.cases.singleWhere(
        (c) => c['case_id'] == 'C03.raw',
      );
      expect(cold['metrics'], containsPair('cold_first_response_ms', 5));

      final environment = manifest['environment'] as Map;
      environment['page_size_bytes'] = -1;
      final invalid = ValidationReport.parse(
        result.events.map(jsonEncode).join('\n'),
      );
      expect(
        invalid.problems,
        contains('Invalid device evidence: page_size_bytes'),
      );

      manifest['schema_version'] = 2;
      (manifest['environment'] as Map)
        ..remove('device_memory_bytes')
        ..remove('page_size_bytes');
      final legacy = ValidationReport.parse(
        result.events.map(jsonEncode).join('\n'),
      );
      expect(legacy.problems, isEmpty);
      expect(legacy.toJson()['schema_version'], 2);
      expect(legacy.cases, result.report.cases);
    },
  );

  test('native run records the host memory and base page size', () async {
    final report = (await run(FakeEngine())).report;
    if (Platform.isMacOS || Platform.isLinux || Platform.isWindows) {
      final environment = report.manifest['environment'] as Map;
      expect(environment['device_memory_bytes'], isPositive);
      expect(environment['page_size_bytes'], isPositive);
    }
  });

  test('LiteRT profiles preserve automatic and explicit device selection', () {
    for (final device in ComputeDevice.values) {
      final selected = profile(backend: device.name);
      final params = selected.loadParams;
      expect(params, isA<LiteRtLmModelParams>());
      expect(params.device, device);
      expect(
        params.preferredBackend,
        device == ComputeDevice.cpu ? GpuBackend.cpu : GpuBackend.auto,
      );
      expect(
        params.gpuLayers,
        device == ComputeDevice.cpu ? 0 : ModelParams.maxGpuLayers,
      );
      expect(
        selected.requiresAcceleratorProof,
        device == ComputeDevice.gpu || device == ComputeDevice.npu,
      );
      expect(selected.effectiveConfig['backend'], device.name);
      expect(selected.effectiveConfig['gpu_layers_hint'], params.gpuLayers);
      expect(params.numberOfThreads, device == ComputeDevice.cpu ? 4 : 0);
      expect(selected.effectiveConfig['batch_threads'], 0);
      expect(
        selected.effectiveConfig['sampling_application'],
        device == ComputeDevice.npu
            ? 'runtime_defaults_requested_sampler_not_applied'
            : 'requested_sampler',
      );
    }
  });

  test(
    'tool followup errors retain successful call evidence and phase',
    () async {
      final result = await run(
        FakeEngine()..featureFault = 'tool_followup_error',
        selected: profile(release: true),
      );
      final record = result.report.cases.singleWhere(
        (c) => c['case_id'] == 'C07.tools',
      );
      expect(record['status'], 'ERROR');
      expect(record['operation_phase'], 'tools.auto.tool_result_followup');
      expect((record['trials'] as List).single['mode_passed'], true);
      expect((record['trials'] as List).single['tool_choice'], 'auto');
      expect(result.report.qualified, false);
    },
  );

  test('native control cannot execute public release feature cases', () async {
    final data = legacyNpuProfile();
    data['execution_path'] = 'native_c_api';
    data['selection'] = 'release';
    data['enable_thinking'] = true;
    final result = await run(
      FakeEngine(),
      selected: ValidationProfile.fromJson(data),
    );
    for (final id in [
      'C02.generate',
      'C05.thinking',
      'C07.tools',
      'C07.tools.auto_text',
    ]) {
      final record = result.report.cases.singleWhere((c) => c['case_id'] == id);
      expect(record['status'], 'NOT_RUN');
      expect(record['reason'], 'Requires public chat feature controls');
    }
  });

  for (final entry in {
    'unicode': 'C02.generate',
    'unicode_suffix': 'C02.generate',
    'thinking_config': 'C05.thinking',
    'thinking_leak': 'C05.thinking',
    'thinking_missing': 'C05.thinking',
    'tool_config': 'C07.tools',
    'tool_arguments': 'C07.tools',
    'tool_finish': 'C07.tools',
    'tool_followup': 'C07.tools',
    'tool_recovery': 'C07.tools',
    'tool_none': 'C07.tools',
    'tool_index': 'C07.tools',
    'tool_malformed': 'C07.tools',
  }.entries) {
    test('release feature rejects ${entry.key}', () async {
      final result = await run(
        FakeEngine()..featureFault = entry.key,
        selected: profile(release: true),
      );
      expect(
        result.report.cases.singleWhere(
          (c) => c['case_id'] == entry.value,
        )['status'],
        'FAIL',
      );
      expect(result.report.qualified, false);
    });
  }

  test('release tools accept a text answer that reaches its budget', () async {
    final result = await run(
      FakeEngine()..featureFault = 'tool_text_length',
      selected: profile(release: true),
    );
    final tools = result.report.cases.singleWhere(
      (c) => c['case_id'] == 'C07.tools',
    );
    final trials = (tools['trials'] as List).cast<Map>();

    expect(
      trials.singleWhere((t) => t['tool_choice'] == 'none')['finish_reasons'],
      ['length'],
    );
    expect((tools['recovery'] as Map)['finish_reasons'], ['length']);
    expect(tools['status'], 'PASS');
  });

  test('catalog three preserves unimplemented feature obligations', () async {
    final selected = profile(release: true);
    final result = await run(FakeEngine(), selected: selected);
    final events = result.events;
    dropUndeclared(events, selected, 3);
    events.first['catalog'] = selected.catalogForVersion(3);
    events.first['catalog_hash'] = jsonHash(events.first['catalog']);
    for (final record in events.where((e) => e['type'] == 'case')) {
      final id = record['case_id'] as String;
      record['fixture_hash'] = jsonHash(
        selected.caseFixtures(id, catalogVersion: 3),
      );
      if (['C05.thinking', 'C07.tools', 'C02.generate'].contains(id)) {
        record['case_version'] = 1;
        record['status'] = 'NOT_RUN';
      }
    }
    final historical = ValidationReport.parse(
      events.map(jsonEncode).join('\n'),
    );
    expect(historical.problems, isEmpty);
    expect(historical.qualified, false);
    events.firstWhere(
      (e) => e['type'] == 'case' && e['case_id'] == 'C07.tools',
    )['status'] = 'PASS';
    expect(
      ValidationReport.parse(events.map(jsonEncode).join('\n')).problems,
      contains(
        'Unimplemented catalog case cannot claim an executed result: C07.tools',
      ),
    );
  });

  test(
    'first-use timeout preserves deferred initialization attribution',
    () async {
      final result = await run(FakeEngine()..tokenizeTimeout = true);
      final load = result.report.cases.first;
      expect(load['load_scope'], 'public_load_and_readiness');
      expect(load['native_initialization_proven'], false);
      final failed = result.report.cases.singleWhere(
        (c) => c['case_id'] == 'C02.unicode',
      );
      expect(failed['status'], 'ERROR');
      expect(failed['reason'], 'case_timeout');
      expect(
        failed['operation_phase'],
        'tokenize_including_possible_deferred_initialization',
      );
      expect(failed['timeout_ms'], 30);
      expect(failed['elapsed_ms'], greaterThanOrEqualTo(30));
      expect(
        result.report.cases.skip(2).every((c) => c['status'] == 'NOT_RUN'),
        true,
      );
      expect(result.report.qualified, false);

      final success = await run(FakeEngine());
      final unicode = success.report.cases.singleWhere(
        (c) => c['case_id'] == 'C02.unicode',
      );
      expect(unicode['tokenize_call_ms'], isNonNegative);
      expect(unicode['detokenize_call_ms'], isNonNegative);
      expect(
        unicode['tokenize_timing_scope'],
        'public_call_including_possible_deferred_initialization',
      );
    },
  );

  test('report separates missing GPU proof from functional failures', () async {
    final passing = await run(
      FakeEngine()..backendName = 'LiteRT-LM GPU',
      selected: profile(backend: 'gpu'),
    );
    expect(passing.report.assertionsPassed, true);
    expect(passing.report.qualified, false);
    expect(passing.report.qualificationGaps, ['accelerator_evidence_missing']);
    expect((passing.report.toJson()['summary'] as Map)['qualification_gaps'], [
      'accelerator_evidence_missing',
    ]);
    expect(
      passing.report.toHtml(),
      contains('does not by itself establish incompatibility'),
    );

    final failed = await run(FakeEngine()..wrongArithmetic = true);
    expect(failed.report.qualificationGaps, contains('assertion_failure'));
    expect(
      failed.report.qualificationGaps,
      isNot(contains('accelerator_evidence_missing')),
    );

    final complete = await run(
      CountingFakeEngine(),
      selected: profile(release: true),
      environment: {'os': 'android'},
    );
    expect(complete.report.qualificationGaps, isEmpty);
    final broken = await run(FakeEngine()..failOnLoad = 1);
    expect(
      broken.report.qualificationGaps,
      containsAll(['execution_error', 'cases_not_run']),
    );
    expect((await run(FakeEngine())).report.qualificationGaps, isEmpty);
  });

  ValidationProfile focused(List<String> features) =>
      ValidationProfile.fromJson(
        profile().toJson()
          ..['selection'] = 'focused'
          ..['focus_features'] = features,
      );

  test(
    'focused lifecycle runs a second dispose/load/generation cycle',
    () async {
      final engine = FakeEngine();
      final result = await run(engine, selected: focused(['lifecycle']));
      expect(result.report.qualified, true);
      expect(
        engine.loads,
        4,
      ); // Initial, first cycle, invalid-file recovery, second.
      expect(engine.disposeCalls, 3); // Both cycles and final cleanup.
      expect(result.report.cases.last['case_id'], 'C09.reload.second');
      expect(result.report.cases.last['status'], 'PASS');
      expect(
        result.report.cases.map((c) => c['case_id']),
        isNot(contains('C07.tools')),
      );
    },
  );

  test(
    'second-cycle load failure stays visible and cleanup still runs',
    () async {
      final engine = FakeEngine()..failOnLoad = 4;
      final result = await run(engine, selected: focused(['lifecycle']));
      expect(result.report.qualified, false);
      expect(result.report.cases.last['status'], 'ERROR');
      expect(result.report.cases.last['error_type'], 'LlamaModelException');
      expect(engine.disposeCalls, 3);
      expect(result.report.cleanupPassed, true);
    },
  );

  test(
    'focused selection adds only matching obligations to the quick core',
    () async {
      final selected = focused(['streaming', 'tools']);
      expect(selected.caseIds, [
        ...profile().caseIds,
        'C07.tools',
        'C07.tools.auto_text',
        'C10.stop',
        'C11.batching',
      ]);
      expect(selected.focusFeatures, ['streaming', 'tools']);
      final result = await run(FakeEngine(), selected: selected);
      expect(result.report.qualified, true);
      expect(
        result.report.cases
            .where((c) => c['status'] == 'NOT_RUN')
            .map((c) => c['case_id']),
        isEmpty,
      );
      expect(result.report.problems, isEmpty);
    },
  );

  test(
    'focused batching verifies reconstruction, configuration and recovery',
    () async {
      final engine = FakeEngine();
      final result = await run(engine, selected: focused(['batching']));
      final record = result.report.cases.last;
      expect(record['case_id'], 'C11.batching');
      expect(result.report.qualified, true);
      expect(record['case_version'], 2);
      expect((record['batched'] as Map)['chunks'], 32);
      expect((record['control'] as Map)['chunks'], 5);
      expect(
        engine.requests.where(
          (r) => r['batch_tokens'] == 1 && r['batch_bytes'] == 1,
        ),
        hasLength(1),
      );
      expect(record['reconstruction_equal'], true);
      expect(record['configurations_verified'], true);
    },
  );

  for (final fault in [
    'content',
    'thinking',
    'finish',
    'config',
    'incomplete',
    'order',
    'recovery',
  ]) {
    test('batching rejects $fault mismatch', () async {
      final result = await run(
        FakeEngine()..batchingFault = fault,
        selected: focused(['batching']),
      );
      expect(result.report.cases.last['status'], 'FAIL');
      expect(result.report.qualified, false);
      expect(result.report.cleanupPassed, true);
    });
  }

  test(
    'unqualified tool output and NPU defaults remain explicit gaps',
    () async {
      final tool = await run(
        FakeEngine()..batchingFault = 'tools',
        selected: focused(['batching']),
      );
      expect(tool.report.cases.last['status'], 'NOT_RUN');
      expect(tool.report.qualified, false);
      final webData =
          jsonDecode(
                File(
                  'assets/profiles/tiny-gguf-batching.json',
                ).readAsStringSync(),
              )
              as Map<String, dynamic>;
      final web = await run(
        FakeEngine()
          ..isWeb = true
          ..backendName = 'CPU',
        selected: ValidationProfile.fromJson(webData),
      );
      expect(web.report.cases.last['status'], 'NOT_RUN');
      expect(web.report.cases.last['reason'], contains('browser'));
      final data = focused(['batching']).toJson()
        ..['backend'] = 'npu'
        ..remove('inflight_case_timeout_ms');
      for (final native in [false, true]) {
        if (native) data['execution_path'] = 'native_c_api';
        final result = await run(
          FakeEngine()..backendName = 'LiteRT-LM NPU',
          selected: ValidationProfile.fromJson(data),
        );
        expect(result.report.cases.last['status'], 'NOT_RUN');
        expect(
          result.report.cases.last['reason'],
          contains(native ? 'bypasses' : 'sampling'),
        );
      }
    },
  );

  test(
    'LiteRT Web requires both named typed rejections and recovery',
    () async {
      for (final fault in [null, 'wrong_option', 'wrong_error', 'recovery']) {
        final result = await run(
          FakeEngine()
            ..isWeb = true
            ..rejectBatching = true
            ..batchingFault = fault,
          selected: focused(['batching']),
        );
        expect(
          result.report.cases.last['status'],
          fault == null
              ? 'PASS'
              : fault == 'wrong_error'
              ? 'ERROR'
              : 'FAIL',
        );
        if (fault == null) {
          expect(
            (result.report.cases.last['rejected_options'] as List),
            hasLength(2),
          );
          expect(
            result.report.cases.last['coverage'],
            'litert_web_native_option_rejection_and_recovery',
          );
        }
      }
      final ignored = await run(
        FakeEngine()..isWeb = true,
        selected: focused(['batching']),
      );
      expect(ignored.report.cases.last['status'], 'FAIL');
    },
  );

  test(
    'previous schema-2 catalog preserves its original obligations',
    () async {
      final selected = focused(['streaming']);
      final result = await run(FakeEngine(), selected: selected);
      final events = result.events;
      dropUndeclared(events, selected, 1);
      events.first['catalog'] = selected.catalogForVersion(1);
      events.first['catalog_hash'] = jsonHash(events.first['catalog']);
      final batching = events.singleWhere(
        (e) => e['type'] == 'case' && e['case_id'] == 'C11.batching',
      );
      batching['case_version'] = 1;
      batching['fixture_hash'] = jsonHash(
        selected.caseFixtures('C11.batching', catalogVersion: 1),
      );
      batching['status'] = 'NOT_RUN';
      final stop = events.singleWhere(
        (e) => e['type'] == 'case' && e['case_id'] == 'C10.stop',
      );
      stop['case_version'] = 1;
      stop['fixture_hash'] = jsonHash(
        selected.caseFixtures('C10.stop', catalogVersion: 1),
      );
      stop['status'] = 'NOT_RUN';
      final report = ValidationReport.parse(events.map(jsonEncode).join('\n'));
      expect(report.problems, isEmpty);
      expect(report.cases.last['status'], 'NOT_RUN');
      events.first['catalog'] = selected.catalogForVersion(1)
        ..['version'] = 999;
      events.first['catalog_hash'] = jsonHash(events.first['catalog']);
      expect(
        ValidationReport.parse(events.map(jsonEncode).join('\n')).qualified,
        false,
      );
    },
  );

  test(
    'stop marker requires the exact prefix, forwarded control and recovery',
    () async {
      for (final ignored in [false, true]) {
        final engine = FakeEngine()..ignoresStop = ignored;
        final result = await run(engine, selected: focused(['streaming']));
        final record = result.report.cases.singleWhere(
          (c) => c['case_id'] == 'C10.stop',
        );
        expect(record['status'], ignored ? 'FAIL' : 'PASS');
        expect(record['expected_prefix'], 'alpha ');
        expect(
          engine.requests.any(
            (r) =>
                r['stop_sequences'] is List &&
                (r['stop_sequences'] as List).contains('cedar17'),
          ),
          true,
        );
        expect(record['recovery']['content'], isNotEmpty);
      }
    },
  );
  test(
    'readiness guard cannot pass when unloaded generation is accepted',
    () async {
      for (final ignored in [false, true]) {
        final result = await run(
          FakeEngine()..ignoresReadiness = ignored,
          selected: focused(['guards']),
        );
        final record = result.report.cases.singleWhere(
          (c) => c['case_id'] == 'C12.guards',
        );
        expect(record['status'], ignored ? 'FAIL' : 'PASS');
        expect(record['recovery']['content'], isNotEmpty);
        expect(result.report.cleanupPassed, true);
      }
    },
  );
  test(
    'catalog two cannot claim new stop and readiness guard execution',
    () async {
      final selected = profile(release: true);
      final result = await run(FakeEngine(), selected: selected);
      final events = result.events;
      dropUndeclared(events, selected, 2);
      events.first['catalog'] = selected.catalogForVersion(2);
      events.first['catalog_hash'] = jsonHash(events.first['catalog']);
      expect(
        (events.first['catalog']['fixtures'] as Map).containsKey('stop'),
        false,
      );
      final report = ValidationReport.parse(events.map(jsonEncode).join('\n'));
      expect(report.qualified, false);
      expect(
        report.problems,
        contains(
          'Unimplemented catalog case cannot claim an executed result: C10.stop',
        ),
      );
      expect(
        report.problems,
        contains(
          'Unimplemented catalog case cannot claim an executed result: C12.guards',
        ),
      );
    },
  );

  test('batching feature cannot downgrade to old catalog', () async {
    final selected = focused(['batching']);
    expect(() => selected.catalogForVersion(1), throwsFormatException);
  });

  test(
    'catalog three requires guard reload placement without changing old logs',
    () async {
      final data =
          jsonDecode(
                File('assets/profiles/chat-gguf-metal.json').readAsStringSync(),
              )
              as Map<String, dynamic>;
      data['selection'] = 'focused';
      data['focus_features'] = ['guards'];
      final selected = ValidationProfile.fromJson(data);
      final engine = FakeEngine()..backendName = 'Metal';
      final result = await run(engine, selected: selected);
      final cases = result.report.cases;
      const load =
          'load_tensors: offloaded 7/7 layers to GPU\nMTL0 compute buffer size = 64.0 MiB\n';
      final manifest = result.events.first;
      expect(engine.loads, 4);
      expect(inspectPlacement(manifest, cases, load * 4)['verified'], true);
      expect(inspectPlacement(manifest, cases, load * 3)['verified'], false);
      expect(
        inspectPlacement(
          manifest,
          cases.where((c) => c['case_id'] != 'C12.guards').toList(),
          load * 4,
        )['verified'],
        false,
      );
      final old = {...manifest, 'catalog': selected.catalogForVersion(2)};
      expect(
        inspectPlacement(
          old,
          cases.where((c) => c['case_id'] != 'C12.guards').toList(),
          load * 3,
        )['verified'],
        true,
      );
    },
  );

  test(
    'invalid feature selections and fixture overrides fail before execution',
    () {
      for (final patch in <Map<String, dynamic>>[
        {'selection': 'focused'},
        {'selection': 'focused', 'focus_features': []},
        {
          'selection': 'focused',
          'focus_features': ['tools', 'tools'],
        },
        {
          'selection': 'focused',
          'focus_features': ['unknown'],
        },
        {'focus_features': []},
        {
          'focus_features': ['tools'],
        },
        {
          'fixtures': {
            'hello': {'prompt': 3},
          },
        },
        {
          'fixtures': {
            'hello': {'unknown': 'ignored'},
          },
        },
        {
          'fixtures': {
            'unknown': {'prompt': 'ignored'},
          },
        },
      ]) {
        expect(
          () => ValidationProfile.fromJson(profile().toJson()..addAll(patch)),
          throwsFormatException,
        );
      }
    },
  );

  test(
    'catalog records resolved prompts, versions and explicit omissions',
    () async {
      final data = profile().toJson();
      (data['fixtures'] as Map)['hello'] = {'prompt': 'Please answer hello.'};
      final selected = ValidationProfile.fromJson(data);
      final engine = FakeEngine();
      final result = await run(engine, selected: selected);
      expect(result.report.qualified, true);
      final manifest = result.events.first;
      expect(manifest['schema_version'], 3);
      expect(manifest['catalog_hash'], jsonHash(selected.catalog));
      expect((manifest['catalog'] as Map)['fixtures'], selected.fixtures);
      expect(
        engine.requests
            .where((r) => r['prompt'] == 'Please answer hello.')
            .length,
        greaterThan(1),
      );
      final omitted = ((manifest['catalog'] as Map)['cases'] as List)
          .cast<Map>()
          .singleWhere((c) => c['id'] == 'C07.tools');
      expect(omitted['selected'], false);
      expect(omitted['omission_reason'], 'outside_selected_features');
      for (final record in result.report.cases) {
        expect(
          record['case_version'],
          validationCase(record['case_id'] as String).version,
        );
        expect(
          record['fixture_hash'],
          jsonHash(selected.caseFixtures(record['case_id'] as String)),
        );
      }
    },
  );

  test('rehashed catalog edits and missing metadata cannot qualify', () async {
    for (final omit in [false, true]) {
      final result = await run(FakeEngine());
      final manifest = result.events.first;
      if (omit) {
        manifest.remove('catalog');
      } else {
        final catalog = jsonDecode(jsonEncode(manifest['catalog'])) as Map;
        (catalog['fixtures'] as Map)['history']['expected'] =
            'a different code';
        manifest['catalog'] = catalog;
      }
      manifest['catalog_hash'] = jsonHash(manifest['catalog']);
      final report = ValidationReport.parse(
        result.events.map(jsonEncode).join('\n'),
      );
      expect(report.qualified, false);
      expect(
        report.problems,
        contains('Catalog does not match the executable profile'),
      );
    }
  });

  test('case version and fixture identity are independently checked', () async {
    for (final field in ['case_version', 'fixture_hash']) {
      final result = await run(FakeEngine());
      result.events.firstWhere((e) => e['type'] == 'case')[field] =
          field == 'case_version' ? 2 : '0' * 64;
      final report = ValidationReport.parse(
        result.events.map(jsonEncode).join('\n'),
      );
      expect(report.qualified, false);
      expect(
        report.problems,
        contains('Case version or fixture identity mismatch: C01.load'),
      );
    }
  });

  test(
    'legacy quick journals remain readable without invented catalog metadata',
    () async {
      final result = await run(FakeEngine());
      dropUndeclared(result.events, profile(), 0);
      result.events.first
        ..['schema_version'] = 1
        ..remove('catalog')
        ..remove('catalog_hash');
      for (final event in result.events) {
        event
          ..remove('case_version')
          ..remove('fixture_hash');
      }
      final report = ValidationReport.parse(
        result.events.map(jsonEncode).join('\n'),
      );
      expect(report.qualified, true);
      expect(report.manifest.containsKey('catalog'), false);
    },
  );

  test('legacy schema cannot claim unchecked catalog provenance', () async {
    final result = await run(FakeEngine());
    result.events.first['schema_version'] = 1;
    final report = ValidationReport.parse(
      result.events.map(jsonEncode).join('\n'),
    );
    expect(report.qualified, false);
    expect(
      report.problems,
      contains('Catalog metadata requires result schema 2 or later'),
    );
    expect(
      report.toHtml(),
      contains('catalog version: unavailable in legacy journal'),
    );
  });

  test(
    'focused journals cannot downgrade to legacy selection semantics',
    () async {
      final result = await run(FakeEngine(), selected: focused(['lifecycle']));
      result.events.first['schema_version'] = 1;
      final report = ValidationReport.parse(
        result.events.map(jsonEncode).join('\n'),
      );
      expect(report.qualified, false);
      expect(
        report.problems,
        contains('Focused selection requires result schema 2'),
      );
    },
  );

  test('Gemma CPU control locks identity and matches NPU prompt settings', () {
    final selected = ValidationProfile.fromJson(
      jsonDecode(
            File('assets/profiles/gemma3-litert-cpu.json').readAsStringSync(),
          )
          as Map<String, dynamic>,
    );
    expect(selected.backend, 'cpu');
    expect(selected.contextSize, 1280);
    expect(selected.threads, 4);
    expect(selected.maxTokens, 32);
    expect(selected.enableThinking, true);
    expect(selected.effectiveConfig['enable_thinking'], true);
    expect(
      selected.effectiveConfig['sampling_application'],
      'requested_sampler',
    );
    expect(selected.historyControls, true);
    expect(selected.nativeReference, false);
    expect(
      selected.modelHash,
      '1325ae366d31950f137c9c357b9fa89448b176d76998180c08ceaca78bba98be',
    );
    expect(profile().enableThinking, false);
    expect(profile().historyControls, false);
    expect(profile(backend: 'npu').enableThinking, true);
  });

  test(
    'Qwen3.5 LiteRT history uses the reference-qualified numeric secret',
    () async {
      ValidationProfile load(String name) => ValidationProfile.fromJson(
        jsonDecode(File('assets/profiles/$name.json').readAsStringSync())
            as Map<String, dynamic>,
      );
      for (final backend in ['cpu', 'gpu']) {
        final selected = load('qwen35-litert-$backend');
        expect(
          selected.fixtureText('history', 'user'),
          'The secret code is 7391.',
          reason: backend,
        );
        expect(selected.fixtureText('history', 'expected'), '7391');
        for (final field in ['system', 'assistant', 'prompt']) {
          expect(
            selected.fixtureText('history', field),
            (validationFixtures['history'] as Map)[field],
            reason: '$backend $field',
          );
        }
        for (final entry in {
          '7391': 'PASS',
          '17': 'FAIL',
          'cedar17': 'FAIL',
          '739': 'FAIL',
          'The secret code is 7391.': 'FAIL',
        }.entries) {
          final result = await run(
            FakeEngine()
              ..historyOutput = entry.value == 'PASS' ? null : entry.key,
            selected: selected,
          );
          final history = result.report.cases.singleWhere(
            (c) => c['case_id'] == 'C06.history',
          );
          expect(
            history['status'],
            entry.value,
            reason: '$backend ${entry.key}',
          );
        }
      }
      for (final name in [
        'chat-litert-cpu',
        'gemma4-litert-cpu',
        'chat-gguf-cpu',
      ]) {
        expect(
          load(name).fixtureText('history', 'expected'),
          'cedar17',
          reason: name,
        );
      }
    },
  );

  test('Gemma3 q4 profiles use the int4-qualified history fixture', () {
    for (final name in ['gemma3-litert-cpu', 'npu-qualcomm-sm8650']) {
      final gemma = ValidationProfile.fromJson(
        jsonDecode(File('assets/profiles/$name.json').readAsStringSync())
            as Map<String, dynamic>,
      );
      expect(gemma.fixtures['history'], {
        'system': 'Remember the secret code exactly.',
        'user': 'The secret code is K7Q2.',
        'assistant': 'I will remember the code.',
        'prompt': 'What is the secret code? Reply with only the code.',
        'expected': 'K7Q2',
      }, reason: name);
    }
  });

  test('history controls and thinking overrides reject invalid contracts', () {
    for (final patch in <Map<String, dynamic>>[
      {'enable_thinking': 'true'},
      {'history_controls': 1},
      {'history_controls': true, 'backend': 'gpu'},
      {'history_controls': true, 'backend': 'npu'},
      {
        'execution_path': 'native_c_api',
        'backend': 'npu',
        'enable_thinking': false,
      },
    ]) {
      expect(
        () => ValidationProfile.fromJson(profile().toJson()..addAll(patch)),
        throwsFormatException,
      );
    }
  });

  for (final native in [false, true]) {
    test(
      'history controls preserve distinct input and strict oracle: native=$native',
      () async {
        final data = profile(backend: native ? 'npu' : 'cpu').toJson()
          ..['execution_path'] = native ? 'native_c_api' : 'public_api';
        if (!native) data['history_controls'] = true;
        final engine = FakeEngine()
          ..backendName = native
              ? 'LiteRT-LM NPU direct C API'
              : 'LiteRT-LM CPU';
        final result = await run(
          engine,
          selected: ValidationProfile.fromJson(data),
        );
        expect(result.report.cases.length, native ? 12 : 20);
        expect(result.report.assertionsPassed, true);
        final histories = engine.requests
            .where((r) => r['history'] != null)
            .toList();
        expect(histories, hasLength(3));
        final canonical = histories[0]['history'] as List<LlamaChatMessage>;
        expect(canonical.map((m) => m.role.name), [
          'system',
          'user',
          'assistant',
          'user',
        ]);
        expect(canonical.map((m) => m.content), [
          'Remember the secret code exactly.',
          'The secret code is cedar17.',
          'I will remember the code.',
          'What is the secret code? Reply with only the code.',
        ]);
        final literal = histories[1]['history'] as List<LlamaChatMessage>;
        expect(jsonDecode(literal.first.content), {
          'role': 'system',
          'content': [
            {'type': 'text', 'text': canonical.first.content},
          ],
        });
        expect(
          literal.skip(1).map((m) => m.content),
          canonical.skip(1).map((m) => m.content),
        );
        final noSystem = histories[2]['history'] as List<LlamaChatMessage>;
        expect(noSystem.map((m) => m.role.name), ['user', 'assistant', 'user']);
        final combined = engine.requests.singleWhere(
          (r) =>
              r['history'] == null &&
              (r['prompt'] as String).contains('cedar17'),
        );
        expect(combined['prompt'], canonical.map((m) => m.content).join('\n'));

        final failed = await run(
          FakeEngine()
            ..historyOutput = 'cedar18'
            ..backendName = native
                ? 'LiteRT-LM NPU direct C API'
                : 'LiteRT-LM CPU',
          selected: ValidationProfile.fromJson(data),
        );
        expect(failed.report.assertionsPassed, false);
        expect(
          failed.report.cases
              .where((c) => (c['case_id'] as String).startsWith('C06.'))
              .map((c) => c['status']),
          ['FAIL', 'FAIL', 'FAIL', 'FAIL'],
        );
      },
    );
  }

  test('C06 history and its controls ignore capitalization', () async {
    final selected = ValidationProfile.fromJson(
      profile().toJson()..['history_controls'] = true,
    );
    const historyIds = [
      'C06.history',
      'C06.history.public_system_wire',
      'C06.history.no_system',
      'C06.history.combined',
    ];
    for (final id in historyIds) {
      expect(validationCase(id, catalogVersion: 24).version, 1, reason: id);
      expect(validationCase(id, catalogVersion: 25).version, 2, reason: id);
      expect(validationCase(id, catalogVersion: 26).version, 2, reason: id);
    }
    for (final (output, status) in [('Cedar17', 'PASS'), ('cedar18', 'FAIL')]) {
      final result = await run(
        FakeEngine()..historyOutput = output,
        selected: selected,
      );
      for (final id in historyIds) {
        expect(
          result.report.cases.singleWhere((c) => c['case_id'] == id),
          allOf(
            containsPair('status', status),
            containsPair('case_version', 2),
          ),
          reason: '$id with $output',
        );
      }
    }
  });

  test('WebGPU chat profiles load every layer on WebGPU and run only on the '
      'Web host', () async {
    for (final (id, cpu) in [('chat-gguf-webgpu', 'chat-gguf-cpu')]) {
      Map<String, dynamic> read(String id) =>
          jsonDecode(File('assets/profiles/$id.json').readAsStringSync())
              as Map<String, dynamic>;
      final json = read(id);
      expect({...json, 'id': cpu, 'backend': 'cpu'}, read(cpu), reason: id);
      final selected = ValidationProfile.fromJson(json);
      expect(selected.loadParams.preferredBackend, GpuBackend.auto);
      expect(selected.loadParams.gpuLayers, ModelParams.maxGpuLayers);
      expect(selected.requiresAcceleratorProof, true);
      selected.requireRunnable(web: true);
      expect(
        selected.requireRunnable,
        throwsA(isA<LlamaUnsupportedException>()),
        reason: id,
      );
      final directory = Directory.systemTemp.createTempSync('webgpu-native-');
      try {
        await expectLater(
          prepareModel(selected, directory),
          throwsA(
            isA<LlamaUnsupportedException>().having(
              (error) => error.message,
              'message',
              contains('only in the Web validation host'),
            ),
          ),
          reason: id,
        );
        expect(directory.listSync(), isEmpty, reason: id);
      } finally {
        directory.deleteSync();
      }
    }
  });
  test(
    'NPU candidates are locked and reject preparation before any download',
    () async {
      for (final target in ['qualcomm-sm8650', 'tensor-g5']) {
        final selected = ValidationProfile.fromJson(
          jsonDecode(
                File('assets/profiles/npu-$target.json').readAsStringSync(),
              )
              as Map<String, dynamic>,
        );
        expect(selected.backend, 'npu');
        expect(selected.contextSize, 1280);
        expect(selected.requiresAcceleratorProof, true);
        final directory = Directory.systemTemp.createTempSync(
          'npu-no-download-',
        );
        try {
          await expectLater(
            prepareModel(selected, directory),
            throwsA(isA<LlamaUnsupportedException>()),
          );
          expect(directory.listSync(), isEmpty);
        } finally {
          directory.deleteSync();
        }
      }
    },
  );
  test(
    'WASM CPU diagnostics require a CPU-only core and zero GPU layers',
    () async {
      final selected = profile().toJson()
        ..['runtime'] = 'gguf'
        ..remove('inflight_case_timeout_ms');
      final model = Map<String, dynamic>.from(selected['model'] as Map);
      model['filename'] = 'model.gguf';
      model['url'] = (model['url'] as String).replaceAll('.litertlm', '.gguf');
      selected['model'] = model;
      for (final layers in ['0', '1', null]) {
        final engine = FakeEngine()
          ..backendName = 'WASM (Prototype bridge)'
          ..metadata = {
            'llamadart.webgpu.n_gpu_layers': layers,
            'llamadart.webgpu.core_variant': 'wasm32',
          };
        final result = await run(
          engine,
          selected: ValidationProfile.fromJson(selected),
        );
        for (final id in ['C01.load', 'C09.reload', 'C12.recovery']) {
          expect(
            result.report.cases.firstWhere(
              (record) => record['case_id'] == id,
            )['status'],
            layers == '0' ? 'PASS' : 'FAIL',
          );
        }
      }
    },
  );
  test(
    'missing or dirty provenance preserves assertions but cannot qualify',
    () async {
      final result = await run(FakeEngine());
      expect(result.report.assertionsPassed, true);
      for (final key in [
        'source_commit',
        'source_dirty',
        'hook_sha256',
        'litert_tag',
      ]) {
        final events = (jsonDecode(jsonEncode(result.events)) as List)
            .cast<Map>();
        (events.first['environment'] as Map).remove(key);
        final report = ValidationReport.parse(
          events.map(jsonEncode).join('\n'),
        );
        expect(report.assertionsPassed, true);
        expect(report.qualified, false);
        expect(report.toJUnit(), contains('run-integrity'));
        expect(report.provenanceProblems, isNotEmpty);
      }
      (result.events.first['environment'] as Map)['source_dirty'] = true;
      expect(
        ValidationReport.parse(
          result.events.map(jsonEncode).join('\n'),
        ).qualified,
        false,
      );
    },
  );
  test('model preparation must prove the exact locked hash and size', () async {
    final result = await run(FakeEngine());
    expect(result.report.qualified, true);
    final valid = result.events.first['preparation'] as Map;
    for (final preparation in [
      null,
      {},
      {...valid, 'verified': false},
      {...valid, 'sha256': '0' * 64},
      {...valid, 'bytes': 1},
      {...valid, 'bytes': '${valid['bytes']}'},
    ]) {
      final events = (jsonDecode(jsonEncode(result.events)) as List)
          .cast<Map>();
      events.first['preparation'] = preparation;
      final report = ValidationReport.parse(events.map(jsonEncode).join('\n'));
      expect(report.assertionsPassed, true);
      expect(report.qualified, false);
      expect(report.provenanceProblems, contains(contains('model hash')));
    }
  });
  test(
    'desktop payload verification is required even for complete assertions',
    () async {
      final result = await run(FakeEngine());
      final environment = result.events.first['environment'] as Map;
      environment['os'] = 'macos';
      ValidationReport report() =>
          ValidationReport.parse(result.events.map(jsonEncode).join('\n'));
      expect(report().qualified, false);
      environment['runtime_payload_verified'] = true;
      expect(report().qualified, false);
      environment['runtime_bundle_sha256'] = 'a' * 64;
      expect(report().qualified, true);
      environment['runtime_payload_verified'] = false;
      expect(report().qualified, false);
      environment.remove('os');
      environment['platform'] = 'macOS';
      expect(
        report().provenanceProblems,
        contains(contains('Desktop runtime')),
      );
      environment['web'] = true;
      environment['platform'] = 'linux';
      environment['bridge_tag'] = 'fixture-bridge';
      expect(report().provenanceProblems, isEmpty);
    },
  );
  test(
    'CPU backend changes during reload or recovery cannot qualify TPS',
    () async {
      for (final threshold in [2, 3, 4]) {
        final result = await run(
          FakeEngine()..switchAfterLoad = threshold,
          selected: focused(['lifecycle']),
        );
        expect(
          result.report.cases.singleWhere(
            (c) =>
                c['case_id'] ==
                (threshold == 2
                    ? 'C09.reload'
                    : threshold == 3
                    ? 'C12.recovery'
                    : 'C09.reload.second'),
          )['status'],
          'FAIL',
        );
        expect(result.report.qualified, false);
      }
    },
  );

  test(
    'native GPU evidence requires matching backend and all load allocations',
    () {
      final manifest = <String, dynamic>{
        'schema_version': 1,
        'profile':
            (jsonDecode(
                    File(
                      'assets/profiles/tiny-gguf-cpu.json',
                    ).readAsStringSync(),
                  )
                  as Map<String, dynamic>)
              ..['backend'] = 'metal',
        'accelerator_evidence_required': true,
      };
      final cases = <Map<String, dynamic>>[
        {
          'case_id': 'C01.load',
          'status': 'PASS',
          'diagnostics': {'backend_name': 'Metal'},
        },
        {
          'case_id': 'C09.reload',
          'status': 'PASS',
          'diagnostics': {'backend_name': 'Metal'},
        },
        {
          'case_id': 'C12.recovery',
          'status': 'PASS',
          'diagnostics': {'backend_name': 'Metal'},
        },
      ];
      const load =
          'load_tensors: offloaded 7/7 layers to GPU\nsched_reserve: MTL0 compute buffer size = 63.62 MiB\n';
      expect(inspectPlacement(manifest, cases, load * 3)['verified'], true);
      expect(inspectPlacement(manifest, cases, load * 2)['verified'], false);
      expect(
        inspectPlacement(
          manifest,
          cases,
          load.replaceAll('7/7', '0/7') * 3,
        )['verified'],
        false,
      );
      expect(
        inspectPlacement(
          manifest,
          cases,
          load.replaceAll('MTL0', 'CPU') * 3,
        )['verified'],
        false,
      );
      expect(
        inspectPlacement(manifest, cases, 'GPU found: Metal')['verified'],
        false,
      );
      cases.first['diagnostics'] = {'backend_name': 'CPU'};
      expect(inspectPlacement(manifest, cases, load * 3)['verified'], false);
    },
  );

  test('software Vulkan cannot qualify despite positive offload records', () {
    final profile =
        jsonDecode(
              File('assets/profiles/tiny-gguf-cpu.json').readAsStringSync(),
            )
            as Map<String, dynamic>;
    profile['backend'] = 'vulkan';
    final manifest = <String, dynamic>{'schema_version': 1, 'profile': profile};
    final cases = [
      for (final id in ['C01.load', 'C09.reload', 'C12.recovery'])
        <String, dynamic>{
          'case_id': id,
          'status': 'PASS',
          'diagnostics': {'backend_name': 'Vulkan0'},
        },
    ];
    final allocations =
        'load_tensors: offloaded 7/7 layers to GPU\n'
            'Vulkan0 compute buffer size = 64.0 MiB\n' *
        3;
    final hardware = 'ggml_vulkan: 0 = NVIDIA L4\n$allocations';
    expect(inspectPlacement(manifest, cases, hardware)['verified'], true);
    String selected(String name, {int index = 0, int free = 21831}) =>
        'llama_prepare_model_devices: using device Vulkan$index '
        '($name) (0000:00:03.0) - $free MiB free\n';
    final selectedHardware = selected('NVIDIA L4');
    for (final valid in [
      '$selectedHardware$allocations',
      '${selected('NVIDIA L4', free: 21760)}$selectedHardware$allocations',
      '$selectedHardware$hardware',
      'ggml_vulkan: 0 = NVIDIA L4 (NVIDIA) | uma: 0\n'
          '$selectedHardware$allocations',
      '${selected('Intel(R) Arc(TM) A770')}$allocations',
    ]) {
      expect(inspectPlacement(manifest, cases, valid)['verified'], true);
    }
    for (final invalid in [
      allocations,
      'ggml_vulkan: 1 = NVIDIA L4\n$allocations',
      'ggml_vulkan: 0 = unknown device\n$allocations',
      'ggml_vulkan: 0 = Intel CPU\n$allocations',
      '$hardware\nggml_vulkan: 0 = AMD Radeon',
      '${selected('AMD Radeon')}$hardware',
      '${selected('NVIDIA L4', index: 1)}$allocations',
      '${selected('Intel CPU')}$allocations',
      '${selected('NVIDIA virtual device')}$allocations',
      '${selected('NVIDIA L4 | virtual device')}$allocations',
      'ggml_vulkan: 0 = NVIDIA L4 | virtual device\n$allocations',
      'ggml_vulkan: 0 = NVIDIA L4 | CPU\n$allocations',
      'ggml_vulkan: 0 = NVIDIA L4 | software\n$allocations',
      '${selected('unknown device')}$allocations',
      '${selected('NVIDIA (L4')}$allocations',
      '${selectedHardware.replaceFirst(' MiB free', '')}$allocations',
      'unrecognized: $selectedHardware$allocations',
      '$selectedHardware${allocations.replaceFirst('7/7', '0/7')}',
      '$selectedHardware${allocations.replaceFirst('64.0', '0.0')}',
      '$selectedHardware$allocations$allocations',
    ]) {
      expect(inspectPlacement(manifest, cases, invalid)['verified'], false);
    }
    for (final device in [
      'llvmpipe (LLVM 20.1.2, 256 bits)',
      'Lavapipe',
      'SwiftShader Device',
      'Microsoft Basic Render Driver',
      'Software Rasterizer',
    ]) {
      final result = inspectPlacement(
        manifest,
        cases,
        'ggml_vulkan: 0 = $device\n$allocations',
      );
      expect(result['verified'], false, reason: device);
      expect(result['reason'], contains('software Vulkan'));
      expect(
        inspectPlacement(
          manifest,
          cases,
          '${selected(device)}$allocations',
        )['verified'],
        false,
      );
      // Mixed inventory cannot identify which physical device executed work.
      expect(
        inspectPlacement(manifest, cases, '$hardware\n$device')['verified'],
        false,
      );
    }
    profile['backend'] = 'cpu';
    expect(inspectPlacement(manifest, cases, 'llvmpipe')['required'], false);
  });

  test('Android Vulkan identity accepts the unknown id of a captured run', () {
    const fixtures = 'test/fixtures/android_stderr';
    final events = [
      for (final line in File(
        '$fixtures/pixel9pro-tiny-gguf-vulkan.events.jsonl',
      ).readAsLinesSync())
        if (line.trim().isNotEmpty) jsonDecode(line) as Map<String, dynamic>,
    ];
    final manifest = events.first;
    final cases = [
      for (final event in events)
        if (event['type'] == 'case') event,
    ];
    final log = File(
      '$fixtures/pixel9pro-tiny-gguf-vulkan.stderr.txt',
    ).readAsStringSync();
    final placement = inspectPlacement(manifest, cases, log);
    expect(placement['verified'], true, reason: '${placement['reason']}');
    expect(placement['expected_loads'], 3);
    expect(placement['offload_records'], hasLength(3));
    expect(placement['compute_records'], hasLength(3));

    String replaceFirst(String from, String to) {
      expect(log, contains(from));
      return log.replaceFirst(from, to);
    }

    for (final invalid in [
      log.replaceAll('(unknown id)', '(not an id)'),
      log.replaceAll('Mali-G715', 'SwiftShader Device'),
      replaceFirst(
        'using device Vulkan0 (Mali-G715)',
        'using device Vulkan0 (Adreno (TM) 750)',
      ),
      replaceFirst('7/7', '0/7'),
      log.replaceAll('Mali-G715', 'Mali CPU'),
    ]) {
      expect(inspectPlacement(manifest, cases, invalid)['verified'], false);
    }
    expect(
      inspectPlacement(
        manifest,
        cases,
        log.replaceAll('Mali-G715', 'SwiftShader Device'),
      )['reason'],
      contains('software Vulkan'),
    );
  });

  test('iOS Metal identity accepts the unknown id of a captured run', () {
    const fixtures = 'test/fixtures/ios_stderr';
    final journal = File(
      '$fixtures/iphone17pro-tiny-gguf-metal.events.jsonl',
    ).readAsStringSync();
    final log = File(
      '$fixtures/iphone17pro-tiny-gguf-metal.stderr.txt',
    ).readAsStringSync();
    final report = ValidationReport.parse(journal, nativeLog: log);
    expect(report.qualified, true, reason: '${report.problems}');
    expect(report.acceleratorVerified, true, reason: '${report.placement}');
    expect(report.placement['expected_loads'], 3);
    expect(report.placement['offload_records'], hasLength(3));
    expect(report.placement['compute_records'], hasLength(3));

    final missing = ValidationReport.parse(journal);
    expect(missing.acceleratorVerified, false);
    expect(missing.qualified, false);
    for (final invalid in [
      log.replaceAll('7/7', '0/7'),
      log.replaceAll('MTL0', 'CPU'),
    ]) {
      expect(
        ValidationReport.parse(journal, nativeLog: invalid).acceleratorVerified,
        false,
      );
    }
  });

  for (final selection in ['focused', 'release']) {
    test('$selection GPU proof includes every selected reload', () {
      final data =
          jsonDecode(
                File('assets/profiles/tiny-gguf-cpu.json').readAsStringSync(),
              )
              as Map<String, dynamic>;
      data['backend'] = 'metal';
      data['selection'] = selection;
      if (selection == 'focused') data['focus_features'] = ['lifecycle'];
      final manifest = <String, dynamic>{
        'schema_version': 2,
        'profile': data,
        // A producer cannot waive the fourth load by omitting it here.
        'case_ids': ['C01.load', 'C09.reload', 'C12.recovery'],
        'accelerator_evidence_required': false,
      };
      final cases = <Map<String, dynamic>>[
        for (final id in [
          'C01.load',
          'C09.reload',
          'C12.recovery',
          'C09.reload.second',
        ])
          {
            'case_id': id,
            'status': 'PASS',
            'diagnostics': {'backend_name': 'Metal'},
          },
      ];
      const load =
          'load_tensors: offloaded 7/7 layers to GPU\nsched_reserve: MTL0 compute buffer size = 63.62 MiB\n';
      final proof = inspectPlacement(manifest, cases, load * 4);
      expect(proof['verified'], true);
      expect(proof['expected_loads'], 4);
      expect(inspectPlacement(manifest, cases, load * 3)['verified'], false);
      expect(
        inspectPlacement(
          manifest,
          cases.take(3).toList(),
          load * 4,
        )['verified'],
        false,
      );
      expect(
        inspectPlacement(manifest, [
          ...cases.take(3),
          cases.first,
        ], load * 4)['verified'],
        false,
      );
      cases.last['diagnostics'] = {'backend_name': 'CPU'};
      expect(inspectPlacement(manifest, cases, load * 4)['verified'], false);
      cases.last['diagnostics'] = {'backend_name': 'Metal'};
      cases.last['status'] = 'FAIL';
      expect(inspectPlacement(manifest, cases, load * 4)['verified'], false);
    });
  }

  test(
    'late timed-out reload cannot start more inference after cleanup',
    () async {
      final paused = Completer<void>();
      final engine = FakeEngine()..pauseReload = paused;
      final result = await run(engine);
      final generated = engine.generated;
      expect(result.report.cleanupPassed, false);
      paused.complete();
      await Future<void>.delayed(Duration.zero);
      expect(engine.generated, generated);
      expect(engine.loads, 2);
    },
  );
  test('explicit CPU case rejects accelerator diagnostics', () async {
    final result = await run(FakeEngine()..backendName = 'Metal');
    expect(result.report.cases.first['status'], 'FAIL');
    expect(result.report.qualified, false);
  });

  test(
    'ignored cancellation cannot pass the cancellation obligation',
    () async {
      final result = await run(FakeEngine()..ignoresCancellation = true);
      expect(
        result.report.cases.singleWhere(
          (c) => c['case_id'] == 'C08.cancel',
        )['status'],
        'NOT_RUN',
      );
      expect(result.report.qualified, false);
    },
  );
  test('journal sink failure still disposes the engine', () async {
    final engine = FakeEngine();
    await expectLater(
      ValidationRunner(
        profile: profile(),
        engine: engine,
        emit: (_) async => throw StateError('disk full'),
      ).run('model', runId: 'test', environment: {}),
      throwsStateError,
    );
    expect(engine.disposed, true);
  });
  test('validated profile cannot be mutated through nested JSON', () {
    final selected = profile();
    expect(() => selected.model['sha256'] = 'changed', throwsUnsupportedError);
  });

  test('rejects floating or unchecked model inputs', () {
    for (final field in ['revision', 'sha256']) {
      final json = profile().toJson();
      (json['model'] as Map)[field] = 'main';
      expect(() => ValidationProfile.fromJson(json), throwsFormatException);
    }
  });
  test('canonical identity is independent of JSON key order', () {
    expect(jsonHash({'b': 2, 'a': 1}), jsonHash({'a': 1, 'b': 2}));
  });
  test('one warmup and three measured samples; lifecycle loads only', () async {
    final engine = FakeEngine();
    final result = await run(engine);
    expect(result.report.qualified, isTrue);
    expect(result.report.samples, hasLength(3));
    expect(engine.loads, 3);
    expect(engine.disposed, isTrue);
  });
  test('semantic failure preserves output and still measures TPS', () async {
    final result = await run(FakeEngine()..wrongArithmetic = true);
    final failure = result.report.cases.singleWhere(
      (c) => c['case_id'] == 'C04.arithmetic',
    );
    expect(failure['status'], 'FAIL');
    expect(failure['content'], '2');
    expect(result.report.samples, hasLength(3));
    expect(result.report.assertionsPassed, isFalse);
  });
  test('Qwen3 LiteRT arithmetic oracle accepts only the correct sum', () {
    for (final backend in ['cpu', 'gpu']) {
      final litert = ValidationProfile.fromJson(
        jsonDecode(
              File(
                'assets/profiles/chat-litert-$backend.json',
              ).readAsStringSync(),
            )
            as Map<String, dynamic>,
      );
      expect(
        litert.fixtureText('arithmetic', 'prompt'),
        'What is 3 + 4? Reply with only the number.',
      );
      final oracle = RegExp(litert.fixtureText('arithmetic', 'regex'));
      for (final output in ['7', '7.', '3 + 4 = 7']) {
        expect(oracle.hasMatch(output), isTrue, reason: output);
      }
      for (final output in ['2', '4', '17', '3 + 4 = 8', '7 + 3 = 10']) {
        expect(oracle.hasMatch(output), isFalse, reason: output);
      }
    }
  });
  group('cleanup timeout', () {
    ValidationProfile litertGpu({int? cleanupTimeoutMs}) {
      final json = profile(backend: 'gpu').toJson();
      if (cleanupTimeoutMs != null) {
        json['cleanup_timeout_ms'] = cleanupTimeoutMs;
      }
      return ValidationProfile.fromJson(json);
    }

    Map<String, dynamic> cleanupEvent(
      ValidationProfile selected,
      Duration disposeDelay,
    ) {
      final events = <Map<String, dynamic>>[];
      fakeAsync((clock) {
        final engine = FakeEngine()
          ..backendName = 'LiteRT-LM GPU'
          ..disposeDelay = disposeDelay;
        final runner = ValidationRunner(
          profile: selected,
          engine: engine,
          emit: (event) async => events.add(event),
        );
        unawaited(
          runner.run('model.litertlm', runId: 'test-run', environment: {}),
        );
        clock.elapse(const Duration(minutes: 30));
      });
      return events.singleWhere((event) => event['type'] == 'cleanup');
    }

    test('override lets a slow dispose pass and journals elapsed_ms', () {
      final cleanup = cleanupEvent(
        litertGpu(cleanupTimeoutMs: 30000),
        const Duration(milliseconds: 10500),
      );
      expect(cleanup['status'], 'PASS');
      expect(cleanup['elapsed_ms'], isA<int>());
      expect(cleanup, isNot(contains('timeout_ms')));
    });

    test('default bound stays 10 s', () {
      final cleanup = cleanupEvent(
        litertGpu(),
        const Duration(milliseconds: 10500),
      );
      expect(cleanup['status'], 'ERROR');
      expect(cleanup['timeout_ms'], 10000);
    });

    test('override is still enforced', () {
      final cleanup = cleanupEvent(
        litertGpu(cleanupTimeoutMs: 30000),
        const Duration(seconds: 31),
      );
      expect(cleanup['status'], 'ERROR');
      expect(cleanup['timeout_ms'], 30000);
    });

    test('accessor and out-of-contract values', () {
      expect(
        litertGpu(cleanupTimeoutMs: 30000).cleanupTimeout,
        const Duration(seconds: 30),
      );
      expect(litertGpu().cleanupTimeout, isNull);
      for (final patch in <Map<String, dynamic>>[
        {'backend': 'gpu', 'cleanup_timeout_ms': '30000'},
        {'backend': 'gpu', 'cleanup_timeout_ms': 9999},
        {'backend': 'gpu', 'cleanup_timeout_ms': 60001},
        {'backend': 'cpu', 'cleanup_timeout_ms': 30000},
        {'backend': 'npu', 'cleanup_timeout_ms': 30000},
      ]) {
        expect(
          () => ValidationProfile.fromJson(profile().toJson()..addAll(patch)),
          throwsFormatException,
          reason: '$patch',
        );
      }
      final gguf =
          jsonDecode(
                  File('assets/profiles/chat-gguf-cpu.json').readAsStringSync(),
                )
                as Map<String, dynamic>
            ..['cleanup_timeout_ms'] = 30000;
      expect(() => ValidationProfile.fromJson(gguf), throwsFormatException);
    });
  });

  test('engine create deadline override rejects invalid contracts', () {
    for (final patch in <Map<String, dynamic>>[
      {'backend': 'gpu', 'engine_create_case_timeout_ms': '120000'},
      {'backend': 'gpu', 'engine_create_case_timeout_ms': 59999},
      {'backend': 'gpu', 'engine_create_case_timeout_ms': 300001},
      {'backend': 'cpu', 'engine_create_case_timeout_ms': '120000'},
      {'backend': 'cpu', 'engine_create_case_timeout_ms': 59999},
      {'backend': 'cpu', 'engine_create_case_timeout_ms': 300001},
      {'backend': 'npu', 'engine_create_case_timeout_ms': 120000},
    ]) {
      expect(
        () => ValidationProfile.fromJson(profile().toJson()..addAll(patch)),
        throwsFormatException,
      );
    }
    final gguf =
        jsonDecode(
                File('assets/profiles/chat-gguf-cpu.json').readAsStringSync(),
              )
              as Map<String, dynamic>
          ..['engine_create_case_timeout_ms'] = 120000;
    expect(() => ValidationProfile.fromJson(gguf), throwsFormatException);
  });

  test('engine create deadline override accepts the 300 s ceiling', () {
    for (final backend in ['cpu', 'gpu']) {
      final selected = ValidationProfile.fromJson(
        profile(backend: backend).toJson()
          ..['engine_create_case_timeout_ms'] = 300000,
      );
      final runner = ValidationRunner(
        profile: selected,
        engine: FakeEngine(),
        emit: (_) async {},
      );
      expect(
        runner.caseDeadline('C09.reload'),
        const Duration(seconds: 300),
        reason: backend,
      );
      expect(
        runner.caseDeadline('C03.raw'),
        const Duration(seconds: 60),
        reason: backend,
      );
    }
  });

  test('in-flight deadline override rejects invalid contracts', () {
    for (final patch in <Map<String, dynamic>>[
      {'inflight_case_timeout_ms': '120000'},
      {'inflight_case_timeout_ms': 59999},
      {'inflight_case_timeout_ms': 180001},
      {'backend': 'gpu', 'inflight_case_timeout_ms': 120000},
      {'backend': 'npu', 'inflight_case_timeout_ms': 120000},
    ]) {
      expect(
        () => ValidationProfile.fromJson(profile().toJson()..addAll(patch)),
        throwsFormatException,
        reason: '$patch',
      );
    }
    for (final id in [
      'chat-gguf-cpu',
      'gemma4-gguf-metal',
      'gemma4-gguf-cuda',
    ]) {
      final data =
          jsonDecode(File('assets/profiles/$id.json').readAsStringSync())
              as Map<String, dynamic>;
      expect(
        () => ValidationProfile.fromJson(
          data..['inflight_case_timeout_ms'] = 120000,
        ),
        throwsFormatException,
        reason: id,
      );
    }
    final vulkan =
        jsonDecode(
              File(
                'assets/profiles/gemma4-gguf-vulkan.json',
              ).readAsStringSync(),
            )
            as Map<String, dynamic>;
    for (final value in [59999, 180001, '120000']) {
      expect(
        () => ValidationProfile.fromJson(
          vulkan..['inflight_case_timeout_ms'] = value,
        ),
        throwsFormatException,
        reason: 'GGUF Vulkan $value',
      );
    }
  });

  test('GGUF Vulkan accepts the in-flight deadline bounds', () {
    final data =
        jsonDecode(
              File(
                'assets/profiles/gemma4-gguf-vulkan.json',
              ).readAsStringSync(),
            )
            as Map<String, dynamic>;
    for (final value in [60000, 120000, 180000]) {
      final selected = ValidationProfile.fromJson(
        data..['inflight_case_timeout_ms'] = value,
      );
      expect(selected.inflightCaseTimeout, Duration(milliseconds: value));
    }
  });

  group('Gemma 4 Vulkan cancellation deadline', () {
    Map<String, Map<String, dynamic>> runWithDelays({
      required bool useOverride,
      required List<Duration> cancelDelays,
    }) {
      final data =
          jsonDecode(
                File(
                  'assets/profiles/gemma4-gguf-vulkan.json',
                ).readAsStringSync(),
              )
              as Map<String, dynamic>;
      if (!useOverride) data.remove('inflight_case_timeout_ms');
      final selected = ValidationProfile.fromJson(data);
      final engine = FakeEngine()..backendName = 'Vulkan';
      return fakeAsync((clock) {
        final cases = <String, Map<String, dynamic>>{};
        var finished = false;
        final runner = ValidationRunner(
          profile: selected,
          engine: engine,
          emit: (event) async {
            final id = event['case_id'];
            if (event['type'] == 'case_start') {
              engine.generationDelays = switch (id) {
                'C08.cancel' => cancelDelays.iterator,
                'C08.overlap' => [const Duration(seconds: 65)].iterator,
                _ => null,
              };
            }
            if (event['type'] == 'case') cases[id as String] = event;
          },
        );
        unawaited(
          runner.run('model.gguf', runId: 'test-run', environment: {}).then((
            _,
          ) {
            finished = true;
          }),
        );
        clock.elapse(const Duration(minutes: 6));
        expect(finished, isTrue);
        return cases;
      });
    }

    for (final (phase, seconds, hasControl, hasCancelled) in [
      ('cancel_control', [61], false, false),
      ('cancel_inflight', [45, 20], true, false),
      ('cancel_recovery', [20, 20, 21], true, true),
    ]) {
      test('journals $phase and completed timings at the base timeout', () {
        final cases = runWithDelays(
          useOverride: false,
          cancelDelays: seconds
              .map((value) => Duration(seconds: value))
              .toList(),
        );
        final result = cases['C08.cancel']!;
        expect(result['status'], 'ERROR');
        expect(result['reason'], 'case_timeout');
        expect(result['timeout_ms'], 60000);
        expect(result['operation_phase'], phase);
        if (hasControl) {
          expect(
            result,
            containsPair(
              'uncancelled_control',
              containsPair('metrics', containsPair('wall_ms', 16)),
            ),
          );
        } else {
          expect(result, isNot(contains('uncancelled_control')));
        }
        if (hasCancelled) {
          expect(
            result,
            containsPair('cancelled', containsPair('cancel_to_done_ms', 1)),
          );
        } else {
          expect(result, isNot(contains('cancelled')));
        }
      });
    }

    test('shipped override passes slow cancel and overlap cases', () {
      final cases = runWithDelays(
        useOverride: true,
        cancelDelays: [
          const Duration(seconds: 45),
          const Duration(seconds: 20),
        ],
      );
      for (final id in ['C08.cancel', 'C08.overlap']) {
        expect(cases[id]!['status'], 'PASS', reason: '$id ${cases[id]}');
      }
    });
  });

  test('in-flight deadline override bounds only the control cases', () async {
    ValidationProfile litert({int? inflight}) {
      final json = profile().toJson()..remove('inflight_case_timeout_ms');
      if (inflight != null) json['inflight_case_timeout_ms'] = inflight;
      return ValidationProfile.fromJson(json);
    }

    Future<Map<String, Map<String, dynamic>>> inflightCases(
      ValidationProfile selected,
      FakeEngine engine,
    ) async {
      final result = await run(engine, selected: selected);
      return {
        for (final c in result.report.cases)
          if ((c['case_id'] as String).startsWith('C08.') ||
              c['case_id'] == 'C03.raw')
            c['case_id'] as String: c,
      };
    }

    final base = await inflightCases(
      litert(),
      FakeEngine()..controlDelay = const Duration(milliseconds: 120),
    );
    expect(base['C08.cancel']!['reason'], 'case_timeout');
    expect(base['C08.cancel']!['timeout_ms'], 30);

    final extended = await inflightCases(
      litert(inflight: 60000),
      FakeEngine()..controlDelay = const Duration(milliseconds: 120),
    );
    for (final id in ['C08.cancel', 'C08.overlap']) {
      expect(extended[id]!['reason'], isNot('case_timeout'), reason: id);
      expect(extended[id]!['status'], 'PASS', reason: id);
    }

    final hung = await inflightCases(
      litert(inflight: 60000),
      FakeEngine()..timeout = true,
    );
    expect(hung['C03.raw']!['reason'], 'case_timeout');
    expect(hung['C03.raw']!['timeout_ms'], 30);

    final runner = ValidationRunner(
      profile: ValidationProfile.fromJson(
        litert(inflight: 90000).toJson()
          ..['engine_create_case_timeout_ms'] = 120000,
      ),
      engine: FakeEngine(),
      emit: (_) async {},
      caseTimeout: const Duration(milliseconds: 30),
    );
    expect(
      runner.caseDeadline('C08.cancel.early'),
      const Duration(milliseconds: 30),
    );
    expect(
      runner.caseDeadline('C08.cancel.restart'),
      const Duration(milliseconds: 30),
    );
    expect(runner.caseDeadline('C08.overlap'), const Duration(seconds: 90));
    expect(
      runner.caseDeadline('C08.overlap', firstUse: true),
      const Duration(seconds: 120),
    );
  });

  test('engine create deadline override is accepted for LiteRT CPU', () {
    final cpu = ValidationProfile.fromJson(
      profile().toJson()..['engine_create_case_timeout_ms'] = 90000,
    );
    expect(cpu.engineCreateCaseTimeout, const Duration(seconds: 90));
    final runner = ValidationRunner(
      profile: cpu,
      engine: FakeEngine(),
      emit: (_) async {},
    );
    expect(runner.caseDeadline('C09.reload'), const Duration(seconds: 90));
    expect(runner.caseDeadline('C03.raw'), const Duration(seconds: 60));
  });

  test(
    'Gemma 4 browser load honors the engine create deadline and GGUF size hint',
    () {
      for (final id in ['gemma4-gguf-webgpu', 'gemma4-litert-web-gpu']) {
        final data =
            jsonDecode(File('assets/profiles/$id.json').readAsStringSync())
                as Map<String, dynamic>;
        final profile = ValidationProfile.fromJson(
          data..['engine_create_case_timeout_ms'] = 120000,
        );
        final runner = ValidationRunner(
          profile: profile,
          engine: FakeEngine()..isWeb = true,
          emit: (_) async {},
        );
        for (final load in ['C01.load', 'C09.reload', 'C12.recovery']) {
          expect(
            runner.caseDeadline(load),
            const Duration(seconds: 120),
            reason: '$id $load',
          );
        }
        expect(runner.caseDeadline('C06.history'), const Duration(seconds: 60));
        if (id == 'gemma4-gguf-webgpu') {
          expect(profile.loadParams.modelBytesHint, 3043932288);
        }
      }
    },
  );

  test('only measured profiles extend case deadlines', () {
    const measured = {
      'qwen35-litert-gpu': Duration(seconds: 300),
      'qwen35-litert-cpu': Duration(seconds: 180),
      'qwen3vl-gguf-webgpu': Duration(seconds: 180),
      'gemma4-gguf-webgpu': Duration(seconds: 60),
    };
    const measuredInflight = {
      'chat-litert-cpu': Duration(seconds: 120),
      'chat-litert-cpu-unicode': Duration(seconds: 120),
      'gemma4-gguf-vulkan': Duration(seconds: 180),
    };
    for (final file in Directory(
      'assets/profiles',
    ).listSync().whereType<File>()) {
      final selected = ValidationProfile.fromJson(
        jsonDecode(file.readAsStringSync()) as Map<String, dynamic>,
      );
      final extended = measured[selected.id];
      final inflight = measuredInflight[selected.id];
      expect(selected.engineCreateCaseTimeout, extended, reason: selected.id);
      expect(selected.inflightCaseTimeout, inflight, reason: selected.id);
      final runner = ValidationRunner(
        profile: selected,
        engine: FakeEngine(),
        emit: (_) async {},
      );
      for (final id in selected.caseIds) {
        expect(
          runner.caseDeadline(id),
          selected.isEmbedding ||
                  (selected.isTextEmbedding && id == 'X02.matryoshka')
              ? const Duration(seconds: 300)
              : selected.isMultimodalChat && id.startsWith('V')
              ? const Duration(minutes: 3)
              : selected.isDesktopVideo && id.startsWith('Y')
              ? const Duration(minutes: 3)
              : selected.focusFeatures.any(litertRoutingFeatures.contains) &&
                    id.startsWith('R')
              ? const Duration(milliseconds: litertRoutingCaseTimeoutMs)
              : extended != null &&
                    (ValidationRunner.engineReloadCaseIds.contains(id) ||
                        (id == 'C01.load' &&
                            (selected.isWebPackProfile ||
                                selected.backend == 'webgpu')))
              ? extended
              : inflight != null &&
                    validationCase(id).fixtures.contains('inflight')
              ? inflight
              : const Duration(seconds: 60),
          reason: '${selected.id} $id',
        );
      }
      expect(
        runner.caseDeadline('C02.unicode', firstUse: true),
        selected.isEmbedding
            ? const Duration(seconds: 300)
            : extended ?? const Duration(seconds: 60),
        reason: selected.id,
      );
    }
  });

  test('engine create deadline override leaves other cases bounded', () async {
    Future<Map<String, dynamic>> reload(ValidationProfile selected) async {
      final paused = Completer<void>();
      final engine = FakeEngine()..pauseReload = paused;
      Timer(const Duration(milliseconds: 120), paused.complete);
      final result = await run(engine, selected: selected);
      return result.report.cases.singleWhere(
        (c) => c['case_id'] == 'C09.reload',
      );
    }

    final base = await reload(profile(backend: 'gpu'));
    expect(base['reason'], 'case_timeout');
    expect(base['timeout_ms'], 30);

    final extended = await reload(
      ValidationProfile.fromJson(
        profile(backend: 'gpu').toJson()
          ..['engine_create_case_timeout_ms'] = 60000,
      ),
    );
    expect(extended['reason'], isNot('case_timeout'));
    expect(extended['status'], isNot('ERROR'));

    Future<Map<String, dynamic>> firstUse(ValidationProfile selected) async {
      final result = await run(
        FakeEngine()..tokenizeDelay = const Duration(milliseconds: 120),
        selected: selected,
      );
      return result.report.cases.singleWhere(
        (c) => c['case_id'] == 'C02.unicode',
      );
    }

    expect((await firstUse(profile(backend: 'gpu')))['reason'], 'case_timeout');
    expect(
      (await firstUse(
        ValidationProfile.fromJson(
          profile(backend: 'gpu').toJson()
            ..['engine_create_case_timeout_ms'] = 60000,
        ),
      ))['status'],
      'PASS',
    );

    final hung = await run(
      FakeEngine()..timeout = true,
      selected: ValidationProfile.fromJson(
        profile(backend: 'gpu').toJson()
          ..['engine_create_case_timeout_ms'] = 60000,
      ),
    );
    final raw = hung.report.cases.singleWhere((c) => c['case_id'] == 'C03.raw');
    expect(raw['reason'], 'case_timeout');
    expect(raw['timeout_ms'], 30);
  });

  test(
    'timeout cancels and prevents overlapping subsequent inference',
    () async {
      final engine = FakeEngine()..timeout = true;
      final result = await run(engine);
      expect(engine.generated, 1);
      expect(engine.cancelled, isTrue);
      expect(engine.disposed, isTrue);
      expect(result.report.assertionsPassed, isFalse);
      expect(
        result.report.cases.where((c) => c['status'] == 'NOT_RUN'),
        isNotEmpty,
      );
    },
  );
  test('cleanup failure cannot produce a passing report', () async {
    final result = await run(FakeEngine()..cleanupFails = true);
    expect(result.report.qualified, isFalse);
    expect(result.report.toJUnit(), contains('run-integrity'));
  });
  test(
    'GPU preference and reported layers are not accelerator proof',
    () async {
      final result = await run(FakeEngine(), selected: profile(backend: 'gpu'));
      expect(result.report.assertionsPassed, isTrue);
      expect(result.report.qualified, isFalse);
      expect(result.report.toHtml(), contains('unverified'));
    },
  );
  test('release selection executes every implemented obligation', () async {
    final result = await run(
      CountingFakeEngine(),
      selected: profile(release: true),
      environment: {'os': 'android'},
    );
    expect(result.report.qualified, isTrue);
    expect(
      result.report.cases.singleWhere(
        (c) => c['case_id'] == 'C07.tools',
      )['status'],
      'PASS',
    );
  });
  test(
    'removing an obligation and its inventory entry cannot qualify',
    () async {
      final result = await run(FakeEngine());
      final events = result.events;
      (events.first['case_ids'] as List).remove('C06.history');
      events.removeWhere((event) => event['case_id'] == 'C06.history');
      for (var index = 1; index < events.length; index++) {
        events[index]['sequence'] = index - 1;
      }
      final report = ValidationReport.parse(events.map(jsonEncode).join('\n'));
      expect(report.qualified, false);
      expect(
        report.problems,
        contains('Case inventory does not match the profile'),
      );
      expect(
        report.cases.singleWhere(
          (c) => c['case_id'] == 'C06.history',
        )['status'],
        'NOT_RUN',
      );
    },
  );
  test('rehashed configuration must match the executable profile', () async {
    final result = await run(FakeEngine());
    final manifest = result.events.first;
    (manifest['effective_config'] as Map)['temperature'] = 0.8;
    manifest['config_hash'] = jsonHash(manifest['effective_config']);
    final report = ValidationReport.parse(
      result.events.map(jsonEncode).join('\n'),
    );
    expect(report.qualified, false);
    expect(
      report.problems,
      contains('Effective configuration does not match the profile'),
    );
  });
  test('report rejects a self-hashed invalid profile', () async {
    final result = await run(FakeEngine());
    final manifest = result.events.first;
    (manifest['profile'] as Map)['runtime'] = 'invalid';
    manifest['profile_hash'] = jsonHash(manifest['profile']);
    final report = ValidationReport.parse(
      result.events.map(jsonEncode).join('\n'),
    );
    expect(report.qualified, false);
    expect(
      report.problems,
      contains('Invalid validation profile: runtime must be gguf or litert'),
    );
  });
  test('invalid profile diagnostics never echo a supplied value', () async {
    const secret = '/private/audit/AUDIT_FAKE_SECRET_PATH';
    final result = await run(FakeEngine());
    final manifest = result.events.first;
    (manifest['profile'] as Map)['backend'] = secret;
    manifest['profile_hash'] = jsonHash(manifest['profile']);
    final cases = result.events.skip(1).toList();
    final report = ValidationReport.parse(
      result.events.map(jsonEncode).join('\n'),
    );
    final reason = inspectPlacement(manifest, cases, null)['reason'] as String;
    expect(reason, startsWith('Invalid validation profile'));
    expect(report.problems, contains(startsWith('Invalid validation profile')));
    for (final text in [reason, ...report.problems, report.toJUnit()]) {
      expect(text, isNot(contains('AUDIT_FAKE_SECRET_PATH')));
    }
  });
  test('manifest flag cannot waive accelerator evidence', () async {
    for (final flag in [false, null]) {
      final result = await run(FakeEngine(), selected: profile(backend: 'gpu'));
      result.events.first['accelerator_evidence_required'] = flag;
      final report = ValidationReport.parse(
        result.events.map(jsonEncode).join('\n'),
      );
      expect(report.qualified, false);
      expect(report.acceleratorVerified, false);
      expect(
        report.problems,
        contains('Accelerator evidence requirement does not match the profile'),
      );
    }
  });
  test('record cannot declare its own unsupported exemption', () async {
    final result = await run(FakeEngine());
    result.events.firstWhere((e) => e['type'] == 'case')
      ..['status'] = 'UNSUPPORTED'
      ..['expected_unsupported'] = true;
    final report = ValidationReport.parse(
      result.events.map(jsonEncode).join('\n'),
    );
    expect(report.qualified, false);
    expect(report.assertionsPassed, false);
  });
  test(
    'duplicate, missing, malformed or truncated records fail closed',
    () async {
      final result = await run(FakeEngine());
      final lines = result.events.map(jsonEncode).toList();
      for (final altered in [
        [
          ...lines,
          jsonEncode(result.events.firstWhere((e) => e['type'] == 'case')),
        ],
        lines.take(lines.length - 1).toList(),
        [...lines, '{"type":'],
        lines
            .where((s) => !s.contains('C02.unicode') || s.contains('manifest'))
            .toList(),
      ]) {
        expect(ValidationReport.parse(altered.join('\n')).qualified, isFalse);
      }
    },
  );
  test('reports escape generated markup and retain warmup exclusion', () async {
    final result = await run(FakeEngine());
    result.report.cases.first['content'] = '<script>alert(1)</script>';
    expect(result.report.toHtml(), isNot(contains('<script>alert')));
    expect(result.report.toCsv(), isNot(contains('warmup')));
    expect(result.report.toJUnit(), contains('&lt;script&gt;'));
  });
  ValidationProfile gguf([String id = 'chat-gguf-cpu']) =>
      ValidationProfile.fromJson(
        jsonDecode(File('assets/profiles/$id.json').readAsStringSync())
            as Map<String, dynamic>,
      );
  FakeEngine ggufEngine() => FakeEngine()..backendName = 'CPU';
  Map<String, dynamic> record(
    ({ValidationReport report, List<Map<String, dynamic>> events}) result,
    String id,
  ) => result.report.cases.singleWhere((c) => c['case_id'] == id);

  group('versioned WebGPU generation evidence', () {
    const fourCases = [
      'C08.cancel',
      'C08.cancel.restart',
      'C08.overlap',
      'C10.limit',
    ];

    test('completion usage requires consistent terminal public counts', () {
      for (final (chunks, expected) in <(List<int?>, int?)>[
        ([], null),
        ([null, null, 2], 2),
        ([2, 2], 2),
        ([2, 3], null),
        ([2, null], null),
        ([2, null, 3, 3], null),
      ]) {
        final usage = WebCompletionUsage();
        chunks.forEach(usage.add);
        expect(usage.count, expected, reason: '$chunks');
      }
    });

    test(
      'live WebGPU runner fails when an engine returns contradictory generation evidence',
      () async {
        for (final (engine, id) in [
          (ggufEngine()..cancellationFault = 'web_ignored', 'C08.cancel'),
          (ggufEngine()..cancellationFault = 'web_long_limit', 'C10.limit'),
          (ggufEngine()..cancellationFault = 'web_bad_recovery', 'C08.cancel'),
          (
            ggufEngine()..overlapFault = 'web_double_wrong',
            'C08.cancel.restart',
          ),
          (ggufEngine()..overlapFault = 'web_double_wrong', 'C08.overlap'),
          (
            ggufEngine()..overlapFault = 'web_ignored_cancel',
            'C08.cancel.restart',
          ),
          (
            ggufEngine()..overlapFault = 'web_restart_mixed',
            'C08.cancel.restart',
          ),
        ]) {
          engine.isWeb = true;
          final result = await run(
            engine,
            selected: gguf('chat-gguf-webgpu'),
            environment: {'web': true},
          );
          expect(record(result, id)['status'], 'FAIL', reason: id);
          expect(result.report.problems, isEmpty);
        }
      },
    );

    test('only catalog 33 WebGPU checks the early-cancel recovery', () async {
      const id = 'C08.cancel.early';
      final selected = gguf('chat-gguf-webgpu');
      final result = await run(
        ggufEngine()..isWeb = true,
        selected: selected,
        environment: {'web': true},
      );
      expect(record(result, id)['status'], 'PASS');
      expect(record(result, id)['case_version'], 2);
      final live = await run(
        ggufEngine()
          ..isWeb = true
          ..earlyFault = 'wrong_reply',
        selected: selected,
        environment: {'web': true},
      );
      const reason =
          'Early-cancel recovery reply does not match the visible '
          'output and finish of C04.hello';
      expect(record(live, id)['status'], 'FAIL');
      expect(record(live, id)['reason'], reason);

      final events = result.events;
      final early = events.singleWhere(
        (e) => e['type'] == 'case' && e['case_id'] == id,
      );
      early['uncancelled_control']['content'] = 'xxxx';
      ValidationReport imported() =>
          ValidationReport.parse(events.map(jsonEncode).join('\n'));
      Map checked(ValidationReport report) =>
          report.cases.singleWhere((c) => c['case_id'] == id);
      expect(checked(imported())['status'], 'FAIL');
      expect(checked(imported())['reason'], reason);

      final catalog = selected.catalogForVersion(32);
      events.first
        ..['catalog'] = catalog
        ..['catalog_hash'] = jsonHash(catalog);
      dropUndeclared(events, selected, 32);
      final archived = imported();
      expect(archived.problems, isEmpty);
      expect(checked(archived)['status'], 'PASS');
      expect(checked(archived)['case_version'], 1);

      for (final web in [false, true]) {
        final other = await run(
          ggufEngine()
            ..isWeb = web
            ..earlyFault = 'wrong_reply',
          selected: gguf(),
          environment: {'web': web},
        );
        expect(record(other, id)['uncancelled_control']['content'], 'xxxx');
        expect(record(other, id)['status'], 'PASS');
        expect(checked(other.report)['status'], 'PASS');
      }
    });

    test(
      'catalog 32 report formats show the verified layer count beside the verdict',
      () async {
        final report = (await run(
          ggufEngine()..isWeb = true,
          selected: gguf('chat-gguf-webgpu'),
          environment: {'web': true},
        )).report;
        report.placement.addAll({
          'verified': true,
          'offload_records': List.filled(
            3,
            'load_tensors: offloaded 2/25 layers to GPU',
          ),
        });
        for (final format in [
          report.toHtml(),
          report.toCsv(),
          report.toJUnit(),
        ]) {
          expect(format, contains('2/25 layers (partial)'));
          expect(
            format,
            contains(report.qualified ? 'QUALIFIED' : 'INCOMPLETE / FAILED'),
          );
        }
        expect(report.toCsv(), contains('qualification,layer_offload'));
        expect(report.toHtml(), contains('verified accelerator offload'));
        expect(report.toCsv(), contains('B01.1'));
        for (final sample in report.samples) {
          sample.remove('benchmark');
        }
        expect(report.toCsv(), contains('run-summary'));
        report.placement['offload_records'] = [
          'load_tensors: offloaded 29/29 layers to GPU',
        ];
        for (final format in [
          report.toHtml(),
          report.toCsv(),
          report.toJUnit(),
        ]) {
          expect(format, contains('29/29 layers'));
          expect(format, isNot(contains('29/29 layers (partial)')));
        }
        report.placement['verified'] = false;
        expect(report.toHtml(), isNot(contains('</strong> · 29/29 layers')));
        expect(report.toCsv(), isNot(contains('layer_offload')));
        expect(report.toJUnit(), isNot(contains('name="layer_offload"')));
        report.placement['verified'] = true;
        report.manifest['catalog']['version'] = 31;
        expect(report.toHtml(), isNot(contains('</strong> · 29/29 layers')));
        expect(report.toHtml(), contains('verified native offload'));
        expect(report.toCsv(), isNot(contains('layer_offload')));
        expect(report.toJUnit(), isNot(contains('name="layer_offload"')));
      },
    );

    test(
      'early cancellation must save two tokens as well as a quarter of the control',
      () {
        expect(webCancellationMaximum(3), 1);
        expect(webCancellationMaximum(256), 192);
      },
    );

    test(
      'Web grading uses the earlier hello, complete controls and only one incomplete tail',
      () async {
        final result = await run(
          ggufEngine()..isWeb = true,
          selected: gguf('chat-gguf-webgpu'),
          environment: {'web': true},
        );
        const cancel = 'C08.cancel';
        const limit = 'C10.limit';
        const restart = 'C08.cancel.restart';
        const overlap = 'C08.overlap';
        const usage = 'public_usage_completion_tokens';
        const estimate = 'estimated_output_tokens';

        void check(
          String id,
          void Function(Map record, List<Map> events) edit, {
          String? reason,
        }) {
          final events = (jsonDecode(jsonEncode(result.events)) as List)
              .cast<Map>();
          final event = events.singleWhere(
            (e) => e['type'] == 'case' && e['case_id'] == id,
          );
          edit(event, events);
          final report = ValidationReport.parse(
            events.map(jsonEncode).join('\n'),
          );
          final checked = report.cases.singleWhere((c) => c['case_id'] == id);
          expect(
            checked['status'],
            reason == null ? 'PASS' : 'FAIL',
            reason: reason,
          );
          if (reason != null) expect(checked['reason'], contains(reason));
        }

        check(
          cancel,
          (e, _) => e['recovery']['content'] = e['content'],
          reason:
              'Recovery reply does not match the visible output and finish of C04.hello',
        );
        check(
          cancel,
          (e, _) => e['recovery']['content'] = 'xxxx',
          reason: 'Recovery reply does not match',
        );
        check(
          cancel,
          (e, _) => e['recovery']['content'] = 'went home.',
          reason: 'Recovery reply does not match',
        );

        for (final id in [restart, overlap]) {
          check(id, (e, _) {
            e['second']['content'] = e['second_control']['content'] =
                e['first']['content'];
          }, reason: 'Second reply does not match');
          check(id, (e, _) {
            e['second']['content'] = e['second_control']['content'] = 'xxxx';
          }, reason: 'Second reply does not match');
          check(
            id,
            (e, _) => e['second_control']['content'] = 'xxxx',
            reason: 'Solo second reply does not match',
          );
        }
        check(overlap, (e, _) {
          e['second']['content'] = e['second_control']['content'] =
              'The fox went';
        }, reason: 'Second reply does not match');
        check(
          restart,
          (e, _) => e['status'] = 'UNSUPPORTED',
          reason: 'An executed WebGPU generation case must report a result',
        );

        for (final id in [...fourCases, 'C08.cancel.early']) {
          check(id, (_, events) {
            events.singleWhere(
              (e) => e['type'] == 'case' && e['case_id'] == 'C04.hello',
            )['status'] = 'FAIL';
          }, reason: 'No passing C04.hello baseline');
          check(id, (_, events) {
            events.removeWhere(
              (e) => e['type'] == 'case' && e['case_id'] == 'C04.hello',
            );
          }, reason: 'No passing C04.hello baseline');
          check(id, (_, events) {
            final hello = events.singleWhere(
              (e) => e['type'] == 'case' && e['case_id'] == 'C04.hello',
            );
            hello['content'] = 'incorrect';
          }, reason: 'C04.hello baseline does not match');
        }
        check(cancel, (_, events) {
          final hello = events.singleWhere(
            (e) => e['type'] == 'case' && e['case_id'] == 'C04.hello',
          );
          final cancelStart = events.singleWhere(
            (e) => e['type'] == 'case_start' && e['case_id'] == cancel,
          );
          events.remove(hello);
          events.insert(events.indexOf(cancelStart) + 1, hello);
          for (final (index, event) in events.skip(1).indexed) {
            event['sequence'] = index;
          }
        }, reason: 'No passing C04.hello baseline');

        check(
          cancel,
          (e, _) => e['thinking'] = 'zzz',
          reason: 'Cancelled reply contains unexpected thinking text',
        );
        check(
          limit,
          (e, _) => e['thinking'] = 'zzz',
          reason: 'Limit reply contains unexpected thinking text',
        );
        check(
          limit,
          (e, _) => e['content'] = 'Hello! How can I help you today?',
          reason: 'expected prefix of C04.hello',
        );
        check(
          limit,
          (e, _) => e['metrics'][estimate] = null,
          reason: 'lacks a retokenized estimate',
        );
        check(cancel, (e, _) {
          e['metrics'].addAll({
            'native_decode_tokens': 5,
            'native_timing_source': nativeTimingSource,
            'missing_native_metrics_reason': null,
          });
        }, reason: '4 public completion tokens but its native count was 5');
        check(cancel, (e, _) {
          e['content'] = ' ';
          e['uncancelled_control']['content'] = ' The fox went home.';
          e['metrics'][usage] = e['metrics'][estimate] = 1;
        }, reason: 'not a non-empty strict prefix');
        check(cancel, (e, _) => e['content'] = '${e['content']}\uFFFD');
        check(
          cancel,
          (e, _) => e['content'] = '${e['content']}\uFFFD\uFFFD',
          reason: 'not a non-empty strict prefix',
        );
        check(cancel, (e, _) {
          e['uncancelled_control']['content'] = 'The fox🐾 went home.';
          e['metrics'][usage] = 5;
        });
        check(cancel, (e, _) {
          e['uncancelled_control']['content'] = 'The fox🐾 went home.';
          e['content'] = 'The fox${String.fromCharCode(0xd83d)}';
          e['metrics'][usage] = 5;
        });
        check(
          cancel,
          (e, _) => e['metrics'][usage] = 5,
          reason:
              'used 5 public completion tokens but its visible estimate was 3',
        );
        check(
          cancel,
          (e, _) => e['uncancelled_control']['metrics'][estimate] = 254,
        );
        check(
          cancel,
          (e, _) => e['uncancelled_control']['metrics'][estimate] = 253,
          reason:
              'Uncancelled control used 256 public completion tokens but its visible estimate was 253',
        );
        check(
          cancel,
          (e, _) {
            e['uncancelled_control']['metrics'][usage] =
                e['uncancelled_control']['metrics'][estimate] = 180;
            e['uncancelled_control']['finish_reasons'] = ['stop'];
          },
          reason:
              'Uncancelled control ended at 180 tokens before its 256-token budget',
        );
        check(
          cancel,
          (e, _) => e['metrics'][usage] = e['metrics'][estimate] = 230,
          reason: 'Cancelled reply used 230 of 256 tokens. At most 192 allowed',
        );
        check(
          cancel,
          (e, _) {
            e['uncancelled_control']['content'] = 'The fox🐾 went home.';
            e['content'] = 'The fox\uFFFD';
            e['metrics'][usage] = 6;
          },
          reason:
              'used 6 public completion tokens but its visible estimate was 3',
        );
        check(cancel, (e, _) {
          e['uncancelled_control']['content'] = 'The fox🐾 went home.';
          e['content'] = 'The fox${String.fromCharCode(0xd83e)}';
        }, reason: 'incomplete character that does not match the control');

        const early = 'C08.cancel.early';
        Map hello(List<Map> events) => events.singleWhere(
          (e) => e['type'] == 'case' && e['case_id'] == 'C04.hello',
        );
        for (final (field, value) in [
          ('prompt', 'other prompt'),
          ('max_tokens', 31),
        ]) {
          check(
            early,
            (e, events) {
              hello(events)[field] = e['uncancelled_control'][field] = value;
            },
            reason: 'C04.hello baseline does not match the locked hello check',
          );
        }
        check(
          early,
          (_, events) {
            hello(events)['stream_completed'] = false;
          },
          reason:
              'C04.hello baseline did not complete with ordered visible text',
        );
        check(early, (e, _) {
          e['uncancelled_control']['metrics'][usage] = 2;
        }, reason: 'used 2 tokens. Tokens used by C04.hello: 1');

        check(overlap, (e, _) {
          e['uncancelled_control']['metrics'][estimate] =
              e['first']['metrics'][estimate] = 254;
        });
        check(
          overlap,
          (e, _) {
            e['first']['metrics'][estimate] = 253;
          },
          reason:
              'First queued reply used 256 public completion tokens but its visible estimate was 253',
        );
        check(overlap, (e, _) {
          e['uncancelled_control']['content'] = e['first']['content'] =
              e['second']['content'];
        }, reason: 'Overlap does not contain distinct first and hello replies');
      },
    );

    test(
      'WebGPU chat grades all four cases and archived reports keep their contract',
      () async {
        final selected = gguf('chat-gguf-webgpu');
        expect(selected.usesWebGgufCaseEvidence(31, web: true), isFalse);
        expect(selected.usesWebGgufCaseEvidence(32, web: false), isFalse);
        expect(gguf().usesWebGgufCaseEvidence(32, web: true), isFalse);
        expect(profile().usesWebGgufCaseEvidence(32, web: true), isFalse);
        final engine = ggufEngine()..isWeb = true;
        final result = await run(
          engine,
          selected: selected,
          environment: {'web': true},
        );
        expect(engine.overlapCalls, [true, false]);
        expect(result.report.problems, isEmpty);
        for (final id in fourCases) {
          expect(record(result, id)['status'], 'PASS', reason: id);
        }
        final cancel = record(result, 'C08.cancel');
        expect(cancel['metrics']['native_decode_tokens'], isNull);
        expect(cancel['metrics']['public_usage_completion_tokens'], 4);
        final archived = selected.catalogForVersion(31);
        result.events.first
          ..['catalog'] = archived
          ..['catalog_hash'] = jsonHash(archived);
        dropUndeclared(result.events, selected, 31);
        // Catalog 31 accepted a limit PASS without the Web usage receipt.
        for (final event in result.events.where((e) => e['type'] == 'case')) {
          if (event['case_id'] == 'C10.limit') {
            event['metrics'] = {'native_decode_tokens': 1};
          } else if (fourCases.take(3).contains(event['case_id'])) {
            event['status'] = 'NOT_RUN';
          }
        }
        final report = ValidationReport.parse(
          result.events.map(jsonEncode).join('\n'),
        );
        expect(report.problems, isEmpty);
        expect(
          report.cases.singleWhere(
            (c) => c['case_id'] == 'C10.limit',
          )['status'],
          'PASS',
        );
      },
    );

    test(
      'Gemma 4 WebGPU requires catalog 32 and native Gemma does not get the size hint',
      () async {
        final selected = gguf('gemma4-gguf-webgpu');
        expect(() => selected.catalogForVersion(31), throwsFormatException);
        for (final backend in ['cpu', 'metal', 'cuda', 'vulkan']) {
          final native = gguf('gemma4-gguf-$backend');
          expect(
            native.model['bytes'],
            greaterThanOrEqualTo(2 * 1024 * 1024 * 1024),
          );
          expect(native.loadParams.modelBytesHint, isNull, reason: backend);
        }
        final result = await run(
          ggufEngine()..isWeb = true,
          selected: selected,
          environment: {'web': true},
        );
        final wrongCatalog = {...selected.catalog, 'version': 31};
        result.events.first
          ..['catalog'] = wrongCatalog
          ..['catalog_hash'] = jsonHash(wrongCatalog);
        final report = ValidationReport.parse(
          result.events.map(jsonEncode).join('\n'),
        );
        expect(
          report.problems,
          contains('Gemma 4 GGUF WebGPU requires catalog 32 or newer'),
        );
      },
    );

    test(
      'WebGPU import rejects forged usage, ordering and output receipts',
      () async {
        final result = await run(
          ggufEngine()..isWeb = true,
          selected: gguf('chat-gguf-webgpu'),
          environment: {'web': true},
        );
        void refuses(String id, String label, void Function(Map event) mutate) {
          final events = (jsonDecode(jsonEncode(result.events)) as List)
              .cast<Map>();
          mutate(
            events.singleWhere(
              (e) => e['type'] == 'case' && e['case_id'] == id,
            ),
          );
          final report = ValidationReport.parse(
            events.map(jsonEncode).join('\n'),
          );
          expect(
            report.problems,
            contains('Invalid in-flight case evidence: $id'),
            reason: label,
          );
          expect(
            report.cases.singleWhere((c) => c['case_id'] == id)['status'],
            'FAIL',
            reason: label,
          );
        }

        for (final id in ['C08.cancel', 'C10.limit']) {
          for (final count in [null, 0, -1, 1.5, 2, 8, '1']) {
            if (id == 'C08.cancel' && count == 2) continue;
            refuses(
              id,
              'usage count $count',
              (e) => e['metrics']['public_usage_completion_tokens'] = count,
            );
          }
          refuses(
            id,
            'native source',
            (e) => e['metrics']['public_usage_token_source'] =
                'native performance',
          );
          refuses(id, 'wrong budget', (e) => e['max_tokens'] = 0);
        }
        const count = 'public_usage_completion_tokens';
        const estimate = 'estimated_output_tokens';
        const cancel = 'C08.cancel';
        const restart = 'C08.cancel.restart';
        const overlap = 'C08.overlap';
        const limit = 'C10.limit';
        for (final estimateValue in [2, 4]) {
          final events = (jsonDecode(jsonEncode(result.events)) as List)
              .cast<Map>();
          final event = events.singleWhere(
            (e) => e['type'] == 'case' && e['case_id'] == cancel,
          );
          event['metrics'][count] = 3;
          event['metrics'][estimate] = estimateValue;
          final report = ValidationReport.parse(
            events.map(jsonEncode).join('\n'),
          );
          expect(
            report.problems,
            isEmpty,
            reason: 'one-token tolerance $estimateValue',
          );
          expect(
            report.cases.singleWhere((c) => c['case_id'] == cancel)['status'],
            'PASS',
          );
        }
        for (final (used, status) in [(192, 'PASS'), (193, 'FAIL')]) {
          final events = (jsonDecode(jsonEncode(result.events)) as List)
              .cast<Map>();
          final event = events.singleWhere(
            (e) => e['type'] == 'case' && e['case_id'] == cancel,
          );
          event['metrics'][count] = event['metrics'][estimate] = used;
          final report = ValidationReport.parse(
            events.map(jsonEncode).join('\n'),
          );
          expect(
            report.cases.singleWhere((c) => c['case_id'] == cancel)['status'],
            status,
          );
        }
        for (final (id, label, void Function(Map) edit)
            in <(String, String, void Function(Map))>[
              (
                restart,
                'second echoes first',
                (e) => e['second']['content'] = e['first']['content'],
              ),
              (
                restart,
                'second combines both replies',
                (e) => e['second']['content'] =
                    e['first']['content'] + e['second']['content'],
              ),
              (
                restart,
                'second garbage',
                (e) => e['second']['content'] = 'xxxx',
              ),
              (
                restart,
                'ignored restart cancel',
                (e) {
                  final first = e['first'] as Map;
                  first['content'] = e['uncancelled_control']['content'];
                  first['finish_reasons'] = ['length'];
                  first['metrics'][count] = first['metrics'][estimate] =
                      first['max_tokens'];
                },
              ),
              (
                restart,
                'missing queue usage',
                (e) {
                  for (final side in ['first', 'second']) {
                    (e[side]['metrics'] as Map).remove(count);
                  }
                },
              ),
              (
                cancel,
                'equal output with convincing counts',
                (e) => e['content'] = e['uncancelled_control']['content'],
              ),
              (
                cancel,
                'equal output with one fewer token',
                (e) {
                  e['content'] = e['uncancelled_control']['content'];
                  e['metrics'][count] = e['metrics'][estimate] =
                      (e['max_tokens'] as int) - 1;
                },
              ),
              (
                cancel,
                'strict prefix but only one fewer token',
                (e) => e['metrics'][count] = e['metrics'][estimate] =
                    (e['max_tokens'] as int) - 1,
              ),
              (
                cancel,
                'strict prefix with only 56 tokens saved',
                (e) => e['metrics'][count] = e['metrics'][estimate] = 200,
              ),
              (
                cancel,
                'small text with implausibly large usage',
                (e) => e['metrics'][count] = 200,
              ),
              (cancel, 'empty output', (e) => e['content'] = ''),
              (
                cancel,
                'budget reached',
                (e) => e['finish_reasons'] = ['length'],
              ),
              (
                cancel,
                'control-sized completion',
                (e) => e['metrics'][count] = e['max_tokens'],
              ),
              (
                cancel,
                'missed deadline',
                (e) => e['cancel_to_done_ms'] = 60000,
              ),
              (
                cancel,
                'native is not a substitute for public usage',
                (e) {
                  (e['metrics'] as Map).remove(count);
                  e['metrics']['native_decode_tokens'] = 4;
                  e['uncancelled_control']['metrics']['native_decode_tokens'] =
                      256;
                },
              ),
              (
                cancel,
                'old abort shortcut with no usage',
                (e) {
                  (e['metrics'] as Map).remove(count);
                  e['cancel_abort_observed'] = true;
                },
              ),
              (
                cancel,
                'old abort shortcut after a stream error',
                (e) {
                  e['cancel_abort_observed'] = true;
                  e['stream_completed'] = false;
                },
              ),
              (
                cancel,
                'control did not reach budget',
                (e) {
                  e['uncancelled_control']['finish_reasons'] = ['stop'];
                  e['uncancelled_control']['metrics'][count] =
                      e['uncancelled_control']['metrics'][estimate] = 5;
                },
              ),
              (
                cancel,
                'length finish with a control count below its budget',
                (e) => e['uncancelled_control']['metrics'][count] =
                    e['uncancelled_control']['metrics'][estimate] = 255,
              ),
              (
                cancel,
                'two retokenized tokens below usage',
                (e) => e['metrics'][estimate] = 2,
              ),
              (
                cancel,
                'two retokenized tokens above usage',
                (e) => e['metrics'][estimate] = 6,
              ),
              (
                limit,
                'long visible reply',
                (e) {
                  e['content'] = 'Hello! How can I help you today?';
                  e['metrics'][estimate] = 9;
                },
              ),
              (
                limit,
                'visible reply one token beyond the limit',
                (e) => e['metrics'][estimate] = 2,
              ),
              (
                limit,
                'public count copied into native field',
                (e) =>
                    e['metrics']['native_decode_tokens'] = e['metrics'][count],
              ),
              (
                limit,
                'native count disagrees',
                (e) {
                  e['metrics']['native_decode_tokens'] = 9;
                  e['metrics']['native_timing_source'] = nativeTimingSource;
                },
              ),
              (
                limit,
                'public usage beyond the limit',
                (e) => e['metrics'][count] = e['metrics'][estimate] = 2,
              ),
              (overlap, 'missing second', (e) => e.remove('second')),
              (
                overlap,
                'second echoes first',
                (e) => e['second']['content'] = e['first']['content'],
              ),
              (
                overlap,
                'replies swapped',
                (e) {
                  final first = e['first']['content'];
                  e['first']['content'] = e['second']['content'];
                  e['second']['content'] = first;
                },
              ),
              (
                overlap,
                'interleaved delta',
                (e) => e['second']['timeline_ms']['first_delta'] = 2.9,
              ),
              (
                overlap,
                'issued after first ended',
                (e) => e['timeline_ms']['second_issued'] = 4,
              ),
              (
                overlap,
                'issued one microsecond before first end',
                (e) => e['timeline_ms']['second_issued'] = 2.999,
              ),
              (
                overlap,
                'missing paired usage',
                (e) {
                  for (final side in ['first', 'second']) {
                    (e[side]['metrics'] as Map).remove(count);
                  }
                },
              ),
              (
                overlap,
                'first usage is one token',
                (e) => e['first']['metrics'][count] = 1,
              ),
              (
                overlap,
                'executed case relabelled NOT_RUN',
                (e) => e['status'] = 'NOT_RUN',
              ),
            ]) {
          refuses(id, label, edit);
        }
        refuses(
          'C08.cancel',
          'missing control count',
          (e) => e['uncancelled_control']['metrics'].remove(
            'public_usage_completion_tokens',
          ),
        );
        refuses(
          'C08.cancel',
          'mismatched control prompt',
          (e) => e['uncancelled_control']['prompt'] = 'another request',
        );
        refuses(
          'C08.cancel',
          'mismatched control budget',
          (e) => e['uncancelled_control']['max_tokens'] = 64,
        );
        refuses(
          'C08.cancel',
          'diverged prefix',
          (e) => e['content'] = 'Another story',
        );
        refuses(
          'C10.limit',
          'missing limit finish',
          (e) => e['finish_reasons'] = ['stop'],
        );
        refuses(
          'C10.limit',
          'cancelled limit request',
          (e) => e['cancel_requested'] = true,
        );
        refuses(
          'C10.limit',
          'incomplete stream',
          (e) => e['stream_completed'] = false,
        );

        for (final id in ['C08.cancel.restart', 'C08.overlap']) {
          for (final (field, value) in [
            ('second_issued', false),
            ('first_ended_before_second_issued', true),
            ('cancel_first', id == 'C08.overlap'),
            ('first_deltas_after_second_ended', 1),
          ]) {
            refuses(id, field, (e) => e[field] = value);
          }
          for (final (field, value) in [
            ('second_issued', null),
            ('second_issued', 0),
            ('first_ended', 2),
            ('first_ended', 4.5),
            ('second_ended', 3),
          ]) {
            refuses(
              id,
              'timeline $field=$value',
              (e) => e['timeline_ms'][field] = value,
            );
          }
          refuses(
            id,
            'first cancellation',
            (e) => e['first']['cancel_requested'] = id == 'C08.overlap',
          );
          refuses(
            id,
            'second cancellation',
            (e) => e['second']['cancel_requested'] = true,
          );
          refuses(
            id,
            'first incomplete',
            (e) => e['first']['completion_order_valid'] = false,
          );
          refuses(
            id,
            'second incomplete',
            (e) => e['second']['stream_completed'] = false,
          );
          refuses(
            id,
            'cancel flag',
            (e) =>
                e['first_cancelled_before_second_issued'] = id == 'C08.overlap',
          );
        }
        refuses(
          'C08.cancel.restart',
          'cancel precedes first delta',
          (e) => e['timeline_ms']['first_cancel'] = 0,
        );
        refuses(
          'C08.cancel.restart',
          'cancel follows second dispatch',
          (e) => e['timeline_ms']['first_cancel'] = 3,
        );
        refuses(
          'C08.overlap',
          'started cancellation',
          (e) => e['timeline_ms']['first_cancel'] = 1,
        );
        refuses(
          'C08.overlap',
          'wrong first output',
          (e) => e['first']['content'] = 'another story',
        );
        refuses(
          'C08.overlap',
          'wrong second output',
          (e) => e['second']['content'] = 'another reply',
        );
        refuses(
          'C08.overlap',
          'mixed requests',
          (e) => e['second']['prompt'] = e['first']['prompt'],
        );
        refuses(
          'C08.overlap',
          'same output',
          (e) => e['second']['content'] = e['second_control']['content'] =
              e['first']['content'],
        );
        refuses(
          'C08.overlap',
          'wrong finish',
          (e) => e['second']['finish_reasons'] = ['length'],
        );
        refuses(
          'C08.overlap',
          'wrong reasoning',
          (e) => e['first']['thinking'] = 'unrelated text',
        );
        refuses(
          'C08.overlap',
          'wrong budget',
          (e) => e['second']['max_tokens'] = 1,
        );
      },
    );
  });

  group('catalog 6 in-flight evidence', () {
    test('empty visible output needs positive native interruption', () async {
      final engine = ggufEngine()..cancellationFault = 'empty';
      final result = await run(engine, selected: gguf());
      final cancelled = record(result, 'C08.cancel');
      expect(cancelled['status'], 'PASS');
      expect(cancelled['content'], '');
      expect(cancelled['cancel_after_ms'], 4);
      expect(result.report.problems, isEmpty);
      for (final fault in ['zero', 'prefix']) {
        final failed = await run(
          ggufEngine()..cancellationFault = fault,
          selected: gguf(),
        );
        expect(
          record(failed, 'C08.cancel')['status'],
          'NOT_RUN',
          reason: fault,
        );
      }
      final ignored = await run(
        ggufEngine()..ignoresCancellation = true,
        selected: gguf(),
      );
      expect(record(ignored, 'C08.cancel')['status'], 'NOT_RUN');
    });

    test(
      'import rejects unsupported PASS claims and completion/recovery failures',
      () async {
        final selected = gguf();
        final result = await run(ggufEngine(), selected: selected);
        expect(result.report.qualified, true);
        final mutations = <String, void Function(Map<String, dynamic>)>{
          'missing counters': (e) =>
              e['metrics']['native_decode_tokens'] = null,
          'zero tokens': (e) => e['metrics']['native_decode_tokens'] = 0,
          'ignored cancel': (e) => e['metrics']['native_decode_tokens'] =
              e['uncancelled_control']['metrics']['native_decode_tokens'],
          'wrong prefix': (e) => e['content'] = 'wrong',
          'unordered': (e) => e['completion_order_valid'] = false,
          'recovery cancelled': (e) => e['recovery']['cancel_requested'] = true,
          'late': (e) => e['cancel_to_done_ms'] = 5001,
        };
        for (final entry in mutations.entries) {
          final events = (jsonDecode(jsonEncode(result.events)) as List)
              .cast<Map<String, dynamic>>();
          final cancelled = events.singleWhere(
            (e) => e['case_id'] == 'C08.cancel' && e['type'] == 'case',
          );
          entry.value(cancelled);
          final report = ValidationReport.parse(
            events.map(jsonEncode).join('\n'),
          );
          expect(
            report.problems,
            contains('Invalid in-flight case evidence: C08.cancel'),
            reason: entry.key,
          );
          expect(report.qualified, false, reason: entry.key);
        }
        final overlapMutations = <String, void Function(Map<String, dynamic>)>{
          'no issue': (e) => e['second_issued'] = false,
          'late': (e) => e['timeline_ms']['second_ended'] =
              e['timeline_ms']['first_ended'] + 1,
          'accepted': (e) => e['second']['state_exception'] = false,
          'wrong type': (e) =>
              e['second']['error_type'] = 'LlamaInferenceException',
          'stalled': (e) => e['first_deltas_after_second_ended'] = 0,
          'unordered': (e) => e['first']['completion_order_valid'] = false,
          'recovery empty': (e) => e['recovery']['content'] = '',
        };
        for (final entry in overlapMutations.entries) {
          final events = (jsonDecode(jsonEncode(result.events)) as List)
              .cast<Map<String, dynamic>>();
          entry.value(
            events.singleWhere(
              (e) => e['case_id'] == 'C08.overlap' && e['type'] == 'case',
            ),
          );
          expect(
            ValidationReport.parse(events.map(jsonEncode).join('\n')).problems,
            contains('Invalid in-flight case evidence: C08.overlap'),
            reason: entry.key,
          );
        }
      },
    );

    test(
      'catalog 5 keeps version-1 C08 cases and historical classifications',
      () async {
        final selected = gguf();
        final result = await run(ggufEngine(), selected: selected);
        final events = (jsonDecode(jsonEncode(result.events)) as List)
            .cast<Map<String, dynamic>>();
        dropUndeclared(events, selected, 5);
        events.first['catalog'] = selected.catalogForVersion(5);
        events.first['catalog_hash'] = jsonHash(events.first['catalog']);
        for (final id in ['C08.cancel', 'C08.overlap']) {
          expect(validationCase(id).version, 2);
          expect(validationCase(id, catalogVersion: 5).version, 1);
          expect(
            selected.caseFixtures(id, catalogVersion: 5).keys,
            isNot(contains('inflight')),
          );
          final old = events.singleWhere(
            (e) => e['type'] == 'case' && e['case_id'] == id,
          );
          old['status'] = 'NOT_RUN';
          old.remove('cancel_after_ms');
          old.remove('second_after_ms');
        }
        expect(
          (events.first['catalog']['fixtures'] as Map).keys,
          isNot(contains('inflight')),
        );
        final report = ValidationReport.parse(
          events.map(jsonEncode).join('\n'),
        );
        expect(report.problems, isEmpty);
        expect(report.cases.where((e) => e['status'] == 'NOT_RUN').length, 2);
        expect(report.qualified, false);
      },
    );
  });

  group('catalog 5 cancellation, restart, overlap and grammar cases', () {
    test('GGUF quick core adds them; LiteRT adds restart and overlap', () {
      expect(gguf('tiny-gguf-cpu').caseIds, [
        'C01.load',
        'C02.unicode',
        'C03.raw',
        'C08.cancel',
        'C08.cancel.early',
        'C08.cancel.restart',
        'C08.overlap',
        'C09.reload',
        'C10.limit',
        'C12.grammar',
        'C12.recovery',
        'B01.warmup',
        'B01.1',
        'B01.2',
        'B01.3',
      ]);
      final litert = profile();
      expect(litert.caseIds.where(catalogFiveCaseIds.contains), [
        'C08.cancel.early',
        'C08.cancel.restart',
        'C08.overlap',
      ]);
      Map<Object?, Object?> omitted(int version) => {
        for (final entry
            in (litert.catalogForVersion(version)['cases'] as List).cast<Map>())
          if (entry['selected'] == false) entry['id']: entry['omission_reason'],
      };
      expect(omitted(7).keys, isNot(contains('C08.cancel.restart')));
      expect(omitted(7).keys, isNot(contains('C08.overlap')));
      expect(omitted(7)['C12.grammar'], 'litert_grammar_unsupported');
      for (final version in [5, 6]) {
        expect(
          litert.caseIdsForCatalog(version).where(catalogFiveCaseIds.contains),
          ['C08.cancel.early'],
        );
        expect(
          omitted(version)['C08.cancel.restart'],
          'litert_restart_contract_undefined',
        );
        expect(
          omitted(version)['C08.overlap'],
          'litert_restart_contract_undefined',
        );
      }
      expect(litert.caseIdsForCatalog(4), isNot(contains('C08.cancel.early')));
      expect(
        gguf().caseIdsForCatalog(4).where(catalogFiveCaseIds.contains),
        isEmpty,
      );
    });

    test('catalog 4 journals keep their inventory and C07 contract', () async {
      final selected = gguf();
      final current = await run(ggufEngine(), selected: selected);
      expect(current.report.qualified, true);
      final events = [
        for (final event in current.events)
          jsonDecode(jsonEncode(event)) as Map<String, dynamic>,
      ];
      dropUndeclared(events, selected, 4);
      events.first['catalog'] = selected.catalogForVersion(4);
      events.first['catalog_hash'] = jsonHash(events.first['catalog']);
      for (final event in events.where((e) => e['type'] == 'case')) {
        final id = event['case_id'] as String;
        event['case_version'] = validationCase(id, catalogVersion: 4).version;
        event['fixture_hash'] = jsonHash(
          selected.caseFixtures(id, catalogVersion: 4),
        );
      }
      expect(
        (events.first['catalog']['fixtures'] as Map).keys,
        isNot(contains('invalid_grammar')),
      );
      expect(validationCase('C07.tools', catalogVersion: 4).version, 2);
      expect(validationCase('C07.tools', catalogVersion: 4).fixtures, [
        'tools',
      ]);
      final historical = ValidationReport.parse(
        events.map(jsonEncode).join('\n'),
      );
      expect(historical.problems, isEmpty);
      expect(
        historical.cases.map((c) => c['case_id']),
        isNot(contains('C08.cancel.early')),
      );
      events.insert(
        events.length - 2,
        current.events.singleWhere(
          (e) => e['type'] == 'case' && e['case_id'] == 'C08.cancel.early',
        ),
      );
      var sequence = 0;
      for (final event in events.skip(1)) {
        event['sequence'] = sequence++;
      }
      expect(
        ValidationReport.parse(events.map(jsonEncode).join('\n')).problems,
        contains('Unexpected case record: C08.cancel.early'),
      );
      final override = selected.toJson()
        ..['fixtures'] = {
          'invalid_grammar': {'grammar': 'root ::= x'},
        };
      expect(
        () => ValidationProfile.fromJson(override).catalogForVersion(4),
        throwsFormatException,
      );
    });

    test(
      'early cancel passes only for a stream that never produced output',
      () async {
        for (final selected in [profile(), gguf(), gguf('tiny-gguf-cpu')]) {
          final engine = selected.runtime == 'gguf'
              ? ggufEngine()
              : FakeEngine();
          final result = await run(engine, selected: selected);
          final early = record(result, 'C08.cancel.early');
          expect(early['status'], 'PASS', reason: selected.id);
          expect(early['cancel_before_first_delta'], true);
          expect((early['cancelled'] as Map)['content'], '');
          expect((early['uncancelled_control'] as Map)['content'], isNotEmpty);
        }
        for (final entry in {
          'output': 'FAIL',
          'lingering': 'FAIL',
          'late_cancel': 'NOT_RUN',
        }.entries) {
          final result = await run(
            ggufEngine()..earlyFault = entry.key,
            selected: gguf(),
          );
          expect(
            record(result, 'C08.cancel.early')['status'],
            entry.value,
            reason: entry.key,
          );
          expect(result.report.qualified, false);
        }
      },
    );

    test('early cancel deadline is the cancel fixture deadline', () async {
      expect((gguf().fixtures['cancel'] as Map)['deadline_ms'], 5000);
      for (final entry in {5000: 'PASS', 5001: 'FAIL'}.entries) {
        final result = await run(
          ggufEngine()..earlyCancelMs = entry.key,
          selected: gguf(),
        );
        expect(
          record(result, 'C08.cancel.early')['status'],
          entry.value,
          reason: '${entry.key} ms',
        );
      }
    });

    test('restart after cancel needs the queued request to complete', () async {
      final engine = ggufEngine();
      final result = await run(engine, selected: gguf());
      final restart = record(result, 'C08.cancel.restart');
      expect(restart['status'], 'PASS');
      expect(restart['first_cancelled_before_second_issued'], true);
      expect(restart['first_ended_before_second_issued'], false);
      expect(engine.overlapCalls, [true, false]);
      for (final entry in {
        'restart_error': 'FAIL',
        'restart_empty': 'FAIL',
        'restart_interleave': 'FAIL',
        'restart_late': 'NOT_RUN',
      }.entries) {
        final failed = await run(
          ggufEngine()..overlapFault = entry.key,
          selected: gguf(),
        );
        expect(
          record(failed, 'C08.cancel.restart')['status'],
          entry.value,
          reason: entry.key,
        );
        expect(failed.report.qualified, false);
      }
    });

    test(
      'overlap needs a typed rejection while the first keeps streaming',
      () async {
        final result = await run(ggufEngine(), selected: gguf());
        final overlap = record(result, 'C08.overlap');
        expect(overlap['status'], 'PASS');
        expect((overlap['second'] as Map)['state_exception'], true);
        expect(overlap['first_deltas_after_second_ended'], 1);
        expect((overlap['recovery'] as Map)['content'], isNotEmpty);
        for (final entry in {
          'overlap_accepted': 'FAIL',
          'overlap_wrong_type': 'FAIL',
          'overlap_stalled': 'FAIL',
          'overlap_late': 'NOT_RUN',
        }.entries) {
          final failed = await run(
            ggufEngine()..overlapFault = entry.key,
            selected: gguf(),
          );
          expect(
            record(failed, 'C08.overlap')['status'],
            entry.value,
            reason: entry.key,
          );
        }
      },
    );

    test('GGUF Web records restart and overlap as NOT_RUN', () async {
      final engine = ggufEngine()..isWeb = true;
      final result = await run(engine, selected: gguf());
      for (final id in ['C08.cancel.restart', 'C08.overlap']) {
        final web = record(result, id);
        expect(web['status'], 'NOT_RUN');
        expect(web['reason'], contains('Only native llama.cpp'));
      }
      expect(engine.overlapCalls, isEmpty);
      expect(record(result, 'C08.cancel.early')['status'], 'PASS');
    });

    test('LiteRT runs restart and overlap on native and Web', () async {
      for (final web in [false, true]) {
        final engine = FakeEngine()..isWeb = web;
        final result = await run(engine);
        expect(engine.overlapCalls, [true, false], reason: 'web=$web');
        for (final id in ['C08.cancel.restart', 'C08.overlap']) {
          expect(record(result, id)['status'], 'PASS', reason: '$id web=$web');
        }
        final failed = await run(
          FakeEngine()
            ..isWeb = web
            ..overlapFault = 'overlap_accepted',
        );
        expect(record(failed, 'C08.overlap')['status'], 'FAIL');
        expect(failed.report.qualified, false);
      }
    });

    test(
      'catalog 7 journals import without the structured-output pack',
      () async {
        for (final (selected, engine) in [
          (profile(), FakeEngine()),
          (gguf(), ggufEngine()),
        ]) {
          final result = await run(engine, selected: selected);
          final events = (jsonDecode(jsonEncode(result.events)) as List)
              .cast<Map<String, dynamic>>();
          dropUndeclared(events, selected, 7);
          final catalog = selected.catalogForVersion(7);
          events.first['catalog'] = catalog;
          events.first['catalog_hash'] = jsonHash(catalog);
          expect(
            ValidationReport.parse(events.map(jsonEncode).join('\n')).problems,
            isEmpty,
            reason: selected.id,
          );
          expect(catalog['features'], isNot(contains('structured_output')));
          expect(catalog['fixtures'], isNot(contains('structured_output')));
          expect(
            (catalog['cases'] as List).map((c) => (c as Map)['id']),
            isNot(contains(startsWith('S0'))),
          );
          expect(
            (selected.catalog['cases'] as List)
                .cast<Map>()
                .where((c) => '${c['id']}'.startsWith('S0'))
                .map((c) => c['omission_reason'])
                .toSet(),
            selected.runtime == 'litert'
                ? {'outside_selected_features', 'litert_grammar_unsupported'}
                : {'outside_selected_features'},
          );
        }
      },
    );

    test('catalog 6 LiteRT journals keep their restart omissions', () async {
      final selected = profile();
      final result = await run(FakeEngine(), selected: selected);
      final events = (jsonDecode(jsonEncode(result.events)) as List)
          .cast<Map<String, dynamic>>();
      dropUndeclared(events, selected, 6);
      events.first['catalog'] = selected.catalogForVersion(6);
      events.first['catalog_hash'] = jsonHash(events.first['catalog']);
      final report = ValidationReport.parse(events.map(jsonEncode).join('\n'));
      expect(report.problems, isEmpty);
      expect(
        report.cases.map((e) => e['case_id']),
        isNot(anyOf(contains('C08.cancel.restart'), contains('C08.overlap'))),
      );
      events.first['case_ids'] = selected.caseIds;
      expect(
        ValidationReport.parse(events.map(jsonEncode).join('\n')).problems,
        contains('Case inventory does not match the profile'),
      );
    });

    test(
      'invalid grammar needs the backend-specific typed rejection',
      () async {
        for (final web in [false, true]) {
          final result = await run(ggufEngine()..isWeb = web, selected: gguf());
          final grammar = record(result, 'C12.grammar');
          expect(grammar['status'], 'PASS', reason: 'web=$web');
          expect((grammar['rejection'] as Map)['inference_exception'], true);
          expect((grammar['recovery'] as Map)['content'], isNotEmpty);
        }
        for (final fault in [
          'accepted',
          'wrong_message',
          'wrong_type',
          'recovery',
        ]) {
          for (final web in [false, true]) {
            final result = await run(
              ggufEngine()
                ..isWeb = web
                ..grammarFault = fault,
              selected: gguf(),
            );
            expect(
              record(result, 'C12.grammar')['status'],
              'FAIL',
              reason: '$fault web=$web',
            );
          }
        }
      },
    );

    test(
      'auto tool choice must answer a prompt that needs no tool in text',
      () async {
        final selected = gguf();
        expect(
          selected.caseIds,
          containsAll(['C07.tools', 'C07.tools.auto_text']),
        );
        final passing = await run(ggufEngine(), selected: selected);
        expect(record(passing, 'C07.tools.auto_text')['status'], 'PASS');
        expect(record(passing, 'C07.tools')['status'], 'PASS');
        final forced = await run(
          ggufEngine()..featureFault = 'auto_text_tool',
          selected: selected,
        );
        expect(record(forced, 'C07.tools.auto_text')['status'], 'FAIL');
      },
    );

    test(
      'only Web accepts the documented lazy required-tool rejection',
      () async {
        final web = await run(
          ggufEngine()
            ..isWeb = true
            ..requiredFault = 'documented',
          selected: gguf(),
        );
        final tools = record(web, 'C07.tools');
        expect(tools['status'], 'PASS');
        expect(tools['required_documented_web_rejection'], true);
        for (final entry in {
          'native documented': (false, 'documented'),
          'web undocumented': (true, 'other'),
        }.entries) {
          final result = await run(
            ggufEngine()
              ..isWeb = entry.value.$1
              ..requiredFault = entry.value.$2,
            selected: gguf(),
          );
          final failed = record(result, 'C07.tools');
          expect(failed['status'], 'ERROR', reason: entry.key);
          expect(failed['error_type'], 'LlamaUnsupportedException');
        }
      },
    );
  });

  test('diagnostics redact bearer tokens and signed URLs', () {
    expect(
      redactDiagnostic('Bearer secret https://x.test/a?token=secret'),
      isNot(contains('secret')),
    );
  });
}
