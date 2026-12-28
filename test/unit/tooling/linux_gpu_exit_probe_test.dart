@TestOn('vm')
library;

import 'package:llamadart/llamadart.dart';
import 'package:test/test.dart';

import '../../support/linux_gpu_exit_probe.dart';

void main() {
  test('requires a native record of positive GPU offload', () {
    expect(observedLinuxGpuOffload('requested_gpu_layers: 99'), isFalse);
    expect(
      observedLinuxGpuOffload('load_tensors: offloaded 0/29 layers to GPU'),
      isFalse,
    );
    expect(
      observedLinuxGpuOffload('load_tensors: offloaded 29/29 layers to GPU'),
      isTrue,
    );
  });

  const software = GpuDeviceInfo(
    backend: GpuBackend.vulkan,
    mainGpu: 0,
    name: 'Vulkan0',
    description: 'llvmpipe',
    deviceId: '',
    type: GpuDeviceType.discreteGpu,
    memoryFreeBytes: 0,
    memoryTotalBytes: 0,
  );
  const hardware = GpuDeviceInfo(
    backend: GpuBackend.vulkan,
    mainGpu: 1,
    name: 'Vulkan1',
    description: 'NVIDIA L4',
    deviceId: '',
    type: GpuDeviceType.discreteGpu,
    memoryFreeBytes: 0,
    memoryTotalBytes: 0,
  );
  const cuda = GpuDeviceInfo(
    backend: GpuBackend.cuda,
    mainGpu: 0,
    name: 'CUDA0',
    description: 'NVIDIA L4',
    deviceId: '',
    type: GpuDeviceType.discreteGpu,
    memoryFreeBytes: 0,
    memoryTotalBytes: 0,
  );

  test('requires hardware on the requested backend', () {
    const devices = [software, hardware, cuda];
    expect(linuxGpuExitDevice(devices, GpuBackend.vulkan), isNull);
    expect(
      linuxGpuExitDevice(
        devices,
        GpuBackend.vulkan,
        hardwareVulkanNames: {'NVIDIA L4'},
      ),
      same(hardware),
    );
    expect(linuxGpuExitDevice(devices, GpuBackend.cuda), same(cuda));
    expect(linuxGpuExitDevice([software, hardware], GpuBackend.cuda), isNull);
  });
  test('requires a raw exit for Linux Vulkan and CUDA from v1.2.0-4', () {
    for (final backend in ['vulkan', 'CUDA']) {
      for (final tag in ['v1.2.0-4', 'v1.2.0-5', 'v1.3.0', 'v2.0.0']) {
        expect(
          requiresLinuxGpuExitProbe(
            isLinux: true,
            backend: backend,
            nativeTag: tag,
          ),
          isTrue,
          reason: '$backend $tag',
        );
      }
    }
  });

  test('older or unknown releases keep raw exits diagnostic', () {
    for (final tag in [
      'v1.2.0-3',
      'v1.2.0',
      'v1.1.9-99',
      'b9000-9',
      'local',
      'v1.2.0-04',
    ]) {
      expect(
        requiresLinuxGpuExitProbe(
          isLinux: true,
          backend: 'vulkan',
          nativeTag: tag,
        ),
        isFalse,
        reason: tag,
      );
    }
  });

  test('CPU, auto and other platforms keep their existing lane', () {
    for (final (isLinux, backend) in [
      (true, 'cpu'),
      (true, 'auto'),
      (true, 'hip'),
      (false, 'vulkan'),
    ]) {
      expect(
        requiresLinuxGpuExitProbe(
          isLinux: isLinux,
          backend: backend,
          nativeTag: 'v1.2.0-5',
        ),
        isFalse,
        reason: '$isLinux $backend',
      );
    }
  });
}
