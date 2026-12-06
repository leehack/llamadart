import 'dart:convert';
import 'dart:ffi';
import 'dart:io';

import 'package:llamadart/src/backends/llama_cpp/bindings.dart';
import 'package:llamadart/src/backends/llama_cpp/exit_teardown_api.dart';
import 'package:llamadart/src/backends/llama_cpp/llama_cpp_service.dart';
import 'package:llamadart/src/backends/llama_cpp/load_device_selection.dart';
import 'package:llamadart/src/backends/llama_cpp/native_barrier_api.dart';
import 'package:llamadart/src/backends/llama_cpp/vulkan_device_probe.dart';
import 'package:llamadart/src/core/models/config/gpu_backend.dart';
import 'package:llamadart/src/core/models/inference/model_params.dart';

import 'recording_exit_teardown.dart';
import 'synthetic_embedding_gguf.dart';

/// Prints, as one JSON line, the context offload fields `createContext` sets
/// for each architecture on a simulated Android Vulkan device under the
/// `LLAMADART_ANDROID_VULKAN_ALLOW_*` defines this program was compiled with.
void main() {
  LlamaCppService().initializeBackend();
  final temp = Directory.systemTemp.createTempSync('android_vulkan_flags_');
  try {
    final fixture = '${temp.path}/fixture.gguf';
    writeSyntheticLlamaGguf(fixture);
    stdout.writeln(
      jsonEncode({
        for (final architecture in ['gemma4', 'qwen35'])
          architecture: _contextOffload(fixture, architecture),
      }),
    );
  } finally {
    temp.deleteSync(recursive: true);
  }
}

Map<String, Object> _contextOffload(String fixture, String architecture) {
  final real = ExitTeardownApi.tryResolve(isWindows: Platform.isWindows)!;
  final calls = RecordingExitTeardown(real);
  calls.modelLoad = (file, params) {
    params.devices = nullptr;
    params.n_gpu_layers = 0;
    return real.modelLoadFromFile(file, params);
  };
  final gpu = ggml_backend_dev_type.GGML_BACKEND_DEVICE_TYPE_GPU.value;
  final service = _VulkanService(
    isAndroid: true,
    objectCalls: LlamaCppObjectCalls.tracked(
      calls.api,
      barrier: NativeBarrierApi.tryResolve(isWindows: Platform.isWindows),
    ),
    modelArchitecture: (_) => architecture,
    deviceTypes: (_) => [gpu],
    registeredDevices: () => [
      GgmlDeviceEntry(name: 'Vulkan0', registry: 'Vulkan', type: gpu),
    ],
    backendDevices: (_) => null,
    // A runtime with the small matmul tile fix, so the context is not refused.
    ggmlVersion: () => '0.28.0',
    vulkanDeviceProbe: () => VulkanDeviceProbe.devices([
      VulkanDeviceFacts(
        name: 'Mali-G715',
        deviceType: 1,
        instanceApiVersion: VulkanDeviceFacts.vulkan12,
        apiVersion: VulkanDeviceFacts.vulkan12,
        subgroupSize: 16,
      ),
    ]),
  );
  try {
    final model = service.loadModel(
      fixture,
      const ModelParams(
        preferredBackend: GpuBackend.vulkan,
        gpuLayers: ModelParams.maxGpuLayers,
      ),
    );
    final backend = service.getActiveBackendName();
    if (backend != 'Vulkan') {
      throw StateError('$architecture loaded on $backend, not Vulkan');
    }
    service.createContext(
      model,
      const ModelParams(
        contextSize: 128,
        numberOfThreads: 2,
        numberOfThreadsBatch: 2,
      ),
    );
    final offload = calls.contextOffload.single;
    return {
      'offloadKqv': offload.offloadKqv,
      'opOffload': offload.opOffload,
      'flashAttnType': offload.flashAttnType,
    };
  } finally {
    service.dispose();
  }
}

class _VulkanService extends LlamaCppService {
  _VulkanService({
    super.isAndroid,
    super.objectCalls,
    super.modelArchitecture,
    super.deviceTypes,
    super.registeredDevices,
    super.backendDevices,
    super.vulkanDeviceProbe,
    super.ggmlVersion,
  }) : super(linuxVulkanProbe: () => null);

  @override
  List<String> getBackendInfo() => const ['CPU', 'Vulkan (injected registry)'];
}
