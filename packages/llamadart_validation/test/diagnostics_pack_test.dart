import 'dart:convert';
import 'dart:io';

import 'package:llamadart_validation/llamadart_validation.dart';
import 'package:llamadart_validation/src/diagnostics_evidence.dart';
import 'package:test/test.dart';

import 'validation_test.dart' as harness;

const cpuDiagnostics = {
  'backend_name': 'CPU',
  'context_size': 256,
  'reported_gpu_layers': 0,
};
const caseIds = [
  'O01.load_report',
  'O02.observers_and_usage',
  'O03.perf_counters',
  'O04.capabilities_and_metadata',
];

ValidationProfile profile([String id = 'diagnostics-gguf-cpu']) =>
    ValidationProfile.fromJson(
      jsonDecode(File('assets/profiles/$id.json').readAsStringSync())
          as Map<String, dynamic>,
    );

/// Public diagnostics shaped like the recorded Stories15M CPU run; [fault]
/// breaks one contract.
class DiagnosticsEngine extends harness.FakeEngine
    implements DiagnosticsValidationEngine {
  DiagnosticsEngine() {
    backendName = 'CPU';
  }

  String? fault;

  @override
  Future<Map<String, dynamic>> diagnostics() async => {...cpuDiagnostics};

  @override
  Future<Map<String, dynamic>> loadReportSnapshot(String chatMessage) async => {
    'load_report': {
      'runtime': 'llamaCpp',
      'requested_device': 'auto',
      'device': 'cpu',
      'backend_name': 'CPU',
      'gpu_layers': 0,
      'context_size': 256,
      'threads': fault == 'report_threads' ? 4 : 2,
      'threads_batch': 2,
      'provisional': false,
      'adjustments': <String>[],
    },
    'backend_name': 'CPU',
    'available_backends': 'CPU, MTL (MTL0)',
    'context_size': 256,
    'resolved_gpu_layers': 0,
    'vram': {'total': 100, 'free': 60},
    'gpu_supported': true,
    'gpu_device_backends': ['metal'],
    'model_file_type': fault == 'file_type'
        ? {'id': -1, 'name': 'unrecognized'}
        : {'id': 1024, 'name': '(guessed) all F32'},
    'metadata_entries': 31,
    'architecture': 'llama',
    'runtime': 'llamaCpp',
    'chat_template': {
      'prompt': fault == 'template'
          ? '<|im_start|>assistant\n'
          : '<|im_start|>user\n$chatMessage<|im_end|>\n<|im_start|>assistant\n',
      'token_count': 13,
    },
  };

  @override
  Future<Map<String, dynamic>> capabilitySnapshot() async => ready
      ? {
          'loaded': true,
          'runtime': 'llamaCpp',
          'capabilities': {
            'is_supported': true,
            'unsupported_reason': null,
            'backend_name': 'CPU',
            'runtime': 'llamaCpp',
            'speculative_strategies': ['draftSimple', 'ngramSimple'],
          },
          'generation_speculative_strategies': fault == 'legacy_strategies'
              ? <String>[]
              : ['draftSimple', 'ngramSimple'],
          'metadata_entries': 31,
          'observers': 1,
          'observer_registered': fault != 'observer_unregistered',
        }
      : {
          'loaded': false,
          'runtime': null,
          'capabilities': {
            'is_supported': fault == 'unloaded_supported',
            'unsupported_reason': 'No model is loaded.',
            'backend_name': null,
            'runtime': null,
            'speculative_strategies': <String>[],
          },
          'generation_speculative_strategies': <String>[],
          'metadata_entries': null,
          'observers': 1,
          'observer_registered': true,
        };

  @override
  Future<Map<String, dynamic>> observedRun(
    String mode,
    String prompt, {
    required int maxTokens,
    String? grammar,
  }) async {
    final promptTokens = mode == 'chat'
        ? 31
        : prompt.length > 20
        ? 18
        : 5;
    Map<String, dynamic>? usage(int completion) => {
      'prompt_tokens': promptTokens,
      'completion_tokens': completion,
      'total_tokens': promptTokens + completion + (fault == 'total' ? 1 : 0),
      'prompt_tokens_details': {'cached_tokens': 0},
      'time_to_first_token_ms': 2.0,
      'duration_ms': 10.0,
    };
    Map<String, dynamic> perf(int prompt, int eval) => {
      'load_ms': 2.6,
      'prompt_eval_ms': 1.7,
      'eval_ms': 9.3,
      'sample_ms': 0.2,
      'prompt_eval_tokens': prompt,
      'eval_tokens': eval,
      'speculative_draft_tokens': null,
      'speculative_accepted_draft_tokens': null,
      'speculative_draft_attempts': null,
    };
    Map<String, dynamic> observed({
      String operation = 'LlamaTextCompletionOperation',
      bool cancelled = false,
      String? error,
      String? finish = 'length',
      Map<String, dynamic>? usage,
    }) => {
      'operation': operation,
      'ended': true,
      'cancelled': cancelled,
      'error_type': error,
      'finish_reason': finish,
      'usage': usage,
    };
    switch (mode) {
      case 'cancel':
        final partial = fault == 'cancel_usage' ? usage(maxTokens) : null;
        return {
          'mode': mode,
          'state': 'cancelled',
          'content': ' there',
          'usage': partial,
          'perf': perf(5, 3),
          'observed': [observed(cancelled: true, finish: null, usage: partial)],
        };
      case 'error':
        if (fault == 'grammar_accepted') {
          return {
            'mode': mode,
            'content': ' there',
            'usage': usage(maxTokens),
            'perf': perf(5, maxTokens),
            'observed': [observed(usage: usage(maxTokens))],
          };
        }
        return {
          'mode': mode,
          'error_type': 'LlamaInferenceException',
          'llama_exception': true,
          'usage': null,
          'perf': perf(5, 0),
          'observed': [
            observed(error: 'LlamaInferenceException', finish: null),
          ],
        };
      default:
        final value = usage(maxTokens);
        return {
          'mode': mode,
          if (mode == 'task') 'state': 'completed',
          'content': ', there was a little girl',
          'usage': value,
          'perf': perf(
            fault == 'perf_stale' && promptTokens == 18 ? 5 : promptTokens,
            maxTokens,
          ),
          'observed': [
            observed(
              operation: mode == 'chat'
                  ? 'LlamaChatOperation'
                  : 'LlamaTextCompletionOperation',
              usage: fault == 'observer_usage' && mode == 'stream'
                  ? usage(maxTokens - 1)
                  : value,
            ),
          ],
        };
    }
  }
}

Future<List<Map<String, dynamic>>> runDiagnostics({
  String? fault,
  ValidationProfile? selected,
  bool adapter = true,
}) async {
  final engine = DiagnosticsEngine()..fault = fault;
  final events = <Map<String, dynamic>>[];
  await ValidationRunner(
    profile: selected ?? profile(),
    engine: adapter ? engine : harness.FakeEngine(),
    emit: (event) async => events.add(event),
  ).run(
    'model.gguf',
    runId: 'diagnostics-test',
    environment: {
      'source_commit': 'a' * 40,
      'source_dirty': false,
      'hook_sha256': 'b' * 64,
      'native_tag': 'v0.7.0-2',
    },
  );
  return events;
}

Map<String, dynamic> record(List<Map<String, dynamic>> events, String id) =>
    events.firstWhere((e) => e['case_id'] == id && e['type'] == 'case');
ValidationReport report(List<Map<String, dynamic>> events) =>
    ValidationReport.parse(events.map(jsonEncode).join('\n'));

void main() {
  test('catalog 24 selects the pack and earlier catalogs omit it', () {
    final selected = profile();
    expect(selected.caseIds, containsAll(caseIds));
    expect(() => selected.catalogForVersion(23), throwsFormatException);
    final tiny = profile('tiny-gguf-cpu');
    for (var version = 1; version <= 23; version++) {
      final catalog = tiny.catalogForVersion(version);
      expect(catalog['features'], isNot(contains('diagnostics')));
      expect(catalog['fixtures'], isNot(contains('diagnostics')));
      expect(
        tiny.caseIdsForCatalog(version).any((id) => id.startsWith('O')),
        false,
      );
    }
    final omitted = (tiny.catalog['cases'] as List).cast<Map>().singleWhere(
      (c) => c['id'] == 'O01.load_report',
    );
    expect(omitted['omission_reason'], 'outside_locked_diagnostics_profile');
  });

  test('only a native CPU profile runs the pack', () {
    final data = profile('chat-litert-cpu').toJson()
      ..['selection'] = 'focused'
      ..['focus_features'] = ['diagnostics'];
    final litert = ValidationProfile.fromJson(data);
    expect(litert.caseIds.where((id) => id.startsWith('O')), isEmpty);
    final omitted = (litert.catalog['cases'] as List).cast<Map>().singleWhere(
      (c) => c['id'] == 'O01.load_report',
    );
    expect(
      omitted['omission_reason'],
      'outside_initial_native_cpu_diagnostics_scope',
    );
  });

  test('a profile cannot override the shared diagnostics fixture', () {
    final data = profile().toJson();
    (data['fixtures'] as Map)['diagnostics'] = {'prompt': 'other'};
    expect(() => ValidationProfile.fromJson(data), throwsFormatException);
  });

  test(
    'complete model-free proof passes and the importer rechecks it',
    () async {
      final events = await runDiagnostics();
      for (final id in caseIds) {
        expect(
          record(events, id)['status'],
          'PASS',
          reason: jsonEncode(record(events, id)),
        );
      }
      expect(report(events).problems, isEmpty);
    },
  );

  test('each broken diagnostics contract fails its own case', () async {
    const expected = {
      'report_threads': 'O01.load_report',
      'template': 'O01.load_report',
      'file_type': 'O01.load_report',
      'total': 'O02.observers_and_usage',
      'observer_usage': 'O02.observers_and_usage',
      'cancel_usage': 'O02.observers_and_usage',
      'grammar_accepted': 'O02.observers_and_usage',
      'observer_unregistered': 'O02.observers_and_usage',
      'perf_stale': 'O03.perf_counters',
      'unloaded_supported': 'O04.capabilities_and_metadata',
      'legacy_strategies': 'O04.capabilities_and_metadata',
    };
    for (final entry in expected.entries) {
      final events = await runDiagnostics(fault: entry.key);
      expect(record(events, entry.value)['status'], 'FAIL', reason: entry.key);
      expect(report(events).qualified, false, reason: entry.key);
    }
  });

  test('a host without the adapter leaves the pack NOT_RUN', () async {
    final events = await runDiagnostics(adapter: false);
    for (final id in caseIds) {
      expect(record(events, id)['status'], 'NOT_RUN');
      expect(record(events, id)['reason'], 'diagnostics_adapter_unavailable');
    }
  });

  test('importer rejects forged diagnostics evidence', () async {
    final events = await runDiagnostics();
    final forged = (jsonDecode(jsonEncode(events)) as List)
        .cast<Map<String, dynamic>>();
    final perf = record(forged, 'O03.perf_counters');
    ((perf['second'] as Map)['perf'] as Map)['prompt_eval_tokens'] = 5;
    final usage = record(forged, 'O02.observers_and_usage');
    ((usage['task'] as Map)['usage'] as Map)['total_tokens'] = 99;
    record(forged, 'O01.load_report')['model_file_type'] = {
      'id': 0,
      'name': 'all F32',
    };
    expect(
      report(forged).problems,
      containsAll([
        'Invalid catalog 24 case evidence: O01.load_report',
        'Invalid catalog 24 case evidence: O03.perf_counters',
        'Invalid catalog 24 case evidence: O02.observers_and_usage',
      ]),
    );
  });

  group('oracle', () {
    test('accepts only the sealed native CPU configuration', () {
      final selected = profile();
      expect(
        expectedDiagnosticsProfile(
          selected,
          web: false,
          diagnostics: cpuDiagnostics,
        ),
        isTrue,
      );
      expect(
        expectedDiagnosticsProfile(
          selected,
          web: true,
          diagnostics: cpuDiagnostics,
        ),
        isFalse,
      );
      for (final entry in {
        'backend_name': 'Metal',
        'context_size': 512,
        'reported_gpu_layers': 1,
      }.entries) {
        expect(
          expectedDiagnosticsProfile(
            selected,
            web: false,
            diagnostics: {...cpuDiagnostics, entry.key: entry.value},
          ),
          isFalse,
          reason: entry.key,
        );
      }
      final threads = ValidationProfile.fromJson(
        selected.toJson()..['threads'] = 4,
      );
      expect(
        expectedDiagnosticsProfile(
          threads,
          web: false,
          diagnostics: cpuDiagnostics,
        ),
        isFalse,
      );
    });
  });
}
