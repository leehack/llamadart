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
import 'package:llamadart/src/backends/llama_cpp/native_barrier_api.dart';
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
  final hasApi =
      DiffusionNativeApi.tryLoad(isWindows: Platform.isWindows) != null;
  late Directory directory;
  late LlamaCppService service;
  late Pointer<Int8> cancel;
  late Pointer<Int8> abort;
  late List<bool> abortEvents;
  late bool forceAbort;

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
    service = LlamaCppService(
      objectCalls: LlamaCppObjectCalls.tracked(
        ExitTeardownApi.tryResolve(isWindows: Platform.isWindows)!,
        isWindows: Platform.isWindows,
        barrier: NativeBarrierApi.tryResolve(isWindows: Platform.isWindows),
        setAbortCallback: (context, callback, data) {
          final installed = callback != nullptr;
          abortEvents.add(installed);
          llama_set_abort_callback(
            context,
            callback,
            installed && forceAbort ? abort.cast() : data,
          );
        },
      ),
    )..initializeBackend();
    addTearDown(service.dispose);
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
    'older runtime refuses with a version requirement',
    () async {
      final context = load('dream');
      expect(service.supportsDiffusionGeneration(context), isFalse);
      await expectLater(
        service.generateDiffusion(context, 'ab', _params, cancel.address),
        emitsInOrder([
          emitsError(
            isA<LlamaUnsupportedException>().having(
              (error) => error.message,
              'message',
              contains('v1.2.0-6'),
            ),
          ),
          emitsDone,
        ]),
      );
      expect(abortEvents, isEmpty);
    },
    skip: hasApi
        ? 'Requires the pinned runtime without diffusion ABI 1'
        : false,
  );

  group('native diffusion ABI 1', () {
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
  }, skip: hasApi ? false : 'Requires a local bundle with diffusion ABI 1');
}
