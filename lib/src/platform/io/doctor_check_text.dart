import '../../core/diagnostics/runtime_setup_report.dart';
import 'native_diagnostics.dart';
import 'native_diagnostics_loader_errors.dart';
import 'native_load_failure_advice.dart';

const _runtimeLabels = {
  'llama_cpp': 'llama.cpp',
  'litert_lm': 'LiteRT-LM',
  'stable_diffusion': 'stable-diffusion',
};

/// Reports which runtime the terminal user is waiting for.
String doctorCheckProgressLine(String runtime) =>
    'Checking ${_runtimeLabels[runtime]}...';

/// Renders the check using only facts already admitted to the report.
String doctorCheckTextReport(
  LlamaRuntimeSetupReport setup,
  List<Map<String, Object?>> checks, {
  required bool explicitRuntime,
  bool probeDevices = false,
}) {
  final failed = [
    for (final check in checks)
      if (doctorCheckHasFailures(setup, [
        check,
      ], explicitRuntime: explicitRuntime))
        check,
  ];
  final loaded = checks
      .where((check) => check['code'] == 'SURFACE_OBSERVED')
      .length;
  final os = switch (setup.operatingSystem) {
    'macos' => 'macOS',
    'windows' => 'Windows',
    'linux' => 'Linux',
    _ => 'Unknown OS',
  };
  final runtimeNoun = checks.length == 1 ? 'runtime' : 'runtimes';
  final summary = switch (failed.length) {
    0 when loaded == checks.length && checks.length == 1 => '1 runtime loaded.',
    0 when loaded == checks.length => 'all $loaded runtimes loaded.',
    0 => '$loaded of ${checks.length} $runtimeNoun loaded.',
    _
        when failed.every(
          (check) => nativeDiagnosticLoaderFailureCodes.contains(check['code']),
        ) =>
      '${failed.length} of ${checks.length} $runtimeNoun failed to load.',
    _ =>
      '${failed.length} of ${checks.length} runtime ${checks.length == 1 ? 'check' : 'checks'} failed.',
  };
  final overrides = setup.overrides.entries
      .where((entry) => entry.value)
      .map((entry) => entry.key);
  final filters = {
    if (probeDevices)
      for (final check in checks)
        ...((check['device_probe'] as Map?)?['env_filters_set'] as List? ??
            const []),
  }.toList()..sort((a, b) => (a as String).compareTo(b as String));
  final checkLabel = probeDevices ? 'native & device check' : 'native check';
  return [
    'llamadart ${setup.packageVersion} $checkLabel: $os ${setup.operatingSystemVersion} ${setup.architecture}, Dart ${setup.dartVersion}',
    'Result: $summary',
    for (final check in checks) ...[
      '',
      ..._runtimeLines(
        setup,
        check,
        failed: failed.contains(check),
        probeDevices: probeDevices,
      ),
      if (probeDevices && check['device_probe'] is Map)
        ..._deviceLines(check, check['device_probe'] as Map),
    ],
    '',
    if (probeDevices)
      'This checks library loading and model-free backend/device visibility. Model placement, inference and your app require separate validation.'
    else
      'This checks that the native libraries load. It does not test a GPU, a model or your app.',
    if (overrides.isNotEmpty) 'Native overrides set: ${overrides.join(', ')}.',
    if (filters.isNotEmpty)
      'GPU visibility filters set: ${filters.join(', ')}.',
  ].join('\n');
}

List<String> _runtimeLines(
  LlamaRuntimeSetupReport setup,
  Map<String, Object?> check, {
  required bool failed,
  required bool probeDevices,
}) {
  final runtime = check['runtime'] as String;
  final code = check['code'] as String;
  final policy = setup.runtimes.firstWhere((policy) => policy.name == runtime);
  final label = _runtimeLabels[runtime]!.padRight(18);
  if (code == 'SURFACE_OBSERVED') {
    final identity = check['identity'] as Map;
    final emitted = check['emitted_assets'] as Map;
    final backends =
        identity['compiled_backends'] as List? ?? emitted['backends'] as List;
    final cApiVersion = identity['c_api_version'];
    final facts = [
      '${policy.expectedReleaseTag} expected',
      if (backends.isNotEmpty && !probeDevices)
        'backends: ${backends.join(', ')}',
      if (cApiVersion == 'legacy')
        'legacy C API'
      else if (cApiVersion != null)
        'C API $cApiVersion',
    ];
    return ['${label}OK      ${facts.join('; ')}'];
  }
  if (code == 'LINKED_IN_PROCESS') {
    return [
      '${label}IN APP',
      '    This runtime is linked into your app and can only be checked there.',
    ];
  }
  if (code == 'ASSET_NOT_DECLARED') {
    return [
      '${label}NOT INCLUDED${failed ? '  $code' : ''}',
      if (policy.publication == 'unavailable') ...[
        '    This runtime is unpublished for this platform and architecture.',
        if (failed)
          '    Fix: Run the check on a platform where this runtime is published.',
      ] else if (runtime == 'stable_diffusion') ...[
        '    The optional image runtime is absent from this build.',
        '    To add it, include stable_diffusion in llamadart_native_runtimes and rebuild.',
      ] else ...[
        '    The asset list cannot distinguish a configured omission from an incomplete build.',
        '    To add it, include $runtime in llamadart_native_runtimes and rebuild.',
      ],
    ];
  }
  if (probeDevices &&
      check['phase'] == 'devices' &&
      const {'CHILD_FAILED', 'PROBE_TIMEOUT'}.contains(code)) {
    return [
      '${label}FAILED  $code',
      code == 'PROBE_TIMEOUT'
          ? '    The library loaded, then timed out during GPU device initialization.'
          : '    The library loaded, then the child failed during GPU device initialization.',
      '    Fix: Check the GPU driver and retry. Use --check for a library load check.',
    ];
  }
  final advice = _failureAdvice(setup, check);
  return [
    '${label}FAILED  $code',
    '    ${advice.problem}',
    '    Fix: ${advice.fix}',
  ];
}

Iterable<String> _deviceLines(Map<String, Object?> check, Map probe) sync* {
  final unavailable = check['gpu_usability'] == 'unavailable';
  final available = [
    for (final backend in probe['available_backends'] as List)
      if (backend == 'gpu' && unavailable) 'gpu (not usable here)' else backend,
  ];
  final devices = (probe['devices'] as List).cast<Map>();
  final defaults = probe['default_selection'] as Map;
  final backends = defaults['backends'] as List;
  final selection = defaults['devices'] as List;
  final cpu = check['selected_backend'] == 'cpu';
  final reasons = nativeDiagnosticDeviceReasons(probe).toSet();
  yield '    Backends: ${available.isEmpty ? 'unknown' : available.join(', ')}';
  if (devices.isEmpty) {
    yield '    Devices: ${check['gpu_usability'] == 'unknown' ? 'unknown' : 'none'}';
  } else {
    yield '    Devices:';
    for (final device in devices) {
      final facts = [
        device['name'] ?? 'name not shown',
        device['type'],
        if (device['memory_total_bytes'] case final int bytes)
          '${(bytes / (1 << 30)).toStringAsFixed(1)} GiB total',
        if (device['memory_free_bytes'] case final int bytes)
          '${(bytes / (1 << 30)).toStringAsFixed(1)} GiB free',
        if (device['vulkan_api_version'] case final String version)
          'Vulkan $version',
        if (device['vulkan_loader_version'] case final String version)
          'loader $version',
      ];
      yield '      ${device['slot']} (${facts.join(', ')})';
      if (device['reason'] case final String reason) {
        final advice = nativeDiagnosticDeviceAdvice[reason];
        if (advice != null && !reasons.contains(reason)) {
          yield '        ${advice.$1}';
        }
      }
    }
  }
  final chosen = backends.isEmpty ? 'unknown' : backends.join(', ');
  final slots = selection.isEmpty ? '' : ' (${selection.join(', ')})';
  final qualification = defaults['model_dependent'] == true && !cpu
      ? '; actual placement depends on the model'
      : '';
  yield '    Default: $chosen$slots$qualification.';
  for (final reason in reasons) {
    final (problem, fix) = nativeDiagnosticDeviceAdvice[reason]!;
    yield '    ${cpu && reason == defaults['reason'] ? 'Why CPU' : 'GPU'}: $problem';
    if (nativeDiagnosticShowDeviceFix(check, reason)) yield '    Fix: $fix';
  }
  for (final failure in (probe['backend_failures'] as List).cast<Map>()) {
    final dependency = failure['missing_dependency'];
    yield '    ${failure['backend']}: ${failure['code']}${dependency == null ? '' : ' ($dependency)'}.';
  }
}

({String problem, String fix}) _failureAdvice(
  LlamaRuntimeSetupReport setup,
  Map<String, Object?> check,
) {
  final windows = setup.operatingSystem == 'windows';
  final macos = setup.operatingSystem == 'macos';
  final platform = windows
      ? 'Windows'
      : macos
      ? 'macOS'
      : 'Linux';
  final runtime = check['runtime'];
  final missingVcomp =
      windows &&
      ((check['emitted_assets'] as Map)['missing_files'] as List).contains(
        'vcomp140',
      );
  final expected = setup.runtimes
      .firstWhere((policy) => policy.name == runtime)
      .expectedReleaseTag;
  final shared = nativeLoadFailureAdvice(
    code: check['code'],
    operatingSystem: setup.operatingSystem,
    architecture: setup.architecture,
    runtime: runtime,
    expectedReleaseTag: expected,
    dependency: check['missing_dependency'],
    version: check['required_version'],
    osError: check['os_error'],
    missingVcomp: missingVcomp,
  );
  if (shared != null) {
    return shared;
  }
  final (problem, fix) = switch (check['code']) {
    'PROBE_TEMP_UNAVAILABLE' => (
      'The native check could not create a private temporary directory.',
      windows
          ? 'Set TEMP to a writable local directory and retry.'
          : 'Set TMPDIR to a writable local directory and retry.',
    ),
    'PROBE_HOST_UNAVAILABLE' => (
      'The $platform Dart process could not start the native check.',
      'Use the Dart SDK to run dart run llamadart:doctor --check from your app package.',
    ),
    'ASSET_DECLARATION_UNAVAILABLE' => (
      'Dart could not find the native asset list for $platform.',
      'Run dart pub get in your app package and rerun the doctor command so the build hook can prepare the native assets.',
    ),
    'ASSET_DECLARATION_INVALID' => (
      'Dart could not read a valid native asset list for $platform.',
      'Remove stale Dart build output for your app and rebuild with the current Dart SDK.',
    ),
    'CPU_ISA_UNSUPPORTED' => (
      'The $platform check could not confirm the CPU instructions required by the image runtime.',
      'Run the image runtime on a $platform x64 host with AVX2, FMA, F16C and BMI2.',
    ),
    'IDENTITY_NOT_ADMITTED' => (
      'The library loaded, but its build does not match what llamadart expects on $platform.',
      'Rebuild with the bundled runtime ($expected expected) and check any native overrides.',
    ),
    'ABI_UNKNOWN' => (
      'The library loaded, but llamadart could not recognise its native interface on $platform.',
      'Rebuild with the bundled runtime ($expected expected) and check any native overrides.',
    ),
    'CHILD_FAILED' => (
      'The $platform runtime check stopped before completing.',
      'Rebuild with the bundled runtime and retry the check before investigating the app.',
    ),
    'CHILD_PROTOCOL_INVALID' => (
      'The $platform runtime check did not return a valid result.',
      'Refresh the Dart package and rerun the check from the app package.',
    ),
    'PROBE_TIMEOUT' when check['phase'] == 'not_started' => (
      nativeDiagnosticStartupTimeoutProblem,
      nativeDiagnosticStartupTimeoutFix,
    ),
    'PROBE_TIMEOUT' => (
      'The $platform runtime check exceeded its time limit.',
      macos
          ? nativeDiagnosticGatekeeperHint
          : 'Move the Dart package and native assets to a responsive local disk and retry the check.',
    ),
    'TERMINATION_UNCONFIRMED' => (
      'The $platform runtime check could not confirm that its helper stopped.',
      windows
          ? 'Check Task Manager for the Dart helper before retrying.'
          : 'Check running Dart processes before retrying.',
    ),
    _ => throw const FormatException('Unrecognised native check failure code'),
  };
  return (problem: problem, fix: fix);
}
