@TestOn('vm')
library;

import 'dart:convert';
import 'dart:ffi';

import 'package:llamadart/src/backends/llama_cpp/runtime_admission.dart';
import 'package:llamadart/src/core/exceptions.dart';
import 'package:llamadart/src/hook/native_release_pins.dart';
import 'package:llamadart/src/platform/io/native_diagnostics.dart';
import 'package:llamadart/src/platform/io/native_diagnostics_probe.dart';
import 'package:test/test.dart';

class FakeLibrary implements NativeDiagnosticLibrary {
  final List<String> calls = [];
  String? missing;
  int tts = 1;
  int callback = 2;
  int finish = 1;
  String llamaCommit = admittedLlamaCppCommit;
  String sdCommit = stableDiffusionRuntimeCommit;
  ({int major, int minor, int patch})? version = (major: 1, minor: 2, patch: 0);
  bool invalidVersion = false;

  @override
  ({int major, int minor, int patch})? liteRtLmVersion() {
    if (invalidVersion) throw LlamaUnsupportedException('private-user');
    return version;
  }

  @override
  String? identityString(String name) => switch (name) {
    'llama_dart_build_identity' =>
      'llamadart-native-build/1;llama.cpp=$llamaCommit;backends=metal,cpu,private-user;',
    'sd_commit' => sdCommit,
    'sd_version' => '0.5.0',
    _ => null,
  };
  @override
  bool hasSymbol(String name) {
    calls.add('symbol:$name');
    return name != missing;
  }

  @override
  int marker(String name) {
    calls.add('marker:$name');
    return switch (name) {
      'llama_dart_tts_api_version' => tts,
      'stream_proxy_callback_abi_version' => callback,
      'stream_proxy_finish_reason_abi_version' => finish,
      'litert_lm_native_in_process_litert_abi_version' => 1,
      _ => throw StateError('Unexpected native call: $name'),
    };
  }
}

void main() {
  test('Linux and Windows x64 wire the preflight before opening files', () {
    for (final abi in [Abi.linuxX64, Abi.windowsX64]) {
      final calls = <Object>[];
      final result = probeNativeDiagnostic(
        'stable_diffusion',
        const NativeDiagnosticTarget('/probe', '/probe', []),
        abi: abi,
        exists: (_) => true,
        open: (_) => fail('opened with unsupported processor'),
        readCpuInfo: () {
          calls.add('cpuinfo');
          return 'flags : avx2 fma f16c';
        },
        windowsCpuFeature: (feature) {
          calls.add(feature);
          return false;
        },
      );
      expect(result['code'], 'CPU_ISA_UNSUPPORTED');
      expect(calls, abi == Abi.linuxX64 ? ['cpuinfo'] : [40]);
    }
  });

  test(
    'six hexadecimal digits are insufficient to admit the image runtime',
    () {
      final result = probeNativeDiagnostic(
        'stable_diffusion',
        const NativeDiagnosticTarget('/probe', '/probe', []),
        exists: (_) => true,
        open: (_) =>
            FakeLibrary()
              ..sdCommit = stableDiffusionRuntimeCommit.substring(0, 6),
        cpuSupported: () => true,
      );
      expect(result['code'], 'IDENTITY_NOT_ADMITTED');
    },
  );

  test('Windows probes Vulkan only after an image DLL and its VC++ checks', () {
    final calls = <List<String>>[];
    const image = r'C:\bundle\stable-diffusion.dll';
    final result = probeNativeDiagnostic(
      'stable_diffusion',
      const NativeDiagnosticTarget(image, image, []),
      abi: Abi.windowsX64,
      operatingSystem: 'windows',
      exists: (_) => true,
      open: (_) => throw ArgumentError('error code 126'),
      cpuSupported: () => true,
      missingWindowsLibraries: (names) {
        calls.add(names);
        return names.where((name) => name == 'vulkan-1.dll').toList();
      },
    );
    expect(calls, [
      [
        'msvcp140.dll',
        'vcruntime140.dll',
        'vcruntime140_1.dll',
        'msvcp140_codecvt_ids.dll',
      ],
      ['vulkan-1.dll'],
    ]);
    expect(result['code'], 'VULKAN_LOADER_MISSING');
    expect(result['missing_dependency'], 'vulkan-1.dll');
  });

  test(
    'Windows image companions never probe a Vulkan import they do not use',
    () {
      const image = r'C:\bundle\stable-diffusion.dll';
      const vc = r'C:\bundle\msvcp140.dll';
      final result = probeNativeDiagnostic(
        'stable_diffusion',
        const NativeDiagnosticTarget(image, image, [vc]),
        abi: Abi.windowsX64,
        operatingSystem: 'windows',
        exists: (_) => true,
        cpuSupported: () => true,
        open: (file) {
          expect(file, vc);
          throw ArgumentError('error code 126');
        },
        missingWindowsLibraries: (names) {
          expect(names, ['vcruntime140.dll', 'vcruntime140_1.dll']);
          return [];
        },
      );
      expect(result['code'], 'DEPENDENCY_UNAVAILABLE');
      expect(result['missing_dependency'], isNull);
    },
  );

  test('Windows llama.cpp core never blames an unopened Vulkan module', () {
    const base = r'C:\bundle\ggml-base.dll';
    const ggml = r'C:\bundle\ggml.dll';
    const llama = r'C:\bundle\llama.dll';
    const wrapper = r'C:\bundle\llamadart.dll';
    for (final file in [base, ggml, llama, wrapper]) {
      final calls = <String>[];
      final result = probeNativeDiagnostic(
        'llama_cpp',
        const NativeDiagnosticTarget(
          llama,
          wrapper,
          [base, ggml],
          backends: ['vulkan'],
        ),
        abi: Abi.windowsX64,
        operatingSystem: 'windows',
        exists: (_) => true,
        open: (candidate) => candidate == file
            ? throw ArgumentError('error code 126')
            : FakeLibrary(),
        missingWindowsLibraries: (names) {
          calls.addAll(names);
          return names.where((name) => name == 'vulkan-1.dll').toList();
        },
      );
      expect(calls, isNot(contains('vulkan-1.dll')), reason: file);
      expect(result['code'], 'DEPENDENCY_UNAVAILABLE', reason: file);
      expect(result['missing_dependency'], isNull, reason: file);
    }
  });

  test('Windows x64 names an absent app-local VCOMP from ggml-base', () {
    const base = r'C:\bundle\ggml-base.dll';
    const llama = r'C:\bundle\llama.dll';
    const wrapper = r'C:\bundle\llamadart.dll';
    for (final abi in [Abi.windowsX64, Abi.windowsArm64]) {
      final result = probeNativeDiagnostic(
        'llama_cpp',
        const NativeDiagnosticTarget(llama, wrapper, [base]),
        abi: abi,
        operatingSystem: 'windows',
        exists: (_) => true,
        open: (_) => throw ArgumentError('error code 126'),
        missingWindowsLibraries: (names) =>
            names.where((name) => name == 'vcomp140.dll').toList(),
      );
      expect(
        result['code'],
        abi == Abi.windowsX64 ? 'VCRUNTIME_MISSING' : 'DEPENDENCY_UNAVAILABLE',
      );
      expect(
        result['missing_dependency'],
        abi == Abi.windowsX64 ? 'vcomp140.dll' : null,
      );
    }
  });

  test(
    'Windows LiteRT-LM loader evidence names only imports of the failed DLL',
    () {
      const liteRt = r'C:\bundle\LiteRtLm.dll';
      const dxil = r'C:\bundle\dxil.dll';
      for (final (failed, missingVc) in [
        (liteRt, true),
        (liteRt, false),
        (dxil, false),
      ]) {
        final calls = <String>[];
        final result = probeNativeDiagnostic(
          'litert_lm',
          const NativeDiagnosticTarget(liteRt, liteRt, [dxil]),
          abi: Abi.windowsX64,
          operatingSystem: 'windows',
          exists: (_) => true,
          open: (file) => file == failed
              ? throw ArgumentError('error code 126')
              : FakeLibrary(),
          missingWindowsLibraries: (names) {
            calls.addAll(names);
            return names
                .where(
                  (name) =>
                      name == 'dxil.dll' ||
                      (missingVc && name == 'vcruntime140_threads.dll'),
                )
                .toList();
          },
        );
        expect(
          calls,
          failed == liteRt
              ? [
                  'msvcp140.dll',
                  'vcruntime140.dll',
                  'vcruntime140_1.dll',
                  'vcruntime140_threads.dll',
                ]
              : isEmpty,
        );
        expect(
          result['missing_dependency'],
          missingVc ? 'vcruntime140_threads.dll' : null,
        );
      }
    },
  );

  test('Windows llama.cpp opens app-local DLLs in their import order', () {
    const paths = {
      'llamadart': r'C:\bundle\llama.dll',
      'llamadart_wrapper': r'C:\bundle\llamadart.dll',
      'ggml-base': r'C:\bundle\ggml-base.dll',
      'ggml': r'C:\bundle\ggml.dll',
      'llama-common': r'C:\bundle\llama-common.dll',
      'mtmd': r'C:\bundle\mtmd.dll',
      'vcruntime140': r'C:\bundle\vcruntime140.dll',
      'vcruntime140_1': r'C:\bundle\vcruntime140_1.dll',
      'msvcp140': r'C:\bundle\msvcp140.dll',
      'vcomp140': r'C:\bundle\vcomp140.dll',
    };
    final target = parseNativeDiagnosticManifest(
      jsonEncode({
        'format-version': [1, 0, 0],
        'native-assets': {
          'windows_x64': {
            for (final item in paths.entries)
              'package:llamadart/${item.key}': ['absolute', item.value],
          },
        },
      }),
      'windows_x64',
      'llama_cpp',
    )!;
    final opened = <String>[];
    final result = probeNativeDiagnostic(
      'llama_cpp',
      target,
      operatingSystem: 'windows',
      abi: Abi.windowsX64,
      exists: (_) => true,
      open: (file) {
        opened.add(file);
        return FakeLibrary();
      },
    );
    expect(result['code'], 'SURFACE_OBSERVED');
    expect(
      result['emitted_assets'],
      containsPair('core', contains('vcomp140')),
    );
    expect(opened, [
      for (final name in [
        'vcruntime140',
        'vcruntime140_1',
        'msvcp140',
        'vcomp140',
        'ggml-base',
        'ggml',
        'llamadart',
        'llama-common',
        'mtmd',
        'llamadart_wrapper',
      ])
        paths[name],
    ]);
  });

  const target = NativeDiagnosticTarget('/primary', '/wrapper', ['/companion']);
  test(
    'opens only declared files in order and calls only static ABI markers',
    () {
      for (final runtime in nativeDiagnosticRuntimes) {
        final library = FakeLibrary();
        final opened = <String>[];
        final phases = <String>[];
        final report = probeNativeDiagnostic(
          runtime,
          target,
          exists: (_) => true,
          cpuSupported: () => true,
          open: (file) {
            opened.add(file);
            return library;
          },
          onPhase: phases.add,
        );
        expect(opened, ['/companion', '/primary', '/wrapper']);
        expect(report['code'], 'SURFACE_OBSERVED');
        expect(phases, ['open', 'symbols', 'abi', 'complete']);
        expect(
          library.calls.where((c) => c.startsWith('marker:')).toList(),
          switch (runtime) {
            'llama_cpp' => ['marker:llama_dart_tts_api_version'],
            'litert_lm' => [
              'marker:stream_proxy_callback_abi_version',
              'marker:stream_proxy_finish_reason_abi_version',
              'marker:litert_lm_native_in_process_litert_abi_version',
            ],
            _ => <String>[],
          },
        );
        expect(report['inference'], 'not_checked');
      }
    },
  );
  test(
    'missing files and symbols stop before marker/engine initialization',
    () {
      var opened = false;
      expect(
        probeNativeDiagnostic(
          'llama_cpp',
          target,
          exists: (_) => false,
          open: (_) {
            opened = true;
            return FakeLibrary();
          },
        )['code'],
        'ARTIFACT_MISSING',
      );
      expect(opened, isFalse);
      final library = FakeLibrary()..missing = 'llama_decode';
      expect(
        probeNativeDiagnostic(
          'llama_cpp',
          target,
          exists: (_) => true,
          cpuSupported: () => true,
          open: (_) => library,
        )['code'],
        'SYMBOL_MISSING',
      );
      expect(library.calls.where((c) => c.startsWith('marker:')), isEmpty);
    },
  );
  test('probes v2 stable_diffusion exports and rejects missing creation', () {
    for (final missing in [null, 'sd_dart_ctx_create_v2']) {
      final library = FakeLibrary()..missing = missing;
      final report = probeNativeDiagnostic(
        'stable_diffusion',
        target,
        exists: (_) => true,
        open: (_) => library,
      );
      expect(
        report['code'],
        missing == null ? 'SURFACE_OBSERVED' : 'SYMBOL_MISSING',
      );
      if (missing == null) {
        expect(
          library.calls,
          containsAll([
            'symbol:sd_dart_ctx_create_v2',
            'symbol:sd_dart_generate_image_v2',
          ]),
        );
      }
    }
  });

  test(
    'unknown marker versions fail their surface without inventing release identity',
    () {
      for (final runtime in ['llama_cpp', 'litert_lm']) {
        final library = FakeLibrary()
          ..tts = 999
          ..callback = 999;
        final report = probeNativeDiagnostic(
          runtime,
          target,
          exists: (_) => true,
          cpuSupported: () => true,
          open: (_) => library,
        );
        expect(report['code'], 'ABI_UNKNOWN');
        expect(report['loaded_release'], 'unknown');
        expect(jsonEncode(report), isNot(contains('999')));
      }
    },
  );
  test(
    'loader diagnostics retain neither dependency names nor secret symbols',
    () {
      for (final (error, code) in [
        (
          'Library not loaded: /Users/private-user/PRIVATE_TOKEN.dylib\n  Referenced from: /primary',
          'DEPENDENCY_UNAVAILABLE',
        ),
        ('wrong ELF class: PRIVATE_TOKEN', 'BINARY_INCOMPATIBLE'),
        ('undefined symbol: PRIVATE_TOKEN', 'LOADER_FAILED'),
        ('https://private.invalid/?token=PRIVATE_TOKEN', 'LOADER_FAILED'),
      ]) {
        final result = probeNativeDiagnostic(
          'llama_cpp',
          target,
          exists: (_) => true,
          cpuSupported: () => true,
          open: (_) => throw ArgumentError(error),
          operatingSystem: error.startsWith('Library') ? 'macos' : 'linux',
        );
        expect(result['code'], code);
        expect(jsonEncode(result), isNot(contains('PRIVATE_TOKEN')));
        expect(jsonEncode(result), isNot(contains('private-user')));
      }
    },
  );
  test('reports only safe identity fields and applies admission', () {
    for (final (runtime, library, admitted) in [
      ('llama_cpp', FakeLibrary(), true),
      ('llama_cpp', FakeLibrary()..llamaCommit = '0' * 40, false),
      ('litert_lm', FakeLibrary(), true),
      ('litert_lm', FakeLibrary()..version = null, true),
      ('litert_lm', FakeLibrary()..invalidVersion = true, false),
      (
        'stable_diffusion',
        FakeLibrary()..sdCommit = stableDiffusionRuntimeCommit.substring(0, 7),
        true,
      ),
      ('stable_diffusion', FakeLibrary()..sdCommit = '0' * 40, false),
    ]) {
      final report = probeNativeDiagnostic(
        runtime,
        target,
        exists: (_) => true,
        open: (_) => library,
        cpuSupported: () => true,
      );
      expect(
        report['code'],
        admitted ? 'SURFACE_OBSERVED' : 'IDENTITY_NOT_ADMITTED',
      );
      expect(report['identity'], containsPair('admitted', admitted));
      expect(jsonEncode(report), isNot(contains('private-user')));
      if (runtime == 'stable_diffusion' && admitted) {
        expect(report['identity'], isNot(contains('upstream_commit')));
      }
    }
  });

  test(
    'image CPU preflight refuses the runtime before opening any library',
    () {
      final result = probeNativeDiagnostic(
        'stable_diffusion',
        target,
        exists: (_) => true,
        open: (_) => fail('opened library'),
        cpuSupported: () => false,
      );
      expect(result['code'], 'CPU_ISA_UNSUPPORTED');
    },
  );

  test('phase IPC failure is not mislabeled as a native loader failure', () {
    expect(
      () => probeNativeDiagnostic(
        'llama_cpp',
        target,
        exists: (_) => true,
        open: (_) => FakeLibrary(),
        onPhase: (_) => throw StateError('PRIVATE_DIAGNOSTIC_TOKEN'),
      ),
      throwsException,
    );
  });
}
