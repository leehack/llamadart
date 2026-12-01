@TestOn('browser')
@Tags(['local-only', 'e2e'])
@Timeout(Duration(minutes: 15))
library;

import 'dart:convert';
import 'dart:js_interop';
import 'dart:js_interop_unsafe';
import 'dart:typed_data';

import 'package:llamadart/llamadart.dart';
import 'package:llamadart/src/backends/web/web_backend.dart';
import 'package:llamadart/src/backends/webgpu/interop.dart';
import 'package:llamadart/src/backends/webgpu/webgpu_backend.dart';
import 'package:test/test.dart';
import 'package:web/web.dart'
    show CanvasRenderingContext2D, HTMLCanvasElement, document, window;

const _prompt =
    'Take one photo with the take_photo tool. When the photo '
    'comes back, answer with the main color of the photo in one word. '
    'Do not call the tool again.';
const _tool = 'take_photo';
const _params = GenerationParams(maxTokens: 300, temp: 0, penalty: 1, seed: 1);
const _legacyTag = 'v0.1.74';

void main() {
  final root = Uri.base.resolve('../../../');
  final staging = root.resolve('build/web_tool_result_image/');
  final photos = {'red': _photo('#dc1414'), 'blue': _photo('#1428dc')};
  late Map<String, dynamic> profile;
  late Map<String, String> modelDigests;

  setUpAll(() async {
    profile = await _json(
      root.resolve(
        'packages/llamadart_validation/assets/profiles/qwen3vl-gguf-cpu.json',
      ),
    );
    modelDigests = {
      for (final key in ['model', 'projector'])
        key: profile[key]['sha256'] as String,
    };
  });

  Future<void> run({
    required bool worker,
    required bool memory64,
    required bool gpu,
    bool legacy = false,
  }) async {
    final assets = staging.resolve(legacy ? 'bridge_legacy/' : 'bridge/');
    final manifest = await _json(assets.resolve('manifest.json'));
    final tag = manifest['bridge_assets_tag'] as String;
    if (legacy) expect(tag, _legacyTag);
    final module = await importModule(
      assets.resolve('llama_webgpu_bridge.js').toString().toJS,
    ).toDart;
    final constructor = module['LlamaWebGpuBridge']! as JSFunction;
    final completions =
        <({String prompt, int parts, int? pixels, int? edge, int? predict})>[];
    final backend = WebGpuLlamaBackend(
      bridgeFactory: ([config]) {
        final staging = config?['jsBackedModelStaging'];
        final bridge = constructor.callAsConstructor<LlamaWebGpuBridge>(
          JSObject()
            ..['jsBackedModelStaging'] = staging
            ..['disableWorker'] = (!worker).toJS
            ..['preferMemory64'] = memory64.toJS
            ..['workerUrl'] = assets
                .resolve('llama_webgpu_bridge_worker.js')
                .toString()
                .toJS
            ..['coreModuleUrl'] = assets
                .resolve('llama_webgpu_core.js')
                .toString()
                .toJS
            ..['wasmUrl'] = assets
                .resolve('llama_webgpu_core.wasm')
                .toString()
                .toJS
            ..['coreModuleUrlMem64'] = assets
                .resolve('llama_webgpu_core_mem64.js')
                .toString()
                .toJS
            ..['wasmUrlMem64'] = assets
                .resolve('llama_webgpu_core_mem64.wasm')
                .toString()
                .toJS,
        );
        final completion = bridge['createCompletion']! as JSFunction;
        bridge['createCompletion'] = ((JSString prompt, JSObject options) {
          final parts = options['parts'] as JSArray?;
          if (options['warmup'].dartify() != true) {
            completions.add((
              prompt: prompt.toDart,
              parts: parts?.length ?? 0,
              pixels: _optionInt(options, 'mediaMaxImagePixels'),
              edge: _optionInt(options, 'mediaMaxImageEdge'),
              predict: _optionInt(options, 'mediaMaxPredict'),
            ));
          }
          return completion.callAsFunction(bridge, prompt, options);
        }).toJS;
        return bridge;
      },
    );
    final engine = LlamaEngine(WebAutoBackend(webBackend: backend));
    addTearDown(engine.dispose);

    Future<Map<String, String>> checkPlacement() async {
      final metadata = await engine.getMetadata();
      expect(
        metadata['llamadart.webgpu.execution'],
        worker ? 'worker' : 'main-thread',
      );
      expect(metadata['llamadart.webgpu.worker_fallback_reason'], isNull);
      expect(
        metadata['llamadart.webgpu.core_variant'],
        memory64 ? 'wasm64' : 'wasm32',
      );
      final name = await engine.getBackendName();
      final layers = int.parse(metadata['llamadart.webgpu.n_gpu_layers']!);
      expect(layers, gpu ? greaterThan(0) : 0);
      expect(await engine.isGpuSupported(), gpu);
      if (gpu) expect(name, contains('WebGPU'));
      return metadata;
    }

    print(
      'WEB_TOOL_RESULT_START ${jsonEncode({'tag': tag, 'bridge_commit': manifest['bridge_commit'], 'upstream_commit': manifest['llama_cpp_commit'], 'wasm_sha256': manifest['files'][memory64 ? 'llama_webgpu_core_mem64.wasm' : 'llama_webgpu_core.wasm']['sha256'], 'model_sha256': modelDigests['model'], 'projector_sha256': modelDigests['projector'], 'browser': window.navigator.userAgent, 'execution': worker ? 'worker' : 'main-thread', 'core': memory64 ? 'wasm64' : 'wasm32', 'requested_device': gpu ? 'gpu' : 'cpu'})}',
    );
    await engine.loadModelFromUrl(
      staging.resolve('models/${profile['model']['filename']}').toString(),
      modelParams: ModelParams(
        contextSize: 2048,
        batchSize: 256,
        microBatchSize: 128,
        device: gpu ? ComputeDevice.gpu : ComputeDevice.cpu,
        gpuLayers: gpu ? 99 : 0,
        preferMemory64: memory64,
        jsBackedModelStaging: !memory64 && !legacy ? true : null,
        numberOfThreads: 2,
        numberOfThreadsBatch: 2,
      ),
    );
    await engine.loadMultimodalProjector(
      staging.resolve('models/${profile['projector']['filename']}').toString(),
    );
    final metadata = await checkPlacement();
    final capability = await engine.capabilities;
    expect(capability.supportsVision, isTrue);

    if (legacy) {
      expect(backend.supportsLazyGrammar, isFalse);
      expect(capability.toolResultMedia, isEmpty);
      final refuses = throwsA(
        isA<LlamaUnsupportedException>().having(
          (error) => error.message,
          'message',
          contains('v0.1.75'),
        ),
      );
      final history = _history(photos['red']!);
      await expectLater(engine.chatTemplate(history), refuses);
      await expectLater(engine.complete(history, params: _params), refuses);
      expect(completions, isEmpty);
      print('WEB_TOOL_RESULT_LEGACY_REFUSAL $tag');
      return;
    }

    expect(capability.toolResultMedia, {LlamaToolResultMedia.image});
    final results = <Map<String, Object?>>[];
    for (final (color, photo) in photos.entries.map(
      (entry) => (entry.key, entry.value),
    )) {
      final history = await engine.complete(
        _history(photo),
        enableThinking: false,
        params: _params,
      );
      _expectColor(color, history.text);
      await checkPlacement();
      results.add({'case': 'history-$color', 'text': history.text});

      var calls = 0;
      final session = ChatSession(engine, maxContextTokens: 2048);
      final loop = await session.sendWithTools(
        _prompt,
        tools: [
          ToolDefinition(
            name: _tool,
            description: 'Take a photo and return the image.',
            parameters: const [],
            handler: (_) async {
              calls++;
              return LlamaToolOutput(
                output: const {'ok': true},
                content: [LlamaImageContent(bytes: photo)],
              );
            },
          ),
        ],
        toolChoice: ToolChoice.required,
        enableThinking: false,
        maxRounds: 3,
        params: _params,
      );
      expect(calls, 1);
      expect(loop.stopReason, LlamaToolLoopStopReason.completed);
      _expectColor(color, loop.completion.text);
      await checkPlacement();
      results.add({
        'case': 'tool-loop-$color',
        'calls': calls,
        'text': loop.completion.text,
      });
    }

    final mediaCalls = completions.where((call) => call.parts > 0).toList();
    expect(mediaCalls, hasLength(4));
    final threads = int.parse(metadata['llamadart.webgpu.n_threads']!);
    final (cpuPixels, cpuEdge, cpuPredict) = switch (threads) {
      <= 1 => (196608, 640, 128),
      <= 2 => (262144, 704, 160),
      _ => throw StateError(
        'Expected at most two decode threads, got $threads',
      ),
    };
    for (final call in mediaCalls) {
      expect(call.parts, 1);
      expect(
        call.prompt,
        contains('<tool_response>\n{"ok":true}<__media__>\n</tool_response>'),
      );
      expect(call.pixels, gpu ? 1048576 : cpuPixels);
      expect(call.edge, gpu ? 1280 : cpuEdge);
      expect(call.predict, gpu ? isNull : cpuPredict);
    }
    final limit = gpu ? 256 : cpuPredict;
    final runtime = await checkPlacement();
    expect(
      runtime['llamadart.webgpu.runtime_notes'],
      contains('media_n_predict_capped:$limit'),
    );
    print(
      'WEB_TOOL_RESULT_PASS ${jsonEncode({'backend': await engine.getBackendName(), 'execution': runtime['llamadart.webgpu.execution'], 'core': runtime['llamadart.webgpu.core_variant'], 'gpu_layers': runtime['llamadart.webgpu.n_gpu_layers'], 'image_pixels': mediaCalls.first.pixels, 'image_edge': mediaCalls.first.edge, 'forwarded_predict': mediaCalls.first.predict, 'bridge_predict_cap': limit, 'cases': results})}',
    );
  }

  test(
    'v0.1.74 refuses byte-backed tool-result images before dispatch',
    () => run(worker: false, memory64: true, gpu: false, legacy: true),
  );
  for (final memory64 in [true, false]) {
    for (final worker in [false, true]) {
      for (final gpu in [false, true]) {
        final route =
            '${memory64 ? 'memory64' : 'wasm32'} '
            '${worker ? 'worker' : 'direct'} ${gpu ? 'WebGPU' : 'CPU'}';
        test(route, () => run(worker: worker, memory64: memory64, gpu: gpu));
      }
    }
  }
}

List<LlamaChatMessage> _history(Uint8List photo) => [
  const LlamaChatMessage.fromText(role: LlamaChatRole.user, text: _prompt),
  const LlamaChatMessage.withContent(
    role: LlamaChatRole.assistant,
    content: [
      LlamaToolCallContent(
        id: 'call_0',
        name: _tool,
        arguments: {},
        rawJson: '{}',
      ),
    ],
  ),
  LlamaChatMessage.withContent(
    role: LlamaChatRole.tool,
    content: [
      LlamaToolResultContent(
        id: 'call_0',
        name: _tool,
        result: const {'ok': true},
        content: [LlamaImageContent(bytes: photo)],
      ),
    ],
  ),
];

void _expectColor(String color, String text) {
  expect(text.toLowerCase(), contains(RegExp('\\b$color\\b')));
  final other = color == 'red' ? 'blue' : 'red';
  expect(text.toLowerCase(), isNot(contains(RegExp('\\b$other\\b'))));
}

int? _optionInt(JSObject options, String name) =>
    (options[name] as JSNumber?)?.toDartInt;

Future<Map<String, dynamic>> _json(Uri url) async {
  final response = await window.fetch(url.toString().toJS).toDart;
  expect(
    response.ok,
    isTrue,
    reason: 'NOT_RUN: missing ${url.pathSegments.last}',
  );
  return jsonDecode((await response.text().toDart).toDart)
      as Map<String, dynamic>;
}

Uint8List _photo(String color) {
  final canvas = document.createElement('canvas') as HTMLCanvasElement;
  canvas.width = 128;
  canvas.height = 128;
  final context = canvas.getContext('2d')! as CanvasRenderingContext2D;
  context.fillStyle = color.toJS;
  context.fillRect(0, 0, 128, 128);
  return base64Decode(canvas.toDataURL().split(',').last);
}
