import 'package:llamadart/llamadart.dart';
import 'package:llamadart/src/hook/native_release_tag.dart';
import 'package:pub_semver/pub_semver.dart';

const linuxGpuExitProbeScenario = 'quit-linux-gpu-generating';
const linuxGpuExitReady = 'EXIT_PROBE_LINUX_GPU_GENERATING';
const linuxGpuExitNoHardware = 'EXIT_PROBE_LINUX_GPU_NO_HARDWARE';

final _gpuOffload = RegExp(r'\boffloaded [1-9]\d*/\d+ layers to GPU\b');

/// Whether llama.cpp logged that at least one model layer went to the GPU.
bool observedLinuxGpuOffload(String nativeLog) =>
    _gpuOffload.hasMatch(nativeLog);

/// Whether a local exit suite should require a clean raw GPU process exit.
bool requiresLinuxGpuExitProbe({
  required bool isLinux,
  required String backend,
  required String nativeTag,
}) {
  if (!isLinux ||
      !const {'vulkan', 'cuda'}.contains(backend.toLowerCase()) ||
      !nativeTag.startsWith('v')) {
    return false;
  }
  final upstream = normalizeNativeLlamaCppTag(nativeTag);
  if (upstream == null) return false;
  final version = Version.parse(upstream.substring(1));
  final firstUpstream = Version(1, 2, 0);
  if (version != firstUpstream) return version > firstUpstream;
  return nativeTag != upstream &&
      int.parse(nativeTag.substring(upstream.length + 1)) >= 4;
}

/// Picks a GPU that can prove the requested path uses hardware.
GpuDeviceInfo? linuxGpuExitDevice(
  Iterable<GpuDeviceInfo> devices,
  GpuBackend backend, {
  Set<String> hardwareVulkanNames = const {},
}) => devices.where((device) {
  if (device.backend != backend ||
      (device.type != GpuDeviceType.discreteGpu &&
          device.type != GpuDeviceType.integratedGpu)) {
    return false;
  }
  return backend == GpuBackend.cuda ||
      (backend == GpuBackend.vulkan &&
          hardwareVulkanNames.contains(device.description));
}).firstOrNull;
