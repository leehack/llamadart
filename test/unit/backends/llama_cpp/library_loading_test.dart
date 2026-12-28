@TestOn('vm')
library;

import 'dart:ffi';
import 'dart:io';

import 'package:llamadart/src/backends/llama_cpp/llama_cpp_service.dart';
import 'package:llamadart/src/core/exceptions.dart';
import 'package:llamadart/src/hook/native_release_pins.dart';
import 'package:test/test.dart';

void main() {
  group('desktop llama.cpp load failures', () {
    const prefix =
        "Couldn't resolve native function 'llama_backend_init' in "
        "'package:llamadart/llamadart' : ";
    const macosLibrary = '/app/bundle/lib/libllamadart.dylib';
    const linuxLibrary = '/app/bundle/lib/libllamadart.so';

    ArgumentError macosError(String reason) => ArgumentError(
      '${prefix}Failed to load dynamic library '
      "'../lib/libllamadart.dylib' relative to '/app/bundle/bin/app': "
      "Failed to load dynamic library '$macosLibrary': "
      "dlopen($macosLibrary, 0x0001): tried: '$macosLibrary' ($reason), "
      "'/System/Volumes/Preboot/Cryptexes/OS$macosLibrary' (no such file), "
      "'$macosLibrary' ($reason).",
    );

    ArgumentError linuxError(String reason) => ArgumentError(
      "${prefix}Failed to load dynamic library '$linuxLibrary': $reason.",
    );

    ArgumentError windowsError(String reason, int code) => ArgumentError(
      "${prefix}Failed to load dynamic library 'llamadart.dll': "
      '$reason\r\n (error code: $code).\n',
    );

    String? failureMessage(
      ArgumentError error,
      Abi abi, {
      bool exists = true,
      List<String> Function(List<String>)? missingWindowsLibraries,
      bool flutterTestHost = false,
    }) => llamaCppLoadFailure(
      error: error,
      abi: abi,
      missingWindowsLibraries: missingWindowsLibraries ?? (_) => const [],
      fileExists: (_) => exists,
      isFlutterTestHost: () => flutterTestHost,
    )?.message;

    void expectFailure(
      ArgumentError error,
      Abi abi,
      String platform,
      String code, {
      bool exists = true,
    }) {
      final message = failureMessage(error, abi, exists: exists);
      expect(
        message,
        startsWith(
          'llama.cpp runtime could not be loaded on $platform ($code): ',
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

    test('classifies the captured macOS loader strings', () {
      const incompatible =
          "mach-o file, but is an incompatible architecture (have 'x86_64', "
          "need 'arm64e, arm64e.v1, arm64, arm64')";
      const unsigned =
          'missing code signature in <326EC658-2F2E-3478-A4DC-2DEEA30747EA> '
          "'$macosLibrary'";
      for (final (reason, code) in [
        (incompatible, 'BINARY_INCOMPATIBLE'),
        ('open() failed with errno=13', 'PATH_BLOCKED_OR_PERMISSION_DENIED'),
        (unsigned, 'MACOS_CODESIGN_OR_QUARANTINE'),
        ('slice is not valid mach-o file', 'LOADER_FAILED'),
      ]) {
        expectFailure(macosError(reason), Abi.macosArm64, 'macos-arm64', code);
      }
      expectFailure(
        macosError('no such file'),
        Abi.macosX64,
        'macos-x64',
        'ARTIFACT_MISSING',
        exists: false,
      );
    });

    test('judges the file named by the innermost wrapper', () {
      final error = ArgumentError(
        "${prefix}Failed to load dynamic library 'libllamadart.so': "
        "Failed to load dynamic library '$linuxLibrary': $linuxLibrary: "
        'cannot open shared object file: No such file or directory.',
      );

      expectFailure(
        error,
        Abi.linuxX64,
        'linux-x64',
        'ARTIFACT_MISSING',
        exists: false,
      );
    });

    test('names a missing symbol and the release that has it', () {
      final error = ArgumentError(
        "${prefix}Failed to lookup symbol 'llama_backend_init': "
        'dlsym(0x39d1db690, llama_backend_init): symbol not found.',
      );

      expectFailure(error, Abi.macosArm64, 'macos-arm64', 'SYMBOL_MISSING');
      expect(
        failureMessage(error, Abi.macosArm64),
        contains('($llamaCppTag expected)'),
      );
    });

    test('classifies Linux dependency and library version failures', () {
      final libgomp = linuxError(
        'libgomp.so.1: cannot open shared object file: No such file or '
        'directory',
      );
      expectFailure(
        libgomp,
        Abi.linuxX64,
        'linux-x64',
        'DEPENDENCY_UNAVAILABLE',
      );
      expect(
        failureMessage(libgomp, Abi.linuxX64),
        contains('Install libgomp1 on Debian or Ubuntu'),
      );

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
    });

    test('classifies Windows failures without probing other DLLs', () {
      expectFailure(
        windowsError('%1 is not a valid Win32 application.', 193),
        Abi.windowsX64,
        'windows-x64',
        'BINARY_INCOMPATIBLE',
      );
      expectFailure(
        windowsError('This program is blocked by group policy.', 1260),
        Abi.windowsArm64,
        'windows-arm64',
        'PATH_BLOCKED_OR_PERMISSION_DENIED',
      );

      final probed = <List<String>>[];
      final message = failureMessage(
        windowsError('The specified module could not be found.', 126),
        Abi.windowsX64,
        missingWindowsLibraries: (names) {
          probed.add(names);
          return const [];
        },
      );
      expect(message, contains('on windows-x64 (DEPENDENCY_UNAVAILABLE): '));
      expect(probed, [
        ['msvcp140.dll', 'vcruntime140.dll', 'vcruntime140_1.dll'],
      ]);
    });

    test('says to bundle llama.cpp when the asset is not declared', () {
      final error = ArgumentError(
        "${prefix}No asset with id 'package:llamadart/llamadart' found. "
        'No available native assets.',
      );

      expect(
        failureMessage(error, Abi.linuxArm64),
        'llama.cpp runtime is not bundled for linux-arm64; set '
        'hooks.user_defines.llamadart.llamadart_native_runtimes to all, or '
        'add llama_cpp to its list, and rebuild. A list replaces the default '
        'llama_cpp and litert_lm. Loader: ${error.message}',
      );
    });

    test('keeps every line of the loader text', () {
      expectFailure(
        ArgumentError(
          "${prefix}Failed to load dynamic library '$macosLibrary': "
          'dlopen($macosLibrary, 0x0001): Symbol not found: _dep\n'
          '  Referenced from: $macosLibrary (built for macOS 30.0 which is '
          'newer than running OS)\n'
          '  Expected in: /usr/lib/libSystem.B.dylib',
        ),
        Abi.macosArm64,
        'macos-arm64',
        'LOADER_FAILED',
      );
      expectFailure(
        windowsError('Access is denied.', 5),
        Abi.windowsX64,
        'windows-x64',
        'PATH_BLOCKED_OR_PERMISSION_DENIED',
      );
    });

    // A Flutter macOS hook build asks for a relative framework path; dyld
    // gives the reason on the paths it resolved.
    ArgumentError flutterMacosError(String resolved) {
      const requested = 'llamadart.framework/llamadart';
      const frameworks = '/Applications/app.app/Contents/Frameworks';
      const flutter = '$frameworks/FlutterMacOS.framework/Versions/A';
      final attempts = [
        (requested, 'no such file'),
        ('/System/Volumes/Preboot/Cryptexes/OS$requested', 'no such file'),
        ('$flutter/./$requested', 'no such file'),
        ('$flutter/../../../$requested', resolved),
        ('/usr/lib/swift/$requested', 'no such file, not in dyld cache'),
        ('$frameworks/$requested', resolved),
        (requested, 'no such file'),
      ].map((attempt) => "'${attempt.$1}' (${attempt.$2})").join(', ');
      const wrapper = "Failed to load dynamic library '$requested': ";
      return ArgumentError(
        '$prefix$wrapper${wrapper}dlopen($requested, 0x0001): '
        'tried: $attempts.',
      );
    }

    test('reads the resolved paths of a relative framework', () {
      for (final (reason, code) in [
        ('no such file', 'ARTIFACT_MISSING'),
        ('slice is not valid mach-o file', 'LOADER_FAILED'),
        ('open() failed with errno=13', 'PATH_BLOCKED_OR_PERMISSION_DENIED'),
        ('errno=13', 'PATH_BLOCKED_OR_PERMISSION_DENIED'),
        (
          'missing code signature in <326EC658-2F2E-3478-A4DC-2DEEA30747EA> '
              "'/Applications/app.app/Contents/Frameworks/llamadart.framework/"
              "Versions/A/llamadart'",
          'MACOS_CODESIGN_OR_QUARANTINE',
        ),
        (
          "mach-o file, but is an incompatible architecture (have 'x86_64', "
              "need 'arm64e, arm64e.v1, arm64, arm64')",
          'BINARY_INCOMPATIBLE',
        ),
      ]) {
        expectFailure(
          flutterMacosError(reason),
          Abi.macosArm64,
          'macos-arm64',
          code,
        );
      }
    });

    test('does not call an in-process symbol lookup a loaded library', () {
      final error = ArgumentError(
        "${prefix}Failed to lookup symbol 'llama_backend_init': "
        'dlsym(RTLD_DEFAULT, llama_backend_init): symbol not found.',
      );

      final app = failureMessage(error, Abi.macosArm64);
      expect(
        app,
        startsWith(
          'llama.cpp symbols are not linked into this macOS process. A Flutter '
          'macOS app that depends on llamadart_llama_cpp_flutter',
        ),
      );
      expect(app, contains('flutter config --enable-swift-package-manager'));
      final host = failureMessage(error, Abi.macosArm64, flutterTestHost: true);
      expect(
        host,
        startsWith(
          'llama.cpp symbols are not linked into the flutter test host on '
          'macOS: ',
        ),
      );
      expect(host, contains('flutter test integration_test -d macos'));
      for (final message in [app, host]) {
        expect(message, isNot(contains('The library loaded')));
        expect(message, endsWith(' Loader: ${error.message}'));
      }
    });

    test('lets the loader permission reason win over an unseen file', () {
      for (final (error, abi, platform) in [
        (macosError('errno=13'), Abi.macosArm64, 'macos-arm64'),
        (
          macosError('open() failed with errno=13'),
          Abi.macosArm64,
          'macos-arm64',
        ),
        (
          linuxError(
            '$linuxLibrary: cannot open shared object file: Permission denied',
          ),
          Abi.linuxX64,
          'linux-x64',
        ),
        (
          ArgumentError(
            "${prefix}Failed to load dynamic library "
            r"'C:\app\llamadart.dll': "
            'Access is denied.\r\n (error code: 5).\n',
          ),
          Abi.windowsX64,
          'windows-x64',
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
    });

    test('names memory when glibc gives no reason for a failed mapping', () {
      const note = 'The process may also be short of memory.';
      expect(
        failureMessage(
          linuxError('$linuxLibrary: failed to map segment from shared object'),
          Abi.linuxX64,
        ),
        contains(note),
      );
      expect(
        failureMessage(
          linuxError(
            '$linuxLibrary: cannot open shared object file: Permission denied',
          ),
          Abi.linuxX64,
        ),
        isNot(contains(note)),
      );
    });

    test('leaves other errors and mobile platforms alone', () {
      final apostrophe = ArgumentError(
        "Failed to load dynamic library '/home/o'brien/libllamadart.so': "
        'invalid ELF header',
      );
      expect(failureMessage(apostrophe, Abi.linuxX64), isNull);
      expect(
        failureMessage(ArgumentError('Invalid model path'), Abi.macosArm64),
        isNull,
      );
      for (final abi in [Abi.androidArm64, Abi.iosArm64]) {
        expect(failureMessage(linuxError('invalid ELF header'), abi), isNull);
      }
    });

    test(
      'classifies what the host loader throws',
      () {
        final directory = Directory.systemTemp.createTempSync(
          'llamadart_load_failure_',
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
          // Root can traverse the directory anyway.
          if (!Platform.isWindows && !File(unreadable).existsSync())
            (unreadable, 'PATH_BLOCKED_OR_PERMISSION_DENIED'),
          (missing, 'ARTIFACT_MISSING'),
          (
            garbage.path,
            Platform.isMacOS ? 'LOADER_FAILED' : 'BINARY_INCOMPATIBLE',
          ),
        ]) {
          expect(
            () => runLlamaBackendInit(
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
  });

  group('backend probe failure aggregation', () {
    test('groups candidates by reason and keeps no directory', () {
      final failures = BackendProbeFailures();
      expect(failures.isEmpty, isTrue);
      expect(failures.describe(), 'no candidates');

      failures
        ..add('/Users/secret/bundle/libggml-cpu.so', 'not found')
        ..add('package:llamadart/cpu', 'not found')
        ..add(
          'package:llamadart/ggml-cpu',
          '`ggml_backend_init` returned null',
        );

      expect(failures.isEmpty, isFalse);
      expect(
        failures.describe(),
        'not found (libggml-cpu.so, package:llamadart/cpu); '
        '`ggml_backend_init` returned null (package:llamadart/ggml-cpu)',
      );
    });

    test('deduplicates the same failure across directories', () {
      final failures = BackendProbeFailures()
        ..add('libggml-cpu.so', '`ggml_backend_load` returned null')
        ..add('/a/libggml-cpu.so', '`ggml_backend_load` returned null')
        ..add('/b/libggml-cpu.so', '`ggml_backend_load` returned null')
        ..add('/b/libggml-cpu.so', '`ggml_backend_load` returned null');

      expect(
        failures.describe(),
        '`ggml_backend_load` returned null (libggml-cpu.so)',
      );
    });

    test('classifies loader errors without quoting them', () {
      const candidate = '/Users/secret/bundle/libggml-vulkan.so';
      const cases = <String, String>{
        "Invalid argument(s): Failed to load dynamic library '$candidate': "
                'dlopen($candidate, 0x0001): tried: '
                "'$candidate' (no such file), '/Users/secret/x' (no such file)":
            'not found',
        "Failed to load dynamic library '$candidate': $candidate: cannot "
                'open shared object file: No such file or directory':
            'not found',
        "Failed to load dynamic library '$candidate': libvulkan.so.1: cannot "
                'open shared object file: No such file or directory':
            'dependency not loaded `libvulkan.so.1`',
        'The specified module could not be found. (error code: 126)':
            'not found',
        "Failed to load dynamic library '$candidate': $candidate: undefined "
                'symbol: ggml_backend_dev_get_props':
            'unresolved symbol `ggml_backend_dev_get_props`',
        'dlopen($candidate, 0x0001): symbol not found in flat namespace '
                "'_ggml_backend_load'":
            'unresolved symbol `ggml_backend_load`',
        'dlopen($candidate): Symbol not found: _ggml_backend_reg_count\n'
                '  Referenced from: $candidate':
            'unresolved symbol `ggml_backend_reg_count`',
        'The specified procedure could not be found. (error code: 127)':
            'unresolved symbol',
        'dlopen($candidate): Library not loaded: @rpath/libggml-base.dylib\n'
                '  Referenced from: $candidate\n  Reason: image not found':
            'dependency not loaded `libggml-base.dylib`',
        '$candidate: wrong ELF class: ELFCLASS32': 'incompatible binary',
        'dlopen($candidate): mach-o file, but is an incompatible architecture '
                '(have x86_64, need arm64)':
            'incompatible binary',
        '%1 is not a valid Win32 application. (error code: 193)':
            'incompatible binary',
        'dlopen failed: cannot locate symbol "ggml_backend_dev_get_props" '
                'referenced by "$candidate"...':
            'unresolved symbol `ggml_backend_dev_get_props`',
        'dlopen failed: library "libvulkan.so" not found: needed by '
                '$candidate in namespace classloader-namespace':
            'dependency not loaded `libvulkan.so`',
        'dlopen failed: library "libggml-vulkan.so" not found': 'not found',
        'dlopen failed: "$candidate" has unexpected e_machine: 62 '
                '(EM_X86_64)':
            'incompatible binary',
        'dlopen failed: "$candidate" has bad ELF magic: 0a0a0a0a':
            'incompatible binary',
        'dlopen failed: library "$candidate" ("$candidate") needed or '
                'dlopened by "/system/lib64/libnativeloader.so" is not '
                'accessible for the namespace "classloader-namespace"':
            'blocked by namespace',
        'Authorization: Bearer secret-token https://user:pass@example.com/'
                'lib.so?token=secret':
            'open failed',
      };

      cases.forEach((text, expected) {
        final reason = describeLibraryProbeError(
          ArgumentError(text),
          candidate,
        );
        expect(reason, expected, reason: text);
        expect(reason, isNot(contains('/Users/secret')), reason: text);
        expect(reason, isNot(contains('secret')), reason: text);
      });
    });

    test('summaries are sanitized by the startup diagnostic buffer', () {
      final failures = BackendProbeFailures()
        ..add('lib\x00ggml\ncpu.so', 'not found')
        ..add(
          'https://user:pass@example.com/lib.so?token=secret',
          describeLibraryProbeError(
            ArgumentError(
              'Bearer secret https://user:pass@example.com/x?token=secret',
            ),
            'https://user:pass@example.com/lib.so?token=secret',
          ),
        );
      final buffer = StartupDiagnosticBuffer()
        ..record(
          'Backend module `cpu` not loaded from any candidate: '
          '${failures.describe()}.',
        );

      expect(buffer.entries, <String>[
        'Backend module `cpu` not loaded from any candidate: '
            'not found (lib ggml cpu.so); open failed (lib.so).',
      ]);
      expect(buffer.entries.single, isNot(contains('pass')));
      expect(buffer.entries.single, isNot(contains('Bearer')));
      expect(buffer.entries.single, isNot(contains('secret')));
    });

    test('candidate identity drops directories, queries and fragments', () {
      expect(
        probeCandidateIdentity('package:llamadart/cpu'),
        'package:llamadart/cpu',
      );
      expect(
        probeCandidateIdentity('/Users/secret/libggml-cpu.so?token=secret#f'),
        'libggml-cpu.so',
      );
      expect(
        probeCandidateIdentity('package:llamadart/cpu?token=secret'),
        'package:llamadart/cpu',
      );
    });

    test('probing returns the first accepted candidate', () {
      final library = DynamicLibrary.executable();
      final opened = <String>[];
      final accepted = <String>[];
      final failures = BackendProbeFailures()
        ..add('libearlier.so', 'file missing');

      final result = probeLibraryCandidates<String>(
        const <String>[
          '/Users/secret/libmissing.so',
          'librejected.so',
          '/Users/secret/libmissing.so',
          'libaccepted.so',
          'liblater.so',
        ],
        failures: failures,
        open: (candidate) {
          opened.add(candidate);
          if (candidate.contains('missing')) {
            throw ArgumentError(
              "Failed to load dynamic library '$candidate': $candidate: "
              'cannot open shared object file: No such file or directory',
            );
          }
          return library;
        },
        accept: (candidate, openedLibrary) {
          expect(openedLibrary, same(library));
          accepted.add(candidate);
          if (candidate == 'librejected.so') {
            failures.add(candidate, 'no `probe_symbol` export');
            return null;
          }
          return 'bound from $candidate';
        },
      );

      expect(result, 'bound from libaccepted.so');
      expect(opened, <String>[
        '/Users/secret/libmissing.so',
        'librejected.so',
        'libaccepted.so',
      ]);
      expect(accepted, <String>['librejected.so', 'libaccepted.so']);
      expect(
        failures.describe(),
        'file missing (libearlier.so); not found (libmissing.so); '
        'no `probe_symbol` export (librejected.so)',
      );
    });

    test('probing returns null when no candidate is accepted', () {
      final failures = BackendProbeFailures();
      var accepts = 0;

      final result = probeLibraryCandidates<bool>(
        const <String>['liba.so', 'libb.so'],
        failures: failures,
        open: (_) => DynamicLibrary.executable(),
        accept: (candidate, _) {
          accepts++;
          failures.add(candidate, 'rejected');
          return null;
        },
      );

      expect(result, isNull);
      expect(accepts, 2);
      expect(failures.describe(), 'rejected (liba.so, libb.so)');
      expect(
        probeLibraryCandidates<bool>(
          const <String>[],
          failures: failures,
          open: (_) => fail('no candidate to open'),
          accept: (_, _) => fail('no candidate to accept'),
        ),
        isNull,
      );
    });
  });

  group('Windows runtime load failures', () {
    final error126 = ArgumentError(
      "Couldn't resolve native function 'llama_backend_init' in "
      "'package:llamadart/llamadart' : Failed to load dynamic library "
      "'llamadart.dll': The specified module could not be found.\r\n "
      '(error code: 126).\n',
    );

    List<String> Function(List<String>) missingFrom(
      Set<String> missing, [
      List<String>? checked,
    ]) {
      return (names) {
        checked?.addAll(names);
        return [
          for (final name in names)
            if (missing.contains(name)) name,
        ];
      };
    }

    test('names the missing Visual C++ runtime on Windows x64', () {
      final checked = <String>[];
      final failure = llamaCppWindowsLoadFailure(
        error: error126,
        abi: Abi.windowsX64,
        missingWindowsLibraries: missingFrom({
          'msvcp140.dll',
          'vcruntime140_1.dll',
        }, checked),
      );

      expect(checked, [
        'msvcp140.dll',
        'vcruntime140.dll',
        'vcruntime140_1.dll',
      ]);
      expect(failure, isA<LlamaBackendInitializationException>());
      expect(
        failure!.message,
        "llama.cpp runtime could not be loaded on windows-x64: Couldn't "
        "resolve native function 'llama_backend_init' in "
        "'package:llamadart/llamadart' : Failed to load dynamic library "
        "'llamadart.dll': The specified module could not be found. It "
        'requires the latest Microsoft Visual C++ v14 Redistributable (x64), '
        'at least as new as the build tools of llamadart.dll, and '
        'msvcp140.dll, vcruntime140_1.dll could not be loaded; install '
        'https://aka.ms/vc14/vc_redist.x64.exe or ship those DLLs next to '
        'llamadart.dll.',
      );
    });

    test('Windows arm64 checks only the DLLs its libraries import', () {
      final checked = <String>[];
      final failure = llamaCppWindowsLoadFailure(
        error: error126,
        abi: Abi.windowsArm64,
        missingWindowsLibraries: missingFrom({'vcruntime140.dll'}, checked),
      );

      expect(checked, ['msvcp140.dll', 'vcruntime140.dll']);
      expect(failure!.message, contains('on windows-arm64:'));
      expect(failure.message, contains('Redistributable (arm64)'));
      expect(
        failure.message,
        contains('https://aka.ms/vc14/vc_redist.arm64.exe'),
      );
    });

    test('recognizes error 126 without an English system message', () {
      final failure = llamaCppWindowsLoadFailure(
        error: ArgumentError(
          "Couldn't resolve native function 'llama_backend_init' in "
          "'package:llamadart/llamadart' : Failed to load dynamic library "
          "'llamadart.dll': error code 126",
        ),
        abi: Abi.windowsX64,
        missingWindowsLibraries: missingFrom({'msvcp140.dll'}),
      );

      expect(failure!.message, contains("'llamadart.dll': error code 126."));
      expect(failure.message, contains('msvcp140.dll could not be loaded'));
    });

    test('does not treat error 1260 as error 126', () {
      final checked = <String>[];

      expect(
        llamaCppWindowsLoadFailure(
          error: ArgumentError(
            "Failed to load dynamic library 'llamadart.dll': This program is "
            'blocked by group policy.\r\n (error code: 1260).\n',
          ),
          abi: Abi.windowsX64,
          missingWindowsLibraries: missingFrom({'msvcp140.dll'}, checked),
        ),
        isNull,
      );
      expect(checked, isEmpty);
    });

    test('keeps the loader error when the runtime loads', () {
      expect(
        llamaCppWindowsLoadFailure(
          error: error126,
          abi: Abi.windowsX64,
          missingWindowsLibraries: missingFrom(const {}),
        ),
        isNull,
      );
    });

    test('ignores other errors and other platforms without probing', () {
      final checked = <String>[];
      final everythingMissing = missingFrom({
        'msvcp140.dll',
        'vcruntime140.dll',
        'vcruntime140_1.dll',
      }, checked);

      expect(
        llamaCppWindowsLoadFailure(
          error: ArgumentError(
            "Couldn't resolve native function 'llama_backend_init' in "
            "'package:llamadart/llamadart' : Failed to load dynamic library "
            "'llamadart.dll': %1 is not a valid Win32 application.\r\n "
            '(error code: 193).\n',
          ),
          abi: Abi.windowsX64,
          missingWindowsLibraries: everythingMissing,
        ),
        isNull,
      );
      expect(
        llamaCppWindowsLoadFailure(
          error: error126,
          abi: Abi.linuxX64,
          missingWindowsLibraries: everythingMissing,
        ),
        isNull,
      );
      expect(checked, isEmpty);
    });

    test(
      'the default check probes every Visual C++ DLL llama.cpp imports',
      () {
        // Off Windows none of these load, so the real check must report all
        // of them: this pins the list against the pinned Windows x64 PE
        // imports (MSVCP140, VCRUNTIME140, VCRUNTIME140_1).
        final failure = llamaCppWindowsLoadFailure(
          error: error126,
          abi: Abi.windowsX64,
        );

        expect(
          failure!.message,
          contains(
            'msvcp140.dll, vcruntime140.dll, vcruntime140_1.dll could not be '
            'loaded',
          ),
        );
      },
      skip: Platform.isWindows
          ? 'the Visual C++ runtime loads on Windows hosts'
          : false,
    );

    test('backend init reports the missing runtime instead of error 126', () {
      expect(
        () => runLlamaBackendInit(
          () => throw error126,
          abi: Abi.windowsX64,
          missingWindowsLibraries: missingFrom({'vcruntime140.dll'}),
        ),
        throwsA(
          isA<LlamaBackendInitializationException>().having(
            (error) => error.message,
            'message',
            contains('vcruntime140.dll could not be loaded'),
          ),
        ),
      );
    });

    test('backend init rethrows other failures unchanged', () {
      var calls = 0;
      runLlamaBackendInit(
        () => calls++,
        abi: Abi.windowsX64,
        missingWindowsLibraries: missingFrom({'msvcp140.dll'}),
      );
      expect(calls, 1);

      for (final error in [
        StateError('not a loader failure'),
        ArgumentError('not a loader failure'),
      ]) {
        expect(
          () => runLlamaBackendInit(
            () => throw error,
            abi: Abi.windowsX64,
            missingWindowsLibraries: missingFrom({'msvcp140.dll'}),
          ),
          throwsA(same(error)),
        );
      }
    });

    test('initializeBackend reports the missing runtime', () {
      final checked = <String>[];
      final service = LlamaCppService(
        backendInit: () => throw error126,
        abi: Abi.windowsArm64,
        missingWindowsLibraries: missingFrom({'msvcp140.dll'}, checked),
      );

      expect(
        service.initializeBackend,
        throwsA(
          isA<LlamaBackendInitializationException>().having(
            (error) => error.message,
            'message',
            contains('on windows-arm64:'),
          ),
        ),
      );
      expect(checked, ['msvcp140.dll', 'vcruntime140.dll']);
    });

    test('a failed Windows GPU module load names its missing loader', () {
      final moduleDirectory = Directory.systemTemp.createTempSync(
        'llamadart_backend_modules_',
      );
      addTearDown(() => moduleDirectory.deleteSync(recursive: true));
      final checked = <String>[];
      final service = LlamaCppService(
        isWindows: true,
        missingWindowsLibraries: missingFrom({'nvcuda.dll'}, checked),
      );

      expect(
        service.debugTryLoadBackendModuleForTesting(
          'cuda',
          moduleDirectory: moduleDirectory.path,
        ),
        isFalse,
      );
      expect(checked, ['nvcuda.dll']);
      expect(
        service.getStartupDiagnostics().last,
        allOf(
          startsWith('Backend module `cuda` not loaded from any candidate: '),
          endsWith(
            ' nvcuda.dll could not be loaded; install an NVIDIA driver.',
          ),
        ),
      );
    });

    test('names the loader a Windows GPU backend module could not load', () {
      final allMissing = missingFrom({'vulkan-1.dll', 'nvcuda.dll'});

      expect(
        describeMissingWindowsBackendLoader(
          'vulkan',
          isWindows: true,
          missingWindowsLibraries: allMissing,
        ),
        ' vulkan-1.dll could not be loaded; install a GPU driver that '
        'provides the Vulkan loader.',
      );
      expect(
        describeMissingWindowsBackendLoader(
          'cuda',
          isWindows: true,
          missingWindowsLibraries: allMissing,
        ),
        ' nvcuda.dll could not be loaded; install an NVIDIA driver.',
      );
    });

    test('adds nothing when the loader loads, off Windows or for CPU', () {
      final checked = <String>[];

      expect(
        describeMissingWindowsBackendLoader(
          'vulkan',
          isWindows: true,
          missingWindowsLibraries: missingFrom(const {}, checked),
        ),
        isEmpty,
      );
      expect(checked, ['vulkan-1.dll']);
      checked.clear();
      final allMissing = missingFrom({'vulkan-1.dll'}, checked);
      expect(
        describeMissingWindowsBackendLoader(
          'vulkan',
          isWindows: false,
          missingWindowsLibraries: allMissing,
        ),
        isEmpty,
      );
      expect(
        describeMissingWindowsBackendLoader(
          'cpu',
          isWindows: true,
          missingWindowsLibraries: allMissing,
        ),
        isEmpty,
      );
      expect(checked, isEmpty);
    });
  });
}
