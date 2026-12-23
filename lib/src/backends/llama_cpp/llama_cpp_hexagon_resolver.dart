import 'dart:ffi';
import 'dart:io';
import 'dart:isolate';

import 'package:ffi/ffi.dart';
import 'package:path/path.dart' as path;

import '../../core/engine/llama_cpp_hexagon_report.dart';
import '../../core/engine/llama_cpp_openvino_report.dart';
import '../../core/exceptions.dart';
import '../../core/models/config/compute_device.dart';
import '../../core/models/inference/model_params.dart';
import '../../hook/hexagon_asset_manifest.dart';
import '../isolate_shutdown_releases.dart';
import 'bindings.dart';
import 'build_identity.dart';
import 'exit_teardown_api.dart';
import 'native_barrier_api.dart';
import 'runtime_admission.dart';

/// ABI override used by host unit tests for llama.cpp NPU load gates.
Abi? debugLlamaCppAbiOverride;

/// Returns the ABI consulted by pre-load llama.cpp NPU platform gates.
Abi llamaCppGateAbi() => debugLlamaCppAbiOverride ?? Abi.current();

String _llamaCppGateOperatingSystem() {
  final override = debugLlamaCppAbiOverride;
  if (override != null) {
    if (override == Abi.androidArm64 ||
        override == Abi.androidX64 ||
        override == Abi.androidArm ||
        override == Abi.androidIA32) {
      return 'android';
    }
    if (override == Abi.macosArm64 || override == Abi.macosX64) {
      return 'macos';
    }
    if (override == Abi.linuxArm64 || override == Abi.linuxX64) {
      return 'linux';
    }
    if (override == Abi.windowsArm64 || override == Abi.windowsX64) {
      return 'windows';
    }
    if (override == Abi.iosArm64 || override == Abi.iosX64) {
      return 'ios';
    }
  }
  return Platform.operatingSystem;
}

/// Validates explicit llama.cpp NPU loads before starting the worker or
/// handing model weights to the runtime.
void llamaCppEnsureNpuLoadParamsSupported(
  ModelParams params, {
  Abi? abi,
  String? operatingSystem,
}) {
  if (params.device != ComputeDevice.npu) return;

  final resolvedAbi = abi ?? llamaCppGateAbi();
  final os = operatingSystem ?? _llamaCppGateOperatingSystem();
  if (os == 'linux' && resolvedAbi == Abi.linuxX64) {
    final cacheDir = params.openVinoCacheDir;
    final unsupported = [
      if (params.hexagonAssetsDir != null) 'hexagonAssetsDir',
      if (params.gpuLayers == 0) 'gpuLayers=0',
      if (params.gpuDevices != null) 'gpuDevices',
      if (params.tensorSplit != null) 'tensorSplit',
      if (params.gpuMemoryFit != null) 'gpuMemoryFit',
      if (params.splitMode == ModelSplitMode.row ||
          params.splitMode == ModelSplitMode.tensor)
        'splitMode=${params.splitMode.name}',
      if (params.moeCacheBytes > 0) 'moeCacheBytes',
      if (params.maxParallelSequences > 1) 'maxParallelSequences',
      if (params.maxParallelGenerations > 1) 'maxParallelGenerations',
      if (params.loadMtp) 'loadMtp',
      if (params.speculativeRollbackTokenMax > 0) 'speculativeRollbackTokenMax',
    ];
    if (unsupported.isNotEmpty) {
      throw LlamaUnsupportedException(
        'llama.cpp OpenVINO NPU on Linux x64 does not support '
        '${unsupported.join(', ')}. Use the default values for these options.',
      );
    }
    if (cacheDir != null &&
        (!path.isAbsolute(cacheDir) ||
            cacheDir.contains('\x00') ||
            !Directory(cacheDir).existsSync())) {
      throw LlamaOpenVinoUnsupportedException(
        'ModelParams.openVinoCacheDir must be an existing absolute directory.',
        status: LlamaCppOpenVinoStatus.probeFailed,
      );
    }
    return;
  }
  if (os != 'android' || resolvedAbi != Abi.androidArm64) {
    throw llamaCppNpuPlatformUnsupported(os, resolvedAbi);
  }
  if (params.openVinoCacheDir != null) {
    throw LlamaUnsupportedException(
      'ModelParams.openVinoCacheDir requires llama.cpp OpenVINO NPU on Linux '
      'x64. Leave it unset for Android arm64 Hexagon.',
    );
  }
  _ensureHexagonLoadParamsSupported(params);
}

/// Produces the explicit NPU refusal for unsupported native platforms.
LlamaUnsupportedException llamaCppNpuPlatformUnsupported(
  String os,
  Abi abi,
) => LlamaUnsupportedException(
  'ComputeDevice.npu is not available for llama.cpp on $os ($abi). '
  '$llamaCppHexagonPlatformRequirement $llamaCppOpenVinoPlatformRequirement '
  '${os == 'windows' ? '$llamaCppOpenVinoWindowsDeferredReason ' : ''}'
  'Use ComputeDevice.auto, cpu or gpu.',
);

void _ensureHexagonLoadParamsSupported(ModelParams params) {
  if (params.hexagonAssetsDir?.contains('!/') ?? false) {
    throw LlamaUnsupportedException(
      'llama.cpp Hexagon NPU on android_arm64 requires extracted DSP skeleton '
      'assets. Extract assets/hexagon/ into an app-private directory instead '
      'of passing an APK-backed path.',
    );
  }

  if (params.gpuDevices != null) {
    throw LlamaUnsupportedException(
      'ModelParams.gpuDevices is not supported with ComputeDevice.npu on '
      'llama.cpp: Qualcomm Hexagon NPU targets single-device HTP0. Leave '
      'gpuDevices unset.',
    );
  }
  if (params.tensorSplit != null) {
    throw LlamaUnsupportedException(
      'ModelParams.tensorSplit is not supported with ComputeDevice.npu on '
      'llama.cpp: Qualcomm Hexagon NPU targets single-device HTP0. Leave '
      'tensorSplit unset.',
    );
  }
  if (params.gpuMemoryFit != null) {
    throw LlamaUnsupportedException(
      'ModelParams.gpuMemoryFit is not supported with ComputeDevice.npu on '
      'llama.cpp: Qualcomm Hexagon NPU targets single-device HTP0. Leave '
      'gpuMemoryFit unset.',
    );
  }
  if (params.splitMode == ModelSplitMode.row) {
    throw LlamaUnsupportedException(
      'ModelParams.splitMode ModelSplitMode.row is not supported with '
      'ComputeDevice.npu on llama.cpp: Qualcomm Hexagon NPU runs single-device '
      'on HTP0.',
    );
  }
  if (params.moeCacheBytes > 0) {
    throw LlamaUnsupportedException(
      'ModelParams.moeCacheBytes is not supported with ComputeDevice.npu on '
      'llama.cpp: Qualcomm Hexagon NPU runs without GPU MoE buffer caches.',
    );
  }
  if (params.maxParallelGenerations > 1) {
    throw LlamaUnsupportedException(
      'ModelParams.maxParallelGenerations is not supported with '
      'ComputeDevice.npu on llama.cpp: Qualcomm Hexagon NPU runs one '
      'generation at a time. Leave it at 1.',
    );
  }
}

/// Process-wide sticky latch of the skeleton directory registered with
/// `ggml-hexagon`.
String? _registeredHexagonSkeletonDir;

/// Clears the in-process Hexagon skeleton registration latch for tests.
void resetLlamaCppHexagonRegistrationLatchForTesting() {
  _registeredHexagonSkeletonDir = null;
}

/// Result of inspecting `libllamadart.so` barriers, teardown, and admission.
typedef LlamaCppHexagonRuntimeProbe = ({
  bool libraryLoaded,
  bool admitted,
  String? buildIdentity,
  String? primaryLibraryPath,
  NativeBarrierApi? barrier,
  ExitTeardownApi? exitTeardown,
  Pointer<NativeFunction<Void Function(Pointer<Void>)>>? ggmlBackendFreeAddress,
  void Function()? close,
});

/// Extracted path and known presence of `libggml-hexagon.so`.
typedef LlamaCppHexagonHostModuleProbe = ({bool? present, String? filePath});

/// Result of opening and verifying `libcdsprpc.so` via `dlopen`.
typedef LlamaCppHexagonFastRpcProbe = ({bool opened, void Function()? close});

/// Resolved Hexagon session check report together with its `HTP0` device handle.
final class LlamaCppHexagonResolution {
  /// Creates a resolution result pairing [report] and optional [htp0Device].
  const LlamaCppHexagonResolution({required this.report, this.htp0Device});

  /// Public report describing prerequisite checks and session outcome.
  final LlamaCppHexagonReport report;

  /// Registered `HTP0` backend device handle when [report.isAvailable] is `true`.
  final ggml_backend_dev_t? htp0Device;
}

const String _runtimeRequirement =
    'Update to a compatible Hexagon-enabled llamadart-native build exposing '
    'llama_dart_build_identity, NativeBarrierApi, and ExitTeardownApi.';

const String _missingFastRpcReason =
    'Qualcomm FastRPC (libcdsprpc.so) could not be opened on this device. '
    'Verify this device has a Qualcomm Hexagon DSP and add '
    '<uses-native-library android:name="libcdsprpc.so" '
    'android:required="false" /> to AndroidManifest.xml.';

const String _missingSkeletonAssetsReason =
    'llama.cpp Hexagon NPU requires an extracted app-private '
    'hexagonAssetsDir containing hexagon-assets.json and matching '
    'libggml-htp-v*.so DSP skeletons.';

/// Verifies Hexagon runtime, manifest, SHA-256, FastRPC, environment setup,
/// sticky registration latch, and caught-exception `HTP0` session probing.
final class LlamaCppHexagonResolver {
  /// Creates a Hexagon resolver with optional dependency overrides for testing.
  const LlamaCppHexagonResolver({
    bool Function()? isAndroid,
    Abi Function()? currentAbi,
    LlamaCppHexagonRuntimeProbe Function()? inspectRuntime,
    LlamaCppHexagonHostModuleProbe Function()? locateHostModule,
    LlamaCppHexagonFastRpcProbe Function()? openFastRpc,
    int Function(String name, String value, int overwrite)? setEnv,
    String? Function(String name)? getEnv,
    bool Function(String loadTarget)? loadBackendModule,
    ggml_backend_dev_t? Function()? findHtp0Device,
    bool Function()? isHtp0Registered,
    String Function(String dir)? canonicalizeDir,
  }) : _isAndroid = isAndroid,
       _currentAbi = currentAbi,
       _inspectRuntime = inspectRuntime,
       _locateHostModule = locateHostModule,
       _openFastRpc = openFastRpc,
       _setEnv = setEnv,
       _getEnv = getEnv,
       _loadBackendModule = loadBackendModule,
       _findHtp0Device = findHtp0Device,
       _isHtp0Registered = isHtp0Registered,
       _canonicalizeDir = canonicalizeDir;

  final bool Function()? _isAndroid;
  final Abi Function()? _currentAbi;
  final LlamaCppHexagonRuntimeProbe Function()? _inspectRuntime;
  final LlamaCppHexagonHostModuleProbe Function()? _locateHostModule;
  final LlamaCppHexagonFastRpcProbe Function()? _openFastRpc;
  final int Function(String name, String value, int overwrite)? _setEnv;
  final String? Function(String name)? _getEnv;
  final bool Function(String loadTarget)? _loadBackendModule;
  final ggml_backend_dev_t? Function()? _findHtp0Device;
  final bool Function()? _isHtp0Registered;
  final String Function(String dir)? _canonicalizeDir;

  /// Runs prerequisite verification and opens a short-lived `HTP0` session.
  LlamaCppHexagonResolution resolve({
    String? hexagonAssetsDir,
    String? manifestPath,
  }) {
    final isAndroid = _isAndroid?.call() ?? Platform.isAndroid;
    final abi = _currentAbi?.call() ?? Abi.current();
    if (!isAndroid || abi != Abi.androidArm64) {
      return LlamaCppHexagonResolution(
        report: LlamaCppHexagonReport(
          status: LlamaCppHexagonStatus.unsupportedPlatform,
          unsupportedReason:
              '$llamaCppHexagonPlatformRequirement Current ABI: $abi.',
        ),
      );
    }

    final runtime = (_inspectRuntime ?? _defaultInspectRuntime)();
    try {
      if (!runtime.libraryLoaded ||
          !runtime.admitted ||
          runtime.buildIdentity == null ||
          runtime.buildIdentity!.isEmpty ||
          runtime.barrier == null ||
          runtime.exitTeardown == null ||
          runtime.ggmlBackendFreeAddress == null ||
          runtime.ggmlBackendFreeAddress == nullptr) {
        return LlamaCppHexagonResolution(
          report: LlamaCppHexagonReport(
            status: LlamaCppHexagonStatus.runtimeUnsupported,
            unsupportedReason:
                'libllamadart.so could not be admitted or lacks required '
                'exception-barrier / exit-teardown symbols. '
                '$_runtimeRequirement',
          ),
        );
      }

      final hostModule =
          (_locateHostModule ??
          () => _defaultLocateHostModule(runtime.primaryLibraryPath))();
      if (hostModule.present == null) {
        return _unverifiableHostLibraryReport(hexagonHostLibraryFileName);
      }
      if (hostModule.present == false) {
        return LlamaCppHexagonResolution(
          report: LlamaCppHexagonReport(
            status: LlamaCppHexagonStatus.missingHostModule,
            hasHostModule: false,
            unsupportedReason:
                '$hexagonHostLibraryFileName is not bundled for android-arm64. '
                'Opt into hexagon via llamadart_native_backends.',
          ),
        );
      }

      final fastRpc = (_openFastRpc ?? _defaultOpenFastRpc)();
      try {
        if (!fastRpc.opened) {
          return LlamaCppHexagonResolution(
            report: LlamaCppHexagonReport(
              status: LlamaCppHexagonStatus.missingFastRpc,
              hasHostModule: true,
              hasFastRpc: false,
              unsupportedReason: _missingFastRpcReason,
            ),
          );
        }

        return _verifyAndProbeSession(
          runtime: runtime,
          hostModulePath: hostModule.filePath,
          hexagonAssetsDir: hexagonAssetsDir,
          manifestPath: manifestPath,
        );
      } finally {
        fastRpc.close?.call();
      }
    } finally {
      runtime.close?.call();
    }
  }

  LlamaCppHexagonResolution _verifyAndProbeSession({
    required LlamaCppHexagonRuntimeProbe runtime,
    required String? hostModulePath,
    required String? hexagonAssetsDir,
    required String? manifestPath,
  }) {
    if (hexagonAssetsDir == null ||
        hexagonAssetsDir.trim().isEmpty ||
        hexagonAssetsDir.contains('!/')) {
      return _missingAssetsReport();
    }

    final dirType = FileSystemEntity.typeSync(
      hexagonAssetsDir,
      followLinks: false,
    );
    if (dirType == FileSystemEntityType.link) {
      return LlamaCppHexagonResolution(
        report: LlamaCppHexagonReport(
          status: LlamaCppHexagonStatus.invalidSkeletonHash,
          hasHostModule: true,
          hasFastRpc: true,
          unsupportedReason:
              'Hexagon skeleton directory must be a regular app-private '
              'directory, not a symbolic link.',
        ),
      );
    }
    if (dirType != FileSystemEntityType.directory) {
      return _missingAssetsReport();
    }

    final resolvedManifestPath =
        manifestPath ??
        path.join(hexagonAssetsDir, hexagonAssetManifestFileName);
    final manifestType = FileSystemEntity.typeSync(
      resolvedManifestPath,
      followLinks: false,
    );
    if (manifestType == FileSystemEntityType.link) {
      return LlamaCppHexagonResolution(
        report: LlamaCppHexagonReport(
          status: LlamaCppHexagonStatus.invalidSkeletonHash,
          hasHostModule: true,
          hasFastRpc: true,
          unsupportedReason:
              '$hexagonAssetManifestFileName must be a regular file, not a '
              'symbolic link.',
        ),
      );
    }
    if (manifestType != FileSystemEntityType.file) {
      return _missingAssetsReport();
    }

    final HexagonAssetManifest manifest;
    try {
      manifest = HexagonAssetManifest.parse(
        File(resolvedManifestPath).readAsStringSync(),
      );
    } on HexagonAssetManifestException catch (error) {
      return _manifestMismatchReport(error.message);
    } on FileSystemException {
      return _missingAssetsReport();
    }

    final loadedIdentity = runtime.buildIdentity!;
    if (!manifest.ownerBuildIdentity.contains(loadedIdentity)) {
      return _manifestMismatchReport(
        '$hexagonAssetManifestFileName owner_build_identity does not match the '
        'loaded libllamadart build identity.',
      );
    }

    final hostFailure = _verifyHostLibrary(
      filePath: hostModulePath,
      expectedDigest: manifest.files[hexagonHostLibraryFileName]!,
      label: hexagonHostLibraryFileName,
    );
    if (hostFailure != null) {
      return hostFailure;
    }
    final primaryFailure = _verifyHostLibrary(
      filePath: runtime.primaryLibraryPath,
      expectedDigest: manifest.files[hexagonPrimaryLibraryFileName]!,
      label: hexagonPrimaryLibraryFileName,
    );
    if (primaryFailure != null) {
      return primaryFailure;
    }

    final skeletonScan = _scanAndVerifySkeletons(
      hexagonAssetsDir: hexagonAssetsDir,
      manifest: manifest,
    );
    if (skeletonScan.error != null) {
      return skeletonScan.error!;
    }
    final verifiedSkeletons = skeletonScan.verifiedSkeletons!;

    final String canonicalDir;
    try {
      canonicalDir =
          _canonicalizeDir?.call(hexagonAssetsDir) ??
          Directory(hexagonAssetsDir).resolveSymbolicLinksSync();
    } on FileSystemException {
      return _missingAssetsReport();
    }

    var registeredDir = _registeredHexagonSkeletonDir;
    var alreadyRegistered = registeredDir != null;
    final getEnv = _getEnv ?? _defaultGetEnv;
    if (registeredDir == null) {
      alreadyRegistered =
          (_isHtp0Registered ??
          () => (_findHtp0Device ?? _defaultFindHtp0Device)() != null)();
      if (alreadyRegistered) {
        // Other libraries can reorder or replace the shared ADSP search path.
        final existingEnv = getEnv('GGML_HEXAGON_LIBHTP_DIR');
        if (existingEnv != null && existingEnv.isNotEmpty) {
          try {
            registeredDir =
                _canonicalizeDir?.call(existingEnv) ??
                Directory(existingEnv).resolveSymbolicLinksSync();
          } on FileSystemException {
            registeredDir = existingEnv;
          }
          _registeredHexagonSkeletonDir = registeredDir;
        }
      }
    }

    if (alreadyRegistered && registeredDir != canonicalDir) {
      return LlamaCppHexagonResolution(
        report: LlamaCppHexagonReport(
          status: LlamaCppHexagonStatus.reinitializationRequired,
          verifiedSkeletons: verifiedSkeletons,
          hasHostModule: true,
          hasFastRpc: true,
          unsupportedReason: registeredDir == null
              ? 'Qualcomm Hexagon HTP is already initialized, but llamadart '
                    'cannot verify its skeleton directory. Restart the process '
                    'to initialize Hexagon with the requested directory.'
              : 'Qualcomm Hexagon HTP is already initialized in this process '
                    'for a different skeleton directory. Restart the process '
                    'to switch directories.',
        ),
      );
    }

    if (registeredDir == null) {
      final existingEntries =
          getEnv('ADSP_LIBRARY_PATH')?.split(';') ?? const <String>[];
      final searchPath = [
        canonicalDir,
        ...existingEntries.where(
          (entry) => entry.isNotEmpty && entry != canonicalDir,
        ),
      ].join(';');
      final setEnv = _setEnv ?? _defaultSetEnv;
      if (setEnv('ADSP_LIBRARY_PATH', searchPath, 1) != 0 ||
          setEnv('GGML_HEXAGON_LIBHTP_DIR', canonicalDir, 1) != 0) {
        return _sessionFailedReport(
          'Failed to configure ADSP_LIBRARY_PATH and GGML_HEXAGON_LIBHTP_DIR '
          'before registering $hexagonHostLibraryFileName.',
          verifiedSkeletons: verifiedSkeletons,
        );
      }

      final loaded = (_loadBackendModule ?? _defaultLoadBackendModule)(
        hostModulePath!,
      );
      if (!loaded) {
        return _sessionFailedReport(
          'Failed to load or register $hexagonHostLibraryFileName.',
          verifiedSkeletons: verifiedSkeletons,
        );
      }
      _registeredHexagonSkeletonDir = canonicalDir;
    }

    final htp0 = (_findHtp0Device ?? _defaultFindHtp0Device)();
    if (htp0 == null || htp0 == nullptr) {
      return _sessionFailedReport(
        'Hexagon HTP0 device did not appear in the ggml backend registry.',
        verifiedSkeletons: verifiedSkeletons,
      );
    }

    final barrier = runtime.barrier!;
    final exitTeardown = runtime.exitTeardown!;
    barrier.clearLastError();
    final backend = barrier.ggmlBackendDevInit(htp0, nullptr);
    if (backend == nullptr) {
      final errPtr = barrier.lastError();
      final rawError = errPtr == nullptr
          ? null
          : errPtr.cast<Utf8>().toDartString();
      final sanitized = _sanitizePathFreeNativeError(
        rawError,
        secretPaths: [hexagonAssetsDir, canonicalDir, ?manifestPath],
      );
      return _sessionFailedReport(
        sanitized.isEmpty
            ? 'ggml_backend_dev_init(HTP0) failed to open a Hexagon session.'
            : 'Hexagon HTP0 session initialization failed: $sanitized',
        verifiedSkeletons: verifiedSkeletons,
      );
    }

    exitTeardown.track(
      backend.cast(),
      runtime.ggmlBackendFreeAddress!,
      exitStageValue(ShutdownStage.backend),
    );
    try {
      return LlamaCppHexagonResolution(
        report: LlamaCppHexagonReport(
          status: LlamaCppHexagonStatus.available,
          deviceName: 'HTP0',
          verifiedSkeletons: verifiedSkeletons,
          hasFastRpc: true,
          hasHostModule: true,
        ),
        htp0Device: htp0,
      );
    } finally {
      exitTeardown.free(backend.cast());
    }
  }

  LlamaCppHexagonResolution? _verifyHostLibrary({
    required String? filePath,
    required String expectedDigest,
    required String label,
  }) {
    final file =
        filePath == null ||
            !path.isAbsolute(filePath) ||
            filePath.contains('!/')
        ? null
        : File(filePath);
    final entityType = file == null
        ? null
        : FileSystemEntity.typeSync(file.path, followLinks: false);
    if (entityType == FileSystemEntityType.link) {
      return _manifestMismatchReport(
        'Extracted $label must not be a symbolic link.',
      );
    }
    if (file == null || entityType != FileSystemEntityType.file) {
      return _unverifiableHostLibraryReport(
        label,
        hasHostModule: true,
        hasFastRpc: true,
      );
    }
    try {
      final digest = fileSha256Sync(file);
      if (digest != expectedDigest) {
        return _manifestMismatchReport(
          'Extracted $label SHA-256 disagrees with $hexagonAssetManifestFileName.',
        );
      }
    } on FileSystemException {
      return _manifestMismatchReport(
        'Failed to read extracted $label for SHA-256 verification.',
      );
    }
    return null;
  }

  LlamaCppHexagonResolution _unverifiableHostLibraryReport(
    String label, {
    bool? hasHostModule,
    bool? hasFastRpc,
  }) {
    final sidecarGuidance = label == hexagonHostLibraryFileName
        ? ' Bundle the Hexagon sidecar via llamadart_native_backends '
              'next to libllamadart.so.'
        : '';
    return LlamaCppHexagonResolution(
      report: LlamaCppHexagonReport(
        status: LlamaCppHexagonStatus.runtimeUnsupported,
        hasHostModule: hasHostModule,
        hasFastRpc: hasFastRpc,
        unsupportedReason:
            'Could not verify $label SHA-256 from an extracted library. '
            'Enable JNI library extraction with '
            'packaging.jniLibs.useLegacyPackaging = true and rebuild the app.'
            '$sidecarGuidance',
      ),
    );
  }

  ({LlamaCppHexagonResolution? error, List<String>? verifiedSkeletons})
  _scanAndVerifySkeletons({
    required String hexagonAssetsDir,
    required HexagonAssetManifest manifest,
  }) {
    final expectedSkeletons = manifest.skeletonDigests;
    final List<FileSystemEntity> entries;
    try {
      entries = Directory(hexagonAssetsDir).listSync(followLinks: false);
    } on FileSystemException {
      return (error: _missingAssetsReport(), verifiedSkeletons: null);
    }

    final verified = <String>[];
    for (final entity in entries) {
      final baseName = path.basename(entity.path);
      if (!isHexagonDspSkeletonName(baseName)) continue;

      final type = FileSystemEntity.typeSync(entity.path, followLinks: false);
      if (type != FileSystemEntityType.file || entity is! File) {
        return (
          error: LlamaCppHexagonResolution(
            report: LlamaCppHexagonReport(
              status: LlamaCppHexagonStatus.invalidSkeletonHash,
              hasHostModule: true,
              hasFastRpc: true,
              unsupportedReason:
                  'Hexagon DSP skeleton $baseName must be a regular non-symlink '
                  'file.',
            ),
          ),
          verifiedSkeletons: null,
        );
      }

      final expectedDigest = expectedSkeletons[baseName];
      if (expectedDigest == null) {
        return (
          error: LlamaCppHexagonResolution(
            report: LlamaCppHexagonReport(
              status: LlamaCppHexagonStatus.invalidSkeletonHash,
              hasHostModule: true,
              hasFastRpc: true,
              unsupportedReason:
                  'Unlisted Hexagon DSP skeleton $baseName found outside '
                  '$hexagonAssetManifestFileName.',
            ),
          ),
          verifiedSkeletons: null,
        );
      }

      final String actualDigest;
      try {
        actualDigest = fileSha256Sync(entity);
      } on FileSystemException {
        return (
          error: LlamaCppHexagonResolution(
            report: LlamaCppHexagonReport(
              status: LlamaCppHexagonStatus.invalidSkeletonHash,
              hasHostModule: true,
              hasFastRpc: true,
              unsupportedReason:
                  'Failed to read Hexagon DSP skeleton $baseName for SHA-256 '
                  'verification.',
            ),
          ),
          verifiedSkeletons: null,
        );
      }

      if (actualDigest != expectedDigest) {
        return (
          error: LlamaCppHexagonResolution(
            report: LlamaCppHexagonReport(
              status: LlamaCppHexagonStatus.invalidSkeletonHash,
              hasHostModule: true,
              hasFastRpc: true,
              unsupportedReason:
                  'Hexagon DSP skeleton $baseName failed SHA-256 verification '
                  'against $hexagonAssetManifestFileName.',
            ),
          ),
          verifiedSkeletons: null,
        );
      }
      verified.add(baseName);
    }

    if (verified.isEmpty) {
      return (error: _missingAssetsReport(), verifiedSkeletons: null);
    }
    verified.sort();
    return (error: null, verifiedSkeletons: verified);
  }

  LlamaCppHexagonResolution _missingAssetsReport() => LlamaCppHexagonResolution(
    report: LlamaCppHexagonReport(
      status: LlamaCppHexagonStatus.missingSkeletonAssets,
      hasHostModule: true,
      hasFastRpc: true,
      unsupportedReason: _missingSkeletonAssetsReason,
    ),
  );

  LlamaCppHexagonResolution _manifestMismatchReport(String reason) =>
      LlamaCppHexagonResolution(
        report: LlamaCppHexagonReport(
          status: LlamaCppHexagonStatus.manifestMismatch,
          hasHostModule: true,
          hasFastRpc: true,
          unsupportedReason: _sanitizePathFreeNativeError(reason),
        ),
      );

  LlamaCppHexagonResolution _sessionFailedReport(
    String reason, {
    required List<String> verifiedSkeletons,
  }) => LlamaCppHexagonResolution(
    report: LlamaCppHexagonReport(
      status: LlamaCppHexagonStatus.sessionFailed,
      verifiedSkeletons: verifiedSkeletons,
      hasHostModule: true,
      hasFastRpc: true,
      unsupportedReason: reason,
    ),
  );
}

/// Runs the native Hexagon NPU probe away from the UI isolate on Android.
Future<LlamaCppHexagonReport> probeLlamaCppHexagonPlatform({
  String? hexagonAssetsDir,
  String? manifestPath,
}) async {
  LlamaCppHexagonReport run() => const LlamaCppHexagonResolver()
      .resolve(hexagonAssetsDir: hexagonAssetsDir, manifestPath: manifestPath)
      .report;
  return Platform.isAndroid ? Isolate.run(run) : run();
}

String _sanitizePathFreeNativeError(
  String? message, {
  List<String> secretPaths = const [],
}) {
  if (message == null || message.trim().isEmpty) return '';
  var sanitized = message.trim();
  for (final secret in secretPaths) {
    if (secret.isNotEmpty) {
      sanitized = sanitized.replaceAll(secret, '<path>');
    }
  }
  sanitized = sanitized.replaceAllMapped(
    RegExp(
      r'''(?:<path>)?(?:/|\\)+(?:[^/\s\\:;,\]"')]+(?:/|\\))*([^/\s\\:;,\]"')]+)''',
    ),
    (match) => match.group(1) ?? '<path>',
  );
  sanitized = sanitized.replaceAllMapped(
    RegExp(r'''(?:/|\\)[^\s:;,\]"')]+'''),
    (match) => path.posix.basename(match.group(0)!),
  );
  return sanitized;
}

typedef _PosixSetEnvNative =
    Int32 Function(Pointer<Char>, Pointer<Char>, Int32);
typedef _PosixSetEnvDart = int Function(Pointer<Char>, Pointer<Char>, int);
typedef _PosixGetEnvNative = Pointer<Char> Function(Pointer<Char>);
typedef _PosixGetEnvDart = Pointer<Char> Function(Pointer<Char>);

int _defaultSetEnv(String name, String value, int overwrite) {
  DynamicLibrary? libc;
  final namePtr = name.toNativeUtf8().cast<Char>();
  final valuePtr = value.toNativeUtf8().cast<Char>();
  try {
    final process = DynamicLibrary.process();
    final DynamicLibrary lib = process.providesSymbol('setenv')
        ? process
        : (libc = DynamicLibrary.open('libc.so'));
    final fn = lib.lookupFunction<_PosixSetEnvNative, _PosixSetEnvDart>(
      'setenv',
    );
    return fn(namePtr, valuePtr, overwrite);
  } on ArgumentError {
    return -1;
  } finally {
    libc?.close();
    malloc.free(namePtr);
    malloc.free(valuePtr);
  }
}

String? _defaultGetEnv(String name) {
  DynamicLibrary? libc;
  final namePtr = name.toNativeUtf8().cast<Char>();
  try {
    final process = DynamicLibrary.process();
    final DynamicLibrary lib = process.providesSymbol('getenv')
        ? process
        : (libc = DynamicLibrary.open('libc.so'));
    final fn = lib.lookupFunction<_PosixGetEnvNative, _PosixGetEnvDart>(
      'getenv',
    );
    final result = fn(namePtr);
    return result == nullptr ? null : result.cast<Utf8>().toDartString();
  } on ArgumentError {
    return null;
  } finally {
    libc?.close();
    malloc.free(namePtr);
  }
}

LlamaCppHexagonRuntimeProbe _defaultInspectRuntime() {
  final identity = readNativeBuildIdentity(isWindows: false);
  final admitted = admitsRuntimeBuildIdentity(identity);
  final primaryPath = identity == null
      ? null
      : dladdrNativeSymbolPath(
          Native.addressOf<NativeFunction<Pointer<Char> Function()>>(
            llama_dart_build_identity,
          ).cast<Void>(),
        );
  final barrier = NativeBarrierApi.tryResolve(isWindows: false);
  final exitTeardown = ExitTeardownApi.tryResolve(isWindows: false);
  Pointer<NativeFunction<Void Function(Pointer<Void>)>>? freePtr;
  try {
    freePtr = Native.addressOf<NativeFunction<Void Function(ggml_backend_t)>>(
      ggml_backend_free,
    ).cast<NativeFunction<Void Function(Pointer<Void>)>>();
  } on ArgumentError {
    freePtr = null;
  }
  return (
    libraryLoaded: identity != null,
    admitted: admitted,
    buildIdentity: identity,
    primaryLibraryPath: primaryPath,
    barrier: barrier,
    exitTeardown: exitTeardown,
    ggmlBackendFreeAddress: freePtr,
    close: null,
  );
}

LlamaCppHexagonHostModuleProbe _defaultLocateHostModule(
  String? primaryLibraryPath,
) {
  if (primaryLibraryPath == null ||
      !path.isAbsolute(primaryLibraryPath) ||
      primaryLibraryPath.contains('!/')) {
    return (present: null, filePath: null);
  }

  // Asset and soname lookup through dlopen can run initializers before hashing.
  final candidate = path.join(
    path.dirname(primaryLibraryPath),
    hexagonHostLibraryFileName,
  );
  final type = FileSystemEntity.typeSync(candidate, followLinks: false);
  if (type == FileSystemEntityType.file || type == FileSystemEntityType.link) {
    return (present: true, filePath: candidate);
  }
  if (type == FileSystemEntityType.notFound &&
      FileSystemEntity.typeSync(primaryLibraryPath, followLinks: false) ==
          FileSystemEntityType.file) {
    return (present: false, filePath: null);
  }
  return (present: null, filePath: null);
}

LlamaCppHexagonFastRpcProbe _defaultOpenFastRpc() {
  try {
    final lib = DynamicLibrary.open('libcdsprpc.so');
    return (opened: true, close: lib.close);
  } on ArgumentError {
    return (opened: false, close: null);
  }
}

bool _defaultLoadBackendModule(String loadTarget) {
  final ptr = loadTarget.toNativeUtf8();
  try {
    final reg = ggml_backend_load(ptr.cast());
    if (reg != nullptr) {
      try {
        ggml_backend_register(reg);
      } on ArgumentError {
        // Already auto-registered by ggml_backend_load in newer builds.
      }
      return true;
    }
  } on ArgumentError {
    // Fall through to failure.
  } finally {
    malloc.free(ptr);
  }
  return false;
}

ggml_backend_dev_t? _defaultFindHtp0Device() {
  final regName = 'HTP'.toNativeUtf8();
  try {
    final reg = ggml_backend_reg_by_name(regName.cast());
    if (reg == nullptr) return null;
    final count = ggml_backend_reg_dev_count(reg);
    for (var i = 0; i < count; i++) {
      final dev = ggml_backend_reg_dev_get(reg, i);
      if (dev == nullptr) continue;
      final namePtr = ggml_backend_dev_name(dev);
      if (namePtr != nullptr && namePtr.cast<Utf8>().toDartString() == 'HTP0') {
        return dev;
      }
    }
  } on ArgumentError {
    return null;
  } finally {
    malloc.free(regName);
  }
  return null;
}

final class _HexagonDlInfo extends Struct {
  external Pointer<Utf8> filename;
  external Pointer<Void> baseAddress;
  external Pointer<Utf8> symbolName;
  external Pointer<Void> symbolAddress;
}

typedef _DladdrNative = Int Function(Pointer<Void>, Pointer<_HexagonDlInfo>);
typedef _DladdrDart = int Function(Pointer<Void>, Pointer<_HexagonDlInfo>);

/// Returns the image path for a bound ELF symbol when the loader knows it.
String? dladdrNativeSymbolPath(Pointer<Void> address) {
  if (address == nullptr) return null;
  final info = calloc<_HexagonDlInfo>();
  DynamicLibrary? libdl;
  try {
    final process = DynamicLibrary.process();
    final resolver = Platform.isAndroid && !process.providesSymbol('dladdr')
        ? libdl = DynamicLibrary.open('libdl.so')
        : process;
    final dladdr = resolver.lookupFunction<_DladdrNative, _DladdrDart>(
      'dladdr',
    );
    return dladdr(address, info) != 0 && info.ref.filename != nullptr
        ? info.ref.filename.toDartString()
        : null;
  } on ArgumentError {
    return null;
  } finally {
    libdl?.close();
    calloc.free(info);
  }
}
