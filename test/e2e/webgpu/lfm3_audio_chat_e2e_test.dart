@TestOn('browser')
@Tags(['local-only', 'e2e'])
@Timeout(Duration(minutes: 4))
library;

import 'dart:async';
import 'dart:convert';
import 'dart:js_interop';
import 'dart:js_interop_unsafe';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:llamadart/llamadart.dart';
import 'package:llamadart/src/backends/webgpu/interop.dart';
import 'package:llamadart/src/backends/webgpu/webgpu_backend.dart';
import 'package:test/test.dart';
import 'package:web/web.dart' show window;

import '../../support/lfm3_audio_chat_fixture.dart';

void main() {
  final fixture = Uri.base.resolve('../../../$lfm3AudioFixtureDirectory/');
  String asset(String name) => fixture.resolve('bridge/$name').toString();

  late JSFunction constructor;
  late Uint8List wav;
  setUpAll(() async {
    final module = await importModule(
      asset('llama_webgpu_bridge.js').toJS,
    ).toDart;
    constructor = module['LlamaWebGpuBridge']! as JSFunction;
    final response = await window
        .fetch(fixture.resolve('fixture.wav').toString().toJS)
        .toDart;
    expect(response.ok, isTrue);
    wav = (await response.arrayBuffer().toDart).toDart.asUint8List();
    print(
      'LFM3_WEB_FIXTURE ${jsonEncode({'wavSha256': '${sha256.convert(wav)}', 'browser': window.navigator.userAgent})}',
    );
  });

  for (final worker in [true, false]) {
    for (final memory64 in [false, true]) {
      for (final gpu in [false, true]) {
        final route =
            '${worker ? 'worker' : 'direct'}-${memory64 ? 'wasm64' : 'wasm32'}-${gpu ? 'gpu' : 'cpu'}';
        test(route, () async {
          void record(String stage, Map<String, Object?> data) => print(
            'LFM3_WEB ${jsonEncode({'route': route, 'stage': stage, ...data})}',
          );

          final engine = LlamaEngine(
            WebGpuLlamaBackend(
              bridgeFactory: ([config]) =>
                  constructor.callAsConstructor<LlamaWebGpuBridge>(
                    (config! as JSObject)
                      ..['disableWorker'] = (!worker).toJS
                      ..['workerUrl'] = asset(
                        'llama_webgpu_bridge_worker.js',
                      ).toJS
                      ..['coreModuleUrl'] = asset('llama_webgpu_core.js').toJS
                      ..['wasmUrl'] = asset('llama_webgpu_core.wasm').toJS
                      ..['coreModuleUrlMem64'] = asset(
                        'llama_webgpu_core_mem64.js',
                      ).toJS
                      ..['wasmUrlMem64'] = asset(
                        'llama_webgpu_core_mem64.wasm',
                      ).toJS,
                  ),
            ),
          );
          try {
            record('start', {});
            final watch = Stopwatch()..start();
            await engine
                .loadModelFromUrl(
                  fixture.resolve(lfm3AudioModelFilename).toString(),
                  modelParams: ModelParams(
                    device: gpu ? ComputeDevice.gpu : ComputeDevice.cpu,
                    gpuLayers: gpu ? 99 : 0,
                    contextSize: 2048,
                    batchSize: 256,
                    microBatchSize: 128,
                    preferMemory64: memory64,
                    jsBackedModelStaging: memory64 ? null : true,
                    modelBytesHint:
                        lfm3AudioModelBytes + lfm3AudioProjectorBytes,
                    numberOfThreads: 2,
                    numberOfThreadsBatch: 2,
                  ),
                )
                .timeout(const Duration(seconds: 75));
            record('model', {'loadMs': watch.elapsedMilliseconds});

            final metadata = await engine.getMetadata();
            final backend = await engine.getBackendName();
            expect(
              metadata['llamadart.webgpu.execution'],
              worker ? 'worker' : 'main-thread',
            );
            expect(metadata['llamadart.webgpu.worker_fallback_reason'], isNull);
            expect(
              metadata['llamadart.webgpu.core_variant'],
              memory64 ? 'wasm64' : 'wasm32',
            );
            final layers = int.parse(
              metadata['llamadart.webgpu.n_gpu_layers']!,
            );
            expect(layers, gpu ? greaterThan(0) : 0);
            record('placement', {'backend': backend, 'layers': layers});
            if (gpu) {
              expect(backend, contains('WebGPU'));
              final gpuApi = (window.navigator as JSObject)['gpu']! as JSObject;
              final adapter = await gpuApi
                  .callMethod<JSPromise<JSObject?>>('requestAdapter'.toJS)
                  .toDart;
              expect(adapter, isNotNull);
              final info = adapter!['info']! as JSObject;
              expect(info['isFallbackAdapter']?.dartify(), isFalse);
              record('adapter', {
                for (final key in ['vendor', 'architecture'])
                  key: info[key]?.dartify(),
              });
            }

            final messages = lfm3AudioMessages(wav);
            Future<LlamaCompletion> complete(
              List<LlamaChatMessage> input, {
              GenerationParams params = lfm3AudioGenerationParams,
            }) => engine
                .complete(input, params: params, enableThinking: false)
                .timeout(const Duration(seconds: 45));

            expect((await engine.capabilities).supportsAudio, isFalse);
            await expectLater(
              complete(messages),
              throwsA(isA<LlamaUnsupportedException>()),
            );
            await expectLater(
              engine
                  .loadMultimodalProjectorSource(
                    ModelSource.path(
                      fixture.resolve('missing.gguf').toString(),
                    ),
                  )
                  .timeout(const Duration(seconds: 30)),
              throwsA(isA<LlamaModelException>()),
            );
            record('missing-projector', {
              'request': 'LlamaUnsupportedException',
              'load': 'LlamaModelException',
            });

            watch.reset();
            await engine
                .loadMultimodalProjectorSource(
                  ModelSource.path(
                    fixture.resolve(lfm3AudioProjectorFilename).toString(),
                  ),
                )
                .timeout(const Duration(seconds: 75));
            record('projector', {'loadMs': watch.elapsedMilliseconds});
            expect((await engine.capabilities).supportsAudio, isTrue);

            Future<void> transcribe(String stage) async {
              final result = await complete(messages);
              record(stage, {
                'text': result.text,
                'finish': result.finishReason?.name,
              });
              expect(result.text.trim(), lfm3AudioFixtureTranscript);
            }

            await transcribe('audio');
            await transcribe('reuse');

            final stream = engine.create(
              messages,
              params: lfm3AudioGenerationParams,
              enableThinking: false,
            );
            final generation = StreamIterator(
              stream
                  .expand((chunk) => chunk.choices)
                  .map((choice) => choice.delta.content)
                  .where((text) => text != null && text.isNotEmpty)
                  .map((text) => text!),
            );
            try {
              expect(
                await generation.moveNext().timeout(
                  const Duration(seconds: 30),
                ),
                isTrue,
              );
              final firstText = generation.current;
              expect(lfm3AudioFixtureTranscript, startsWith(firstText));
              expect(
                firstText.length,
                lessThan(lfm3AudioFixtureTranscript.length),
              );
              engine.cancelGeneration();
              record('cancel', {'firstText': firstText});
            } finally {
              await generation.cancel().timeout(const Duration(seconds: 30));
            }
            await transcribe('after-cancel');

            await expectLater(
              complete(lfm3AudioMessages(Uint8List.fromList([1, 2, 3, 4, 5]))),
              throwsA(isA<LlamaInferenceException>()),
            );
            await expectLater(
              complete([
                LlamaChatMessage.withContent(
                  role: LlamaChatRole.tool,
                  content: [
                    LlamaToolResultContent(
                      name: 'recording',
                      result: null,
                      content: [LlamaAudioContent(bytes: wav)],
                    ),
                  ],
                ),
              ]),
              throwsA(isA<LlamaUnsupportedException>()),
            );
            record('unsupported-audio', {
              'malformed': 'LlamaInferenceException',
              'toolResult': 'LlamaUnsupportedException',
            });

            // Constrain the control so variable reasoning length cannot hide
            // whether the text decoder still works after an audio error.
            final textOnly = await complete(
              [
                const LlamaChatMessage.fromText(
                  role: LlamaChatRole.user,
                  text: 'What is two plus two? Answer in one word.',
                ),
              ],
              params: lfm3AudioGenerationParams.copyWith(
                maxTokens: 8,
                grammar: 'root ::= "four"',
              ),
            );
            record('text-only', {
              'text': textOnly.text,
              'finish': textOnly.finishReason?.name,
            });
            expect(textOnly.text, 'four');
          } finally {
            final watch = Stopwatch()..start();
            await engine.dispose().timeout(const Duration(seconds: 30));
            expect(engine.isDisposed, isTrue);
            record('disposed', {'ms': watch.elapsedMilliseconds});
          }
        });
      }
    }
  }
}
