@TestOn('vm && (mac-os || linux)')
library;

import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';
import 'package:llamadart/llamadart.dart';
import 'package:llamadart/src/backends/litert_lm/litert_lm_legacy_service_client.dart';
import 'package:llamadart/src/backends/litert_lm/litert_lm_runtime.dart';
import 'package:llamadart/src/backends/litert_lm/litert_lm_runtime_client_contract.dart';
import 'package:llamadart/src/backends/litert_lm/litert_lm_service.dart';
import 'package:llamadart/src/core/speech/litert_lm_speech_to_text_driver_io.dart';
import 'package:test/test.dart';

import '../../../support/dart_script_snapshot.dart';
import '../../../support/suite_system_temp.dart';

LiteRtLmRuntimeClientContract _stagedSpeech(String? path) =>
    LiteRtLmLegacyServiceClient(
      createLiteRtLmSelectedRuntimeClient(
        libraryPath: path,
        allowV1: true,
        eager: true,
      ),
    );

LiteRtLmRuntimeClientContract _stagedOldMacSpeech(String? path) =>
    createLiteRtLmSelectedServiceClient(
      libraryPath: path,
      allowV1: true,
      macOsVersion: 'Version 13.7',
      eager: true,
    );

void main() {
  useSuiteSystemTemp();

  late Directory directory;
  late String validationProbe;
  final paths = <String, String>{};
  setUpAll(() async {
    validationProbe = await compileDartScript(
      'test/fixtures/litert_lm/facade_validation_probe.dart',
    );
    directory = await Directory.systemTemp.createTemp('litert_selected_');
    for (final entry in {
      'legacy': 'c_api_legacy_service.c',
      'legacy-tools': 'c_api_legacy_tools_recorder.c',
      'v1': 'c_api_v1_public_dispatch.c',
      'v11': 'c_api_v1_public_dispatch.c',
      'v11-gpu': 'c_api_v1_public_dispatch.c',
      'v11-no-signatures': 'c_api_v1_public_dispatch.c',
      'v10-gpu': 'c_api_v1_public_dispatch.c',
      'missing': 'c_api_version.c',
    }.entries) {
      final path =
          '${directory.path}/${entry.key}.${Platform.isMacOS ? 'dylib' : 'so'}';
      final result = await Process.run('cc', [
        '-shared',
        '-fPIC',
        '-pthread',
        if (entry.key.startsWith('v11')) '-DAPI_MINOR=1',
        if (entry.key.endsWith('-gpu')) '-DFIXTURE_ALLOW_GPU',
        if (entry.key == 'v11-no-signatures')
          '-DOMIT_SELECTED_SIGNATURES_SETTER',
        'test/fixtures/litert_lm/${entry.value}',
        '-o',
        path,
      ]);
      expect(result.exitCode, 0, reason: '${result.stderr}');
      paths[entry.key] = path;
    }
    for (final entry in {
      'validation-v1': '-DFACADE_V1',
      'validation-legacy': '-DFACADE_LEGACY',
      'validation-companion': '-DFACADE_COMPANION',
    }.entries) {
      final path = '${directory.path}/${entry.key}';
      final result = await Process.run('cc', [
        '-shared',
        '-fPIC',
        '-pthread',
        entry.value,
        'test/fixtures/litert_lm/facade_validation_fixture.c',
        '-o',
        path,
      ]);
      expect(result.exitCode, 0, reason: '${result.stderr}');
      paths[entry.key] = path;
    }
  });
  tearDownAll(() => directory.delete(recursive: true));

  for (final mode in ['default', 'v1', 'legacy', 'legacy-disabled']) {
    test(
      '$mode validates before any library open or engine creation',
      () async {
        final primary =
            paths[mode == 'legacy' || mode == 'legacy-disabled'
                ? 'validation-legacy'
                : 'validation-v1']!;
        final libraryDir = Directory('${directory.path}/validation-$mode-dir')
          ..createSync();
        for (final library in liteRtLmRequiredLibrariesForAbi(
          Abi.current(),
          cApiV1: true,
        )) {
          File(
            library == liteRtLmPrimaryLibraryForAbi(Abi.current())
                ? primary
                : paths['validation-companion']!,
          ).copySync('${libraryDir.path}/$library');
        }
        final result = await Process.run(
          Platform.resolvedExecutable,
          [validationProbe, mode, primary],
          environment: {'LLAMADART_LITERT_LM_LIB_DIR': libraryDir.path},
        );
        final output = '${result.stderr}';
        expect(result.exitCode, 0, reason: '${result.stdout}\n$output');
        final invalid = output.indexOf('FACADE_INVALID_COMPLETE');
        final opened = output.indexOf('FACADE_LIBRARY_OPEN');
        final engine = output.indexOf('FACADE_ENGINE_CREATE');
        final valid = output.indexOf('FACADE_VALID_COMPLETE');
        expect(invalid, isNonNegative, reason: output);
        expect(opened, greaterThan(invalid), reason: output);
        expect(engine, greaterThan(opened), reason: output);
        expect(valid, greaterThan(engine), reason: output);
        expect(RegExp('FACADE_ENGINE_CREATE').allMatches(output), hasLength(1));
      },
    );
  }

  for (final validPrimary in [true, false]) {
    test('dispatch probe closes override companions with '
        '${validPrimary ? 'an inspected' : 'an invalid'} primary', () async {
      final libraryDir = Directory('${directory.path}/npu-probe-$validPrimary')
        ..createSync();
      final abi = Abi.current();
      final primary = liteRtLmPrimaryLibraryForAbi(abi);
      final companions = liteRtLmCompanionLibrariesForAbi(abi, cApiV1: true);
      for (final library in liteRtLmRequiredLibrariesForAbi(
        abi,
        cApiV1: true,
      )) {
        final fixture = library == primary && validPrimary
            ? 'validation-v1'
            : 'validation-companion';
        File(paths[fixture]!).copySync('${libraryDir.path}/$library');
      }
      final result = await Process.run(
        Platform.resolvedExecutable,
        [validationProbe, 'npu-probe'],
        environment: {'LLAMADART_LITERT_LM_LIB_DIR': libraryDir.path},
      );
      final output = '${result.stderr}';
      expect(result.exitCode, 0, reason: '${result.stdout}\n$output');
      final lines = output.split('\n');
      expect(lines, contains('FACADE_NPU_PROBE_COMPLETE'), reason: output);
      final beforeReturn = lines.take(
        lines.indexOf('FACADE_NPU_PROBE_COMPLETE'),
      );
      expect(
        beforeReturn.where((line) => line == 'FACADE_LIBRARY_OPEN'),
        hasLength(companions.length + 1),
        reason: output,
      );
      expect(
        beforeReturn.where((line) => line == 'FACADE_COMPANION_CLOSE'),
        hasLength(companions.length + (validPrimary ? 0 : 1)),
        reason: output,
      );
      if (validPrimary) {
        expect(beforeReturn, contains('FACADE_PRIMARY_CLOSE'), reason: output);
      }
    });
  }

  test('invalid arguments precede public platform refusal', () async {
    debugLiteRtLmAbiOverride = Abi.macosX64;
    addTearDown(() => debugLiteRtLmAbiOverride = null);
    final client = LiteRtLmRuntimeClient();
    addTearDown(client.dispose);
    await expectLater(
      client.initialize(modelPath: 'fixture', maxTokens: 0),
      throwsA(
        isA<ArgumentError>().having((error) => error.name, 'name', 'maxTokens'),
      ),
    );
    expect(
      () => client.generate('hello', maxOutputTokens: 0),
      throwsA(
        isA<ArgumentError>().having(
          (error) => error.name,
          'name',
          'maxOutputTokens',
        ),
      ),
    );
    expect(
      () => client.generateMessageJson('{}', visualTokenBudget: 0),
      throwsA(
        isA<ArgumentError>().having(
          (error) => error.name,
          'name',
          'visualTokenBudget',
        ),
      ),
    );
    await expectLater(
      client.run(prompt: 'hello', measuredRuns: 0),
      throwsA(
        isA<ArgumentError>().having(
          (error) => error.name,
          'name',
          'measuredRuns',
        ),
      ),
    );
    await expectLater(
      client.initialize(modelPath: 'fixture', backend: 'cpu'),
      throwsA(
        isA<LlamaUnsupportedException>().having(
          (error) => error.message,
          'platform refusal',
          contains('macOS x86_64'),
        ),
      ),
    );
  });

  test(
    'explicit legacy path preserves compatibility on an unsupported published ABI',
    () async {
      debugLiteRtLmAbiOverride = Abi.macosX64;
      addTearDown(() => debugLiteRtLmAbiOverride = null);
      final client = LiteRtLmRuntimeClient(libraryPath: paths['legacy']);
      try {
        await client.initialize(
          modelPath: 'fixture',
          backend: 'cpu',
          speculativeDecoding: false,
        );
        expect(client.nativeSettlement, LiteRtLmNativeSettlement.settled);
      } finally {
        client.dispose();
      }
    },
  );

  test(
    'explicit v1 path rejects an unsupported ABI before creating an engine',
    () async {
      debugLiteRtLmAbiOverride = Abi.macosX64;
      addTearDown(() => debugLiteRtLmAbiOverride = null);
      final library = DynamicLibrary.open(paths['v1']!);
      final attempts = library.lookupFunction<Int Function(), int Function()>(
        'fixture_public_engine_attempts',
      );
      final before = attempts();
      final client = LiteRtLmRuntimeClient(libraryPath: paths['v1']);
      try {
        await expectLater(
          client.initialize(modelPath: 'fixture', backend: 'cpu'),
          throwsA(
            isA<LlamaUnsupportedException>().having(
              (error) => error.message,
              'unsupported ABI',
              contains('macOS x86_64'),
            ),
          ),
        );
        expect(attempts(), before);
      } finally {
        client.dispose();
      }
    },
  );

  for (final version in ['v1', 'v11']) {
    test(
      'public facade lazily selects $version and releases its engine',
      () async {
        final client = LiteRtLmRuntimeClient(libraryPath: paths[version]);
        expect(client.nativeSettlement, LiteRtLmNativeSettlement.settled);
        expect(client.supportsFinishReasons, isTrue);
        await client.initialize(
          modelPath: 'unused',
          backend: 'cpu',
          speculativeDecoding: false,
        );
        expect(client.tokenize('hello', addSpecial: false), [5, 104, 111]);
        client.dispose();
        final library = DynamicLibrary.open(paths[version]!);
        expect(
          library.lookupFunction<Int Function(), int Function()>(
            'fixture_live',
          )(),
          0,
        );
      },
    );
  }

  test('explicit disabled selector refuses v1 before engine calls', () async {
    final client = createLiteRtLmSelectedRuntimeClient(
      libraryPath: paths['v1'],
      allowV1: false,
    );
    await expectLater(
      client.initialize(modelPath: 'unused', backend: 'cpu'),
      throwsA(isA<LlamaUnsupportedException>()),
    );
    client.dispose();
  });

  test(
    'staged discovery selects complete v1 without creating engines for probes',
    () {
      final client = createLiteRtLmSelectedRuntimeClient(
        libraryPath: paths['v1'],
        allowV1: true,
      );
      final library = DynamicLibrary.open(paths['v1']!);
      int live() => library.lookupFunction<Int Function(), int Function()>(
        'fixture_live',
      )();
      expect(client.supportsFinishReasons, isTrue);
      expect(client.supportsAsrBridge, isTrue);
      expect(live(), 0);
      client.dispose();
      expect(live(), 0);
    },
  );

  test(
    'staged facade routes actual engine creation and tokenizer through v1',
    () async {
      final client = createLiteRtLmSelectedRuntimeClient(
        libraryPath: paths['v1'],
        allowV1: true,
      );
      addTearDown(client.dispose);
      await client.initialize(
        modelPath: 'unused',
        backend: 'cpu',
        speculativeDecoding: false,
      );
      expect(client.tokenize('hello', addSpecial: false), [5, 104, 111]);
      expect(client.nativeSettlement, LiteRtLmNativeSettlement.settled);
    },
  );

  group('default service signature selection', () {
    setUp(() {
      // Exercise the GPU-first native route on VM hosts whose auto choice is CPU.
      debugLiteRtLmAbiOverride = Abi.macosArm64;
      addTearDown(() => debugLiteRtLmAbiOverride = null);
    });

    LiteRtLmService serviceFor(String fixture) {
      final service = LiteRtLmService(
        runtimeLibraryPath: paths[fixture]!,
        compactGpuSignatures: true,
        readBundleTextSignatures: (_) => const [
          'prefill_128',
          'prefill_32',
          'prefill_1',
          'decode',
        ],
        useTempCacheDir: false,
      );
      addTearDown(service.dispose);
      return service;
    }

    String modelPath() => (File(
      '${directory.path}/signatures.litertlm',
    )..writeAsStringSync('LITERTLM fixture')).path;

    String engineText(DynamicLibrary library, int index) => library
        .lookupFunction<
          Pointer<Utf8> Function(Int),
          Pointer<Utf8> Function(int)
        >('fixture_text')(index)
        .toDartString();

    int engineAttempts(DynamicLibrary library) =>
        library.lookupFunction<Int Function(), int Function()>(
          'fixture_public_engine_attempts',
        )();

    test(
      'forwards compact signatures through the ABI-selected GPU client',
      () async {
        final service = serviceFor('v11-gpu');
        final library = DynamicLibrary.open(paths['v11-gpu']!);
        const params = ModelParams(device: ComputeDevice.gpu);
        final model = await service.loadModel(modelPath(), params);
        service.createContext(model, params);
        expect(await service.tokenize(model, 'hello', false), [5, 104, 111]);
        expect(engineAttempts(library), 1);
        expect(engineText(library, 1), 'gpu');
        expect(engineText(library, 6), 'prefill_1,decode');
      },
    );

    test(
      'a missing setter falls back to CPU through the same service factory',
      () async {
        final service = serviceFor('v11-no-signatures');
        final library = DynamicLibrary.open(paths['v11-no-signatures']!);
        const params = ModelParams(device: ComputeDevice.auto);
        final model = await service.loadModel(modelPath(), params);
        final context = service.createContext(model, params);
        expect(service.getLoadReport(context)?.device, ComputeDevice.gpu);
        expect(await service.tokenize(model, 'hello', false), [5, 104, 111]);
        expect(engineAttempts(library), 1);
        expect(engineText(library, 1), 'cpu');
        expect(engineText(library, 6), '<unset>');
        expect(
          service.getLoadReport(context)?.adjustments.map((item) => item.kind),
          [LlamaLoadAdjustmentKind.gpuEngineFallback],
        );
      },
    );

    test(
      'C API 1.0 refuses compaction before creating an explicit GPU engine',
      () async {
        final service = serviceFor('v10-gpu');
        final library = DynamicLibrary.open(paths['v10-gpu']!);
        const params = ModelParams(device: ComputeDevice.gpu);
        final model = await service.loadModel(modelPath(), params);
        service.createContext(model, params);
        await expectLater(
          service.tokenize(model, 'hello', false),
          throwsA(
            isA<LlamaUnsupportedException>().having(
              (error) => error.message,
              'message',
              allOf(
                contains('litert_lm_engine_settings_set_selected_signatures'),
                contains('v0.20.0+'),
              ),
            ),
          ),
        );
        expect(engineAttempts(library), 0);
      },
    );
  });

  test(
    'service fresh capability and finish probes share staged selection without engines',
    () {
      final service = LiteRtLmService(
        runtimeClientFactory: () => createLiteRtLmSelectedServiceClient(
          libraryPath: paths['v1'],
          allowV1: true,
        ),
      );
      addTearDown(service.dispose);
      expect(service.reportsFinishReasons(), isTrue);
      expect(service.generationControls().penalties, isTrue);
      final library = DynamicLibrary.open(paths['v1']!);
      expect(
        library.lookupFunction<Int Function(), int Function()>(
          'fixture_live',
        )(),
        0,
      );
    },
  );

  test('staged discovery preserves legacy runtime and arities', () async {
    final client = createLiteRtLmSelectedRuntimeClient(
      libraryPath: paths['legacy'],
      allowV1: true,
    );
    expect(client.supportsAsrBridge, isFalse);
    await client.initialize(
      modelPath: 'unused',
      backend: 'cpu',
      speculativeDecoding: false,
    );
    client.dispose();
  });

  test('incomplete v1 refuses before any arity-bomb engine function', () async {
    final client = createLiteRtLmSelectedRuntimeClient(
      libraryPath: paths['missing'],
      allowV1: true,
    );
    await expectLater(
      client.initialize(modelPath: 'unused', backend: 'cpu'),
      throwsA(
        isA<LlamaUnsupportedException>().having(
          (error) => error.message,
          'required symbols',
          contains('missing required'),
        ),
      ),
    );
    client.dispose();
  });

  test(
    'public speech default admits the complete independent v1 ASR bridge',
    () async {
      final support = await createLiteRtLmSpeechToTextDriver().probeSupport(
        libraryPath: paths['v1'],
      );
      expect(support.isSupported, isTrue);
      expect(support.unsupportedReason, isNull);
    },
  );

  test(
    'same staged selector serves speech capability and receiving-isolate worker',
    () async {
      final driver = createLiteRtLmSpeechToTextDriverWithRuntime(_stagedSpeech);
      expect(
        (await driver.probeSupport(libraryPath: paths['v1'])).isSupported,
        isTrue,
      );
      final worker = await driver.start(
        LiteRtLmAsrRuntimeConfig.source(
          model: ModelSource.path('fixture.litertlm'),
          tokenizer: ModelSource.path('fixture.json'),
          modelPreset: LiteRtLmAsrModelPreset.moonshineTiny,
        ),
        libraryPath: paths['v1'],
      );
      final subscription = worker.updates.listen((_) {});
      try {
        expect(await worker.pushAudio(Float32List(4)), 4);
        expect(await worker.finish(), contains('final café'));
      } finally {
        await worker.dispose();
        await subscription.cancel();
      }
    },
  );

  test(
    'macOS 13 speech probe and receiving-isolate worker refuse before dlopen',
    () async {
      if (!Platform.isMacOS) return;
      final driver = createLiteRtLmSpeechToTextDriverWithRuntime(
        _stagedOldMacSpeech,
      );
      for (final path in [null, '/not-a-runtime.dylib']) {
        final support = await driver.probeSupport(libraryPath: path);
        expect(support.isSupported, isFalse);
        expect(support.unsupportedReason, contains('macOS 14'));
        await expectLater(
          driver.start(
            LiteRtLmAsrRuntimeConfig.source(
              model: ModelSource.path('fixture.litertlm'),
              tokenizer: ModelSource.path('fixture.json'),
              modelPreset: LiteRtLmAsrModelPreset.moonshineTiny,
            ),
            libraryPath: path,
          ),
          throwsA(
            isA<LlamaSpeechException>().having(
              (error) => error.details,
              'floor before load',
              contains('macOS 14'),
            ),
          ),
        );
      }
    },
  );

  test('macOS 13 refuses packaged and explicit discovery before dlopen', () {
    if (!Platform.isMacOS) return;
    for (final path in [null, '/not-a-runtime.dylib']) {
      expect(
        () => createLiteRtLmSelectedRuntimeClient(
          libraryPath: path,
          allowV1: true,
          macOsVersion: 'Version 13.7',
          eager: true,
        ),
        throwsA(
          isA<LlamaUnsupportedException>().having(
            (error) => error.message,
            'floor before load',
            contains('macOS 14'),
          ),
        ),
      );
    }
  });

  group('deferred tools', () {
    final refused = throwsA(
      isA<LlamaUnsupportedException>().having(
        (e) => e.message,
        'message',
        allOf(
          contains('ToolDefinition.deferLoading'),
          contains('LlamaToolResultContent.toolReferences'),
          contains('unsupported by LiteRT-LM,'),
        ),
      ),
    );
    const plain = ToolDefinition(
      name: 'lookup',
      description: 'Lookup',
      parameters: [],
    );
    const deferred = ToolDefinition(
      name: 'lookup',
      description: 'Lookup',
      parameters: [],
      deferLoading: true,
    );
    final reference = const LlamaChatMessage.withContent(
      role: LlamaChatRole.tool,
      content: [
        LlamaToolResultContent(
          id: 'c0',
          name: 'search',
          result: null,
          toolReferences: ['lookup'],
        ),
      ],
    ).toJson();
    // The same message, with the part type spelled with a JSON escape.
    final escapedReference = jsonEncode(
      reference,
    ).replaceFirst('tool_reference', r'tool\u005freference');

    test('are refused before a library is opened', () {
      final client = LiteRtLmRuntimeClient(
        libraryPath: '${directory.path}/missing-runtime',
      );
      expect(
        () => client.createConversation(tools: [deferred.toJson()]),
        refused,
      );
      expect(
        () => client.createConversation(
          tools: [
            {...plain.toJson(), 'defer_loading': false},
          ],
        ),
        refused,
      );
      expect(() => client.createConversation(messages: [reference]), refused);
      expect(() => client.generateMessageJson(jsonEncode(reference)), refused);
      expect(() => client.generateMessageJson(escapedReference), refused);
      expect(() => client.renderMessageToString(reference), refused);
    });

    for (final abi in ['legacy', 'v1']) {
      test('are refused by the $abi client', () async {
        final client = LiteRtLmRuntimeClient(libraryPath: paths[abi]);
        addTearDown(client.dispose);
        await client.initialize(
          modelPath: 'fixture',
          backend: 'cpu',
          speculativeDecoding: false,
        );
        expect(
          () => client.createConversation(tools: [deferred.toJson()]),
          refused,
        );
        expect(() => client.createConversation(messages: [reference]), refused);
        expect(
          () => client.generateMessageJson(jsonEncode(reference)),
          refused,
        );
        expect(() => client.generateMessageJson(escapedReference), refused);
      });
    }

    test('never reach the legacy runtime, which takes plain tools', () async {
      final path = paths['legacy-tools']!;
      final client = LiteRtLmRuntimeClient(libraryPath: path);
      final library = DynamicLibrary.open(path);
      addTearDown(library.close);
      addTearDown(client.dispose);
      String recorded() => library
          .lookupFunction<Pointer<Utf8> Function(), Pointer<Utf8> Function()>(
            'fixture_recorded_tools',
          )()
          .toDartString();
      await client.initialize(
        modelPath: 'fixture',
        backend: 'cpu',
        speculativeDecoding: false,
      );
      client.createConversation(tools: [plain.toJson()]);
      expect(jsonDecode(recorded()), [plain.toJson()]);
      expect(
        () => client.createConversation(tools: [deferred.toJson()]),
        refused,
      );
      expect(jsonDecode(recorded()), [plain.toJson()]);
    });
  });
}
