@TestOn('vm')
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:llamadart/src/platform/io/native_diagnostics.dart';
import 'package:test/test.dart';

import '../../../support/dart_script_snapshot.dart';

String manifest(Map<String, Object> entries, {String abi = 'macos_arm64'}) =>
    jsonEncode({
      'format-version': [1, 0, 0],
      'native-assets': {abi: entries},
    });

void main() {
  const id = 'package:llamadart/llamadart';
  late final String doctorSnapshot;
  late final String packagesOption;
  setUpAll(() async {
    doctorSnapshot = await compileDartScript('bin/doctor_native.dart');
    final config = (await Isolate.packageConfig)!;
    packagesOption = '--packages=${config.toFilePath()}';
  });

  test(
    'only the CLI source and its package snapshot are eligible helper hosts',
    () {
      final root = Directory('fake_package').absolute.uri;
      final helper = root.resolve(
        'lib/src/platform/io/native_diagnostics_child.dart',
      );
      final config = root.resolve('.dart_tool/package_config.json');
      expect(
        isNativeDiagnosticCliInvocation(
          root.resolve('bin/doctor_native.dart'),
          config,
          helper,
        ),
        isTrue,
      );
      for (final entry in [
        root.resolve('bin/doctor.dart'),
        config.resolve('pub/bin/llamadart/doctor.dart-3.13.1.snapshot'),
      ]) {
        expect(isNativeDiagnosticCliInvocation(entry, config, helper), isTrue);
      }
      expect(
        isNativeDiagnosticCliInvocation(
          config.resolve(
            'pub/bin/llamadart/doctor_native.dart-3.13.1.snapshot',
          ),
          config,
          helper,
        ),
        isTrue,
      );
      for (final name in [
        'main.dart',
        'doctor_native.exe',
        'doctor_native.dart-3.13.1.snapshot',
      ]) {
        expect(
          isNativeDiagnosticCliInvocation(root.resolve(name), config, helper),
          isFalse,
        );
      }
      expect(
        isNativeDiagnosticCliInvocation(
          Uri.parse('https://invalid.test/main.dart'),
          config,
          helper,
        ),
        isFalse,
      );
    },
  );
  test(
    'native CLI help and invalid arguments retain narrow imports and fixed output',
    () async {
      Future<ProcessResult> cli(List<String> arguments) => Process.run(
        Platform.resolvedExecutable,
        ['--disable-dart-dev', packagesOption, doctorSnapshot, ...arguments],
      );
      final help = await cli(['--help']);
      expect(help.exitCode, 0);
      expect(help.stdout, contains('The child runs no hooks/network'));
      expect(help.stderr, isEmpty);
      for (final arguments in [
        <String>[],
        ['--runtime', 'PRIVATE_DIAGNOSTIC_TOKEN'],
        ['--runtime', 'llama_cpp', '--json', '--json'],
        ['--help', 'PRIVATE_DIAGNOSTIC_TOKEN'],
      ]) {
        final invalid = await cli(arguments);
        expect(invalid.exitCode, 64);
        expect(invalid.stdout, isEmpty);
        expect(
          invalid.stderr,
          'doctor_native: invalid arguments. Use --help.\n',
        );
      }
      for (final file in [
        'bin/doctor.dart',
        'bin/doctor_native.dart',
        'lib/src/platform/io/native_diagnostics.dart',
        'lib/src/platform/io/doctor_check_text.dart',
      ]) {
        final imports = File(file)
            .readAsLinesSync()
            .where((line) => line.startsWith('import '))
            .join('\n');
        expect(imports, isNot(contains('llamadart/llamadart.dart')));
        expect(imports, isNot(contains('/backends/')));
        expect(imports, isNot(contains('native_diagnostics_probe')));
      }
    },
  );
  test(
    'manifest selects exact ABI, fixed IDs and absolute declarations only',
    () {
      final source = manifest({
        id: ['absolute', File('DECLARED-v999.0.0/lib.dylib').absolute.path],
        'package:other/secret': ['absolute', File('OTHER').absolute.path],
      });
      final target = parseNativeDiagnosticManifest(
        source,
        'macos_arm64',
        'llama_cpp',
      )!;
      expect(target.primary, File('DECLARED-v999.0.0/lib.dylib').absolute.path);
      expect(target.companions, isEmpty);
      expect(
        parseNativeDiagnosticManifest(source, 'linux_x64', 'llama_cpp'),
        isNull,
      );
      expect(
        parseNativeDiagnosticManifest(
          source,
          'macos_arm64',
          'stable_diffusion',
        ),
        isNull,
      );
      expect(
        nativeDiagnosticObservation(
          'llama_cpp',
          'SURFACE_OBSERVED',
        )['loaded_release'],
        'unknown',
      );
      for (final entry in [
        ['relative', 'secret'],
        ['process', 'extra'],
        ['absolute', 'relative/path'],
        ['absolute', '/a', 'extra'],
      ]) {
        expect(
          () => parseNativeDiagnosticManifest(
            manifest({id: entry}),
            'macos_arm64',
            'llama_cpp',
          ),
          throwsFormatException,
        );
      }
    },
  );
  test('manifest forwards only GPU and CPU diagnostic backend modules', () {
    final files = {
      for (final name in [
        'cpu',
        'vulkan',
        'cuda',
        'rpc',
        'openvino',
        'hexagon',
      ])
        name: File('libggml-$name.so').absolute.path,
    };
    final target = parseNativeDiagnosticManifest(
      manifest({
        id: ['absolute', File('libllamadart.so').absolute.path],
        for (final MapEntry(:key, :value) in files.entries)
          'package:llamadart/ggml-$key': ['absolute', value],
      }, abi: 'linux_x64'),
      'linux_x64',
      'llama_cpp',
    )!;
    expect(target.backendFiles, {
      for (final backend in ['cpu', 'vulkan', 'cuda'])
        backend: [files[backend]],
    });
    expect(target.backends, containsAll(['rpc', 'openvino', 'hexagon']));
  });
  test('slot validator independently rejects opaque identifiers', () {
    for (final slot in [
      'deadbeef1234',
      'CUDA',
      'MTL1234567890',
      'adapter12',
      'Vulkan2/',
    ]) {
      expect(isNativeDiagnosticDeviceSlot(slot), isFalse, reason: slot);
    }
    for (final slot in [
      'CUDA0',
      'MTL3',
      'VulkanAdapter12',
      'OpenCL0',
      'GPUOpenCL',
      'BLAS',
    ]) {
      expect(isNativeDiagnosticDeviceSlot(slot), isTrue, reason: slot);
    }
  });

  test('device manifest includes the shipped Windows OpenBLAS sidecar', () {
    final target = parseNativeDiagnosticManifest(
      manifest({
        id: ['absolute', File('llama.dll').absolute.path],
        'package:llamadart/llamadart_wrapper': [
          'absolute',
          File('llamadart.dll').absolute.path,
        ],
        'package:llamadart/openblas': [
          'absolute',
          File('openblas.dll').absolute.path,
        ],
        'package:llamadart/ggml-blas': [
          'absolute',
          File('ggml-blas.dll').absolute.path,
        ],
      }, abi: 'windows_x64'),
      'windows_x64',
      'llama_cpp',
    )!;
    expect(
      target.backendDependencies['openblas'],
      File('openblas.dll').absolute.path,
    );
  });

  test('device IPC rejects unbounded and private fields', () {
    Map<String, Object?> deviceEffects({
      Map<String, Object?> device = const {},
      Map<String, Object?> probe = const {},
    }) {
      return {
        'gpu_usability': 'available',
        'device_probe': {
          'status': 'checked',
          'available_backends': ['cpu', 'metal'],
          'default_selection': {
            'backends': ['metal'],
            'devices': ['MTL0'],
            'reason': null,
            'model_dependent': true,
          },
          'gpu_reason': null,
          'backend_failures': [],
          'env_filters_set': [],
          'devices': [
            {
              'backend': 'metal',
              'slot': 'MTL0',
              'name': 'Apple M4 Max',
              'type': 'gpu',
              'usable': true,
              'selected_by_default': true,
              'reason': null,
              'memory_total_bytes': 1024,
              'memory_free_bytes': 512,
              'vulkan_api_version': null,
              'vulkan_loader_version': null,
              ...device,
            },
          ],
          ...probe,
        },
      };
    }

    expect(isNativeDiagnosticDetails(deviceEffects()), isTrue);
    Map<String, Object?> unselectedSlot(String slot) => deviceEffects(
      device: {'slot': slot, 'selected_by_default': false},
      probe: {
        'default_selection': {
          'backends': ['cpu'],
          'devices': <String>[],
          'reason': null,
          'model_dependent': false,
        },
      },
    );
    expect(isNativeDiagnosticDetails(unselectedSlot('MTL0')), isTrue);
    expect(
      isNativeDiagnosticDetails(unselectedSlot('private.example')),
      isFalse,
    );

    for (final fields in [
      {'name': '/private/device'},
      {'name': 'https://private.example'},
      {'name': '550e8400-e29b-41d4-a716-446655440000'},
      {'name': 'deadbeef0123456789'},
      {'slot': 'RPC[10.0.0.1:50052]'},
      {'slot': '../evil'},
      {'memory_free_bytes': -1},
      {'memory_total_bytes': 1 << 51},
      {'vulkan_api_version': '1.3.17'},
      {'reason': 'secret'},
      {'device_id': 'secret'},
      {'selected_by_default': false},
      {'slot': 'deadbeef1234'},
    ]) {
      expect(
        isNativeDiagnosticDetails(deviceEffects(device: fields)),
        isFalse,
        reason: '$fields',
      );
    }
    for (final fields in [
      {'extra': true},
      {'gpu_reason': 'secret'},
      {
        'env_filters_set': ['HOME'],
      },
      {'devices': List.filled(33, {})},
    ]) {
      expect(
        isNativeDiagnosticDetails(deviceEffects(probe: fields)),
        isFalse,
        reason: '$fields',
      );
    }
  });
  test(
    'manifest rejects duplicates, future versions, malformed and oversized data',
    () {
      for (final source in [
        '{}',
        '{"format-version":[2,0,0],"native-assets":{}}',
        '{"format-version":[9,0,0],"format-version":[1,0,0],"native-assets":{}}',
        'PRIVATE_DIAGNOSTIC_TOKEN',
        'x' * (256 * 1024 + 1),
      ]) {
        expect(
          () =>
              parseNativeDiagnosticManifest(source, 'macos_arm64', 'llama_cpp'),
          throwsFormatException,
        );
      }
    },
  );
  test(
    'LiteRT uses actual platform asset IDs and only fixed companion IDs',
    () {
      final target = parseNativeDiagnosticManifest(
        manifest({
          'package:llamadart/litert_lm_libLiteRtLm': [
            'absolute',
            File('primary').absolute.path,
          ],
          'package:llamadart/litert_lm_libLiteRt': [
            'absolute',
            File('companion').absolute.path,
          ],
          'package:llamadart/litert_lm_PRIVATE': ['absolute', '/never-open'],
        }),
        'macos_arm64',
        'litert_lm',
      )!;
      expect(target.primary, File('primary').absolute.path);
      expect(target.companions, [File('companion').absolute.path]);
      expect(
        () => parseNativeDiagnosticManifest(
          manifest({
            id: ['absolute', File('core').absolute.path],
          }, abi: 'windows_x64'),
          'windows_x64',
          'llama_cpp',
        ),
        throwsFormatException,
      );
    },
  );
  for (final owner in ['stable_diffusion_', '', 'litert_lm_']) {
    test(
      'Windows SD diagnostics preload companions from asset prefix "$owner"',
      () {
        List<String> asset(String filename) => [
          'absolute',
          File(filename).absolute.path,
        ];
        const dlls = [
          'vcruntime140',
          'vcruntime140_1',
          'msvcp140',
          'msvcp140_codecvt_ids',
        ];
        final entries = {
          'package:llamadart/stable_diffusion': asset('stable-diffusion.dll'),
          for (final dll in dlls.reversed)
            'package:llamadart/$owner$dll': asset('$owner$dll.dll'),
          if (owner != 'litert_lm_')
            'package:llamadart/litert_lm_msvcp140': asset('fallback.dll'),
        };
        final target = parseNativeDiagnosticManifest(
          manifest(entries, abi: 'windows_x64'),
          'windows_x64',
          'stable_diffusion',
        )!;
        expect(target.companions, [
          for (final dll in dlls) File('$owner$dll.dll').absolute.path,
        ]);
        expect(
          parseNativeDiagnosticManifest(
            manifest(entries),
            'macos_arm64',
            'stable_diffusion',
          )!.companions,
          isEmpty,
        );
      },
    );
  }

  test(
    'manifest inventories core companions and backend modules without loading them',
    () {
      const prefix = 'package:llamadart/';
      const vc = ['vcruntime140', 'vcruntime140_1', 'msvcp140'];
      const core = ['ggml-base', 'ggml'];
      const postPrimary = ['llama-common', 'mtmd'];
      for (final abi in ['windows_x64', 'linux_x64']) {
        final windows = abi.startsWith('windows');
        final names = [
          'llamadart',
          if (windows) 'llamadart_wrapper',
          if (windows) ...vc,
          if (windows) 'vcomp140',
          ...core,
          ...postPrimary,
          'ggml-cpu',
          'ggml-vulkan',
        ];
        final target = parseNativeDiagnosticManifest(
          manifest({
            for (final name in names)
              '$prefix$name': ['absolute', File(name).absolute.path],
          }, abi: abi),
          abi,
          'llama_cpp',
        )!;
        expect(
          target.companions.map((file) => File(file).uri.pathSegments.last),
          [
            if (windows) ...vc,
            if (windows) 'vcomp140',
            ...core,
            if (!windows) ...postPrimary,
          ],
        );
        expect(
          target.wrapperCompanions.map(
            (file) => File(file).uri.pathSegments.last,
          ),
          windows ? postPrimary : isEmpty,
        );
        expect(target.backends, ['cpu', 'vulkan']);
        expect(
          isNativeDiagnosticDetails({
            'emitted_assets': {
              'core': target.files.keys.toList(),
              'backends': target.backends,
              'missing_files': [if (windows) 'vcomp140'],
            },
          }),
          isTrue,
        );
      }

      final liteRt = parseNativeDiagnosticManifest(
        manifest({
          for (final name in [
            'litert_lm_LiteRtLm',
            'litert_lm_dxcompiler',
            'litert_lm_dxil',
            'vcruntime140',
          ])
            '$prefix$name': ['absolute', File(name).absolute.path],
        }, abi: 'windows_x64'),
        'windows_x64',
        'litert_lm',
      )!;
      expect(
        liteRt.companions.map((file) => File(file).uri.pathSegments.last),
        ['vcruntime140', 'litert_lm_dxil', 'litert_lm_dxcompiler'],
      );
    },
  );

  test('SwiftPM process declarations are observed without a file load', () {
    final target = parseNativeDiagnosticManifest(
      manifest({
        id: ['process'],
      }),
      'macos_arm64',
      'llama_cpp',
    );
    expect(target?.linkedInProcess, isTrue);
    expect(target?.companions, isEmpty);
  });

  test('text report names the checked target source', () {
    final manifestProbe = nativeDiagnosticObservation(
      'litert_lm',
      'ASSET_NOT_DECLARED',
    );
    final manifestReport = nativeDiagnosticTextReport(
      manifestProbe,
      overridesSet: false,
    );
    expect(
      manifestReport,
      contains('Source: local manifest declaration; direct file loading only.'),
    );
    expect(manifestReport, isNot(contains('OVERRIDES_MAY_DIFFER')));
    expect(manifestReport, contains(manifestProbe['remediation'] as String));
    final cacheReport = nativeDiagnosticTextReport(
      nativeDiagnosticObservation(
        'litert_lm',
        'SURFACE_OBSERVED',
        phase: 'complete',
        marker: 'callback_v2_finish_v1',
        source: 'build_hook_cache',
      ),
      overridesSet: true,
    );
    expect(
      cacheReport,
      contains('Source: build hook cache; direct file loading only.'),
    );
    expect(cacheReport, isNot(contains('local manifest')));
    expect(cacheReport, contains('OVERRIDES_MAY_DIFFER'));
  });
  test(
    'bounded regular reads reject overflow and arbitrary IPC input',
    () async {
      expect(
        () => decodeNativeDiagnosticJson('{"a":1,"a":1}'),
        throwsFormatException,
      );
      final dir = await Directory.systemTemp.createTemp('diagnostic_read_');
      addTearDown(() => dir.delete(recursive: true));
      final file = File('${dir.path}/bounded');
      await file.writeAsString('abc');
      expect(readNativeDiagnosticFile(file, 3), 'abc');
      expect(() => readNativeDiagnosticFile(file, 2), throwsFormatException);
    },
  );
  group('isolated child owner', () {
    late Directory dir;
    late Uri config;
    late final Uri childScript;
    late final Uri realChild;
    setUpAll(() async {
      childScript = Uri.file(
        await compileDartScript(
          'test/fixtures/native_diagnostics_fake_child.dart',
        ),
      );
      realChild = Uri.file(
        await compileDartScript(
          'lib/src/platform/io/native_diagnostics_child.dart',
        ),
      );
    });
    setUp(() async {
      dir = await Directory.systemTemp.createTemp('diagnostic_owner_');
      config = File('${dir.path}/package_config.json').uri;
      await File.fromUri(config).writeAsString('{}');
      await File('${dir.path}/native_assets.yaml').writeAsString(
        manifest({
          id: ['absolute', File('DECLARED').absolute.path],
        }),
      );
    });
    tearDown(() => dir.delete(recursive: true));
    Future<Map<String, Object?>> run(
      String mode, {
      String runtime = 'llama_cpp',
      Duration startupTimeout = const Duration(seconds: 5),
      Duration timeout = const Duration(seconds: 10),
      bool probeDevices = false,
      Completer<void>? cancellation,
      void Function(Process)? onLaunch,
    }) async {
      return runNativeDiagnostic(
        runtime,
        packageConfig: config,
        childScript: childScript,
        abi: 'macos_arm64',
        startupTimeout: startupTimeout,
        timeout: timeout,
        probeDevices: probeDevices,
        cancellation: cancellation,
        start: (executable, arguments) async {
          final child = await Process.start(executable, [
            '--disable-dart-dev',
            packagesOption,
            childScript.toFilePath(),
            mode,
          ]);
          onLaunch?.call(child);
          return child;
        },
      );
    }

    test(
      'success accepts only bounded surface observations and discards native output',
      () async {
        for (final mode in ['success', 'flood']) {
          final result = await run(mode);
          expect(result['code'], 'SURFACE_OBSERVED');
          expect(result['loaded_release'], 'unknown');
          expect(result['production_loader'], 'not_checked');
          expect(result['gpu_usability'], 'not_checked');
          expect(result['target_source'], 'local_manifest_declaration');
          expect(result['loader_strategy'], 'direct_declared_files');
          expect(jsonEncode(result), isNot(contains('PRIVATE')));
        }
      },
    );
    test(
      'accepts opted-in device IPC and rejects private or unsolicited results',
      () async {
        final valid = await run('devices-success', probeDevices: true);
        expect(valid['selected_gpu'], 'MTL0');
        final private = await run('devices-private', probeDevices: true);
        expect(private['code'], 'CHILD_FAILED');
        expect(jsonEncode(private), isNot(contains('PRIVATE_DEVICE_CANARY')));
        expect((await run('devices-success'))['code'], 'CHILD_FAILED');
      },
    );
    test('rejects a hook-cache source on a declaration-phase result', () async {
      final control = await run('undeclared', runtime: 'litert_lm');
      expect(control['code'], 'ASSET_NOT_DECLARED');
      final result = await run('undeclared-hook-cache', runtime: 'litert_lm');
      expect(result['code'], 'CHILD_PROTOCOL_INVALID');
    });
    test('reports a macOS LiteRT-LM hook-cache target as its source', () async {
      final result = await run('hook-cache', runtime: 'litert_lm');
      expect(result['code'], 'SURFACE_OBSERVED');
      expect(result['abi_marker'], 'callback_v2_finish_v1');
      expect(result['target_source'], 'build_hook_cache');
      expect(result['loader_strategy'], 'direct_hook_cache_files');
      expect(result['loaded_release'], 'unknown');
      expect(result['production_loader'], 'not_checked');
    });
    for (final mode in [
      'stdout-only',
      'misplaced-start',
      'malformed',
      'oversized',
      'duplicate',
      'extra',
      'unsafe-dependency',
      'unsafe-identity',
      'unsafe-os-error',
      'unsafe-version',
      'unsafe-core',
      'unsafe-backends',
      'unsafe-missing-files',
      'non-admitted',
      'wrong-nonce',
      'wrong-runtime',
      'inconsistent',
      'unknown-source',
      'hook-cache',
    ]) {
      test('rejects $mode without exposing child-controlled strings', () async {
        final result = await run(mode);
        expect(
          result['code'],
          (mode == 'extra' || mode.startsWith('unsafe-'))
              ? 'CHILD_FAILED'
              : 'CHILD_PROTOCOL_INVALID',
        );
        expect(jsonEncode(result), isNot(contains('username_canary')));
        expect(jsonEncode(result), isNot(contains('PRIVATE')));
        expect(jsonEncode(result), isNot(contains('private-user')));
      });
    }
    test(
      'reports an unavailable temp root separately from an invalid CLI host',
      () async {
        final result = await IOOverrides.runZoned(
          () => run('success'),
          getSystemTempDirectory: () =>
              Directory('${dir.path}/private-missing'),
        );
        expect(result['code'], 'PROBE_TEMP_UNAVAILABLE');
        expect(jsonEncode(result), isNot(contains('private-missing')));
      },
    );
    test('an already cancelled check never starts a child', () async {
      final cancellation = Completer<void>()..complete();
      await expectLater(
        runNativeDiagnostic(
          'llama_cpp',
          packageConfig: config,
          childScript: childScript,
          cancellation: cancellation,
          start: (_, _) => fail('Started a child after cancellation'),
        ),
        throwsA(isA<NativeDiagnosticInterrupted>()),
      );
    });
    test('reports child failure with only the last fixed phase', () async {
      expect((await run('fail'))['phase'], 'declaration');
      final result = await run('phase-fail');
      expect(result['code'], 'CHILD_FAILED');
      expect(result['phase'], 'open');
    });
    test(
      'device probe defaults to 90 seconds to start and 20 to check',
      () async {
        final waits = <Duration>[];
        final result = await runZoned(
          () => runNativeDiagnostic(
            'llama_cpp',
            packageConfig: config,
            childScript: childScript,
            probeDevices: true,
            start: (executable, _) => Process.start(executable, [
              '--disable-dart-dev',
              packagesOption,
              childScript.toFilePath(),
              'hang',
            ]),
          ),
          zoneSpecification: ZoneSpecification(
            createTimer: (self, parent, zone, duration, callback) {
              if (duration > const Duration(seconds: 5)) {
                waits.add(duration);
                final shortened = waits.length <= 2
                    ? const Duration(seconds: 3)
                    : const Duration(milliseconds: 100);
                return parent.createTimer(zone, shortened, callback);
              }
              return parent.createTimer(zone, duration, callback);
            },
          ),
        );
        expect(result['code'], 'PROBE_TIMEOUT');
        expect(result['phase'], 'open');
        expect(
          waits.map((duration) => (duration.inMilliseconds / 1000).ceil()),
          [90, 90, 20],
        );
      },
    );

    test('slow startup does not use up the native deadline', () async {
      final result = await run(
        'slow-start',
        timeout: const Duration(milliseconds: 350),
      );
      expect(result['code'], 'SURFACE_OBSERVED');
    });
    test('reports a startup timeout with advice to retry', () async {
      final elapsed = Stopwatch()..start();
      final result = await run(
        'never-starts',
        startupTimeout: const Duration(milliseconds: 350),
      );
      expect(result['code'], 'PROBE_TIMEOUT');
      expect(result['phase'], 'not_started');
      expect(result['remediation'], contains('This computer may be busy'));
      expect(elapsed.elapsed, lessThan(const Duration(seconds: 3)));
    });
    test('cancellation during startup kills and cleans up the child', () async {
      final cancellation = Completer<void>();
      final privateTemp = Directory.systemTemp.createTempSync(
        'diagnostic_cancel_',
      );
      addTearDown(() => privateTemp.deleteSync(recursive: true));
      late Process child;
      final result = IOOverrides.runZoned(
        () => run(
          'never-starts',
          cancellation: cancellation,
          onLaunch: (launched) {
            child = launched;
            Timer(const Duration(milliseconds: 200), cancellation.complete);
          },
        ),
        getSystemTempDirectory: () => privateTemp,
      );
      await expectLater(result, throwsA(isA<NativeDiagnosticInterrupted>()));
      expect(
        await child.exitCode.timeout(const Duration(seconds: 2)),
        isNot(0),
      );
      expect(privateTemp.listSync(), isEmpty);
    });
    test('a native hang times out at the native deadline', () async {
      final privateTemp = Directory.systemTemp.createTempSync(
        'diagnostic_cleanup_',
      );
      addTearDown(() => privateTemp.deleteSync(recursive: true));
      final elapsed = Stopwatch()..start();
      final result = await IOOverrides.runZoned(
        () => run('hang', timeout: const Duration(milliseconds: 350)),
        getSystemTempDirectory: () => privateTemp,
      );
      expect(result['code'], 'PROBE_TIMEOUT');
      expect(result['phase'], 'open');
      expect(elapsed.elapsed, lessThan(const Duration(seconds: 3)));
      expect(privateTemp.listSync(), isEmpty);
    });
    test('each runtime announces its check before starting it', () async {
      final events = <String>[];
      await runAllNativeDiagnostics(
        probeDevices: true,
        onStart: (runtime) => events.add('start $runtime'),
        check: (runtime, {cancellation, probeDevices = false, timeout}) async {
          events.add('check $runtime');
          return nativeDiagnosticObservation(runtime, 'ASSET_NOT_DECLARED');
        },
      );
      expect(events, [
        for (final runtime in nativeDiagnosticRuntimes) ...[
          'start $runtime',
          'check $runtime',
        ],
      ]);
    });

    test(
      'batch passes the 15 second native deadline only for plain checks',
      () async {
        for (final devices in [false, true]) {
          await runAllNativeDiagnostics(
            runtime: 'llama_cpp',
            probeDevices: devices,
            check:
                (runtime, {cancellation, probeDevices = false, timeout}) async {
                  expect(probeDevices, devices);
                  expect(timeout, devices ? null : const Duration(seconds: 15));
                  return nativeDiagnosticObservation(
                    runtime,
                    'ASSET_NOT_DECLARED',
                  );
                },
          );
        }
      },
    );

    test('batch stops before the next runtime when interrupted', () async {
      final cancellation = Completer<void>();
      final started = <String>[];
      await expectLater(
        runAllNativeDiagnostics(
          cancellation: cancellation,
          onStart: started.add,
          check:
              (runtime, {cancellation, probeDevices = false, timeout}) async {
                if (cancellation?.isCompleted == false) {
                  cancellation!.complete();
                }
                return nativeDiagnosticObservation(
                  runtime,
                  'ASSET_NOT_DECLARED',
                );
              },
        ),
        throwsA(isA<NativeDiagnosticInterrupted>()),
      );
      expect(started, ['llama_cpp']);
    });

    test('keeps sibling results after child failure and timeout', () async {
      final privateTemp = Directory.systemTemp.createTempSync(
        'diagnostic_batch_',
      );
      addTearDown(() => privateTemp.deleteSync(recursive: true));
      final results = await IOOverrides.runZoned(
        () => runAllNativeDiagnostics(
          check: (runtime, {cancellation, probeDevices = false, timeout}) =>
              switch (runtime) {
                'llama_cpp' => run('phase-fail'),
                'litert_lm' => run(
                  'hang',
                  runtime: runtime,
                  timeout: const Duration(milliseconds: 350),
                ),
                _ => run('stable-diffusion-success', runtime: runtime),
              },
        ),
        getSystemTempDirectory: () => privateTemp,
      );
      expect(
        results.map((value) => value['runtime']),
        nativeDiagnosticRuntimes.toList(),
      );
      expect(results.map((value) => value['code']), [
        'CHILD_FAILED',
        'PROBE_TIMEOUT',
        'SURFACE_OBSERVED',
      ]);
      expect(privateTemp.listSync(), isEmpty);
    });
    test(
      'absence is metadata-only; regular declarations are parsed in the child',
      () async {
        var starts = 0;
        Future<Map<String, Object?>> check() => runNativeDiagnostic(
          'llama_cpp',
          packageConfig: config,
          childScript: realChild,
          abi: 'macos_arm64',
          start: (executable, _) {
            starts++;
            return Process.start(executable, [
              '--disable-dart-dev',
              packagesOption,
              realChild.toFilePath(),
            ]);
          },
        );
        await File('${dir.path}/native_assets.yaml').delete();
        expect((await check())['code'], 'ASSET_DECLARATION_UNAVAILABLE');
        expect(starts, 0);
        await File('${dir.path}/native_assets.yaml').writeAsString('{}');
        expect((await check())['code'], 'ASSET_DECLARATION_INVALID');
        await File('${dir.path}/native_assets.yaml').writeAsString(
          manifest({
            id: ['absolute', File('OTHER').absolute.path],
          }, abi: 'linux_x64'),
        );
        expect((await check())['code'], 'ASSET_NOT_DECLARED');
        expect(starts, 2);
      },
    );
    test(
      'bounded startup failure exposes no command or environment values',
      () async {
        final result = await runNativeDiagnostic(
          'llama_cpp',
          packageConfig: config,
          childScript: childScript,
          abi: 'macos_arm64',
          start: (_, _) =>
              throw StateError('/Users/private-user/PRIVATE_DIAGNOSTIC_TOKEN'),
        );
        expect(result['code'], 'PROBE_HOST_UNAVAILABLE');
        expect(jsonEncode(result), isNot(contains('PRIVATE')));
        final timedOut = await runNativeDiagnostic(
          'llama_cpp',
          packageConfig: config,
          childScript: childScript,
          abi: 'macos_arm64',
          startupTimeout: const Duration(milliseconds: 20),
          start: (_, _) => Completer<Process>().future,
        );
        expect(timedOut['code'], 'PROBE_TIMEOUT');
      },
    );
    test(
      'a process arriving after the startup deadline is killed and reaped',
      () async {
        final available = Completer<Process>();
        final result = await runNativeDiagnostic(
          'llama_cpp',
          packageConfig: config,
          childScript: childScript,
          abi: 'macos_arm64',
          startupTimeout: const Duration(milliseconds: 50),
          start: (executable, _) async {
            final process = await Process.start(executable, [
              '--disable-dart-dev',
              packagesOption,
              childScript.toFilePath(),
              'hang',
            ]);
            available.complete(process);
            await Future<void>.delayed(const Duration(milliseconds: 350));
            return process;
          },
        );
        final process = await available.future.timeout(
          const Duration(seconds: 2),
        );
        try {
          expect(result['code'], 'PROBE_TIMEOUT');
          expect(
            await process.exitCode.timeout(const Duration(seconds: 3)),
            isNot(0),
          );
        } finally {
          process.kill(ProcessSignal.sigkill);
          await process.exitCode.timeout(const Duration(seconds: 2));
        }
      },
    );
  });
}
