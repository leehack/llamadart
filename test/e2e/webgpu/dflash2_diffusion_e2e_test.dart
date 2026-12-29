/// Real pinned-asset checks of DFlash2 drafts, diffusion language model
/// refusals and the lazy-grammar trigger limit in direct and worker CPU Wasm
/// runtimes.
///
/// Stage build/web_dflash2_diffusion/config.json with paths relative to it:
///
/// ```json
/// {
///   "assets": "bridge/",
///   "expectDflash2": true,
///   "dflash2Model": "models/LFM3-1.7B-Q4_K_M.gguf",
///   "dflash2Draft": "models/LFM3-1.7B-DFlash2-Q4_K_M.gguf",
///   "diffusionModel": "models/llada.gguf"
/// }
/// ```
///
/// The models are `LiquidAI/LFM3-1.7B-GGUF`, `LiquidAI/LFM3-1.7B-DFlash2-GGUF`
/// and any small LLaDA or Dream GGUF, such as `writeSyntheticLlamaGguf` with
/// `architecture: 'llada'`. Point `assets` at assets older than v0.1.117+ and set
/// `expectDflash2` to false to check the version-skew refusal. The threaded
/// core needs `SharedArrayBuffer`, so point `CHROME_EXECUTABLE` at a wrapper
/// that starts Chrome with
/// `--enable-features=SharedArrayBuffer,SharedArrayBufferUnrestrictedAccessAllowed`,
/// then run `dart test -p chrome --run-skipped -t local-only
/// test/e2e/webgpu/dflash2_diffusion_e2e_test.dart`.
@TestOn('browser')
@Tags(['local-only', 'e2e'])
@Timeout(Duration(minutes: 20))
library;

import 'dart:convert';
import 'dart:js_interop';
import 'dart:js_interop_unsafe';

import 'package:llamadart/llamadart.dart';
import 'package:llamadart/src/backends/webgpu/interop.dart';
import 'package:llamadart/src/backends/webgpu/webgpu_backend.dart';
import 'package:test/test.dart';
import 'package:web/web.dart' show window;

const _greedy = GenerationParams(
  maxTokens: 48,
  temp: 0,
  topK: 1,
  topP: 1,
  penalty: 1,
  seed: 42,
);

const _prompt = 'Explain in a few sentences why the sky is blue.\n\nAnswer:';

void main() {
  final configUrl = Uri.base.resolve(
    '../../../build/web_dflash2_diffusion/config.json',
  );
  late Map<String, dynamic> config;
  late JSFunction constructor;
  Uri fixture(String key) => configUrl.resolve(config[key] as String);
  String asset(String name) => fixture('assets').resolve(name).toString();

  setUpAll(() async {
    final response = await window.fetch(configUrl.toString().toJS).toDart;
    expect(response.ok, isTrue, reason: 'Missing $configUrl');
    config =
        jsonDecode((await response.text().toDart).toDart)
            as Map<String, dynamic>;
    final module = await importModule(
      asset('llama_webgpu_bridge.js').toJS,
    ).toDart;
    constructor = module['LlamaWebGpuBridge']! as JSFunction;
  });

  for (final worker in [false, true]) {
    final mode = worker ? 'worker' : 'direct';
    group(mode, () {
      late LlamaEngine engine;
      Map<Object?, Object?>? speculativeUsage;

      /// Records the bridge's draft counters, which llamadart does not expose.
      LlamaWebGpuBridge createBridge() {
        final bridge = constructor.callAsConstructor<JSObject>(
          JSObject()
            ..['disableWorker'] = (!worker).toJS
            ..['workerUrl'] = asset('llama_webgpu_bridge_worker.js').toJS
            ..['coreModuleUrl'] = asset('llama_webgpu_core.js').toJS
            ..['wasmUrl'] = asset('llama_webgpu_core.wasm').toJS,
        );
        final createCompletion = bridge['createCompletion']! as JSFunction;
        bridge['createCompletion'] = ((JSAny? prompt, JSObject options) {
          speculativeUsage = null;
          final onUsage = options['onUsage'];
          options['onUsage'] = ((JSObject usage) {
            speculativeUsage = usage['speculative']?.dartify() as Map?;
            if (onUsage.isA<JSFunction>()) {
              (onUsage as JSFunction).callAsFunction(null, usage);
            }
          }).toJS;
          return createCompletion.callAsFunction(bridge, prompt, options);
        }).toJS;
        return bridge as LlamaWebGpuBridge;
      }

      setUp(() {
        engine = LlamaEngine(
          WebGpuLlamaBackend(bridgeFactory: ([_]) => createBridge()),
        );
      });
      tearDown(() => engine.dispose());

      Future<void> load(String key, {int rollback = 0}) async {
        await engine.loadModelFromUrl(
          fixture(key).toString(),
          modelParams: ModelParams(
            contextSize: 1024,
            batchSize: 512,
            microBatchSize: 512,
            gpuLayers: 0,
            preferredBackend: GpuBackend.cpu,
            numberOfThreads: 2,
            numberOfThreadsBatch: 2,
            speculativeRollbackTokenMax: rollback,
          ),
        );
        final metadata = await engine.getMetadata();
        expect(
          metadata['llamadart.webgpu.execution'],
          worker ? 'worker' : 'main-thread',
        );
      }

      Future<String> generate(GenerationParams params) =>
          engine.generate(_prompt, params: params).join();

      test('draftDflash runs the DFlash2 draft', () async {
        await load('dflash2Model', rollback: 16);
        final baseline = await generate(_greedy);
        expect(baseline, isNotEmpty);
        final drafted = _greedy.copyWith(
          speculativeDecodingConfig: SpeculativeDecodingConfig.draftDflash(
            draftTokenMax: 15,
            draftModelPath: fixture('dflash2Draft').toString(),
          ),
        );
        if (config['expectDflash2'] != true) {
          await expectLater(
            generate(drafted),
            throwsA(
              isA<LlamaUnsupportedException>().having(
                (error) => error.message,
                'message',
                contains('draft-dflash2'),
              ),
            ),
          );
          expect(await generate(_greedy), baseline);
          return;
        }
        final output = await generate(drafted);
        print('[$mode dflash2] baseline=${jsonEncode(baseline)}');
        print('[$mode dflash2] drafted=${jsonEncode(output)}');
        expect(output, baseline);
        print('[$mode dflash2] counters=$speculativeUsage');
        expect(speculativeUsage?['acceptedDraftTokens'], greaterThan(0));
        expect(await generate(drafted), baseline);
        await expectLater(
          generate(
            _greedy.copyWith(
              speculativeDecodingConfig: SpeculativeDecodingConfig.draftDspark(
                draftModelPath: fixture('dflash2Draft').toString(),
              ),
            ),
          ),
          throwsA(isA<LlamaUnsupportedException>()),
        );
        expect(await generate(_greedy), baseline);
      });

      test('a diffusion model embeds but does not generate', () async {
        if (config['expectDflash2'] != true) return;
        await load('diffusionModel');
        await expectLater(
          generate(_greedy),
          throwsA(
            isA<LlamaUnsupportedException>().having(
              (error) => error.message,
              'message',
              contains('diffusion language models'),
            ),
          ),
        );
        await expectLater(
          engine.scoreNextToken('a', candidates: <int>[1]),
          throwsA(isA<LlamaUnsupportedException>()),
        );
        expect(await engine.embed('a'), isNotEmpty);
      });

      test('an oversized lazy trigger keeps the model loaded', () async {
        if (config['expectDflash2'] != true) return;
        await load('dflash2Model');
        final baseline = await generate(_greedy);
        await expectLater(
          generate(
            _greedy.copyWith(
              grammar: 'root ::= "a"',
              grammarLazy: true,
              grammarTriggers: <GenerationGrammarTrigger>[
                GenerationGrammarTrigger.typed(
                  type: GrammarTriggerType.word,
                  value: 'a' * 4097,
                ),
              ],
            ),
          ),
          throwsA(
            isA<LlamaArgumentException>().having(
              (error) => error.message,
              'message',
              contains('4096 UTF-8 bytes'),
            ),
          ),
        );
        expect(await generate(_greedy), baseline);
      });
    });
  }
}
