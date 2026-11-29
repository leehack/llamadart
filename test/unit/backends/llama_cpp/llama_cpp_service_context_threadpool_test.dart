@TestOn('vm')
library;

import 'dart:ffi';
import 'dart:io';
import 'dart:isolate';

import 'package:ffi/ffi.dart';
import 'package:llamadart/src/backends/backend.dart';
import 'package:llamadart/src/backends/llama_cpp/bindings.dart';
import 'package:llamadart/src/backends/llama_cpp/context_threadpool_api.dart';
import 'package:llamadart/src/backends/llama_cpp/exit_teardown_api.dart';
import 'package:llamadart/src/backends/llama_cpp/llama_cpp_service.dart';
import 'package:llamadart/src/core/llama_logger.dart';
import 'package:llamadart/src/core/models/config/gpu_backend.dart';
import 'package:llamadart/src/core/models/config/log_level.dart';
import 'package:llamadart/src/core/models/inference/generation_params.dart';
import 'package:llamadart/src/core/models/inference/model_params.dart';
import 'package:test/test.dart';

import '../../../support/dart_script_snapshot.dart';
import '../../../support/recording_exit_teardown.dart';
import '../../../support/synthetic_decision_head.dart';
import '../../../support/synthetic_embedding_gguf.dart';

const _params = ModelParams(
  numberOfThreads: 2,
  numberOfThreadsBatch: 3,
  gpuLayers: 0,
  contextSize: 64,
);
const _greedy = GenerationParams(maxTokens: 2, temp: 0, topK: 1, seed: 1);

typedef _Attach = ({
  int context,
  int poll,
  int threads,
  int batchThreads,
  List<String> priorCalls,
});

// Records what each attach sees, and answers with [status] while the real
// runtime is left without pools, so a test can pick any native answer.
final class _FakeThreadpool {
  _FakeThreadpool(this.recorder, {this.status = 1});

  final RecordingExitTeardown recorder;
  final int status;
  final List<_Attach> attached = <_Attach>[];

  ContextThreadpoolApi get api => ContextThreadpoolApi(
    attachThreadpool: (context, poll) {
      attached.add((
        context: context.address,
        poll: poll,
        threads: context == nullptr ? 0 : llama_n_threads(context),
        batchThreads: context == nullptr ? 0 : llama_n_threads_batch(context),
        priorCalls: List<String>.of(recorder.calls),
      ));
      return status;
    },
  );
}

void main() {
  late Directory dir;
  late RecordingExitTeardown recorder;
  late LlamaCppService service;

  LlamaCppService start({
    ContextThreadpoolApi? Function()? threadpool,
    int? availableCores,
  }) {
    service = LlamaCppService(
      isMacosX64: false,
      availableCores: availableCores,
      objectCalls: LlamaCppObjectCalls.tracked(
        recorder.api,
        contextThreadpoolResolver: threadpool ?? () => null,
      ),
    )..initializeBackend();
    addTearDown(service.dispose);
    return service;
  }

  setUp(() {
    dir = Directory.systemTemp.createTempSync('llamadart_threadpool_');
    writeSyntheticLlamaGguf('${dir.path}/model.gguf');
    recorder = RecordingExitTeardown(
      ExitTeardownApi.tryResolve(isWindows: Platform.isWindows)!,
    );
  });

  tearDown(() {
    for (final address in recorder.unfreed) {
      recorder.real.untrack(Pointer.fromAddress(address));
    }
    dir.deleteSync(recursive: true);
  });

  test('attaches once to a context, after it is created and before any '
      'decode, with the thread counts it was created with', () async {
    final fake = _FakeThreadpool(recorder);
    start(threadpool: () => fake.api);
    final model = service.loadModel('${dir.path}/model.gguf', _params);

    final context = service.createContext(model, _params);

    expect(fake.attached, hasLength(1));
    final attach = fake.attached.single;
    expect(recorder.owned.last, attach.context);
    expect(attach.poll, 50);
    expect(attach.threads, 2);
    expect(attach.batchThreads, 3);
    expect(attach.priorCalls, [
      'llama_dart_model_load_from_file',
      'llama_dart_init_from_model',
    ]);

    await _generate(service, context);
    expect(fake.attached, hasLength(1));
  });

  test('attaches to each context of a model separately', () {
    final fake = _FakeThreadpool(recorder);
    start(threadpool: () => fake.api);
    final model = service.loadModel('${dir.path}/model.gguf', _params);

    service.createContext(model, _params);
    service.createContext(model, _params);
    service.createContext(model, _params, reranking: true);

    expect(fake.attached.map((attach) => attach.context).toSet(), hasLength(3));
  });

  test('attaches to a context that takes its thread counts from the host', () {
    final fake = _FakeThreadpool(recorder);
    start(threadpool: () => fake.api, availableCores: 3);
    const defaults = ModelParams(gpuLayers: 0, contextSize: 64);
    final model = service.loadModel('${dir.path}/model.gguf', defaults);

    service.createContext(model, defaults);

    expect(fake.attached.single.threads, 3);
    expect(fake.attached.single.batchThreads, 3);
  });

  test('attaches to a decision encoder context', () {
    final fake = _FakeThreadpool(recorder);
    start(threadpool: () => fake.api);
    writeSyntheticModernBertGguf(
      '${dir.path}/encoder.gguf',
      decisionTokens: true,
    );
    SyntheticDecisionHead(
      d: 16,
      layers: 1,
      seed: 1,
    ).write('${dir.path}/head.safetensors');
    File(
      '${dir.path}/config.json',
    ).writeAsStringSync('{"max_len": 64, "head_layers": 1}');
    final encoder = service.loadModel('${dir.path}/encoder.gguf', _params);

    final head = service.loadDecisionHead(
      encoder,
      '${dir.path}/head.safetensors',
      '${dir.path}/config.json',
    );
    addTearDown(() => service.freeDecisionHead(head.handle));

    expect(fake.attached, hasLength(1));
    expect(fake.attached.single.threads, 2);
    expect(fake.attached.single.batchThreads, 3);
  });

  test('a runtime without the pools loads and generates as before', () async {
    start();
    final model = service.loadModel('${dir.path}/model.gguf', _params);

    final context = service.createContext(model, _params);

    expect(await _generate(service, context), BackendGenerationLimit.maxTokens);
  });

  test('accepts tensor split when loading a model on the CPU', () {
    start();
    final params = _params.copyWith(
      preferredBackend: GpuBackend.cpu,
      splitMode: ModelSplitMode.tensor,
      numberOfThreadsBatch: 2,
    );
    service.loadModel('${dir.path}/model.gguf', params);

    expect(service.getActiveBackendName(), 'CPU');
  });

  test('the real runtime does not select an extra CPU model device', () async {
    final probe = await compileDartScriptWithBundledNativeAssets(
      'test/support/cpu_model_load_probe.dart',
    );
    final result = await Process.run(Platform.resolvedExecutable, [
      probe,
      '${dir.path}/model.gguf',
    ]);

    final nativeLog = result.stderr as String;
    expect(result.exitCode, 0, reason: nativeLog);
    expect(nativeLog, contains('llama_model_loader: loaded meta data'));
    expect(
      nativeLog.split('\n').where((line) => line.contains('using device CPU')),
      isEmpty,
    );
  });

  for (final (name, status) in const [
    ('refuses the pools', -1),
    ('has no pools to give', 0),
    ('answers with a value a later release adds', 9),
  ]) {
    test(
      'a runtime that $name still creates a context that generates',
      () async {
        final fake = _FakeThreadpool(recorder, status: status);
        start(threadpool: () => fake.api);
        final model = service.loadModel('${dir.path}/model.gguf', _params);

        final context = service.createContext(model, _params);

        expect(fake.attached, hasLength(1));
        expect(
          await _generate(service, context),
          BackendGenerationLimit.maxTokens,
        );
      },
    );
  }

  for (final (status, logged) in const [(-1, true), (0, true), (1, false)]) {
    test(
      'status $status ${logged ? 'is' : 'is not'} logged at debug level',
      () {
        final messages = <String>[];
        final logger = LlamaLogger.instance;
        final previous = logger.level;
        logger
          ..setLevel(LlamaLogLevel.debug)
          ..setHandler((record) => messages.add(record.message));
        addTearDown(() {
          logger
            ..setHandler(null)
            ..setLevel(previous);
        });
        final fake = _FakeThreadpool(recorder, status: status);
        start(threadpool: () => fake.api);
        final model = service.loadModel('${dir.path}/model.gguf', _params);
        messages.clear();

        service.createContext(model, _params);

        expect(
          messages.where((message) => message.contains('CPU threadpool')),
          logged ? hasLength(1) : isEmpty,
        );
      },
    );
  }

  test('a real runtime attaches pools to the context it created, and frees '
      'everything once', () async {
    final real = ContextThreadpoolApi.tryResolve(isWindows: Platform.isWindows);
    expect(real, isNotNull, reason: 'the pinned native bundle exports it');
    final statuses = <int>[];
    start(
      threadpool: () => ContextThreadpoolApi(
        attachThreadpool: (context, poll) {
          final status = real!.attachThreadpool(context, poll);
          statuses.add(status);
          return status;
        },
      ),
    );
    final model = service.loadModel('${dir.path}/model.gguf', _params);

    final context = service.createContext(model, _params);

    expect(statuses, [1]);
    expect(await _generate(service, context), BackendGenerationLimit.maxTokens);

    service.freeContext(context);
    service.freeModel(model);
    service.dispose();

    expect(recorder.freed, recorder.owned.reversed);
    expect(recorder.unfreed, isEmpty);
  });

  test('a failed context creation attaches nothing', () {
    final fake = _FakeThreadpool(recorder);
    start(threadpool: () => fake.api);
    final model = service.loadModel('${dir.path}/model.gguf', _params);
    recorder.fail = (name) => name == 'llama_dart_init_from_model';

    expect(() => service.createContext(model, _params), throwsException);

    expect(fake.attached, isEmpty);
  });

  group('resolve', () {
    test('finds the pools of the bundled runtime', () {
      final calls = LlamaCppObjectCalls.resolve(isWindows: Platform.isWindows);

      expect(calls.contextThreadpool, isNotNull);
    });

    test('a runtime without the exports keeps the per-compute pool', () {
      final calls = LlamaCppObjectCalls.resolve(
        isWindows: Platform.isWindows,
        symbol: (name) => name.contains('threadpool')
            ? throw ArgumentError('Missing $name')
            : ExitTeardownApi.symbolAddress(
                name,
                isWindows: Platform.isWindows,
              ),
      );

      expect(calls.exit, isNotNull);
      expect(calls.contextThreadpool, isNull);
      expect(calls.attachContextThreadpool(nullptr), isNull);
    });

    test('the upstream calls have no tracked context to attach to', () {
      expect(LlamaCppObjectCalls.upstream.contextThreadpool, isNull);
      expect(
        LlamaCppObjectCalls.upstream.attachContextThreadpool(nullptr),
        isNull,
      );
    });
  });

  test('a worker owner attaches to the context it creates', () async {
    final result = await _attachInOwnerIsolate('${dir.path}/model.gguf');

    expect(result, [50, 2, 3]);
  });
}

// A top-level function, so the isolate's closure holds nothing of the test
// but the path: an enclosing service can own libraries that cannot cross an
// isolate boundary on Linux and Windows.
Future<List<int>> _attachInOwnerIsolate(String path) => Isolate.run(() {
  final bootstrap = LlamaCppService.createOwnerBootstrap();
  if (bootstrap == null) return <int>[-2];
  final threads = <int>[];
  final service = LlamaCppService(
    isMacosX64: false,
    objectCalls: LlamaCppObjectCalls.tracked(
      ExitTeardownApi.tryResolve(isWindows: Platform.isWindows)!,
      contextThreadpoolResolver: () => ContextThreadpoolApi(
        attachThreadpool: (context, poll) {
          threads
            ..add(poll)
            ..add(llama_n_threads(context))
            ..add(llama_n_threads_batch(context));
          return 1;
        },
      ),
    ),
  )..initializeBackend();
  service.installWorkerOwner(bootstrap.token.address);
  final model = service.loadModel(path, _params);
  service.createContext(model, _params);
  service.dispose();
  return threads;
});

Future<BackendGenerationLimit?> _generate(
  LlamaCppService service,
  int context,
) async {
  final cancel = calloc<Int8>();
  BackendGenerationLimit? limit;
  try {
    await service
        .generate(
          context,
          'ab',
          _greedy,
          cancel.address,
          onLimit: (reached) => limit = reached,
        )
        .drain<void>();
    return limit;
  } finally {
    calloc.free(cancel);
  }
}
