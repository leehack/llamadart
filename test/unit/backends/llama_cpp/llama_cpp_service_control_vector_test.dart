@TestOn('vm')
library;

import 'dart:async';
import 'dart:ffi';
import 'dart:io';
import 'dart:isolate';
import 'dart:math' as math;

import 'package:ffi/ffi.dart';
import 'package:llamadart/llamadart.dart';
import 'package:llamadart/src/backends/llama_cpp/control_vector_api.dart';
import 'package:llamadart/src/backends/llama_cpp/exit_teardown_api.dart';
import 'package:llamadart/src/backends/llama_cpp/llama_cpp_service.dart';
import 'package:llamadart/src/backends/llama_cpp/native_barrier_api.dart';
import 'package:llamadart/src/backends/llama_cpp/worker.dart';
import 'package:test/test.dart';

import '../../../support/dart_script_snapshot.dart';
import '../../../support/fake_native_barrier.dart';
import '../../../support/synthetic_embedding_gguf.dart';

const _params = ModelParams(
  gpuLayers: 0,
  contextSize: 64,
  numberOfThreads: 2,
  numberOfThreadsBatch: 2,
);
const _prompt = 'abcdefghijkl';
const _candidates = [100, 101, 102, 103, 104, 105, 106, 107];
const _greedy = GenerationParams(
  maxTokens: 64,
  temp: 0,
  topK: 1,
  seed: 1,
  ignoreEos: true,
  streamBatchTokenThreshold: 1,
  reusePromptPrefix: false,
);

typedef _Call = ({
  List<(String, double)> vectors,
  bool nullVectors,
  int count,
  int layerStart,
  int layerEnd,
});

// Answers with [status] without touching the context.
final class _FakeControlVectors {
  _FakeControlVectors(this.barrier);

  final FakeNativeBarrier barrier;
  final calls = <_Call>[];
  int status = 0;
  String? caught;

  ControlVectorApi get api => ControlVectorApi(
    set: (context, vectors, count, layerStart, layerEnd) {
      barrier.clear();
      calls.add((
        vectors: [
          for (var i = 0; i < count; i++)
            (
              (vectors + i).ref.path.cast<Utf8>().toDartString(),
              (vectors + i).ref.strength,
            ),
        ],
        nullVectors: vectors == nullptr,
        count: count,
        layerStart: layerStart,
        layerEnd: layerEnd,
      ));
      if (caught != null) barrier.catchException(caught);
      return status;
    },
  );
}

List<double> _direction(double scale, [int length = 16]) => [
  for (var i = 0; i < length; i++) scale * (i.isOdd ? 1 : -1) * (1 + i % 5),
];

double _difference(List<double> a, List<double> b) =>
    [for (var i = 0; i < a.length; i++) (a[i] - b[i]).abs()].reduce(math.max);

Matcher _sameAs(List<double> expected) => predicate<List<double>>(
  (scores) => _difference(scores, expected) <= 1e-6,
  'within 1e-6 of $expected',
);

Matcher _changedFrom(List<double> expected) => predicate<List<double>>(
  (scores) => _difference(scores, expected) >= 1e-3,
  'at least 1e-3 from $expected',
);

Matcher _argument(String name) => throwsA(
  isA<LlamaArgumentException>().having((error) => error.name, 'name', name),
);

void main() {
  late Directory dir;
  late String modelPath;
  late String a;
  late String a1;
  late String b;

  setUp(() {
    dir = Directory.systemTemp.createTempSync('llamadart_cvec_');
    modelPath = writeSyntheticLlamaGguf(
      '${dir.path}/model.gguf',
      blockCount: 4,
    ).path;
    a = writeSyntheticControlVectorGguf('${dir.path}/a.gguf', {
      1: _direction(0.5),
      2: _direction(3),
    }).path;
    a1 = writeSyntheticControlVectorGguf('${dir.path}/a1.gguf', {
      1: _direction(0.5),
    }).path;
    b = writeSyntheticControlVectorGguf('${dir.path}/b.gguf', {
      1: _direction(0.25),
    }).path;
  });

  tearDown(() => dir.deleteSync(recursive: true));

  LlamaCppService start({LlamaCppObjectCalls? calls}) {
    final service = LlamaCppService(objectCalls: calls)..initializeBackend();
    addTearDown(service.dispose);
    return service;
  }

  group('with a fake native call', () {
    late FakeNativeBarrier barrier;
    late _FakeControlVectors fake;
    late LlamaCppService service;
    late int context;

    void setUpService({bool? isWindows, bool supported = true}) {
      barrier = FakeNativeBarrier(
        real: NativeBarrierApi.tryResolve(isWindows: Platform.isWindows),
      );
      addTearDown(barrier.dispose);
      fake = _FakeControlVectors(barrier);
      service = start(
        calls: LlamaCppObjectCalls.tracked(
          ExitTeardownApi.tryResolve(isWindows: Platform.isWindows)!,
          barrier: barrier.api,
          isWindows: isWindows ?? Platform.isWindows,
          controlVectorResolver: () => supported ? fake.api : null,
        ),
      );
      context = service.createContext(
        service.loadModel(modelPath, _params),
        _params,
      );
    }

    void set(
      List<(String, double)> vectors, {
      int? layerStart,
      int? layerEnd,
    }) => service.setControlVectors(
      context,
      [
        for (final (path, strength) in vectors)
          (path: path, strength: strength),
      ],
      layerStart: layerStart,
      layerEnd: layerEnd,
    );

    test('passes UTF-8 paths, strengths and bounds in order', () {
      setUpService();

      set([('/vectors/기쁨.gguf', 0.5), ('/vectors/b.gguf', -2)]);
      set([('a', 1)], layerStart: 2, layerEnd: 3);
      set([]);

      expect(fake.calls[0].vectors, [
        ('/vectors/기쁨.gguf', 0.5),
        ('/vectors/b.gguf', -2),
      ]);
      expect((fake.calls[0].layerStart, fake.calls[0].layerEnd), (0, 0));
      expect((fake.calls[1].layerStart, fake.calls[1].layerEnd), (2, 3));
      expect((fake.calls[2].count, fake.calls[2].nullVectors), (0, true));
    });

    test('forwards the largest int32 bound unchanged', () {
      setUpService();

      set([('a', 1)], layerStart: 1, layerEnd: 2147483647);
      set([('a', 1)], layerStart: 2147483647, layerEnd: 2147483647);

      expect(
        [for (final call in fake.calls) (call.layerStart, call.layerEnd)],
        [(1, 2147483647), (2147483647, 2147483647)],
      );
    });

    test('refuses arguments the native call cannot take', () {
      setUpService();

      for (final bound in [-1, 0, 2147483648, 4294967297]) {
        expect(
          () => set([('a', 1)], layerStart: bound),
          _argument('layerStart'),
        );
        expect(() => set([('a', 1)], layerEnd: bound), _argument('layerEnd'));
      }
      expect(
        () => set([('a', 1)], layerStart: 3, layerEnd: 2),
        _argument('layerStart'),
      );
      expect(() => set([], layerStart: 1), _argument('layerStart'));
      expect(() => set([], layerEnd: 1), _argument('layerEnd'));
      for (final strength in [double.nan, double.infinity]) {
        expect(() => set([('a', strength)]), _argument('vectors'));
      }
      expect(() => set([('', 1)]), _argument('vectors'));
      expect(fake.calls, isEmpty);
    });

    test('rejects float32 strength overflow before calling native code', () {
      setUpService();

      for (final strength in [1e39, -1e39]) {
        expect(() => set([('a', strength)]), _argument('vectors'));
      }
      expect(fake.calls, isEmpty);

      set([('a', 3.4e38)]);
      final (path, strength) = fake.calls.single.vectors.single;
      expect(path, 'a');
      expect(strength, closeTo(3.4e38, 1e31));
    });

    for (final isWindows in [false, true]) {
      test('a rejection leaves the context usable (Windows rule: '
          '$isWindows)', () {
        setUpService(isWindows: isWindows);
        fake
          ..status = -1
          ..caught = 'control vector 1 has n_embd 8';

        expect(
          () => set([('a', 1)]),
          throwsA(
            isA<LlamaModelException>().having(
              (error) => error.message,
              'message',
              'control vector 1 has n_embd 8',
            ),
          ),
        );
        fake
          ..status = 0
          ..caught = null;
        set([('a', 1)]);

        expect(fake.calls, hasLength(2));
      });
    }

    for (final caught in ['apply failed', null]) {
      test('an unusable context is refused afterwards '
          '(${caught == null ? 'without' : 'with'} a message)', () async {
        setUpService();
        fake
          ..status = -2
          ..caught = caught;

        expect(() => set([('a', 1)]), throwsA(isA<LlamaContextException>()));
        fake
          ..status = 0
          ..caught = null;
        expect(() => set([('a', 1)]), throwsA(isA<LlamaStateException>()));
        final cancel = calloc<Int8>();
        addTearDown(() => calloc.free(cancel));
        await expectLater(
          service.generate(context, 'ab', _greedy, cancel.address),
          emitsError(isA<LlamaStateException>()),
        );
        expect(fake.calls, hasLength(1));
      });
    }

    test('a runtime without the functions is refused', () {
      setUpService(supported: false);

      expect(
        () => set([('a', 1)]),
        throwsA(
          isA<LlamaUnsupportedException>().having(
            (error) => error.message,
            'message',
            allOf(
              contains('llama_dart_control_vector_api_version'),
              contains('llama_dart_set_control_vectors'),
              contains('v1.1.1-4'),
            ),
          ),
        ),
      );
    });

    test('an unknown context is an error', () {
      setUpService();

      expect(
        () => service.setControlVectors(context + 100, []),
        throwsA(
          isA<LlamaStateException>().having(
            (error) => error.message,
            'message',
            contains('Unknown context handle'),
          ),
        ),
      );
    });

    test('a generating context is refused', () {
      setUpService();
      service.setAsrTestContextGenerating(context, active: true);
      addTearDown(
        () => service.setAsrTestContextGenerating(context, active: false),
      );

      expect(
        () => set([]),
        throwsA(
          isA<LlamaStateException>().having(
            (error) => error.message,
            'message',
            contains('while generation is active'),
          ),
        ),
      );
      expect(fake.calls, isEmpty);
    });
  });

  group('with the bundled runtime', () {
    late LlamaCppService service;
    late int model;
    late int context;
    late List<double> baseline;

    List<double> score(int context, {String prompt = _prompt, bool? reuse}) => [
      for (final candidate
          in service
              .scoreNextToken(
                context,
                prompt,
                candidates: _candidates,
                topK: 0,
                reusePromptPrefix: reuse ?? false,
              )
              .candidates)
        candidate.logprob,
    ];

    void set(
      List<(String, double)> vectors, {
      int? on,
      int? layerStart,
      int? layerEnd,
    }) => service.setControlVectors(
      on ?? context,
      [
        for (final (path, strength) in vectors)
          (path: path, strength: strength),
      ],
      layerStart: layerStart,
      layerEnd: layerEnd,
    );

    List<double> scoresWith(
      List<(String, double)> vectors, {
      int? layerStart,
      int? layerEnd,
    }) {
      set(vectors, layerStart: layerStart, layerEnd: layerEnd);
      return score(context);
    }

    setUp(() {
      service = start();
      model = service.loadModel(modelPath, _params);
      context = service.createContext(model, _params);
      baseline = score(context);
    });

    test('steers the context and removes the steering again', () {
      expect(scoresWith([(a, 1)]), _changedFrom(baseline));
      expect(scoresWith([]), _sameAs(baseline));
    });

    test('each call replaces the whole set', () {
      final fresh = service.createContext(model, _params);
      set([(b, 1)], on: fresh);
      final onlyB = score(fresh);

      set([(a, 1)]);

      expect(scoresWith([(b, 1)]), _sameAs(onlyB));
    });

    test('scales by the strength', () {
      final once = scoresWith([(b, 1)]);

      expect(scoresWith([(b, 2)]), _changedFrom(once));
    });

    test('steers only the requested layers', () {
      final firstLayer = scoresWith([(a1, 1)]);
      final all = scoresWith([(a, 1)]);
      final limited = scoresWith([(a, 1)], layerStart: 1, layerEnd: 1);

      expect(limited, _sameAs(firstLayer));
      expect(limited, _changedFrom(all));
    });

    test('leaves another context of the model unsteered', () {
      final other = service.createContext(model, _params);

      set([(a, 1)]);

      expect(score(other), _sameAs(baseline));
    });

    test('decodes a reused prompt prefix again', () {
      final steered = scoresWith([(a, 1)]);
      set([]);
      score(context, prompt: 'abcdefgh', reuse: true);

      set([(a, 1)]);

      expect(score(context, reuse: true), _sameAs(steered));
    });

    test('a rejected file keeps the earlier set and names no path', () {
      final steered = scoresWith([(a, 1)]);
      final narrow = writeSyntheticControlVectorGguf(
        '${dir.path}/narrow.gguf',
        {1: _direction(0.5, 8)},
      ).path;

      for (final path in ['${dir.path}/missing.gguf', narrow]) {
        expect(
          () => set([(path, 1)]),
          throwsA(
            isA<LlamaModelException>().having(
              (error) => '$error',
              'text',
              isNot(contains(dir.path)),
            ),
          ),
        );
      }
      expect(score(context), _sameAs(steered));
    });

    test('a model with one layer has nothing to steer', () {
      final single = service.createContext(
        service.loadModel(
          writeSyntheticLlamaGguf('${dir.path}/single.gguf').path,
          _params,
        ),
        _params,
      );

      expect(
        () => set([(b, 1)], on: single),
        throwsA(isA<LlamaModelException>()),
      );
    });
  });

  test('the bundled runtime logs no control-vector path', () async {
    String file(String name) => '${dir.path}/b4-secret-marker-$name.gguf';
    final unreadable = writeSyntheticControlVectorGguf(file('unreadable'), {
      1: _direction(0.5),
    }).path;
    if (!Platform.isWindows) {
      Process.runSync('chmod', ['000', unreadable]);
      addTearDown(() => Process.runSync('chmod', ['600', unreadable]));
    }
    Directory(file('dir')).createSync();
    writeSyntheticControlVectorGguf(file('invalid'), {0: _direction(0.5)});
    // Root and Windows can still read the file the others cannot.
    final readable =
        Platform.isWindows ||
        Process.runSync('id', ['-u']).stdout.toString().trim() == '0';
    final probe = await compileDartScriptWithBundledNativeAssets(
      'test/support/control_vector_log_probe.dart',
    );

    final result = await Process.run(Platform.resolvedExecutable, [
      probe,
      modelPath,
      file('missing'),
      if (!readable) unreadable,
      file('dir'),
      file('invalid'),
    ]);

    final log = result.stderr as String;
    expect(result.exitCode, 0, reason: log);
    expect(log, isNot(contains('b4-secret-marker')));
  });

  group('in the worker', () {
    late LlamaCppService service;
    late _Worker worker;
    late int context;
    late List<double> baseline;
    late List<double> steered;
    var nativeCalls = 0;

    setUp(() async {
      final real = ControlVectorApi.tryResolve(isWindows: Platform.isWindows)!;
      service = start(
        calls: LlamaCppObjectCalls.tracked(
          ExitTeardownApi.tryResolve(isWindows: Platform.isWindows)!,
          barrier: NativeBarrierApi.tryResolve(isWindows: Platform.isWindows),
          isWindows: Platform.isWindows,
          controlVectorResolver: () => ControlVectorApi(
            set: (context, vectors, count, layerStart, layerEnd) {
              nativeCalls++;
              return real.set(context, vectors, count, layerStart, layerEnd);
            },
          ),
        ),
      );
      final model = service.loadModel(modelPath, _params);
      context = service.createParallelContext(
        model,
        _params.copyWith(contextSize: 512),
        2,
      );
      List<double> score() => [
        for (final candidate
            in service
                .scoreNextToken(
                  context,
                  _prompt,
                  candidates: _candidates,
                  topK: 0,
                  reusePromptPrefix: false,
                )
                .candidates)
          candidate.logprob,
      ];
      baseline = score();
      service.setControlVectors(context, [(path: a, strength: 1.0)]);
      steered = score();
      service.setControlVectors(context, []);
      nativeCalls = 0;
      worker = await _Worker.start(service);
    });

    Future<Object?> update() => worker.request(
      (port) => ControlVectorsRequest(
        context,
        [(path: a, strength: 1.0)],
        null,
        null,
        port,
      ),
      event: 'updated',
    );

    Future<Object?> free() => worker.request(
      (port) => ContextFreeRequest(context, port),
      event: 'freed',
    );

    Future<(_Reply, _Reply)> startTwo() async {
      final first = worker.generate(context, 'a', _prompt);
      final second = worker.generate(context, 'b', 'lkjihgfedcba');
      await Future.wait([first.firstToken, second.firstToken]);
      return (first, second);
    }

    test('applies after running generations and before later ones', () async {
      final (alone, other) = await startTwo();
      await Future.wait([alone.done, other.done]);
      worker.events.clear();

      final (first, second) = await startTwo();
      final updated = update();
      final third = worker.generate(context, 'c', _prompt);

      expect(await updated, isA<DoneResponse>());
      await Future.wait([first.done, second.done, third.done]);
      expect(
        worker.events,
        containsAllInOrder(['a done', 'updated', 'c token']),
      );
      expect(
        worker.events,
        containsAllInOrder(['b done', 'updated', 'c token']),
      );
      expect(first.bytes, alone.bytes);
      expect(second.bytes, other.bytes);
      final scores = await worker.request(
        (port) => ScoreNextTokenRequest(
          context,
          _prompt,
          _candidates,
          0,
          false,
          port,
        ),
      );
      final after = [
        for (final candidate
            in (scores! as ScoreNextTokenResponse).scores.candidates)
          candidate.logprob,
      ];
      expect(after, _sameAs(steered));
      expect(after, _changedFrom(baseline));
    });

    test('an update queued before a context free completes first', () async {
      await startTwo();

      final updated = update();
      final freed = free();

      expect(await updated, isA<DoneResponse>());
      expect(await freed, isA<DoneResponse>());
      expect(worker.events, containsAllInOrder(['updated', 'freed']));
    });

    test('an update sent after a context free fails', () async {
      final freed = free();
      final updated = update();

      expect(await freed, isA<DoneResponse>());
      expect(
        await updated,
        isA<ErrorResponse>()
            .having((error) => error.kind, 'kind', WorkerErrorKind.state)
            .having(
              (error) => error.message,
              'message',
              contains('Unknown context handle'),
            ),
      );
    });

    test('disposal fails a queued update without applying it', () async {
      final (first, second) = await startTwo();

      final updated = update();
      final disposed = worker.dispose();

      expect(
        await updated,
        isA<ErrorResponse>()
            .having((error) => error.kind, 'kind', WorkerErrorKind.state)
            .having(
              (error) => error.message,
              'message',
              contains('The llama.cpp worker is disposing.'),
            ),
      );
      await disposed;
      await Future.wait([first.terminal, second.terminal]);
      expect(nativeCalls, 0);
    });
  });
}

final class _Reply {
  final bytes = <int>[];
  final _first = Completer<void>();
  final _done = Completer<Object?>();

  Future<void> get firstToken =>
      _first.future.timeout(const Duration(seconds: 30));

  Future<Object?> get terminal =>
      _done.future.timeout(const Duration(seconds: 30));

  Future<void> get done async => expect(await terminal, isA<DoneResponse>());
}

final class _Worker {
  _Worker(this.port);

  final SendPort port;
  final events = <String>[];
  final _inboxes = <ReceivePort>[];
  final _cancels = <Pointer<Int8>>[];
  Future<void>? _disposal;

  static Future<_Worker> start(LlamaCppService service) async {
    final inbox = ReceivePort();
    runLlamaWorkerForTesting(inbox.sendPort, service, exitOnDispose: false);
    final worker = _Worker((await inbox.first) as SendPort);
    addTearDown(() async {
      await worker.dispose();
      for (final inbox in worker._inboxes) {
        inbox.close();
      }
      worker._cancels.forEach(calloc.free);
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
      final response = await inbox.first.timeout(const Duration(seconds: 30));
      if (event != null) events.add(event);
      return response;
    } finally {
      inbox.close();
    }
  }

  _Reply generate(int context, String label, String prompt) {
    final reply = _Reply();
    final cancel = calloc<Int8>();
    final inbox = ReceivePort();
    _cancels.add(cancel);
    _inboxes.add(inbox);
    inbox.listen((message) {
      if (message is TokenResponse) {
        reply.bytes.addAll(message.bytes);
        if (!reply._first.isCompleted) {
          events.add('$label token');
          reply._first.complete();
        }
        return;
      }
      inbox.close();
      events.add('$label done');
      if (!reply._first.isCompleted) reply._first.complete();
      reply._done.complete(message);
    });
    port.send(
      GenerateRequest(context, prompt, _greedy, cancel.address, inbox.sendPort),
    );
    return reply;
  }

  Future<void> dispose() => _disposal ??= () async {
    await request((port) => DisposeRequest(port));
  }();
}
