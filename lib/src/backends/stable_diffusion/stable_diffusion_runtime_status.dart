import '../../core/exceptions.dart';

/// The recovery guidance for a GPU loss in the Stable Diffusion runtime.
LlamaGpuDeviceLostException stableDiffusionGpuDeviceLost() =>
    LlamaGpuDeviceLostException(
      'The Stable Diffusion runtime lost its GPU device. Restart the app '
      'process to use the GPU again. CPU engines still work with '
      'ComputeDevice.cpu.',
    );

final _vulkanDeviceLost = RegExp(r'vk::[^\r\n]*: ErrorDeviceLost');

/// Whether the runtime's error log contains a Vulkan device-loss diagnostic.
bool stableDiffusionDeviceLostInError(String errors) =>
    errors.contains('ggml_vulkan: device lost on ') ||
    _vulkanDeviceLost.hasMatch(errors);

/// The first owner release with the SD 1.x IP-Adapter program.
const stableDiffusionIpAdapterProgramRelease = 'v0.5.0-7';

/// The error for a runtime without the guarded SD 1.5 Plus program.
LlamaUnsupportedException stableDiffusionIpAdapterPlusUnsupported() =>
    LlamaUnsupportedException(
      'IP-Adapter Plus requires stable-diffusion-native v0.5.0-9 or later '
      'with the SD 1.x IP-Adapter Plus program available.',
    );

/// The first owner release with the guarded upscaler API.
const stableDiffusionUpscalerRelease = 'v0.5.0-2';

/// The first owner release that loads canonical SDXL Base directories.
const stableDiffusionSdxlDiffusersRelease = 'v0.5.0-3';

/// First owner release that loads unsharded Diffusers fp16 variants.
const stableDiffusionDiffusersFp16Release = 'v0.5.0-4';

/// First owner release with Vulkan cuts for both attention kernels.
const stableDiffusionVulkanAttentionSplitRelease = 'v0.5.0-8';

/// Whether the owner release carries the Apple Metal disk-streaming fallback.
bool stableDiffusionMayStreamWeightsFromDisk(String releaseTag) =>
    stableDiffusionReleaseAtLeast(releaseTag, 'v0.5.0-1');

final RegExp _releaseTagPattern = RegExp(
  r'^v(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)(?:-([1-9][0-9]*))?$',
);

/// Whether stable-diffusion-native release [tag] is [floor] or later; `false`
/// when either is not a `vMAJOR.MINOR.PATCH` or `vMAJOR.MINOR.PATCH-N` tag.
bool stableDiffusionReleaseAtLeast(String tag, String floor) {
  List<int>? parse(String value) {
    final match = _releaseTagPattern.firstMatch(value);
    if (match == null) return null;
    final numbers = <int>[];
    for (var i = 1; i <= 4; i++) {
      final digits = match.group(i) ?? '0';
      final number = int.tryParse(digits);
      // Dart on the Web can round an oversized integer instead of rejecting it.
      if (number == null || number.toString() != digits) return null;
      numbers.add(number);
    }
    return numbers;
  }

  final release = parse(tag);
  final minimum = parse(floor);
  if (release == null || minimum == null) return false;
  for (var i = 0; i < release.length; i++) {
    if (release[i] != minimum[i]) return release[i] > minimum[i];
  }
  return true;
}

/// Refusal when the runtime lacks the complete upscaler API.
LlamaUnsupportedException
stableDiffusionUpscalerUnsupported() => LlamaUnsupportedException(
  'Image upscaling requires stable-diffusion-native '
  '$stableDiffusionUpscalerRelease or later with all five v1 upscaler exports.',
);

/// A ggml backend device reported by the stable_diffusion runtime.
final class StableDiffusionDevice {
  /// Device name, as accepted by stable-diffusion.cpp backend assignment.
  final String name;

  /// Human-readable device description.
  final String description;

  /// Creates a device entry.
  const StableDiffusionDevice({required this.name, required this.description});
}

const _gpuDevicePrefixes = [
  'mtl',
  'metal',
  'webgpu',
  'vulkan',
  'cuda',
  'rocm',
  'gpuopencl',
  'opencl',
  'sycl',
];

/// Whether [deviceName] is a ggml GPU slot that the image engine can use.
bool isStableDiffusionGpuDeviceName(String deviceName) {
  final name = deviceName.toLowerCase();
  return _gpuDevicePrefixes.any(name.startsWith);
}

/// The preferred slot for Dart's image backend policy and capability reporting.
String selectStableDiffusionDefaultDevice(
  List<StableDiffusionDevice> devices, {
  required bool isMacosX64,
}) {
  final cpu =
      devices
          .where((device) => device.name.toUpperCase() == 'CPU')
          .firstOrNull
          ?.name ??
      'CPU';
  if (isMacosX64) return cpu;
  return devices
          .map((device) => device.name)
          .where(isStableDiffusionGpuDeviceName)
          .firstOrNull ??
      cpu;
}

/// Outcome of probing the stable-diffusion image runtime.
final class StableDiffusionRuntimeStatus {
  /// stable-diffusion.cpp version string, when available.
  final String? version;

  /// stable-diffusion.cpp commit, when available.
  final String? commit;

  /// Backend devices the runtime can use, when available.
  final List<StableDiffusionDevice> devices;

  /// Whether the runtime lost a GPU device in this process.
  final bool gpuDeviceLost;

  /// Why the runtime cannot be used, or `null` when it can.
  final LlamaUnsupportedException? unavailableReason;

  /// Whether the runtime loads FP8 weights as F16 on Metal, as
  /// `StableDiffusionCalls.loadsFp8AsF16OnMetal` decides. Without it, FP8
  /// weights abort the process when a Metal context is created.
  final bool loadsFp8AsF16OnMetal;

  /// Whether the runtime splits large graphs on Metal, as
  /// `StableDiffusionCalls.graphSplit` reports: a full-VAE decode then stays
  /// under the iOS GPU watchdog.
  final bool splitsGraphsOnMetal;

  /// Whether a native context can enforce the intrinsic tiny-decoder v1
  /// policy through every automatic model refresh.
  final bool supportsIntrinsicTinyDecoderV1;

  /// Whether the runtime can fail a generation whose LoRA adapter changes
  /// nothing (`StableDiffusionCalls.generateImageRequiredLorasV1`) and
  /// records the error that names it.
  final bool supportsRequiredLorasV1;

  /// Whether the runtime can compile and run the IP-Adapter program.
  final bool supportsIpAdapterProgramV1;

  /// Whether the guarded SD 1.5 IP-Adapter Plus program is available.
  final bool supportsIpAdapterPlusProgramV1;

  /// Whether the web image bridge reports the capability required to decode
  /// checkpoints without a tiny autoencoder on WebGPU.
  final bool supportsFullVaeDecodeOnWeb;

  /// Whether this native runtime exports all four v1 preview functions.
  final bool supportsSamplingPreviewsV1;

  /// The runtime guards AYS against unsupported model families.
  final bool supportsAysSchedulerGuardV1;

  /// Whether the runtime meets the guarded upscaler release and ABI floor.
  final bool supportsUpscalerV1;

  /// Whether the owner release and wrapper admit SDXL Base directories.
  final bool supportsSdxlDiffusersV1;

  /// Loads local Diffusers fp16 variants when canonical weights are absent.
  final bool supportsDiffusersFp16V1;

  /// Vulkan attention submission cuts and device-loss containment.
  final bool supportsVulkanAttentionSplitV1;

  /// A runtime that loaded and answered the probe.
  const StableDiffusionRuntimeStatus.available({
    required String this.version,
    required String this.commit,
    required this.devices,
    this.gpuDeviceLost = false,
    this.loadsFp8AsF16OnMetal = false,
    this.splitsGraphsOnMetal = false,
    this.supportsIntrinsicTinyDecoderV1 = false,
    this.supportsRequiredLorasV1 = false,
    this.supportsIpAdapterProgramV1 = false,
    this.supportsIpAdapterPlusProgramV1 = false,
    this.supportsFullVaeDecodeOnWeb = false,
    this.supportsSamplingPreviewsV1 = false,
    this.supportsAysSchedulerGuardV1 = false,
    this.supportsUpscalerV1 = false,
    this.supportsSdxlDiffusersV1 = false,
    this.supportsDiffusersFp16V1 = false,
    this.supportsVulkanAttentionSplitV1 = false,
  }) : unavailableReason = null;

  /// A runtime that cannot be used, for [reason].
  const StableDiffusionRuntimeStatus.unavailable(
    LlamaUnsupportedException reason,
  ) : unavailableReason = reason,
      version = null,
      commit = null,
      devices = const [],
      gpuDeviceLost = false,
      loadsFp8AsF16OnMetal = false,
      splitsGraphsOnMetal = false,
      supportsIntrinsicTinyDecoderV1 = false,
      supportsRequiredLorasV1 = false,
      supportsIpAdapterProgramV1 = false,
      supportsIpAdapterPlusProgramV1 = false,
      supportsFullVaeDecodeOnWeb = false,
      supportsSamplingPreviewsV1 = false,
      supportsAysSchedulerGuardV1 = false,
      supportsUpscalerV1 = false,
      supportsSdxlDiffusersV1 = false,
      supportsDiffusersFp16V1 = false,
      supportsVulkanAttentionSplitV1 = false;

  /// Whether the runtime loaded and answered the probe.
  bool get isAvailable => unavailableReason == null;

  /// Throws [unavailableReason] when the runtime cannot be used.
  void throwIfUnavailable() {
    final reason = unavailableReason;
    if (reason != null) {
      throw reason;
    }
  }
}

/// Parses `sd_list_devices` output: one `name<TAB>description` per line.
/// Blank lines are skipped; a line without a tab is a name with no
/// description.
List<StableDiffusionDevice> parseStableDiffusionDeviceList(String text) {
  final devices = <StableDiffusionDevice>[];
  for (final line in text.split('\n')) {
    final trimmed = line.trimRight();
    if (trimmed.trim().isEmpty) {
      continue;
    }
    final separator = trimmed.indexOf('\t');
    devices.add(
      separator < 0
          ? StableDiffusionDevice(name: trimmed.trim(), description: '')
          : StableDiffusionDevice(
              name: trimmed.substring(0, separator).trim(),
              description: trimmed.substring(separator + 1).trim(),
            ),
    );
  }
  return devices;
}

/// CPU features the Android arm64 runtime is compiled for
/// (`armv8.2-a+dotprod+fp16`): dot-product plus scalar and vector fp16.
const List<String> stableDiffusionRequiredArmFeatures = [
  'asimddp',
  'fphp',
  'asimdhp',
];

/// Whether every `Features` line of an Arm Linux `/proc/cpuinfo` lists all of
/// [stableDiffusionRequiredArmFeatures]. `false` when there is no `Features`
/// line, so an unreadable or foreign format never passes. Every core must
/// report them because the process may be scheduled on any of them.
bool cpuInfoReportsRequiredArmFeatures(String cpuInfo) =>
    _everyLineReports(cpuInfo, 'features', stableDiffusionRequiredArmFeatures);

/// CPU features the Linux and Windows x64 runtimes are compiled for: ggml's
/// portable x86 build enables AVX2, FMA, F16C and BMI2, so a CPU without them
/// crashes with an illegal instruction.
const List<String> stableDiffusionRequiredX86Features = [
  'avx2',
  'fma',
  'f16c',
  'bmi2',
];

/// Whether every `flags` line of an x86 Linux `/proc/cpuinfo` lists all of
/// [stableDiffusionRequiredX86Features]. `false` when there is no `flags`
/// line, so an unreadable or foreign format never passes.
bool cpuInfoReportsRequiredX86Features(String cpuInfo) =>
    _everyLineReports(cpuInfo, 'flags', stableDiffusionRequiredX86Features);

bool _everyLineReports(String cpuInfo, String key, List<String> required) {
  var sawKey = false;
  for (final line in cpuInfo.split('\n')) {
    final separator = line.indexOf(':');
    if (separator < 0 ||
        line.substring(0, separator).trim().toLowerCase() != key) {
      continue;
    }
    sawKey = true;
    final features = line.substring(separator + 1).trim().split(RegExp(r'\s+'));
    if (!required.every(features.contains)) {
      return false;
    }
  }
  return sawKey;
}
