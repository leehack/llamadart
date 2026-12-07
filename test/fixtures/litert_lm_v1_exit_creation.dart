// Model-free subprocess: returns from main while a LiteRT-LM engine creation is
// still running. The fixture library reports the engines alive at C exit().
import 'dart:ffi';
import 'dart:io';
import 'dart:isolate';

import 'package:llamadart/llamadart.dart';
import 'package:llamadart/src/backends/litert_lm/litert_lm_backend.dart';
import 'package:llamadart/src/backends/litert_lm/litert_lm_runtime.dart';
import 'package:llamadart/src/backends/litert_lm/litert_lm_service.dart';
import 'package:llamadart/src/backends/litert_lm/litert_lm_v1_runtime.dart';
import 'package:llamadart/src/backends/litert_lm/worker.dart';

const _libraryEnv = 'LLAMADART_FIXTURE_LIBRARY';
const _scratchEnv = 'LLAMADART_FIXTURE_SCRATCH';

void require(bool value, String detail) {
  if (!value) throw StateError(detail);
}

Future<void> _runtimeWorker(String libraryPath) async {
  final client = LiteRtLmV1RuntimeClient(DynamicLibrary.open(libraryPath));
  await client.initialize(
    modelPath: '/secret/models/m.litertlm',
    backend: 'cpu',
    numberOfThreads: 2,
    speculativeDecoding: false,
  );
}

void _backendWorker(SendPort port) {
  debugLiteRtLmAbiOverride = Abi.macosArm64;
  final library = DynamicLibrary.open(Platform.environment[_libraryEnv]!);
  runLiteRtLmWorkerForTesting(
    port,
    LiteRtLmService(
      runtimeClientFactory: () => LiteRtLmV1RuntimeClient(library),
      linkParentDirectory: Directory(
        '${Platform.environment[_scratchEnv]}/links',
      )..createSync(),
      readBundleFirstChannel: (_) => null,
      readBundleChatTemplate: (_) => null,
    ),
  );
}

Future<void> main(List<String> args) async {
  final library = DynamicLibrary.open(args[0]), mode = args[1];
  int count(String name) =>
      library.lookupFunction<Int Function(), int Function()>('fixture_$name')();
  void set(String name, int value) =>
      library.lookupFunction<Void Function(Int), void Function(int)>(
        'fixture_$name',
      )(value);
  Future<void> awaitCreation() async {
    final clock = Stopwatch()..start();
    while (count('async_entered') == 0) {
      require(
        clock.elapsed < const Duration(seconds: 5),
        'creation never started',
      );
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
  }

  if (mode == 'runtime-detached') {
    set('async_hold', 1);
    await Isolate.spawn(_runtimeWorker, args[0]);
    await awaitCreation();
    set('release_after', 300);
    return;
  }

  final scratch = args[2];
  final model = File('$scratch/model.data')
    ..writeAsStringSync('LITERTLM model-free fixture');
  final backend = LiteRtLmBackend(
    workerEntryPoint: _backendWorker,
    freeTimeout: const Duration(milliseconds: 50),
  );
  final params = ModelParams(
    contextSize: 64,
    liteRtLmCacheDir: '$scratch/cache',
  );
  final handle = await backend.modelLoad(model.path, params);
  await backend.contextCreate(handle, params);
  if (mode == 'settled-control') {
    require(
      (await backend.tokenize(handle, 'fixture', addSpecial: false)).isNotEmpty,
      'control creation did not settle',
    );
    await backend.dispose();
    return;
  }
  require(mode == 'backend-dispose', 'unknown mode $mode');
  set('async_hold', 1);
  final pending = backend.tokenize(handle, 'fixture', addSpecial: false);
  pending.then<void>((_) {}, onError: (Object _) {});
  await awaitCreation();
  try {
    await backend.dispose();
  } on LlamaStateException catch (error) {
    require(
      error.message.contains('stopped before native cleanup'),
      'unexpected dispose error: ${error.message}',
    );
    set('release_after', 300);
    return;
  }
  throw StateError('dispose settled while the creation was still running');
}
