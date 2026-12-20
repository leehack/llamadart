@TestOn('browser')
@Tags(['local-only', 'e2e'])
library;

import 'dart:convert';
import 'dart:js_interop';
import 'dart:js_interop_unsafe';

import 'package:llamadart/llamadart.dart';
import 'package:llamadart/src/backends/webgpu/interop.dart';
import 'package:llamadart/src/backends/webgpu/webgpu_backend.dart';
import 'package:test/test.dart';
import 'package:web/web.dart';

const _sample = GenerationParams(
  maxTokens: 16,
  temp: 1,
  topK: 0,
  topP: 1,
  penalty: 1,
  seed: 11,
);
const _samplePrompt = 'Here is a long list of animals, colors, and cities:';

void main() {
  final configUrl = Uri.base.resolve(
    '../../../build/web_sampler_controls/config.json',
  );
  late Map<String, Object?> config;
  Uri fixture(String key) => configUrl.resolve(config[key]! as String);
  final controls = {
    SamplerControl.typicalP: _sample.copyWith(typicalP: 0.05),
    SamplerControl.topNSigma: _sample.copyWith(topNSigma: 0.1),
    SamplerControl.xtc: _sample.copyWith(
      xtcProbability: 1,
      xtcThreshold: 0.00001,
    ),
    SamplerControl.dynamicTemperature: _sample.copyWith(
      dynatempRange: 0.9,
      dynatempExponent: 2,
    ),
    SamplerControl.mirostat: _sample.copyWith(mirostat: 2),
    SamplerControl.dry: _sample.copyWith(dryMultiplier: 0.8),
    SamplerControl.logitBias: _sample.copyWith(logitBias: {3: 1}),
  };

  setUpAll(() async {
    final response = await window.fetch(configUrl.toString().toJS).toDart;
    expect(response.ok, isTrue, reason: 'Missing $configUrl');
    config =
        jsonDecode((await response.text().toDart).toDart)
            as Map<String, Object?>;
  });

  Future<LlamaEngine> loadEngine({
    required Uri Function(String) asset,
    required Uri Function(String) core,
    required bool worker,
    String? workerUrl,
  }) async {
    final module = await importModule(
      asset('llama_webgpu_bridge.js').toString().toJS,
    ).toDart;
    final constructor = module['LlamaWebGpuBridge']! as JSFunction;
    final engine = LlamaEngine(
      WebGpuLlamaBackend(
        bridgeFactory: ([_]) =>
            constructor.callAsConstructor<LlamaWebGpuBridge>(
              JSObject()
                ..['disableWorker'] = (!worker).toJS
                ..['workerUrl'] =
                    (workerUrl ??
                            asset('llama_webgpu_bridge_worker.js').toString())
                        .toJS
                ..['coreModuleUrl'] = core(
                  'llama_webgpu_core.js',
                ).toString().toJS
                ..['wasmUrl'] = core('llama_webgpu_core.wasm').toString().toJS,
            ),
      ),
    );
    try {
      await engine.setModel(
        LlamaModel(ModelSource.url(fixture('model'))),
        params: const ModelParams(
          contextSize: 256,
          numberOfThreads: 1,
          numberOfThreadsBatch: 1,
          gpuLayers: 0,
          preferredBackend: GpuBackend.cpu,
        ),
      );
      final metadata = await engine.getMetadata();
      expect(
        metadata['llamadart.webgpu.execution'],
        worker ? 'worker' : 'main-thread',
      );
      expect(metadata['llamadart.webgpu.worker_fallback_reason'], isNull);
      expect(metadata['llamadart.webgpu.core_variant'], 'wasm32');
      return engine;
    } catch (_) {
      await engine.dispose();
      rethrow;
    }
  }

  test(
    'the same engine generates after a worker fails after delivery',
    () async {
      final assets = fixture('assets');
      final workerUrl = Uri.base.resolve('worker_crash_fixture_worker.js');
      final engine = await loadEngine(
        asset: assets.resolve,
        core: assets.resolve,
        worker: true,
        workerUrl: workerUrl.toString(),
      );
      addTearDown(engine.dispose);

      final interrupted = engine.generate(
        'Simulate a completion worker crash:',
        params: _sample.copyWith(
          grammar: 'root ::= "${'x ' * 64}"',
          maxTokens: 64,
        ),
      );
      await expectLater(
        interrupted,
        emitsInOrder([
          startsWith('x'),
          emitsError(
            isA<LlamaInferenceException>().having(
              (error) => error.details,
              'details',
              contains('Worker failed after delivering a token'),
            ),
          ),
          emitsDone,
        ]),
      );

      final next = engine.generate(
        _samplePrompt,
        params: _sample.copyWith(grammar: 'root ::= "ok"', maxTokens: 8),
      );
      expect(await next.join(), 'ok');
    },
  );

  for (final worker in [false, true]) {
    for (final (label, assetsKey, coreKey) in [
      ('pinned', 'assets', 'assets'),
      ('legacy', 'legacyAssets', 'legacyAssets'),
      ('legacy core', 'assets', 'legacyAssets'),
    ]) {
      final execution = worker ? 'worker' : 'main-thread';
      group('$execution $label', () {
        late LlamaEngine engine;

        Future<String> generate(
          GenerationParams params, [
          String prompt = _samplePrompt,
        ]) => engine.generate(prompt, params: params).join();

        setUpAll(() async {
          engine = await loadEngine(
            asset: fixture(assetsKey).resolve,
            core: fixture(coreKey).resolve,
            worker: worker,
          );
        });
        tearDownAll(() => engine.dispose());

        if (coreKey == 'legacyAssets') {
          test(
            'refuses each sampler and preserves ordinary generation',
            () async {
              expect((await engine.capabilities).samplerControls, isEmpty);
              final plain = await generate(_sample);
              expect(plain, isNotEmpty);
              for (final entry in controls.entries) {
                await expectLater(
                  generate(entry.value),
                  throwsA(
                    isA<LlamaUnsupportedException>().having(
                      (error) => error.message,
                      'message',
                      allOf(contains(entry.key.name), contains('v0.1.104+')),
                    ),
                  ),
                );
              }
              expect(await generate(_sample), plain);
            },
          );
          test(
            'refuses topLogprobs with the bridge version requirement',
            () async {
              expect(
                (await engine.capabilities).supportsTokenLogprobs,
                isFalse,
              );
              final plain = await generate(_sample);
              await expectLater(
                generate(_sample.copyWith(topLogprobs: 0)),
                throwsA(
                  isA<LlamaUnsupportedException>().having(
                    (error) => error.message,
                    'message',
                    allOf(contains('topLogprobs'), contains('v0.1.112+')),
                  ),
                ),
              );
              expect(await generate(_sample), plain);
            },
          );
          return;
        }

        test('streams sampled logprobs from the raw distribution', () async {
          expect((await engine.capabilities).supportsTokenLogprobs, isTrue);
          final raw = await engine.scoreNextToken(_samplePrompt, topK: 3);
          final greedy = _sample.copyWith(
            temp: 0,
            maxTokens: 1,
            topLogprobs: 0,
          );
          final plain = engine.generate(_samplePrompt, params: greedy);
          final plainText = await plain.join();
          final plainLogprobs = rawTokenLogprobs(plain)!.single;
          expect(plainLogprobs.top, isEmpty);
          expect(plainLogprobs.sampled.token, raw.top.first.token);
          expect(
            plainLogprobs.sampled.logprob,
            closeTo(raw.top.first.logprob, 1e-3),
          );

          final forcedText = plainText == '!' ? '?' : '!';
          final forcedParams = greedy.copyWith(
            grammar: 'root ::= ${jsonEncode(forcedText)}',
            topLogprobs: 3,
            maxTokens: 4,
          );
          final forced = engine.generate(_samplePrompt, params: forcedParams);
          expect(await forced.join(), forcedText);
          final logprobs = rawTokenLogprobs(forced)!.single;
          expect(logprobs.sampled.token, isNot(plainLogprobs.sampled.token));
          expect(logprobs.sampled.bytes, utf8.encode(forcedText));
          expect(
            logprobs.top.map((entry) => entry.token),
            raw.top.map((entry) => entry.token),
          );
          for (final (index, entry) in logprobs.top.indexed) {
            expect(entry.logprob, closeTo(raw.top[index].logprob, 1e-3));
          }
          final score = await engine.scoreNextToken(
            _samplePrompt,
            candidates: [logprobs.sampled.token],
          );
          expect(
            logprobs.sampled.logprob,
            closeTo(score.candidates.single.logprob, 1e-3),
          );

          final stopped = engine.generate(
            _samplePrompt,
            params: forcedParams.copyWith(stopSequences: [forcedText]),
          );
          expect(await stopped.join(), isEmpty);
          expect(rawTokenLogprobs(stopped), isEmpty);

          final canceled = engine.generate(
            _samplePrompt,
            params: greedy.copyWith(
              grammar: 'root ::= ${jsonEncode('x ' * 64)}',
              stopSequences: ['unused stop'],
              maxTokens: 64,
            ),
          );
          await for (final _ in canceled) {
            engine.cancelGeneration();
          }
          expect(rawTokenLogprobs(canceled)!.length, inInclusiveRange(1, 63));
          expect(await generate(forcedParams), forcedText);
        });

        test(
          'suppresses end-of-generation even with positive EOS bias',
          () async {
            expect((await engine.capabilities).supportsIgnoreEos, isTrue);
            final metadata = await engine.getMetadata();
            final eos = (await engine.tokenize(
              metadata['tokenizer.ggml.eos_token']!,
              addSpecial: false,
            )).single;
            final word = (await engine.tokenize(
              ' world',
              addSpecial: false,
            )).last;
            final greedy = _sample.copyWith(
              temp: 0,
              maxTokens: 1,
              topK: 1,
              logitBias: {eos: 1000, word: 900},
            );
            expect(await generate(greedy), isEmpty);
            expect(
              await generate(greedy.copyWith(ignoreEos: true)),
              await engine.detokenize([word]),
            );
            expect(await generate(greedy), isEmpty);
          },
        );

        test(
          'reports the sampler controls and applies each sampling shape',
          () async {
            expect(
              (await engine.capabilities).samplerControls,
              controls.keys.toSet(),
            );
            final plain = await generate(_sample);
            expect(plain, isNotEmpty);
            for (final control in [
              SamplerControl.typicalP,
              SamplerControl.topNSigma,
              SamplerControl.xtc,
              SamplerControl.dynamicTemperature,
              SamplerControl.mirostat,
            ]) {
              final output = await generate(controls[control]!);
              expect(output, isNotEmpty, reason: control.name);
              expect(output, isNot(plain), reason: control.name);
            }
            expect(await generate(_sample), plain);
          },
        );

        test(
          'applies logit bias, token bans, DRY and custom breakers',
          () async {
            final prompt = ' hello' * 8;
            final history = await engine.tokenize(prompt, addSpecial: false);
            expect(history, hasLength(greaterThanOrEqualTo(8)));
            final repeated = history.last;
            final alternative = (await engine.tokenize(
              ' world',
              addSpecial: false,
            )).last;
            expect(
              history.sublist(history.length - 8),
              List.filled(8, repeated),
            );
            expect(alternative, isNot(repeated));
            final repeatedText = await engine.detokenize([repeated]);
            final alternativeText = await engine.detokenize([alternative]);
            final greedy = _sample.copyWith(
              temp: 0,
              maxTokens: 1,
              topK: 1,
              logitBias: {repeated: 1000, alternative: 900},
            );
            expect(await generate(greedy, prompt), repeatedText);
            expect(
              await generate(
                greedy.copyWith(
                  logitBias: {
                    repeated: double.negativeInfinity,
                    alternative: 900,
                  },
                ),
                prompt,
              ),
              alternativeText,
            );
            final dry = greedy.copyWith(
              dryMultiplier: 100,
              dryBase: 2,
              dryAllowedLength: 1,
              drySequenceBreakers: [],
            );
            expect(await generate(dry, prompt), alternativeText);
            expect(
              await generate(
                dry.copyWith(drySequenceBreakers: [repeatedText.trimLeft()]),
                prompt,
              ),
              repeatedText,
            );
          },
        );

        test(
          'keeps unsupported combinations and invalid arguments typed',
          () async {
            const grammar = 'root ::= "yes"';
            const budget = ThinkingBudget(
              maxTokens: 1,
              startTag: '<think>',
              endTag: '</think>',
            );
            final dynamic = controls[SamplerControl.dynamicTemperature]!;
            final bans = {3: double.negativeInfinity};
            final plain = await generate(_sample);
            for (final params in [
              dynamic.copyWith(grammar: grammar),
              dynamic.copyWith(thinkingBudget: budget),
              dynamic.copyWith(ignoreEos: true),
              dynamic.copyWith(logitBias: bans),
              _sample.copyWith(grammar: grammar, logitBias: bans),
              _sample.copyWith(thinkingBudget: budget, logitBias: bans),
            ]) {
              await expectLater(
                generate(params),
                throwsA(isA<LlamaUnsupportedException>()),
              );
            }
            for (final params in [
              _sample.copyWith(typicalP: 0),
              _sample.copyWith(mirostat: 2, typicalP: 0.5),
              _sample.copyWith(logitBias: {2147483647: 1}),
              _sample.copyWith(
                grammar: grammar,
                dryMultiplier: 100,
                dryBase: 100,
              ),
            ]) {
              await expectLater(
                generate(params),
                throwsA(isA<LlamaArgumentException>()),
              );
            }
            expect(await generate(_sample), plain);
          },
        );
      });
    }
  }
}
