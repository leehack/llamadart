@TestOn('vm')
library;

import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';
import 'package:llamadart/backend.dart' show BackendTextToSpeechRequest;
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
    LlamaCppDecisionPoolSpanApi? poolSpans,
    RecordingExitTeardown? recording,
  }) {
    final exit =
        recording ??
        RecordingExitTeardown(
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
              poolSpans: poolSpans,
              setOutput: (_, _) =>
                  fail('Unexpected live embedding mode switch'),
              setOutputRow: (owner, row, enabled) {
                calls.add(('embedding row', owner, row, enabled));
                return true;
              },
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

  const spanSymbols = [
    'llama_dart_batch_ext_set_pool_span',
    'llama_dart_batch_ext_set_pool_span_type',
    'llama_dart_context_n_spans_max',
    'llama_dart_get_pool_span_score',
  ];

  test('pool-span exports are optional as a group', () {
    for (final missing in [null, ...spanSymbols]) {
      final api = LlamaCppMixedBatchApi.tryResolve(
        symbol: (name) {
          if (name == missing) throw ArgumentError('missing');
          return Pointer<NativeType>.fromAddress(1);
        },
      );
      expect(api, isNotNull);
      expect(api!.poolSpans, missing == null ? isNotNull : isNull);
      expect(api.setLogitsRow, isNotNull);
    }
  });

  LlamaCppDecisionPoolSpanApi spans({int status = 0, double score = 0.5}) => (
    setSpan: (owner, row, span) {
      calls.add(('span', owner, row, span));
      return true;
    },
    setType: (owner, id, type) {
      calls.add(('type', owner, id, type));
      return true;
    },
    maxSpans: (_) => 1024,
    readScore: (ctx, id, out) {
      calls.add(('read score', ctx, id));
      if (status == 0) out.value = score;
      return status;
    },
  );

  Float32List runSpans(
    LlamaCppObjectCalls api, {
    bool enabled = true,
    List<int> tokens = const [1, 2, 3],
    List<int> ids = const [1, 2, 3],
    List<int> types = const [1, 4, 4],
    int limit = 3,
  }) => api.decisionBatchPoolSpans(
    context,
    Int32List.fromList(tokens),
    Int32List.fromList(ids),
    Int32List.fromList(types),
    embeddingsEnabled: enabled,
    vocabSize: 4,
    capacity: 3,
    maxSpans: limit,
  );

  test(
    'marks all rows and reads only option scores after the single decode',
    () {
      expect(runSpans(objectCalls(poolSpans: spans())), [0.5, 0.5]);
      expect(calls, [
        ('init', context),
        for (var row = 0; row < 3; row++) ...[
          ('add', batch, 0, row + 1),
          ('position', batch, row, row),
          ('embedding row', batch, row, true),
          ('span', batch, row, row + 1),
        ],
        ('type', batch, 1, 1),
        ('type', batch, 2, 4),
        ('type', batch, 3, 4),
        ('process', context, 1, batch),
        ('read score', context, 2),
        ('read score', context, 3),
        ('free', batch),
      ]);
    },
  );

  test(
    'a Clef context without embeddings enabled is refused before dispatch',
    () {
      expect(
        () => runSpans(objectCalls(poolSpans: spans()), enabled: false),
        throwsA(
          isA<LlamaUnsupportedException>().having(
            (e) => e.message,
            'message',
            contains('embeddings enabled'),
          ),
        ),
      );
      expect(calls, isEmpty);
    },
  );

  test('refuses invalid token and span layouts before batch allocation', () {
    final api = objectCalls(poolSpans: spans());
    for (final (tokens, ids, types, limit) in [
      ([1, 2, 3, 0], [1, 2, 3, 0], [1, 4, 4], 3),
      ([1], [1], [2, 4], 3),
      ([1, 2, 4], [1, 2, 3], [1, 4, 4], 3),
      ([1, 2, 3], [1, 2], [1, 4, 4], 3),
      ([1, 2, 3], [1, 2, 3], [1, 4, 4], 2),
      ([1, 2, 3], [1, 2, 4], [1, 4, 4], 3),
      ([1, 2, 3], [1, 2, 1], [2, 4], 3),
      ([1, 2, 3], [1, 2, 0], [2, 4, 4], 3),
      ([1, 2, 3], [1, 2, 3], [4, 2, 4], 3),
      ([1, 2, 3], [1, 2, 3], [1, 4, 2], 3),
      ([1, 2, 3], [1, 2, 3], [2, 0, 4], 3),
    ]) {
      expect(
        () =>
            runSpans(api, tokens: tokens, ids: ids, types: types, limit: limit),
        throwsA(
          anyOf(isA<LlamaDecisionException>(), isA<LlamaContextException>()),
        ),
        reason: '$tokens $ids $types $limit',
      );
    }
    expect(calls, isEmpty);
  });

  test('failed decode never reads a score and still frees its batch', () {
    result = 2;
    expect(
      () => runSpans(objectCalls(poolSpans: spans())),
      throwsA(isA<LlamaInferenceException>()),
    );
    expect(calls.sublist(calls.length - 2), [
      ('process', context, 1, batch),
      ('free', batch),
    ]);
  });

  for (final (status, score) in [
    (-3, 0.0),
    (-2, 0.0),
    (-1, 0.0),
    (0, double.nan),
    (0, double.infinity),
    (0, double.negativeInfinity),
  ]) {
    test('refuses invalid Clef score status=$status score=$score', () {
      expect(
        () => runSpans(
          objectCalls(
            poolSpans: spans(status: status, score: score),
          ),
        ),
        throwsA(isA<LlamaInferenceException>()),
      );
      expect(calls.sublist(calls.length - 2), [
        ('read score', context, 2),
        ('free', batch),
      ]);
    });
  }

  for (final arch in ['clef', 'llama']) {
    test(
      '$arch allocates its decision context without any warm-up decode',
      () async {
        final directory = Directory.systemTemp.createTempSync();
        addTearDown(() => directory.deleteSync(recursive: true));
        final fixture = writeSyntheticLlamaGguf(
          '${directory.path}/model.gguf',
          stringMetadata: {'clef.decision.type': 'clef'},
        );
        final recording = RecordingExitTeardown(
          ExitTeardownApi.tryResolve(isWindows: Platform.isWindows)!,
        );
        final service = LlamaCppService(
          modelArchitecture: (_) => arch,
          objectCalls: objectCalls(poolSpans: spans(), recording: recording),
        )..initializeBackend();
        addTearDown(service.dispose);
        const params = ModelParams(
          device: ComputeDevice.cpu,
          contextSize: 64,
          batchSize: 64,
          microBatchSize: 64,
          numberOfThreads: 2,
          numberOfThreadsBatch: 2,
        );
        final model = service.loadModel(fixture.path, params);
        final handle = service.createGgufDecisionContext(model, params);
        expect(
          recording.contextOutput.single,
          arch == 'clef'
              ? (true, llama_pooling_type.LLAMA_POOLING_TYPE_NONE.value)
              : (
                  false,
                  llama_pooling_type.LLAMA_POOLING_TYPE_UNSPECIFIED.value,
                ),
        );
        expect(recording.decodedTokens, isEmpty);
        expect(calls, isEmpty);
        if (arch == 'clef') {
          Matcher refuses(String message) => throwsA(
            isA<LlamaUnsupportedException>().having(
              (e) => e.message,
              'diagnostic',
              contains(message),
            ),
          );
          final reserved = refuses('reserved for DecisionEngine scoring');
          expect(() => service.embed(handle, 'two or more tokens'), reserved);
          expect(
            () => service.embedBatch(handle, ['two or more tokens']),
            reserved,
          );
          expect(
            () => service.embedContentBatch(handle, [
              LlamaEmbeddingInput([
                const LlamaTextContent('two or more tokens'),
              ]),
            ]),
            reserved,
          );
          expect(
            () => service.decisionLogits(
              handle,
              Int32List.fromList([1, 2]),
              Int32List.fromList([3]),
            ),
            refuses(
              'Decision logits is unavailable on a Clef decision-only model',
            ),
          );
          await expectLater(
            service.synthesizeTextToSpeech(
              handle,
              0,
              const BackendTextToSpeechRequest(text: 'test'),
              0,
            ),
            refuses('Clef models do not support text-to-speech.'),
          );
          expect(
            service.getRerankingCapabilities(handle).unsupportedReason,
            'Clef models do not support reranking.',
          );
          expect(
            () => service.createContext(model, params, reranking: true),
            throwsA(
              isA<LlamaUnsupportedException>().having(
                (e) => e.message,
                'diagnostic',
                'Clef models do not support reranking.',
              ),
            ),
          );
          expect(
            () => service.createContext(
              model,
              params.copyWith(maxParallelGenerations: 2),
            ),
            refuses('Set maxParallelGenerations: 1 for generation.'),
          );
          expect(recording.contextOutput, hasLength(1));
          expect(recording.decodedTokens, isEmpty);
          expect(calls, isEmpty);
        }
      },
    );
  }

  test('releases the Clef context when setup rejects its native memory', () {
    final directory = Directory.systemTemp.createTempSync();
    addTearDown(() => directory.deleteSync(recursive: true));
    final fixture = writeSyntheticLlamaGguf(
      '${directory.path}/model.gguf',
      stringMetadata: {'clef.decision.type': 'clef'},
    );
    final recording = RecordingExitTeardown(
      ExitTeardownApi.tryResolve(isWindows: Platform.isWindows)!,
    );
    final service = LlamaCppService(
      modelArchitecture: (_) => 'clef',
      objectCalls: objectCalls(poolSpans: spans(), recording: recording),
    )..initializeBackend();
    addTearDown(service.dispose);
    const params = ModelParams(
      device: ComputeDevice.cpu,
      contextSize: 64,
      numberOfThreads: 2,
      numberOfThreadsBatch: 2,
    );
    final model = service.loadModel(fixture.path, params);
    final ownedModel = recording.owned.single;
    hasMemory = true;
    expect(
      () => service.createGgufDecisionContext(model, params),
      throwsA(
        isA<LlamaUnsupportedException>().having(
          (e) => e.message,
          'diagnostic',
          contains('requires a memoryless context'),
        ),
      ),
    );
    expect(recording.owned, hasLength(2));
    expect(recording.freed, [recording.owned.last]);
    expect(recording.unfreed, [ownedModel]);
  });

  test(
    'refuses a Clef-head speculative draft before starting its native session',
    () async {
      final directory = Directory.systemTemp.createTempSync();
      addTearDown(() => directory.deleteSync(recursive: true));
      final target = writeSyntheticLlamaGguf('${directory.path}/target.gguf');
      // A real llama.cpp llama graph lets the mutation check reach the hook
      // without evaluating a native Clef graph.
      final draft = writeSyntheticLlamaGguf(
        '${directory.path}/draft.gguf',
        uint32Metadata: {
          'llama.decision.routing_block_count': 2,
          'llama.decision.block_count': 4,
          'llama.decision.head_count': 16,
        },
      );
      final recording = RecordingExitTeardown(
        ExitTeardownApi.tryResolve(isWindows: Platform.isWindows)!,
      );
      final service = LlamaCppService(
        objectCalls: objectCalls(recording: recording),
      )..initializeBackend();
      addTearDown(service.dispose);
      service.debugOnSpeculativeDraftContextForTesting = (_) {
        fail('Clef draft reached native session creation');
      };
      const params = ModelParams(
        device: ComputeDevice.cpu,
        contextSize: 64,
        batchSize: 8,
        microBatchSize: 8,
        numberOfThreads: 2,
        numberOfThreadsBatch: 2,
      );
      final model = service.loadModel(target.path, params);
      final handle = service.createContext(model, params);
      final cancel = calloc<Int8>();
      addTearDown(() => calloc.free(cancel));
      await expectLater(
        service.generate(
          handle,
          'ab',
          GenerationParams(
            maxTokens: 2,
            temp: 0,
            speculativeDecodingConfig: SpeculativeDecodingConfig.draftSimple(
              // The service takes paths already resolved by LlamaEngine.
              // ignore: deprecated_member_use_from_same_package
              draftModelPath: draft.path,
              draftTokenMax: 4,
            ),
          ),
          cancel.address,
        ),
        emitsInOrder([
          emitsError(
            isA<LlamaUnsupportedException>().having(
              (e) => e.message,
              'diagnostic',
              contains(
                'Speculative draft generation is unavailable on a Clef decision-only model',
              ),
            ),
          ),
          emitsDone,
        ]),
      );
      expect(recording.decodedTokens, isEmpty);
    },
  );

  test('Clef refuses a malformed special-token spelling at load', () {
    final directory = Directory.systemTemp.createTempSync();
    addTearDown(() => directory.deleteSync(recursive: true));
    final fixture = writeSyntheticLlamaGguf(
      '${directory.path}/model.gguf',
      byteFallback: false,
      stringMetadata: {'clef.decision.type': 'clef'},
    );
    final bytes = fixture.readAsBytesSync();
    final at = bytes.indexOf(0x3c);
    expect(bytes.sublist(at, at + 5), '<unk>'.codeUnits);
    bytes.setAll(at, utf8.encode('ab😀').take(5));
    fixture.writeAsBytesSync(bytes);
    final service = LlamaCppService(
      modelArchitecture: (_) => 'clef',
      objectCalls: objectCalls(poolSpans: spans()),
    )..initializeBackend();
    addTearDown(service.dispose);
    const params = ModelParams(
      device: ComputeDevice.cpu,
      contextSize: 64,
      numberOfThreads: 2,
      numberOfThreadsBatch: 2,
    );
    final handle = service.createGgufDecisionContext(
      service.loadModel(fixture.path, params),
      params,
    );
    expect(
      () => service.decisionLogitsInfo(handle),
      throwsA(
        isA<LlamaUnsupportedException>().having(
          (e) => e.message,
          'message',
          allOf(contains('token id 0'), contains('UTF-8')),
        ),
      ),
    );
    expect(calls, isEmpty);
  });

  for (final arch in ['clef', 'clef2', 'clef-omni']) {
    test(
      '$arch refuses a one-token batch or microbatch limit before creating a context',
      () {
        final directory = Directory.systemTemp.createTempSync();
        addTearDown(() => directory.deleteSync(recursive: true));
        final fixture = writeSyntheticLlamaGguf('${directory.path}/model.gguf');
        final recording = RecordingExitTeardown(
          ExitTeardownApi.tryResolve(isWindows: Platform.isWindows)!,
        );
        final service = LlamaCppService(
          modelArchitecture: (_) => arch,
          objectCalls: objectCalls(recording: recording),
        )..initializeBackend();
        addTearDown(service.dispose);
        final model = service.loadModel(
          fixture.path,
          const ModelParams(device: ComputeDevice.cpu),
        );
        for (final (batch, microbatch) in [(1, 1), (16, 1)]) {
          expect(
            () => service.createContext(
              model,
              ModelParams(
                device: ComputeDevice.cpu,
                contextSize: 64,
                batchSize: batch,
                microBatchSize: microbatch,
              ),
            ),
            throwsA(
              isA<LlamaUnsupportedException>().having(
                (e) => e.message,
                'message',
                contains('at least 2 tokens'),
              ),
            ),
          );
        }
        expect(recording.contextConfigs, isEmpty);
        expect(recording.decodedTokens, isEmpty);
      },
    );
  }

  test('service rejects a context handle that has not been loaded', () {
    final service = LlamaCppService();
    expect(
      () => service.decisionLogitsInfo(7),
      throwsA(isA<LlamaStateException>()),
    );
  });
}
