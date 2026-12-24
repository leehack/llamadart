import 'dart:convert';
import 'dart:io';

import 'package:llamadart/llamadart.dart';
import 'package:llamadart_validation/llamadart_validation.dart';
import 'package:llamadart_validation/src/placement.dart';
import 'package:llamadart_validation/src/web_profile_evidence.dart';
import 'package:test/test.dart';

import 'validation_test.dart' as harness;

Map<String, dynamic> _json(String id) =>
    jsonDecode(File('assets/profiles/$id.json').readAsStringSync())
        as Map<String, dynamic>;

ValidationProfile _profile(String id) => ValidationProfile.fromJson(_json(id));

const _litert = 'chat-litert-web-cpu';
const _gemmaLitert = 'gemma4-litert-web-gpu';
const _webgpu = 'qwen3vl-gguf-webgpu';

/// A browser engine that reports what LiteRT-LM Web through
/// `LlamaBackend.withTextHistory()` reports, and refuses what it refuses.
class _LiteRtWebEngine extends harness.FakeEngine
    implements CapabilityReceiptValidationEngine {
  _LiteRtWebEngine({String profileId = _litert})
    : selected = _profile(profileId) {
    isWeb = true;
    backendName = webPackDiagnostics(selected)['backend_name'] as String;
  }

  final ValidationProfile selected;
  String? refusal;
  Map<String, dynamic>? receipt;
  final thinkingRequests = <bool?>[];

  @override
  Future<Map<String, dynamic>> capabilityReceipt() async =>
      receipt ?? {...webPackCapabilities(selected)};

  @override
  Future<Map<String, dynamic>> diagnostics() async => {
    'backend_name': backendName,
    'context_size': 1024,
    'model_metadata': {
      for (final MapEntry(:key, :value) in webPackDiagnostics(selected).entries)
        if (key != 'backend_name' && key != 'context_size') key: value,
    },
  };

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
    thinkingRequests.add(enableThinking);
    if (toolChoice == ToolChoice.required) {
      throw LlamaUnsupportedException(
        refusal ??
            '$liteRtWebRequiredToolRefusal Use ToolChoice.auto with '
                'parallelToolCalls false, or a grammar-capable runtime such '
                'as llama.cpp.',
      );
    }
    if (selected.backend == 'web_cpu' && enableThinking == false) {
      throw LlamaUnsupportedException(
        'LiteRT-LM Web @litert-lm/core@0.21.0 chat does not expose thinking, '
        'template kwargs, language or template-clock controls. Use the model '
        'defaults.',
      );
    }
    final output = await super.generate(
      prompt,
      profile,
      raw: raw,
      maxTokens: maxTokens,
      history: history,
      stopSequences: stopSequences,
      enableThinking: enableThinking,
      tools: tools,
      toolChoice: toolChoice,
    );
    return {
      'prompt': prompt,
      if (history != null) 'messages': history.map((m) => m.toJson()).toList(),
      'max_tokens': maxTokens ?? profile.maxTokens,
      ...output,
      'thinking': '',
    };
  }
}

Future<({ValidationReport report, List<Map<String, dynamic>> events})> _run(
  harness.FakeEngine engine, {
  ValidationProfile? selected,
}) => harness.run(
  engine,
  selected: selected ?? _profile(_litert),
  environment: {'web': true, 'bridge_tag': 'fixture-bridge'},
);

Map<String, dynamic> _record(List<Map<String, dynamic>> events, String id) =>
    events.singleWhere((e) => e['type'] == 'case' && e['case_id'] == id);

void main() {
  test('Gemma 4 browser LiteRT GPU needs catalog 32 and stays unverified', () {
    final profile = _profile(_gemmaLitert);
    expect(profile.isWebPackProfile, isTrue);
    expect(profile.catalogForVersion(32)['version'], 32);
    expect(() => profile.catalogForVersion(31), throwsFormatException);
    expect(profile.caseIds, _profile(_litert).caseIds);
    expect(profile.enableThinking, isFalse);
    expect(profile.requiresAcceleratorProof, isTrue);
    final params = profile.loadParams as LiteRtLmModelParams;
    expect(params.device, ComputeDevice.gpu);
    expect(params.preferredBackend, GpuBackend.auto);
    expect(params.numberOfThreads, 0);
    expect(profile.effectiveConfig['threads'], 0);
    expect(
      () => profile.requireRunnable(web: false),
      throwsA(isA<LlamaUnsupportedException>()),
    );
    expect(() => profile.requireRunnable(web: true), returnsNormally);
    expect(webPackCapabilities(profile)['backend_name'], 'LiteRT-LM web gpu');
    expect(webPackDiagnostics(profile)['litert_lm.backend'], 'gpu');
    final placement = inspectPlacement(
      {
        'profile': profile.toJson(),
        'environment': {'web': true},
      },
      [],
      'ggml_webgpu: adapter_info: vendor: apple',
    );
    expect(placement['required'], isTrue);
    expect(placement['verified'], isFalse);
    expect(placement['placement'], 'unverified');
    expect(
      placement['reason'],
      contains('LiteRT-LM Web exposes no native WebGPU placement log'),
    );
  });

  test('both Web pack profiles parse and need catalog 28', () {
    expect(webProfileCatalogVersion, 28);
    for (final id in [_litert, _webgpu]) {
      final profile = _profile(id);
      expect(profile.isWebPackProfile, isTrue, reason: id);
      expect(profile.catalogForVersion(28)['version'], 28);
      for (var version = 1; version < 28; version++) {
        expect(
          () => profile.catalogForVersion(version),
          throwsFormatException,
          reason: '$id $version',
        );
      }
    }
    for (final id in [
      'chat-gguf-webgpu',
      'decision-gguf-webgpu',
      'qwen3vl-gguf-cpu',
      'chat-litert-cpu',
    ]) {
      expect(_profile(id).isWebPackProfile, isFalse, reason: id);
    }
  });

  test('LiteRT-LM Web CPU selects history and tools on the Web only', () {
    final profile = _profile(_litert);
    expect(profile.caseIds, [
      'C01.load',
      'C06.history',
      'C09.reload',
      'C12.recovery',
      'C07.tools',
      'C07.tools.auto_text',
    ]);
    final omitted = {
      for (final row in (profile.catalog['cases'] as List).cast<Map>())
        if (row['selected'] != true) row['id']: row['omission_reason'],
    };
    expect(omitted['C02.unicode'], 'litert_web_tokenize_unsupported');
    expect(omitted['C12.grammar'], 'litert_grammar_unsupported');
    for (final id in ['C03.raw', 'C04.hello', 'C08.cancel', 'B01.1']) {
      expect(omitted[id], 'outside_litert_web_history_tools_scope');
    }
    expect(omitted['M01.tool_result_image'], 'no_vision_projector_locked');
    expect(
      () => profile.requireRunnable(),
      throwsA(isA<LlamaUnsupportedException>()),
    );
    profile.requireRunnable(web: true);
    final params = profile.loadParams as LiteRtLmModelParams;
    expect(params.device, ComputeDevice.cpu);
    expect(params.preferredBackend, GpuBackend.cpu);
    expect(params.numberOfThreads, 0);
    expect(params.gpuLayers, 0);
    expect(profile.requiresAcceleratorProof, isFalse);
    final config = profile.effectiveConfig;
    expect(config['backend'], 'web_cpu');
    expect(config['threads'], 0);
    expect(config['gpu_layers_hint'], 0);
    expect(config['enable_thinking'], isTrue);
  });

  test('only WebGPU needs placement proof among catalog 28 profiles', () {
    Map<String, dynamic> placement(String id) => inspectPlacement(
      {
        'schema_version': 2,
        'profile': _json(id),
        'catalog': {'version': 28},
      },
      const [],
      null,
    );
    expect(_profile(_litert).requiresAcceleratorProof, isFalse);
    expect(placement(_litert), {
      'required': false,
      'verified': true,
      'reason': 'not_required',
    });
    expect(_profile(_webgpu).requiresAcceleratorProof, isTrue);
    expect(placement(_webgpu), containsPair('verified', false));
    expect(placement(_webgpu), containsPair('required', true));
  });

  test('WebGPU tool-result media runs only on the Web host', () {
    final profile = _profile(_webgpu);
    expect(profile.toolResultProjector, isNotNull);
    expect(profile.caseIds, contains('M01.tool_result_image'));
    expect(profile.engineCreateCaseTimeout, const Duration(minutes: 3));
    expect(
      () => profile.requireRunnable(),
      throwsA(isA<LlamaUnsupportedException>()),
    );
    profile.requireRunnable(web: true);
    for (final id in ['qwen3vl-gguf-cpu', 'qwen3vl-gguf-metal']) {
      expect(
        () => _profile(id).requireRunnable(web: true),
        throwsA(isA<LlamaUnsupportedException>()),
        reason: id,
      );
    }
  });

  test('the manifest refuses malformed Web pack profiles', () {
    final litert = _json(_litert);
    final webgpu = _json(_webgpu);
    for (final (label, bad) in <(String, Map<String, dynamic>)>[
      ('GGUF web_cpu', {...litert, 'runtime': 'gguf'}),
      ('thinking off', {...litert, 'enable_thinking': false}),
      ('thinking unset', {...litert}..remove('enable_thinking')),
      ('thread count', {...litert, 'threads': 4}),
      ('quick', {...litert, 'selection': 'quick'}..remove('focus_features')),
      (
        'history only',
        {
          ...litert,
          'focus_features': ['history'],
        },
      ),
      ('history controls', {...litert, 'history_controls': true}),
      ('create timeout', {...litert, 'engine_create_case_timeout_ms': 90000}),
      (
        'raw model',
        {
          ...litert,
          'model': {...litert['model'] as Map, 'kind': 'raw'},
        },
      ),
      (
        'WebGPU multimodal chat',
        {
          ...webgpu,
          'focus_features': ['multimodal_chat'],
        },
      ),
      (
        'create timeout on GGUF CPU',
        _json('chat-gguf-cpu')..['engine_create_case_timeout_ms'] = 90000,
      ),
    ]) {
      expect(
        () => ValidationProfile.fromJson(bad),
        throwsFormatException,
        reason: label,
      );
    }
  });

  test('LiteRT-LM Web tool turns keep the model thinking default', () async {
    final engine = _LiteRtWebEngine();
    final result = await _run(engine);
    final tools = _record(result.events, 'C07.tools');
    expect(tools['status'], 'PASS');
    expect(tools['required_documented_web_rejection'], isTrue);
    expect(_record(result.events, 'C07.tools.auto_text')['status'], 'PASS');
    expect(engine.thinkingRequests, isNot(contains(false)));
    expect(result.report.problems, isEmpty);
  });

  test(
    'Gemma 4 browser LiteRT GPU passes scoped cases with thinking off',
    () async {
      final engine = _LiteRtWebEngine(profileId: _gemmaLitert);
      final profile = engine.selected;
      final result = await _run(engine, selected: profile);
      for (final id in profile.caseIds) {
        expect(_record(result.events, id)['status'], 'PASS', reason: id);
      }
      expect(
        _record(
          result.events,
          'C07.tools',
        )['required_documented_web_rejection'],
        isTrue,
      );
      expect(engine.thinkingRequests, contains(false));
      expect(engine.thinkingRequests, isNot(contains(true)));
      expect(result.report.problems, isEmpty);
      expect(result.report.qualified, isFalse);
      expect(
        result.report.qualificationGaps,
        contains('accelerator_evidence_missing'),
      );
    },
  );

  test('only the LiteRT-LM Web refusal passes a LiteRT-LM Web required '
      'trial', () async {
    for (final (label, engine) in [
      (
        'WebGPU lazy-grammar refusal',
        _LiteRtWebEngine()
          ..refusal =
              'ToolChoice.required for Qwen3-Coder XML tool calling needs a '
              'lazy tool-call grammar.',
      ),
      ('native host', _LiteRtWebEngine()..isWeb = false),
      ('other refusal', _LiteRtWebEngine()..refusal = 'ToolChoice.required'),
    ]) {
      final result = await _run(engine);
      expect(
        _record(result.events, 'C07.tools')['status'],
        isNot('PASS'),
        reason: label,
      );
    }
  });

  test(
    'Web tool evidence accepts only the qualified LiteRT-LM versions',
    () async {
      final profile = _profile(_litert);
      final result = await _run(_LiteRtWebEngine());
      const refusal =
          'LiteRT-LM Web @litert-lm/core@VERSION exposes neither '
          'ToolChoice.required enforcement nor a parallel tool-call switch.';
      for (final (message, accepted) in [
        (refusal.replaceFirst('VERSION', '0.20.0'), true),
        (refusal.replaceFirst('VERSION', '0.20.1'), true),
        (refusal.replaceFirst('VERSION', '0.21.0'), true),
        (refusal.replaceFirst('VERSION', '0.19.0'), false),
        ('ToolChoice.required needs a lazy tool-call grammar.', false),
        ('ToolChoice.required is unsupported.', false),
      ]) {
        final record =
            jsonDecode(jsonEncode(_record(result.events, 'C07.tools')))
                as Map<String, dynamic>;
        (record['trials'] as List)[1]['message'] = message;
        expect(
          validWebPackCaseEvidence('C07.tools', record, profile, web: true),
          accepted,
          reason: message,
        );
      }
    },
  );

  test('load cases record the public capability report', () async {
    final result = await _run(_LiteRtWebEngine());
    for (final id in ['C01.load', 'C09.reload', 'C12.recovery']) {
      final record = _record(result.events, id);
      expect(record['status'], 'PASS', reason: id);
      expect(
        record['capabilities'],
        webPackCapabilities(_profile(_litert)),
        reason: id,
      );
    }
    final forged = await _run(
      _LiteRtWebEngine()..receipt = webPackCapabilities(_profile(_webgpu)),
    );
    expect(_record(forged.events, 'C01.load')['status'], 'PASS');
    expect(
      forged.report.problems,
      containsAll([
        'Invalid Web pack case evidence: C01.load',
        'Invalid Web pack case evidence: C09.reload',
        'Invalid Web pack case evidence: C12.recovery',
      ]),
    );
    final missing = await _run(_NoReceiptEngine());
    final load = _record(missing.events, 'C01.load');
    expect(load['status'], 'FAIL');
    expect(load['reason'], 'Engine did not report its public capabilities');
  });
  test('the verifier pins each load receipt field against forgery', () {
    for (final (id, otherId) in [(_litert, _webgpu), (_webgpu, _litert)]) {
      final profile = _profile(id);
      final other = _profile(otherId);
      bool valid(Map<String, dynamic> record, {bool web = true}) =>
          validWebPackCaseEvidence('C01.load', record, profile, web: web);
      expect(valid(_loadRecord(profile)), isTrue, reason: id);
      expect(valid(_loadRecord(profile), web: false), isFalse, reason: id);
      expect(valid(_loadRecord(other)), isFalse, reason: id);
      for (final field in ['diagnostics', 'capabilities']) {
        expect(valid(_loadRecord(profile)..remove(field)), isFalse);
        expect(valid(_loadRecord(profile)..[field] = 'x'), isFalse);
      }
      final pins = webPackDiagnostics(profile);
      final otherPins = webPackDiagnostics(other);
      for (final key in pins.keys) {
        for (final MapEntry(key: label, value: forge) in _forgeries(
          key,
          pins,
          otherPins,
        ).entries) {
          final record = _loadRecord(profile);
          final diagnostics = record['diagnostics'] as Map;
          forge(
            _topLevelDiagnostics.contains(key)
                ? diagnostics
                : diagnostics['model_metadata'] as Map,
          );
          expect(valid(record), isFalse, reason: '$id $key $label');
        }
      }
      final capabilities = webPackCapabilities(profile);
      final otherCapabilities = webPackCapabilities(other);
      for (final key in capabilities.keys) {
        for (final MapEntry(key: label, value: forge) in _forgeries(
          key,
          capabilities,
          otherCapabilities,
        ).entries) {
          final record = _loadRecord(profile);
          forge(record['capabilities'] as Map);
          expect(
            valid(record),
            isFalse,
            reason: '$id capabilities $key $label',
          );
        }
      }
      final extra = _loadRecord(profile);
      (extra['capabilities'] as Map)['supports_audio'] = false;
      expect(valid(extra), isFalse, reason: '$id extra capability');
    }
  });

  test('the verifier pins LiteRT-LM Web history and tool turns', () async {
    final profile = _profile(_litert);
    final result = await _run(_LiteRtWebEngine());
    Map<String, dynamic> copy(String id) =>
        jsonDecode(jsonEncode(_record(result.events, id)))
            as Map<String, dynamic>;
    final cases = {
      'C06.history': <String, void Function(Map<String, dynamic>)>{
        'wrong answer': (r) => r['content'] = 'BLUE-8',
        'thinking off': (r) => r['enable_thinking'] = false,
        'tool call delta': (r) => r['tool_call_deltas'] = [{}],
        'length finish': (r) => r['finish_reasons'] = ['length'],
        'missing turn': (r) => (r['messages'] as List).removeAt(2),
        'incomplete stream': (r) => r['stream_completed'] = false,
        'missing messages': (r) => r.remove('messages'),
      },
      'C07.tools': {
        'two trials': (r) => (r['trials'] as List).removeLast(),
        'auto name': (r) =>
            (r['trials'] as List)[0]['reconstructed_name'] = 'get_time',
        'auto arguments': (r) =>
            (r['trials'] as List)[0]['reconstructed_arguments'] = {
              'city': 'Paris',
            },
        'auto thinking off': (r) =>
            (r['trials'] as List)[0]['enable_thinking'] = false,
        'followup answer': (r) =>
            (r['trials'] as List)[0]['tool_result_followup']['content'] = '18',
        'followup tool message': (r) =>
            ((r['trials'] as List)[0]['tool_result_followup']['messages']
                    as List)[2]['content'] =
                '{}',
        'required refusal': (r) => (r['trials'] as List)[1]['message'] =
            'ToolChoice.required for Qwen3-Coder XML tool calling needs a '
            'lazy tool-call grammar.',
        'required not documented': (r) =>
            (r['trials'] as List)[1]['documented_web_rejection'] = false,
        'none tool call': (r) =>
            (r['trials'] as List)[2]['tool_call_deltas'] = [{}],
        'none empty': (r) => (r['trials'] as List)[2]['content'] = ' ',
        'recovery tools': (r) => (r['recovery'] as Map)['tools'] = [],
        'recovery text': (r) => (r['recovery'] as Map)['content'] = '',
        'no rejection flag': (r) =>
            r.remove('required_documented_web_rejection'),
      },
      'C07.tools.auto_text': {
        'tool call delta': (r) => r['tool_call_deltas'] = [{}],
        'other prompt': (r) => r['prompt'] = 'Say hello.',
        'no tools': (r) => r['tools'] = [],
        'required choice': (r) => r['tool_choice'] = 'required',
        'thinking off': (r) => r['enable_thinking'] = false,
      },
    };
    for (final MapEntry(key: id, value: forgeries) in cases.entries) {
      expect(
        validWebPackCaseEvidence(id, copy(id), profile, web: true),
        isTrue,
        reason: id,
      );
      for (final MapEntry(key: label, value: forge) in forgeries.entries) {
        final record = copy(id);
        forge(record);
        expect(
          validWebPackCaseEvidence(id, record, profile, web: true),
          isFalse,
          reason: '$id $label',
        );
      }
    }
  });
}

const _topLevelDiagnostics = {'backend_name', 'context_size'};

Map<String, dynamic> _loadRecord(ValidationProfile profile) {
  final pins = webPackDiagnostics(profile);
  return {
    'case_id': 'C01.load',
    'status': 'PASS',
    'diagnostics': {
      for (final key in _topLevelDiagnostics) key: pins[key],
      'model_metadata': {
        for (final MapEntry(:key, :value) in pins.entries)
          if (!_topLevelDiagnostics.contains(key)) key: value,
      },
    },
    'capabilities': {...webPackCapabilities(profile)},
  };
}

Object? _wrong(Object? value) => switch (value) {
  bool() => !value,
  int() => value + 1,
  String() => '${value}x',
  List() => ['audio'],
  _ => throw StateError('$value'),
};

Object? _malformed(Object? value) => value is String ? [value] : '$value';

/// Each forgery of [key]: a wrong-but-well-formed value, the other Web pack
/// profile's value, a missing field and a malformed one.
Map<String, void Function(Map)> _forgeries(
  String key,
  Map<String, Object?> pins,
  Map<String, Object?> otherPins,
) => {
  'wrong': (m) => m[key] = _wrong(pins[key]),
  if (otherPins.containsKey(key) && otherPins[key] != pins[key])
    'other profile': (m) => m[key] = otherPins[key],
  'missing': (m) => m.remove(key),
  'malformed': (m) => m[key] = _malformed(pins[key]),
};

class _NoReceiptEngine extends harness.FakeEngine {
  _NoReceiptEngine() {
    isWeb = true;
  }
}
