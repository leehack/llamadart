@TestOn('vm')
library;

import 'dart:async';
import 'dart:ffi';
import 'dart:io';
import 'dart:isolate';

import 'package:ffi/ffi.dart';

import 'package:llamadart/backend.dart';
import 'package:llamadart/llamadart.dart';
import 'package:llamadart/src/backends/llama_cpp/bindings.dart';
import 'package:llamadart/src/backends/llama_cpp/exit_teardown_api.dart';
import 'package:llamadart/src/backends/llama_cpp/llama_cpp_service.dart';
import 'package:llamadart/src/backends/llama_cpp/native_barrier_api.dart';
import 'package:llamadart/src/backends/llama_cpp/worker.dart';
import 'package:test/test.dart';

import '../../../support/fake_native_barrier.dart';
import '../../../support/recording_exit_teardown.dart';
import '../../../test_helper.dart';

const _cpu = ModelParams(
  contextSize: 1024,
  gpuLayers: 0,
  preferredBackend: GpuBackend.cpu,
  numberOfThreads: 2,
  numberOfThreadsBatch: 2,
);

void main() {
  test('partitioned KV splitting groups consecutive sequence IDs', () {
    const cases = [
      (
        [1, 0],
        [
          [1],
          [0],
        ],
      ),
      (
        [0, 1],
        [
          [0, 1],
        ],
      ),
      (
        [0, 2, 1],
        [
          [0, 1],
          [2],
        ],
      ),
      (
        [0, 1, 2],
        [
          [0, 1, 2],
        ],
      ),
      (
        [1, 2],
        [
          [1, 2],
        ],
      ),
      (
        [0, 2],
        [
          [0],
          [2],
        ],
      ),
      (
        [3, 2, 0],
        [
          [3],
          [2],
          [0],
        ],
      ),
      (
        [0, 2, 3],
        [
          [0],
          [2, 3],
        ],
      ),
    ];
    for (final (rows, expected) in cases) {
      expect(
        _splitEqualSequential(rows, nUbatch: rows.length),
        expected,
        reason: 'decode rows $rows',
      );
    }
  });

  group('parallel scheduler', _testScheduler);
}

void _testScheduler() {
  late RecordingExitTeardown recorder;
  late FakeNativeBarrier barrier;
  late LlamaCppObjectCalls calls;
  late LlamaCppService service;
  late int model;

  Future<void> setUpService({bool? windowsRule}) async {
    recorder = RecordingExitTeardown(
      ExitTeardownApi.tryResolve(isWindows: Platform.isWindows)!,
      recordTokenRows: true,
    );
    barrier = FakeNativeBarrier(
      real: NativeBarrierApi.tryResolve(isWindows: Platform.isWindows)!,
      hasGpuDeviceLost: true,
    );
    addTearDown(barrier.dispose);
    calls = LlamaCppObjectCalls.tracked(
      recorder.api,
      barrier: barrier.api,
      isWindows: windowsRule ?? Platform.isWindows,
    );
    service = LlamaCppService(objectCalls: calls)..initializeBackend();
    addTearDown(service.dispose);
    model = service.loadModel((await TestHelper.getTestModel()).path, _cpu);
  }

  setUp(setUpService);

  Matcher samplerError() => isA<ErrorResponse>()
      .having((error) => error.kind, 'kind', WorkerErrorKind.inference)
      .having(
        (error) => error.message,
        'message',
        contains('LLAMA_TOKEN_NULL'),
      );

  test('rejects two slots when effective batch size is one', () {
    expect(
      () =>
          service.createParallelContext(model, _cpu.copyWith(batchSize: 1), 2),
      throwsA(
        isA<LlamaArgumentException>().having(
          (error) => error.message,
          'diagnostic',
          contains('maxParallelGenerations=2 requires batchSize >= 2'),
        ),
      ),
    );
    expect(recorder.contextConfigs, isEmpty);
    expect(recorder.decodedTokens, isEmpty);
  });

  test(
    'parallel contexts refuse state persistence and speech before native calls',
    () async {
      final context = service.createParallelContext(model, _cpu, 2);
      Matcher refuses(String capability) => throwsA(
        isA<LlamaUnsupportedException>().having(
          (error) => error.message,
          'condition',
          allOf(contains(capability), contains('maxParallelGenerations=2')),
        ),
      );
      final callsBefore = recorder.calls.length;
      expect(
        () => service.stateSaveFile(context, 'unused', []),
        refuses('State persistence'),
      );
      expect(
        () => service.stateLoadFile(context, 'unused', 1),
        refuses('State persistence'),
      );
      await expectLater(
        service.startAsrStream(1, context, 0, 0, onText: (_, _) {}),
        refuses('Live speech recognition'),
      );
      await expectLater(
        service.synthesizeTextToSpeech(
          context,
          0,
          const BackendTextToSpeechRequest(text: 'test'),
          0,
        ),
        refuses('Text-to-speech'),
      );
      expect(recorder.calls, hasLength(callsBefore));
    },
  );

  test(
    'prefers the idle slot with the longest available prompt prefix',
    () async {
      final context = service.createParallelContext(model, _cpu, 2);
      final worker = await _Worker.start(service);
      final a = worker.generate(context, '', tokenIds: [1, 42, 43]);
      final b = worker.generate(context, '', tokenIds: [1, 70, 71]);
      await Future.wait([a.done, b.done]);

      final next = worker.generate(
        context,
        '',
        tokenIds: [1, 70, 71, 72],
        params: _greedy.copyWith(reusePromptPrefix: true),
      );
      final result = await next.done;
      expect(result.generationUsage!.cachedPromptTokens, 3);
      expect(recorder.decodedSequenceIds.last, [1]);
    },
  );

  test('prefers an empty slot when no prompt prefix matches', () async {
    final context = service.createParallelContext(model, _cpu, 2);
    final worker = await _Worker.start(service);
    final reuse = _greedy.copyWith(reusePromptPrefix: true, maxTokens: 1);
    final warmPrompt = [1, 42, 43];
    await worker
        .generate(context, '', tokenIds: warmPrompt, params: reuse)
        .done;
    expect(recorder.decodedSequenceIds.first.first, 0);

    final unrelatedStart = recorder.decodedSequenceIds.length;
    await worker
        .generate(context, '', tokenIds: [2, 70, 71], params: reuse)
        .done;
    expect(recorder.decodedSequenceIds[unrelatedStart].first, 1);

    final next = worker.generate(
      context,
      '',
      tokenIds: [...warmPrompt, 44],
      params: reuse,
    );
    final result = await next.done;
    expect(result.generationUsage!.cachedPromptTokens, warmPrompt.length);
  });

  test(
    'reads log-probabilities from each sequence alongside its bytes',
    () async {
      final context = service.createParallelContext(model, _cpu, 2);
      final worker = await _Worker.start(service);
      final params = _greedy.copyWith(topLogprobs: 2);
      final a = worker.generate(context, _prompts[0], params: params);
      final b = worker.generate(context, _prompts[1], params: params);
      final done = await Future.wait([a.done, b.done]);

      for (final (index, reply) in [a, b].indexed) {
        expect(
          reply.logprobs.length,
          done[index].generationUsage!.completionTokens,
        );
        expect(
          reply.logprobs.expand((record) => record.sampled.bytes),
          reply.bytes,
        );
        expect(
          reply.logprobs.map((record) => record.top.length),
          everyElement(2),
        );
      }
    },
  );

  test('batches two slots when effective batch size is two', () async {
    final context = service.createParallelContext(
      model,
      _cpu.copyWith(batchSize: 2),
      2,
    );
    expect(service.getContextSize(context), 512);
    final config = recorder.contextConfigs.single;
    expect((config.nBatch, config.nSeqMax, config.kvUnified), (2, 2, false));
    final worker = await _Worker.start(service);
    final a = worker.generate(context, 'One day a little girl');
    final b = worker.generate(context, 'There once lived a fox');
    await Future.wait([a.done, b.done]);
    expect(recorder.decodedSequenceIds, contains(orderedEquals([0, 1])));
  });

  test(
    'isolates prompt chunks and samples indexed logits before decoding again',
    () async {
      final context = service.createParallelContext(
        model,
        _cpu.copyWith(batchSize: 8, microBatchSize: 4),
        2,
      );
      final worker = await _Worker.start(service);
      final a = worker.generate(
        context,
        'One day a little girl went to the beach',
      );
      await a.firstToken;
      final b = worker.generate(
        context,
        'There once lived a furry little fox in a forest',
      );
      await b.firstToken;
      expect(worker.events, isNot(contains('a done')));
      await Future.wait([a.done, b.done]);

      var sample = 0;
      var decode = 0;
      var sawCoBatch = false;
      final compressed = recorder.calls
          .where(
            (call) =>
                call == 'llama_dart_decode' ||
                call == 'llama_dart_sampler_sample',
          )
          .toList();
      for (final (index, call) in compressed.indexed) {
        if (call == 'llama_dart_decode') {
          final slots = recorder.decodedSequenceIds[decode++];
          if (slots.toSet().length > 1) {
            sawCoBatch = true;
            expect(slots, [0, 1]);
            expect(
              compressed.skip(index + 1).take(2),
              everyElement('llama_dart_sampler_sample'),
            );
            expect(recorder.sampledIndices.skip(sample).take(2), [0, 1]);
          } else {
            expect(slots.length, lessThanOrEqualTo(4));
          }
        } else {
          sample++;
        }
      }
      expect(sawCoBatch, isTrue);
    },
  );

  test(
    'embeds between generations and lets tokenization overtake queued writes',
    () async {
      final context = service.createParallelContext(model, _cpu, 2);
      final worker = await _Worker.start(service);
      final a = worker.generate(context, 'Once upon a time');
      final b = worker.generate(context, 'In a forest');
      await a.firstToken;

      final embedding = worker.request(
        (port) => EmbedRequest(context, 'An embedding', true, port),
        event: 'embedding',
      );
      final c = worker.generate(context, 'The next day');
      final tokens = await worker.request(
        (port) => TokenizeRequest(model, 'tokenize during decode', true, port),
        event: 'tokenized',
      );
      expect(tokens, isA<TokenizeResponse>());
      expect(worker.events, isNot(contains('a done')));
      expect(worker.events, isNot(contains('embedding')));

      await Future.wait([a.done, b.done, c.done]);
      expect(await embedding, isA<EmbedResponse>());
      expect(
        worker.events,
        containsAllInOrder(['a done', 'embedding', 'c token']),
      );
      expect(
        worker.events,
        containsAllInOrder(['b done', 'embedding', 'c token']),
      );
    },
  );

  test(
    'disposal completes all active generations and frees local native objects',
    () async {
      final context = service.createParallelContext(model, _cpu, 2);
      final worker = await _Worker.start(service);
      final a = worker.generate(context, 'Once upon a time');
      final b = worker.generate(context, 'In a dark forest');
      await Future.wait([a.firstToken, b.firstToken]);

      final disposed = worker.dispose();
      final done = await Future.wait([a.done, b.done]);
      await disposed;
      expect(
        done.map((response) => response.generationLimit),
        everyElement(isNull),
      );
      expect(worker.events, containsAllInOrder(['a done', 'disposed']));
      expect(worker.events, containsAllInOrder(['b done', 'disposed']));
      expect(recorder.unfreed, isEmpty);
    },
  );

  test(
    'a sampler failure leaves the co-batched and queued requests running',
    () async {
      final context = service.createParallelContext(model, _cpu, 2);
      final serialContext = service.createContext(
        model,
        _cpu.copyWith(maxParallelSequences: 2, kvUnified: false),
      );
      final worker = await _Worker.start(service);
      final serial = <List<int>>[];
      for (final prompt in _prompts.skip(1)) {
        final reply = worker.generate(serialContext, prompt);
        await reply.done;
        serial.add(reply.bytes);
      }

      final a = worker.generate(context, _prompts[0]);
      final b = worker.generate(context, _prompts[1]);
      await Future.wait([a.firstToken, b.firstToken]);
      final embedding = worker.request(
        (port) => EmbedRequest(context, 'An embedding', true, port),
        event: 'embedding',
      );
      final queued = worker.generate(context, _prompts[2]);
      expect(
        await worker.request(
          (port) => TokenizeRequest(model, 'sync', true, port),
        ),
        isA<TokenizeResponse>(),
      );

      var failed = false;
      recorder.fail = (call) {
        if (failed ||
            call != 'llama_dart_sampler_sample' ||
            recorder.decodedSequenceIds.last.length != 2 ||
            recorder.sampledIndices.last != 0) {
          return false;
        }
        failed = true;
        return true;
      };
      final error = await a.terminal;
      expect(failed, isTrue);
      expect(error, samplerError());
      await Future.wait([b.done, queued.done]);
      expect(await embedding, isA<EmbedResponse>());
      expect(
        worker.events,
        containsAllInOrder(['d done', 'embedding', 'e token']),
      );
      expect([b.bytes, queued.bytes], serial);
    },
  );

  test('a completion callback failure only fails its own generation', () async {
    final context = service.createParallelContext(model, _cpu, 2);
    final inbox = ReceivePort();
    final cancel = calloc<Int8>(2);
    addTearDown(() {
      inbox.close();
      calloc.free(cancel);
    });
    final failure = LlamaInferenceException('Completion failed.');
    final a = service.generateParallel(
      GenerateRequest(
        context,
        _prompts[0],
        _greedy.copyWith(maxTokens: 2),
        cancel.address,
        inbox.sendPort,
      ),
      onLimit: (_) {},
      onTokenLogprobs: (_) {},
      onUsage: (_) => throw failure,
    );
    final b = service.generateParallel(
      GenerateRequest(
        context,
        _prompts[1],
        _greedy,
        cancel.address + 1,
        inbox.sendPort,
      ),
      onLimit: (_) {},
      onTokenLogprobs: (_) {},
      onUsage: (usage) => expect(usage.completionTokens, _greedy.maxTokens),
    );
    await Future.wait([
      expectLater(a.toList(), throwsA(same(failure))),
      expectLater(b.toList(), completion(isNotEmpty)),
    ]);
    expect(recorder.decodedSequenceIds, contains(orderedEquals([0, 1])));
  });

  test(
    'a final prompt chunk sampler failure only fails its own generation',
    () async {
      final context = service.createParallelContext(model, _cpu, 2);
      final serialContext = service.createContext(
        model,
        _cpu.copyWith(maxParallelSequences: 2, kvUnified: false),
      );
      final worker = await _Worker.start(service);
      final serial = <List<int>>[];
      for (final prompt in [_prompts[0], _prompts[2]]) {
        final reply = worker.generate(serialContext, prompt);
        await reply.done;
        serial.add(reply.bytes);
      }
      final a = worker.generate(context, _prompts[0]);
      await a.firstToken;
      var failed = false;
      recorder.fail = (call) {
        if (failed || call != 'llama_dart_sampler_sample') return false;
        final rows = recorder.decodedSequenceIds.last;
        if (rows.length < 2 || rows.toSet().length != 1 || rows.first != 1) {
          return false;
        }
        failed = true;
        return true;
      };
      final b = worker.generate(context, _prompts[1]);
      expect(await b.terminal, samplerError());
      expect(failed, isTrue);
      final queued = worker.generate(context, _prompts[2]);
      await Future.wait([a.done, queued.done]);
      expect([a.bytes, queued.bytes], serial);
    },
  );

  test('a failed slot discards its reusable prompt cache', () async {
    final context = service.createParallelContext(model, _cpu, 2);
    final serialContext = service.createContext(model, _cpu);
    final worker = await _Worker.start(service);
    final reuse = _greedy.copyWith(reusePromptPrefix: true);
    final p = [1, for (var i = 1; i < 30; i++) 200 + (i * 37) % 900];
    final q = [2, for (var i = 1; i < 30; i++) 300 + (i * 53) % 700];
    final a = worker.generate(context, '', tokenIds: p, params: reuse);
    final b = worker.generate(context, '', tokenIds: q, params: reuse);
    await Future.wait([a.firstToken, b.firstToken]);
    var failed = false;
    recorder.fail = (call) {
      if (failed ||
          call != 'llama_dart_sampler_sample' ||
          recorder.decodedSequenceIds.last.length != 2 ||
          recorder.sampledIndices.last != 0) {
        return false;
      }
      failed = true;
      return true;
    };
    expect(await a.terminal, samplerError());
    await b.done;
    recorder.fail = null;
    final followUp = [...p, 5, 6, 7];
    final next = worker.generate(
      context,
      '',
      tokenIds: followUp,
      params: reuse,
    );
    final result = await next.done;
    final serial = worker.generate(serialContext, '', tokenIds: followUp);
    await serial.done;
    expect(result.generationUsage!.cachedPromptTokens, 0);
    expect(next.bytes, serial.bytes);
  });

  test(
    'a cancellation callback failure only fails its own generation',
    () async {
      final context = service.createParallelContext(model, _cpu, 2);
      final inbox = ReceivePort();
      final cancel = calloc<Int8>(2);
      addTearDown(() {
        inbox.close();
        calloc.free(cancel);
      });
      final failure = LlamaInferenceException('Usage failed.');
      final a = service.generateParallel(
        GenerateRequest(
          context,
          _prompts[0],
          _greedy,
          cancel.address,
          inbox.sendPort,
        ),
        onLimit: (_) {},
        onTokenLogprobs: (_) {},
        onUsage: (_) => throw failure,
      );
      final b = service.generateParallel(
        GenerateRequest(
          context,
          _prompts[1],
          _greedy,
          cancel.address + 1,
          inbox.sendPort,
        ),
        onLimit: (_) {},
        onTokenLogprobs: (_) {},
        onUsage: (usage) => expect(usage.completionTokens, _greedy.maxTokens),
      );
      final aErrors = <Object>[];
      final aDone = Completer<void>();
      a.listen(
        (_) => cancel[0] = 1,
        onError: aErrors.add,
        onDone: aDone.complete,
      );
      final bBytes = await b.toList();
      await aDone.future.timeout(const Duration(seconds: 10));
      expect(aErrors, [same(failure)]);
      expect(bBytes, isNotEmpty);
    },
  );

  test(
    'a sampler exception making the context free-only fails every slot',
    () async {
      await setUpService(windowsRule: true);
      final context = service.createParallelContext(model, _cpu, 2);
      final worker = await _Worker.start(service);
      final a = worker.generate(context, _prompts[0]);
      final b = worker.generate(context, _prompts[1]);
      await Future.wait([a.firstToken, b.firstToken]);
      final queued = worker.generate(context, _prompts[2]);
      var failedAt = -1;
      recorder.fail = (call) {
        if (failedAt >= 0 ||
            call != 'llama_dart_sampler_sample' ||
            recorder.decodedSequenceIds.last.length != 2 ||
            recorder.sampledIndices.last != 0) {
          return false;
        }
        failedAt = recorder.calls.length;
        barrier.catchException('sampler threw');
        return true;
      };
      final caught = isA<ErrorResponse>().having(
        (e) => e.message,
        'message',
        contains('llama_sampler_sample'),
      );
      expect(await a.terminal, caught);
      expect(await b.terminal, caught);
      expect(await queued.terminal, isA<ErrorResponse>());
      expect(
        recorder.calls.skip(failedAt),
        isNot(contains('llama_dart_synchronize')),
      );
    },
  );

  test(
    'a token conversion exception making the model free-only fails every slot',
    () async {
      await setUpService(windowsRule: true);
      final context = service.createParallelContext(model, _cpu, 2);
      final worker = await _Worker.start(service);
      final a = worker.generate(context, _prompts[0]);
      final b = worker.generate(context, _prompts[1]);
      await Future.wait([a.firstToken, b.firstToken]);
      final callsBefore = recorder.calls.length;
      barrier.throwing.add('llama_dart_token_to_piece');
      final caught = isA<ErrorResponse>().having(
        (e) => e.message,
        'message',
        contains('llama_token_to_piece'),
      );
      expect(await a.terminal, caught);
      expect(await b.terminal, caught);
      expect(
        recorder.calls.skip(callsBefore),
        isNot(contains('llama_dart_synchronize')),
      );
    },
  );

  test(
    'caught decode failure ends all streams and makes the context free-only',
    () async {
      final context = service.createParallelContext(model, _cpu, 2);
      final worker = await _Worker.start(service);
      final a = worker.generate(context, 'Once upon a time');
      final b = worker.generate(context, 'In a forest');
      await Future.wait([a.firstToken, b.firstToken]);
      final embedding = worker.request(
        (port) => EmbedRequest(context, 'An embedding', true, port),
      );
      final queued = worker.generate(context, 'The next day');
      recorder.fail = (call) {
        if (call != 'llama_dart_decode') return false;
        barrier.catchException('co-batch decode failed');
        return true;
      };

      final errors = await Future.wait([a.terminal, b.terminal]);
      expect(
        errors,
        everyElement(
          isA<ErrorResponse>()
              .having((error) => error.kind, 'kind', WorkerErrorKind.inference)
              .having(
                (error) => error.message,
                'message',
                contains('co-batch decode failed'),
              ),
        ),
      );
      final unusable = isA<ErrorResponse>()
          .having((error) => error.kind, 'kind', WorkerErrorKind.state)
          .having((error) => error.message, 'message', contains('unusable'));
      expect(await embedding, unusable);
      expect(await queued.terminal, unusable);
      final callsBefore = recorder.calls.length;
      final next = worker.generate(context, 'Another prompt');
      expect(await next.terminal, unusable);
      expect(recorder.calls.length, callsBefore);

      expect(
        await worker.request((port) => ContextFreeRequest(context, port)),
        isA<DoneResponse>(),
      );
    },
  );

  for (final cancelFirst in [false, true]) {
    test('a co-batched compute failure flushes output for each request '
        '(first cancelled: $cancelFirst)', () async {
      final context = service.createParallelContext(model, _cpu, 2);
      final worker = await _Worker.start(service);
      final buffered = _greedy.copyWith(
        streamBatchTokenThreshold: 1000,
        streamBatchByteThreshold: 1000,
      );
      final a = worker.generate(context, _prompts[0], params: buffered);
      final b = worker.generate(context, _prompts[1], params: buffered);
      var coBatches = 0;
      recorder.decodeStatus = (_, batch) {
        if (batch.n_tokens != 2 ||
            batch.seq_id[0][0] == batch.seq_id[1][0] ||
            ++coBatches != 3) {
          return null;
        }
        if (cancelFirst) a.cancel();
        return -3;
      };

      final [aResult, bResult] = await Future.wait([a.terminal, b.terminal]);
      final computeError = isA<ErrorResponse>()
          .having((e) => e.kind, 'kind', WorkerErrorKind.inference)
          .having((e) => e.message, 'message', contains('status -3'));
      expect(coBatches, 3);
      if (cancelFirst) {
        expect(
          aResult,
          isA<DoneResponse>().having((e) => e.generationLimit, 'limit', isNull),
        );
      } else {
        expect(aResult, computeError);
      }
      expect(bResult, computeError);
      expect(a.tokenChunks, 2);
      expect(b.tokenChunks, 2);

      final prompt = service.tokenize(model, _prompts[0], true);
      final next = worker.generate(
        context,
        '',
        params: _greedy.copyWith(reusePromptPrefix: true),
        tokenIds: [...prompt, prompt.last],
      );
      expect((await next.done).generationUsage?.cachedPromptTokens, 0);
      expect(next.bytes, isNotEmpty);
    });
  }

  for (final deviceLost in [false, true]) {
    test('a failed scheduler decode flushes a stop prefix, usage and logprobs '
        '(device lost: $deviceLost)', () async {
      final context = service.createParallelContext(model, _cpu, 2);
      final inbox = ReceivePort();
      final cancel = calloc<Int8>();
      addTearDown(() {
        inbox.close();
        calloc.free(cancel);
      });
      final events = <String>[];
      final bytes = <int>[];
      var decodes = 0;
      recorder.decodeStatus = (_, _) {
        if (++decodes != 2) return null;
        expect(events, isEmpty);
        if (deviceLost) {
          barrier.catchException(
            'ggml_vulkan: llamadart: device lost while synchronizing',
          );
          return llama_dart_status.LLAMA_DART_STATUS_EXCEPTION.value;
        }
        return -3;
      };
      final stream = service.generateParallel(
        GenerateRequest(
          context,
          _prompts[0],
          _greedy.copyWith(
            grammar: 'root ::= "a" root',
            ignoreEos: false,
            stopSequences: ['ab'],
            topLogprobs: 2,
          ),
          cancel.address,
          inbox.sendPort,
        ),
        onLimit: (_) => fail('a decode failure has no limit'),
        onTokenLogprobs: (logprobs) {
          expect(logprobs.single.sampled.bytes, [97]);
          events.add('logprobs');
        },
        onUsage: (usage) {
          expect(usage.completionTokens, 1);
          expect(usage.promptTokens, greaterThan(1));
          expect(usage.cachedPromptTokens, 0);
          events.add('usage');
        },
      );
      await expectLater(
        stream.forEach((chunk) {
          bytes.addAll(chunk);
          events.add('text');
        }),
        throwsA(
          deviceLost
              ? isA<LlamaGpuDeviceLostException>()
              : isA<LlamaInferenceException>(),
        ),
      );
      expect(bytes, [97]);
      expect(events, ['logprobs', 'usage', 'text']);
    });
  }

  test(
    'an entirely cancelled decode batch skips the Vulkan loss latch',
    () async {
      final context = service.createParallelContext(model, _cpu, 2);
      calls.failures.trackVulkan(
        Pointer.fromAddress(recorder.owned.last),
        offloadsLayers: true,
      );
      final worker = await _Worker.start(service);
      final a = worker.generate(context, _prompts[0]);
      final b = worker.generate(context, _prompts[1]);
      var failed = false;
      recorder.decodeStatus = (_, batch) {
        if (failed ||
            batch.n_tokens != 2 ||
            batch.seq_id[0][0] == batch.seq_id[1][0]) {
          return null;
        }
        failed = true;
        barrier.gpuDeviceLost = true;
        a.cancel();
        b.cancel();
        return -3;
      };
      final done = await Future.wait([a.done, b.done]);
      expect(failed, isTrue);
      expect(
        done.map((result) => result.generationLimit),
        everyElement(isNull),
      );
      final next = worker.generate(context, _prompts[2]);
      await next.done;
      expect(next.bytes, isNotEmpty);
    },
  );

  test(
    'an unusable batch context forwards its caught error to a prefill',
    () async {
      final context = service.createParallelContext(
        model,
        _cpu.copyWith(batchSize: 8, microBatchSize: 4),
        3,
      );
      final worker = await _Worker.start(service);
      final a = worker.generate(context, 'One day');
      final b = worker.generate(context, 'In a forest');
      final c = worker.generate(
        context,
        List.filled(30, _prompts[2]).join(' '),
      );
      var failed = false;
      recorder.decodeStatus = (_, batch) {
        if (failed ||
            batch.n_tokens != 2 ||
            batch.seq_id[0][0] == batch.seq_id[1][0]) {
          return null;
        }
        failed = true;
        barrier.catchException('batch left context unusable');
        return llama_dart_status.LLAMA_DART_STATUS_EXCEPTION.value;
      };
      final errors = await Future.wait([a.terminal, b.terminal, c.terminal]);
      expect(failed, isTrue);
      expect(c.bytes, isEmpty);
      expect(
        errors,
        everyElement(
          isA<ErrorResponse>()
              .having((e) => e.kind, 'kind', WorkerErrorKind.inference)
              .having(
                (e) => e.message,
                'message',
                contains('batch left context unusable'),
              ),
        ),
      );
    },
  );

  test(
    'an exact-fit prompt reports context capacity using its final logits row',
    () async {
      final params = _cpu.copyWith(contextSize: 64);
      final context = service.createParallelContext(model, params, 2);
      final serialContext = service.createContext(model, params);
      final worker = await _Worker.start(service);
      final capacity = service.getContextSize(context);
      final exact = [
        1,
        for (var i = 1; i < capacity; i++) 200 + (i * 37) % 900,
      ];
      final short = exact.take(20).toList();
      final serialExact = worker.generate(serialContext, '', tokenIds: exact);
      final serialLimit = await serialExact.done;
      final serialShort = worker.generate(serialContext, '', tokenIds: short);
      await serialShort.done;

      final a = worker.generate(context, '', tokenIds: exact);
      final b = worker.generate(context, '', tokenIds: short);
      final done = await Future.wait([a.done, b.done]);
      expect(serialLimit.generationLimit, BackendGenerationLimit.contextSize);
      expect(done[0].generationLimit, serialLimit.generationLimit);
      expect(done[0].generationUsage!.completionTokens, 0);
      expect(a.bytes, isEmpty);
      expect(b.bytes, serialShort.bytes);
    },
  );

  test('embedding invalidates the prompt cache of every slot', () async {
    final context = service.createParallelContext(model, _cpu, 2);
    final serialContext = service.createContext(model, _cpu);
    final worker = await _Worker.start(service);
    final reuse = _greedy.copyWith(reusePromptPrefix: true);
    final prompts = [
      [1, for (var i = 1; i < 30; i++) 200 + (i * 37) % 900],
      [1, for (var i = 1; i < 30; i++) 300 + (i * 53) % 700],
    ];
    await Future.wait([
      for (final prompt in prompts)
        worker.generate(context, '', tokenIds: prompt, params: reuse).done,
    ]);
    expect(
      await worker.request((port) => EmbedRequest(context, 'x', true, port)),
      isA<EmbedResponse>(),
    );

    // Probe slot 1 first so the other request cannot reuse its shared BOS.
    final followUps = [
      for (final prompt in prompts.reversed) [...prompt.take(25), 5, 6, 7],
    ];
    final parallel = [
      for (final prompt in followUps)
        worker.generate(context, '', tokenIds: prompt, params: reuse),
    ];
    final done = await Future.wait(parallel.map((reply) => reply.done));
    expect(
      done.map((result) => result.generationUsage!.cachedPromptTokens),
      everyElement(0),
    );
    for (final (index, prompt) in followUps.indexed) {
      final serial = worker.generate(serialContext, '', tokenIds: prompt);
      await serial.done;
      expect(parallel[index].bytes, serial.bytes);
    }
  });

  test(
    'createContext provisions the scheduler from maxParallelGenerations',
    () {
      final inbox = ReceivePort();
      addTearDown(inbox.close);
      bool schedules(int context) => service.canScheduleGeneration(
        GenerateRequest(context, 'x', _greedy, 0, inbox.sendPort),
      );
      final parallel = service.createContext(
        model,
        _cpu.copyWith(maxParallelGenerations: 3),
      );
      final serial = service.createContext(model, _cpu);

      expect(schedules(parallel), isTrue);
      expect(schedules(serial), isFalse);
      // llama.cpp rounds the 1024 / 3 share up to a multiple of 256.
      expect(service.getContextSize(parallel), 512);
      expect(service.getContextSize(serial), _cpu.contextSize);
      expect(service.generationCapabilities(model).parallelGeneration, isTrue);
    },
  );

  test('a speculative request beside scheduled ones runs alone after they '
      'finish and drops every slot cache', () async {
    final context = service.createContext(
      model,
      _cpu.copyWith(maxParallelGenerations: 2),
    );
    final serialContext = service.createContext(model, _cpu);
    final worker = await _Worker.start(service);
    final reuse = _greedy.copyWith(reusePromptPrefix: true, maxTokens: 48);
    final speculative = reuse.copyWith(
      speculativeDecodingConfig: const SpeculativeDecodingConfig.ngramSimple(
        ngramSizeN: 1,
        ngramSizeM: 4,
        ngramMinHits: 1,
      ),
    );
    final prompts = [
      [7, for (var i = 1; i < 30; i++) 200 + (i * 37) % 900],
      [8, for (var i = 1; i < 30; i++) 300 + (i * 53) % 700],
    ];
    // The prompts start with different ids, none of them the BOS that the
    // speculative text prompt re-caches, so a hit can only be a surviving cache.
    final followUps = [
      for (final prompt in prompts.reversed) [...prompt.take(25), 5, 6, 7],
    ];

    Future<List<int?>> cachedPromptTokens() async {
      final replies = [
        for (final prompt in followUps)
          worker.generate(context, '', tokenIds: prompt, params: reuse),
      ];
      final done = await Future.wait(replies.map((reply) => reply.done));
      return [
        for (final result in done) result.generationUsage!.cachedPromptTokens,
      ];
    }

    await Future.wait([
      for (final prompt in prompts)
        worker.generate(context, '', tokenIds: prompt, params: reuse).done,
    ]);
    expect(await cachedPromptTokens(), everyElement(greaterThan(0)));

    final scheduled = [
      for (final prompt in prompts)
        worker.generate(context, '', tokenIds: prompt, params: reuse),
    ];
    await Future.wait(scheduled.map((reply) => reply.firstToken));
    final alone = worker.generate(context, _prompts[2], params: speculative);
    final behind = worker.generate(
      context,
      '',
      tokenIds: [5, 6, 7, 8, 9],
      params: reuse,
    );
    await Future.wait([
      for (final reply in [...scheduled, alone, behind]) reply.done,
    ]);

    int at(String event) => worker.events.indexOf(event);
    expect(at('e done'), lessThan(at('g token')));
    expect(at('f done'), lessThan(at('g token')));
    expect(at('g done'), lessThan(at('h token')));
    final serial = worker.generate(
      serialContext,
      _prompts[2],
      params: speculative,
    );
    await serial.done;
    expect(alone.bytes, serial.bytes);
    expect(await cachedPromptTokens(), everyElement(0));
  });

  test(
    'a sequence stops at its own capacity while its neighbor continues',
    () async {
      final context = service.createParallelContext(
        model,
        _cpu.copyWith(contextSize: 512),
        2,
      );
      final worker = await _Worker.start(service);
      final long = List<int>.filled(254, 42);
      final a = worker.generate(context, 'ignored', tokenIds: long);
      final b = worker.generate(context, 'Once upon a time');
      final done = await Future.wait([a.done, b.done]);
      expect(done[0].generationLimit, BackendGenerationLimit.contextSize);
      expect(done[0].generationUsage!.promptTokens, long.length);
      expect(done[0].generationUsage!.completionTokens, 2);
      expect(done[1].generationLimit, BackendGenerationLimit.maxTokens);
      expect(done[1].generationUsage!.completionTokens, _greedy.maxTokens);
      expect(worker.events, containsAllInOrder(['a done', 'b done']));
    },
  );

  for (final slots in [2, 3]) {
    for (final params in [_greedy, _greedy.copyWith(temp: 0.8, seed: 321)]) {
      test(
        '$slots concurrent outputs match serial with temp=${params.temp}',
        () async {
          final context = service.createParallelContext(model, _cpu, slots);
          final serialContext = service.createContext(
            model,
            _cpu.copyWith(maxParallelSequences: slots, kvUnified: false),
          );
          final worker = await _Worker.start(service);
          final prompts = _prompts.take(slots).toList();
          final serial = <List<int>>[];
          for (final prompt in prompts) {
            final reply = worker.generate(
              serialContext,
              prompt,
              params: params,
            );
            await reply.done;
            serial.add(reply.bytes);
          }
          final concurrent = [
            for (final prompt in prompts)
              worker.generate(context, prompt, params: params),
          ];
          final done = await Future.wait(concurrent.map((reply) => reply.done));
          expect(concurrent.map((reply) => reply.bytes), serial);
          expect(
            done.map((result) => result.generationUsage!.completionTokens),
            everyElement(params.maxTokens),
          );
          expect(
            recorder.decodedSequenceIds,
            contains(orderedEquals(List<int>.generate(slots, (i) => i))),
          );
        },
      );
    }
  }

  test('orders decode rows after the first of two slots finishes', () async {
    final context = service.createParallelContext(model, _cpu, 2);
    final config = recorder.contextConfigs.single;
    expect(config.kvUnified, isFalse);
    final serialContext = service.createContext(
      model,
      _cpu.copyWith(maxParallelSequences: 2, kvUnified: false),
    );
    final worker = await _Worker.start(service);
    final bParams = _greedy.copyWith(maxTokens: 24);
    final cParams = _greedy.copyWith(maxTokens: 16);
    final serialB = worker.generate(
      serialContext,
      _prompts[1],
      params: bParams,
    );
    await serialB.done;
    final serialC = worker.generate(
      serialContext,
      _prompts[2],
      params: cParams,
    );
    await serialC.done;

    final a = worker.generate(
      context,
      _prompts[0],
      params: _greedy.copyWith(maxTokens: 4),
    );
    final b = worker.generate(context, _prompts[1], params: bParams);
    await a.done;
    final afterA = recorder.decodedSequenceIds.length;
    final c = worker.generate(context, _prompts[2], params: cParams);
    await Future.wait([b.done, c.done]);

    final coBatches = recorder.decodedSequenceIds
        .skip(afterA)
        .where((rows) => rows.toSet().length > 1);
    expect(coBatches, isNotEmpty);
    for (final rows in coBatches) {
      expect(rows, [0, 1]);
      expect(_splitEqualSequential(rows, nUbatch: config.nUbatch), [
        [0, 1],
      ]);
    }
    expect([b.bytes, c.bytes], [serialB.bytes, serialC.bytes]);
  });

  test(
    'cancelling one stream and admitting a late replacement preserves survivors',
    () async {
      final context = service.createParallelContext(model, _cpu, 3);
      final config = recorder.contextConfigs.single;
      final worker = await _Worker.start(service);
      final params = _greedy.copyWith(temp: 0.8, seed: 321);
      final serial = <List<int>>[];
      for (final prompt in _prompts) {
        final reply = worker.generate(context, prompt, params: params);
        await reply.done;
        serial.add(reply.bytes);
      }
      final a = worker.generate(context, _prompts[0], params: params);
      final b = worker.generate(context, _prompts[1], params: params);
      final c = worker.generate(context, _prompts[2], params: params);

      await Future.wait([a.firstToken, b.firstToken, c.firstToken]);
      b.cancel();
      final afterLate = recorder.decodedSequenceIds.length;
      final late = worker.generate(context, _prompts[1], params: params);
      final done = await Future.wait([a.done, b.done, c.done, late.done]);
      expect(done[1].generationLimit, isNull);
      expect(
        done[1].generationUsage!.completionTokens,
        lessThan(params.maxTokens),
      );
      final threeWay = recorder.decodedSequenceIds
          .skip(afterLate)
          .where((rows) => rows.toSet().length == 3);
      expect(threeWay, isNotEmpty);
      for (final rows in threeWay) {
        expect(rows, [0, 1, 2]);
        expect(_splitEqualSequential(rows, nUbatch: config.nUbatch), [
          [0, 1, 2],
        ]);
      }
      for (final rows in recorder.decodedSequenceIds.where(
        (rows) => rows.toSet().length > 1,
      )) {
        for (var i = 1; i < rows.length; i++) {
          expect(rows[i - 1], lessThan(rows[i]), reason: 'decode rows $rows');
        }
      }
      expect([a.bytes, late.bytes, c.bytes], serial);
    },
  );

  test('keeps prompt ingestion in admission order across slots', () async {
    final context = service.createParallelContext(
      model,
      _cpu.copyWith(batchSize: 8, microBatchSize: 4),
      2,
    );
    final worker = await _Worker.start(service);
    final reuse = _greedy.copyWith(reusePromptPrefix: true);
    final warmup = reuse.copyWith(maxTokens: 1);
    final p0 = [1, 42, 43, 44];
    final p1 = [1, 70, 71, 72];
    await Future.wait([
      worker.generate(context, '', tokenIds: p0, params: warmup).done,
      worker.generate(context, '', tokenIds: p1, params: warmup).done,
    ]);

    final start = recorder.decodedSequenceIds.length;
    final params = reuse.copyWith(maxTokens: 8);
    final first = worker.generate(
      context,
      '',
      tokenIds: [...p1, 80, 81, 82, 83, 84, 85],
      params: params,
    );
    final second = worker.generate(
      context,
      '',
      tokenIds: [...p0, 90, 91, 92, 93, 94, 95],
      params: params,
    );
    final done = await Future.wait([first.done, second.done]);
    expect(done.map((result) => result.generationUsage!.cachedPromptTokens), [
      p1.length,
      p0.length,
    ]);

    final batches = recorder.decodedSequenceIds.skip(start);
    final promptChunks = batches.where(
      (rows) => rows.length > 1 && rows.toSet().length == 1,
    );
    expect(promptChunks.take(2), [
      [1, 1, 1, 1],
      [1, 1],
    ]);
    final coBatches = batches.where((rows) => rows.toSet().length > 1);
    expect(coBatches, isNotEmpty);
    expect(coBatches, everyElement([0, 1]));
  });
}

// Mirrors llama.cpp's sequential split for one decode row per sequence.
List<List<int>> _splitEqualSequential(
  List<int> seqIds, {
  required int nUbatch,
}) {
  assert(seqIds.length <= nUbatch);
  final unused = seqIds.toList();
  final batches = <List<int>>[];
  while (unused.isNotEmpty) {
    final batch = [unused.removeAt(0)];
    for (var i = 0; i < unused.length;) {
      if (unused[i] == batch.last + 1) {
        batch.add(unused.removeAt(i));
      } else {
        i++;
      }
    }
    batches.add(batch);
  }
  return batches;
}

const _greedy = GenerationParams(
  temp: 0,
  maxTokens: 32,
  ignoreEos: true,
  streamBatchTokenThreshold: 1,
  reusePromptPrefix: false,
);
const _prompts = [
  'One day a little girl went to the beach.',
  'A boy named Jack found a shiny blue ball.',
  'The small dog sat under a tree.',
];

final class _Reply {
  _Reply(this._cancel);

  final Pointer<Int8> _cancel;
  final bytes = <int>[];
  final logprobs = <LlamaGeneratedTokenLogprobs>[];
  int tokenChunks = 0;
  final _first = Completer<void>();
  final _done = Completer<Object?>();
  Future<void> get firstToken =>
      _first.future.timeout(const Duration(seconds: 10));
  Future<Object?> get terminal =>
      _done.future.timeout(const Duration(seconds: 10));
  Future<DoneResponse> get done async {
    final response = await terminal;
    if (response is DoneResponse) return response;
    if (response is ErrorResponse) {
      throw StateError(
        '${response.kind}: ${response.message} (${response.details})',
      );
    }
    throw StateError('Unexpected terminal response: $response');
  }

  void cancel() => _cancel.value = 1;
}

final class _Worker {
  _Worker(this.port);

  final SendPort port;
  final events = <String>[];
  final _requests = <(ReceivePort, Pointer<Int8>)>[];
  var _next = 0;
  Future<void>? _disposal;

  static Future<_Worker> start(LlamaCppService service) async {
    final inbox = ReceivePort();
    runLlamaWorkerForTesting(inbox.sendPort, service, exitOnDispose: false);
    final worker = _Worker((await inbox.first) as SendPort);
    addTearDown(() async {
      await worker.dispose();
      for (final (inbox, cancel) in worker._requests) {
        inbox.close();
        calloc.free(cancel);
      }
    });
    return worker;
  }

  Future<Object?> request(
    WorkerRequest Function(SendPort) build, {
    String? event,
  }) async {
    final inbox = ReceivePort();
    try {
      port.send(build(inbox.sendPort));
      final response = await inbox.first.timeout(const Duration(seconds: 10));
      if (event != null) events.add(event);
      return response;
    } finally {
      inbox.close();
    }
  }

  _Reply generate(
    int context,
    String prompt, {
    GenerationParams params = _greedy,
    List<int>? tokenIds,
  }) {
    final label = String.fromCharCode(97 + _next++);
    final cancel = calloc<Int8>();
    final reply = _Reply(cancel);
    final inbox = ReceivePort();
    _requests.add((inbox, cancel));
    inbox.listen((message) {
      if (message is TokenResponse) {
        reply.tokenChunks++;
        reply.bytes.addAll(message.bytes);
        reply.logprobs.addAll(message.logprobs ?? const []);
        if (!reply._first.isCompleted) {
          events.add('$label token');
          reply._first.complete();
        }
      } else if (message is DoneResponse) {
        inbox.close();
        events.add('$label done');
        reply._done.complete(message);
      } else {
        inbox.close();
        if (!reply._first.isCompleted) reply._first.complete();
        reply._done.complete(message);
      }
    });
    port.send(
      tokenIds == null
          ? GenerateRequest(
              context,
              prompt,
              params,
              cancel.address,
              inbox.sendPort,
            )
          : GenerateRequest.fromTokens(
              context,
              tokenIds,
              params,
              cancel.address,
              inbox.sendPort,
            ),
    );
    return reply;
  }

  Future<void> dispose() =>
      _disposal ??= request(DisposeRequest.new, event: 'disposed').then((_) {});
}
