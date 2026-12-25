@TestOn('vm')
library;

import 'dart:convert';
import 'dart:io';

import 'package:llamadart/src/core/diagnostics/runtime_setup_report.dart';
import 'package:llamadart/src/platform/io/doctor_check_text.dart';
import 'package:llamadart/src/platform/io/native_diagnostics.dart';
import 'package:test/test.dart';

import '../../../../bin/doctor.dart' as doctor;

class _Output implements Stdout {
  final lines = <String>[];

  @override
  void writeln([Object? object = '']) => lines.add('$object');

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

const _host = 'llamadart 0.36.0 native check: macOS 27.2.1 arm64, Dart 3.13.1';
const _caveat =
    'This checks that the native libraries load. It does not test a GPU, a model or your app.';

LlamaRuntimeSetupReport _setup({
  String os = 'macos',
  bool unavailable = false,
  String architecture = 'arm64',
  String osVersion = '27.2.1',
  String stableDiffusionTag = 'v0.5.0-1',
  Map<String, String> overrides = const {},
}) => buildRuntimeSetupReport(
  os: os,
  osVersion: osVersion,
  architecture: architecture,
  dartVersion: '3.13.1',
  packageVersion: '0.36.0',
  policies: [
    (name: 'llama_cpp', tag: 'v1.2.0-3', publication: 'published'),
    (
      name: 'litert_lm',
      tag: 'v0.21.0-3',
      publication: unavailable ? 'unavailable' : 'published',
    ),
    (
      name: 'stable_diffusion',
      tag: stableDiffusionTag,
      publication: 'published',
    ),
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

List<Map<String, Object?>> _deviceGoldenChecks(String os) {
  final mac = os == 'macos';
  final linux = os == 'linux';
  final vulkanReason = linux ? 'VULKAN_SOFTWARE_ONLY' : 'VULKAN_LOADER_MISSING';
  final cpuDevices = [
    if (linux)
      {
        'backend': 'vulkan',
        'slot': 'VulkanAdapter0',
        'name': 'llvmpipe (LLVM 19.1.7, 256 bits)',
        'type': 'software',
        'usable': false,
        'selected_by_default': false,
        'reason': vulkanReason,
        'memory_total_bytes': null,
        'memory_free_bytes': null,
        'vulkan_api_version': null,
        'vulkan_loader_version': null,
      },
  ];
  Map<String, Object?> checked(String runtime, Map<String, Object?> devices) =>
      nativeDiagnosticObservation(
        runtime,
        'SURFACE_OBSERVED',
        phase: 'complete',
        marker: switch (runtime) {
          'llama_cpp' => 'tts_v1',
          'litert_lm' => 'callback_v2_finish_v1',
          _ => 'not_available',
        },
        details: {
          'identity': {
            'admitted': true,
            if (runtime == 'litert_lm') 'c_api_version': '1.2.0',
          },
          ...devices,
        },
      );
  return [
    checked(
      'llama_cpp',
      nativeDiagnosticDeviceResult(
        status: 'checked',
        usability: mac ? 'available' : 'unavailable',
        available: ['cpu', if (mac) 'metal'],
        selectedBackends: [mac ? 'metal' : 'cpu'],
        selectedSlots: [if (mac) 'MTL0'],
        selectionReason: mac ? null : vulkanReason,
        modelDependent: true,
        gpuReason: mac ? null : vulkanReason,
        devices: mac
            ? [
                {
                  'backend': 'metal',
                  'slot': 'MTL0',
                  'name': 'Apple M4 Max',
                  'type': 'gpu',
                  'usable': true,
                  'selected_by_default': true,
                  'reason': null,
                  'memory_total_bytes': 55662788608,
                  'memory_free_bytes': 55662313472,
                  'vulkan_api_version': null,
                  'vulkan_loader_version': null,
                },
              ]
            : cpuDevices,
        failures: [
          if (os == 'windows')
            {
              'backend': 'vulkan',
              'code': vulkanReason,
              'missing_dependency': 'vulkan-1.dll',
            },
        ],
      ),
    ),
    checked(
      'litert_lm',
      nativeDiagnosticDeviceResult(
        status: linux ? 'checked' : 'partial',
        usability: linux ? 'unavailable' : 'unknown',
        available: ['cpu', 'gpu'],
        selectedBackends: [mac ? 'gpu' : 'cpu'],
        selectionReason: mac ? null : 'PLATFORM_DEFAULT_CPU',
        modelDependent: true,
        gpuReason: linux ? vulkanReason : 'DEVICE_PROBE_UNSUPPORTED',
        devices: cpuDevices,
      ),
    ),
    if (linux)
      checked(
        'stable_diffusion',
        nativeDiagnosticDeviceResult(
          status: 'checked',
          usability: 'unavailable',
          available: ['cpu'],
          selectedBackends: ['cpu'],
          selectionReason: vulkanReason,
          modelDependent: true,
          gpuReason: vulkanReason,
          devices: cpuDevices,
        ),
      )
    else
      nativeDiagnosticObservation(
        'stable_diffusion',
        'ASSET_NOT_DECLARED',
        phase: 'declaration',
      ),
  ];
}

void main() {
  test('CLI progress requires devices and a terminal on stderr', () async {
    for (final (devices, terminal, expected) in [
      (true, true, ['Checking llama.cpp...']),
      (true, false, <String>[]),
      (false, true, <String>[]),
    ]) {
      final output = _Output();
      final errors = _Output();
      final previousExit = exitCode;
      try {
        await IOOverrides.runZoned(
          () => doctor.main([
            '--check',
            '--runtime',
            'llama_cpp',
            '--json',
            if (devices) '--devices',
          ], isStderrTerminal: () => terminal),
          stdout: () => output,
          stderr: () => errors,
        );
      } finally {
        exitCode = previousExit;
      }
      expect(errors.lines, expected);
      expect(jsonDecode(output.lines.single), isA<Map>());
    }
  });

  test('filter remedies say to unset variables', () {
    for (final (reason, hint) in [
      ('GPU_VISIBILITY_FILTER', 'Unset the reported visibility filter'),
      ('VULKAN_FILTER_INDEX_NOT_FOUND', 'Unset GGML_VK_VISIBLE_DEVICES'),
      ('VULKAN_ADAPTER_HIDDEN_BY_FILTER', 'Unset GGML_VK_VISIBLE_DEVICES'),
    ]) {
      expect(nativeDiagnosticDeviceAdvice[reason]!.$2, startsWith(hint));
    }
  });

  test('a failed CPU module is reported separately from GPU availability', () {
    final check = nativeDiagnosticObservation(
      'llama_cpp',
      'SURFACE_OBSERVED',
      details: nativeDiagnosticDeviceResult(
        status: 'partial',
        usability: 'available',
        selectedBackends: ['unknown'],
        failures: [
          {
            'backend': 'cpu',
            'code': 'BACKEND_MODULE_LOAD_FAILED',
            'missing_dependency': null,
          },
        ],
      ),
    );
    final report = doctorCheckTextReport(
      _setup(os: 'linux'),
      [check],
      explicitRuntime: true,
      probeDevices: true,
    );
    expect(report, contains('Default: unknown.'));
    expect(report, contains('cpu: BACKEND_MODULE_LOAD_FAILED.'));
    expect(report, isNot(contains('GPU: A bundled backend module')));
  });

  test('a BLAS module failure has its own line', () {
    final check = nativeDiagnosticObservation(
      'llama_cpp',
      'SURFACE_OBSERVED',
      details: nativeDiagnosticDeviceResult(
        status: 'checked',
        usability: 'unavailable',
        selectedBackends: ['cpu'],
        failures: [
          {
            'backend': 'blas',
            'code': 'BACKEND_MODULE_LOAD_FAILED',
            'missing_dependency': null,
          },
        ],
      ),
    );
    final report = doctorCheckTextReport(
      _setup(os: 'linux'),
      [check],
      explicitRuntime: true,
      probeDevices: true,
    );
    expect(report, contains('blas: BACKEND_MODULE_LOAD_FAILED.'));
    expect(report, isNot(contains('GPU: A bundled backend module')));
    expect(report, isNot(contains('Why CPU: A bundled backend module')));
  });

  for (final state in ['1-no-loader', '2-no-icd', '3-llvmpipe']) {
    test('Linux receipt $state qualifies LiteRT-LM GPU advice', () {
      final receipts =
          jsonDecode(
                File(
                  'test/fixtures/doctor_devices_linux_receipts.json',
                ).readAsStringSync(),
              )
              as Map;
      final check = (receipts[state] as Map).cast<String, Object?>();
      final report = doctorCheckTextReport(
        _setup(os: 'linux'),
        [check],
        explicitRuntime: true,
        probeDevices: true,
      );
      final unavailable = state != '2-no-icd';
      expect(
        report,
        contains(
          unavailable
              ? 'Backends: cpu, gpu (not usable here)'
              : 'Backends: cpu, gpu\n',
        ),
      );
      expect(report, isNot(contains('Pass ComputeDevice.gpu')));
      final json = doctorCheckJsonReport(_setup(os: 'linux'), [
        check,
      ], probeDevices: true);
      expect(
        json['remediation'],
        isNot(contains(containsPair('code', 'PLATFORM_DEFAULT_CPU'))),
      );
      expect((check['device_probe'] as Map)['available_backends'], [
        'cpu',
        'gpu',
      ]);
    });
  }

  test('a Vulkan driver failure can leave CPU selection known', () {
    final check = nativeDiagnosticObservation(
      'llama_cpp',
      'SURFACE_OBSERVED',
      details: nativeDiagnosticDeviceResult(
        status: 'partial',
        usability: 'unknown',
        selectedBackends: ['cpu'],
        selectionReason: 'VULKAN_DRIVER_UNAVAILABLE',
        gpuReason: 'VULKAN_DRIVER_UNAVAILABLE',
      ),
    );
    final report = doctorCheckTextReport(
      _setup(os: 'linux'),
      [check],
      explicitRuntime: true,
      probeDevices: true,
    );
    expect(
      report,
      contains('Why CPU: The Vulkan loader could not list devices.'),
    );
  });

  for (final os in ['macos', 'linux', 'windows']) {
    test('desktop device report golden for $os', () {
      final setup = _setup(
        os: os,
        architecture: os == 'macos' ? 'arm64' : 'x64',
        osVersion: switch (os) {
          'linux' => '6.14.0',
          'windows' => '10.0.22631',
          _ => '27.2.1',
        },
        stableDiffusionTag: 'v0.5.0-2',
      );
      final checks = _deviceGoldenChecks(os);
      final result = {
        'text': doctorCheckTextReport(
          setup,
          checks,
          explicitRuntime: false,
          probeDevices: true,
        ),
        'json': doctorCheckJsonReport(setup, checks, probeDevices: true),
      };
      final file = File('test/fixtures/doctor_devices_$os.json');
      final encoded = const JsonEncoder.withIndent('  ').convert(result);
      expect('$encoded\n', file.readAsStringSync().replaceAll('\r\n', '\n'));
    });
  }

  test('device text keeps the slot when a private name is omitted', () {
    final checked = _result('llama_cpp', 'SURFACE_OBSERVED', {
      'gpu_usability': 'available',
      'device_probe': {
        'status': 'checked',
        'available_backends': ['cpu', 'cuda', 'vulkan'],
        'default_selection': {
          'backends': ['cuda', 'vulkan'],
          'devices': ['CUDA0', 'Vulkan1'],
          'reason': null,
          'model_dependent': true,
        },
        'gpu_reason': null,
        'backend_failures': [],
        'env_filters_set': [],
        'devices': [
          {
            'backend': 'cuda',
            'slot': 'CUDA0',
            'name': null,
            'type': 'gpu',
            'usable': true,
            'selected_by_default': true,
            'reason': null,
            'memory_total_bytes': null,
            'memory_free_bytes': null,
            'vulkan_api_version': null,
            'vulkan_loader_version': null,
          },
          {
            'backend': 'vulkan',
            'slot': 'Vulkan1',
            'name': 'Apple M4 Max',
            'type': 'gpu',
            'usable': true,
            'selected_by_default': true,
            'reason': null,
            'memory_total_bytes': null,
            'memory_free_bytes': null,
            'vulkan_api_version': null,
            'vulkan_loader_version': null,
          },
        ],
      },
    });
    final report = doctorCheckTextReport(
      _setup(),
      [checked],
      explicitRuntime: true,
      probeDevices: true,
    );
    expect(report, contains('CUDA0 (name not shown, gpu)'));
    expect(report, contains('Default: cuda, vulkan (CUDA0, Vulkan1)'));
    expect(
      doctorCheckHasFailures(_setup(), [checked], explicitRuntime: true),
      isFalse,
    );
  });

  for (final code in ['CHILD_FAILED', 'PROBE_TIMEOUT']) {
    test('device-phase $code identifies the driver initialization phase', () {
      final result = nativeDiagnosticObservation(
        'llama_cpp',
        code,
        phase: 'devices',
      );
      final text = doctorCheckTextReport(
        _setup(),
        [result],
        explicitRuntime: true,
        probeDevices: true,
      );
      expect(text, contains('during GPU device initialization'));
      expect(
        doctorCheckHasFailures(_setup(), [result], explicitRuntime: true),
        isTrue,
      );
    });
  }
  test('device JSON keeps CPU fallback successful and deduplicates hints', () {
    final checks = [
      for (final runtime in ['llama_cpp', 'stable_diffusion'])
        _result(
          runtime,
          'SURFACE_OBSERVED',
          nativeDiagnosticDeviceResult(
            status: 'checked',
            usability: 'unavailable',
            available: ['cpu'],
            selectedBackends: ['cpu'],
            selectionReason: 'VULKAN_SOFTWARE_ONLY',
            gpuReason: 'VULKAN_SOFTWARE_ONLY',
          ),
        ),
    ];
    expect(
      doctorCheckHasFailures(_setup(), checks, explicitRuntime: false),
      isFalse,
    );
    final json = doctorCheckJsonReport(_setup(), checks, probeDevices: true);
    expect(json['scope'], 'desktop_native_device_check');
    expect(json['observations'], containsPair('gpu_usability', 'checked'));
    expect(json['observations'], containsPair('selected_backend', 'unknown'));
    expect(
      (json['remediation'] as List).where(
        (item) => item['code'] == 'VULKAN_SOFTWARE_ONLY',
      ),
      hasLength(1),
    );
    for (final check in (json['native_checks'] as List).cast<Map>()) {
      expect(check['selected_backend'], 'cpu');
      expect(check['selected_gpu'], 'none');
      expect(check['device_probe']['default_selection'], {
        'backends': ['cpu'],
        'devices': [],
        'reason': 'VULKAN_SOFTWARE_ONLY',
        'model_dependent': false,
      });
    }
  });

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
