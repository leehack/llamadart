@TestOn('vm')
library;

import 'package:llamadart/src/core/diagnostics/runtime_setup_report.dart';
import 'package:llamadart/src/platform/io/doctor_check_text.dart';
import 'package:llamadart/src/platform/io/native_diagnostics.dart';
import 'package:test/test.dart';

const _host = 'llamadart 0.36.0 native check: macOS 27.2.1 arm64, Dart 3.13.1';
const _caveat =
    'This checks that the native libraries load. It does not test a GPU, a model or your app.';

LlamaRuntimeSetupReport _setup({
  String os = 'macos',
  bool unavailable = false,
  Map<String, String> overrides = const {},
}) => buildRuntimeSetupReport(
  os: os,
  osVersion: '27.2.1',
  architecture: 'arm64',
  dartVersion: '3.13.1',
  packageVersion: '0.36.0',
  policies: [
    (name: 'llama_cpp', tag: 'v1.2.0-3', publication: 'published'),
    (
      name: 'litert_lm',
      tag: 'v0.21.0-3',
      publication: unavailable ? 'unavailable' : 'published',
    ),
    (name: 'stable_diffusion', tag: 'v0.5.0-1', publication: 'published'),
  ],
  environment: overrides,
);

Map<String, Object?> _result(
  String runtime, [
  String code = 'SURFACE_OBSERVED',
  Map<String, Object?> details = const {},
]) => nativeDiagnosticObservation(runtime, code, details: details);

final _llama = _result('llama_cpp', 'SURFACE_OBSERVED', {
  'identity': {
    'compiled_backends': ['cpu', 'metal'],
  },
});
final _lite = _result('litert_lm', 'SURFACE_OBSERVED', {
  'identity': {'c_api_version': '1.2.0'},
});

void main() {
  test('a startup timeout suggests retrying a busy computer', () {
    final check = nativeDiagnosticObservation('llama_cpp', 'PROBE_TIMEOUT');
    final report = doctorCheckTextReport(_setup(), [
      check,
    ], explicitRuntime: true);
    expect(report, contains('The check process did not start in time.'));
    expect(report, contains('This computer may be busy. Try again.'));
    expect(report, isNot(contains('Gatekeeper')));
  });

  test('golden for all three runtimes loading', () {
    expect(
      doctorCheckTextReport(_setup(), [
        _llama,
        _lite,
        _result('stable_diffusion'),
      ], explicitRuntime: false),
      '''
$_host
Result: all 3 runtimes loaded.

llama.cpp         OK      v1.2.0-3 expected; backends: cpu, metal

LiteRT-LM         OK      v0.21.0-3 expected; C API 1.2.0

stable-diffusion  OK      v0.5.0-1 expected

$_caveat''',
    );
  });

  test('golden for a load failure and only set overrides', () {
    expect(
      doctorCheckTextReport(
        _setup(
          os: 'linux',
          overrides: {
            'LLAMADART_NATIVE_LIB_DIR': '/private/ü ser\'s/CANARY',
            'UNRELATED_SECRET': 'CANARY',
          },
        ),
        [
          _llama,
          _lite,
          _result('stable_diffusion', 'VULKAN_LOADER_MISSING', {
            'missing_dependency': 'libvulkan.so.1',
          }),
        ],
        explicitRuntime: false,
      ),
      '''
llamadart 0.36.0 native check: Linux 27.2.1 arm64, Dart 3.13.1
Result: 1 of 3 runtimes failed to load.

llama.cpp         OK      v1.2.0-3 expected; backends: cpu, metal

LiteRT-LM         OK      v0.21.0-3 expected; C API 1.2.0

stable-diffusion  FAILED  VULKAN_LOADER_MISSING
    The Vulkan loader (libvulkan.so.1) could not be found.
    Fix: Install a Vulkan GPU driver or the libvulkan1 package on Debian or Ubuntu, or set llamadart_stable_diffusion_backends to [cpu] and rebuild.

$_caveat
Native overrides set: LLAMADART_NATIVE_LIB_DIR.''',
    );
  });

  test('golden for optional and unpublished runtimes', () {
    final setup = _setup(unavailable: true);
    final checks = [
      _llama,
      _result('litert_lm', 'ASSET_NOT_DECLARED'),
      _result('stable_diffusion', 'ASSET_NOT_DECLARED'),
    ];
    expect(
      doctorCheckHasFailures(setup, checks, explicitRuntime: false),
      isFalse,
    );
    expect(doctorCheckTextReport(setup, checks, explicitRuntime: false), '''
$_host
Result: 1 of 3 runtimes loaded.

llama.cpp         OK      v1.2.0-3 expected; backends: cpu, metal

LiteRT-LM         NOT INCLUDED
    This runtime is unpublished for this platform and architecture.

stable-diffusion  NOT INCLUDED
    The optional image runtime is absent from this build.
    To add it, include stable_diffusion in llamadart_native_runtimes and rebuild.

$_caveat''');
    expect(
      doctorCheckHasFailures(setup, [checks.last], explicitRuntime: true),
      isTrue,
    );
    expect(
      doctorCheckTextReport(setup, [checks.last], explicitRuntime: true),
      allOf(
        contains('Result: 1 of 1 runtime check failed.'),
        contains('NOT INCLUDED  ASSET_NOT_DECLARED'),
      ),
    );
  });

  test('golden for an app-linked runtime', () {
    expect(
      doctorCheckTextReport(_setup(), [
        _result('llama_cpp', 'LINKED_IN_PROCESS'),
      ], explicitRuntime: true),
      '''
$_host
Result: 0 of 1 runtime loaded.

llama.cpp         IN APP
    This runtime is linked into your app and can only be checked there.

$_caveat''',
    );
  });

  test('reports a loaded build mismatch as a failed check', () {
    expect(
      doctorCheckTextReport(_setup(), [
        _result('llama_cpp', 'IDENTITY_NOT_ADMITTED'),
      ], explicitRuntime: true),
      allOf(
        contains('Result: 1 of 1 runtime check failed.'),
        contains('FAILED  IDENTITY_NOT_ADMITTED'),
        contains(
          'The library loaded, but its build does not match what llamadart expects on macOS.',
        ),
        isNot(contains('failed to load')),
      ),
    );
  });

  test('LiteRT-LM Vulkan guidance names only applicable fixes', () {
    final report = doctorCheckTextReport(_setup(os: 'linux'), [
      _result('litert_lm', 'VULKAN_LOADER_MISSING'),
    ], explicitRuntime: true);
    expect(
      report,
      contains(
        'Fix: Install a Vulkan GPU driver or the libvulkan1 package on Debian or Ubuntu.',
      ),
    );
    expect(report, isNot(contains('llamadart_native_backends')));
  });

  test('Linux names the package for a missing libgomp', () {
    final report = doctorCheckTextReport(_setup(os: 'linux'), [
      _result('llama_cpp', 'DEPENDENCY_UNAVAILABLE', {
        'missing_dependency': 'libgomp.so.1',
      }),
    ], explicitRuntime: true);
    expect(report, contains('Install libgomp1 on Debian or Ubuntu'));
    expect(
      _result('llama_cpp', 'DEPENDENCY_UNAVAILABLE', {
        'missing_dependency': 'libgomp.so.1',
      })['remediation'],
      contains('/platforms/linux-prerequisites'),
    );
    expect(report, contains('/platforms/linux-prerequisites'));
  });

  test('Windows names a declared but missing bundled vcomp140.dll', () {
    final report = doctorCheckTextReport(_setup(os: 'windows'), [
      _result('llama_cpp', 'ARTIFACT_MISSING', {
        'emitted_assets': {
          'core': ['vcomp140'],
          'backends': [],
          'missing_files': ['vcomp140'],
        },
      }),
    ], explicitRuntime: true);
    expect(
      report,
      contains('The bundled vcomp140.dll declared for this build is missing.'),
    );
  });

  test('an unexplained published runtime omission remains a failure', () {
    final setup = _setup();
    final checks = [_result('litert_lm', 'ASSET_NOT_DECLARED')];
    expect(
      doctorCheckHasFailures(setup, checks, explicitRuntime: false),
      isTrue,
    );
    expect(
      doctorCheckTextReport(setup, checks, explicitRuntime: false),
      contains(
        'cannot distinguish a configured omission from an incomplete build',
      ),
    );
  });

  test('each failure code has a problem and fix on every applicable host', () {
    for (final code in nativeDiagnosticCodes.difference({
      'SURFACE_OBSERVED',
      'ASSET_NOT_DECLARED',
      'LINKED_IN_PROCESS',
    })) {
      final hosts = switch (code) {
        'GLIBC_VERSION_MISMATCH' || 'CUDA_RUNTIME_MISSING' => ['linux'],
        'VCRUNTIME_MISSING' => ['windows'],
        'MACOS_CODESIGN_OR_QUARANTINE' => ['macos'],
        'CPU_ISA_UNSUPPORTED' ||
        'VULKAN_LOADER_MISSING' => ['linux', 'windows'],
        _ => ['linux', 'windows', 'macos'],
      };
      for (final host in hosts) {
        final report = doctorCheckTextReport(_setup(os: host), [
          _result('llama_cpp', code),
        ], explicitRuntime: true);
        expect(
          report,
          matches(RegExp('FAILED  $code\n    .+\\.\n    Fix: .+\\.\n')),
          reason: '$host $code',
        );
        expect(
          report,
          isNot(contains('SURFACE_OBSERVED')),
          reason: '$host $code',
        );
      }
    }
  });

  test(
    'JSON marks reported runtimes checked and deduplicates remediation codes',
    () {
      final setup = _setup();
      final baseline = setup.toJson();
      final report = doctorCheckJsonReport(setup, [
        _result('llama_cpp', 'LOADER_FAILED'),
        _result('stable_diffusion', 'LOADER_FAILED'),
      ]);
      expect(
        (report['publication_policy'] as List).map(
          (policy) => policy['native_loading'],
        ),
        ['checked', 'not_checked', 'checked'],
      );
      expect((report['remediation'] as List).map((hint) => hint['code']), [
        'POLICY_ONLY',
        'RUNTIME_UNCHECKED',
        'LOADER_FAILED',
      ]);
      expect(setup.toJson(), baseline);
      expect(
        (baseline['publication_policy'] as List).map(
          (policy) => policy['native_loading'],
        ),
        ['not_checked', 'not_checked', 'not_checked'],
      );
    },
  );
}
