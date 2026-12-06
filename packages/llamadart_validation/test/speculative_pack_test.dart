import 'dart:convert';
import 'dart:io';

import 'package:llamadart_validation/llamadart_validation.dart';
import 'package:llamadart_validation/src/speculative_evidence.dart';
import 'package:test/test.dart';

import 'validation_test.dart' as harness;

const cpuDiagnostics = {
  'backend_name': 'CPU',
  'context_size': 256,
  'reported_gpu_layers': 0,
};
const litertDiagnostics = {
  'backend_name': 'LiteRT-LM cpu',
  'context_size': 1024,
  'reported_gpu_layers': 0,
};
const caseIds = [
  'F01.capability',
  'F02.ngram',
  'F03.draft_model',
  'F04.guards',
];

ValidationProfile profile([String id = 'speculative-gguf-cpu']) =>
    ValidationProfile.fromJson(
      jsonDecode(File('assets/profiles/$id.json').readAsStringSync())
          as Map<String, dynamic>,
    );

/// Greedy speculative runs shaped like the recorded Stories15M CPU run, or a
/// LiteRT-LM bundle without a drafter; [fault] breaks one contract.
class SpeculativeEngine extends harness.FakeEngine
    implements SpeculativeValidationEngine {
  SpeculativeEngine({required this.litert}) {
    backendName = litert ? 'LiteRT-LM cpu' : 'CPU';
  }

  final bool litert;
  String? fault;
  final configs = <Map<String, Object>?>[];

  @override
  Future<Map<String, dynamic>> diagnostics() async =>
      litert ? {...litertDiagnostics} : {...cpuDiagnostics};

  @override
  Future<List<String>> speculativeStrategies() async => litert
      ? (fault == 'litert_strategies' ? ['mtp'] : <String>[])
      : [
          'backendDefault',
          'draftSimple',
          if (fault != 'no_ngram_strategy') 'ngramSimple',
        ];

  Map<String, dynamic> _rejected(String type) => {
    'error_type': type,
    'llama_exception': true,
    'unsupported': type == 'LlamaUnsupportedException',
  };

  @override
  Future<Map<String, dynamic>> speculativeRun(
    String prompt, {
    required int maxTokens,
    required bool chat,
    Map<String, Object>? config,
  }) async {
    configs.add(config);
    final strategy = config?['strategy'];
    if (litert) {
      if (strategy == null) return {'content': 'Hello!', 'perf': null};
      if (fault == 'litert_accepts') return {'content': 'Hello!'};
      return _rejected(
        fault == 'litert_untyped'
            ? 'LlamaStateException'
            : 'LlamaUnsupportedException',
      );
    }
    if (strategy == 'mtp') {
      return fault == 'mtp_accepted'
          ? {'content': ' I like the red ball.'}
          : _rejected('LlamaUnsupportedException');
    }
    if (strategy == 'draftSimple' &&
        (config!['draft_model'] as String).endsWith('.missing')) {
      return _rejected('LlamaModelException');
    }
    final drafted = strategy != null || fault == 'baseline_drafts';
    final accepted = fault == 'no_accept' ? 0 : 18;
    return {
      'content': fault == 'diverge' && strategy != null
          ? ' I like the blue ball.'
          : ' I like the red ball.',
      'perf': {
        'prompt_eval_tokens': 25,
        'eval_tokens': maxTokens,
        'speculative_draft_tokens': drafted ? 18 : null,
        'speculative_accepted_draft_tokens': drafted ? accepted : null,
        'speculative_draft_attempts': drafted ? 5 : null,
      },
    };
  }
}

Future<(List<Map<String, dynamic>>, SpeculativeEngine)> runSpeculative({
  String? fault,
  bool litert = false,
  bool adapter = true,
}) async {
  final engine = SpeculativeEngine(litert: litert)..fault = fault;
  final events = <Map<String, dynamic>>[];
  await ValidationRunner(
    profile: profile(
      litert ? 'speculative-litert-cpu' : 'speculative-gguf-cpu',
    ),
    engine: adapter ? engine : harness.FakeEngine(),
    emit: (event) async => events.add(event),
  ).run(
    litert ? 'model.litertlm' : 'model.gguf',
    runId: 'speculative-test',
    environment: {
      'source_commit': 'a' * 40,
      'source_dirty': false,
      'hook_sha256': 'b' * 64,
      'native_tag': 'v0.7.0-2',
    },
  );
  return (events, engine);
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
      expect(
        tiny.catalogForVersion(version)['features'],
        isNot(contains('speculative_decoding')),
      );
      expect(
        tiny.catalogForVersion(version)['fixtures'],
        isNot(contains('speculative_decoding')),
      );
    }
  });

  test('the LiteRT profile runs only the capability refusal', () {
    final litert = profile('speculative-litert-cpu');
    expect(litert.caseIds.where((id) => id.startsWith('F')), [
      'F01.capability',
    ]);
    final omitted = (litert.catalog['cases'] as List).cast<Map>().where(
      (c) => (c['id'] as String).startsWith('F') && c['selected'] == false,
    );
    expect(omitted.map((c) => c['omission_reason']).toSet(), {
      'litert_speculative_unsupported',
    });
  });

  test('a profile cannot override the shared speculative fixture', () {
    final data = profile().toJson();
    (data['fixtures'] as Map)['speculative_decoding'] = {'prompt': 'other'};
    expect(() => ValidationProfile.fromJson(data), throwsFormatException);
  });

  test(
    'native proof passes, self-drafts and the importer rechecks it',
    () async {
      final (events, engine) = await runSpeculative();
      for (final id in caseIds) {
        expect(
          record(events, id)['status'],
          'PASS',
          reason: jsonEncode(record(events, id)),
        );
      }
      expect(report(events).problems, isEmpty);
      expect(
        engine.configs.whereType<Map>().map((c) => c['draft_model']).toSet(),
        {null, 'model.gguf', 'model.gguf.missing'},
      );
    },
  );

  test('LiteRT proof requires a typed refusal and recovery', () async {
    final (events, _) = await runSpeculative(litert: true);
    expect(
      record(events, 'F01.capability')['status'],
      'PASS',
      reason: jsonEncode(record(events, 'F01.capability')),
    );
    expect(report(events).problems, isEmpty);
    for (final fault in [
      'litert_strategies',
      'litert_accepts',
      'litert_untyped',
    ]) {
      final (broken, _) = await runSpeculative(litert: true, fault: fault);
      expect(record(broken, 'F01.capability')['status'], 'FAIL', reason: fault);
    }
  });

  test('each broken speculative contract fails its own case', () async {
    const expected = {
      'no_ngram_strategy': 'F01.capability',
      'no_accept': 'F02.ngram',
      'diverge': 'F03.draft_model',
      'baseline_drafts': 'F02.ngram',
      'mtp_accepted': 'F04.guards',
    };
    for (final entry in expected.entries) {
      final (events, _) = await runSpeculative(fault: entry.key);
      expect(record(events, entry.value)['status'], 'FAIL', reason: entry.key);
      expect(report(events).qualified, false, reason: entry.key);
    }
  });

  test('a host without the adapter leaves the pack NOT_RUN', () async {
    final (events, _) = await runSpeculative(adapter: false);
    for (final id in caseIds) {
      expect(record(events, id)['status'], 'NOT_RUN');
    }
  });

  test('importer rejects forged speculative evidence', () async {
    final (events, _) = await runSpeculative();
    final forged = (jsonDecode(jsonEncode(events)) as List)
        .cast<Map<String, dynamic>>();
    ((record(forged, 'F03.draft_model')['draft'] as Map)['perf']
            as Map)['speculative_accepted_draft_tokens'] =
        0;
    expect(
      report(forged).problems,
      contains('Invalid catalog 24 case evidence: F03.draft_model'),
    );
  });

  test('importer rejects forged LiteRT refusal receipts', () async {
    final (events, _) = await runSpeculative(litert: true);
    expect(report(events).problems, isEmpty);
    List<Map<String, dynamic>> copy() =>
        (jsonDecode(jsonEncode(events)) as List).cast<Map<String, dynamic>>();

    final gpu = copy();
    for (final event in gpu.where((e) => e['diagnostics'] is Map)) {
      (event['diagnostics'] as Map)['backend_name'] = 'LiteRT-LM gpu';
    }
    final untyped = copy();
    (record(untyped, 'F01.capability')['ngram_rejection'] as Map)
      ..['error_type'] = 'LlamaStateException'
      ..['llama_exception'] = false;
    final otherModel = copy();
    final manifest = otherModel.first;
    final data = profile('speculative-litert-cpu').toJson()
      ..['model'] = profile('gemma4-litert-cpu').model;
    final gemma = ValidationProfile.fromJson(data);
    manifest
      ..['profile'] = gemma.toJson()
      ..['profile_hash'] = jsonHash(gemma.toJson())
      ..['effective_config'] = gemma.effectiveConfig
      ..['config_hash'] = jsonHash(gemma.effectiveConfig)
      ..['catalog'] = gemma.catalog
      ..['catalog_hash'] = jsonHash(gemma.catalog);

    for (final (name, forged) in [
      ('GPU diagnostics on a CPU receipt', gpu),
      ('untyped refusal', untyped),
      ('unlocked LiteRT bundle', otherModel),
    ]) {
      final parsed = report(forged);
      expect(parsed.problems, [
        'Invalid catalog 24 case evidence: F01.capability',
      ], reason: name);
      expect(parsed.assertionsPassed, isFalse, reason: name);
    }
  });

  test('oracle separates native, LiteRT and unqualified hosts', () {
    expect(
      expectedSpeculativeCapability(
        profile(),
        web: false,
        diagnostics: cpuDiagnostics,
      ),
      isTrue,
    );
    expect(
      expectedSpeculativeCapability(
        profile('speculative-litert-cpu'),
        web: false,
        diagnostics: litertDiagnostics,
      ),
      isFalse,
    );
    final gemma = profile('gemma4-litert-cpu').toJson()
      ..['selection'] = 'focused'
      ..['focus_features'] = ['speculative_decoding'];
    for (final (litert, diagnostics) in [
      (ValidationProfile.fromJson(gemma), litertDiagnostics),
      (
        profile('speculative-litert-cpu'),
        {...litertDiagnostics, 'backend_name': 'LiteRT-LM gpu'},
      ),
    ]) {
      expect(
        expectedSpeculativeCapability(
          litert,
          web: false,
          diagnostics: diagnostics,
        ),
        isNull,
      );
    }
    expect(
      expectedSpeculativeCapability(
        profile(),
        web: true,
        diagnostics: cpuDiagnostics,
      ),
      isNull,
    );
    expect(
      expectedSpeculativeCapability(
        profile(),
        web: false,
        diagnostics: {...cpuDiagnostics, 'backend_name': 'Metal'},
      ),
      isNull,
    );
  });
}
