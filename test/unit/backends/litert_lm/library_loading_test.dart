@TestOn('vm')
library;

import 'dart:ffi';
import 'dart:io';

import 'package:llamadart/src/backends/litert_lm/library_loading.dart';
import 'package:llamadart/src/backends/litert_lm/litert_lm_runtime.dart';
import 'package:llamadart/src/core/exceptions.dart';
import 'package:llamadart/src/hook/native_release_pins.dart';
import 'package:test/test.dart';

void main() {
  group('desktop LiteRT-LM load failures', () {
    const macosLibrary = '/app/bundle/lib/libLiteRtLm.dylib';
    const linuxLibrary = '/app/bundle/lib/libLiteRtLm.so';
    const windowsLibrary = r'C:\app\LiteRtLm.dll';

    ArgumentError macosError(String reason, {String library = macosLibrary}) =>
        ArgumentError(
          "Failed to load dynamic library '$library': "
          "dlopen($library, 0x0001): tried: '$library' ($reason), "
          "'/System/Volumes/Preboot/Cryptexes/OS$library' (no such file), "
          "'$library' ($reason).",
        );

    ArgumentError linuxError(String reason, {String library = linuxLibrary}) =>
        ArgumentError("Failed to load dynamic library '$library': $reason.");

    ArgumentError windowsError(
      String reason,
      int code, {
      String library = windowsLibrary,
    }) => ArgumentError(
      "Failed to load dynamic library '$library': "
      '$reason\r\n (error code: $code).\n',
    );

    String? failureMessage(
      ArgumentError error,
      Abi abi, {
      bool exists = true,
      List<({String candidate, Object error})> candidateErrors = const [],
      List<String> Function(List<String>)? missingWindowsLibraries,
    }) => liteRtLmLoadFailure(
      error: error,
      abi: abi,
      candidateErrors: candidateErrors,
      missingWindowsLibraries: missingWindowsLibraries ?? (_) => const [],
      fileExists: (_) => exists,
    )?.message;

    void expectFailure(
      ArgumentError error,
      Abi abi,
      String platform,
      String code, {
      bool exists = true,
      List<({String candidate, Object error})> candidateErrors = const [],
      List<String> Function(List<String>)? missingWindowsLibraries,
    }) {
      final message = failureMessage(
        error,
        abi,
        exists: exists,
        candidateErrors: candidateErrors,
        missingWindowsLibraries: missingWindowsLibraries,
      );
      expect(
        message,
        startsWith(
          'LiteRT-LM runtime could not be loaded on $platform ($code): ',
        ),
      );
      expect(
        message,
        contains(
          ' Verify the installed runtimes with '
          'dart run llamadart:doctor --check. Loader: ',
        ),
      );
      expect(message, endsWith(' Loader: ${'${error.message}'.trimRight()}'));
      expect(
        message,
        code == 'LOADER_FAILED' ? isNot(contains('Fix:')) : contains(' Fix: '),
      );
    }

    test('explains a runtime that is not bundled across desktop platforms', () {
      const asset = 'package:llamadart/litert_lm_LiteRtLm';
      for (final (abi, error, platform) in [
        (
          Abi.macosArm64,
          macosError('no such file', library: 'libCLiteRTLM_mac.dylib'),
          'macos-arm64',
        ),
        (
          Abi.macosArm64,
          macosError('no such file', library: 'libLiteRtLm.dylib'),
          'macos-arm64',
        ),
        (
          Abi.linuxX64,
          linuxError(
            '$asset: cannot open shared object file: No such file or directory',
            library: asset,
          ),
          'linux-x64',
        ),
        (
          Abi.windowsX64,
          windowsError(
            'The specified module could not be found.',
            126,
            library: asset,
          ),
          'windows-x64',
        ),
        (
          Abi.windowsX64,
          windowsError(
            'The filename, directory name, or volume label syntax is incorrect.',
            123,
            library: asset,
          ),
          'windows-x64',
        ),
      ]) {
        final message = failureMessage(error, abi)!;
        final advice = message.split(' Loader: ').first;
        expect(
          advice,
          startsWith('LiteRT-LM runtime is not bundled for $platform.'),
        );
        expect(advice, contains('cannot tell'));
        expect(
          advice,
          contains('hooks.user_defines.llamadart.llamadart_native_runtimes'),
        );
        expect(advice, contains('add litert_lm to its list'));
        expect(
          advice,
          contains('dart run llamadart:doctor --check --runtime litert_lm'),
        );
        expect(advice, isNot(contains('ARTIFACT_MISSING')));
        expect(advice, isNot(contains('ASSET_NOT_DECLARED')));
        if (abi == Abi.macosArm64) {
          expect(advice, contains('add llamadart_litert_lm_flutter'));
          expect(advice, contains('build phase'));
        }
        expect(message, endsWith(' Loader: ${'${error.message}'.trimRight()}'));
      }
    });

    test(
      'classifies missing concrete library paths across desktop platforms',
      () {
        expectFailure(
          macosError('no such file'),
          Abi.macosX64,
          'macos-x64',
          'ARTIFACT_MISSING',
          exists: false,
        );
        expectFailure(
          linuxError(
            '$linuxLibrary: cannot open shared object file: No such file or '
            'directory',
          ),
          Abi.linuxArm64,
          'linux-arm64',
          'ARTIFACT_MISSING',
          exists: false,
        );
        expectFailure(
          windowsError('The specified module could not be found.', 126),
          Abi.windowsArm64,
          'windows-arm64',
          'ARTIFACT_MISSING',
          exists: false,
          missingWindowsLibraries: (_) => fail('The primary DLL is absent.'),
        );
      },
    );

    test('classifies wrong architecture across desktop platforms', () {
      expectFailure(
        macosError(
          "mach-o file, but is an incompatible architecture (have 'x86_64', "
          "need 'arm64e, arm64e.v1, arm64, arm64')",
        ),
        Abi.macosArm64,
        'macos-arm64',
        'BINARY_INCOMPATIBLE',
      );
      expectFailure(
        linuxError('$linuxLibrary: wrong ELF class: ELFCLASS32'),
        Abi.linuxX64,
        'linux-x64',
        'BINARY_INCOMPATIBLE',
      );
      expectFailure(
        linuxError('$linuxLibrary: invalid ELF header'),
        Abi.linuxArm64,
        'linux-arm64',
        'BINARY_INCOMPATIBLE',
      );
      expectFailure(
        windowsError('%1 is not a valid Win32 application.', 193),
        Abi.windowsX64,
        'windows-x64',
        'BINARY_INCOMPATIBLE',
      );
    });

    test('classifies blocked files and prefers permission over absence', () {
      for (final (error, abi, platform) in [
        (
          macosError('open() failed with errno=13'),
          Abi.macosArm64,
          'macos-arm64',
        ),
        (macosError('errno=13'), Abi.macosArm64, 'macos-arm64'),
        (
          linuxError(
            '$linuxLibrary: cannot open shared object file: Permission denied',
          ),
          Abi.linuxX64,
          'linux-x64',
        ),
        (windowsError('Access is denied.', 5), Abi.windowsX64, 'windows-x64'),
        (
          windowsError('This program is blocked by group policy.', 1260),
          Abi.windowsArm64,
          'windows-arm64',
        ),
      ]) {
        expectFailure(
          error,
          abi,
          platform,
          'PATH_BLOCKED_OR_PERMISSION_DENIED',
          exists: false,
        );
      }

      final mapFailed = linuxError(
        '$linuxLibrary: failed to map segment from shared object',
      );
      expectFailure(
        mapFailed,
        Abi.linuxX64,
        'linux-x64',
        'PATH_BLOCKED_OR_PERMISSION_DENIED',
      );
      expect(
        failureMessage(mapFailed, Abi.linuxX64),
        contains('The process may also be short of memory.'),
      );
    });

    test('classifies macOS code signing and dependency failures', () {
      const unsigned =
          'missing code signature in <326EC658-2F2E-3478-A4DC-2DEEA30747EA> '
          "'$macosLibrary'";
      expectFailure(
        macosError(unsigned),
        Abi.macosArm64,
        'macos-arm64',
        'MACOS_CODESIGN_OR_QUARANTINE',
      );
      final missingDep = ArgumentError(
        "Failed to load dynamic library '$macosLibrary': "
        'dlopen($macosLibrary, 0x0001): Library not loaded: '
        '@rpath/libwebgpu_dawn.dylib\n'
        '  Referenced from: $macosLibrary\n'
        '  Expected in: /usr/lib/libwebgpu_dawn.dylib',
      );
      expectFailure(
        missingDep,
        Abi.macosArm64,
        'macos-arm64',
        'DEPENDENCY_UNAVAILABLE',
      );
      expect(
        failureMessage(missingDep, Abi.macosArm64),
        contains('libwebgpu_dawn.dylib'),
      );
    });

    test('classifies Linux dependencies, GLIBCXX, and Windows VC++ DLLs', () {
      final vulkan = linuxError(
        'libvulkan.so.1: cannot open shared object file: No such file or '
        'directory',
      );
      expectFailure(vulkan, Abi.linuxX64, 'linux-x64', 'VULKAN_LOADER_MISSING');
      final dawn = linuxError(
        'libwebgpu_dawn.so: cannot open shared object file: No such file or '
        'directory',
      );
      expectFailure(dawn, Abi.linuxX64, 'linux-x64', 'DEPENDENCY_UNAVAILABLE');
      expect(failureMessage(dawn, Abi.linuxX64), contains('libwebgpu_dawn.so'));

      final glibcxx = linuxError(
        '/usr/lib/aarch64-linux-gnu/libstdc++.so.6: version `GLIBCXX_3.4.32\' '
        'not found (required by $linuxLibrary)',
      );
      expectFailure(
        glibcxx,
        Abi.linuxArm64,
        'linux-arm64',
        'GLIBC_VERSION_MISMATCH',
      );
      expect(
        failureMessage(glibcxx, Abi.linuxArm64),
        contains('do not provide GLIBCXX_3.4.32.'),
      );

      for (final missing in ['vcruntime140_threads.dll', 'msvcp140.dll']) {
        final message = failureMessage(
          windowsError('The specified module could not be found.', 126),
          Abi.windowsX64,
          missingWindowsLibraries: (_) => [missing],
        )!;
        expect(message, contains('on windows-x64 (VCRUNTIME_MISSING): '));
        expect(message, contains(missing));
      }

      final probed = <List<String>>[];
      final generic = failureMessage(
        windowsError('The specified module could not be found.', 126),
        Abi.windowsX64,
        missingWindowsLibraries: (names) {
          probed.add(names);
          return const [];
        },
      )!;
      expect(generic, contains('on windows-x64 (DEPENDENCY_UNAVAILABLE): '));
      expect(probed, [
        [
          'msvcp140.dll',
          'vcruntime140.dll',
          'vcruntime140_1.dll',
          'vcruntime140_threads.dll',
        ],
      ]);
    });

    test('names missing symbols, unrecognized errors, and OS error codes', () {
      final symbolError = ArgumentError(
        "Failed to lookup symbol 'litert_lm_engine_settings_create': "
        'dlsym(0x1234, litert_lm_engine_settings_create): symbol not found.',
      );
      expectFailure(
        symbolError,
        Abi.macosArm64,
        'macos-arm64',
        'SYMBOL_MISSING',
      );
      expect(
        failureMessage(symbolError, Abi.macosArm64),
        contains('($liteRtLmReleaseTag expected)'),
      );

      final multilineUnknown = ArgumentError(
        "Failed to load dynamic library '$macosLibrary': "
        'dlopen($macosLibrary, 0x0001): Symbol not found: _dep\n'
        '  Referenced from: $macosLibrary (built for macOS 30.0)\n'
        '  Expected in: /usr/lib/libSystem.B.dylib',
      );
      expectFailure(
        multilineUnknown,
        Abi.macosArm64,
        'macos-arm64',
        'LOADER_FAILED',
      );

      final win87 = windowsError('The parameter is incorrect.', 87);
      expectFailure(win87, Abi.windowsX64, 'windows-x64', 'LOADER_FAILED');
      expect(failureMessage(win87, Abi.windowsX64), contains('OS error 87'));
    });

    test(
      'explains missing runtime symbols when only the macOS process was tried',
      () {
        final error = ArgumentError(
          "Failed to lookup symbol 'litert_lm_engine_settings_create': "
          'dlsym(RTLD_DEFAULT, litert_lm_engine_settings_create): '
          'symbol not found.',
        );
        final message = failureMessage(error, Abi.macosArm64)!;
        expect(
          message,
          startsWith('LiteRT-LM runtime is not bundled for macos-arm64.'),
        );
        expect(message, contains('add llamadart_litert_lm_flutter'));
        expect(message, isNot(contains('SYMBOL_MISSING')));
        expect(message, endsWith(' Loader: ${error.message}'));
      },
    );

    test(
      'prefers concrete candidate over <process> and handles drive letters',
      () {
        final processError = ArgumentError(
          "Failed to lookup symbol 'litert_lm_engine_settings_create': "
          'dlsym(RTLD_DEFAULT, litert_lm_engine_settings_create): '
          'symbol not found.',
        );
        final fileError = macosError('no such file');
        final combined = ArgumentError(
          'Failed to load any LiteRT-LM library candidate:\n'
          '  - <process>: $processError\n'
          '  - $macosLibrary: $fileError',
        );
        expectFailure(
          combined,
          Abi.macosArm64,
          'macos-arm64',
          'ARTIFACT_MISSING',
          exists: false,
        );
        expectFailure(
          combined,
          Abi.macosArm64,
          'macos-arm64',
          'ARTIFACT_MISSING',
          exists: false,
          candidateErrors: [
            (candidate: '<process>', error: processError),
            (candidate: macosLibrary, error: fileError),
          ],
        );

        final winCombined = ArgumentError(
          'Failed to load any LiteRT-LM library candidate:\n'
          '  - $windowsLibrary: ${windowsError('Access is denied.', 5)}',
        );
        expectFailure(
          winCombined,
          Abi.windowsX64,
          'windows-x64',
          'PATH_BLOCKED_OR_PERMISSION_DENIED',
        );
      },
    );

    test(
      'does not leak non-allowlisted dependency names into advice prefix',
      () {
        final error = linuxError(
          '/Users/alice/private/libsecret_token.so: cannot open shared object '
          'file: No such file or directory',
        );
        final message = failureMessage(error, Abi.linuxX64)!;
        final prefix = message.split(' Loader: ').first;
        expect(prefix, contains('(DEPENDENCY_UNAVAILABLE)'));
        expect(prefix, isNot(contains('libsecret_token')));
        expect(prefix, isNot(contains('/Users/alice/private')));
      },
    );

    test('leaves mobile ABIs, non-load errors, and apostrophe paths alone', () {
      for (final abi in [
        Abi.androidArm64,
        Abi.androidX64,
        Abi.iosArm64,
        Abi.iosX64,
      ]) {
        expect(failureMessage(linuxError('invalid ELF header'), abi), isNull);
      }
      expect(
        failureMessage(ArgumentError('Invalid model path'), Abi.macosArm64),
        isNull,
      );
      expect(
        failureMessage(
          ArgumentError(
            "Failed to load dynamic library '/home/o'brien/libLiteRtLm.so': "
            'invalid ELF header',
          ),
          Abi.linuxX64,
        ),
        isNull,
      );
    });

    test(
      'classifies what the host loader throws',
      () {
        final directory = Directory.systemTemp.createTempSync(
          'llamadart_litert_load_failure_',
        );
        addTearDown(() => directory.deleteSync(recursive: true));
        final missing = '${directory.path}${Platform.pathSeparator}missing.bin';
        final garbage = File(
          '${directory.path}${Platform.pathSeparator}garbage.bin',
        )..writeAsBytesSync(List.filled(4096, 0x61));

        final locked = Directory('${directory.path}/locked')..createSync();
        final unreadable = '${locked.path}/library.bin';
        File(unreadable).writeAsBytesSync(const [0]);
        if (!Platform.isWindows) {
          Process.runSync('chmod', ['000', locked.path]);
          addTearDown(() => Process.runSync('chmod', ['755', locked.path]));
        }

        for (final (library, code) in [
          if (!Platform.isWindows && !File(unreadable).existsSync())
            (unreadable, 'PATH_BLOCKED_OR_PERMISSION_DENIED'),
          (missing, 'ARTIFACT_MISSING'),
          (
            garbage.path,
            Platform.isMacOS ? 'LOADER_FAILED' : 'BINARY_INCOMPATIBLE',
          ),
        ]) {
          expect(
            () => runLiteRtLmLibraryLoad(
              () => DynamicLibrary.open(library),
              abi: Abi.current(),
              missingWindowsLibraries: (_) => const [],
            ),
            throwsA(
              isA<LlamaBackendInitializationException>().having(
                (error) => error.message,
                'message',
                contains('($code): '),
              ),
            ),
          );
        }
      },
      skip: Platform.isMacOS || Platform.isLinux || Platform.isWindows
          ? false
          : 'desktop loaders only',
    );

    test(
      'selected legacy runtime classifies a missing required binding',
      () async {
        final directory = Directory.systemTemp.createTempSync(
          'litert_binding_',
        );
        addTearDown(() => directory.deleteSync(recursive: true));
        final fixture =
            '${directory.path}/legacy.${Platform.isMacOS ? 'dylib' : 'so'}';
        final compilation = await Process.run('cc', [
          '-shared',
          '-fPIC',
          '-DOMIT_API_VERSION',
          'test/fixtures/litert_lm/c_api_version.c',
          '-o',
          fixture,
        ]);
        expect(compilation.exitCode, 0, reason: '${compilation.stderr}');
        final library = DynamicLibrary.open(fixture);
        addTearDown(library.close);
        final client = createLiteRtLmSelectedRuntimeClient(
          allowV1: false,
          openLibrary: (_) => library,
        );
        addTearDown(client.dispose);

        final missingSymbol = throwsA(
          isA<LlamaBackendInitializationException>().having(
            (error) => error.message,
            'message',
            allOf(
              contains('(SYMBOL_MISSING)'),
              contains('litert_lm_engine_create'),
            ),
          ),
        );
        expect(
          () => client.bundleCapabilities('unused.litertlm'),
          missingSymbol,
        );

        final serviceClient = createLiteRtLmSelectedServiceClient(
          allowV1: false,
          openLibrary: (_) => library,
        );
        addTearDown(serviceClient.dispose);
        expect(() => serviceClient.supportsSamplingPenalties, missingSymbol);
        expect(() => serviceClient.supportsThinkingBudget, missingSymbol);
        expect(() => serviceClient.supportsFinishReasons, missingSymbol);
        expect(client.supportsAsrBridge, isFalse);
        expect(client.supportsSamplingPenalties, isFalse);
        expect(client.supportsThinkingBudget, isFalse);
        expect(client.supportsFinishReasons, isFalse);
      },
      onPlatform: {'windows': const Skip('POSIX native fixture')},
    );

    test(
      'public capability probes return false when the desktop runtime is missing',
      () {
        final client = createLiteRtLmSelectedRuntimeClient(
          abi: Abi.macosArm64,
          allowV1: false,
          openLibrary: (_) => throw macosError('no such file'),
        );
        addTearDown(client.dispose);
        expect(client.supportsAsrBridge, isFalse);
        expect(client.supportsSamplingPenalties, isFalse);
        expect(client.supportsThinkingBudget, isFalse);
        expect(client.supportsFinishReasons, isFalse);
      },
    );

    test('createLiteRtLmSelectedRuntimeClient translates desktop failures, '
        'preserves mobile errors, and retries after failure', () {
      for (final (abi, error, platform, code) in [
        (
          Abi.macosArm64,
          macosError('no such file'),
          'macos-arm64',
          'ARTIFACT_MISSING',
        ),
        (
          Abi.linuxX64,
          linuxError(
            '$linuxLibrary: cannot open shared object file: No such file or '
            'directory',
          ),
          'linux-x64',
          'ARTIFACT_MISSING',
        ),
        (
          Abi.windowsX64,
          windowsError('Access is denied.', 5),
          'windows-x64',
          'PATH_BLOCKED_OR_PERMISSION_DENIED',
        ),
      ]) {
        var calls = 0;
        final client = createLiteRtLmSelectedRuntimeClient(
          abi: abi,
          openLibrary: (_) {
            calls++;
            throw error;
          },
        );
        addTearDown(client.dispose);

        var previousCalls = 0;
        for (var attempt = 1; attempt <= 2; attempt++) {
          expect(
            () => client.bundleCapabilities('/missing/model.litertlm'),
            throwsA(
              isA<LlamaBackendInitializationException>().having(
                (failure) => failure.message,
                'message',
                allOf(
                  startsWith(
                    'LiteRT-LM runtime could not be loaded on '
                    '$platform ($code): ',
                  ),
                  contains('dart run llamadart:doctor --check'),
                  endsWith(' Loader: ${'${error.message}'.trimRight()}'),
                ),
              ),
            ),
          );
          expect(calls, greaterThan(previousCalls));
          previousCalls = calls;
        }
      }

      for (final mobileAbi in [Abi.androidArm64, Abi.iosArm64]) {
        final mobileError = linuxError('invalid ELF header');
        final client = createLiteRtLmSelectedRuntimeClient(
          abi: mobileAbi,
          openLibrary: (_) => throw mobileError,
        );
        addTearDown(client.dispose);
        expect(
          () => client.bundleCapabilities('/missing/model.litertlm'),
          throwsA(
            allOf(
              isA<ArgumentError>(),
              isNot(isA<LlamaBackendInitializationException>()),
            ),
          ),
        );
      }
    });
  });
}
