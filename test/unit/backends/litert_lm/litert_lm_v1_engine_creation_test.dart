@TestOn('vm && (mac-os || linux)')
@Timeout(Duration(minutes: 2))
library;

import 'dart:async';
import 'dart:convert';
import 'dart:ffi';
import 'dart:io';

import 'package:llamadart/llamadart.dart';
import 'package:llamadart/src/backends/litert_lm/litert_lm_engine_slot.dart';
import 'package:llamadart/src/backends/litert_lm/litert_lm_runtime.dart';
import 'package:llamadart/src/backends/litert_lm/litert_lm_runtime_client_contract.dart';
import 'package:llamadart/src/backends/litert_lm/litert_lm_service.dart';
import 'package:llamadart/src/backends/litert_lm/litert_lm_v1_blocking_call.dart';
import 'package:llamadart/src/backends/litert_lm/litert_lm_v1_runtime.dart';
import 'package:test/test.dart';

import '../../../support/dart_script_snapshot.dart';

void main() {
  late Directory directory;
  late String path, slotPath, script;
  late DynamicLibrary library, slotLibrary;
  final slotSkew = <String, DynamicLibrary>{};
  int countOn(DynamicLibrary native, String name) =>
      native.lookupFunction<Int Function(), int Function()>('fixture_$name')();
  void resetOn(DynamicLibrary native) {
    for (final name in ['async_reset', 'slot_reset']) {
      native.lookupFunction<Void Function(), void Function()>(
        'fixture_$name',
      )();
    }
  }

  Future<DynamicLibrary> buildSlotFixture(
    String name,
    List<String> defines,
  ) async {
    final output =
        '${directory.path}/$name.${Platform.isMacOS ? 'dylib' : 'so'}';
    final built = await Process.run('cc', [
      '-shared',
      '-fPIC',
      '-pthread',
      for (final define in defines) '-D$define',
      'test/fixtures/litert_lm/c_api_v1_engine_slot.c',
      '-o',
      output,
    ]);
    expect(built.exitCode, 0, reason: '${built.stderr}');
    return DynamicLibrary.open(output);
  }

  int count(String name) =>
      library.lookupFunction<Int Function(), int Function()>('fixture_$name')();
  void setOn(DynamicLibrary native, String name, int value) =>
      native.lookupFunction<Void Function(Int), void Function(int)>(
        'fixture_$name',
      )(value);
  void set(String name, int value) => setOn(library, name, value);
  setUpAll(() async {
    directory = await Directory.systemTemp.createTemp('v1_async_create_');
    path = '${directory.path}/fixture.${Platform.isMacOS ? 'dylib' : 'so'}';
    final built = await Process.run('cc', [
      '-shared',
      '-fPIC',
      '-pthread',
      'test/fixtures/litert_lm/c_api_v1_async_create.c',
      '-o',
      path,
    ]);
    expect(built.exitCode, 0, reason: '${built.stderr}');
    library = DynamicLibrary.open(path);
    slotPath = '${directory.path}/slot.${Platform.isMacOS ? 'dylib' : 'so'}';
    slotLibrary = await buildSlotFixture('slot', const []);
    for (final (name, defines) in const [
      ('no_slot', ['OMIT_ENGINE_SLOT']),
      ('no_forget', ['OMIT_ENGINE_SLOT_FORGET']),
      ('abi_2', ['ENGINE_SLOT_ABI=2']),
      ('abi_0', ['ENGINE_SLOT_ABI=0']),
    ]) {
      slotSkew[name] = await buildSlotFixture(name, defines);
    }
    script = await compileDartScript(
      'test/fixtures/litert_lm_v1_async_creation.dart',
    );
  });
  tearDownAll(() => directory.delete(recursive: true));
  setUp(() {
    library.lookupFunction<Void Function(), void Function()>(
      'fixture_async_reset',
    )();
    for (final native in [slotLibrary, ...slotSkew.values]) {
      resetOn(native);
    }
  });
  Future<void> initializeCpu(LiteRtLmV1RuntimeClient client) =>
      client.initialize(
        modelPath: '/secret/models/m.litertlm',
        backend: 'cpu',
        cacheDir: '/secret/cache',
        numberOfThreads: 2,
        speculativeDecoding: false,
      );
  test(
    'creation keeps the engine in a native slot until it is adopted',
    () async {
      final client = LiteRtLmV1RuntimeClient(slotLibrary);
      await initializeCpu(client);
      expect(client.nativeSettlement, LiteRtLmNativeSettlement.settled);
      expect(countOn(slotLibrary, 'slot_created'), 1);
      expect(countOn(slotLibrary, 'slot_freed'), 1);
      expect(countOn(slotLibrary, 'slot_forget_violations'), 0);
      expect(countOn(slotLibrary, 'async_engines_created'), 1);
      expect(countOn(slotLibrary, 'async_engines_deleted'), 0);
      client.dispose();
      expect(countOn(slotLibrary, 'async_engines_deleted'), 1);
      expect(countOn(slotLibrary, 'live'), 0);
    },
  );
  for (final mode in [2, 3, 4]) {
    test(
      'slot engine failure $mode keeps the typed error and frees the slot',
      () async {
        setOn(slotLibrary, 'async_mode', mode);
        final client = LiteRtLmV1RuntimeClient(slotLibrary);
        addTearDown(client.dispose);
        await expectLater(
          initializeCpu(client),
          throwsA(
            isA<LiteRtLmEngineCreateError>().having(
              (e) => e.message,
              'message',
              allOf(
                contains('engine creation failed'),
                mode == 4 ? anything : contains('worker engine failure'),
                isNot(contains('/secret/')),
                isNot(contains('overwrote')),
              ),
            ),
          ),
        );
        expect(client.nativeSettlement, LiteRtLmNativeSettlement.settled);
        expect(countOn(slotLibrary, 'slot_created'), 1);
        expect(countOn(slotLibrary, 'slot_freed'), 1);
        expect(countOn(slotLibrary, 'slot_forget_violations'), 0);
        expect(
          countOn(slotLibrary, 'async_engines_deleted'),
          countOn(slotLibrary, 'async_engines_created'),
        );
        expect(countOn(slotLibrary, 'live'), 0);
        expect(countOn(slotLibrary, 'async_settings_deleted'), 1);
      },
    );
  }
  test('a settings failure creates no slot', () async {
    setOn(slotLibrary, 'fail', 2);
    addTearDown(() => setOn(slotLibrary, 'fail', 0));
    final client = LiteRtLmV1RuntimeClient(slotLibrary);
    addTearDown(client.dispose);
    await expectLater(
      initializeCpu(client),
      throwsA(isA<LiteRtLmEngineSettingsException>()),
    );
    expect(client.nativeSettlement, LiteRtLmNativeSettlement.settled);
    expect(countOn(slotLibrary, 'slot_created'), 0);
    expect(countOn(slotLibrary, 'async_calls'), 0);
    expect(countOn(slotLibrary, 'async_settings_deleted'), 1);
  });
  test('a refused slot create reports no earlier error', () async {
    final api = LiteRtLmEngineSlotApi.probe(slotLibrary)!;
    final owner = api.createOwner()!..release();
    final result = await runLiteRtLmV1CreateFromConfig(
      createAddress: api.createEngineAddress,
      slotAddress: owner.slot.address,
      configAddress: 1,
      deleteAddress: slotLibrary
          .lookup<Void>('litert_lm_engine_delete')
          .address,
      errors: liteRtLmV1ErrorAddressesForLibrary(slotLibrary),
    );
    expect(result.error, isNull);
    expect(result.value!.status, 3);
    expect(countOn(slotLibrary, 'async_clears'), 1);
    expect(result.value!.nativeError, isNot(contains('stale error')));
  });
  for (final name in ['no_slot', 'no_forget', 'abi_2', 'abi_0']) {
    test('$name runtime keeps the direct engine creation', () async {
      final native = slotSkew[name]!;
      expect(LiteRtLmEngineSlotApi.probe(native), isNull);
      final client = LiteRtLmV1RuntimeClient(native);
      await initializeCpu(client);
      expect(countOn(native, 'slot_created'), 0);
      expect(countOn(native, 'async_engines_created'), 1);
      client.dispose();
      expect(countOn(native, 'async_engines_deleted'), 1);
      expect(countOn(native, 'live'), 0);
    });
  }
  for (final mode in [2, 3, 4]) {
    test(
      'client engine failure $mode preserves typed service retry classification',
      () async {
        set('async_mode', mode);
        final client = LiteRtLmV1RuntimeClient(library);
        addTearDown(client.dispose);
        await expectLater(
          client.initialize(
            modelPath: '/secret/models/m.litertlm',
            backend: 'cpu',
            cacheDir: '/secret/cache',
            numberOfThreads: 2,
            speculativeDecoding: false,
          ),
          throwsA(
            isA<LiteRtLmEngineCreateError>().having(
              (e) => e.message,
              'message',
              allOf(
                contains('engine creation failed'),
                isNot(contains('/secret/')),
              ),
            ),
          ),
        );
        expect(client.nativeSettlement, LiteRtLmNativeSettlement.settled);
        expect(count('live'), 0);
        expect(count('async_settings_deleted'), 1);
      },
    );
  }
  test('settled failure retains automatic GPU-to-CPU retry behavior', () async {
    debugLiteRtLmAbiOverride = Abi.macosArm64;
    addTearDown(() => debugLiteRtLmAbiOverride = null);
    set('async_mode', 5);
    final model = File('${directory.path}/retry.litertlm')
      ..writeAsStringSync('model-free fixture');
    var attempts = 0;
    final service = LiteRtLmService(
      runtimeClientFactory: () {
        attempts++;
        return LiteRtLmV1RuntimeClient(library);
      },
      useTempCacheDir: false,
      readBundleFirstChannel: (_) => null,
      readBundleChatTemplate: (_) => null,
    );
    addTearDown(service.dispose);
    final params = ModelParams(
      contextSize: 64,
      liteRtLmCacheDir: '${directory.path}/retry-cache',
    );
    final handle = await service.loadModel(model.path, params);
    service.createContext(handle, params);
    expect(await service.tokenize(handle, 'fixture', false), isNotEmpty);
    expect(attempts, 2);
    expect(count('async_calls'), 2);
    expect(service.nativeSettlement, LiteRtLmNativeSettlement.settled);
    service.dispose();
    expect(count('live'), 0);
  });
  test(
    'missing canonical clear export refuses before native configuration',
    () async {
      final output =
          '${directory.path}/missing-clear.${Platform.isMacOS ? 'dylib' : 'so'}';
      final built = await Process.run('cc', [
        '-shared',
        '-fPIC',
        '-pthread',
        '-DOMIT_CLEAR_LAST_ERROR',
        'test/fixtures/litert_lm/c_api_v1_client.c',
        '-o',
        output,
      ]);
      expect(built.exitCode, 0, reason: '${built.stderr}');
      final selected = DynamicLibrary.open(output);
      final client = LiteRtLmV1RuntimeClient(selected);
      addTearDown(client.dispose);
      await expectLater(
        client.initialize(modelPath: '/fixture/model', backend: 'cpu'),
        throwsA(
          isA<LlamaUnsupportedException>().having(
            (e) => e.message,
            'message',
            contains('litert_lm_clear_last_error'),
          ),
        ),
      );
      expect(
        selected.lookupFunction<Int Function(), int Function()>(
          'fixture_live',
        )(),
        0,
      );
      expect(client.nativeSettlement, LiteRtLmNativeSettlement.settled);
    },
  );
  Future<Map<String, dynamic>> child(String mode, {bool retain = false}) async {
    final scratch = await Directory.systemTemp.createTemp('v1_async_child_');
    final process = await Process.start(Platform.resolvedExecutable, [
      script,
      slotPath,
      mode,
      scratch.path,
    ]);
    final output = StringBuffer(), errors = StringBuffer();
    final received = Completer<Map<String, dynamic>>();
    final stdoutDone = process.stdout
        .transform(utf8.decoder)
        .transform(const LineSplitter())
        .listen((line) {
          output.writeln(line);
          if (line.startsWith('ASYNC_CREATION ') && !received.isCompleted) {
            received.complete(
              jsonDecode(line.substring('ASYNC_CREATION '.length))
                  as Map<String, dynamic>,
            );
          }
        })
        .asFuture<void>();
    final stderrDone = process.stderr
        .transform(utf8.decoder)
        .listen(errors.write)
        .asFuture<void>();
    try {
      final result = await received.future.timeout(
        const Duration(seconds: 8),
        onTimeout: () => throw StateError(
          'Child $mode timed out. stdout=$output stderr=$errors',
        ),
      );
      if (retain) process.kill(ProcessSignal.sigkill);
      final code = await process.exitCode.timeout(const Duration(seconds: 3));
      if (!retain) expect(code, 0, reason: '$output\n$errors');
      return result;
    } finally {
      process.kill(ProcessSignal.sigkill);
      await process.exitCode;
      await stdoutDone;
      await stderrDone;
      await scratch.delete(recursive: true);
    }
  }

  test(
    'actual native barrier permits timer progress and forbids early disposal',
    () async {
      final result = await child('responsive');
      expect(result['timerProgressed'], isTrue);
      expect(result['live'], 0);
      expect(result['settingsDeleted'], 1);
      expect(result['engineCalls'], 1);
    },
  );
  for (final mode in ['lost-before', 'lost-after']) {
    test(
      '$mode retains settings/library and refuses native-family disposal',
      () async {
        final result = await child(mode, retain: true);
        expect(result['state'], 'quarantined');
        expect(result['settingsDeleted'], 0);
        expect(result['live'], mode == 'lost-before' ? 1 : 2);
        expect(result['slotsCreated'], 1);
        expect(result['slotsFreed'], 0);
        expect(result['slotsReleased'], 0);
        expect(result['forgetViolations'], 0);
      },
    );
  }
  test(
    'service retains model/cache lease and suppresses retries after lost creation',
    () async {
      final result = await child('service-lost', retain: true);
      expect(result['state'], 'quarantined');
      expect(result['leaseFiles'], 2);
      expect(result['factoryCalls'], 1);
      expect(result['modelLinkRetained'], isTrue);
      expect(result['settingsDeleted'], 0);
    },
  );
}
