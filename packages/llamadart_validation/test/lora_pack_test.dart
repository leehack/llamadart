import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:llamadart/llamadart.dart';
import 'package:llamadart_validation/llamadart_validation.dart';
import 'package:test/test.dart';

ValidationProfile readProfile(String id) => ValidationProfile.fromJson(
  jsonDecode(File('assets/profiles/$id.json').readAsStringSync())
      as Map<String, dynamic>,
);

Map<String, dynamic> caseRecord(List<Map<String, dynamic>> events, String id) =>
    events.singleWhere((e) => e['case_id'] == id && e['type'] == 'case');

ValidationReport importEvents(List<Map<String, dynamic>> events) =>
    ValidationReport.parse(events.map(jsonEncode).join('\n'));

class RecordingCpuEngine implements LlamaEngine {
  RecordingCpuEngine({this.liteRt = false});

  final bool liteRt;
  final calls = <String>[];
  late ModelParams loadedParams;
  bool ready = false;

  @override
  bool get isReady => ready;
  @override
  Future<String> getBackendName() async => liteRt ? 'LiteRT-LM cpu' : 'CPU';
  @override
  Future<int> getContextSize() async => loadedParams.contextSize;
  @override
  Future<int?> getResolvedGpuLayers() async => 0;
  @override
  Future<Map<String, String>> getMetadata() async => {};
  @override
  Future<void> dispose() async {
    ready = false;
  }

  @override
  Future<void> setModel(
    LlamaModel model, {
    ModelParams params = const ModelParams(),
    ModelLoadOptions download = ModelLoadOptions.defaults,
    ModelDownloadProgressCallback? onProgress,
  }) async {
    loadedParams = params;
    if (params is LiteRtLmModelParams && params.loras.isNotEmpty) {
      calls.add('load_with_adapter');
      ready = false;
      throw LlamaUnsupportedException('test refusal');
    }
    calls.add('load');
    ready = true;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _LoraEngine extends RecordingCpuEngine {
  _LoraEngine({super.liteRt});

  double scale = 0;
  Future<void>? generationGate;
  int scoreCalls = 0;

  @override
  void cancelGeneration() {}
  bool get adapted => scale == 1;

  @override
  Future<void> setLoraSource(
    ModelSource source, {
    double scale = 1,
    ModelLoadOptions download = ModelLoadOptions.defaults,
    ModelDownloadProgressCallback? onProgress,
  }) async {
    calls.add('setLoraSource:${source.path}:$scale');
    if (liteRt) throw LlamaUnsupportedException('test runtime refusal');
    if (source.path != 'adapter.gguf') {
      throw LlamaModelException('test bad file');
    }
    this.scale = scale;
  }

  @override
  Future<void> setLora(String path, {double scale = 1}) async {
    calls.add('setLora:$path:$scale');
    this.scale = scale;
  }

  @override
  Future<void> removeLoraSource(ModelSource source) async {
    expect(source.path, 'adapter.gguf');
    calls.add('removeLoraSource');
    scale = 0;
  }

  @override
  Future<void> removeLora(String path) async {
    expect(path, 'adapter.gguf');
    calls.add('removeLora');
    scale = 0;
  }

  @override
  Future<void> clearLoras() async {
    calls.add('clearLoras');
    scale = 0;
  }

  @override
  Stream<String> generate(
    String prompt, {
    GenerationParams params = const GenerationParams(),
    List<LlamaContentPart>? parts,
  }) async* {
    expect(ready, isTrue);
    expect(prompt, 'Once upon a time');
    expect([params.temp, params.maxTokens, params.seed], [0, 24, 1]);
    await generationGate;
    yield adapted ? 'Adapted continuation' : 'Baseline continuation';
  }

  @override
  Future<LlamaNextTokenScores> scoreNextToken(
    String prompt, {
    List<int> candidates = const [],
    int topK = 0,
    bool reusePromptPrefix = GenerationParams.defaultReusePromptPrefix,
  }) async {
    expect(prompt, 'Once upon a time');
    expect(topK, 8);
    scoreCalls++;
    return LlamaNextTokenScores(
      candidates: [],
      top: [
        for (var i = 0; i < topK; i++)
          LlamaTokenLogprob(
            token: i,
            logprob: -i - (adapted ? 0.5 : 0.25),
            bytes: [65 + i],
          ),
      ],
      promptTokens: 4,
    );
  }

  @override
  Stream<LlamaCompletionChunk> create(
    List<LlamaChatMessage> messages, {
    GenerationParams? params,
    List<ToolDefinition>? tools,
    ToolChoice? toolChoice,
    bool parallelToolCalls = false,
    bool enableThinking = true,
    Map<String, dynamic>? responseFormat,
    String? sourceLangCode,
    String? targetLangCode,
    Map<String, dynamic>? chatTemplateKwargs,
    DateTime? templateNow,
  }) async* {
    expect(ready, isTrue);
    expect(enableThinking, isFalse);
    expect(
      messages.single.toJson()['content'],
      'Reply with only the word hello.',
    );
    calls.add('chat');
    yield LlamaCompletionChunk(
      id: 'test',
      object: 'chat.completion.chunk',
      created: 0,
      model: 'model',
      choices: [
        LlamaCompletionChunkChoice(
          index: 0,
          delta: LlamaCompletionChunkDelta(content: 'hello'),
          finishReason: 'stop',
        ),
      ],
    );
  }
}

Future<List<Map<String, dynamic>>> _loraEvents(
  _LoraEngine engine, {
  bool prepared = true,
  Duration timeout = const Duration(seconds: 60),
  ValidationEventSink? onEvent,
}) async {
  final profile = readProfile(
    engine.liteRt ? 'lora-litert-cpu' : 'lora-gguf-cpu',
  );
  final events = <Map<String, dynamic>>[];
  final lock = profile.loraAdapter;
  await ValidationRunner(
    profile: profile,
    engine: PublicValidationEngine(
      engineFactory: () => engine,
      loraPath: engine.liteRt ? null : 'adapter.gguf',
    ),
    loraGuardPaths: (missing: 'missing.gguf', corrupt: 'corrupt.gguf'),
    caseTimeout: timeout,
    emit: (event) async {
      events.add(event);
      await onEvent?.call(event);
    },
  ).run(
    profile.filename,
    runId: 'lora-test',
    environment: {},
    preparation: {
      if (lock != null && prepared)
        'lora': {
          'verified': true,
          'sha256': lock['sha256'],
          'bytes': lock['bytes'],
        },
    },
  );
  return events;
}

void main() {
  test('LoRA case declarations and historical catalog hashes', () {
    final gguf = readProfile('lora-gguf-cpu');
    final litert = readProfile('lora-litert-cpu');
    expect(gguf.caseIds, [
      'C01.load',
      'L01.apply_and_scale',
      'L02.remove_and_clear',
      'L03.guards',
    ]);
    expect(litert.caseIds, ['C01.load', 'L03.guards']);
    final omissions = (litert.catalog['cases'] as List).cast<Map>();
    expect(
      omissions
          .where(
            (row) => [
              'L01.apply_and_scale',
              'L02.remove_and_clear',
            ].contains(row['id']),
          )
          .map((row) => row['omission_reason']),
      everyElement('litert_lora_unsupported'),
    );
    final tiny = readProfile('tiny-gguf-cpu');
    expect(validationCatalogVersion, greaterThanOrEqualTo(27));
    for (final version in [24, 25]) {
      for (final id in gguf.caseIds.skip(1)) {
        expect(catalogDeclaresCase(id, version), isFalse, reason: id);
      }
      expect(() => gguf.catalogForVersion(version), throwsFormatException);
      expect(() => litert.catalogForVersion(version), throwsFormatException);
      final catalog = tiny.catalogForVersion(version);
      expect(catalog['features'], isNot(contains('lora')));
      expect(catalog['fixtures'], isNot(contains('lora')));
    }
    for (final id in gguf.caseIds.skip(1)) {
      expect(catalogDeclaresCase(id, 26), isTrue, reason: id);
    }
    expect(gguf.catalogForVersion(26)['features'], contains('lora'));
    expect(gguf.catalogForVersion(26)['fixtures'], contains('lora'));
    expect(
      jsonHash(tiny.effectiveConfig),
      '9c5c0f5a1d6b39dbe91404162dd889857fac031104505e35cd13bdd67233211c',
    );
    expect(
      jsonHash(tiny.catalogForVersion(24)),
      '83f56a9d9b9fe0e6d54a79a5b74adcfc5eab20ed77dddb676174c24add9d004c',
    );
  });

  test(
    'GGUF LoRA calls apply, scale, remove and clear through the public engine',
    () async {
      final engine = _LoraEngine();
      final events = await _loraEvents(engine);
      expect(importEvents(events).problems, isEmpty);
      expect(
        events.where((e) => e['type'] == 'case').map((e) => e['status']),
        everyElement('PASS'),
      );
      expect(engine.calls, [
        'load',
        'setLoraSource:adapter.gguf:1.0',
        'setLoraSource:adapter.gguf:0.0',
        'setLoraSource:adapter.gguf:1.0',
        'clearLoras',
        'setLoraSource:adapter.gguf:1.0',
        'removeLoraSource',
        'setLora:adapter.gguf:1.0',
        'removeLora',
        'setLoraSource:adapter.gguf:1.0',
        'clearLoras',
        'clearLoras',
        'setLoraSource:missing.gguf:1.0',
        'setLoraSource:corrupt.gguf:1.0',
      ]);
    },
  );

  test(
    'import rejects unchanged adapted text and altered scale-zero scores',
    () async {
      final events = await _loraEvents(_LoraEngine());
      final record = caseRecord(events, 'L01.apply_and_scale');
      expect(record['status'], 'PASS');
      final baseline = record['baseline'] as Map;
      final adapted = record['scale_one'] as Map;
      final repeat = record['repeat_scale_one'] as Map;
      final adaptedText = adapted['text'];
      adapted['text'] = repeat['text'] = baseline['text'];
      expect(
        importEvents(events).problems,
        contains(
          'Invalid LoRA or text embedding case evidence: L01.apply_and_scale',
        ),
      );
      adapted['text'] = repeat['text'] = adaptedText;
      record['scale_zero'] = {...baseline, 'top': adapted['top']};
      expect(
        importEvents(events).problems,
        contains(
          'Invalid LoRA or text embedding case evidence: L01.apply_and_scale',
        ),
      );
    },
  );

  test(
    'LiteRT runtime recovery needs no reload and load-time recovery reloads',
    () async {
      final engine = _LoraEngine(liteRt: true);
      final events = await _loraEvents(engine);
      final record = caseRecord(events, 'L03.guards');
      expect(record['status'], 'PASS');
      expect(importEvents(events).problems, isEmpty);
      expect(engine.calls, [
        'load',
        'chat',
        'setLoraSource:missing.gguf:1.0',
        'chat',
        'setLoraSource:corrupt.gguf:1.0',
        'chat',
        'load_with_adapter',
        'load',
        'chat',
      ]);
      (record['load_time']['refusal'] as Map)['ready'] = true;
      expect(
        importEvents(events).problems,
        contains('Invalid LoRA or text embedding case evidence: L03.guards'),
      );
    },
  );

  test(
    'import rejects a LiteRT load-time refusal without a ready reload',
    () async {
      final events = await _loraEvents(_LoraEngine(liteRt: true));
      final loadTime = caseRecord(events, 'L03.guards')['load_time'] as Map;
      expect(importEvents(events).problems, isEmpty);

      loadTime['ready_after_reload'] = false;
      expect(
        importEvents(events).problems,
        contains('Invalid LoRA or text embedding case evidence: L03.guards'),
      );
      loadTime.remove('ready_after_reload');
      expect(
        importEvents(events).problems,
        contains('Invalid LoRA or text embedding case evidence: L03.guards'),
      );
    },
  );

  test('a timed-out LoRA generation does not start token scoring', () async {
    final gate = Completer<void>();
    final engine = _LoraEngine()..generationGate = gate.future;
    final events = await _loraEvents(
      engine,
      timeout: const Duration(milliseconds: 100),
      onEvent: (event) async {
        if (event['status'] == 'ERROR' &&
            event['case_id'] == 'L01.apply_and_scale') {
          gate.complete();
          await Future<void>.delayed(Duration.zero);
        }
      },
    );
    expect(caseRecord(events, 'L01.apply_and_scale')['reason'], 'case_timeout');
    expect(engine.scoreCalls, 0);
  });

  test('missing adapter preparation cannot run GGUF LoRA cases', () async {
    final events = await _loraEvents(_LoraEngine(), prepared: false);
    expect(caseRecord(events, 'L01.apply_and_scale')['status'], 'NOT_RUN');
    expect(
      importEvents(events).provenanceProblems,
      contains(
        'Verified LoRA adapter hash and byte size do not match the profile lock',
      ),
    );
  });

  test('GGUF LoRA load refuses a host without a prepared adapter', () async {
    final engine = _LoraEngine();
    final adapter = PublicValidationEngine(engineFactory: () => engine);
    await expectLater(
      adapter.load('model.gguf', readProfile('lora-gguf-cpu')),
      throwsA(isA<LlamaUnsupportedException>()),
    );
    expect(engine.calls, isEmpty);
  });
}
