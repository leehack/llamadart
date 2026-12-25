@TestOn('vm && (mac-os || linux)')
@Tags(['local-only'])
library;

import 'dart:async';
import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:isolate';

import 'package:llamadart/src/backends/llama_cpp/runtime_admission.dart';
import 'package:llamadart/src/hook/native_release_pins.dart';
import 'package:llamadart/src/platform/io/native_diagnostics.dart';
import 'package:llamadart/src/platform/io/native_diagnostics_devices_probe.dart';
import 'package:llamadart/src/platform/io/native_diagnostics_probe.dart';
import 'package:test/test.dart';

void main() {
  late Directory scratch;
  late Uri config;
  late Uri child;
  setUp(() async {
    scratch = await Directory.systemTemp.createTemp(
      'native_diagnostic_artifact_',
    );
    config = File('${scratch.path}/package_config.json').uri;
    await File.fromUri(config).writeAsString('{}');
    child = File(
      'lib/src/platform/io/native_diagnostics_child.dart',
    ).absolute.uri;
  });
  tearDown(() => scratch.delete(recursive: true));

  Future<Map<String, Object?>> probe(
    String runtime,
    NativeDiagnosticTarget target, {
    Duration timeout = const Duration(seconds: 20),
    bool probeDevices = false,
  }) async {
    final id = switch (runtime) {
      'llama_cpp' => 'llamadart',
      'stable_diffusion' => 'stable_diffusion',
      _ => Platform.isMacOS ? 'litert_lm_libLiteRtLm' : 'litert_lm_LiteRtLm',
    };
    await File('${scratch.path}/native_assets.yaml').writeAsString(
      jsonEncode({
        'format-version': [1, 0, 0],
        'native-assets': {
          Abi.current().toString(): {
            'package:llamadart/$id': ['absolute', target.primary],
          },
        },
      }),
    );
    final packageConfig = (await Isolate.packageConfig)!;
    return runNativeDiagnostic(
      runtime,
      packageConfig: config,
      childScript: child,
      timeout: timeout,
      probeDevices: probeDevices,
      start: (executable, _) => Process.start(executable, [
        '--disable-dart-dev',
        '--packages=${packageConfig.toFilePath()}',
        child.toFilePath(),
      ]),
    );
  }

  Future<String> compileProbe(String define) async {
    final file =
        '${scratch.path}/$define${Platform.isMacOS ? '.dylib' : '.so'}';
    final compiler = await Process.run('cc', [
      Platform.isMacOS ? '-dynamiclib' : '-shared',
      '-fPIC',
      '-D$define',
      '-DPROBE_ADMITTED_COMMIT="$admittedLlamaCppCommit"',
      'test/fixtures/native_diagnostics_runtime.c',
      '-o',
      file,
    ]);
    expect(compiler.exitCode, 0, reason: '${compiler.stderr}');
    return file;
  }

  test(
    'caller passes both ggml core and base handles to device diagnostics',
    () async {
      final wrapper = await compileProbe('PROBE_SPLIT_PRIMARY');
      final ggml = await compileProbe('PROBE_GGML_CORE');
      final base = await compileProbe('PROBE_GGML_BASE');
      final result = probeNativeDiagnostic(
        'llama_cpp',
        NativeDiagnosticTarget(
          wrapper,
          wrapper,
          [base, ggml],
          files: {'llamadart': wrapper, 'ggml-base': base, 'ggml': ggml},
        ),
        probeDevices: true,
      );
      expect(result['code'], 'SURFACE_OBSERVED');
      expect(
        result['device_probe'],
        allOf(
          containsPair('status', 'checked'),
          containsPair('devices', [containsPair('slot', 'CUDA0')]),
        ),
      );
    },
  );

  test('a CUDA loader error only names a confirmed missing driver', () async {
    final file = await compileProbe('PROBE_GGML_CORE');
    final base = await compileProbe('PROBE_GGML_BASE');
    for (final (error, code, dependency) in [
      (
        'libcuda.so.1: cannot open shared object file: No such file or directory',
        'CUDA_RUNTIME_MISSING',
        'libcuda.so.1',
      ),
      (
        'libother.so: cannot open shared object file: No such file or directory',
        'BACKEND_MODULE_LOAD_FAILED',
        null,
      ),
      (
        'libcuda.so.1: failed to map segment from shared object',
        'BACKEND_MODULE_LOAD_FAILED',
        null,
      ),
    ]) {
      final result = probeNativeDiagnosticDevices(
        'llama_cpp',
        NativeDiagnosticTarget(
          file,
          file,
          const [],
          backendFiles: {
            'cuda': [file],
          },
        ),
        Abi.linuxX64,
        primary: null,
        wrapper: null,
        ggmlCore: DynamicLibrary.open(file),
        ggmlBase: DynamicLibrary.open(base),
        openLibrary: (name) {
          if (name == 'libcuda.so.1') throw ArgumentError(error);
          expect(name, file);
          return DynamicLibrary.open(file);
        },
        compiledBackends: [],
      );
      expect(
        result['device_probe'],
        containsPair('backend_failures', [
          {'backend': 'cuda', 'code': code, 'missing_dependency': dependency},
        ]),
      );
    }
  });

  test('Vulkan enumeration retries without physical IDs', () async {
    final file = await compileProbe('PROBE_VULKAN_RETRY');
    final result = probeNativeDiagnosticDevices(
      'litert_lm',
      NativeDiagnosticTarget(file, file, const []),
      Abi.linuxX64,
      primary: null,
      wrapper: null,
      ggmlCore: null,
      openLibrary: (_) => DynamicLibrary.open(file),
      compiledBackends: [],
    );
    expect(result['gpu_usability'], 'available');
    expect(
      result['device_probe'],
      allOf(
        containsPair('status', 'checked'),
        containsPair('devices', [containsPair('name', 'NVIDIA L4')]),
      ),
    );
  });

  for (final (define, code) in [
    ('', 'SURFACE_OBSERVED'),
    ('PROBE_MISSING_SYMBOL', 'SYMBOL_MISSING'),
    ('PROBE_ABI=999', 'ABI_UNKNOWN'),
    ('PROBE_WRONG_COMMIT', 'IDENTITY_NOT_ADMITTED'),
    ('PROBE_ABORT', 'CHILD_FAILED'),
    ('PROBE_HANG', 'PROBE_TIMEOUT'),
  ]) {
    test('real child contains fake native library $define', () async {
      final file = '${scratch.path}/fake${Platform.isMacOS ? '.dylib' : '.so'}';
      final compiler = await Process.run('cc', [
        Platform.isMacOS ? '-dynamiclib' : '-shared',
        '-fPIC',
        if (define.isNotEmpty) '-D$define',
        '-DPROBE_ADMITTED_COMMIT="$admittedLlamaCppCommit"',
        'test/fixtures/native_diagnostics_runtime.c',
        '-o',
        file,
      ]);
      expect(compiler.exitCode, 0, reason: '${compiler.stderr}');
      final result = await probe(
        'llama_cpp',
        NativeDiagnosticTarget(file, file, const []),
        timeout: Duration(seconds: define == 'PROBE_HANG' ? 2 : 20),
      );
      expect(result['code'], code);
      expect(jsonEncode(result), isNot(contains('PRIVATE_DIAGNOSTIC_TOKEN')));
      expect(jsonEncode(result), isNot(contains('private-user')));
      expect(result['loaded_release'], 'unknown');
      if (define == 'PROBE_ABORT') expect(result['phase'], 'open');
    });
  }

  test(
    'device child flushes a usable result before skipping native exit handlers',
    () async {
      final file = '${scratch.path}/exit${Platform.isMacOS ? '.dylib' : '.so'}';
      final compiler = await Process.run('cc', [
        Platform.isMacOS ? '-dynamiclib' : '-shared',
        '-fPIC',
        '-DPROBE_EXIT_ABORT',
        '-DPROBE_ADMITTED_COMMIT="$admittedLlamaCppCommit"',
        'test/fixtures/native_diagnostics_runtime.c',
        '-o',
        file,
      ]);
      expect(compiler.exitCode, 0, reason: '${compiler.stderr}');
      final result = await probe(
        'llama_cpp',
        NativeDiagnosticTarget(file, file, []),
        probeDevices: true,
      );
      expect(result['code'], 'SURFACE_OBSERVED');
      expect(result['phase'], 'complete');
      expect(result['device_probe'], containsPair('status', 'checked'));
    },
  );

  test(
    'device child returns nonzero if result.json cannot be written',
    () async {
      final sandbox = await scratch.createTemp('llamadart_native_diagnostic_');
      final output = await Directory('${sandbox.path}/result.json').create();
      final packages = Isolate.packageConfigSync!;
      final process = await Process.start(Platform.resolvedExecutable, [
        '--disable-dart-dev',
        '--packages=${packages.toFilePath()}',
        child.toFilePath(),
      ]);
      final stdout = process.stdout.drain<void>();
      final stderr = process.stderr.drain<void>();
      process.stdin.writeln(
        jsonEncode({
          'runtime': 'llama_cpp',
          'nonce': '0' * 48,
          'output': output.path,
          'phase': '${sandbox.path}/phase',
          'manifest': '${scratch.path}/absent.yaml',
          'abi': Abi.current().toString(),
          'probe_devices': true,
        }),
      );
      await process.stdin.close();
      expect(await process.exitCode, isNot(0));
      await Future.wait([stdout, stderr]);
      expect(await output.list().isEmpty, isTrue);
    },
  );
  for (final (define, code) in [
    ('PROBE_DEVICES_ABORT', 'CHILD_FAILED'),
    ('PROBE_DEVICES_HANG', 'PROBE_TIMEOUT'),
  ]) {
    test('real child contains $define during device enumeration', () async {
      final file = '${scratch.path}/fake${Platform.isMacOS ? '.dylib' : '.so'}';
      final compiler = await Process.run('cc', [
        Platform.isMacOS ? '-dynamiclib' : '-shared',
        '-fPIC',
        '-D$define',
        '-DPROBE_ADMITTED_COMMIT="$admittedLlamaCppCommit"',
        'test/fixtures/native_diagnostics_runtime.c',
        '-o',
        file,
      ]);
      expect(compiler.exitCode, 0, reason: '${compiler.stderr}');
      final result = await probe(
        'llama_cpp',
        NativeDiagnosticTarget(file, file, const []),
        timeout: Duration(seconds: define.endsWith('HANG') ? 5 : 20),
        probeDevices: true,
      );
      expect(result['code'], code);
      expect(result['phase'], 'devices');
      expect(jsonEncode(result), isNot(contains('PRIVATE_DIAGNOSTIC_TOKEN')));
      expect(
        Directory.systemTemp.listSync().where(
          (entry) => entry.path
              .split('/')
              .last
              .startsWith('llamadart_native_diagnostic_'),
        ),
        isEmpty,
      );
    });
  }
  for (final (signal, expectedExit) in [
    (ProcessSignal.sigint, 130),
    (ProcessSignal.sigterm, 143),
  ]) {
    test('doctor --check cancels its native child on ${signal.name}', () async {
      final library = File(
        '${scratch.path}/hung${Platform.isMacOS ? '.dylib' : '.so'}',
      );
      final compiler = await Process.run('cc', [
        Platform.isMacOS ? '-dynamiclib' : '-shared',
        '-fPIC',
        '-DPROBE_HANG',
        '-DPROBE_ADMITTED_COMMIT="$admittedLlamaCppCommit"',
        'test/fixtures/native_diagnostics_runtime.c',
        '-o',
        library.path,
      ]);
      expect(compiler.exitCode, 0, reason: '${compiler.stderr}');
      final activeConfig = (await Isolate.packageConfig)!;
      final mapping =
          jsonDecode(await File.fromUri(activeConfig).readAsString()) as Map;
      for (final item in mapping['packages'] as List) {
        item['rootUri'] = activeConfig
            .resolve(item['rootUri'] as String)
            .toString();
      }
      await File.fromUri(config).writeAsString(jsonEncode(mapping));
      await File('${scratch.path}/native_assets.yaml').writeAsString(
        jsonEncode({
          'format-version': [1, 0, 0],
          'native-assets': {
            Abi.current().toString(): {
              'package:llamadart/llamadart': ['absolute', library.path],
            },
          },
        }),
      );
      final temp = Directory('${scratch.path}/private-tmp')..createSync();
      final marker = File('${scratch.path}/child-pid');
      final doctor = await Process.start(
        Platform.resolvedExecutable,
        [
          '--disable-dart-dev',
          '--packages=${config.toFilePath()}',
          File('bin/doctor.dart').absolute.path,
          '--check',
          '--runtime',
          'llama_cpp',
        ],
        environment: {'TMPDIR': temp.path, 'PROBE_SIGNAL_MARKER': marker.path},
      );
      final exited = doctor.exitCode;
      var done = false;
      unawaited(exited.then((_) => done = true));
      addTearDown(() async {
        if (!done) doctor.kill(ProcessSignal.sigterm);
        await exited.timeout(const Duration(seconds: 8));
      });
      final stdout = doctor.stdout.transform(utf8.decoder).join();
      final stderr = doctor.stderr.transform(utf8.decoder).join();
      final elapsed = Stopwatch()..start();
      while ((!marker.existsSync() || marker.lengthSync() == 0) &&
          elapsed.elapsed < const Duration(seconds: 10)) {
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
      expect(
        marker.existsSync(),
        isTrue,
        reason: 'The fixture must be inside dlopen before signalling.',
      );
      final pid = await marker.readAsString();
      expect(pid, matches(RegExp(r'^[0-9]+$')));
      expect(doctor.kill(signal), isTrue);
      expect(await exited.timeout(const Duration(seconds: 8)), expectedExit);
      expect(await stdout, isEmpty);
      expect(await stderr, 'doctor: check interrupted.\n');
      expect((await Process.run('kill', ['-0', pid])).exitCode, isNot(0));
      expect(temp.listSync(), isEmpty);
    });
  }

  test(
    'real child opens current declared llama.cpp artifact without a model',
    () async {
      final actual = await Isolate.packageConfig;
      final result = await runNativeDiagnostic(
        'llama_cpp',
        packageConfig: actual,
        childScript: child,
      );
      expect(result['code'], 'SURFACE_OBSERVED');
      expect(result['abi_marker'], 'tts_v1');
      expect(result['production_loader'], 'not_checked');
    },
  );

  test(
    'installed source CLI finds its packaged child outside repository CWD',
    () async {
      final package = Directory('${scratch.path}/installed');
      await package.create();
      for (final name in ['lib', 'bin']) {
        for (final file in Directory(
          name,
        ).listSync(recursive: true).whereType<File>()) {
          final destination = File('${package.path}/${file.path}');
          await destination.parent.create(recursive: true);
          await file.copy(destination.path);
        }
      }
      await File('pubspec.yaml').copy('${package.path}/pubspec.yaml');
      final activeConfig = (await Isolate.packageConfig)!;
      final packages =
          jsonDecode(await File.fromUri(activeConfig).readAsString()) as Map;
      for (final entry in packages['packages'] as List) {
        final item = entry as Map;
        item['rootUri'] = item['name'] == 'llamadart'
            ? package.uri.toString()
            : activeConfig.resolve(item['rootUri'] as String).toString();
      }
      final consumer = Directory('${scratch.path}/consumer');
      await Directory('${consumer.path}/.dart_tool').create(recursive: true);
      await File(
        '${consumer.path}/pubspec.yaml',
      ).writeAsString('name: consumer\nversion: 99.88.77\n');
      final installedConfig = File(
        '${consumer.path}/.dart_tool/package_config.json',
      );
      await installedConfig.writeAsString(jsonEncode(packages));
      await File.fromUri(
        activeConfig.resolve('native_assets.yaml'),
      ).copy('${consumer.path}/.dart_tool/native_assets.yaml');
      final result = await Process.run(
        Platform.resolvedExecutable,
        [
          '--disable-dart-dev',
          '--packages=${installedConfig.path}',
          '${package.path}/bin/doctor_native.dart',
          '--runtime',
          'llama_cpp',
          '--json',
        ],
        workingDirectory: consumer.path,
        environment: {'LLAMADART_NATIVE_LIB_DIR': '/PRIVATE_DIAGNOSTIC_TOKEN'},
      );
      expect(result.exitCode, 0);
      expect(result.stderr, isEmpty);
      final report = jsonDecode(result.stdout as String) as Map;
      expect(report['native_probe']['code'], 'SURFACE_OBSERVED');
      expect(report['setup']['host']['llamadart_version'], isNot('99.88.77'));
      expect(report['setup']['overrides']['LLAMADART_NATIVE_LIB_DIR'], 'set');
      expect(result.stdout, isNot(contains('PRIVATE_DIAGNOSTIC_TOKEN')));
    },
  );

  test(
    'documented dart run command accepts its generated package snapshot',
    () async {
      final result = await Process.run(Platform.resolvedExecutable, [
        'run',
        'llamadart:doctor_native',
        '--runtime',
        'llama_cpp',
        '--json',
      ]);
      expect(result.exitCode, 0);
      final report = jsonDecode(result.stdout as String) as Map;
      expect(report['native_probe']['code'], 'SURFACE_OBSERVED');
      expect(report['native_probe']['loaded_release'], 'unknown');
    },
  );

  test(
    'doctor device check reports real Metal and unknown LiteRT-LM GPU',
    () async {
      final result = await Process.run(Platform.resolvedExecutable, [
        'run',
        'llamadart:doctor',
        '--check',
        '--devices',
        '--json',
      ]);
      expect(result.exitCode, 0, reason: '${result.stdout}${result.stderr}');
      final report = jsonDecode(result.stdout as String) as Map;
      final checks = {
        for (final check in report['native_checks'] as List)
          check['runtime']: check,
      };
      expect(report['scope'], 'desktop_native_device_check');
      expect(checks['llama_cpp'], containsPair('selected_backend', 'metal'));
      expect(checks['llama_cpp'], containsPair('selected_gpu', 'MTL0'));
      expect(checks['llama_cpp'], containsPair('gpu_usability', 'available'));
      expect(checks['litert_lm'], containsPair('selected_backend', 'gpu'));
      expect(checks['litert_lm'], containsPair('gpu_usability', 'unknown'));
    },
    skip: Abi.current() != Abi.macosArm64,
  );
  test('doctor --check reports an admitted declared Mac artifact', () async {
    final result = await Process.run(Platform.resolvedExecutable, [
      'run',
      'llamadart:doctor',
      '--check',
      '--runtime',
      'llama_cpp',
      '--json',
    ]);
    expect(result.exitCode, 0);
    final report = jsonDecode(result.stdout as String) as Map;
    expect(report['scope'], 'desktop_native_check');
    expect(report['observations']['emitted_libraries'], 'checked');
    final check = (report['native_checks'] as List).single as Map;
    expect(check['code'], 'SURFACE_OBSERVED');
    expect(check['identity'], containsPair('admitted', true));
  }, skip: !Platform.isMacOS);

  test(
    'doctor reports a real dyld failure without disclosing its path',
    () async {
      final private = Directory("${scratch.path}/quin ü's private-user")
        ..createSync();
      final file = File('${private.path}/quarantine_PRIVATE_TOKEN.dylib')
        ..writeAsStringSync('invalid binary');
      final result = await probe(
        'llama_cpp',
        NativeDiagnosticTarget(file.path, file.path, const []),
      );
      expect(result['code'], 'LOADER_FAILED');
      for (final render in [
        jsonEncode(result),
        nativeDiagnosticTextReport(result, overridesSet: false),
      ]) {
        expect(render, isNot(contains('PRIVATE_TOKEN')));
        expect(render, isNot(contains('private-user')));
        expect(render, isNot(contains('quarantine')));
      }
    },
    skip: !Platform.isMacOS,
  );

  final liteRtRelative = switch (Abi.current()) {
    Abi.macosArm64 => 'macos/arm64/libLiteRtLm.dylib',
    Abi.linuxArm64 => 'linux/arm64/libLiteRtLm.so',
    Abi.linuxX64 => 'linux/x64/libLiteRtLm.so',
    _ => null,
  };
  final liteRtFile = File(
    '.dart_tool/llamadart/litert_lm/$liteRtLmVersion/$liteRtRelative',
  ).absolute;
  test(
    'real child opens current cached LiteRT artifact via a test declaration',
    () async {
      final result = await probe(
        'litert_lm',
        NativeDiagnosticTarget(liteRtFile.path, liteRtFile.path, const []),
      );
      expect(result['code'], 'SURFACE_OBSERVED');
      expect(result['abi_marker'], 'callback_v2_finish_v1');
      expect(result['loaded_release'], 'unknown');
    },
    skip: liteRtRelative != null && liteRtFile.existsSync()
        ? false
        : 'No matching current cached LiteRT artifact; no download performed.',
  );

  final hookCache = Directory(
    '.dart_tool/llamadart/litert_lm/$liteRtLmVersion/macos/arm64',
  );
  test(
    'documented dart run command checks the macOS LiteRT-LM hook cache',
    () async {
      final result = await Process.run(Platform.resolvedExecutable, [
        'run',
        'llamadart:doctor_native',
        '--runtime',
        'litert_lm',
        '--json',
      ]);
      expect(result.exitCode, 0);
      final probe =
          (jsonDecode(result.stdout as String) as Map)['native_probe'];
      expect(probe['code'], 'SURFACE_OBSERVED');
      expect(probe['abi_marker'], 'callback_v2_finish_v1');
      expect(probe['target_source'], 'build_hook_cache');
      expect(result.stdout, isNot(contains(hookCache.absolute.path)));
    },
    skip: Abi.current() == Abi.macosArm64 && hookCache.existsSync()
        ? false
        : 'No macOS arm64 LiteRT-LM hook cache; no download performed.',
  );
}
