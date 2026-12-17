@TestOn('browser')
@Tags(['local-only', 'e2e'])
library;

import 'dart:convert';
import 'dart:js_interop';
import 'dart:js_interop_unsafe';

import 'package:llamadart/llamadart.dart';
import 'package:llamadart/src/backends/web/web_backend.dart';
import 'package:llamadart/src/backends/webgpu/interop.dart';
import 'package:llamadart/src/backends/webgpu/webgpu_backend.dart';
import 'package:test/test.dart';
import 'package:web/web.dart';

const _params = ModelParams(
  contextSize: 256,
  numberOfThreads: 1,
  numberOfThreadsBatch: 1,
  device: ComputeDevice.cpu,
);

const _greedy = GenerationParams(maxTokens: 8, temp: 0, seed: 11);
const _prompt = 'Once upon a time, there was';

void main() {
  final configUrl = Uri.base.resolve(
    '../../../build/web_caller_model_source/config.json',
  );
  late Map<String, Object?> config;
  late JSFunction constructor;
  late Blob model;

  Uri asset(String name) => configUrl.resolve('bridge/$name');

  Future<Blob> read(String relative) async {
    final response = await window
        .fetch(configUrl.resolve(relative).toString().toJS)
        .toDart;
    expect(response.ok, isTrue, reason: 'Missing fixture $relative');
    return response.blob().toDart;
  }

  setUpAll(() async {
    final response = await window.fetch(configUrl.toString().toJS).toDart;
    expect(response.ok, isTrue, reason: 'Missing $configUrl');
    config =
        jsonDecode((await response.text().toDart).toDart)
            as Map<String, Object?>;
    final module = await importModule(
      asset('llama_webgpu_bridge.js').toString().toJS,
    ).toDart;
    constructor = module['LlamaWebGpuBridge']! as JSFunction;
    model = await read(config['model']! as String);
  });

  LlamaEngine engine({required bool worker, bool skew = false}) {
    final runtime = LlamaEngine(
      WebAutoBackend(
        webGpuFactory: () => WebGpuLlamaBackend(
          bridgeFactory: ([_]) =>
              constructor.callAsConstructor<LlamaWebGpuBridge>(
                JSObject()
                  ..['disableWorker'] = (!worker).toJS
                  ..['workerUrl'] =
                      (skew
                              ? configUrl.resolve(
                                  'legacy-worker/llama_webgpu_bridge_worker.js',
                                )
                              : asset('llama_webgpu_bridge_worker.js'))
                          .toString()
                          .toJS
                  ..['coreModuleUrl'] = asset(
                    'llama_webgpu_core.js',
                  ).toString().toJS
                  ..['wasmUrl'] = asset(
                    'llama_webgpu_core.wasm',
                  ).toString().toJS,
              ),
        ),
      ),
    );
    addTearDown(runtime.dispose);
    return runtime;
  }

  Future<String> assertRuntime(LlamaEngine runtime, bool worker) async {
    final metadata = await runtime.getMetadata();
    expect(
      metadata['llamadart.webgpu.execution'],
      worker ? 'worker' : 'main-thread',
    );
    expect(metadata['llamadart.webgpu.worker_fallback_reason'], isNull);
    expect(metadata['llamadart.webgpu.core_variant'], 'wasm32');
    return metadata['llamadart.webgpu.runtime_notes']!;
  }

  for (final worker in [false, true]) {
    group(worker ? 'worker' : 'direct', () {
      test('loads Blob, File and OPFS handle without URL staging', () async {
        final directory = await window.navigator.storage.getDirectory().toDart;
        const fileName = 'lane3187-model.gguf';
        final handle = await directory
            .getFileHandle(fileName, FileSystemGetFileOptions(create: true))
            .toDart;
        addTearDown(() => directory.removeEntry(fileName).toDart);
        final writable = await handle.createWritable().toDart;
        await writable.write(model).toDart;
        await writable.close().toDart;
        final runtime = engine(worker: worker);
        String? expected;
        for (final (source, reader) in <(Object, String)>[
          (model, 'caller_blob'),
          (File([model].toJS, 'custom-filename'), 'caller_file'),
          (handle, worker ? 'caller_opfs_sync' : 'caller_opfs_blob'),
        ]) {
          await runtime.setModel(
            LlamaModel(WebModelSource.file(source)),
            params: _params,
          );
          expect(
            await assertRuntime(runtime, worker),
            contains('model_reader:$reader'),
          );
          final output = await runtime
              .generate(_prompt, params: _greedy)
              .join();
          expect(output, isNotEmpty);
          expected ??= output;
          expect(output, expected);
        }
      });

      test('loads an ordered GGUF and rejects reversed shards', () async {
        final shards = [
          for (final path in config['shards']! as List<Object?>)
            await read(path! as String),
        ];
        final runtime = engine(worker: worker);
        await expectLater(
          runtime.setModel(
            LlamaModel(WebModelSource.shards(shards.reversed)),
            params: _params,
          ),
          throwsA(isA<LlamaArgumentException>()),
        );
        await runtime.setModel(
          LlamaModel(WebModelSource.shards(shards)),
          params: _params,
        );
        expect(
          await assertRuntime(runtime, worker),
          contains('model_reader:caller_blob'),
        );
        expect(
          await runtime.generate(_prompt, params: _greedy).join(),
          isNotEmpty,
        );
      });

      test('loads a caller-held projector through setModel', () async {
        final runtime = engine(worker: worker);
        await runtime.setModel(
          LlamaModel(
            WebModelSource.file(await read(config['visionModel']! as String)),
            projector: WebModelSource.file(
              await read(config['projector']! as String),
            ),
          ),
          params: _params,
        );
        expect(
          await assertRuntime(runtime, worker),
          contains('mmproj_reader:caller_blob'),
        );
        expect(await runtime.supportsVision, isTrue);
      });

      test('generates with a caller-held draft', () async {
        final runtime = engine(worker: worker);
        await runtime.setModel(
          LlamaModel(WebModelSource.file(model)),
          params: _params,
        );
        final baseline = await runtime
            .generate(_prompt, params: _greedy)
            .join();
        final output = await runtime
            .generate(
              _prompt,
              params: _greedy.copyWith(
                speculativeDecodingConfig:
                    SpeculativeDecodingConfig.draftSimple(
                      draftModel: WebModelSource.file(model.slice()),
                    ),
              ),
            )
            .join();
        expect(baseline, isNotEmpty);
        expect(output, baseline);
        await assertRuntime(runtime, worker);
      });
    });
  }

  test(
    'an older worker admits one file and rejects caller companions',
    () async {
      final runtime = engine(worker: true, skew: true);
      await runtime.setModel(
        LlamaModel(WebModelSource.file(model)),
        params: _params,
      );
      expect(
        await assertRuntime(runtime, true),
        contains('model_reader:caller_blob'),
      );
      final unsupported = throwsA(
        isA<LlamaUnsupportedException>().having(
          (error) => error.message,
          'message',
          allOf(
            contains('callerModelSourceListsAndCompanions'),
            contains('v0.1.106+'),
          ),
        ),
      );
      await expectLater(
        runtime.loadMultimodalProjectorSource(WebModelSource.file(model)),
        unsupported,
      );
      await expectLater(
        runtime
            .generate(
              _prompt,
              params: _greedy.copyWith(
                speculativeDecodingConfig:
                    SpeculativeDecodingConfig.draftSimple(
                      draftModel: WebModelSource.file(model),
                    ),
              ),
            )
            .join(),
        unsupported,
      );
      expect(
        await runtime.generate(_prompt, params: _greedy).join(),
        isNotEmpty,
      );
      await expectLater(
        runtime.setModel(
          LlamaModel(WebModelSource.shards([model, model])),
          params: _params,
        ),
        unsupported,
      );
    },
  );
}
