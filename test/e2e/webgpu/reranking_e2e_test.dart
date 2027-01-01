@TestOn('browser')
@Tags(['local-only', 'e2e'])
library;

import 'dart:async';
import 'dart:convert';
import 'dart:js_interop';
import 'dart:js_interop_unsafe';
import 'dart:math' as math;

import 'package:llamadart/llamadart.dart';
import 'package:llamadart/src/backends/webgpu/interop.dart';
import 'package:test/test.dart';
import 'package:web/web.dart';

@JS('Function')
external JSFunction _function(String argument, String body);

const _cpuWasmGates = {
  'bge': 0.166,
  'jina': 2.8192996978759766e-5,
  'qwen3': 0.393,
};
final _modelIds = _cpuWasmGates.keys;
final _testRoot = Uri.base.resolve('../../../');
final _stage = _testRoot.resolve('build/web_reranking/');
final _fixtures = _testRoot.resolve('test/fixtures/web_reranking/');

Future<Response> _fetch(Uri uri) async {
  final response = await window.fetch(uri.toString().toJS).toDart;
  expect(
    response.ok,
    isTrue,
    reason: 'Missing fixture ${uri.path}: HTTP ${response.status}.',
  );
  return response;
}

Future<Map<String, dynamic>> _json(Uri uri) async =>
    jsonDecode((await (await _fetch(uri)).text().toDart).toDart)
        as Map<String, dynamic>;

Future<String> _sha256(Uri uri) async {
  final bytes = await (await _fetch(uri)).arrayBuffer().toDart;
  final digest =
      await window.crypto.subtle.digest('SHA-256'.toJS, bytes).toDart
          as JSArrayBuffer;
  return digest.toDart
      .asUint8List()
      .map((byte) => byte.toRadixString(16).padLeft(2, '0'))
      .join();
}

Future<JSFunction> _constructor(Uri directory) async {
  final module = await importModule(
    directory.resolve('llama_webgpu_bridge.js').toString().toJS,
  ).toDart;
  return module['LlamaWebGpuBridge']! as JSFunction;
}

void _installBridge(
  Uri directory,
  JSFunction constructor, {
  required bool worker,
  required void Function(LlamaWebGpuBridge) onCreate,
  Uri? workerDirectory,
}) {
  final previous = globalContext['LlamaWebGpuBridge'];
  addTearDown(() => globalContext['LlamaWebGpuBridge'] = previous);
  String asset(String file) => directory.resolve(file).toString();

  final create = ((JSObject config) {
    config
      ..['disableWorker'] = (!worker).toJS
      ..['workerUrl'] = (workerDirectory ?? directory)
          .resolve('llama_webgpu_bridge_worker.js')
          .toString()
          .toJS
      ..['coreModuleUrl'] = asset('llama_webgpu_core.js').toJS
      ..['wasmUrl'] = asset('llama_webgpu_core.wasm').toJS
      ..['coreModuleUrlMem64'] = asset('llama_webgpu_core_mem64.js').toJS
      ..['wasmUrlMem64'] = asset('llama_webgpu_core_mem64.wasm').toJS;
    final bridge = constructor.callAsConstructor<LlamaWebGpuBridge>(config);
    onCreate(bridge);
    return bridge;
  }).toJS;

  // Retain static capability flags used by the default Dart backend.
  final wrap = _function(
    'create',
    'return function (base) {'
        'const ctor = function (config) { return create(config); };'
        'return Object.setPrototypeOf(ctor, base); };',
  );
  globalContext['LlamaWebGpuBridge'] =
      (wrap.callAsFunction(null, create)! as JSFunction).callAsFunction(
        null,
        constructor,
      );
}

LlamaCppModelParams _params({
  bool memory64 = false,
  int sequences = 1,
  bool gpu = false,
}) => LlamaCppModelParams(
  contextSize: 512,
  batchSize: 512,
  microBatchSize: 512,
  maxParallelSequences: sequences,
  numberOfThreads: 2,
  numberOfThreadsBatch: 2,
  kvUnified: true,
  preferMemory64: memory64,
  gpuLayers: gpu ? 99 : 0,
  flashAttention: FlashAttention.auto,
  device: gpu ? ComputeDevice.gpu : ComputeDevice.cpu,
);

Matcher _throwsMessage<T extends LlamaException>(String text) => throwsA(
  isA<T>().having((error) => error.message, 'message', contains(text)),
);

double _logit(List<double> vector) {
  if (vector.length == 1) return vector.single;
  expect(vector, hasLength(2));
  expect(vector.every((score) => score > 0), isTrue);
  return math.log(vector[0] / vector[1]);
}

Future<void> _exerciseLifecycle(
  LlamaReranker reranker,
  LlamaWebGpuBridge bridge,
) async {
  await expectLater(
    reranker.rerank('Q', ['short', ' long' * 1024]),
    _throwsMessage<LlamaInferenceException>('pair 1'),
  );
  await expectLater(
    reranker.rerank(' long' * 105000, ['short']),
    _throwsMessage<LlamaInferenceException>('pair 0'),
  );
  await expectLater(
    reranker.engine.embed('text'),
    _throwsMessage<LlamaUnsupportedException>('Use LlamaReranker'),
  );

  final original = bridge['rerank']! as JSFunction;
  final dispatched = Completer<void>();
  bridge['rerank'] = ((JSString query, JSArray<JSString> documents) {
    final result = original.callAsFunction(bridge, query, documents);
    dispatched.complete();
    return result;
  }).toJS;
  try {
    final future = reranker.rerank('q', List.filled(16, 'doc'));
    final cancelled = expectLater(
      future,
      _throwsMessage<LlamaInferenceException>('cancelled'),
    );
    await dispatched.future.timeout(const Duration(seconds: 10));
    reranker.cancel();
    await cancelled;
  } finally {
    bridge['rerank'] = original;
  }
  expect(await reranker.rerank('q', ['doc']), hasLength(1));
}

void main() {
  final candidateDir = _stage.resolve('bridge/');
  final legacyDir = _stage.resolve('legacy/');
  final assets = <String, JSFunction>{};
  late Map<String, dynamic> reference;
  late List<Map<String, dynamic>> corpus;
  late Map<String, dynamic> models;
  LlamaModel model(String id) =>
      LlamaModel(ModelSource.url(_stage.resolve('models/$id.gguf')));

  setUpAll(() async {
    reference = await _json(_fixtures.resolve('reference.json'));
    expect(
      await _sha256(_fixtures.resolve('cases.json')),
      reference['cases_sha256'],
      reason: 'Reranking corpus differs from the pinned oracle input.',
    );
    corpus = ((await _json(_fixtures.resolve('cases.json')))['cases'] as List)
        .cast<Map<String, dynamic>>();
    models = reference['models'] as Map<String, dynamic>;
    for (final id in _modelIds) {
      expect(
        models[id]['cpu_wasm_gate'],
        _cpuWasmGates[id],
        reason: 'CPU Wasm gate for $id',
      );
      final Uri uri = _stage.resolve('models/$id.gguf');
      expect(
        await _sha256(uri),
        models[id]['model_sha256'],
        reason:
            'Wrong GGUF bytes for $id at ${uri.path}. Check model_sha256 in the reference fixture.',
      );
    }
    assets['candidate'] = await _constructor(candidateDir);
    assets['legacy'] = await _constructor(legacyDir);
    print(
      'WEB_RERANK_PROVENANCE ${jsonEncode({
        'oracles': {
          for (final id in _modelIds) id: {'bridge_commit': models[id]['oracle_llama_cpp_commit'] == null ? reference['bridge_commit'] : null, 'llama_cpp_commit': models[id]['oracle_llama_cpp_commit'] ?? reference['llama_cpp_commit']},
        },
        'chrome': window.navigator.userAgent,
        'candidate_facade_sha256': await _sha256(candidateDir.resolve('llama_webgpu_bridge.js')),
        'candidate_worker_sha256': await _sha256(candidateDir.resolve('llama_webgpu_bridge_worker.js')),
        'candidate_wasm32_sha256': await _sha256(candidateDir.resolve('llama_webgpu_core.wasm')),
        'candidate_wasm64_sha256': await _sha256(candidateDir.resolve('llama_webgpu_core_mem64.wasm')),
        'legacy_facade_sha256': await _sha256(legacyDir.resolve('llama_webgpu_bridge.js')),
        'legacy_worker_sha256': await _sha256(legacyDir.resolve('llama_webgpu_bridge_worker.js')),
        'model_sha256': {for (final id in _modelIds) id: models[id]['model_sha256']},
      })}',
    );
  });

  for (final worker in [false, true]) {
    final execution = worker ? 'worker' : 'main-thread';
    for (final memory64 in [false, true]) {
      final core = memory64 ? 'wasm64' : 'wasm32';
      for (final sequences in [1, 4]) {
        for (final id in _modelIds) {
          test('$id CPU Wasm $execution $core sequences=$sequences', () async {
            late LlamaWebGpuBridge bridge;
            _installBridge(
              candidateDir,
              assets['candidate']!,
              worker: worker,
              onCreate: (value) => bridge = value,
            );
            final reranker = await LlamaReranker.load(
              model(id),
              params: _params(memory64: memory64, sequences: sequences),
            );
            addTearDown(reranker.dispose);
            final metadata = await reranker.engine.getMetadata();
            expect(metadata['llamadart.webgpu.execution'], execution);
            expect(metadata['llamadart.webgpu.core_variant'], core);
            expect(bridge.isGpuActive(), isFalse);
            final caps = await reranker.capabilities;
            final expected = models[id] as Map<String, dynamic>;
            final gate = _cpuWasmGates[id]!;
            expect(caps.isSupported, isTrue);
            expect(caps.classifierLabels, expected['classifier_labels']);
            expect(caps.maxInputTokens, 512);
            expect(caps.maxParallelSequences, sequences);

            var maxError = 0.0;
            var inversions = 0;
            for (final scenario in corpus) {
              final documents = (scenario['documents'] as List).cast<String>();
              final ranked = await reranker.rerank(
                scenario['query'] as String,
                documents,
              );
              expect(ranked, hasLength(documents.length));
              final originalOrder = ranked.toList()
                ..sort((a, b) => a.index.compareTo(b.index));
              final actual = originalOrder
                  .map((row) => _logit(row.classifierScores))
                  .toList();
              final baseline = (expected['single'][scenario['id']] as List)
                  .map((row) => _logit((row as List).cast<double>()))
                  .toList();
              expect(actual, hasLength(baseline.length));
              for (var i = 0; i < actual.length; i++) {
                maxError = math.max(maxError, (actual[i] - baseline[i]).abs());
                for (var j = 0; j < i; j++) {
                  final gap = baseline[i] - baseline[j];
                  if (gap.abs() > gate &&
                      (actual[i] - actual[j]).sign != gap.sign) {
                    inversions++;
                  }
                }
              }
            }
            print(
              'WEB_RERANK_SCORE ${jsonEncode({'model': id, 'execution': execution, 'core': core, 'sequences': sequences, 'max_raw_logit_error': maxError, 'gate': gate, 'inversions': inversions})}',
            );
            expect(maxError, lessThanOrEqualTo(gate));
            expect(inversions, 0);
            if (!memory64 && sequences == 4 && id == 'qwen3') {
              await _exerciseLifecycle(reranker, bridge);
            }
          });
        }
      }
    }

    test('WebGPU explicitly refuses reranking on $execution', () async {
      late LlamaWebGpuBridge bridge;
      _installBridge(
        candidateDir,
        assets['candidate']!,
        worker: worker,
        onCreate: (value) => bridge = value,
      );
      final engine = LlamaEngine(LlamaBackend());
      addTearDown(engine.dispose);
      await engine.setModel(model('qwen3'), params: _params(gpu: true));
      expect(
        bridge.isGpuActive(),
        isTrue,
        reason: 'GPU refusal requires an active WebGPU adapter.',
      );
      expect(
        (await engine.getMetadata())['llamadart.webgpu.execution'],
        execution,
      );
      final reranker = LlamaReranker(engine);
      expect(
        (await reranker.capabilities).unsupportedReason,
        contains('gpuLayers: 0'),
      );
      await expectLater(
        reranker.rerank('q', ['doc']),
        _throwsMessage<LlamaUnsupportedException>('gpuLayers: 0'),
      );
      await expectLater(
        LlamaReranker.load(model('qwen3'), params: _params(gpu: true)),
        _throwsMessage<LlamaUnsupportedException>('gpuLayers: 0'),
      );
      print('WEB_RERANK_GPU_REFUSED $execution');
    });

    test('legacy assets report the asset floor on $execution', () async {
      _installBridge(
        legacyDir,
        assets['legacy']!,
        worker: worker,
        onCreate: (_) {},
      );
      await expectLater(
        LlamaReranker.load(model('qwen3'), params: _params()),
        _throwsMessage<LlamaUnsupportedException>('v0.1.115+'),
      );
      print('WEB_RERANK_LEGACY_REFUSED $execution');
    });
  }

  test(
    'published facade with a legacy worker reports the asset floor',
    () async {
      _installBridge(
        candidateDir,
        assets['candidate']!,
        worker: true,
        onCreate: (_) {},
        workerDirectory: legacyDir,
      );
      final engine = LlamaEngine(LlamaBackend());
      addTearDown(engine.dispose);
      await engine.setModel(model('qwen3'), params: _params());
      expect(
        (await engine.getMetadata())['llamadart.webgpu.execution'],
        'worker',
      );
      final reranker = LlamaReranker(engine);
      expect(
        (await reranker.capabilities).unsupportedReason,
        contains('v0.1.115+'),
      );
      final refusal = _throwsMessage<LlamaUnsupportedException>('v0.1.115+');
      await expectLater(reranker.rerank('q', ['doc']), refusal);
      await expectLater(
        LlamaReranker.load(model('qwen3'), params: _params()),
        refusal,
      );
      print('WEB_RERANK_MIXED_WORKER_REFUSED');
    },
  );
}
