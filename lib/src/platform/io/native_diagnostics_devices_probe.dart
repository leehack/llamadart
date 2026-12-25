import 'dart:convert';
import 'dart:ffi';
import 'dart:io';

import 'package:ffi/ffi.dart';
import 'package:path/path.dart' as path;

import '../../backends/litert_lm/litert_lm_gpu_adapter.dart';
import '../../backends/litert_lm/litert_lm_platform.dart';
import '../../backends/llama_cpp/bindings.dart' as ggml;
import '../../backends/llama_cpp/llama_cpp_service.dart';
import '../../backends/llama_cpp/load_device_selection.dart';
import '../../backends/llama_cpp/native_library_candidates.dart';
import '../../backends/llama_cpp/vulkan_device_probe.dart';
import '../../backends/stable_diffusion/stable_diffusion_bindings.dart' as sd;
import '../../backends/stable_diffusion/stable_diffusion_runtime_status.dart';
import '../../backends/windows_runtime_libraries.dart';
import '../../core/exceptions.dart';
import '../../core/models/inference/model_params.dart';
import 'native_diagnostics.dart';
import 'native_diagnostics_loader_errors.dart';

const _macosCpu = 'MACOS_X64_METAL_DEFAULT_CPU';
const _noGpu = 'NO_GPU_DEVICE_FOUND';
const _notBundled = 'BACKEND_NOT_BUNDLED';
const _unsupported = 'DEVICE_PROBE_UNSUPPORTED';
const _failed = 'DEVICE_PROBE_FAILED';
const _softwareOnly = 'VULKAN_SOFTWARE_ONLY';
const _softwareSkipped = 'VULKAN_SOFTWARE_ADAPTER_SKIPPED';
const _visibilityFilter = 'GPU_VISIBILITY_FILTER';
const _filterIndexMissing = 'VULKAN_FILTER_INDEX_NOT_FOUND';
const _hiddenVulkanAdapter = 'VULKAN_ADAPTER_HIDDEN_BY_FILTER';
const _duplicateDevice = 'DUPLICATE_OF_SELECTED_DEVICE';
const _oldVulkan = 'VULKAN_BELOW_1_2';
const _noVulkanDevices = 'VULKAN_NO_HARDWARE_DEVICE';
const _vulkanRequirements = 'VULKAN_DEVICE_REQUIREMENTS_NOT_MET';
const _driverUnavailable = 'VULKAN_DRIVER_UNAVAILABLE';
const _loaderMissing = 'VULKAN_LOADER_MISSING';
const _moduleFailed = 'BACKEND_MODULE_LOAD_FAILED';
const _cudaMissing = 'CUDA_RUNTIME_MISSING';
const _rocmMissing = 'ROCM_RUNTIME_MISSING';
const _adreno = 'OPENCL_ADRENO_750_REFUSED';
const _platformCpu = 'PLATFORM_DEFAULT_CPU';
const _memoryDependent = 'GPU_CHOICE_DEPENDS_ON_MEMORY';
const _imageMemoryReserve = 512 << 20;

/// A bounded memory reading keyed by the stable-diffusion registry slot.
typedef DiagnosticImageGpuMemory = ({
  String slot,
  bool integrated,
  int total,
  int free,
});

/// The result of querying the operating system’s Vulkan loader.
final class DiagnosticVulkanResult {
  /// Creates a reading with devices or a fixed reason for their absence.
  const DiagnosticVulkanResult({
    this.devices,
    this.reason,
    this.missingDependency,
    this.loaderVersion,
  });

  /// The reported adapters, or null if the loader could not enumerate them.
  final List<LiteRtLmVulkanAdapter>? devices;

  /// A fixed diagnostic reason when enumeration could not run.
  final String? reason;

  /// The allowlisted loader name, if its absence was confirmed.
  final String? missingDependency;

  /// The Vulkan instance API version, when the loader reported it.
  final int? loaderVersion;

  /// Why the loader cannot offer a hardware Vulkan adapter.
  String? get absence =>
      reason ??
      (devices == null
          ? _driverUnavailable
          : devices!.isEmpty
          ? _noVulkanDevices
          : devices!.every((device) => device.isSoftware)
          ? _softwareOnly
          : null);

  /// Whether an enumeration failure leaves GPU usability undetermined.
  bool get unknown => devices == null && reason != _loaderMissing;
}

/// Normalizes and validates a device description for the diagnostic report.
String? sanitizeNativeDiagnosticDeviceName(String? value) {
  final normalized = value
      ?.trim()
      .replaceAll('™', '(TM)')
      .replaceAll('®', '(R)')
      .replaceAll(RegExp(' +'), ' ');
  return isNativeDiagnosticDeviceName(normalized) ? normalized : null;
}

/// Called only after the child has admitted the runtime and marked the phase.
Map<String, Object?> probeNativeDiagnosticDevices(
  String runtime,
  NativeDiagnosticTarget target,
  Abi abi, {
  required DynamicLibrary? primary,
  required DynamicLibrary? wrapper,
  required DynamicLibrary? ggmlCore,
  DynamicLibrary? ggmlBase,
  DynamicLibrary Function(String) openLibrary = DynamicLibrary.open,
  required List<String> compiledBackends,
}) {
  final windows = abi == Abi.windowsX64 || abi == Abi.windowsArm64;
  final environment = Platform.environment;
  DiagnosticVulkanResult vulkan() => _probeVulkan(windows, openLibrary);
  try {
    switch (runtime) {
      case 'llama_cpp':
        final libraries = [?ggmlCore, ?ggmlBase, ?primary, ?wrapper];
        DynamicLibrary? find(String symbol) =>
            libraries.where((lib) => lib.providesSymbol(symbol)).firstOrNull;
        DynamicLibrary resolve(String symbol) =>
            find(symbol) ?? (throw ArgumentError('Missing registry export'));
        return probeLlamaCppDiagnosticDevices(
          abi: abi,
          bundledBackends: target.backendFiles.keys.toList(),
          compiledBackends: compiledBackends,
          load: (backend) => _loadGgmlModule(
            find('ggml_backend_load'),
            target,
            backend,
            abi,
            windows,
          ),
          registered: () => _registeredGgmlDevices(resolve, find),
          vulkan: vulkan,
          vulkanFacts: () =>
              VulkanDeviceInfoApi.tryResolve(
                isWindows: windows,
                symbol: (name) => resolve(name).lookup(name),
              )?.probe() ??
              const VulkanDeviceProbe.unavailable('missing symbols'),
          cudaDependency: () => _missingCuda(windows, target, openLibrary),
          rocmDependency: windows
              ? null
              : () => _missingLinuxModuleDependency('hip', target, openLibrary),
          environment: environment,
        );
      case 'litert_lm':
        return probeLiteRtLmDiagnosticDevices(
          abi: abi,
          vulkan: vulkan,
          osVersion: Platform.operatingSystemVersion,
        );
      case 'stable_diffusion':
        if (primary == null) return _unreadable(environment);
        return probeStableDiffusionDiagnosticDevices(
          abi: abi,
          enableLogging: () => _muteImageLogging(primary),
          count: () => primary.lookupFunction<Int32 Function(), int Function()>(
            'sd_dart_gpu_device_count',
          )(),
          list: () => _listImageDevices(primary),
          memory: (index) => _readImageGpuMemory(primary, index),
          vulkan: vulkan,
          environment: environment,
        );
      default:
        throw ArgumentError('Unknown runtime');
    }
  } on ArgumentError {
    return _unreadable(environment);
  } on FormatException {
    return _unreadable(environment);
  }
}

Map<String, Object?> _unreadable(
  Map<String, String> environment, {
  String reason = _failed,
}) => nativeDiagnosticDeviceResult(
  status: 'failed',
  usability: 'unknown',
  gpuReason: reason,
  filters: _filters(environment),
);

List<String> _filters(Map<String, String> environment) =>
    nativeDiagnosticDeviceEnvFilters.where(environment.containsKey).toList();

String? _ggmlBackend(String registry) {
  final name = LlamaCppService.gpuBackendFromRegName(registry).name;
  return nativeDiagnosticDeviceModules.contains(name) || name == 'metal'
      ? name
      : null;
}

bool _filterHidesAll(String backend, Map<String, String> environment) {
  if (backend == 'metal') {
    final value = environment['GGML_METAL_DEVICES']?.trim();
    return value != null && (value.isEmpty || (int.tryParse(value) ?? 1) <= 0);
  }
  final keys = switch (backend) {
    'cuda' => const ['CUDA_VISIBLE_DEVICES'],
    'hip' => const [
      'HIP_VISIBLE_DEVICES',
      'ROCR_VISIBLE_DEVICES',
      'CUDA_VISIBLE_DEVICES',
    ],
    _ => const <String>[],
  };
  return keys.any((key) {
    final value = environment[key]?.trim();
    return value != null && (value.isEmpty || value == '-1');
  });
}

List<int>? _vulkanFilterIndices(Map<String, String> environment) {
  final value = environment['GGML_VK_VISIBLE_DEVICES']?.trim();
  if (value == null) return null;
  if (value == '-1') return const [];
  // ggml takes the parsed prefix of the filter if it encounters an invalid token.
  final indices = <int>[];
  for (final token in value.split(RegExp(r'[,\s]+'))) {
    if (token.isEmpty) continue;
    final match = RegExp(r'^[+-]?[0-9]+').stringMatch(token);
    final index = match == null ? null : int.tryParse(match);
    if (index == null) break;
    indices.add(index);
    if (match!.length != token.length) break;
  }
  return indices;
}

bool _invalidVulkanIndices(List<int>? indices, DiagnosticVulkanResult? result) {
  final devices = result?.devices;
  return devices != null &&
      indices != null &&
      indices.any((index) => index < 0 || index >= devices.length);
}

String? _vulkanFilterReason(
  List<int>? indices,
  DiagnosticVulkanResult? result,
) {
  if (indices == null || result == null || result.absence != null) return null;
  if (_invalidVulkanIndices(indices, result)) return _filterIndexMissing;
  return indices.isEmpty ? _visibilityFilter : null;
}

/// Loads eligible modules and applies llama.cpp model-free placement rules.
Map<String, Object?> probeLlamaCppDiagnosticDevices({
  required Abi abi,
  required List<String> bundledBackends,
  List<String> compiledBackends = const [],
  required bool Function(String) load,
  required List<GgmlDeviceEntry> Function() registered,
  required DiagnosticVulkanResult Function() vulkan,
  required VulkanDeviceProbe Function() vulkanFacts,
  required String? Function() cudaDependency,
  String? Function()? rocmDependency,
  required Map<String, String> environment,
}) {
  final failures = <Map<String, Object?>>[];
  void failure(String backend, String code, [String? dependency]) =>
      failures.add({
        'backend': backend,
        'code': code,
        'missing_dependency': dependency,
      });
  final loaded = <String>{};
  final failedModules = <String>{};
  void loadBundled(String backend) {
    if (!bundledBackends.contains(backend) || loaded.contains(backend)) return;
    if (load(backend)) {
      loaded.add(backend);
      failedModules.remove(backend);
    } else {
      failedModules.add(backend);
    }
  }

  loadBundled('cpu');
  final adapters = bundledBackends.contains('vulkan') ? vulkan() : null;
  final oldLoader =
      adapters?.loaderVersion != null &&
      adapters!.loaderVersion! < VulkanDeviceFacts.vulkan12;
  final absence = oldLoader ? _oldVulkan : adapters?.absence;
  final vulkanIndices = _vulkanFilterIndices(environment);
  final vulkanFilterReason = _vulkanFilterReason(vulkanIndices, adapters);
  final skipVulkan =
      vulkanFilterReason != null ||
      _invalidVulkanIndices(vulkanIndices, adapters) ||
      absence != null &&
          (absence != _softwareOnly || vulkanIndices?.isNotEmpty != true);
  if (skipVulkan && absence == _loaderMissing) {
    failure('vulkan', _loaderMissing, adapters?.missingDependency);
  }
  for (final backend
      in skipVulkan
          ? llamaCppLinuxNonVulkanBackends
          : const ['blas', 'cuda', 'hip', 'vulkan', 'opencl']) {
    loadBundled(backend);
  }
  if (!skipVulkan && abi != Abi.macosArm64 && abi != Abi.macosX64) {
    for (final backend in [
      'vulkan',
      'blas',
      'cuda',
      if (abi == Abi.linuxArm64 || abi == Abi.linuxX64) 'hip',
    ]) {
      loadBundled(backend);
    }
  }
  for (final backend in failedModules) {
    final (dependency, reason) = switch (backend) {
      'cuda' => (cudaDependency(), _cudaMissing),
      'hip' => (rocmDependency?.call(), _rocmMissing),
      _ => (null, _moduleFailed),
    };
    failure(backend, dependency == null ? _moduleFailed : reason, dependency);
  }

  final entries = registered()
      .where((device) => _ggmlBackend(device.registry) != null)
      .toList();
  final available = {
    ...loaded,
    for (final entry in entries) _ggmlBackend(entry.registry)!,
  };
  final gpus = entries
      .where((device) => device.type == 1 || device.type == 2)
      .toList();
  bool software(GgmlDeviceEntry device) =>
      device.isVulkan &&
      (adapters?.devices?.any(
            (adapter) =>
                adapter.isSoftware && adapter.name == device.description,
          ) ??
          false);
  final hasVulkan = gpus.any((device) => device.isVulkan);
  final facts = hasVulkan ? vulkanFacts() : null;
  const params = ModelParams();
  final layers = LlamaCppService.resolveGpuLayersForLoad(
    params,
    isMacosX64: abi == Abi.macosX64,
  );
  final split = params.splitMode.llamaCppValue;
  final desired = selectModelDevices(
    registered: entries,
    listed: null,
    splitMode: split,
    mainGpu: params.mainGpu,
  );
  final decision = resolveVulkanLoadDecision(
    usesGpu: layers > 0,
    backendRegistry: null,
    splitMode: split,
    mainGpu: params.mainGpu,
    registered: () => entries,
    probe: () => facts ?? const VulkanDeviceProbe.devices([]),
  );
  final allowed = decision.devices ?? desired;
  final openClRefused =
      layers > 0 && !decision.refused && allowed.any(isUnsupportedOpenClDevice);
  final cpuFailed = failedModules.contains('cpu');
  final selected = cpuFailed || layers <= 0 || decision.refused || openClRefused
      ? const <GgmlDeviceEntry>[]
      : allowed;
  String? deviceReason(GgmlDeviceEntry device) {
    if (device.deviceId != null &&
        !selected.contains(device) &&
        selected.any((other) => other.deviceId == device.deviceId)) {
      return _duplicateDevice;
    }
    if (isUnsupportedOpenClDevice(device)) return _adreno;
    if (device.isVulkan &&
        vulkanFactsOf(device, facts?.devices ?? const [])?.meetsVulkan12 ==
            false) {
      return _oldVulkan;
    }
    return null;
  }

  bool? considerDeviceUsable(GgmlDeviceEntry entry, VulkanDeviceFacts? fact) {
    if (fact?.meetsVulkan12 == false ||
        isUnsupportedOpenClDevice(entry) ||
        entry.type == 3) {
      return false;
    }
    if (entry.isVulkan && fact == null && !software(entry)) return null;
    return entry.type == 1 || entry.type == 2;
  }

  final reported = <Map<String, Object?>>[];
  final slots = <GgmlDeviceEntry, String>{};
  final occupied = <String>{};
  for (final entry in entries.where((entry) => entry.type != 0).take(32)) {
    final slot = _displaySlot(
      entry.name,
      _ggmlBackend(entry.registry)!,
      occupied,
    );
    slots[entry] = slot;
    final reason = deviceReason(entry);
    final fact = vulkanFactsOf(entry, facts?.devices ?? const []);
    reported.add(
      _device(
        backend: _ggmlBackend(entry.registry)!,
        slot: slot,
        name: entry.description,
        type: software(entry)
            ? 'software'
            : switch (entry.type) {
                1 => 'gpu',
                2 => 'integrated_gpu',
                3 => 'accelerator',
                _ => 'unknown',
              },
        usable: considerDeviceUsable(entry, fact),
        selected: selected.contains(entry),
        reason: reason,
        total: entry.memoryTotalBytes,
        free: entry.memoryFreeBytes,
        fact: fact,
      ),
    );
  }
  _appendVulkanAdapters(
    reported,
    occupied,
    adapters?.devices,
    registered: gpus
        .where((entry) => entry.isVulkan)
        .map((entry) => entry.description),
    absentReason:
        absence ??
        vulkanFilterReason ??
        (failedModules.contains('vulkan')
            ? _moduleFailed
            : hasVulkan
            ? null
            : _vulkanRequirements),
    filterIndices: !skipVulkan ? vulkanIndices : null,
    hardwareUsable: null,
  );

  final hasUsable = gpus.any(
    (entry) =>
        considerDeviceUsable(
          entry,
          vulkanFactsOf(entry, facts?.devices ?? const []),
        ) !=
        false,
  );
  final filtered = {
    ...loaded,
    ...compiledBackends,
  }.any((backend) => _filterHidesAll(backend, environment));
  final gpuFailures = failures
      .where(
        (failure) =>
            failure['backend'] != 'blas' && failure['backend'] != 'cpu',
      )
      .toList();
  final gpuReason = hasUsable
      ? null
      : decision.refused
      ? _oldVulkan
      : openClRefused
      ? _adreno
      : absence ??
            (filtered ? _visibilityFilter : vulkanFilterReason) ??
            (bundledBackends.contains('vulkan') &&
                    !hasVulkan &&
                    gpuFailures.isEmpty
                ? _vulkanRequirements
                : gpuFailures.isNotEmpty
                ? gpuFailures.first['code'] as String
                : ![...available, ...compiledBackends].any(
                    (backend) =>
                        nativeDiagnosticDeviceModules.contains(backend) &&
                            backend != 'cpu' &&
                            backend != 'blas' ||
                        backend == 'metal',
                  )
                ? _notBundled
                : _noGpu);
  final vulkanUnknown =
      gpus.any((device) => device.isVulkan && !software(device)) &&
      facts?.devices == null;
  final usabilityUnknown =
      adapters?.unknown == true ||
      gpuFailures.any((item) => item['code'] == _moduleFailed) ||
      vulkanUnknown;
  final selectedBackends = selected
      .map((device) => _ggmlBackend(device.registry)!)
      .toSet()
      .toList();
  return nativeDiagnosticDeviceResult(
    status: cpuFailed || usabilityUnknown ? 'partial' : 'checked',
    usability: hasUsable
        ? (vulkanUnknown &&
                  gpus.every((device) => device.isVulkan && !software(device))
              ? 'unknown'
              : 'available')
        : usabilityUnknown
        ? 'unknown'
        : 'unavailable',
    available: available.toList()..sort(),
    selectedBackends: cpuFailed || openClRefused
        ? ['unknown']
        : selected.isEmpty
        ? ['cpu']
        : selectedBackends,
    selectedSlots: selected.map((device) => slots[device]).nonNulls.toList(),
    selectionReason: cpuFailed
        ? null
        : layers <= 0
        ? _macosCpu
        : openClRefused
        ? _adreno
        : decision.refused
        ? _oldVulkan
        : selected.isEmpty
        ? (filtered ? _visibilityFilter : gpuReason)
        : null,
    modelDependent: !cpuFailed,
    gpuReason: gpuReason,
    devices: reported,
    failures: failures,
    filters: _filters(environment),
  );
}

/// Reads LiteRT-LM policy and the host adapters where they can be enumerated.
Map<String, Object?> probeLiteRtLmDiagnosticDevices({
  required Abi abi,
  required DiagnosticVulkanResult Function() vulkan,
  required String osVersion,
}) {
  final backends = liteRtLmAvailableNativeBackendsForAbi(abi);
  final backend = liteRtLmDefaultNativeBackendForAbi(abi);
  if (abi == Abi.macosArm64) {
    try {
      liteRtLmEnsureV1PlatformFloor(
        isMacOS: true,
        operatingSystemVersion: osVersion,
      );
    } on LlamaUnsupportedException {
      return nativeDiagnosticDeviceResult(
        status: 'unsupported',
        usability: 'unavailable',
        selectionReason: 'MACOS_OS_TOO_OLD',
        gpuReason: 'MACOS_OS_TOO_OLD',
      );
    }
  }
  if (abi == Abi.linuxArm64) {
    return nativeDiagnosticDeviceResult(
      status: 'checked',
      usability: 'unavailable',
      available: backends,
      selectedBackends: [backend],
      gpuReason: 'GPU_BACKEND_UNAVAILABLE_ON_ABI',
    );
  }
  final adapters = abi == Abi.linuxX64 ? vulkan() : null;
  final reason = adapters == null ? _unsupported : adapters.absence;
  final unknown = adapters == null || adapters.unknown;
  final devices = <Map<String, Object?>>[];
  _appendVulkanAdapters(
    devices,
    <String>{},
    adapters?.devices,
    absentReason: reason,
    hardwareUsable: true,
  );
  return nativeDiagnosticDeviceResult(
    status: unknown ? 'partial' : 'checked',
    usability: unknown
        ? 'unknown'
        : reason == null
        ? 'available'
        : 'unavailable',
    available: backends,
    selectedBackends: [backend],
    selectionReason: backend == 'cpu' ? _platformCpu : null,
    modelDependent: true,
    gpuReason: reason,
    devices: devices,
  );
}

/// Reads the image device registry and reports the placement facts it can prove.
Map<String, Object?> probeStableDiffusionDiagnosticDevices({
  required Abi abi,
  required void Function() enableLogging,
  required int Function() count,
  required List<StableDiffusionDevice> Function() list,
  required DiagnosticImageGpuMemory? Function(int) memory,
  required DiagnosticVulkanResult Function() vulkan,
  required Map<String, String> environment,
}) {
  enableLogging();
  final gpuCount = count();
  final onMac = abi == Abi.macosArm64 || abi == Abi.macosX64;
  final vulkanIndices = _vulkanFilterIndices(environment);
  // The guarded count already tried the upstream list. Retrying an
  // initialization it caught through the unguarded export can abort.
  if (gpuCount < 0 &&
      gpuCount != sd.sd_dart_gpu_status.SD_DART_GPU_NO_BACKEND.value) {
    final filterReason = !onMac && vulkanIndices != null
        ? _vulkanFilterReason(vulkanIndices, vulkan())
        : null;
    return _unreadable(environment, reason: filterReason ?? _failed);
  }
  final entries = list();
  final listed = entries
      .where((entry) => isStableDiffusionGpuDeviceName(entry.name))
      .toList();
  final adapters = gpuCount >= 0 && !onMac ? vulkan() : null;
  final filtered = environment.containsKey('SD_VK_DEVICE');
  final vulkanFilterReason = _vulkanFilterReason(vulkanIndices, adapters);
  final available = {
    'cpu',
    if (entries.any((entry) => entry.name.toUpperCase() == 'BLAS')) 'blas',
    for (final entry in listed)
      if (_ggmlBackend(entry.name) case final String backend) backend,
  };
  final occupies = <String>{};
  final reported = <Map<String, Object?>>[];
  final macPolicyCpu =
      listed.isNotEmpty &&
      selectStableDiffusionDefaultDevice(
            entries,
            isMacosX64: abi == Abi.macosX64,
          ).toUpperCase() ==
          'CPU';
  final memoryBySlot = {
    if (!filtered)
      for (var i = 0; i < gpuCount && i < 32; i++)
        if (memory(i) case final DiagnosticImageGpuMemory value)
          value.slot: value,
  };
  final singleMemory = listed.length == 1
      ? memoryBySlot[listed.single.name]
      : null;
  final low =
      !filtered &&
      (singleMemory?.free ?? (_imageMemoryReserve + 1)) <= _imageMemoryReserve;
  final incomplete = gpuCount > 0 && listed.length != gpuCount;
  final reason = gpuCount == -2
      ? _notBundled
      : incomplete
      ? _failed
      : gpuCount == 0
      ? onMac && _filterHidesAll('metal', environment)
            ? _visibilityFilter
            : vulkanFilterReason ??
                  adapters?.absence ??
                  (adapters == null ? _noGpu : _vulkanRequirements)
      : null;
  final certainSlot =
      gpuCount == 1 && listed.length == 1 && !filtered && !macPolicyCpu;
  String? selectedSlot;
  for (final entry in listed.take(32)) {
    final backend = _ggmlBackend(entry.name) ?? (onMac ? 'metal' : 'vulkan');
    final slot = _displaySlot(entry.name, backend, occupies);
    if (certainSlot) selectedSlot = slot;
    final measurement = memoryBySlot[entry.name];
    final adapterType = adapters?.devices
        ?.where((adapter) => adapter.name == entry.description)
        .firstOrNull
        ?.deviceType;
    reported.add(
      _device(
        backend: backend,
        slot: slot,
        name: entry.description,
        type: switch (adapterType) {
          4 => 'software',
          1 => 'integrated_gpu',
          2 => 'gpu',
          _ =>
            measurement == null
                ? 'unknown'
                : measurement.integrated
                ? 'integrated_gpu'
                : 'gpu',
        },
        usable: gpuCount > 0,
        selected: certainSlot,
        total: measurement?.total ?? 0,
        free: measurement?.free ?? 0,
      ),
    );
  }
  _appendVulkanAdapters(
    reported,
    occupies,
    adapters?.devices,
    registered: listed.map((entry) => entry.description),
    absentReason: reason,
    filterIndices: gpuCount > 0 ? vulkanIndices : null,
    hardwareUsable: false,
  );
  final unknown = incomplete || (gpuCount == 0 && adapters?.unknown == true);
  final gpuBackends = available
      .where((backend) => backend != 'cpu' && backend != 'blas')
      .toList();
  return nativeDiagnosticDeviceResult(
    status: unknown ? 'partial' : 'checked',
    usability: unknown
        ? 'unknown'
        : gpuCount > 0
        ? 'available'
        : 'unavailable',
    available: available.toList()..sort(),
    selectedBackends: macPolicyCpu
        ? ['cpu']
        : incomplete || gpuBackends.length > 1
        ? ['unknown']
        : gpuCount > 0 && gpuBackends.length == 1
        ? gpuBackends
        : ['cpu'],
    selectedSlots: [?selectedSlot],
    selectionReason: macPolicyCpu
        ? _macosCpu
        : gpuCount > 0 && (!certainSlot || low)
        ? _memoryDependent
        : reason,
    modelDependent: gpuCount != -2,
    gpuReason: reason,
    devices: reported,
    filters: _filters(environment),
  );
}

String _displaySlot(String raw, String backend, Set<String> occupied) {
  if (isNativeDiagnosticDeviceSlot(raw) && occupied.add(raw)) return raw;
  for (var i = 0; ; i++) {
    final slot =
        '${backend == 'blas'
            ? 'BLAS'
            : backend == 'opencl'
            ? 'OpenCL'
            : backend}$i';
    if (occupied.add(slot)) return slot;
  }
}

void _appendVulkanAdapters(
  List<Map<String, Object?>> reported,
  Set<String> slots,
  List<LiteRtLmVulkanAdapter>? adapters, {
  Iterable<String> registered = const [],
  required String? absentReason,
  List<int>? filterIndices,
  required bool? hardwareUsable,
}) {
  if (adapters == null) return;
  final registrations = registered.toList();
  final matched = {
    for (final (index, adapter) in adapters.indexed)
      if ((filterIndices == null || filterIndices.contains(index)) &&
          registrations.remove(adapter.name))
        index,
  };
  final seen = {
    for (final index in matched)
      if (adapters[index].physicalId case final String id) id,
  };
  final softwareOnly = adapters.every((adapter) => adapter.isSoftware);
  for (final (index, adapter) in adapters.indexed) {
    if (reported.length >= 32) break;
    if (matched.contains(index)) continue;
    final id = adapter.physicalId;
    final duplicate = id != null && !seen.add(id);
    reported.add(
      _device(
        backend: 'vulkan',
        slot: _displaySlot('VulkanAdapter$index', 'vulkan', slots),
        name: adapter.name,
        type: switch (adapter.deviceType) {
          1 => 'integrated_gpu',
          2 => 'gpu',
          4 => 'software',
          _ => 'unknown',
        },
        usable: adapter.isSoftware || duplicate ? false : hardwareUsable,
        reason: duplicate
            ? _duplicateDevice
            : adapter.isSoftware
            ? softwareOnly
                  ? _softwareOnly
                  : _softwareSkipped
            : filterIndices != null && !filterIndices.contains(index)
            ? _hiddenVulkanAdapter
            : absentReason,
      ),
    );
  }
}

Map<String, Object?> _device({
  required String backend,
  required String slot,
  required String? name,
  required String type,
  required bool? usable,
  bool selected = false,
  String? reason,
  int total = 0,
  int free = 0,
  VulkanDeviceFacts? fact,
}) {
  String? version(int? value) {
    if (value == null || value <= 0) return null;
    final text = VulkanDeviceFacts.formatApiVersion(value);
    return isNativeDiagnosticVulkanVersion(text) ? text : null;
  }

  return {
    'backend': backend,
    'slot': slot,
    'name': sanitizeNativeDiagnosticDeviceName(name),
    'type': type,
    'usable': usable,
    'selected_by_default': selected,
    'reason': reason,
    'memory_total_bytes': nativeDiagnosticMemoryBytes(total),
    'memory_free_bytes': nativeDiagnosticMemoryBytes(free),
    'vulkan_api_version': version(fact?.apiVersion),
    'vulkan_loader_version': version(fact?.instanceApiVersion),
  };
}

DiagnosticVulkanResult _probeVulkan(
  bool windows,
  DynamicLibrary Function(String) openLibrary,
) {
  final dependency = windows
      ? 'vulkan-1.dll'
      : LiteRtLmVulkanLoader.libraryName;
  if (windows && findMissingWindowsLibraries([dependency]).isNotEmpty) {
    return DiagnosticVulkanResult(
      reason: _loaderMissing,
      missingDependency: dependency,
    );
  }
  final DynamicLibrary library;
  try {
    library = openLibrary(dependency);
  } on ArgumentError catch (error) {
    final missing =
        !windows &&
        error.toString().contains(
          '$dependency: cannot open shared object file: No such file or directory',
        );
    return DiagnosticVulkanResult(
      reason: missing ? _loaderMissing : _driverUnavailable,
      missingDependency: missing ? dependency : null,
    );
  }
  final int? loaderVersion;
  if (library.providesSymbol('vkEnumerateInstanceVersion')) {
    final version = library
        .lookupFunction<
          Int32 Function(Pointer<Uint32>),
          int Function(Pointer<Uint32>)
        >('vkEnumerateInstanceVersion');
    loaderVersion = using((arena) {
      final value = arena<Uint32>();
      return version(value) == 0 ? value.value : null;
    });
  } else {
    loaderVersion = 1 << 22;
  }
  final identify = (loaderVersion ?? 0) >= (1 << 22 | 1 << 12);
  var report = LiteRtLmVulkanLoader.tryOpen(
    openLibrary: (_) => library,
    includePhysicalIds: identify,
  )?.listAdapters();
  if (identify && report?.devices == null) {
    report = LiteRtLmVulkanLoader.tryOpen(
      openLibrary: (_) => library,
    )?.listAdapters();
  }
  return DiagnosticVulkanResult(
    devices: report?.devices,
    reason: report?.devices == null ? _driverUnavailable : null,
    loaderVersion: loaderVersion,
  );
}

String? _missingCuda(
  bool windows,
  NativeDiagnosticTarget target,
  DynamicLibrary Function(String) openLibrary,
) {
  if (windows) {
    return findMissingWindowsLibraries(['nvcuda.dll']).isEmpty
        ? null
        : 'nvcuda.dll';
  }
  const driver = 'libcuda.so.1';
  try {
    openLibrary(driver);
  } on ArgumentError catch (error) {
    if (error.toString().contains(
      '$driver: cannot open shared object file: No such file or directory',
    )) {
      return driver;
    }
  }
  return _missingLinuxModuleDependency('cuda', target, openLibrary);
}

String? _missingLinuxModuleDependency(
  String backend,
  NativeDiagnosticTarget target,
  DynamicLibrary Function(String) openLibrary,
) {
  for (final file in target.backendFiles[backend] ?? const <String>[]) {
    if (!File(file).existsSync()) continue;
    try {
      openLibrary(file);
    } on ArgumentError catch (error) {
      if (backend == 'cuda') {
        final failure = classifyNativeLoaderFailure(
          error,
          os: 'linux',
          artifact: file,
        );
        if (failure.code == _cudaMissing) return failure.dependency;
      } else {
        for (final name in nativeDiagnosticRocmDependencies) {
          if (error.toString().contains(
            '$name: cannot open shared object file: No such file or directory',
          )) {
            return name;
          }
        }
      }
    }
  }
  return null;
}

bool _loadGgmlModule(
  DynamicLibrary? library,
  NativeDiagnosticTarget target,
  String backend,
  Abi abi,
  bool windows,
) {
  if (library == null) return false;
  final load = library
      .lookupFunction<
        ggml.ggml_backend_reg_t Function(Pointer<Char>),
        ggml.ggml_backend_reg_t Function(Pointer<Char>)
      >('ggml_backend_load');
  final candidates = target.backendFiles[backend]!;
  final directory = path.dirname(candidates.first);
  final names = LlamaCppLibraryCandidates(
    os: windows ? 'windows' : 'linux',
    abi: abi,
    moduleDirectory: directory,
    listFiles: (_) => candidates.map(path.basename).toList(),
    fileExists: candidates.contains,
  ).backend(backend);
  final sorted = {
    for (final name in names)
      ...candidates.where((candidate) => path.basename(candidate) == name),
    ...candidates,
  };
  final dependencies = <DynamicLibrary>[];
  for (final file in sorted) {
    if (!File(file).existsSync()) continue;
    if (windows) {
      final declared = target.backendDependencies.values.toList();
      final dependenciesForModule = backend == 'cuda'
          ? LlamaCppService.windowsBackendDependencyPaths(
              path.dirname(file),
              backend,
              fileNames: declared.map(path.basename),
            )
          : const <String>[];
      for (final dependency in declared.where(
        (name) =>
            dependenciesForModule.any(
              (expected) => path.basename(expected) == path.basename(name),
            ) ||
            (backend == 'blas' &&
                path.basename(name).toLowerCase().contains('openblas')),
      )) {
        try {
          dependencies.add(DynamicLibrary.open(dependency));
        } on ArgumentError {
          // The module's own loader still gets a chance to resolve it.
        }
      }
    }
    final registration = using((arena) {
      final preload = windows ? _preloadWindowsModule(file, arena) : nullptr;
      try {
        return load(file.toNativeUtf8(allocator: arena).cast());
      } finally {
        if (preload != nullptr) {
          DynamicLibrary.open('kernel32.dll').lookupFunction<
            Int32 Function(Pointer<Void>),
            int Function(Pointer<Void>)
          >('FreeLibrary')(preload);
        }
      }
    });
    if (registration != nullptr) return true;
  }
  return false;
}

Pointer<Void> _preloadWindowsModule(String file, Arena arena) {
  final kernel = DynamicLibrary.open('kernel32.dll');
  final load = kernel
      .lookupFunction<
        Pointer<Void> Function(Pointer<Utf16>, Pointer<Void>, Uint32),
        Pointer<Void> Function(Pointer<Utf16>, Pointer<Void>, int)
      >('LoadLibraryExW');
  final setErrorMode = kernel
      .lookupFunction<Uint32 Function(Uint32), int Function(int)>(
        'SetErrorMode',
      );
  final previous = setErrorMode(1);
  try {
    setErrorMode(previous | 1);
    return load(
      file.toNativeUtf16(allocator: arena),
      nullptr,
      LlamaCppService.windowsBackendModuleLoadFlags(file),
    );
  } finally {
    setErrorMode(previous);
  }
}

List<GgmlDeviceEntry> _registeredGgmlDevices(
  DynamicLibrary Function(String) resolve,
  DynamicLibrary? Function(String) find,
) {
  final count = resolve(
    'ggml_backend_dev_count',
  ).lookupFunction<Size Function(), int Function()>('ggml_backend_dev_count')();
  if (count == 0) return const [];
  if (count < 0 || count > 256) {
    throw const FormatException('Invalid ggml registry size');
  }
  final get = resolve('ggml_backend_dev_get')
      .lookupFunction<
        ggml.ggml_backend_dev_t Function(Size),
        ggml.ggml_backend_dev_t Function(int)
      >('ggml_backend_dev_get');
  final registry = resolve('ggml_backend_dev_backend_reg')
      .lookupFunction<
        ggml.ggml_backend_reg_t Function(ggml.ggml_backend_dev_t),
        ggml.ggml_backend_reg_t Function(ggml.ggml_backend_dev_t)
      >('ggml_backend_dev_backend_reg');
  final registryName = resolve('ggml_backend_reg_name')
      .lookupFunction<
        Pointer<Char> Function(ggml.ggml_backend_reg_t),
        Pointer<Char> Function(ggml.ggml_backend_reg_t)
      >('ggml_backend_reg_name');
  final type = resolve('ggml_backend_dev_type')
      .lookupFunction<
        UnsignedInt Function(ggml.ggml_backend_dev_t),
        int Function(ggml.ggml_backend_dev_t)
      >('ggml_backend_dev_type');
  final name = resolve('ggml_backend_dev_name')
      .lookupFunction<
        Pointer<Char> Function(ggml.ggml_backend_dev_t),
        Pointer<Char> Function(ggml.ggml_backend_dev_t)
      >('ggml_backend_dev_name');
  final description = resolve('ggml_backend_dev_description')
      .lookupFunction<
        Pointer<Char> Function(ggml.ggml_backend_dev_t),
        Pointer<Char> Function(ggml.ggml_backend_dev_t)
      >('ggml_backend_dev_description');
  const guardedName = 'llama_dart_ggml_backend_dev_get_props';
  const rawName = 'ggml_backend_dev_get_props';
  const memoryName = 'ggml_backend_dev_memory';
  final guarded = find(guardedName)
      ?.lookupFunction<
        Bool Function(
          ggml.ggml_backend_dev_t,
          Pointer<ggml.ggml_backend_dev_props>,
        ),
        bool Function(
          ggml.ggml_backend_dev_t,
          Pointer<ggml.ggml_backend_dev_props>,
        )
      >(guardedName);
  final raw = guarded == null
      ? find(rawName)?.lookupFunction<
          Void Function(
            ggml.ggml_backend_dev_t,
            Pointer<ggml.ggml_backend_dev_props>,
          ),
          void Function(
            ggml.ggml_backend_dev_t,
            Pointer<ggml.ggml_backend_dev_props>,
          )
        >(rawName)
      : null;
  final rawMemory = guarded == null && raw == null
      ? find(memoryName)?.lookupFunction<
          Void Function(ggml.ggml_backend_dev_t, Pointer<Size>, Pointer<Size>),
          void Function(ggml.ggml_backend_dev_t, Pointer<Size>, Pointer<Size>)
        >(memoryName)
      : null;
  return using((arena) {
    final result = <GgmlDeviceEntry>[];
    final props = arena<ggml.ggml_backend_dev_props>();
    final free = arena<Size>();
    final total = arena<Size>();
    for (var index = 0; index < count; index++) {
      final device = get(index);
      if (device == nullptr) continue;
      final reg = registry(device);
      if (reg == nullptr) continue;
      final family = _boundedText(registryName(reg), 128);
      if (family == null || _ggmlBackend(family) == null) continue;
      final kind = type(device);
      final validProps =
          kind != 0 && (guarded?.call(device, props) ?? raw != null);
      if (validProps && raw != null) raw(device, props);
      free.value = total.value = 0;
      if (kind != 0) rawMemory?.call(device, free, total);
      result.add(
        GgmlDeviceEntry(
          name: _boundedText(name(device), 256) ?? '',
          type: kind,
          registry: family,
          description: _boundedText(description(device), 512) ?? '',
          deviceId: validProps ? _boundedText(props.ref.device_id, 256) : null,
          memoryFreeBytes: validProps ? props.ref.memory_free : free.value,
          memoryTotalBytes: validProps ? props.ref.memory_total : total.value,
        ),
      );
    }
    return result;
  });
}

String? _boundedText(Pointer<Char> value, int capacity) {
  if (value == nullptr) return null;
  final bytes = value.cast<Uint8>();
  for (var i = 0; i < capacity; i++) {
    if (bytes[i] == 0) {
      return utf8.decode(bytes.asTypedList(i), allowMalformed: true);
    }
  }
  return null;
}

void _muteImageLogging(DynamicLibrary library) {
  final enable = library.lookupFunction<Void Function(), void Function()>(
    'sd_dart_log_enable',
  );
  final level = library
      .lookupFunction<Void Function(Int32), void Function(int)>(
        'sd_dart_log_set_level',
      );
  enable();
  level(sd.sd_log_level_t.SD_LOG_ERROR.value + 1);
}

List<StableDiffusionDevice> _listImageDevices(DynamicLibrary library) {
  final list = library
      .lookupFunction<
        Size Function(Pointer<Char>, Size),
        int Function(Pointer<Char>, int)
      >('sd_list_devices');
  final length = list(nullptr, 0);
  if (length < 0 || length > 64 * 1024) {
    throw const FormatException('Invalid image device list size');
  }
  if (length == 0) return const [];
  return using((arena) {
    final buffer = arena<Char>(length + 1);
    if (list(buffer, length + 1) > length) {
      throw const FormatException('Image device list changed');
    }
    final text = _boundedText(buffer, length + 1);
    if (text == null) {
      throw const FormatException('Unterminated image device list');
    }
    return parseStableDiffusionDeviceList(text);
  });
}

DiagnosticImageGpuMemory? _readImageGpuMemory(
  DynamicLibrary library,
  int index,
) {
  final read = library
      .lookupFunction<
        Int32 Function(Int32, Pointer<sd.sd_dart_gpu_device_memory_t>),
        int Function(int, Pointer<sd.sd_dart_gpu_device_memory_t>)
      >('sd_dart_gpu_device_memory');
  return using((arena) {
    final pointer = arena<sd.sd_dart_gpu_device_memory_t>();
    if (read(index, pointer) != 0) return null;
    final info = pointer.ref;
    final name = <int>[];
    for (var i = 0; i < 64 && info.name[i] != 0; i++) {
      name.add(info.name[i] & 255);
    }
    return (
      slot: utf8.decode(name, allowMalformed: true),
      integrated:
          info.type ==
          sd.sd_dart_gpu_device_type.SD_DART_GPU_DEVICE_INTEGRATED.value,
      total: info.total_bytes,
      free: info.free_bytes,
    );
  });
}
