part of 'runtime_setup_report.dart';

/// How a finding affects the setup paths checked by the report.
enum LlamaRuntimeDiagnosticSeverity {
  /// Prevents the core runtime from being used.
  blocks,

  /// Limits an otherwise loadable runtime or a particular backend.
  degrades,

  /// Leaves a setup prerequisite unverified.
  unknown,
}

/// A privacy-safe setup finding with actionable guidance.
final class LlamaRuntimeSetupIssue {
  const LlamaRuntimeSetupIssue._(
    this.code,
    this.severity,
    this.problem,
    this.fix,
  );

  /// A stable reason code.
  final String code;

  /// How the finding affects the runtime or route.
  final LlamaRuntimeDiagnosticSeverity severity;

  /// A description of the observed condition.
  final String problem;

  /// How to address the condition or verify an unchecked prerequisite.
  final String fix;

  /// An immutable JSON-compatible finding.
  Map<String, String> toJson() => Map.unmodifiable({
    'code': code,
    'severity': severity.name,
    'problem': problem,
    'fix': fix,
  });
}

/// Only bounded, renderer-safe facts cross the native observation boundary.
typedef MobileRuntimeObservation = ({
  String code,
  String packaging,
  String? defaultBackend,
  List<String> bundledBackends,
  String gpuUsability,
  String? cpuVariant,
  String? cApiVersion,
  String? dependency,
  List<String> limitations,
});

String _mobileStatus(
  MobileRuntimeObservation? check,
  List<LlamaRuntimeSetupIssue> issues,
) => switch (check?.code) {
  null => 'not_checked',
  'SURFACE_OBSERVED' =>
    issues.any(
          (issue) => issue.severity == LlamaRuntimeDiagnosticSeverity.degrades,
        )
        ? 'degraded'
        : 'ready',
  'UNPUBLISHED_ABI' => 'unavailable',
  'NOT_INSTALLED' => 'not_installed',
  'NOT_CHECKED' => 'unknown',
  _ => 'blocked',
};

List<LlamaRuntimeSetupIssue> _mobileIssues(
  MobileRuntimeObservation check,
  String os,
  String runtime,
) {
  const blocks = LlamaRuntimeDiagnosticSeverity.blocks;
  const degrades = LlamaRuntimeDiagnosticSeverity.degrades;
  const unknown = LlamaRuntimeDiagnosticSeverity.unknown;
  const rebuild =
      'Rebuild with the pinned native runtime or matching Apple companion.';
  return [
    if (check.code != 'SURFACE_OBSERVED')
      switch (check.code) {
        'UNPUBLISHED_ABI' => const LlamaRuntimeSetupIssue._(
          'UNPUBLISHED_ABI',
          blocks,
          'The runtime is unpublished for this ABI.',
          'Use a supported ABI or choose a runtime published for this device.',
        ),
        'NOT_INSTALLED' => LlamaRuntimeSetupIssue._(
          'NOT_INSTALLED',
          blocks,
          'The app could not find this runtime.',
          os == 'ios'
              ? 'Add the llamadart_${runtime}_flutter SwiftPM companion and rebuild.'
              : 'Include $runtime in llamadart_native_runtimes and rebuild.',
        ),
        'CPU_ISA_UNSUPPORTED' => const LlamaRuntimeSetupIssue._(
          'CPU_ISA_UNSUPPORTED',
          blocks,
          'The required Armv8.2 dot-product and FP16 features could not be confirmed.',
          'Use an Android arm64 device that reports asimddp, fphp and asimdhp on every core.',
        ),
        'NOT_CHECKED' => LlamaRuntimeSetupIssue._(
          'NOT_CHECKED',
          unknown,
          os == 'android' && runtime == 'litert_lm'
              ? 'LiteRT-LM is checked only after the app loads it. Opening it here would leave it in the process.'
              : 'This runtime was not already loaded or cleared for a temporary load.',
          'Verify the bundled runtime and its dependencies in the app build.',
        ),
        'SYMBOL_MISSING' ||
        'IDENTITY_NOT_ADMITTED' ||
        'ABI_UNKNOWN' => LlamaRuntimeSetupIssue._(
          check.code,
          blocks,
          'The required native exports or ABI could not be confirmed.',
          rebuild,
        ),
        _ => LlamaRuntimeSetupIssue._(
          check.code,
          blocks,
          check.dependency == null || check.dependency == 'other'
              ? 'The native loader could not open the runtime.'
              : 'The native loader could not access ${check.dependency}.',
          switch (check.code) {
            'LINKER_NAMESPACE_BLOCKED' =>
              'Check linker dependencies and the app manifest native library declarations.',
            'CODESIGN_OR_POLICY_BLOCKED' =>
              'Check that the embedded frameworks are signed with the app.',
            _ => rebuild,
          },
        ),
      },
    for (final limitation in check.limitations)
      switch (limitation) {
        'ANDROID_DEFAULT_CPU' => const LlamaRuntimeSetupIssue._(
          'ANDROID_DEFAULT_CPU',
          degrades,
          'llama.cpp auto selects CPU on Android by policy.',
          'Request an explicit GPU backend and validate it on the target device.',
        ),
        'IOS_SIMULATOR_METAL_DISABLED' => const LlamaRuntimeSetupIssue._(
          'IOS_SIMULATOR_METAL_DISABLED',
          degrades,
          'llama.cpp uses CPU on the iOS simulator.',
          'Use a physical iOS device to test Metal.',
        ),
        'BACKEND_NOT_BUNDLED' => const LlamaRuntimeSetupIssue._(
          'BACKEND_NOT_BUNDLED',
          degrades,
          'The pinned Android stable_diffusion release is CPU-only.',
          'Use CPU on Android or test an image runtime with GPU support on another platform.',
        ),
        'ANDROID_JNILIBS_NOT_EXTRACTED' => const LlamaRuntimeSetupIssue._(
          'ANDROID_JNILIBS_NOT_EXTRACTED',
          degrades,
          'Native libraries are loaded from an APK.',
          'Use packaging.jniLibs.useLegacyPackaging for filesystem sidecar discovery.',
        ),
        'ANDROID_OPENCL_NAMESPACE_UNKNOWN' => const LlamaRuntimeSetupIssue._(
          'ANDROID_OPENCL_NAMESPACE_UNKNOWN',
          unknown,
          'OpenCL linker access is unverified.',
          'Check the app manifest for an optional uses-native-library entry for libOpenCL.so.',
        ),
        'ANDROID_FASTRPC_NAMESPACE_UNKNOWN' => const LlamaRuntimeSetupIssue._(
          'ANDROID_FASTRPC_NAMESPACE_UNKNOWN',
          unknown,
          'Hexagon FastRPC linker access is unverified.',
          'Check the app manifest for an optional uses-native-library entry for libcdsprpc.so.',
        ),
        'NPU_EXTRACTION_DISABLED' => const LlamaRuntimeSetupIssue._(
          'NPU_EXTRACTION_DISABLED',
          degrades,
          'LiteRT-LM dispatch discovery needs extracted libraries.',
          'Set packaging.jniLibs.useLegacyPackaging and bundle a matching NPU dispatcher.',
        ),
        'NPU_DISPATCH_MISSING' => const LlamaRuntimeSetupIssue._(
          'NPU_DISPATCH_MISSING',
          degrades,
          'No LiteRT-LM NPU dispatcher was found beside the runtime.',
          'Bundle the matching NPU dispatcher, or use CPU or GPU.',
        ),
        'NPU_MULTIPLE_DISPATCHERS' => const LlamaRuntimeSetupIssue._(
          'NPU_MULTIPLE_DISPATCHERS',
          degrades,
          'More than one LiteRT-LM NPU dispatcher is bundled.',
          'Deliver one matching dispatcher per device.',
        ),
        'NPU_TENSOR_FIRMWARE_UNSUPPORTED' => const LlamaRuntimeSetupIssue._(
          'NPU_TENSOR_FIRMWARE_UNSUPPORTED',
          degrades,
          'Firmware does not meet the Tensor NPU policy.',
          'Use supported Android 16 or later firmware, or use CPU or GPU.',
        ),
        'NPU_DISPATCH_ABI_UNSUPPORTED' => const LlamaRuntimeSetupIssue._(
          'NPU_DISPATCH_ABI_UNSUPPORTED',
          degrades,
          'The LiteRT-LM dispatch placement ABI is unavailable.',
          rebuild,
        ),
        _ => const LlamaRuntimeSetupIssue._(
          'NPU_DISPATCH_UNVERIFIED',
          unknown,
          'LiteRT-LM NPU dispatch loadability is unverified.',
          'Verify dispatch on the target device with the intended model.',
        ),
      },
  ];
}

Map<String, Object?> _mobileCheckJson(LlamaRuntimeSetupRuntime runtime) =>
    Map.unmodifiable({
      'name': runtime.name,
      'status': runtime.status,
      'load_code': runtime.loadCode,
      'packaging': runtime.packaging,
      'default_backend': runtime.defaultBackend,
      'bundled_backends': runtime.bundledBackends,
      'gpu_usability': runtime.gpuUsability,
      'cpu_variant': ?runtime.cpuVariant,
      'c_api_version': ?runtime.cApiVersion,
      'issues': List.unmodifiable(
        runtime.issues.map((issue) => issue.toJson()),
      ),
    });

const _mobileObservations = {
  'selected_gpu': 'unknown',
  'model_capabilities': 'not_checked',
  'inference': 'not_checked',
};

List<Map<String, String>> _mobileRemediation(
  List<LlamaRuntimeSetupRuntime> runtimes,
) {
  final fixes = {
    for (final runtime in runtimes)
      for (final issue in runtime.issues) (issue.code, issue.fix),
  };
  return List.unmodifiable(
    fixes.map(
      (fix) =>
          Map<String, String>.unmodifiable({'code': fix.$1, 'hint': fix.$2}),
    ),
  );
}

String _mobileText(LlamaRuntimeSetupReport report) => [
  'llamadart mobile setup report (schema ${report.schemaVersion})',
  'Host: ${report.operatingSystem} ${report.operatingSystemVersion}'
      '${switch (report.androidApiLevel) {
        final api? => ' (API $api)',
        null => '',
      }}'
      '${switch (report.isSimulator) {
        true => ' (simulator)',
        false => ' (device)',
        null => '',
      }}'
      ' / ${report.architecture}',
  'Dart: ${report.dartVersion}; llamadart: ${report.packageVersion}',
  for (final runtime in report.runtimes) ...[
    '${runtime.name}: ${runtime.status}; ${runtime.loadCode}; '
        'expected ${runtime.expectedReleaseTag}; packaging ${runtime.packaging}'
        '${runtime.defaultBackend == null ? '' : '; policy default ${runtime.defaultBackend}'}'
        '${runtime.cpuVariant == null ? '' : '; CPU variant ${runtime.cpuVariant}'}'
        '${runtime.cApiVersion == null ? '' : '; C API ${runtime.cApiVersion}'}'
        '${runtime.bundledBackends.isEmpty ? '' : '; modules ${runtime.bundledBackends.join(', ')}'}'
        '; GPU usability ${runtime.gpuUsability}',
    for (final issue in runtime.issues) ...[
      '  [${issue.code}] ${issue.problem}',
      '  Fix: ${issue.fix}',
    ],
  ],
  'Unchecked: GPU drivers, model capabilities and inference',
].join('\n');
