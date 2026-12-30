import 'dart:convert';
import 'dart:ffi';

import 'package:ffi/ffi.dart';

import '../../backends/llama_cpp/bindings.dart' as llama;
import '../../backends/llama_cpp/gpu_device_query_api.dart';
import '../../backends/llama_cpp/load_device_selection.dart';
import '../../backends/llama_cpp/vulkan_device_probe.dart';
import '../../backends/stable_diffusion/stable_diffusion_bindings.dart' as sd;
import '../../backends/stable_diffusion/stable_diffusion_calls.dart';
import '../../core/diagnostics/runtime_setup_report.dart';

/// Renderer-safe facts and limitations of an opted-in mobile GPU probe.
typedef MobileSetupDeviceProbe = ({
  String gpu,
  List<LlamaRuntimeSetupDevice> devices,
  List<String> limitations,
  bool canTryAdrenoOpenCl,
});

MobileSetupDeviceProbe _absent(String code, {String gpu = 'unknown'}) => (
  gpu: gpu,
  devices: const [],
  limitations: [code],
  canTryAdrenoOpenCl: false,
);

/// Reads the Android wrapper's Vulkan facts without loading a ggml backend.
MobileSetupDeviceProbe probeMobileVulkan(
  Pointer<NativeType> Function(String) symbol, {
  required bool? vulkanBundled,
  required bool? openClBundled,
}) {
  final gpuWithoutVulkan = openClBundled == false ? 'unavailable' : 'unknown';
  final api = VulkanDeviceInfoApi.tryResolve(isWindows: false, symbol: symbol);
  if (api == null) return _absent('DEVICE_PROBE_UNSUPPORTED');
  final result = api.probe(maxDevices: 32);
  final facts = result.devices;
  if (facts == null) {
    const noLoader =
        llama.llama_dart_vulkan_status.LLAMA_DART_VULKAN_STATUS_NO_LOADER;
    const driverError =
        llama.llama_dart_vulkan_status.LLAMA_DART_VULKAN_STATUS_LOADER_ERROR;
    if (result.failureStatus == noLoader.value) {
      return _absent('VULKAN_LOADER_MISSING', gpu: gpuWithoutVulkan);
    }
    return _absent(
      result.failureStatus == driverError.value
          ? 'VULKAN_DRIVER_UNAVAILABLE'
          : 'DEVICE_PROBE_FAILED',
    );
  }
  if (facts.isEmpty) return _absent('VULKAN_NO_DEVICES', gpu: gpuWithoutVulkan);

  String? driverReason(VulkanDeviceFacts fact) => switch (fact) {
    _ when fact.isQualcommProprietary => 'ANDROID_QUALCOMM_VULKAN_REFUSED',
    _ when fact.isImaginationProprietary =>
      'ANDROID_IMAGINATION_VULKAN_REFUSED',
    _ => null,
  };
  final driverRefusals = facts.map(driverReason).nonNulls.toSet();
  final packagingReason = switch (vulkanBundled) {
    true => null,
    false => 'VULKAN_BACKEND_NOT_BUNDLED',
    null => 'VULKAN_BACKEND_UNVERIFIED',
  };
  final limitations = <String>{
    ...driverRefusals,
    ?packagingReason,
    if (openClBundled == true &&
        facts.any((fact) => isUnsupportedAdreno750OpenClName(fact.name)))
      'OPENCL_ADRENO_750_REFUSED',
  };
  final allSoftware = facts.every((fact) => fact.deviceType == 4);
  final devices = <LlamaRuntimeSetupDevice>[];
  for (final (index, fact) in facts.indexed) {
    final ownRefusal =
        driverReason(fact) ??
        switch (fact) {
          _ when fact.deviceType == 4 =>
            allSoftware ? 'VULKAN_SOFTWARE_ONLY' : 'VULKAN_SOFTWARE_DEVICE',
          _ when !fact.meetsVulkan12 => 'VULKAN_BELOW_1_2',
          _ => null,
        };
    final refusal = ownRefusal ?? driverRefusals.firstOrNull;
    final capped =
        refusal == null &&
        vulkanBundled == true &&
        _maliName.hasMatch(fact.name) &&
        fact.subgroupSize > 0 &&
        fact.hasSmallMatmulTileDefect;
    final reason =
        refusal ??
        packagingReason ??
        (capped ? 'ANDROID_MALI_SUBGROUP_PROMPT_CAP' : null);
    if (reason != null) limitations.add(reason);
    devices.add(
      buildRuntimeSetupDevice(
        slot: 'Vulkan$index',
        backend: 'vulkan',
        name: _vulkanName(fact.name),
        type: switch (fact.deviceType) {
          1 => 'integrated_gpu',
          2 || 3 => 'gpu',
          4 => 'software',
          _ => 'unknown',
        },
        usable: refusal == null ? vulkanBundled : false,
        reason: reason,
        vulkanApiVersion: _vulkanVersion(fact.apiVersion),
        vulkanLoaderVersion: _vulkanVersion(fact.instanceApiVersion),
      ),
    );
  }
  // Vulkan facts can rule OpenCL out on some hardware, but cannot confirm it.
  final openClUnverified =
      openClBundled != false &&
      facts.any(
        (fact) =>
            !isUnsupportedAdreno750OpenClName(fact.name) &&
            !_maliName.hasMatch(fact.name) &&
            !fact.name.startsWith('PowerVR'),
      );
  final gpu = devices.any((device) => device.usable == true)
      ? 'available'
      : openClUnverified || devices.any((device) => device.usable == null)
      ? 'unknown'
      : 'unavailable';
  return (
    gpu: gpu,
    devices: devices,
    limitations: limitations.toList(),
    canTryAdrenoOpenCl: facts.any(
      (fact) =>
          fact.isQualcommProprietary &&
          !isUnsupportedAdreno750OpenClName(fact.name),
    ),
  );
}

/// Reads llama.cpp's physical-iOS Metal facts from guarded copy-out calls.
MobileSetupDeviceProbe probeMobileLlamaMetal(
  Pointer<NativeType> Function(String) symbol,
) {
  final api = LlamaCppGpuDeviceApi.tryResolve(symbol);
  if (api == null) return _absent('DEVICE_PROBE_UNSUPPORTED');
  final count = api.deviceCount();
  if (count == llama.llama_dart_gpu_status.LLAMA_DART_GPU_NO_BACKEND.value) {
    return _absent('METAL_BACKEND_UNAVAILABLE', gpu: 'unavailable');
  }
  if (count == 0 ||
      count == llama.llama_dart_gpu_status.LLAMA_DART_GPU_NO_DEVICE.value) {
    return _absent('METAL_NO_DEVICES', gpu: 'unavailable');
  }
  if (count < 0 || count > 32) return _absent('DEVICE_PROBE_FAILED');

  return using((arena) {
    final out = arena<llama.llama_dart_gpu_device_info>();
    return _probeMetalDevices(count, (index, slots) {
      if (api.deviceInfo(index, out) !=
          llama.llama_dart_gpu_status.LLAMA_DART_GPU_OK.value) {
        return null;
      }
      final device = out.ref;
      return _readMetalFields(
        slots: slots,
        name: device.name,
        description: device.description,
        total: device.total_bytes,
        free: device.free_bytes,
        type: device.type,
        discrete: llama
            .llama_dart_gpu_device_type
            .LLAMA_DART_GPU_DEVICE_DISCRETE
            .value,
        integrated: llama
            .llama_dart_gpu_device_type
            .LLAMA_DART_GPU_DEVICE_INTEGRATED
            .value,
      );
    });
  });
}

/// Reads Stable Diffusion's physical-iOS Metal facts from guarded copy-out calls.
MobileSetupDeviceProbe probeMobileImageMetal(
  Pointer<NativeType> Function(String) symbol,
) {
  final api = StableDiffusionGpuCalls.tryResolve(symbol);
  if (api == null) return _absent('DEVICE_PROBE_UNSUPPORTED');
  try {
    // Registration must finish before queries can log through ggml.
    StableDiffusionLogCalls.resolveEnable(symbol)();
  } on ArgumentError {
    return _absent('DEVICE_PROBE_UNSUPPORTED');
  }
  final count = api.deviceCount();
  if (count == 0) return _absent('METAL_NO_DEVICES', gpu: 'unavailable');
  if (count < 0 || count > 32) return _absent('DEVICE_PROBE_FAILED');

  return using((arena) {
    final out = arena<sd.sd_dart_gpu_device_memory_t>();
    return _probeMetalDevices(count, (index, slots) {
      if (api.deviceMemory(index, out) !=
          sd.sd_dart_gpu_status.SD_DART_GPU_OK.value) {
        return null;
      }
      final device = out.ref;
      return _readMetalFields(
        slots: slots,
        name: device.name,
        description: device.description,
        total: device.total_bytes,
        free: device.free_bytes,
        type: device.type,
        discrete: sd.sd_dart_gpu_device_type.SD_DART_GPU_DEVICE_DISCRETE.value,
        integrated:
            sd.sd_dart_gpu_device_type.SD_DART_GPU_DEVICE_INTEGRATED.value,
      );
    });
  });
}

typedef _MetalDevice = ({
  String slot,
  String? name,
  String type,
  int? total,
  int? free,
});

MobileSetupDeviceProbe _probeMetalDevices(
  int count,
  _MetalDevice? Function(int index, Set<String> slots) read,
) {
  final slots = <String>{};
  final observed = [
    for (var index = 0; index < count; index++) ?read(index, slots),
  ];
  if (observed.isEmpty) return _absent('DEVICE_PROBE_FAILED');
  final complete = observed.length == count;
  final preferred = complete
      ? observed.where((device) => device.type == 'gpu').firstOrNull ??
            observed.first
      : null;
  return (
    gpu: 'available',
    devices: [
      for (final device in observed)
        buildRuntimeSetupDevice(
          slot: device.slot,
          backend: 'metal',
          name: device.name,
          type: device.type,
          usable: true,
          selectedByDefault: device == preferred,
          memoryTotalBytes: device.total,
          memoryFreeBytes: device.free,
        ),
    ],
    limitations: [if (!complete) 'DEVICE_PROBE_FAILED'],
    canTryAdrenoOpenCl: false,
  );
}

_MetalDevice? _readMetalFields({
  required Set<String> slots,
  required Array<Char> name,
  required Array<Char> description,
  required int total,
  required int free,
  required int type,
  required int discrete,
  required int integrated,
}) {
  final slot = _text(name, 64);
  if (slot == null ||
      _metalSlot.firstMatch(slot)?.end != slot.length ||
      (type != discrete && type != integrated) ||
      !slots.add(slot)) {
    return null;
  }
  return (
    slot: slot,
    name: sanitizeNativeDiagnosticDeviceName(_text(description, 256)),
    type: type == integrated ? 'integrated_gpu' : 'gpu',
    total: nativeDiagnosticMemoryBytes(total),
    free: nativeDiagnosticMemoryBytes(free),
  );
}

final _metalSlot = RegExp(r'^MTL[0-9]{1,3}$');
final _maliName = RegExp(r'^(?:Mali|Immortalis)\b', caseSensitive: false);
final _immortalisName = RegExp(r'^Immortalis-[A-Z][0-9]{1,4}$');

String? _vulkanName(String raw) =>
    _immortalisName.firstMatch(raw)?.end == raw.length
    ? raw
    : sanitizeNativeDiagnosticDeviceName(raw);

String? _vulkanVersion(int raw) {
  final value = VulkanDeviceFacts.formatApiVersion(raw);
  return raw > 0 && isNativeDiagnosticVulkanVersion(value) ? value : null;
}

String? _text(Array<Char> buffer, int capacity) {
  final bytes = <int>[];
  for (var index = 0; index < capacity; index++) {
    final byte = buffer[index] & 0xff;
    if (byte == 0) return utf8.decode(bytes, allowMalformed: true);
    bytes.add(byte);
  }
  return null;
}
