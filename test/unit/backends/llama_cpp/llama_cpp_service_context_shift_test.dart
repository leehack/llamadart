@TestOn('vm')
library;

import 'dart:async';
import 'dart:ffi';
import 'dart:io';
import 'dart:isolate';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:ffi/ffi.dart';
import 'package:llamadart/backend.dart';
import 'package:llamadart/llamadart.dart';
import 'package:llamadart/src/backends/llama_cpp/bindings.dart';
import 'package:llamadart/src/backends/llama_cpp/exit_teardown_api.dart';
import 'package:llamadart/src/backends/llama_cpp/llama_cpp_service.dart';
import 'package:llamadart/src/backends/llama_cpp/token_batch.dart';
import 'package:llamadart/src/backends/llama_cpp/worker_messages.dart';
import 'package:test/test.dart';

import '../../../support/synthetic_embedding_gguf.dart';
import '../../../test_helper.dart';

const _capacity = 256;
const _modelParams = ModelParams(
  contextSize: _capacity,
  gpuLayers: 0,
  numberOfThreads: 2,
  numberOfThreadsBatch: 2,
);
const _greedy = GenerationParams(
  maxTokens: 700,
  temp: 0,
  penalty: 1,
  ignoreEos: true,
  reusePromptPrefix: false,
  topLogprobs: 0,
);
const _prompt = 'Once upon a time, there was a little girl named Lily.';
final _fullPrompt = [1, for (var i = 0; i < _capacity - 1; i++) 100 + i % 20];
const _referencePrompt = [
  1,
  9038,
  2501,
  263,
  931,
  29892,
  727,
  471,
  263,
  2217,
  7826,
];

typedef _Run = ({
  List<LlamaGeneratedTokenLogprobs> scores,
  BackendGenerationLimit? limit,
});

extension on _Run {
  List<int> get tokens => [for (final score in scores) score.sampled.token];
}

void main() {
  late LlamaCppService service;
  late String path;
  late int model;
  late Map<int, List<int>> positions;
  late bool? canShift;
  late int? capacity;

  setUp(() async {
    path = (await TestHelper.getTestModel()).path;
    positions = {};
    canShift = null;
    capacity = null;
    service = LlamaCppService(
      objectCalls: LlamaCppObjectCalls.untracked(
        contextCanShift: (context) =>
            canShift ?? LlamaCppObjectCalls.upstream.contextCanShift(context),
        contextSequenceCapacity: (context) =>
            capacity ?? llama_n_ctx_seq(context),
        decode: (context, batch) {
          for (var row = 0; row < batch.n_tokens; row++) {
            (positions[batch.seq_id[row][0]] ??= []).add(batch.pos[row]);
          }
          return llama_decode(context, batch);
        },
      ),
    )..initializeBackend();
    addTearDown(service.dispose);
    model = service.loadModel(path, _modelParams);
  });

  Future<_Run> run(
    int context,
    String prompt,
    GenerationParams params, {
    List<int>? ids,
  }) async {
    final cancel = calloc<Int8>();
    try {
      final scores = <LlamaGeneratedTokenLogprobs>[];
      BackendGenerationLimit? limit;
      void onLimit(BackendGenerationLimit value) => limit = value;
      final stream = ids == null
          ? service.generate(
              context,
              prompt,
              params,
              cancel.address,
              onLimit: onLimit,
              onTokenLogprobs: scores.addAll,
            )
          : service.generateFromTokens(
              context,
              ids,
              params,
              cancel.address,
              onLimit: onLimit,
              onTokenLogprobs: scores.addAll,
            );
      await stream.drain<void>();
      return (scores: scores, limit: limit);
    } finally {
      calloc.free(cancel);
    }
  }

  Future<_Run> runParallel(
    int context,
    GenerationParams params, {
    String? prompt,
    List<int>? ids,
    bool Function()? shouldCancel,
    void Function(int cachedPromptTokens)? onCacheUsage,
  }) async {
    final port = ReceivePort();
    final cancel = calloc<Int8>();
    try {
      final request = ids == null
          ? GenerateRequest(
              context,
              prompt!,
              params,
              cancel.address,
              port.sendPort,
            )
          : GenerateRequest.fromTokens(
              context,
              ids,
              params,
              cancel.address,
              port.sendPort,
            );
      final scores = <LlamaGeneratedTokenLogprobs>[];
      BackendGenerationLimit? limit;
      await service
          .generateParallel(
            request,
            onLimit: (value) => limit = value,
            onTokenLogprobs: (entries) {
              scores.addAll(entries);
              if (shouldCancel?.call() ?? false) cancel.value = 1;
            },
            onUsage: (usage) => onCacheUsage?.call(usage.cachedPromptTokens),
          )
          .drain<void>();
      return (scores: scores, limit: limit);
    } finally {
      calloc.free(cancel);
      port.close();
    }
  }

  test(
    'context shift continues beyond the window with the same token prefix',
    () async {
      final context = service.createContext(model, _modelParams);
      final promptTokens = service.tokenize(model, _prompt, true).length;
      final control = await run(context, _prompt, _greedy);
      expect(control.tokens, hasLength(_capacity - promptTokens));
      expect(control.limit, BackendGenerationLimit.contextSize);

      final shifted = await run(
        context,
        _prompt,
        _greedy.copyWith(contextShift: const ContextShift()),
      );
      expect(shifted.tokens, hasLength(700));
      expect(shifted.limit, BackendGenerationLimit.maxTokens);
      expect(shifted.tokens.take(control.tokens.length), control.tokens);
    },
  );

  test('exact token prompt can fill the window before shifting', () async {
    final context = service.createContext(model, _modelParams);
    final params = _greedy.copyWith(maxTokens: 20);
    final full = await run(context, '', params, ids: _fullPrompt);
    expect(full.tokens, isEmpty);
    expect(full.limit, BackendGenerationLimit.contextSize);

    final shifted = await run(
      context,
      '',
      params.copyWith(contextShift: const ContextShift()),
      ids: _fullPrompt,
    );
    expect(shifted.tokens, hasLength(20));
    expect(shifted.limit, BackendGenerationLimit.maxTokens);
  });

  for (final (shift, keep, discard) in const [
    (ContextShift(), 1, 127),
    (ContextShift(keepTokens: -1), 11, 122),
    (ContextShift(keepTokens: 3), 4, 126),
    (ContextShift(discardTokens: 5), 1, 5),
  ]) {
    test(
      'post-shift logits match raw llama.cpp with keep=$keep discard=$discard',
      () async {
        final context = service.createContext(model, _modelParams);
        final shifted = await run(
          context,
          '',
          _greedy.copyWith(maxTokens: 260, contextShift: shift),
          ids: _referencePrompt,
        );
        expect(shifted.tokens, hasLength(260));
        final pending = _capacity - _referencePrompt.length;
        final expected = _referenceLogprob(
          path,
          shifted.tokens,
          pending,
          keep,
          discard,
        );
        expect(
          shifted.scores[pending + 1].sampled.logprob,
          closeTo(expected, 1e-6),
        );
      },
    );
  }

  group('state persistence after context shift', () {
    final reuse = _greedy.copyWith(reusePromptPrefix: true);
    final followup = [..._referencePrompt, 263];
    late Directory states;
    late int context;

    setUp(() {
      states = Directory.systemTemp.createTempSync('b2-shift-state-');
      addTearDown(() => states.deleteSync(recursive: true));
      context = service.createContext(model, _modelParams);
    });

    Future<void> shift() async {
      final shifted = await run(
        context,
        '',
        reuse.copyWith(maxTokens: 300, contextShift: const ContextShift()),
        ids: _referencePrompt,
      );
      expect(shifted.tokens, hasLength(300));
    }

    Future<void> saveUnshifted(String file) async {
      final control = await run(
        context,
        '',
        reuse.copyWith(maxTokens: 100),
        ids: _referencePrompt,
      );
      expect(control.tokens, hasLength(100));
      expect(service.stateSaveFile(context, file, _referencePrompt), isTrue);
    }

    test(
      'refuses prompt tokens and allows saving without token metadata',
      () async {
        await shift();
        final file = '${states.path}/shifted.bin';
        expect(
          () => service.stateSaveFile(context, file, _referencePrompt),
          throwsA(
            isA<LlamaStateException>().having(
              (error) => error.message,
              'message',
              contains('context shift'),
            ),
          ),
        );
        expect(File(file).existsSync(), isFalse);
        expect(service.stateSaveFile(context, file, []), isTrue);

        final restored = service.createContext(model, _modelParams);
        expect(service.stateLoadFile(restored, file, _capacity), isEmpty);
        final resave = '${states.path}/resaved.bin';
        expect(
          () => service.stateSaveFile(restored, resave, _referencePrompt),
          throwsA(isA<LlamaStateException>()),
        );
        expect(File(resave).existsSync(), isFalse);
        final fresh = service.createContext(model, _modelParams);
        final params = reuse.copyWith(maxTokens: 5);
        final actual = await run(restored, '', params, ids: followup);
        final expected = await run(fresh, '', params, ids: followup);
        expect(actual.tokens, expected.tokens);
        expect(
          actual.scores.first.sampled.logprob,
          closeTo(expected.scores.first.sampled.logprob, 1e-6),
        );
      },
    );

    test(
      'byte snapshots refuse token metadata after a context shift',
      () async {
        await shift();
        expect(
          () => service.stateSaveBytes(context, _referencePrompt),
          throwsA(
            isA<LlamaStateException>().having(
              (e) => e.message,
              'message',
              contains('context shift'),
            ),
          ),
        );
        final bytes = service.stateSaveBytes(context, []);
        expect(service.stateLoadBytes(context, bytes, null), isEmpty);
      },
    );

    for (final save in [true, false]) {
      test(
        'byte staging preserves the ${save ? 'result' : 'load error'} when deletion fails',
        () async {
          await saveUnshifted('${states.path}/before.bin');
          final staged = states.createTempSync('private-conversation-');
          final logger = LlamaLogger.instance;
          final level = logger.level;
          final messages = <String>[];
          logger.setLevel(LlamaLogLevel.warn);
          try {
            runZoned(
              () => IOOverrides.runZoned(() {
                if (save) {
                  expect(
                    service.stateSaveBytes(context, _referencePrompt),
                    isNotEmpty,
                  );
                } else {
                  expect(
                    () => service.stateLoadBytes(
                      context,
                      Uint8List.fromList([1]),
                      null,
                    ),
                    throwsA(
                      isA<LlamaStateException>().having(
                        (error) => error.message,
                        'message',
                        allOf(
                          contains('llama_state_load_file'),
                          isNot(contains(staged.path)),
                        ),
                      ),
                    ),
                  );
                }
              }, getSystemTempDirectory: () => _UndeletableStage(staged.path)),
              zoneSpecification: ZoneSpecification(
                print: (_, _, _, message) => messages.add(message),
              ),
            );
          } finally {
            logger.setLevel(level);
          }
          expect(File('${staged.path}/state.bin').lengthSync(), 0);
          expect(
            messages,
            contains(contains('remove temporary state storage')),
          );
          expect(messages.join(), isNot(contains(staged.path)));
        },
      );
    }

    test(
      'allows prompt tokens again after the next full prompt decode',
      () async {
        final file = '${states.path}/unshifted.bin';
        await saveUnshifted(file);
        await shift();
        await saveUnshifted(file);
      },
    );

    test(
      'allows prompt tokens again after loading a valid unshifted state',
      () async {
        final file = '${states.path}/unshifted.bin';
        await saveUnshifted(file);
        await shift();
        final missing = '${states.path}/missing.bin';
        expect(
          () => service.stateLoadFile(context, missing, _capacity),
          throwsA(isA<LlamaStateException>()),
        );
        expect(
          () => service.stateSaveFile(context, missing, _referencePrompt),
          throwsA(isA<LlamaStateException>()),
        );

        expect(
          service.stateLoadFile(context, file, _capacity),
          _referencePrompt,
        );
        expect(
          service.stateSaveFile(
            context,
            '${states.path}/resaved.bin',
            _referencePrompt,
          ),
          isTrue,
        );
        final fresh = service.createContext(model, _modelParams);
        final params = reuse.copyWith(maxTokens: 5);
        final actual = await run(context, '', params, ids: followup);
        final expected = await run(fresh, '', params, ids: followup);
        expect(actual.tokens, expected.tokens);
      },
    );
  });

  test('a shift invalidates the entire prompt prefix cache', () async {
    final context = service.createContext(model, _modelParams);
    final cached = _greedy.copyWith(reusePromptPrefix: true);
    final shifted = await run(
      context,
      _prompt,
      cached.copyWith(maxTokens: 400, contextShift: const ContextShift()),
    );
    expect(shifted.tokens, hasLength(400));

    const followup = '$_prompt She';
    final params = cached.copyWith(maxTokens: 5);
    final reused = await run(context, followup, params);
    final fresh = service.createContext(model, _modelParams);
    expect(reused.tokens, (await run(fresh, followup, params)).tokens);
  });

  test('parallel shifts use the prompt and capacity of each slot', () async {
    final serial = service.createContext(model, _modelParams);
    final params = _greedy.copyWith(contextShift: const ContextShift());
    final expected = await run(serial, _prompt, params);
    positions.clear();
    final parallel = service.createParallelContext(
      model,
      _modelParams.copyWith(contextSize: 512),
      2,
    );
    const short = 'The dog';
    final shortTokens = service.tokenize(model, short, true).length;

    final [first, second] = await Future.wait([
      runParallel(parallel, params, prompt: _prompt),
      runParallel(
        parallel,
        params.copyWith(
          maxTokens: 450,
          contextShift: const ContextShift(keepTokens: -1),
        ),
        prompt: short,
      ),
    ]);
    expect(first.tokens, hasLength(700));
    expect(first.limit, BackendGenerationLimit.maxTokens);
    expect(first.tokens, expected.tokens);
    expect(second.tokens, hasLength(450));
    expect(second.limit, BackendGenerationLimit.maxTokens);
    expect(
      positions[1]![_capacity],
      _capacity - (_capacity - shortTokens) ~/ 2,
    );
  });
  for (final cancelAfterShift in [true, false]) {
    final outcome = cancelAfterShift ? 'cancelled' : 'completed';
    test(
      '$outcome parallel shift never reuses the pre-shift prompt cache',
      () async {
        final parallelParams = _modelParams.copyWith(contextSize: 512);
        final context = service.createParallelContext(model, parallelParams, 2);
        final params = _greedy.copyWith(maxTokens: 2, reusePromptPrefix: true);
        final shifted = await runParallel(
          context,
          params.copyWith(
            maxTokens: cancelAfterShift ? 20 : 2,
            contextShift: const ContextShift(),
          ),
          ids: _fullPrompt,
          shouldCancel: cancelAfterShift
              ? () => positions[0]!.length > _capacity
              : null,
        );
        expect(positions[0]![_capacity], _capacity - 127);
        expect(shifted.scores, hasLength(2));
        expect(
          shifted.limit,
          cancelAfterShift ? isNull : BackendGenerationLimit.maxTokens,
        );

        final followup = [..._fullPrompt.take(180), 200];
        int? cacheUsage;
        final actual = await runParallel(
          context,
          params,
          ids: followup,
          onCacheUsage: (value) => cacheUsage = value,
        );
        final fresh = service.createParallelContext(model, parallelParams, 2);
        final expected = await runParallel(fresh, params, ids: followup);
        expect(
          actual.scores.first.sampled.logprob,
          closeTo(expected.scores.first.sampled.logprob, 1e-6),
        );
        expect(actual.tokens, expected.tokens);
        expect(cacheUsage, 0);
      },
    );
  }

  group('refuses context shift before decoding', () {
    final params = _greedy.copyWith(
      maxTokens: 1,
      contextShift: const ContextShift(),
      clearTopLogprobs: true,
    );

    Future<void> check(
      Stream<List<int>> stream,
      TypeMatcher<LlamaException> error,
      String condition,
    ) async {
      await expectLater(
        stream,
        emitsError(
          error.having(
            (error) => error.message,
            'message',
            allOf(
              contains('GenerationParams.contextShift'),
              contains(condition),
            ),
          ),
        ),
      );
      expect(positions, isEmpty);
    }

    for (final (label, part) in [
      ('image', const LlamaImageContent(path: 'fixture.jpg')),
      ('audio', const LlamaAudioContent(path: 'fixture.wav')),
      ('video', LlamaVideoContent(path: 'fixture.mp4')),
    ]) {
      test(label, () async {
        final context = service.createContext(model, _modelParams);
        final cancel = calloc<Int8>();
        addTearDown(() => calloc.free(cancel));
        await check(
          service.generate(
            context,
            _prompt,
            params,
            cancel.address,
            parts: [part],
          ),
          isA<LlamaUnsupportedException>(),
          label,
        );
      });
    }

    test('infill', () async {
      final context = service.createContext(model, _modelParams);
      final cancel = calloc<Int8>();
      addTearDown(() => calloc.free(cancel));
      await check(
        service.generateInfill(
          context,
          LlamaCppInfillInput(prefix: 'a', suffix: 'b'),
          params,
          cancel.address,
        ),
        isA<LlamaUnsupportedException>(),
        'infill',
      );
    });

    for (final (
          label,
          config,
          error,
          condition,
          canShiftOverride,
          capacityOverride,
        )
        in [
          (
            'speculative decoding',
            params.copyWith(
              speculativeDecodingConfig:
                  const SpeculativeDecodingConfig.ngramSimple(),
            ),
            isA<LlamaUnsupportedException>(),
            'speculative decoding',
            null,
            null,
          ),
          (
            'memory cannot shift',
            params,
            isA<LlamaUnsupportedException>(),
            'cannot shift its context memory',
            false,
            null,
          ),
          (
            'small capacity',
            params,
            isA<LlamaUnsupportedException>(),
            'at least 8 tokens',
            null,
            4,
          ),
          (
            'invalid keepTokens',
            params.copyWith(contextShift: const ContextShift(keepTokens: -2)),
            isA<LlamaArgumentException>().having(
              (error) => error.name,
              'name',
              'contextShift',
            ),
            'keepTokens',
            null,
            null,
          ),
          (
            'invalid discardTokens',
            params.copyWith(contextShift: const ContextShift(discardTokens: 0)),
            isA<LlamaArgumentException>().having(
              (error) => error.name,
              'name',
              'contextShift',
            ),
            'discardTokens',
            null,
            null,
          ),
        ]) {
      test(label, () async {
        final context = service.createContext(model, _modelParams);
        canShift = canShiftOverride;
        capacity = capacityOverride;
        final cancel = calloc<Int8>();
        addTearDown(() => calloc.free(cancel));
        await check(
          service.generate(context, _prompt, config, cancel.address),
          error,
          condition,
        );
      });
    }
  });

  test('the native context probe requires shiftable memory', () {
    final dir = Directory.systemTemp.createTempSync('b2-shift-probe-');
    addTearDown(() => dir.deleteSync(recursive: true));
    final llama = writeSyntheticLlamaGguf('${dir.path}/llama.gguf');
    final modernBert = writeSyntheticModernBertGguf(
      '${dir.path}/modernbert.gguf',
    );
    for (final (fixture, canShift) in [(llama, true), (modernBert, false)]) {
      final pathPtr = fixture.path.toNativeUtf8();
      final model = llama_model_load_from_file(
        pathPtr.cast(),
        llama_model_default_params()..n_gpu_layers = 0,
      );
      malloc.free(pathPtr);
      expect(model, isNot(nullptr));
      addTearDown(() => llama_model_free(model));
      final context = llama_init_from_model(
        model,
        llama_context_default_params()
          ..n_ctx = _capacity
          ..n_threads = 2
          ..n_threads_batch = 2,
      );
      expect(context, isNot(nullptr));
      addTearDown(() => llama_free(context));
      expect(LlamaCppObjectCalls.upstream.contextCanShift(context), canShift);
    }
  });
}

double _referenceLogprob(
  String path,
  List<int> generated,
  int pending,
  int keep,
  int discard,
) {
  final pathPtr = path.toNativeUtf8();
  final model = llama_model_load_from_file(
    pathPtr.cast(),
    llama_model_default_params()..n_gpu_layers = 0,
  );
  malloc.free(pathPtr);
  expect(model, isNot(nullptr));
  addTearDown(() => llama_model_free(model));
  final context = llama_init_from_model(
    model,
    llama_context_default_params()
      ..n_ctx = _capacity
      ..n_threads = 2
      ..n_threads_batch = 2
      ..offload_kqv = false
      ..op_offload = false
      ..flash_attn_typeAsInt =
          llama_flash_attn_type.LLAMA_FLASH_ATTN_TYPE_DISABLED.value,
  );
  expect(context, isNot(nullptr));
  addTearDown(() => llama_free(context));
  final ownedBatch = TokenBatch.allocate(_capacity, 1);
  final batch = ownedBatch.batch;
  addTearDown(ownedBatch.free);

  void decode(List<int> tokens, int position) {
    batch.n_tokens = tokens.length;
    for (final (index, token) in tokens.indexed) {
      batch.token[index] = token;
      batch.pos[index] = position + index;
      batch.n_seq_id[index] = 1;
      batch.seq_id[index][0] = 0;
      batch.logits[index] = index == tokens.length - 1 ? 1 : 0;
    }
    expect(llama_decode(context, batch), 0);
  }

  decode(_referencePrompt, 0);
  for (var i = 0; i < pending; i++) {
    decode([generated[i]], _referencePrompt.length + i);
  }
  final memory = llama_get_memory(context);
  expect(llama_memory_seq_rm(memory, 0, keep, keep + discard), isTrue);
  llama_memory_seq_add(memory, 0, keep + discard, _capacity, -discard);
  decode([generated[pending]], _capacity - discard);

  final vocab = llama_vocab_n_tokens(llama_model_get_vocab(model));
  final logits = llama_get_logits_ith(context, -1).asTypedList(vocab);
  final maximum = logits.reduce(math.max);
  var sum = 0.0;
  for (final logit in logits) {
    sum += math.exp(logit - maximum);
  }
  return logits[generated[pending + 1]] - maximum - math.log(sum);
}

final class _UndeletableStage implements Directory {
  _UndeletableStage(this.path);

  @override
  final String path;

  @override
  Directory createTempSync([String? prefix]) => this;

  @override
  void deleteSync({bool recursive = false}) {
    throw FileSystemException('private cleanup failure', path);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
