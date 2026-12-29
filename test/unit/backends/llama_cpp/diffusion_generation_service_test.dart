@TestOn('vm')
library;

import 'dart:async';
import 'dart:ffi';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';
import 'package:llamadart/backend.dart';
import 'package:llamadart/llamadart.dart';
import 'package:llamadart/src/backends/llama_cpp/bindings.dart';
import 'package:llamadart/src/backends/llama_cpp/diffusion_api.dart';
import 'package:llamadart/src/backends/llama_cpp/exit_teardown_api.dart';
import 'package:llamadart/src/backends/llama_cpp/llama_cpp_backend.dart';
import 'package:llamadart/src/backends/llama_cpp/llama_cpp_service.dart';
import 'package:llamadart/src/backends/llama_cpp/native_barrier_api.dart';
import 'package:llamadart/src/backends/llama_cpp/worker.dart';
import 'package:test/test.dart';

import '../../../support/synthetic_embedding_gguf.dart';

const _modelParams = ModelParams(
  contextSize: 64,
  batchSize: 16,
  microBatchSize: 16,
  preferredBackend: GpuBackend.cpu,
  gpuLayers: 0,
  numberOfThreads: 2,
  numberOfThreadsBatch: 2,
);
const _params = DiffusionGenerationParams(
  maxTokens: 5,
  steps: 5,
  temp: 0.7,
  topK: 16,
  seed: 42,
  schedule: DiffusionSchedule.block(blockLength: 4),
);

void main() {
  group('diffusion output window', () {
    test('excludes mask tokens from visible text', () {
      final output = diffusionOutput(
        Int32List.fromList([100, 7, 101, 7, 102]),
        start: 1,
        end: 4,
        mask: 7,
        endTokens: {2},
      );
      expect(output.visible, [101]);
      expect(output.masked, 2);
    });

    test('trims visible text at the first end-of-generation token', () {
      final output = diffusionOutput(
        Int32List.fromList([100, 101, 2, 102, 7, 2]),
        start: 1,
        end: 6,
        mask: 7,
        endTokens: {2},
      );
      expect(output.visible, [101]);
      expect(output.masked, 1);
    });

    test('excludes block padding from text and mask count', () {
      final output = diffusionOutput(
        Int32List.fromList([100, 101, 102, 103, 7]),
        start: 1,
        end: 3,
        mask: 7,
        endTokens: {2},
      );
      expect(output.visible, [101, 102]);
      expect(output.masked, 0);
    });
  });

  late Directory directory;
  late _GatedService service;
  late LlamaCppObjectCalls calls;
  late Pointer<llama_context> diffusionContext;
  late Pointer<Int8> cancel;
  late Pointer<Int8> abort;
  late List<bool> abortEvents;
  late bool forceAbort;
  late bool diffusionExportsMissing;

  setUp(() {
    directory = Directory.systemTemp.createTempSync('diffusion_session_');
    addTearDown(() => directory.deleteSync(recursive: true));
    cancel = calloc<Int8>();
    abort = calloc<Int8>()..value = 1;
    addTearDown(() {
      calloc.free(cancel);
      calloc.free(abort);
    });
    abortEvents = [];
    forceAbort = false;
    diffusionExportsMissing = false;
    calls = LlamaCppObjectCalls.tracked(
      ExitTeardownApi.tryResolve(isWindows: Platform.isWindows)!,
      isWindows: Platform.isWindows,
      barrier: NativeBarrierApi.tryResolve(isWindows: Platform.isWindows),
      setAbortCallback: (context, callback, data) {
        final installed = callback != nullptr;
        if (installed) diffusionContext = context;
        abortEvents.add(installed);
        llama_set_abort_callback(
          context,
          callback,
          installed && forceAbort ? abort.cast() : data,
        );
      },
    );
    service = _GatedService(
      calls,
      diffusionApiLoader: ({required isWindows}) => diffusionExportsMissing
          ? null
          : DiffusionNativeApi.tryLoad(isWindows: isWindows),
    );
    addTearDown(() async {
      final engine = service.engine;
      if (engine == null) {
        service.dispose();
      } else {
        service.release();
        await engine.dispose();
      }
    });
  });

  File modelFile(String architecture, {bool hasMask = true}) =>
      writeSyntheticLlamaGguf(
        '${directory.path}/$architecture.gguf',
        architecture: architecture,
        uint32Metadata: {if (hasMask) 'tokenizer.ggml.mask_token_id': 7},
      );

  int load(String architecture, {bool hasMask = true}) {
    final model = service.loadModel(
      modelFile(architecture, hasMask: hasMask).path,
      _modelParams,
    );
    return service.createContext(model, _modelParams);
  }

  test(
    'missing diffusion exports reach the engine as a version requirement',
    () async {
      diffusionExportsMissing = true;
      final engine = await service.startEngine();
      await engine.loadModel(
        modelFile('dream').path,
        modelParams: _modelParams,
      );
      expect((await engine.capabilities).supportsDiffusionGeneration, isFalse);
      await expectLater(
        engine.generate('ab').toList(),
        throwsA(
          isA<LlamaUnsupportedException>().having(
            (error) => error.message,
            'message',
            allOf(
              contains('LlamaEngine.generateDiffusion'),
              contains(
                'requires llamadart-native v1.2.0-6 or newer with diffusion ABI 1',
              ),
              isNot(contains('issues/299')),
            ),
          ),
        ),
      );
      await expectLater(
        engine.generateDiffusion('ab', params: _params),
        emitsInOrder([
          emitsError(
            isA<LlamaUnsupportedException>().having(
              (error) => error.message,
              'message',
              allOf(contains('v1.2.0-6'), contains('diffusion ABI 1')),
            ),
          ),
          emitsDone,
        ]),
      );
      expect(abortEvents, isEmpty);
    },
  );

  test(
    'engine capabilities do not stall joining a parallel generation',
    () async {
      final engine = await service.startEngine();
      await engine.loadModel(
        modelFile('llama', hasMask: false).path,
        modelParams: _modelParams.copyWith(maxParallelGenerations: 2),
      );
      const params = GenerationParams(
        streamBatchTokenThreshold: 1,
        streamBatchByteThreshold: 1,
      );
      final firstToken = Completer<String>();
      final a = engine
          .generate('A', params: params)
          .listen(firstToken.complete);
      try {
        expect(await firstToken.future.timeout(_requestTimeout), 'A');
        expect(
          (await engine.capabilities.timeout(
            _requestTimeout,
          )).supportsDiffusionGeneration,
          isFalse,
        );
        expect(
          await engine
              .generate('B', params: params)
              .single
              .timeout(_requestTimeout),
          'B',
        );
        expect(service.generationReleased, isFalse);
      } finally {
        service.release();
        await a.cancel();
      }
    },
  );

  group('native diffusion ABI 1', () {
    test('defaults to blocks for LLaDA and timesteps for Dream', () async {
      final config = _modelParams.copyWith(batchSize: 64, microBatchSize: 64);
      for (final (architecture, expectedSteps) in [
        ('llada', 4),
        ('dream', 3),
      ]) {
        final model = service.loadModel(modelFile(architecture).path, config);
        final context = service.createContext(model, config);
        final finalUpdate = await service
            .generateDiffusion(
              context,
              'ab',
              const DiffusionGenerationParams(
                maxTokens: 31,
                steps: 3,
                seed: 42,
              ),
              cancel.address,
            )
            .last;
        expect(finalUpdate.totalSteps, expectedSteps, reason: architecture);
      }
    });

    test('rejects diffusion generation on a parallel context', () async {
      final config = _modelParams.copyWith(maxParallelGenerations: 2);
      final model = service.loadModel(
        modelFile('llama', hasMask: false).path,
        config,
      );
      final context = service.createContext(model, config);
      await expectLater(
        service.generateDiffusion(context, 'ab', _params, cancel.address),
        emitsError(
          isA<LlamaUnsupportedException>().having(
            (error) => error.message,
            'message',
            contains('maxParallelGenerations=2'),
          ),
        ),
      );
    });

    test(
      'engine capabilities reply while a diffusion session is open',
      () async {
        final engine = await service.startEngine();
        await engine.loadModel(
          modelFile('dream').path,
          modelParams: _modelParams,
        );
        service.holdDiffusion = true;
        final first = Completer<DiffusionGenerationUpdate>();
        final subscription = engine
            .generateDiffusion('ab', params: _params)
            .listen((update) {
              if (!first.isCompleted) first.complete(update);
            }, onError: first.completeError);
        try {
          expect(
            (await first.future.timeout(_requestTimeout)).isFinal,
            isFalse,
          );
          expect(
            (await engine.capabilities.timeout(
              _requestTimeout,
            )).supportsDiffusionGeneration,
            isTrue,
          );
          expect(service.generationReleased, isFalse);
        } finally {
          service.release();
          await subscription.cancel();
        }
      },
    );

    test('a free-only context still returns engine capabilities', () async {
      final engine = await service.startEngine();
      await engine.loadModel(
        modelFile('dream').path,
        modelParams: _modelParams,
      );
      expect((await engine.capabilities).supportsDiffusionGeneration, isTrue);
      await engine.generateDiffusion('ab', params: _params).last;
      calls.failures.markFreeOnly('synthetic native failure', [
        diffusionContext,
      ]);
      final capabilities = await engine.capabilities;
      expect(capabilities.isSupported, isTrue);
      expect(capabilities.supportsDiffusionGeneration, isFalse);
    });

    test(
      'engine can listen to a new diffusion stream before cancel completes',
      () async {
        final engine = await service.startEngine();
        await engine.loadModel(
          modelFile('dream').path,
          modelParams: _modelParams,
        );
        service.holdDiffusion = true;
        final first = StreamIterator(
          engine.generateDiffusion('ab', params: _params),
        );
        Future<void>? cancellation;
        try {
          expect(await first.moveNext().timeout(_requestTimeout), isTrue);
          cancellation = first.cancel();
          final next = expectLater(
            engine.generateDiffusion('ba', params: _params).last,
            completion(
              isA<DiffusionGenerationUpdate>().having(
                (update) => update.isFinal,
                'isFinal',
                isTrue,
              ),
            ),
          );
          await engine.capabilities.timeout(_requestTimeout);
          service.release();
          await next;
        } finally {
          service.release();
          await (cancellation ?? first.cancel());
        }
      },
    );

    for (final architecture in ['llada', 'dream']) {
      test(
        '$architecture streams rounded steps and preserves embeddings',
        () async {
          final context = load(architecture);
          expect(service.supportsDiffusionGeneration(context), isTrue);
          final embedding = service.embed(context, 'ab');
          final snapshots = await service
              .generateDiffusion(context, 'ab', _params, cancel.address)
              .toList();
          expect(snapshots, isNotEmpty);
          expect(snapshots.last.isFinal, isTrue);
          expect(snapshots.last.step, 6);
          expect(snapshots.every((value) => value.totalSteps == 6), isTrue);
          expect(snapshots.every((value) => value.maskedTokens <= 5), isTrue);
          expect(abortEvents, [true, false]);
          expect(
            await service
                .generateDiffusion(context, 'ab', _params, cancel.address)
                .last
                .then((update) => update.text),
            snapshots.last.text,
          );
          expect(service.embed(context, 'ab'), embedding);
        },
      );
    }

    test(
      'refuses a non-diffusion GGUF or a GGUF without a mask token',
      () async {
        for (final architecture in ['llama', 'dream']) {
          final context = load(architecture, hasMask: false);
          expect(service.supportsDiffusionGeneration(context), isFalse);
          await expectLater(
            service.generateDiffusion(context, 'ab', _params, cancel.address),
            emitsError(isA<LlamaUnsupportedException>()),
          );
        }
      },
    );

    test('block padding stays out of generated text', () async {
      const prompt = 'ab';
      const blockLength = 16;
      final file = writeSyntheticLlamaGguf(
        '${directory.path}/llada.gguf',
        architecture: 'llada',
        byteFallback: false,
        uint32Metadata: {'tokenizer.ggml.mask_token_id': 0},
      );
      final model = service.loadModel(file.path, _modelParams);
      final context = service.createContext(model, _modelParams);
      final fullBlockOutput =
          blockLength - service.tokenize(model, prompt, true).length;

      // Both requests denoise the same native canvas with the same sampler seed.
      Future<String> generateText(int maxTokens) async {
        final update = await service
            .generateDiffusion(
              context,
              prompt,
              DiffusionGenerationParams(
                maxTokens: maxTokens,
                steps: 1,
                schedule: const DiffusionSchedule.block(
                  blockLength: blockLength,
                ),
                temp: 1,
                seed: 42,
              ),
              cancel.address,
            )
            .last;
        return update.text;
      }

      final limited = await generateText(1);
      final fullBlock = await generateText(fullBlockOutput);
      expect(limited, hasLength(1));
      expect(fullBlock, startsWith(limited));
      expect(fullBlock.length, greaterThan(limited.length));
    });

    test('names each capacity exceeded by the rounded canvas', () async {
      final model = service.loadModel(modelFile('llada').path, _modelParams);
      final context = service.createContext(model, _modelParams);
      final promptTokens = service.tokenize(model, 'ab', true).length;
      await expectLater(
        service.generateDiffusion(
          context,
          'ab',
          DiffusionGenerationParams(
            maxTokens: _modelParams.microBatchSize - promptTokens,
            schedule: const DiffusionSchedule.block(blockLength: 10),
          ),
          cancel.address,
        ),
        emitsError(
          isA<LlamaContextException>().having(
            (error) => error.message,
            'message',
            allOf(
              contains('ModelParams.batchSize'),
              contains('ModelParams.microBatchSize'),
            ),
          ),
        ),
      );
      expect(abortEvents, isEmpty);
    });

    test(
      'reports configured contextSize even when native pads the context',
      () async {
        final context = load('dream');
        await expectLater(
          service.generateDiffusion(
            context,
            'ab',
            const DiffusionGenerationParams(maxTokens: 64),
            cancel.address,
          ),
          emitsError(
            isA<LlamaContextException>().having(
              (error) => error.message,
              'message',
              contains('ModelParams.contextSize (64)'),
            ),
          ),
        );
        expect(abortEvents, isEmpty);
      },
    );

    test('does not narrow an out-of-range seed into the native ABI', () async {
      final context = load('dream');
      await expectLater(
        service.generateDiffusion(
          context,
          'ab',
          const DiffusionGenerationParams(seed: 0x100000000),
          cancel.address,
        ),
        emitsError(isA<LlamaArgumentException>()),
      );
      expect(abortEvents, isEmpty);
    });

    test(
      'clears the abort callback on cancel and subscription cancel',
      () async {
        final context = load('dream');
        final first = await service
            .generateDiffusion(context, 'ab', _params, cancel.address)
            .first;
        expect(first.isFinal, isFalse);
        expect(abortEvents, [true, false]);
        abortEvents.clear();

        final updates = <DiffusionGenerationUpdate>[];
        await for (final update in service.generateDiffusion(
          context,
          'ab',
          _params,
          cancel.address,
        )) {
          updates.add(update);
          cancel.value = 1;
        }
        expect(updates, hasLength(1));
        expect(updates.single.isFinal, isFalse);
        expect(abortEvents, [true, false]);

        abortEvents.clear();
        expect(
          await service
              .generateDiffusion(context, 'ab', _params, cancel.address)
              .toList(),
          isEmpty,
        );
        expect(abortEvents, isEmpty);
      },
    );

    test('clears the abort callback on a native decode failure', () async {
      final context = load('dream');
      forceAbort = true;
      await expectLater(
        service.generateDiffusion(context, 'ab', _params, cancel.address),
        emitsInOrder([emitsError(isA<LlamaInferenceException>()), emitsDone]),
      );
      expect(abortEvents, [true, false]);
      forceAbort = false;
      expect(
        (await service
                .generateDiffusion(context, 'ab', _params, cancel.address)
                .last)
            .isFinal,
        isTrue,
      );
    });
  });
}

const _requestTimeout = Duration(seconds: 3);

class _GatedService extends LlamaCppService {
  final _gate = Completer<void>();
  LlamaEngine? engine;
  bool holdDiffusion = false;

  _GatedService(LlamaCppObjectCalls calls, {required super.diffusionApiLoader})
    : super(objectCalls: calls) {
    initializeBackend();
  }

  bool get generationReleased => _gate.isCompleted;

  void release() {
    if (!_gate.isCompleted) _gate.complete();
  }

  Future<LlamaEngine> startEngine() async {
    final boot = ReceivePort();
    runLlamaWorkerForTesting(boot.sendPort, this, exitOnDispose: false);
    final worker = await boot.first as SendPort;
    boot.close();
    final handshake = ReceivePort();
    worker.send(WorkerHandshake(LlamaLogLevel.warn, handshake.sendPort));
    expect(await handshake.first, isA<DoneResponse>());
    handshake.close();
    return engine = LlamaEngine(NativeLlamaBackend(initialSendPort: worker));
  }

  @override
  void initializeBackend() {
    if (!_initialized) {
      super.initializeBackend();
      _initialized = true;
    }
  }

  bool _initialized = false;

  @override
  Stream<List<int>> generateParallel(
    GenerateRequest request, {
    required void Function(BackendGenerationLimit) onLimit,
    required void Function(List<LlamaGeneratedTokenLogprobs>) onTokenLogprobs,
    required void Function(
      ({int promptTokens, int cachedPromptTokens, int completionTokens}),
    )
    onUsage,
  }) async* {
    yield request.prompt!.codeUnits;
    if (request.prompt == 'A') await _gate.future;
  }

  @override
  Stream<DiffusionGenerationUpdate> generateDiffusion(
    int contextHandle,
    String prompt,
    DiffusionGenerationParams options,
    int cancelFlagAddress,
  ) async* {
    await for (final update in super.generateDiffusion(
      contextHandle,
      prompt,
      options,
      cancelFlagAddress,
    )) {
      yield update;
      if (holdDiffusion) await _gate.future;
    }
  }
}
