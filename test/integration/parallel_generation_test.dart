@TestOn('vm')
@Timeout(Duration(minutes: 5))
library;

import 'dart:async';
import 'dart:ffi';

import 'package:ffi/ffi.dart';
import 'package:llamadart/llamadart.dart';
import 'package:llamadart/src/backends/llama_cpp/llama_cpp_backend.dart';
import 'package:test/test.dart';

import '../test_helper.dart';

const _perGenerationContext = 512;
const _prompts = [
  'One day a little girl went to the beach.',
  'A boy named Jack found a shiny blue ball.',
  'The small dog sat under a tree.',
  'Tom and Anna built a tall tower of blocks.',
];

ModelParams _params(int slots) => ModelParams(
  contextSize: _perGenerationContext * slots,
  gpuLayers: 0,
  preferredBackend: GpuBackend.cpu,
  numberOfThreads: 2,
  numberOfThreadsBatch: 2,
  maxParallelGenerations: slots,
);

GenerationParams _greedy({int maxTokens = 48}) => GenerationParams(
  temp: 0,
  maxTokens: maxTokens,
  ignoreEos: true,
  streamBatchTokenThreshold: 1,
  reusePromptPrefix: false,
);

GenerationParams _seeded(int index, {int maxTokens = 48}) => GenerationParams(
  temp: 0.8,
  topK: 40,
  seed: 11 + index,
  maxTokens: maxTokens,
  ignoreEos: true,
  streamBatchTokenThreshold: 1,
  reusePromptPrefix: false,
);

Future<List<int>> _bytes(Stream<List<int>> stream) =>
    stream.fold<List<int>>(<int>[], (all, chunk) => all..addAll(chunk));

final class _Loaded {
  _Loaded(this.backend, this.model, this.context);

  final NativeLlamaBackend backend;
  final int model;
  final int context;

  Stream<List<int>> generate(String prompt, GenerationParams params) =>
      backend.generate(context, prompt, params);

  static Future<_Loaded> load(
    ModelParams params, {
    Allocator? cancelFlagAllocator,
  }) async {
    final backend = cancelFlagAllocator == null
        ? NativeLlamaBackend()
        : NativeLlamaBackend(cancelFlagAllocator: cancelFlagAllocator);
    addTearDown(backend.dispose);
    final file = await TestHelper.getTestModel();
    final model = await backend.modelLoad(file.path, params);
    final context = await backend.contextCreate(model, params);
    return _Loaded(backend, model, context);
  }
}

final class _RecordingAllocator implements Allocator {
  final List<int> allocated = <int>[];
  final List<int> freed = <int>[];

  @override
  Pointer<T> allocate<T extends NativeType>(int byteCount, {int? alignment}) {
    final pointer = malloc.allocate<Uint8>(byteCount, alignment: alignment);
    allocated.add(pointer.address);
    return pointer.cast<T>();
  }

  @override
  void free(Pointer<NativeType> pointer) => freed.add(pointer.address);

  void release() {
    for (final address in allocated) {
      malloc.free(Pointer<Uint8>.fromAddress(address));
    }
  }
}

void main() {
  late _Loaded serial;
  final references = <String, List<int>>{};

  Future<List<int>> reference(
    String name,
    String prompt,
    GenerationParams params,
  ) async => references[name] ??= await _bytes(serial.generate(prompt, params));

  setUpAll(() async {
    serial = await _Loaded.load(_params(1));
  });

  test(
    'context creation rejects an explicit context smaller than the slots',
    () async {
      await expectLater(
        serial.backend.contextCreate(
          serial.model,
          _params(3).copyWith(contextSize: 2),
        ),
        throwsA(
          isA<LlamaArgumentException>().having(
            (error) => error.message,
            'message',
            allOf(
              contains('contextSize'),
              contains('maxParallelGenerations=3'),
              contains('got 2'),
            ),
          ),
        ),
      );
    },
  );

  for (final slots in [2, 3]) {
    group('maxParallelGenerations: $slots', () {
      late _Loaded parallel;

      setUp(() async {
        parallel = await _Loaded.load(_params(slots));
      });

      test('splits the context size across the slots', () async {
        expect(
          await parallel.backend.getContextSize(parallel.context),
          _perGenerationContext,
        );
      });

      for (final seeded in [false, true]) {
        test('$slots concurrent ${seeded ? 'seeded' : 'greedy'} streams equal '
            'the serial output', () async {
          GenerationParams params(int i) => seeded ? _seeded(i) : _greedy();
          final expected = [
            for (var i = 0; i < slots; i++)
              await reference(
                '${seeded ? 's' : 'g'}$i',
                _prompts[i],
                params(i),
              ),
          ];
          final actual = await Future.wait([
            for (var i = 0; i < slots; i++)
              _bytes(parallel.generate(_prompts[i], params(i))),
          ]);
          expect(actual, expected);
          for (final bytes in actual) {
            expect(bytes, isNotEmpty);
          }
        });
      }

      test('the request beyond the limit fails at once and the running '
          'ones still equal the serial output', () async {
        final running = [
          for (var i = 0; i < slots; i++)
            _bytes(parallel.generate(_prompts[i], _greedy())),
        ];
        await expectLater(
          _bytes(parallel.generate(_prompts[slots], _greedy())),
          throwsA(
            isA<LlamaStateException>().having(
              (error) => error.message,
              'message',
              contains('maxParallelGenerations=$slots'),
            ),
          ),
        );
        final expected = [
          for (var i = 0; i < slots; i++)
            await reference('g$i', _prompts[i], _greedy()),
        ];
        expect(await Future.wait(running), expected);
      });

      test('cancelling one subscription leaves the others equal to the '
          'serial output and frees its slot', () async {
        final params = _greedy(maxTokens: 160);
        final expected = [
          for (var i = 0; i < slots; i++)
            await reference('long$i', _prompts[i], params),
        ];
        final first = Completer<void>();
        final cancelled = parallel.generate(_prompts[0], params).listen((_) {
          if (!first.isCompleted) first.complete();
        });
        final others = [
          for (var i = 1; i < slots; i++)
            _bytes(parallel.generate(_prompts[i], params)),
        ];
        await first.future;
        await cancelled.cancel();

        final replacement = _bytes(parallel.generate(_prompts[0], params));
        expect(await Future.wait(others), expected.sublist(1));
        expect(await replacement, expected[0]);
      });

      test('normal completion frees a slot while the other streams are '
          'still running', () async {
        final shortParams = _greedy(maxTokens: 16);
        final longParams = _greedy(maxTokens: 160);
        final replacementParams = _seeded(slots);
        final expected = [
          await reference('short0', _prompts[0], shortParams),
          for (var i = 1; i < slots; i++)
            await reference('long$i', _prompts[i], longParams),
          await reference('s$slots', _prompts[slots], replacementParams),
        ];

        var completedOthers = 0;
        final short = _bytes(parallel.generate(_prompts[0], shortParams));
        final others = [
          for (var i = 1; i < slots; i++)
            _bytes(parallel.generate(_prompts[i], longParams)).whenComplete(() {
              completedOthers++;
            }),
        ];
        final shortBytes = await short;
        expect(completedOthers, 0);
        final replacement = _bytes(
          parallel.generate(_prompts[slots], replacementParams),
        );

        expect([
          shortBytes,
          ...await Future.wait([...others, replacement]),
        ], expected);
      });

      test('cancelGeneration ends every running stream', () async {
        final params = _greedy(maxTokens: 400);
        final running = [
          for (var i = 0; i < slots; i++)
            _bytes(parallel.generate(_prompts[i], params)),
        ];
        await Future<void>.delayed(const Duration(milliseconds: 200));
        parallel.backend.cancelGeneration();
        final lengths = (await Future.wait(running)).map((b) => b.length);
        for (final length in lengths) {
          expect(length, lessThan(2000));
        }
        final expected = await reference('g0', _prompts[0], _greedy());
        expect(
          await _bytes(parallel.generate(_prompts[0], _greedy())),
          expected,
        );
      });

      test(
        'dispose with every slot running frees each cancel flag once',
        () async {
          final allocator = _RecordingAllocator();
          addTearDown(allocator.release);
          final loaded = await _Loaded.load(
            _params(slots),
            cancelFlagAllocator: allocator,
          );
          final params = _greedy(maxTokens: 1000);
          final started = [
            for (var i = 0; i < slots; i++)
              () {
                final first = Completer<void>();
                final done = _bytes(
                  loaded.generate(_prompts[i], params).map((chunk) {
                    if (!first.isCompleted) first.complete();
                    return chunk;
                  }),
                );
                return (first: first.future, done: done);
              }(),
          ];
          await Future.wait([for (final s in started) s.first]);
          expect(allocator.allocated, hasLength(slots));

          await loaded.backend.dispose();
          await Future.wait([for (final s in started) s.done]);

          expect(allocator.freed, unorderedEquals(allocator.allocated));
        },
      );
    });
  }

  group('engine', () {
    test(
      'two chat sessions generate concurrently with per-request usage',
      () async {
        final engine = LlamaEngine(NativeLlamaBackend());
        addTearDown(engine.dispose);
        final file = await TestHelper.getTestModel();
        await engine.loadModel(file.path, modelParams: _params(2));

        expect((await engine.capabilities).supportsParallelGeneration, isTrue);
        expect(await engine.getContextSize(), _perGenerationContext);

        final params = GenerationParams(
          temp: 0,
          maxTokens: 24,
          ignoreEos: true,
          reusePromptPrefix: false,
        );
        final sessions = [ChatSession(engine), ChatSession(engine)];
        final replies = await Future.wait([
          for (var i = 0; i < sessions.length; i++)
            sessions[i].send(_prompts[i], params: params),
        ]);

        for (final reply in replies) {
          expect(reply.finishReason, LlamaFinishReason.length);
          expect(reply.usage!.completionTokens, 24);
          expect(reply.usage!.promptTokens, greaterThan(0));
        }
        expect(
          replies[0].usage!.promptTokens,
          isNot(replies[1].usage!.promptTokens),
        );
      },
    );

    test('the default keeps one generation per engine', () async {
      final engine = LlamaEngine(NativeLlamaBackend());
      addTearDown(engine.dispose);
      expect((await engine.capabilities).supportsParallelGeneration, isFalse);
      final file = await TestHelper.getTestModel();
      await engine.loadModel(file.path, modelParams: _params(1));
      expect((await engine.capabilities).supportsParallelGeneration, isTrue);
      final running = engine
          .generate('a', params: _greedy(maxTokens: 400))
          .drain<void>();
      await expectLater(
        engine.generate('b', params: _greedy()).drain<void>(),
        throwsA(
          isA<LlamaStateException>().having(
            (error) => error.message,
            'message',
            contains('already in progress'),
          ),
        ),
      );
      engine.cancelGeneration();
      await running;
    });
  });
}
