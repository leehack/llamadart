@TestOn('vm')
library;

import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';
import 'package:llamadart/llamadart.dart';
import 'package:llamadart/src/backends/llama_cpp/bindings.dart';
import 'package:llamadart/src/backends/llama_cpp/exit_teardown_api.dart';
import 'package:llamadart/src/backends/llama_cpp/llama_cpp_service.dart';
import 'package:test/test.dart';

import '../../../support/fake_native_barrier.dart';
import '../../../support/recording_exit_teardown.dart';
import '../../../support/synthetic_embedding_gguf.dart';

void main() {
  final context = Pointer<llama_context>.fromAddress(100);
  final batch = Pointer<llama_batch_ext>.fromAddress(200);
  final memory = llama_memory_t.fromAddress(300);
  final otherContext = Pointer<llama_context>.fromAddress(400);
  final otherMemory = llama_memory_t.fromAddress(500);
  late Pointer<Float> logitRow;
  late FakeNativeBarrier barrier;
  late List<Object> calls;
  late int result;
  late bool causal;
  late bool hasMemory;

  setUp(() {
    logitRow = calloc<Float>(4);
    logitRow.asTypedList(4).setAll(0, [0.25, 0.5, 0.75, 1]);
    barrier = FakeNativeBarrier();
    calls = [];
    result = 0;
    causal = false;
    hasMemory = false;
  });
  tearDown(() {
    calloc.free(logitRow);
    barrier.dispose();
  });

  LlamaCppObjectCalls objectCalls({
    bool hasApi = true,
    bool hasOutput = true,
    bool hasBarrier = true,
    LlamaCppDecisionLabelApi? decisionLabels,
  }) {
    final exit = RecordingExitTeardown(
      ExitTeardownApi.tryResolve(isWindows: Platform.isWindows)!,
    );
    return LlamaCppObjectCalls.tracked(
      exit.api,
      barrier: hasBarrier ? barrier.api : null,
      mixedBatchResolver: () => hasApi
          ? LlamaCppMixedBatchApi(
              init: (ctx) {
                if (hasMemory && hasBarrier) {
                  expect(barrier.memoryClearCalls, [(memory, true)]);
                }
                calls.add(('init', ctx));
                return batch;
              },
              addToken: (owner, sequence, token) {
                calls.add(('add', owner, sequence, token));
                return token - 1;
              },
              setPosition: (owner, row, position) {
                calls.add(('position', owner, row, position.value));
                return true;
              },
              setLogitsRow: hasOutput
                  ? (owner, row, enabled) {
                      calls.add(('output', owner, row, enabled));
                      return true;
                    }
                  : null,
              process: (ctx, type, owner) {
                calls.add(('process', ctx, type, owner));
                return result;
              },
              getLogits: (ctx, row) {
                calls.add(('logits', ctx, row));
                return logitRow;
              },
              free: (owner) => calls.add(('free', owner)),
              getMemory: (ctx) => ctx == otherContext
                  ? otherMemory
                  : hasMemory
                  ? memory
                  : nullptr,
              isCausal: (_) => causal,
              decisionCapacity: (_) => 3,
              decisionLabels: decisionLabels,
            )
          : null,
    );
  }

  Float32List evaluate(LlamaCppObjectCalls api) => api.decisionBatchLogits(
    context,
    Int32List.fromList([1, 2, 3]),
    Int32List.fromList([3, 0, 3]),
    vocabSize: 4,
  );

  test('reads only the last position of one guarded extended batch', () {
    final logits = evaluate(objectCalls());
    logitRow[3] = -1;
    expect(logits, [1, 0.25, 1]);
    expect(calls, [
      ('init', context),
      ('add', batch, 0, 1),
      ('position', batch, 0, 0),
      ('add', batch, 0, 2),
      ('position', batch, 1, 1),
      ('add', batch, 0, 3),
      ('position', batch, 2, 2),
      ('output', batch, 2, true),
      ('process', context, 1, batch),
      ('logits', context, -1),
      ('free', batch),
    ]);
  });

  test('frees the batch on process failure and reads no logits', () {
    result = -1;
    expect(
      () => evaluate(objectCalls()),
      throwsA(isA<LlamaInferenceException>()),
    );
    expect(calls.sublist(calls.length - 2), [
      ('process', context, 1, batch),
      ('free', batch),
    ]);
    expect(calls.whereType<(String, Pointer<llama_context>, int)>(), isEmpty);
  });

  test(
    'rejects a prompt exceeding the actual micro-batch before allocation',
    () {
      expect(
        () => objectCalls().decisionBatchLogits(
          context,
          Int32List.fromList([0, 1, 2, 3]),
          Int32List.fromList([0]),
          vocabSize: 4,
        ),
        throwsA(
          isA<LlamaContextException>().having(
            (error) => error.message,
            'message',
            allOf(contains('4 tokens'), contains('3 tokens')),
          ),
        ),
      );
      expect(calls, isEmpty);
    },
  );

  for (final causalAttention in [false, true]) {
    test(
      'clears only the scoring context before batching (causal: $causalAttention)',
      () {
        hasMemory = true;
        causal = causalAttention;
        final api = objectCalls();
        expect(api.decisionContextUnsupportedReason(context), isNull);
        expect(api.decisionContextProperties(context), (
          hasMemory: true,
          isCausal: causalAttention,
        ));
        expect(evaluate(api), [1, 0.25, 1]);
        expect(barrier.memoryClearCalls, [(memory, true)]);
        expect(calls.last, ('free', batch));
      },
    );
  }

  test('a partial wrapper still supports a memoryless context', () {
    final api = objectCalls(hasBarrier: false);
    expect(api.decisionContextUnsupportedReason(context), isNull);
    expect(api.decisionContextProperties(context), (
      hasMemory: false,
      isCausal: false,
    ));
    expect(evaluate(api), [1, 0.25, 1]);
    expect(barrier.memoryClearCalls, isEmpty);
  });

  test('a partial wrapper refuses memory before batch allocation', () {
    final api = objectCalls(hasBarrier: false);
    hasMemory = true;
    expect(
      api.decisionContextUnsupportedReason(context),
      allOf(contains('llama_dart_memory_clear'), contains('v0.6.0-1')),
    );
    expect(() => evaluate(api), throwsA(isA<LlamaUnsupportedException>()));
    expect(calls, isEmpty);
  });

  test('refuses older mixed-batch runtimes before dispatch', () {
    for (final api in [
      objectCalls(hasApi: false),
      objectCalls(hasOutput: false),
    ]) {
      expect(
        () => evaluate(api),
        throwsA(
          isA<LlamaUnsupportedException>().having(
            (error) => error.message,
            'message',
            contains('llamadart-native v0.8.0'),
          ),
        ),
      );
    }
    expect(calls, isEmpty);
  });

  test('service reports the allocated context memory and causal attention', () {
    final directory = Directory.systemTemp.createTempSync();
    addTearDown(() => directory.deleteSync(recursive: true));
    final path = '${directory.path}/model.gguf';
    writeSyntheticLlamaGguf(path);
    final service = LlamaCppService(objectCalls: objectCalls())
      ..initializeBackend();
    addTearDown(service.dispose);
    const params = ModelParams(
      device: ComputeDevice.cpu,
      numberOfThreads: 2,
      numberOfThreadsBatch: 2,
      contextSize: 64,
    );
    final model = service.loadModel(path, params);
    final handle = service.createContext(model, params);
    hasMemory = true;
    causal = true;
    final info = service.decisionLogitsInfo(handle);
    expect(info.isSupported, isTrue);
    expect(info.hasMemory, isTrue);
    expect(info.isCausal, isTrue);
  });

  for (final (badLabel, badSpelling) in [
    (false, false),
    (true, false),
    (false, true),
  ]) {
    test(
      'copies Nemotron metadata (invalid label: $badLabel, invalid spelling: $badSpelling)',
      () {
        final directory = Directory.systemTemp.createTempSync();
        addTearDown(() => directory.deleteSync(recursive: true));
        final fixture = writeSyntheticLlamaGguf(
          '${directory.path}/model.gguf',
          byteFallback: false,
          contextLength: 96,
          uint32Metadata: {'tokenizer.ggml.mask_token_id': 2},
          stringMetadata: {'llama.decision.type': 'nvidia-nemotron-decision'},
        );
        if (badSpelling) {
          final bytes = fixture.readAsBytesSync();
          final at = bytes.indexOf(0x3c);
          expect(bytes.sublist(at, at + 5), '<unk>'.codeUnits);
          bytes.setAll(at, utf8.encode('ab😀').take(5));
          fixture.writeAsBytesSync(bytes);
        }
        final labelReads = <(int, int)>[];
        final service = LlamaCppService(
          objectCalls: objectCalls(
            decisionLabels: (
              count: (model) {
                expect(model, isNot(nullptr));
                return 2;
              },
              read: (model, index, buffer, capacity) {
                expect(model, isNot(nullptr));
                labelReads.add((index, capacity));
                if (capacity == 0) {
                  expect(buffer, nullptr);
                } else {
                  expect(capacity, 2);
                  buffer.cast<Uint8>().asTypedList(capacity).setAll(0, [
                    if (badLabel && index == 1) 0xff else 65 + index,
                    0,
                  ]);
                }
                return 1;
              },
            ),
          ),
        )..initializeBackend();
        addTearDown(service.dispose);
        const params = ModelParams(
          device: ComputeDevice.cpu,
          numberOfThreads: 2,
          numberOfThreadsBatch: 2,
          contextSize: 64,
        );
        final model = service.loadModel(fixture.path, params);
        expect(
          service.getMetadata(model)['llama.decision.type'],
          'nvidia-nemotron-decision',
        );
        final handle = service.createContext(model, params);
        if (badLabel || badSpelling) {
          expect(
            () => service.decisionLogitsInfo(handle),
            throwsA(
              isA<LlamaUnsupportedException>().having(
                (error) => error.message,
                'message',
                allOf(
                  contains('UTF-8'),
                  contains(badLabel ? 'label at index 1' : 'token id 0'),
                ),
              ),
            ),
          );
        } else {
          final info = service.decisionLogitsInfo(handle);
          expect(info.supportsDecisionLabels, isTrue);
          expect(info.decisionLabels, ['A', 'B']);
          expect(info.vocabSize, 6);
          expect(info.maskTokenId, 2);
          expect(info.maxTrainContextTokens, 96);
          expect(info.controlOrUnknownTokenTexts, {
            0: '<unk>',
            1: '<s>',
            2: '</s>',
          });
        }
        expect(labelReads, [(0, 0), (0, 2), (1, 0), (1, 2)]);
      },
    );
  }

  test('both decision-label exports are optional for the mixed ABI', () {
    const exports = [
      'llama_dart_model_decision_label_count',
      'llama_dart_model_decision_label',
    ];
    for (final missing in [null, ...exports, 'both']) {
      final api = LlamaCppMixedBatchApi.tryResolve(
        symbol: (name) {
          if (name == missing ||
              (missing == 'both' && exports.contains(name))) {
            throw ArgumentError('missing');
          }
          return Pointer<NativeType>.fromAddress(1);
        },
      );
      expect(api, isNotNull);
      expect(api!.setLogitsRow, isNotNull);
      expect(api.decisionLabels, missing == null ? isNotNull : isNull);
    }
  });

  test('service rejects a context handle that has not been loaded', () {
    final service = LlamaCppService();
    expect(
      () => service.decisionLogitsInfo(7),
      throwsA(isA<LlamaStateException>()),
    );
  });
}
