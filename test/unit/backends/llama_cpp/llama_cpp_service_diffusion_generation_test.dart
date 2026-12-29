@TestOn('vm')
library;

import 'dart:ffi';
import 'dart:io';

import 'package:ffi/ffi.dart';
import 'package:llamadart/llamadart.dart';
import 'package:llamadart/src/backends/llama_cpp/bindings.dart';
import 'package:llamadart/src/backends/llama_cpp/diffusion_api.dart';
import 'package:llamadart/src/backends/llama_cpp/exit_teardown_api.dart';
import 'package:llamadart/src/backends/llama_cpp/llama_cpp_service.dart';
import 'package:llamadart/src/backends/llama_cpp/worker_messages.dart';
import 'package:test/test.dart';

import '../../../support/synthetic_embedding_gguf.dart';

const _modelParams = ModelParams(
  contextSize: 64,
  batchSize: 8,
  microBatchSize: 8,
  gpuLayers: 0,
  preferredBackend: GpuBackend.cpu,
  numberOfThreads: 2,
  numberOfThreadsBatch: 2,
);
const _generationParams = GenerationParams(
  maxTokens: 1,
  temp: 0,
  ignoreEos: true,
);
const _messages = [
  LlamaChatMessage.fromText(role: LlamaChatRole.user, text: 'ab'),
];

void main() {
  late Directory directory;
  setUp(() {
    directory = Directory.systemTemp.createTempSync('diffusion_generation_');
    addTearDown(() => directory.deleteSync(recursive: true));
  });

  File writeModel(String architecture) => writeSyntheticLlamaGguf(
    '${directory.path}/model.gguf',
    architecture: architecture,
    uint32Metadata: const {
      'tokenizer.ggml.mask_token_id': 7,
      'tokenizer.ggml.fim_pre_token_id': 243,
      'tokenizer.ggml.fim_suf_token_id': 244,
      'tokenizer.ggml.fim_mid_token_id': 245,
    },
    stringMetadata: const {'tokenizer.chat_template': 'ab'},
  );

  group('diffusion probe cache', () {
    late LlamaCppService service;
    late Pointer<Int8> cancel;
    late bool? diffusion;
    late int probeCalls;

    setUp(() {
      cancel = calloc<Int8>();
      addTearDown(() => calloc.free(cancel));
      diffusion = false;
      probeCalls = 0;
      service = LlamaCppService(
        diffusionProbe: (_) {
          probeCalls++;
          return diffusion ?? (throw ArgumentError('missing symbol'));
        },
      )..initializeBackend();
      addTearDown(service.dispose);
    });

    test('reuses the autoregressive result across requests', () async {
      final model = service.loadModel(writeModel('llama').path, _modelParams);
      expect(probeCalls, 1);
      final context = service.createContext(model, _modelParams);

      expect(
        service.generationCapabilities(model).tokenPromptGeneration,
        isTrue,
      );
      expect(service.generationCapabilities(model).infill, isTrue);
      expect(
        await service
            .generate(context, 'ab', _generationParams, cancel.address)
            .toList(),
        isNotEmpty,
      );
      expect(
        service
            .scoreNextToken(
              context,
              'ab',
              candidates: const [],
              topK: 2,
              reusePromptPrefix: true,
            )
            .top,
        hasLength(2),
      );
      expect(service.embed(context, 'ab'), hasLength(16));
      expect(probeCalls, 1);
    });

    test('reuses the diffusion result and still refuses decoding', () async {
      diffusion = true;
      final model = service.loadModel(writeModel('dream').path, _modelParams);
      expect(probeCalls, 1);
      final context = service.createContext(model, _modelParams);

      final capabilities = service.generationCapabilities(model);
      expect(capabilities.tokenPromptGeneration, isFalse);
      expect(capabilities.infill, isFalse);
      await expectLater(
        service.generate(context, 'ab', _generationParams, cancel.address),
        emitsInOrder([
          emitsError(_diffusionRefusal('dream', 'Text generation')),
          emitsDone,
        ]),
      );
      expect(
        () => service.scoreNextToken(
          context,
          'ab',
          candidates: const [],
          topK: 2,
          reusePromptPrefix: true,
        ),
        throwsA(_diffusionRefusal('dream', 'Next-token scoring')),
      );
      expect(probeCalls, 1);
    });

    test(
      'reuses a missing probe outcome with caller-specific errors',
      () async {
        Matcher missingProbe(String diagnostic) => _unsupportedMessage(
          allOf(startsWith(diagnostic), contains('llama_model_is_diffusion')),
        );

        diffusion = null;
        final model = service.loadModel(writeModel('llama').path, _modelParams);
        expect(probeCalls, 1);
        final context = service.createContext(model, _modelParams);

        expect(
          () => service.generationCapabilities(model),
          throwsA(missingProbe('Cannot verify native generation capabilities')),
        );
        await expectLater(
          service.generate(context, 'ab', _generationParams, cancel.address),
          emitsInOrder([
            emitsError(
              missingProbe(
                'Cannot verify autoregressive decoding for Text generation',
              ),
            ),
            emitsDone,
          ]),
        );
        expect(
          () => service.scoreNextToken(
            context,
            'ab',
            candidates: const [],
            topK: 2,
            reusePromptPrefix: true,
          ),
          throwsA(
            missingProbe(
              'Cannot verify autoregressive decoding for Next-token scoring',
            ),
          ),
        );
        expect(probeCalls, 1);
      },
    );

    test('probes again after unloading and reloading', () {
      final first = service.loadModel(writeModel('llama').path, _modelParams);
      expect(probeCalls, 1);
      expect(
        service.generationCapabilities(first).tokenPromptGeneration,
        isTrue,
      );
      service.freeModel(first);

      diffusion = true;
      final second = service.loadModel(writeModel('dream').path, _modelParams);
      expect(probeCalls, 2);
      expect(
        service.generationCapabilities(second).tokenPromptGeneration,
        isFalse,
      );
      expect(probeCalls, 2);
    });
  });

  group('native service', () {
    late LlamaCppService service;
    late Pointer<Int8> cancel;
    late int decodes;

    setUp(() {
      cancel = calloc<Int8>();
      addTearDown(() => calloc.free(cancel));
      decodes = 0;
      service = LlamaCppService(
        objectCalls: LlamaCppObjectCalls.untracked(
          decode: (context, batch) {
            decodes++;
            return llama_decode(context, batch);
          },
        ),
      )..initializeBackend();
      addTearDown(service.dispose);
    });

    for (final architecture in ['llada', 'dream']) {
      group(architecture, () {
        late int model;
        late int context;
        setUp(() {
          model = service.loadModel(
            writeModel(architecture).path,
            _modelParams,
          );
          context = service.createContext(model, _modelParams);
        });

        test('generate refuses before decode', () async {
          await expectLater(
            service.generate(context, 'ab', _generationParams, cancel.address),
            emitsInOrder([
              emitsError(_diffusionRefusal(architecture, 'Text generation')),
              emitsDone,
            ]),
          );
          expect(decodes, 0);
        });

        test('generateFromTokens refuses before decode', () async {
          await expectLater(
            service.generateFromTokens(
              context,
              const [1, 100, 101],
              _generationParams,
              cancel.address,
            ),
            emitsInOrder([
              emitsError(_diffusionRefusal(architecture, 'Text generation')),
              emitsDone,
            ]),
          );
          expect(decodes, 0);
        });

        test('generateInfill refuses before decode', () async {
          await expectLater(
            service.generateInfill(
              context,
              LlamaCppInfillInput(prefix: 'a', suffix: 'b'),
              _generationParams,
              cancel.address,
            ),
            emitsInOrder([
              emitsError(_diffusionRefusal(architecture, 'Text generation')),
              emitsDone,
            ]),
          );
          expect(decodes, 0);
        });

        test('generateChatPrompt refuses before decode', () async {
          await expectLater(
            service.generateChatPrompt(
              context,
              'ab',
              _generationParams,
              cancel.address,
              mediaMarker: '<media>',
            ),
            emitsInOrder([
              emitsError(_diffusionRefusal(architecture, 'Text generation')),
              emitsDone,
            ]),
          );
          expect(decodes, 0);
        });

        for (final reuse in [true, false]) {
          test('scoreNextToken refuses before decode (reuse: $reuse)', () {
            expect(
              () => service.scoreNextToken(
                context,
                'ab',
                candidates: const [],
                topK: 2,
                reusePromptPrefix: reuse,
              ),
              throwsA(_diffusionRefusal(architecture, 'Next-token scoring')),
            );
            expect(decodes, 0);
          });
        }

        test('does not advertise token prompts', () {
          expect(
            service.generationCapabilities(model).tokenPromptGeneration,
            isFalse,
          );
        });

        test('does not advertise infill even with FIM tokens', () {
          expect(service.generationCapabilities(model).infill, isFalse);
        });

        test('embeds after loading a diffusion model', () {
          expect(service.embed(context, 'ab'), hasLength(16));
          expect(decodes, greaterThan(0));
        });
      });
    }

    test(
      'autoregressive Llama still generates, scores and advertises FIM',
      () async {
        final model = service.loadModel(writeModel('llama').path, _modelParams);
        final context = service.createContext(model, _modelParams);
        final generated = await service
            .generate(context, 'ab', _generationParams, cancel.address)
            .toList();
        expect(generated, isNotEmpty);
        expect(
          service
              .scoreNextToken(
                context,
                'ab',
                candidates: const [],
                topK: 2,
                reusePromptPrefix: true,
              )
              .top,
          hasLength(2),
        );
        final capabilities = service.generationCapabilities(model);
        expect(capabilities.tokenPromptGeneration, isTrue);
        expect(capabilities.infill, isTrue);
      },
    );
  });

  group('public engine through the worker', () {
    late LlamaEngine engine;
    setUp(() async {
      engine = LlamaEngine(LlamaBackend());
      addTearDown(engine.dispose);
      await engine.loadModel(
        writeModel('dream').path,
        modelParams: _modelParams,
      );
    });

    test('generate preserves the diffusion-specific error', () async {
      await expectLater(
        engine.generate('ab', params: _generationParams).join(),
        throwsA(
          allOf(
            _diffusionRefusal('dream', 'Text generation'),
            _unsupportedMessage(contains('LlamaEngine.generateDiffusion')),
          ),
        ),
      );
    });

    test(
      'generateDiffusion reports missing native exports through the worker',
      () async {
        expect(
          (await engine.capabilities).supportsDiffusionGeneration,
          isFalse,
        );
        await expectLater(
          engine.generateDiffusion('ab').toList(),
          throwsA(_unsupportedMessage(contains('llamadart-native v1.2.0-6'))),
        );
      },
      skip: DiffusionNativeApi.tryLoad(isWindows: Platform.isWindows) != null,
    );

    test('generateFromTokens refuses at the capability check', () async {
      await expectLater(
        engine.generateFromTokens(const [
          1,
          100,
          101,
        ], params: _generationParams).join(),
        throwsA(
          _unsupportedMessage(
            contains('does not support token prompt generation'),
          ),
        ),
      );
    });

    test('generateInfill refuses at the capability check', () async {
      await expectLater(
        engine
            .generateInfill(prefix: 'a', suffix: 'b', params: _generationParams)
            .join(),
        throwsA(
          _unsupportedMessage(contains('does not support fill-in-the-middle')),
        ),
      );
    });

    test('create preserves the diffusion-specific error', () async {
      await expectLater(
        engine.create(_messages, params: _generationParams).toList(),
        throwsA(_diffusionRefusal('dream', 'Text generation')),
      );
    });

    test(
      'complete with responseFormat preserves the diffusion-specific error',
      () async {
        await expectLater(
          engine.complete(
            _messages,
            params: _generationParams,
            responseFormat: const {
              'type': 'json_schema',
              'json_schema': {
                'name': 'answer',
                'schema': {
                  'type': 'object',
                  'properties': {
                    'answer': {'type': 'integer'},
                  },
                  'required': ['answer'],
                },
              },
            },
          ),
          throwsA(_diffusionRefusal('dream', 'Text generation')),
        );
      },
    );

    test('scoreNextToken preserves the diffusion-specific error', () async {
      await expectLater(
        engine.scoreNextToken('ab', topK: 2),
        throwsA(_diffusionRefusal('dream', 'Next-token scoring')),
      );
    });

    test('reports token prompts and infill as unsupported', () async {
      final capabilities = await engine.capabilities;
      expect(capabilities.supportsTokenPromptGeneration, isFalse);
      expect(capabilities.supportsInfill, isFalse);
    });

    test('embeds through the worker', () async {
      expect(await engine.embed('ab'), hasLength(16));
    });
  });
}

Matcher _unsupportedMessage(Matcher message) => isA<LlamaUnsupportedException>()
    .having((error) => error.message, 'message', message);

Matcher _diffusionRefusal(String architecture, String capability) =>
    _unsupportedMessage(
      allOf(
        contains(capability),
        contains('diffusion language model'),
        contains('general.architecture=$architecture'),
        contains('https://github.com/leehack/llamadart-native/issues/299'),
      ),
    );
