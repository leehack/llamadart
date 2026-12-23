@TestOn('vm && (mac-os || linux)')
library;

import 'dart:async';
import 'dart:convert';
import 'dart:ffi';
import 'dart:io';

import 'package:ffi/ffi.dart';
import 'package:llamadart/backend.dart' as backend;
import 'package:llamadart/llamadart.dart';
import 'package:llamadart/src/backends/litert_lm/litert_lm_cache.dart';
import 'package:llamadart/src/backends/litert_lm/litert_lm_npu_dispatch_resolver.dart';
import 'package:llamadart/src/backends/litert_lm/litert_lm_runtime.dart';
import 'package:llamadart/src/backends/litert_lm/litert_lm_runtime_client_contract.dart';
import 'package:llamadart/src/backends/litert_lm/litert_lm_service.dart';
import 'package:llamadart/src/backends/litert_lm/litert_lm_tensor_npu_guard.dart';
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

  int calls(int stage) =>
      native.lookupFunction<Int Function(Int), int Function(int)>(
        'fixture_calls',
      )(stage);

  void preflight(int compatibility, int engine, {int status = 0}) =>
      native.lookupFunction<
        Void Function(Int32, Int32, Int),
        void Function(int, int, int)
      >('fixture_npu_preflight')(compatibility, engine, status);

  void resolvedWire(
    int flags, {
    int metadataPresent = 0,
    int metadataValues = 0,
    int overridePresent = 0,
    int overrideValues = 0,
    int resolved = 0,
  }) =>
      native.lookupFunction<
        Void Function(Uint32, Uint32, Uint32, Uint32, Uint32, Uint32),
        void Function(int, int, int, int, int, int)
      >('fixture_npu_resolved_settings')(
        flags,
        metadataPresent,
        metadataValues,
        overridePresent,
        overrideValues,
        resolved,
      );

  void failStage(int stage) =>
      native.lookupFunction<Void Function(Int), void Function(int)>(
        'fixture_fail',
      )(stage);

  void turnResult(int value) =>
      native.lookupFunction<Void Function(Int32), void Function(int)>(
        'fixture_npu_turn_result',
      )(value);

  void participating(int value) =>
      native.lookupFunction<Void Function(Int32), void Function(int)>(
        'fixture_npu_participating',
      )(value);

  Future<void> waitForFixture(bool Function() ready) async {
    final clock = Stopwatch()..start();
    while (!ready()) {
      if (clock.elapsed > const Duration(seconds: 5)) {
        fail('the native stream did not reach the expected fixture state');
      }
      await Future<void>.delayed(const Duration(milliseconds: 1));
    }
    await Future<void>.delayed(Duration.zero);
  }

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

  void emitText(String text, {bool done = false}) => emit(
    done: done,
    text: jsonEncode({
      'role': 'assistant',
      'content': [
        {'type': 'text', 'text': text},
      ],
    }),
  );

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
    for (final (name, source, defines) in [
      ('v1', 'npu_placement', <String>[]),
      ('settings_v1', 'npu_placement', ['NPU_RESOLVED_SETTINGS_ABI=1']),
      (
        'settings_with_placement_skew',
        'npu_placement',
        ['NPU_ABI=2', 'NPU_RESOLVED_SETTINGS_ABI=1'],
      ),
      ('settings_abi_skew', 'npu_placement', ['NPU_RESOLVED_SETTINGS_ABI=2']),
      for (final (name, define) in [
        ('size_skew', 'NPU_RESOLVED_SETTINGS_SIZE=28'),
        ('no_version', 'OMIT_NPU_SETTINGS_VERSION'),
        ('no_size', 'OMIT_NPU_SETTINGS_SIZE'),
        ('no_preflight', 'OMIT_NPU_PREFLIGHT_WITH_SETTINGS'),
      ])
        (
          'settings_$name',
          'npu_placement',
          ['NPU_RESOLVED_SETTINGS_ABI=1', define],
        ),
      ('slot', 'engine_slot', ['SLOT_OVER_NPU_PLACEMENT']),
      ('skew', 'npu_placement', ['NPU_ABI=2']),
      ('partial', 'npu_placement', ['OMIT_NPU_READ']),
      ('missing', 'client', <String>[]),
      ('no_dispatch_setter', 'npu_placement', ['OMIT_DISPATCH_SETTER']),
      ('unversioned', 'npu_placement', ['OMIT_API_VERSION']),
      ('progress', 'npu_placement', ['NPU_PROGRESS_ABI=1']),
      ('progress_skew', 'npu_placement', ['NPU_PROGRESS_ABI=2']),
      (
        'progress_no_version',
        'npu_placement',
        ['NPU_PROGRESS_ABI=1', 'OMIT_NPU_PROGRESS_VERSION'],
      ),
      (
        'progress_no_read',
        'npu_placement',
        ['NPU_PROGRESS_ABI=1', 'OMIT_NPU_PARTICIPATING'],
      ),
    ]) {
      final path =
          '${directory.path}/$name.${Platform.isMacOS ? 'dylib' : 'so'}';
      final result = await Process.run('cc', [
        '-shared',
        '-fPIC',
        '-pthread',
        for (final define in defines) '-D$define',
        'test/fixtures/litert_lm/c_api_v1_$source.c',
        '-o',
        path,
      ]);
      expect(result.exitCode, 0, reason: '${result.stderr}');
      libraries[name] = path;
    }
  });

  for (final (fixture, observed, streams) in [
    ('progress', 1, true),
    ('progress', 0, false),
    ('progress', 2, false),
    ('v1', 1, false),
    ('progress_skew', 1, false),
    ('progress_no_version', 1, false),
    ('progress_no_read', 1, false),
  ]) {
    test('NPU progress $fixture wire $observed', () async {
      client = open(fixture);
      preflight(1, 1);
      await initialize();
      client.createConversation();
      turnResult(1);
      final readsBefore = count('npu_progress_reads');
      final terminalBefore = count('npu_terminal_reads');
      final chunks = <String>[];
      final done = client.generate('hi').forEach(chunks.add);
      try {
        emitText('first');
        await waitForFixture(() => count('copies') == 0);
        expect(chunks, isEmpty);
        emitText('second');
        await waitForFixture(() => count('copies') == 0);
        expect(chunks, isEmpty);
        participating(observed);
        emitText('third');
        await waitForFixture(() => count('copies') == 0);
        expect(chunks, streams ? ['first', 'second', 'third'] : isEmpty);
        expect(client.npuPlacement!.turn, LiteRtLmNpuTurnPlacement.pending);
        expect(count('npu_terminal_reads'), terminalBefore);
        emitText('fourth');
        await waitForFixture(() => count('copies') == 0);
        expect(
          chunks,
          streams ? ['first', 'second', 'third', 'fourth'] : isEmpty,
        );
        expect(
          count('npu_progress_reads') - readsBefore,
          fixture == 'progress' ? (streams ? 3 : 4) : 0,
        );
      } finally {
        emit(done: true);
        await done.timeout(const Duration(seconds: 5));
      }
      expect(chunks, ['first', 'second', 'third', 'fourth']);
      expect(count('npu_terminal_reads'), terminalBefore + 1);
      expect(count('npu_live_turns'), 0);
    });
  }

  for (final participated in [false, true]) {
    for (final end in ['cancel', 'error', if (participated) 'fallback']) {
      test('NPU progress $end after observed=$participated', () async {
        client = open('progress');
        preflight(1, 1);
        await initialize();
        client.createConversation();
        turnResult(end == 'fallback' ? 2 : 4);
        final chunks = <String>[];
        final done = expectLater(
          client.generate('hi').forEach(chunks.add),
          switch (end) {
            'cancel' => completes,
            'error' => throwsA(isA<LlamaModelException>()),
            _ => throwsA(isA<LlamaUnsupportedException>()),
          },
        );
        try {
          participating(participated ? 1 : 0);
          emitText('partial');
          await waitForFixture(() => count('copies') == 0);
          expect(chunks, participated ? ['partial'] : isEmpty);
        } finally {
          switch (end) {
            case 'cancel':
              client.cancel();
              final reads = count('npu_progress_reads');
              participating(1);
              emitText('after cancellation');
              await waitForFixture(() => count('copies') == 0);
              expect(count('npu_progress_reads'), reads);
              emit(done: true, reason: 4);
            case 'error':
              native.lookupFunction<Void Function(), void Function()>(
                'fixture_npu_stream_error',
              )();
            default:
              emit(done: true);
          }
          await done.timeout(const Duration(seconds: 5));
        }
        expect(chunks, participated ? ['partial'] : isEmpty);
        expect(count('npu_live_turns'), 0);
      });
    }
  }

  test(
    'NPU progress does not release data from a failing final callback',
    () async {
      client = open('progress');
      preflight(1, 1);
      await initialize();
      client.createConversation();
      turnResult(2);
      final reads = count('npu_progress_reads');
      final chunks = <String>[];
      final done = expectLater(
        client.generate('hi').forEach(chunks.add),
        throwsA(isA<LlamaUnsupportedException>()),
      );
      participating(1);
      emit(text: answer, done: true);
      await done.timeout(const Duration(seconds: 5));
      expect(chunks, isEmpty);
      expect(count('npu_progress_reads'), reads);
      expect(count('npu_live_turns'), 0);
    },
  );

  test('NPU preflight creates no engine slot', () async {
    client = open('slot');
    preflight(1, 1);
    await initialize();
    expect(count('npu_preflights'), 1);
    expect(count('slot_created'), 0);
  });

  test('resolved-settings ABI 1 runs the settings preflight', () async {
    client = open('settings_v1');
    preflight(1, 1);
    await initialize();
    expect(count('npu_preflights_with_settings'), 1);
    expect(count('npu_preflights'), 0);
  });

  test('NPU progress cancellation drops queued live output', () async {
    client = open('progress');
    preflight(1, 1);
    await initialize();
    client.createConversation();
    turnResult(4);
    final chunks = <String>[];
    final subscription = client.generate('hi').listen(chunks.add);
    final done = subscription.asFuture<void>();
    try {
      participating(1);
      emitText('first');
      await waitForFixture(() => count('copies') == 0);
      expect(chunks, ['first']);
      subscription.pause();
      emitText('queued');
      await waitForFixture(() => count('copies') == 0);
    } finally {
      client.cancel();
      emit(done: true, reason: 4);
      subscription.resume();
      await done.timeout(const Duration(seconds: 5));
    }
    expect(chunks, ['first']);
    expect(count('npu_live_turns'), 0);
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

  (LiteRtLmService, File, LiteRtLmModelParams) openService(
    String fixture, {
    List<String>? scans,
    bool guardTensorAttempt = false,
  }) {
    final path = libraries[fixture]!;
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

    String? property(String name) => const {
      'ro.build.version.sdk': '36',
      'ro.build.id': 'CP1A.260505.005',
      'ro.build.fingerprint': 'google/tensor/fixture',
      'ro.soc.model': 'Tensor fixture',
    }[name];

    final service = LiteRtLmService(
      runtimeLibraryPath: path,
      useTempCacheDir: guardTensorAttempt ? false : null,
      tensorNpuGuard: guardTensorAttempt
          ? LiteRtLmTensorNpuGuard(
              readProperty: property,
              appData: () => directory.path,
            )
          : null,
      npuDispatchResolver: LiteRtLmNpuDispatchResolver(
        isAndroid: () => true,
        currentAbi: () => Abi.androidArm64,
        readAndroidProperty: guardTensorAttempt ? property : null,
        inspectLoadedRuntime: ({required bool resolvePath}) => (
          libraryLoaded: true,
          hasResolvedSettingsAbi: null,
          abiError: null,
          dliFname: null,
          procMaps: null,
        ),
        listDirectoryFileNames: (path) {
          scans?.add(path);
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
    return (
      service,
      modelFile,
      LiteRtLmModelParams(
        device: ComputeDevice.npu,
        dispatchLibDir: directory.path,
        cacheDir: liteRtLmNoCacheDirectory,
      ),
    );
  }

  List<LlamaLogRecord> captureWarnings() {
    final logs = <LlamaLogRecord>[];
    final logger = LlamaLogger.instance;
    final level = logger.level;
    logger.setLevel(LlamaLogLevel.warn);
    logger.setHandler(logs.add);
    addTearDown(() {
      logger.setHandler(null);
      logger.setLevel(level);
    });
    return logs;
  }

  LiteRtLmNpuDispatchReport probeSettings() => LiteRtLmNpuDispatchResolver(
    isAndroid: () => true,
    currentAbi: () => Abi.androidArm64,
    directoryExists: (_) => true,
    listDirectoryFileNames: (_) => ['libLiteRtDispatch_GoogleTensor.so'],
    canReadFile: (_) => true,
    readAndroidProperty: (_) => null,
  ).resolve(dispatchLibDir: '/dispatch', library: native);

  test('dispatch probe refuses resolved settings with placement ABI skew', () {
    native = DynamicLibrary.open(libraries['settings_with_placement_skew']!);
    addTearDown(native.close);
    expect(
      native.lookupFunction<Int32 Function(), int Function()>(
        'litert_lm_native_npu_resolved_settings_abi_version',
      )(),
      1,
    );
    final probe = probeSettings();
    expect(probe.status, LiteRtLmNpuDispatchStatus.runtimeUnsupported);
    expect(probe.unsupportedReason, contains('reports NPU placement ABI 2'));
    expect(probe.hasPlacementAbi, isFalse);
    expect(probe.hasResolvedSettingsAbi, isFalse);
  });

  for (final (fixture, reason) in [
    ('v1', 'missing litert_lm_native_npu_resolved_settings_abi_version'),
    ('settings_abi_skew', 'reports NPU resolved-settings ABI 2'),
    ('settings_size_skew', 'struct size of 28 bytes'),
    (
      'settings_no_version',
      'missing litert_lm_native_npu_resolved_settings_abi_version',
    ),
    (
      'settings_no_size',
      'missing litert_lm_native_npu_resolved_settings_struct_size',
    ),
    (
      'settings_no_preflight',
      'missing litert_lm_native_npu_preflight_with_settings',
    ),
  ]) {
    test('resolved-settings optional fallback: $fixture', () async {
      final (service, modelFile, params) = openService(fixture);
      final logs = captureWarnings();
      final probe = probeSettings();
      expect(probe.status, LiteRtLmNpuDispatchStatus.available);
      expect(probe.hasPlacementAbi, isTrue);
      expect(probe.hasResolvedSettingsAbi, isFalse);
      final legacy = count('npu_preflights');
      final withSettings = count('npu_preflights_with_settings');
      final model = await service.loadModel(modelFile.path, params);
      final context = service.createContext(model, params);
      await service.tokenize(model, 'hi', true);
      await service.tokenize(model, 'again', true);
      final report = service.getLoadReport(context)!;
      expect(report.liteRtLmNpuPlacement!.resolvedSettings, isNull);
      expect(report.adjustments, isEmpty);
      expect(count('npu_preflights'), legacy + 1);
      expect(count('npu_preflights_with_settings'), withSettings);
      expect(logs.single.level, LlamaLogLevel.warn);
      expect(
        logs.single.message,
        allOf(
          contains(reason),
          contains('litert-lm-native v0.20.1-1'),
          isNot(contains('/')),
        ),
      );
    });
  }

  test('resolved-settings decoded options survive the turn clear', () async {
    final (service, modelFile, params) = openService('settings_v1');
    final logs = captureWarnings();
    expect(probeSettings().hasResolvedSettingsAbi, isTrue);
    resolvedWire(
      0x0d,
      metadataPresent: 0x03,
      metadataValues: 0x11,
      overridePresent: 0x18,
      overrideValues: 0x10,
      resolved: 0x15,
    );
    final model = await service.loadModel(modelFile.path, params);
    final context = service.createContext(model, params);
    await service.tokenize(model, 'hi', true);
    final report = service.getLoadReport(context)!;
    final settings = report.liteRtLmNpuPlacement!.resolvedSettings!;
    expect(settings.available, isTrue);
    expect(settings.hasExecutorMetadata, isTrue);
    expect(settings.hasNpuMetadata, isTrue);
    expect(settings.missingNpuMetadata, isFalse);
    expect(settings.metadataOptions, {
      LiteRtLmNpuExecutorOption.neonGreedySampling: true,
      LiteRtLmNpuExecutorOption.handwrittenMasking: false,
    });
    expect(settings.explicitOverrides, {
      LiteRtLmNpuExecutorOption.handwrittenPerLayerEmbeddings: false,
      LiteRtLmNpuExecutorOption.nonGreedySampling: true,
    });
    expect(settings.resolvedOptions, {
      LiteRtLmNpuExecutorOption.neonGreedySampling,
      LiteRtLmNpuExecutorOption.handwrittenCacheUpdate,
      LiteRtLmNpuExecutorOption.nonGreedySampling,
    });
    expect(report.adjustments, isEmpty);
    expect(logs, isEmpty);
    service.resetNpuTurnPlacement();
    expect(
      service.getLoadReport(context)!.liteRtLmNpuPlacement!.resolvedSettings,
      same(settings),
    );
  });

  for (final (name, flags, resolved, status, settlement, missing) in [
    ('ring-buffer missing metadata', 0x31, 0x04, 0, 1, true),
    ('executor metadata without NPU metadata', 0x05, 0, 0, 1, true),
    ('generic plugin', 0x03, 0x1f, 0, 1, false),
    ('late failure before resolution', 0x0c, 0x1f, 13, 1, false),
    ('failure after resolution', 0x01, 0, 13, 1, true),
    ('non-admission after resolution', 0x01, 0, 0, 2, true),
  ]) {
    test('resolved-settings $name', () async {
      final (service, modelFile, params) = openService('settings_v1');
      final logs = captureWarnings();
      final noisyMasks = flags == 0x03 || flags == 0x0c ? 0x1f : 0;
      resolvedWire(
        flags,
        metadataPresent: noisyMasks,
        metadataValues: noisyMasks,
        overridePresent: noisyMasks,
        overrideValues: noisyMasks,
        resolved: resolved,
      );
      preflight(1, settlement, status: status);
      final model = await service.loadModel(modelFile.path, params);
      final context = service.createContext(model, params);
      final tokenization = service.tokenize(model, 'hi', true);
      if (status == 0 && settlement == 1) {
        expect(await tokenization, [2, 104, 105]);
      } else {
        await expectLater(
          tokenization,
          throwsA(isA<LlamaUnsupportedException>()),
        );
        expect(count('live'), 0);
      }
      final report = service.getLoadReport(context)!;
      final settings = report.liteRtLmNpuPlacement!.resolvedSettings!;
      expect(settings.available, flags & 1 != 0);
      expect(settings.genericPluginPath, flags == 0x03);
      expect(settings.hasExecutorMetadata, flags == 0x05);
      expect(settings.hasNpuMetadata, isFalse);
      expect(settings.missingNpuMetadata, missing);
      expect(settings.usesRingbuffer, flags == 0x31);
      expect(settings.ringbufferForcedCacheUpdate, flags == 0x31);
      expect(settings.metadataOptions, isEmpty);
      expect(settings.explicitOverrides, isEmpty);
      expect(settings.resolvedOptions, {
        if (flags == 0x31) LiteRtLmNpuExecutorOption.handwrittenCacheUpdate,
      });
      final caveats = report.adjustments.where(
        (adjustment) =>
            adjustment.kind == LlamaLoadAdjustmentKind.npuMetadataMissing,
      );
      if (missing) {
        expect(logs.single.level, LlamaLogLevel.warn);
        expect(caveats.single.message, logs.single.message);
        expect(
          logs.single.message,
          allOf(
            contains('LlmNpuExecutorMetadata'),
            contains('2026-11-05'),
            isNot(contains('/')),
          ),
        );
        if (flags == 0x31) {
          expect(
            logs.single.message,
            allOf(contains('handwrittenCacheUpdate'), contains('forced')),
          );
        }
      } else {
        expect(caveats, isEmpty);
        expect(logs, isEmpty);
      }
    });
  }

  Iterable<String> pendingTensorMarkers(File modelFile) =>
      Directory('${modelFile.parent.path}/no_backup/llamadart_npu_attempts')
          .listSync()
          .map((entry) => entry.uri.pathSegments.last)
          .where((name) => name.endsWith('.pending'));

  for (final stage in [1, 20, 30, 81]) {
    test(
      'Tensor NPU clears its attempt after native settings failure $stage',
      () async {
        final (service, modelFile, params) = openService(
          'v1',
          guardTensorAttempt: true,
        );
        final handle = await service.loadModel(modelFile.path, params);
        service.createContext(handle, params);
        final preflights = count('npu_preflights');
        final engineCreates = calls(3);
        final settingsCalls = calls(stage);
        failStage(stage);
        addTearDown(() => failStage(0));
        if (stage == 30) {
          native.lookupFunction<Void Function(), void Function()>(
            'fixture_fork_on_failure',
          )();
          addTearDown(() => expect(count('release_child'), 0));
        }

        final settingsError = isA<LiteRtLmEngineSettingsException>();
        await expectLater(
          service.tokenize(handle, 'hello', true),
          throwsA(settingsError),
        );
        expect(count('npu_preflights'), preflights);
        expect(calls(3), engineCreates);
        expect(count('live'), 0);
        if (stage == 30) expect(count('child_before_exec'), 1);
        final pendingAfterFailure = pendingTensorMarkers(modelFile).toList();
        await expectLater(
          service.tokenize(handle, 'hello', true),
          throwsA(settingsError),
          reason:
              'Pending markers after the first failure: $pendingAfterFailure',
        );
        expect(pendingAfterFailure, isEmpty);
        expect(pendingTensorMarkers(modelFile), isEmpty);
        expect(calls(stage), settingsCalls + 2);
        expect(count('npu_preflights'), preflights);
        expect(calls(3), engineCreates);
        expect(count('live'), 0);
      },
    );
  }

  test('Tensor NPU keeps its attempt after null settings success', () async {
    final (service, modelFile, params) = openService(
      'v1',
      guardTensorAttempt: true,
    );
    final handle = await service.loadModel(modelFile.path, params);
    service.createContext(handle, params);
    final preflights = count('npu_preflights');
    final engineCreates = calls(3);
    failStage(32);
    addTearDown(() => failStage(0));

    await expectLater(
      service.tokenize(handle, 'hello', true),
      throwsA(
        isA<LlamaStateException>().having(
          (error) => error.message,
          'message',
          contains(
            'engine_settings_create reported success without an owned handle',
          ),
        ),
      ),
    );
    final marker = pendingTensorMarkers(modelFile).single;
    await expectLater(
      service.tokenize(handle, 'hello', true),
      throwsA(
        isA<LlamaUnsupportedException>().having(
          (error) => error.message,
          'message',
          allOf(contains('suspected native fault'), contains(marker)),
        ),
      ),
    );
    expect(pendingTensorMarkers(modelFile), [marker]);
    expect(count('npu_preflights'), preflights);
    expect(calls(3), engineCreates);
    expect(count('live'), 0);
  });

  test('the service hands each fresh dispatch report to selected v1', () async {
    final scans = <String>[];
    final (service, modelFile, params) = openService('v1', scans: scans);
    final before = count('npu_preflights');
    final nativeSetting = native
        .lookupFunction<
          Pointer<Utf8> Function(Int),
          Pointer<Utf8> Function(int)
        >('fixture_text');
    final model = await service.loadModel(modelFile.path, params);
    for (var creation = 1; creation <= 2; creation++) {
      service.createContext(model, params);
      expect(await service.tokenize(model, 'hi', true), [2, 104, 105]);
      expect(scans, List.filled(creation, params.dispatchLibDir));
      expect(count('npu_preflights'), before + creation);
      expect(nativeSetting(5).toDartString(), params.dispatchLibDir);
    }
  });

  test(
    'service carries send identities across native client recreation',
    () async {
      final (service, modelFile, params) = openService('v1');
      final model = await service.loadModel(modelFile.path, params);
      final context = service.createContext(model, params);
      turnResult(1);

      Future<void> settle(Stream<List<int>> stream, int turnId) async {
        final done = stream.toList();
        await waitForFixture(() => count('client_active') == 1);
        try {
          expect(
            service.getLoadReport(context)!.liteRtLmNpuPlacement!.turnId,
            turnId,
          );
        } finally {
          emit(text: answer);
          emit(done: true);
          expect(await done.timeout(const Duration(seconds: 5)), isNotEmpty);
        }
        expect(
          service.getLoadReport(context)!.liteRtLmNpuPlacement!.turnId,
          turnId,
        );
      }

      final initial = count('npu_preflights');
      await settle(
        service.generate(context, 'hello', const GenerationParams()),
        1,
      );
      final image = File('${modelFile.parent.path}/image.png')
        ..writeAsBytesSync([1, 2, 3]);
      await expectLater(
        service.generateChat(context, [
          LlamaChatMessage.withContent(
            role: LlamaChatRole.user,
            content: [LlamaImageContent(path: image.path)],
          ),
        ], const GenerationParams()),
        emitsError(isA<LlamaUnsupportedException>()),
      );
      expect(
        service.getLoadReport(context)!.liteRtLmNpuPlacement!.turnId,
        isNull,
      );
      await settle(
        service.generate(context, 'again', const GenerationParams()),
        2,
      );
      expect(count('npu_preflights'), initial + 3);
    },
  );

  for (final chat in [false, true]) {
    for (final end in ['success', 'fallback', 'cancel', 'full hold']) {
      test('NPU streaming stop via ${chat ? 'chat' : 'raw'} ($end)', () async {
        final early = end != 'full hold';
        final (service, modelFile, params) = openService(
          early ? 'progress' : 'v1',
        );
        final model = await service.loadModel(modelFile.path, params);
        final context = service.createContext(model, params);
        const generation = GenerationParams(stopSequences: ['STOP']);
        final stream = chat
            ? service.generateChat(context, const [
                LlamaChatMessage.fromText(role: LlamaChatRole.user, text: 'hi'),
              ], generation)
            : service.generate(context, 'hi', generation);
        final chunks = <String>[];
        final done = expectLater(
          stream.forEach((bytes) => chunks.add(utf8.decode(bytes))),
          end == 'fallback'
              ? throwsA(isA<LlamaUnsupportedException>())
              : completes,
        );
        await waitForFixture(() => count('client_active') == 1);
        final cancels = count('cancels');
        final terminalReads = count('npu_terminal_reads');
        turnResult(switch (end) {
          'success' || 'full hold' => 1,
          'fallback' => 2,
          _ => 4,
        });
        try {
          participating(1);
          emitText('answer ST');
          await waitForFixture(() => count('copies') == 0);
          emitText('OP hidden');
          await waitForFixture(() => count('copies') == 0);
          expect(chunks.join(), early ? 'answer ' : isEmpty);
          expect(count('cancels'), cancels);
          expect(count('npu_terminal_reads'), terminalReads);
          if (end == 'cancel') service.cancelGeneration();
          emitText('remaining decode');
          await waitForFixture(() => count('copies') == 0);
          expect(chunks.join(), early ? 'answer ' : isEmpty);
          expect(count('cancels'), cancels + (end == 'cancel' ? 1 : 0));
        } finally {
          emit(done: true, reason: end == 'cancel' ? 4 : 2);
          await done.timeout(const Duration(seconds: 5));
        }
        expect(chunks.join(), 'answer ');
        expect(service.lastGenerationLimit, isNull);
        expect(
          service.lastGenerationUsage?.completionTokens,
          end == 'fallback' ? isNull : 3,
        );
        expect(count('npu_terminal_reads'), terminalReads + 1);
        expect(count('npu_live_turns'), 0);
      });
    }
  }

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
      var turnId = 0;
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
        expect(client.npuPlacement!.turn, LiteRtLmNpuTurnPlacement.none);
        expect(client.npuPlacement!.turnId, isNull);
        turnResult(wire);
        final chunks = <String>[];
        final completion = client.generate('hi').forEach(chunks.add);
        final eligible = wire == 1
            ? expectLater(completion, completes)
            : expectLater(
                completion,
                throwsA(isA<LlamaUnsupportedException>()),
              );
        try {
          expect(client.npuPlacement!.turn, LiteRtLmNpuTurnPlacement.pending);
          expect(client.npuPlacement!.turnId, ++turnId);
          expect(count('npu_live_turns'), 1);
          emit(text: answer);
          await Future<void>.delayed(Duration.zero);
          expect(chunks, isEmpty);
        } finally {
          emit(done: true);
          await eligible.timeout(const Duration(seconds: 5));
        }
        expect(chunks, wire == 1 ? ['answer'] : isEmpty);
        expect(client.npuPlacement!.turn, expected);
        expect(client.npuPlacement!.turnId, turnId);
        expect(count('npu_live_turns'), 0);
      }
      expect(count('npu_observations') - before, 8);
      await initialize();
      expect(client.npuPlacement!.turnId, isNull);
      client.createConversation();
      final afterReinit = client.generate('hi').toList();
      expect(client.npuPlacement!.turnId, turnId + 1);
      emit(text: answer);
      emit(done: true);
      expect(await afterReinit.timeout(const Duration(seconds: 5)), ['answer']);
      final beforeFailure = count('npu_observations');
      expect(
        () => client.createConversation(loraPath: 'adapter'),
        throwsA(isA<LlamaUnsupportedException>()),
      );
      expect(count('npu_observations'), beforeFailure);
      expect(client.npuPlacement!.turn, LiteRtLmNpuTurnPlacement.none);
      expect(client.npuPlacement!.turnId, isNull);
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

  test('rejected NPU message aborts before any native send', () async {
    client = open('v1');
    preflight(1, 1);
    await initialize();
    client.createConversation();
    turnResult(1);
    final first = client.generate('hello').toList();
    emit(text: answer);
    emit(done: true);
    expect(await first.timeout(const Duration(seconds: 5)), ['answer']);

    final before = count('npu_observations');
    expect(
      () => client.generateMessageJson('{"role":"invalid","content":"hello"}'),
      throwsA(isA<LlamaUnsupportedException>()),
    );
    expect(count('npu_observations'), before);
    expect(client.npuPlacement!.turn, LiteRtLmNpuTurnPlacement.none);
    expect(client.npuPlacement!.turnId, isNull);

    expect(
      () => client.generateMessageJson('{'),
      throwsA(isA<LlamaArgumentException>()),
    );
    expect(count('npu_observations'), before);
    expect(client.npuPlacement!.turn, LiteRtLmNpuTurnPlacement.none);
    expect(client.npuPlacement!.turnId, isNull);

    final replay = client.generate('hello').toList();
    expect(client.npuPlacement!.turnId, 2);
    expect(
      () => client.generate('overlap'),
      throwsA(isA<LlamaStateException>()),
    );
    expect(client.npuPlacement!.turn, LiteRtLmNpuTurnPlacement.pending);
    expect(client.npuPlacement!.turnId, 2);
    emit(text: answer);
    emit(done: true);
    expect(await replay.timeout(const Duration(seconds: 5)), ['answer']);
  });

  test('older NPU turn settlement preserves a newer failed send', () async {
    client = open('progress');
    preflight(1, 1);
    await initialize();
    client.createConversation();
    turnResult(1);

    final firstChunk = Completer<void>();
    final chunks = <String>[];
    final done = client.generate('first turn').forEach((chunk) {
      chunks.add(chunk);
      if (chunk == 'first') {
        firstChunk.complete();
      }
      if (chunk == 'last') {
        // The final callback makes the conversation available for a new send
        // before the adapter settles the old turn.
        expect(client.npuPlacement!.turn, LiteRtLmNpuTurnPlacement.pending);
        expect(client.npuPlacement!.turnId, 1);
        failStage(17);
        expect(
          () => client.generate('second turn'),
          throwsA(isA<LiteRtLmSendFailureException>()),
        );
        expect(client.npuPlacement!.turn, LiteRtLmNpuTurnPlacement.aborted);
        expect(client.npuPlacement!.turnId, 2);
      }
    });
    addTearDown(() => failStage(0));

    participating(1);
    emitText('first');
    try {
      await firstChunk.future.timeout(const Duration(seconds: 5));
    } finally {
      emitText('last', done: true);
      await done.timeout(const Duration(seconds: 5));
    }

    expect(chunks, ['first', 'last']);
    expect(client.npuPlacement!.turn, LiteRtLmNpuTurnPlacement.aborted);
    expect(client.npuPlacement!.turnId, 2);
    expect(count('npu_live_turns'), 0);
  });

  test('failed NPU send frees the turn handle', () async {
    client = open('v1');
    preflight(1, 1);
    await initialize();
    client.createConversation();
    final before = count('npu_observations');
    failStage(17);
    addTearDown(() => failStage(0));
    expect(() => client.generate('hi'), throwsA(isA<LlamaException>()));
    expect(count('npu_observations'), before + 1);
    expect(client.npuPlacement!.turn, LiteRtLmNpuTurnPlacement.aborted);
    expect(client.npuPlacement!.turnId, 1);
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
