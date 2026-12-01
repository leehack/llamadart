@TestOn('vm && (mac-os || linux)')
library;

import 'dart:async';
import 'dart:ffi';
import 'dart:io';

import 'package:ffi/ffi.dart';
import 'package:llamadart/backend.dart' as backend;
import 'package:llamadart/llamadart.dart';
import 'package:llamadart/src/backends/litert_lm/litert_lm_cache.dart';
import 'package:llamadart/src/backends/litert_lm/litert_lm_npu_dispatch_resolver.dart';
import 'package:llamadart/src/backends/litert_lm/litert_lm_runtime.dart';
import 'package:llamadart/src/backends/litert_lm/litert_lm_service.dart';
import 'package:llamadart/src/backends/litert_lm/litert_lm_v1_runtime.dart';
import 'package:test/test.dart';

void main() {
  const answer =
      '{"role":"assistant","content":[{"type":"text","text":"answer"}]}';
  final libraries = <String, String>{};
  late DynamicLibrary native;
  late backend.LiteRtLmRuntimeClient client;

  int count(String name) =>
      native.lookupFunction<Int Function(), int Function()>('fixture_$name')();

  void preflight(int compatibility, int engine, {int status = 0}) =>
      native.lookupFunction<
        Void Function(Int32, Int32, Int),
        void Function(int, int, int)
      >('fixture_npu_preflight')(compatibility, engine, status);

  void failStage(int stage) =>
      native.lookupFunction<Void Function(Int), void Function(int)>(
        'fixture_fail',
      )(stage);

  void turnResult(int value) =>
      native.lookupFunction<Void Function(Int32), void Function(int)>(
        'fixture_npu_turn_result',
      )(value);

  void emit({String? text, bool done = false, int reason = 1}) {
    final pointer = text?.toNativeUtf8(allocator: calloc) ?? nullptr;
    try {
      native.lookupFunction<
        Void Function(Pointer<Utf8>, Bool, Int),
        void Function(Pointer<Utf8>, bool, int)
      >('fixture_client_emit')(pointer, done, reason);
    } finally {
      if (pointer != nullptr) calloc.free(pointer);
    }
  }

  backend.LiteRtLmRuntimeClient open(String fixture) {
    final path = libraries[fixture]!;
    native = DynamicLibrary.open(path);
    final client = backend.LiteRtLmRuntimeClient(libraryPath: path);
    addTearDown(() {
      client.dispose();
      expect(count('live'), 0);
    });
    return client;
  }

  Future<void> initialize({String device = 'npu'}) => client.initialize(
    modelPath: '/secret/models/m.litertlm',
    backend: device,
    cacheDir: '/secret/cache',
    dispatchLibDir: device == 'npu' ? '/secret/dispatch' : null,
    speculativeDecoding: false,
  );

  setUpAll(() async {
    final directory = await Directory.systemTemp.createTemp('litert_npu_');
    addTearDown(() => directory.delete(recursive: true));
    for (final (name, source, define) in [
      ('v1', 'npu_placement', null),
      ('skew', 'npu_placement', 'NPU_ABI=2'),
      ('partial', 'npu_placement', 'OMIT_NPU_READ'),
      ('missing', 'client', null),
      ('no_dispatch_setter', 'npu_placement', 'OMIT_DISPATCH_SETTER'),
      ('unversioned', 'npu_placement', 'OMIT_API_VERSION'),
    ]) {
      final path =
          '${directory.path}/$name.${Platform.isMacOS ? 'dylib' : 'so'}';
      final result = await Process.run('cc', [
        '-shared',
        '-fPIC',
        '-pthread',
        if (define != null) '-D$define',
        'test/fixtures/litert_lm/c_api_v1_$source.c',
        '-o',
        path,
      ]);
      expect(result.exitCode, 0, reason: '${result.stderr}');
      libraries[name] = path;
    }
  });

  test('missing, incomplete and skewed ABI keep placement unknown', () async {
    for (final (fixture, reason) in [
      ('missing', 'missing litert_lm_native_npu_abi_version'),
      ('skew', 'reports NPU placement ABI 2'),
      ('partial', 'missing litert_lm_native_npu_turn_read'),
    ]) {
      final path = libraries[fixture]!;
      final native = DynamicLibrary.open(path);
      client = backend.LiteRtLmRuntimeClient(libraryPath: path);
      addTearDown(client.dispose);
      expect(client.npuPlacement, isNull);
      await expectLater(
        initialize(),
        throwsA(
          isA<LlamaUnsupportedException>().having(
            (error) => error.message,
            'message',
            allOf(contains(reason), contains('v0.20.0-1')),
          ),
        ),
      );
      expect(client.npuPlacement!.engine, LiteRtLmNpuEnginePlacement.unknown);
      expect(
        client.npuPlacement!.compatibility,
        LiteRtLmNpuCompatibility.unknown,
      );
      final calls = native.lookupFunction<Int Function(Int), int Function(int)>(
        'fixture_calls',
      );
      expect(calls(3), 0);
      await initialize(device: 'cpu');
      expect(client.npuPlacement, isNull);
      expect(calls(3), 1);
    }
  });

  for (final (fixture, reason) in [
    (
      'no_dispatch_setter',
      'litert_lm_engine_settings_set_litert_dispatch_lib_dir',
    ),
    ('unversioned', 'the runtime uses the legacy C API'),
  ]) {
    test(
      'dispatch probe refuses $fixture despite a complete placement ABI',
      () {
        final library = DynamicLibrary.open(libraries[fixture]!);
        addTearDown(library.close);
        final resolver = LiteRtLmNpuDispatchResolver(
          isAndroid: () => true,
          currentAbi: () => Abi.androidArm64,
          directoryExists: (_) => true,
          listDirectoryFileNames: (_) => ['libLiteRtDispatch_GoogleTensor.so'],
          canReadFile: (_) => true,
        );
        final report = resolver.resolve(
          dispatchLibDir: '/dispatch',
          library: library,
        );
        expect(report.status, LiteRtLmNpuDispatchStatus.runtimeUnsupported);
        expect(report.hasPlacementAbi, isFalse);
        expect(report.unsupportedReason, contains(reason));
      },
    );
  }

  test(
    'the direct v1 client sends its discovered directory to native settings',
    () async {
      final runtime = File(libraries['v1']!);
      final directory = runtime.parent.resolveSymbolicLinksSync();
      final dispatcher = File('$directory/libLiteRtDispatch_GoogleTensor.so')
        ..writeAsStringSync('fixture');
      addTearDown(dispatcher.deleteSync);
      native = DynamicLibrary.open(runtime.resolveSymbolicLinksSync());
      addTearDown(native.close);
      final direct = LiteRtLmV1RuntimeClient(
        native,
        npuDispatchResolver: LiteRtLmNpuDispatchResolver(
          isAndroid: () => true,
          currentAbi: () => Abi.androidArm64,
        ),
      );
      addTearDown(direct.dispose);
      preflight(1, 1);
      await direct.initialize(
        modelPath: '/secret/model.litertlm',
        backend: 'npu',
        speculativeDecoding: false,
      );
      final nativeSetting = native
          .lookupFunction<
            Pointer<Utf8> Function(Int),
            Pointer<Utf8> Function(int)
          >('fixture_text');
      expect(nativeSetting(5).toDartString(), directory);
    },
  );

  test(
    'v1 reuses the service dispatch result and still checks native admission',
    () async {
      const resolvedDirectory = '/resolved/dispatch';
      const overrideDirectory = '/override/dispatch';
      native = DynamicLibrary.open(libraries['v1']!);
      addTearDown(native.close);
      final scans = <String>[];
      final direct = LiteRtLmV1RuntimeClient(
        native,
        npuDispatchResolver: LiteRtLmNpuDispatchResolver(
          isAndroid: () => true,
          currentAbi: () => Abi.androidArm64,
          directoryExists: (_) => true,
          listDirectoryFileNames: (directory) {
            scans.add(directory);
            return ['libLiteRtDispatch_GoogleTensor.so'];
          },
          canReadFile: (_) => true,
        ),
        resolvedNpuDispatch: LiteRtLmNpuDispatchReport(
          status: LiteRtLmNpuDispatchStatus.available,
          dispatchLibDir: resolvedDirectory,
          hasPlacementAbi: true,
        ),
      );
      addTearDown(direct.dispose);
      preflight(1, 1);
      final before = count('npu_preflights');
      final nativeSetting = native
          .lookupFunction<
            Pointer<Utf8> Function(Int),
            Pointer<Utf8> Function(int)
          >('fixture_text');

      for (final directory in [resolvedDirectory, overrideDirectory]) {
        await direct.initialize(
          modelPath: '/secret/model.litertlm',
          backend: 'npu',
          dispatchLibDir: directory,
          speculativeDecoding: false,
        );
        expect(nativeSetting(5).toDartString(), directory);
      }
      expect(scans, [overrideDirectory]);
      expect(count('npu_preflights'), before + 2);
    },
  );

  test('the service hands each fresh dispatch report to selected v1', () async {
    final path = libraries['v1']!;
    native = DynamicLibrary.open(path);
    addTearDown(native.close);
    debugLiteRtLmAbiOverride = Abi.androidArm64;
    addTearDown(() => debugLiteRtLmAbiOverride = null);

    final directory = Directory.systemTemp.createTempSync(
      'litert_npu_service_',
    );
    addTearDown(() => directory.deleteSync(recursive: true));
    final modelFile = File('${directory.path}/model.litertlm')
      ..writeAsStringSync('fake model');
    File(
      '${directory.path}/libLiteRtDispatch_GoogleTensor.so',
    ).writeAsStringSync('fixture');

    final scans = <String>[];
    final service = LiteRtLmService(
      runtimeLibraryPath: path,
      npuDispatchResolver: LiteRtLmNpuDispatchResolver(
        isAndroid: () => true,
        currentAbi: () => Abi.androidArm64,
        inspectLoadedRuntime: ({required bool resolvePath}) => (
          libraryLoaded: true,
          abiError: null,
          dliFname: null,
          procMaps: null,
        ),
        listDirectoryFileNames: (path) {
          scans.add(path);
          return Directory(path)
              .listSync()
              .whereType<File>()
              .map((file) => file.uri.pathSegments.last)
              .toList();
        },
      ),
    );
    addTearDown(() {
      service.dispose();
      expect(count('live'), 0);
    });
    preflight(1, 1);
    final before = count('npu_preflights');
    final nativeSetting = native
        .lookupFunction<
          Pointer<Utf8> Function(Int),
          Pointer<Utf8> Function(int)
        >('fixture_text');
    final params = LiteRtLmModelParams(
      device: ComputeDevice.npu,
      dispatchLibDir: directory.path,
      cacheDir: liteRtLmNoCacheDirectory,
    );
    final model = await service.loadModel(modelFile.path, params);
    for (var creation = 1; creation <= 2; creation++) {
      service.createContext(model, params);
      expect(await service.tokenize(model, 'hi', true), [2, 104, 105]);
      expect(scans, List.filled(creation, directory.path));
      expect(count('npu_preflights'), before + creation);
      expect(nativeSetting(5).toDartString(), directory.path);
    }
  });

  test(
    'the direct v1 client guards overrides before native preflight',
    () async {
      native = DynamicLibrary.open(libraries['v1']!);
      addTearDown(native.close);
      final dir = Directory.systemTemp.createTempSync('litert_dispatch_v1_');
      addTearDown(() => dir.deleteSync(recursive: true));
      final tensor = File('${dir.path}/libLiteRtDispatch_GoogleTensor.so')
        ..writeAsStringSync('fixture');
      final other = File('${dir.path}/libLiteRtDispatch_Qualcomm.so')
        ..writeAsStringSync('fixture');
      final direct = LiteRtLmV1RuntimeClient(
        native,
        npuDispatchResolver: LiteRtLmNpuDispatchResolver(
          isAndroid: () => true,
          currentAbi: () => Abi.androidArm64,
        ),
      );
      addTearDown(direct.dispose);
      final before = count('npu_preflights');
      Future<void> initialize(String directory) => direct.initialize(
        modelPath: '/secret/model.litertlm',
        backend: 'npu',
        dispatchLibDir: directory,
        speculativeDecoding: false,
      );

      await expectLater(
        initialize(dir.path),
        throwsA(
          isA<LlamaUnsupportedException>().having(
            (error) => error.message,
            'message',
            allOf(contains('LiteRT#11250'), isNot(contains(dir.path))),
          ),
        ),
      );
      expect(
        direct.npuPlacement?.compatibility,
        LiteRtLmNpuCompatibility.incompatible,
      );
      expect(count('npu_preflights'), before);

      other.deleteSync();
      // A directory with a library-like name is not a vendor dispatcher.
      Directory(other.path).createSync();
      expect(tensor.existsSync(), isTrue);
      preflight(1, 1);
      await initialize(dir.path);
      expect(direct.npuPlacement?.engine, LiteRtLmNpuEnginePlacement.admitted);
      expect(count('npu_preflights'), before + 1);

      direct.createConversation();
      turnResult(1);
      final completion = direct.generate('hi').toList();
      try {
        expect(direct.npuPlacement?.turn, LiteRtLmNpuTurnPlacement.pending);
        await expectLater(
          initialize('${dir.path}/missing'),
          throwsA(isA<LlamaStateException>()),
        );
        expect(direct.npuPlacement?.turn, LiteRtLmNpuTurnPlacement.pending);
        expect(
          direct.npuPlacement?.engine,
          LiteRtLmNpuEnginePlacement.admitted,
        );
      } finally {
        emit(text: answer);
        emit(done: true);
        expect(await completion.timeout(const Duration(seconds: 5)), [
          'answer',
        ]);
      }
      expect(direct.npuPlacement?.turn, LiteRtLmNpuTurnPlacement.participated);
      await expectLater(
        initialize('${dir.path}/missing'),
        throwsA(isA<LlamaUnsupportedException>()),
      );
      expect(direct.npuPlacement?.turn, LiteRtLmNpuTurnPlacement.none);
      expect(count('npu_preflights'), before + 1);
    },
  );

  test(
    'preflight maps evidence and releases fallback and failing owners',
    () async {
      client = open('v1');
      final before = count('npu_preflights');
      for (final (compatibility, engine, status, expected, expectedEngine) in [
        (
          0,
          0,
          0,
          LiteRtLmNpuCompatibility.unavailable,
          LiteRtLmNpuEnginePlacement.unknown,
        ),
        (
          1,
          0,
          0,
          LiteRtLmNpuCompatibility.compatible,
          LiteRtLmNpuEnginePlacement.unknown,
        ),
        (
          1,
          2,
          0,
          LiteRtLmNpuCompatibility.compatible,
          LiteRtLmNpuEnginePlacement.resolvedElsewhere,
        ),
        (
          2,
          0,
          0,
          LiteRtLmNpuCompatibility.unsupportedProtocol,
          LiteRtLmNpuEnginePlacement.unknown,
        ),
        (
          3,
          0,
          0,
          LiteRtLmNpuCompatibility.incompatible,
          LiteRtLmNpuEnginePlacement.unknown,
        ),
        (
          100,
          100,
          0,
          LiteRtLmNpuCompatibility.unknown,
          LiteRtLmNpuEnginePlacement.unknown,
        ),
        (
          1,
          1,
          13,
          LiteRtLmNpuCompatibility.compatible,
          LiteRtLmNpuEnginePlacement.unknown,
        ),
      ]) {
        preflight(compatibility, engine, status: status);
        await expectLater(
          initialize(),
          throwsA(isA<LlamaUnsupportedException>()),
        );
        expect(client.npuPlacement!.compatibility, expected);
        expect(client.npuPlacement!.engine, expectedEngine);
        expect(count('live'), 0);
      }
      expect(count('npu_preflights') - before, 7);
    },
  );

  test('preflight rejects admission without dispatch compatibility', () async {
    client = open('v1');
    for (final (compatibility, expected) in [
      (0, LiteRtLmNpuCompatibility.unavailable),
      (2, LiteRtLmNpuCompatibility.unsupportedProtocol),
      (3, LiteRtLmNpuCompatibility.incompatible),
      (4, LiteRtLmNpuCompatibility.unknown),
    ]) {
      preflight(compatibility, 1);
      await expectLater(
        initialize(),
        throwsA(isA<LlamaUnsupportedException>()),
      );
      expect(client.npuPlacement?.compatibility, expected);
      expect(client.npuPlacement?.engine, LiteRtLmNpuEnginePlacement.admitted);
      expect(count('live'), 0);
    }
  });

  test(
    'an admitted NPU engine requires fresh participation for every send',
    () async {
      client = open('v1');
      preflight(1, 1);
      await initialize();
      expect(client.npuPlacement!.engine, LiteRtLmNpuEnginePlacement.admitted);
      expect(client.npuPlacement!.turn, LiteRtLmNpuTurnPlacement.none);
      expect(count('live'), 1);
      final before = count('npu_observations');
      for (final (wire, expected) in [
        (1, LiteRtLmNpuTurnPlacement.participated),
        (2, LiteRtLmNpuTurnPlacement.cpuFallback),
        (0, LiteRtLmNpuTurnPlacement.none),
        (3, LiteRtLmNpuTurnPlacement.pending),
        (4, LiteRtLmNpuTurnPlacement.aborted),
        (5, LiteRtLmNpuTurnPlacement.released),
        (99, LiteRtLmNpuTurnPlacement.none),
        (1, LiteRtLmNpuTurnPlacement.participated),
      ]) {
        client.createConversation();
        turnResult(wire);
        final chunks = <String>[];
        final completion = client.generate('hi').forEach(chunks.add);
        final eligible = wire == 1
            ? expectLater(completion, completes)
            : expectLater(
                completion,
                throwsA(isA<LlamaUnsupportedException>()),
              );
        expect(client.npuPlacement!.turn, LiteRtLmNpuTurnPlacement.pending);
        expect(count('npu_live_turns'), 1);
        emit(text: answer);
        await Future<void>.delayed(Duration.zero);
        expect(chunks, isEmpty);
        emit(done: true);
        await eligible.timeout(const Duration(seconds: 5));
        expect(chunks, wire == 1 ? ['answer'] : isEmpty);
        expect(client.npuPlacement!.turn, expected);
        expect(count('npu_live_turns'), 0);
      }
      expect(count('npu_observations') - before, 8);
    },
  );

  test(
    'cancellation releases the turn and discards unconfirmed output',
    () async {
      client = open('v1');
      preflight(1, 1);
      await initialize();
      client.createConversation();
      turnResult(4);
      final chunks = client.generate('hi').toList();
      emit(
        text:
            '{"role":"assistant","content":[{"type":"text","text":"partial"}]}',
      );
      client.cancel();
      emit(done: true, reason: 4);
      expect(await chunks.timeout(const Duration(seconds: 5)), isEmpty);
      expect(client.npuPlacement!.turn, LiteRtLmNpuTurnPlacement.aborted);
      expect(count('npu_live_turns'), 0);
    },
  );

  test(
    'failed NPU preflight retains redacted native creation detail',
    () async {
      client = open('v1');
      preflight(1, 1);
      failStage(3);
      addTearDown(() => failStage(0));

      await expectLater(
        initialize(),
        throwsA(
          isA<LlamaUnsupportedException>().having(
            (error) => error.message,
            'message',
            allOf(
              contains('status 13'),
              contains('cannot open m.litertlm from cache using dispatch'),
              isNot(contains('/secret/')),
              isNot(contains('user:secret')),
              isNot(contains('token=private')),
            ),
          ),
        ),
      );
      expect(count('live'), 0);
    },
  );

  test(
    'unimplemented NPU preflight leaves GPU initialization available',
    () async {
      client = open('v1');
      preflight(0, 0, status: 12);
      await expectLater(
        initialize(),
        throwsA(isA<LlamaUnsupportedException>()),
      );
      expect(
        client.npuPlacement!.compatibility,
        LiteRtLmNpuCompatibility.unavailable,
      );
      expect(count('live'), 0);

      await initialize(device: 'gpu');
      expect(client.npuPlacement, isNull);
    },
  );

  test('failed NPU send frees the turn handle', () async {
    client = open('v1');
    preflight(1, 1);
    await initialize();
    client.createConversation();
    failStage(17);
    addTearDown(() => failStage(0));
    expect(() => client.generate('hi'), throwsA(isA<LlamaException>()));
    expect(client.npuPlacement!.turn, LiteRtLmNpuTurnPlacement.aborted);
    expect(count('npu_live_turns'), 0);
  });

  test(
    'cancellation discards output held before cancel even with participation',
    () async {
      client = open('v1');
      preflight(1, 1);
      await initialize();
      client.createConversation();
      turnResult(1);
      final chunks = <String>[];
      final done = client.generate('hi').forEach(chunks.add);
      emit(text: answer);

      final clock = Stopwatch()..start();
      try {
        // The Dart callback frees its copy after forwarding the chunk.
        while (count('copies') != 0) {
          if (clock.elapsed > const Duration(seconds: 5)) {
            fail('the Dart callback did not consume the emitted chunk');
          }
          await Future<void>.delayed(const Duration(milliseconds: 1));
        }
        expect(chunks, isEmpty);
      } finally {
        client.cancel();
        emit(done: true, reason: 4);
        await done.timeout(const Duration(seconds: 5));
      }

      expect(chunks, isEmpty);
      expect(count('npu_live_turns'), 0);
      client.dispose();
      expect(count('live'), 0);
    },
  );

  test(
    'reloading an NPU client on CPU streams without a placement hold',
    () async {
      client = open('v1');
      preflight(1, 1);
      await initialize();
      final before = count('npu_observations');

      await initialize(device: 'cpu');
      expect(client.npuPlacement, isNull);
      client.createConversation();
      final firstChunk = Completer<String>();
      final done = client.generate('hi').forEach(firstChunk.complete);
      emit(text: answer);
      try {
        expect(
          await firstChunk.future.timeout(const Duration(seconds: 5)),
          'answer',
        );
      } finally {
        emit(done: true);
        await done.timeout(const Duration(seconds: 5));
      }

      expect(count('npu_observations'), before);
      expect(count('npu_live_turns'), 0);
    },
  );
}
