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

/// A model-free observation of a GPU in an opt-in mobile setup report.
final class LlamaRuntimeSetupDevice {
  const LlamaRuntimeSetupDevice._({
    required this.slot,
    required this.backend,
    required this.name,
    required this.type,
    required this.usable,
    required this.selectedByDefault,
    required this.reason,
    required this.memoryTotalBytes,
    required this.memoryFreeBytes,
    required this.vulkanApiVersion,
    required this.vulkanLoaderVersion,
  });

  /// Probe-local slot, such as `Vulkan0` or `MTL0`.
  final String slot;

  /// Backend the observation concerns (`vulkan` or `metal`).
  final String backend;

  /// Sanitized device description, or null when it cannot be shared safely.
  final String? name;

  /// `gpu`, `integrated_gpu`, `accelerator`, `software`, or `unknown`.
  final String type;

  /// Whether the device meets the observed setup prerequisites. Null means
  /// unknown. This does not establish model compatibility or inference.
  final bool? usable;

  /// Whether the runtime's default device policy selects this slot.
  final bool selectedByDefault;

  /// Stable reason code for a known refusal, limitation, or unchecked fact.
  final String? reason;

  /// Bounded total memory reported by the driver, in bytes, when available.
  final int? memoryTotalBytes;

  /// Bounded free memory reported by the driver, in bytes, when available.
  final int? memoryFreeBytes;

  /// The device's Vulkan API version as `major.minor`, when available.
  final String? vulkanApiVersion;

  /// The Vulkan instance loader version as `major.minor`, when available.
  final String? vulkanLoaderVersion;

  /// An immutable JSON-compatible device snapshot.
  Map<String, Object?> toJson() => Map.unmodifiable({
    'slot': slot,
    'backend': backend,
    'name': name,
    'type': type,
    'usable': usable,
    'selected_by_default': selectedByDefault,
    'reason': reason,
    'memory_total_bytes': memoryTotalBytes,
    'memory_free_bytes': memoryFreeBytes,
    'vulkan_api_version': vulkanApiVersion,
    'vulkan_loader_version': vulkanLoaderVersion,
  });
}

/// Constructs a report device from renderer-safe probe facts.
LlamaRuntimeSetupDevice buildRuntimeSetupDevice({
  required String slot,
  required String backend,
  required String? name,
  required String type,
  required bool? usable,
  bool selectedByDefault = false,
  String? reason,
  int? memoryTotalBytes,
  int? memoryFreeBytes,
  String? vulkanApiVersion,
  String? vulkanLoaderVersion,
}) => LlamaRuntimeSetupDevice._(
  slot: slot,
  backend: backend,
  name: name,
  type: type,
  usable: usable,
  selectedByDefault: selectedByDefault,
  reason: reason,
  memoryTotalBytes: memoryTotalBytes,
  memoryFreeBytes: memoryFreeBytes,
  vulkanApiVersion: vulkanApiVersion,
  vulkanLoaderVersion: vulkanLoaderVersion,
);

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
  List<LlamaRuntimeSetupDevice> devices,
  bool canTryAdrenoOpenCl,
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
        'DEVICE_PROBE_UNSUPPORTED' => LlamaRuntimeSetupIssue._(
          limitation,
          unknown,
          os == 'ios' && runtime == 'llama_cpp'
              ? 'The bundled llama.cpp runtime cannot list Metal devices safely.'
              : 'This runtime does not expose a supported device probe.',
          'Verify GPU startup with the intended model and backend on this device.',
        ),
        'DEVICE_PROBE_FAILED' => const LlamaRuntimeSetupIssue._(
          'DEVICE_PROBE_FAILED',
          unknown,
          'Device enumeration could not complete.',
          'Check the installed runtime and GPU driver, then retry.',
        ),
        'VULKAN_NO_DEVICES' => const LlamaRuntimeSetupIssue._(
          'VULKAN_NO_DEVICES',
          degrades,
          'No Vulkan device usable by llama.cpp was found. The probe cannot distinguish missing driver support, software-only Vulkan, or a device the probe excluded.',
          'Use CPU or verify Vulkan support on the target device.',
        ),
        'VULKAN_LOADER_MISSING' => const LlamaRuntimeSetupIssue._(
          'VULKAN_LOADER_MISSING',
          degrades,
          'The Vulkan loader was unavailable to the runtime.',
          'Check Vulkan support on the target device or use CPU.',
        ),
        'VULKAN_DRIVER_UNAVAILABLE' => const LlamaRuntimeSetupIssue._(
          'VULKAN_DRIVER_UNAVAILABLE',
          unknown,
          'The Vulkan loader or driver could not complete device enumeration.',
          'Check Vulkan support on the target device or use CPU.',
        ),
        'VULKAN_BACKEND_NOT_BUNDLED' => const LlamaRuntimeSetupIssue._(
          'VULKAN_BACKEND_NOT_BUNDLED',
          degrades,
          'The app did not bundle the llama.cpp Vulkan backend.',
          'Bundle the Android Vulkan backend to use an eligible device.',
        ),
        'VULKAN_BACKEND_UNVERIFIED' => const LlamaRuntimeSetupIssue._(
          'VULKAN_BACKEND_UNVERIFIED',
          unknown,
          'The app inventory could not confirm the llama.cpp Vulkan backend.',
          'Check the app build for the Android Vulkan backend.',
        ),
        'ANDROID_QUALCOMM_VULKAN_REFUSED' => LlamaRuntimeSetupIssue._(
          'ANDROID_QUALCOMM_VULKAN_REFUSED',
          degrades,
          'llama.cpp refuses the Qualcomm proprietary Vulkan driver on Android.',
          check.canTryAdrenoOpenCl
              ? 'Use CPU, or explicitly select GpuBackend.opencl if the app bundles OpenCL and the Adreno driver is supported.'
              : 'Use the CPU backend on this device.',
        ),
        'ANDROID_IMAGINATION_VULKAN_REFUSED' => const LlamaRuntimeSetupIssue._(
          'ANDROID_IMAGINATION_VULKAN_REFUSED',
          degrades,
          'llama.cpp refuses the proprietary PowerVR Vulkan driver on Android.',
          'Use the CPU backend on this device.',
        ),
        'VULKAN_BELOW_1_2' => const LlamaRuntimeSetupIssue._(
          'VULKAN_BELOW_1_2',
          degrades,
          'llama.cpp needs Vulkan 1.2 or later from the loader and the device driver.',
          'Use a supported driver and device or use CPU.',
        ),
        'VULKAN_SOFTWARE_ONLY' ||
        'VULKAN_SOFTWARE_DEVICE' => LlamaRuntimeSetupIssue._(
          limitation,
          degrades,
          'The probe returned a software Vulkan device.',
          'Use a hardware Vulkan device or use CPU.',
        ),
        'OPENCL_ADRENO_750_REFUSED' => const LlamaRuntimeSetupIssue._(
          'OPENCL_ADRENO_750_REFUSED',
          degrades,
          'The Vulkan device name identifies Adreno 750, which llama.cpp refuses on OpenCL.',
          'Use the CPU backend on this device.',
        ),
        'ANDROID_MALI_SUBGROUP_PROMPT_CAP' => const LlamaRuntimeSetupIssue._(
          'ANDROID_MALI_SUBGROUP_PROMPT_CAP',
          degrades,
          'The Mali subgroup size can trigger llama.cpp’s conservative 8-token Vulkan prompt micro-batch.',
          'Validate the intended model and Vulkan settings on this device.',
        ),
        'METAL_BACKEND_UNAVAILABLE' => const LlamaRuntimeSetupIssue._(
          'METAL_BACKEND_UNAVAILABLE',
          degrades,
          'llama.cpp has no registered Metal GPU backend.',
          'Use CPU or verify the Metal runtime on a supported physical iOS device.',
        ),
        'METAL_NO_DEVICES' => LlamaRuntimeSetupIssue._(
          'METAL_NO_DEVICES',
          degrades,
          runtime == 'llama_cpp'
              ? 'llama.cpp reported no Metal GPU.'
              : 'The image runtime reported no Metal GPU.',
          'Use CPU or verify the Metal runtime on a supported physical iOS device.',
        ),
        'IOS_SIMULATOR_DEVICE_PROBE_SKIPPED' => const LlamaRuntimeSetupIssue._(
          'IOS_SIMULATOR_DEVICE_PROBE_SKIPPED',
          unknown,
          'The image runtime device probe runs only on physical iOS devices.',
          'Use a physical iOS device to test Metal.',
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

Map<String, Object?> _mobileCheckJson(
  LlamaRuntimeSetupRuntime runtime,
  bool probeDevices,
) => Map.unmodifiable({
  'name': runtime.name,
  'status': runtime.status,
  'load_code': runtime.loadCode,
  'packaging': runtime.packaging,
  'default_backend': runtime.defaultBackend,
  'bundled_backends': runtime.bundledBackends,
  'gpu_usability': runtime.gpuUsability,
  'cpu_variant': ?runtime.cpuVariant,
  'c_api_version': ?runtime.cApiVersion,
  if (probeDevices)
    'devices': List.unmodifiable(
      runtime.devices.map((device) => device.toJson()),
    ),
  'issues': List.unmodifiable(runtime.issues.map((issue) => issue.toJson())),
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
    for (final device in runtime.devices)
      '  ${device.slot} (${device.backend}, ${device.type})'
          '${device.name == null ? '' : ': ${device.name}'}'
          '; usable ${device.usable ?? 'unknown'}'
          '${device.selectedByDefault ? '; policy default' : ''}'
          '${device.reason == null ? '' : '; ${device.reason}'}'
          '${device.vulkanApiVersion == null ? '' : '; API ${device.vulkanApiVersion}'}'
          '${device.vulkanLoaderVersion == null ? '' : '; loader ${device.vulkanLoaderVersion}'}'
          '${device.memoryTotalBytes == null ? '' : '; total ${device.memoryTotalBytes} bytes'}'
          '${device.memoryFreeBytes == null ? '' : '; free ${device.memoryFreeBytes} bytes'}',
  ],
  report.scope == 'mobile_app_device_setup'
      ? 'Unchecked: model capabilities and inference'
      : 'Unchecked: GPU drivers, model capabilities and inference',
].join('\n');
