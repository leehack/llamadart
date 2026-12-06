import 'dart:ffi';
import 'dart:io';
import 'dart:isolate';

import 'package:path/path.dart' as path;

import '../../core/engine/llama_cpp_openvino_report.dart';
import '../../core/exceptions.dart';
import '../../hook/openvino_sidecar_manifest.dart';
import 'bindings.dart';
import 'build_identity.dart';
import 'exit_teardown_api.dart';
import 'llama_cpp_hexagon_resolver.dart';
import 'native_barrier_api.dart';
import 'openvino_api.dart';
import 'runtime_admission.dart';

/// Admission facts for the exact native core bound by Dart.
typedef OpenVinoRuntime = ({
  bool admitted,
  bool hasExitTeardown,
  bool hasBarrier,
  OpenVinoApi? api,
  String? moduleDirectory,
});

/// The diagnostic outcome and any borrowed device selected by the owner.
typedef OpenVinoResolution = ({
  LlamaCppOpenVinoReport report,
  ggml_backend_dev_t device,
});

/// The display name used for explicit OpenVINO NPU loads.
const openVinoNpuBackendName = 'OpenVINO (NPU)';

/// The refusal used when the native core cannot safely host OpenVINO.
const openVinoRuntimeUnsupported = LlamaCppOpenVinoReport(
  status: LlamaCppOpenVinoStatus.runtimeUnsupported,
  unsupportedReason:
      'llama.cpp OpenVINO NPU needs an admitted llamadart-native v1.1.0-5 '
      'or later with OpenVINO ABI 1, exit teardown and exception barriers. '
      'Use the package-pinned native runtime and matching sidecar.',
);

/// Preserves the owner diagnostics in an explicit-load refusal.
LlamaOpenVinoUnsupportedException openVinoRefusal(
  LlamaCppOpenVinoReport report,
) => LlamaOpenVinoUnsupportedException(
  report.unsupportedReason ?? 'llama.cpp OpenVINO NPU is unavailable.',
  status: report.status,
  detail: report.detail,
  openvinoVersion: report.openvinoVersion,
  npuDriverVersion: report.npuDriverVersion,
);

/// Checks or opens the private device through the same runtime as the service.
final class LlamaCppOpenVinoResolver {
  /// Creates a resolver. A substituted runtime or CPU device is for tests.
  const LlamaCppOpenVinoResolver({
    String? operatingSystem,
    Abi? abi,
    OpenVinoRuntime Function()? inspectRuntime,
    llama_dart_openvino_device device =
        llama_dart_openvino_device.LLAMA_DART_OPENVINO_DEVICE_NPU,
  }) : _operatingSystem = operatingSystem,
       _abi = abi,
       _inspectRuntime = inspectRuntime,
       _device = device;

  final String? _operatingSystem;
  final Abi? _abi;
  final OpenVinoRuntime Function()? _inspectRuntime;

  // The CPU overlay is exercised only through internal test code.
  final llama_dart_openvino_device _device;

  /// Verifies the sidecar and enumerates the device without opening it.
  LlamaCppOpenVinoReport probe({String? sidecarDir, String? cacheDir}) =>
      _resolve(
        sidecarDir: sidecarDir,
        cacheDir: cacheDir,
        opening: false,
      ).report;

  /// Opens the private device for an explicit model load.
  OpenVinoResolution open({String? cacheDir}) =>
      _resolve(cacheDir: cacheDir, opening: true);

  OpenVinoResolution _resolve({
    String? sidecarDir,
    String? cacheDir,
    required bool opening,
  }) {
    OpenVinoResolution failure(LlamaCppOpenVinoStatus status, String reason) =>
        (
          report: LlamaCppOpenVinoReport(
            status: status,
            unsupportedReason: reason,
          ),
          device: nullptr,
        );

    final os = _operatingSystem ?? Platform.operatingSystem;
    final abi = _abi ?? Abi.current();
    if (os != 'linux' || abi != Abi.linuxX64) {
      return failure(
        LlamaCppOpenVinoStatus.unsupportedPlatform,
        os == 'windows'
            ? llamaCppOpenVinoWindowsDeferredReason
            : '$llamaCppOpenVinoPlatformRequirement Current platform: $os ($abi).',
      );
    }
    try {
      if (cacheDir != null && !_existingDirectory(cacheDir)) {
        return failure(
          LlamaCppOpenVinoStatus.probeFailed,
          'The OpenVINO cache directory must be an existing absolute directory.',
        );
      }

      final runtime = (_inspectRuntime ?? _inspectBoundRuntime)();
      final api = runtime.api;
      if (!runtime.admitted ||
          !runtime.hasExitTeardown ||
          !runtime.hasBarrier ||
          api == null) {
        return (report: openVinoRuntimeUnsupported, device: nullptr);
      }

      final directory = sidecarDir ?? runtime.moduleDirectory;
      if (directory == null ||
          !_existingDirectory(directory) ||
          FileSystemEntity.typeSync(
                path.join(directory, openVinoModuleFileName),
                followLinks: false,
              ) !=
              FileSystemEntityType.file) {
        return failure(LlamaCppOpenVinoStatus.sidecarMissing, _installSidecar);
      }

      final result = api.check(
        sidecarDir: directory,
        cacheDir: cacheDir,
        device: _device,
        opening: opening,
      );
      final status = _status(result.statusCode);
      if (opening &&
          status == LlamaCppOpenVinoStatus.available &&
          result.device == nullptr) {
        return failure(
          LlamaCppOpenVinoStatus.probeFailed,
          'The OpenVINO runtime returned no device handle.',
        );
      }
      final detail = openVinoSafeDetail(status, result.detail);
      return (
        report: LlamaCppOpenVinoReport(
          status: status,
          openvinoVersion: _safeText(result.openvinoVersion, _version),
          deviceDescription: _safeText(
            result.deviceDescription,
            _deviceDescription,
          ),
          npuDriverVersion: result.npuDriverVersion,
          detail: detail,
          unsupportedReason: _reason(status, detail),
        ),
        device: result.device,
      );
    } on Object {
      return failure(
        LlamaCppOpenVinoStatus.probeFailed,
        'The OpenVINO probe could not complete. Check the native bundle and '
        'Intel driver installation.',
      );
    }
  }

  static bool _existingDirectory(String directory) =>
      !directory.contains('\\x00') &&
      path.isAbsolute(directory) &&
      Directory(directory).existsSync();

  /// Inspects the production core so an overlay test can substitute its directory.
  static OpenVinoRuntime inspectBoundRuntime() => _inspectBoundRuntime();
}

/// Runs the native prerequisites check away from the caller isolate.
Future<LlamaCppOpenVinoReport> probeLlamaCppOpenVinoPlatform({
  String? sidecarDir,
  String? cacheDir,
}) => Isolate.run(
  () => const LlamaCppOpenVinoResolver().probe(
    sidecarDir: sidecarDir,
    cacheDir: cacheDir,
  ),
);

OpenVinoRuntime _inspectBoundRuntime() {
  final admitted = admitsRuntimeBuildIdentity(
    readNativeBuildIdentity(isWindows: false),
  );
  // Use the binding's image rather than opening a second core from a search
  // path. The native owner checks the sidecar against this exact core.
  return (
    admitted: admitted,
    hasExitTeardown:
        admitted && ExitTeardownApi.tryResolve(isWindows: false) != null,
    hasBarrier:
        admitted && NativeBarrierApi.tryResolve(isWindows: false) != null,
    api: admitted ? OpenVinoApi.tryResolve() : null,
    moduleDirectory: admitted ? _boundModuleDirectory() : null,
  );
}

String? _boundModuleDirectory() {
  try {
    final file = dladdrNativeSymbolPath(
      Native.addressOf<NativeFunction<Pointer<Char> Function()>>(
        llama_dart_build_identity,
      ).cast<Void>(),
    );
    return file == null || !path.isAbsolute(file) ? null : path.dirname(file);
  } on ArgumentError {
    return null;
  }
}

LlamaCppOpenVinoStatus _status(int code) => switch (code) {
  0 => LlamaCppOpenVinoStatus.available,
  2 => LlamaCppOpenVinoStatus.unsupportedPlatform,
  3 => LlamaCppOpenVinoStatus.sidecarMissing,
  4 => LlamaCppOpenVinoStatus.sidecarLoadFailed,
  5 => LlamaCppOpenVinoStatus.versionMismatch,
  6 => LlamaCppOpenVinoStatus.invalidSetting,
  7 => LlamaCppOpenVinoStatus.unsupportedDevice,
  8 => LlamaCppOpenVinoStatus.noDevice,
  9 => LlamaCppOpenVinoStatus.missingDriver,
  10 => LlamaCppOpenVinoStatus.deviceAccessDenied,
  11 => LlamaCppOpenVinoStatus.driverVersionMismatch,
  12 => LlamaCppOpenVinoStatus.deviceConflict,
  14 => LlamaCppOpenVinoStatus.unsafeProcessPolicy,
  15 => LlamaCppOpenVinoStatus.probeCrashed,
  16 => LlamaCppOpenVinoStatus.foreignRuntime,
  _ => LlamaCppOpenVinoStatus.probeFailed,
};

const _installSidecar =
    'The llama.cpp OpenVINO sidecar is missing. Set linux-x64: [cpu, openvino] '
    'in hooks.user_defines.llamadart.llamadart_native_backends and rebuild.';

String? _reason(LlamaCppOpenVinoStatus status, String? detail) {
  final message = switch (status) {
    LlamaCppOpenVinoStatus.available => null,
    LlamaCppOpenVinoStatus.unsupportedPlatform =>
      llamaCppOpenVinoPlatformRequirement,
    LlamaCppOpenVinoStatus.runtimeUnsupported =>
      openVinoRuntimeUnsupported.unsupportedReason,
    LlamaCppOpenVinoStatus.sidecarMissing => _installSidecar,
    LlamaCppOpenVinoStatus.sidecarLoadFailed =>
      'The OpenVINO sidecar could not load. Rebuild the flat sidecar beside '
          'the core with its original RPATH and glibc 2.38 or later.',
    LlamaCppOpenVinoStatus.versionMismatch =>
      'The runtime and OpenVINO sidecar are incompatible. Install both from '
          'the same llamadart-native release (v1.1.0-5 or later).',
    LlamaCppOpenVinoStatus.invalidSetting =>
      'An OpenVINO environment setting violates the runtime policy. Use '
          'only documented GGML_OPENVINO_* variables and values. If set, '
          'GGML_OPENVINO_CACHE_DIR must match ModelParams.openVinoCacheDir '
          'or the probe cacheDir exactly.',
    LlamaCppOpenVinoStatus.unsupportedDevice =>
      'The OpenVINO sidecar refused the device. Use an Intel NPU.',
    LlamaCppOpenVinoStatus.noDevice =>
      'OpenVINO did not find the requested device. Verify the Intel NPU is '
          'enabled and visible to Linux.',
    LlamaCppOpenVinoStatus.missingDriver =>
      'The Intel NPU driver is incomplete. Check ivpu, libze_loader.so.1, '
          'the Intel user-mode driver and firmware.',
    LlamaCppOpenVinoStatus.deviceAccessDenied =>
      'OpenVINO needs read and write access to the NPU in /dev/accel. '
          'Check the device permissions and group membership.',
    LlamaCppOpenVinoStatus.driverVersionMismatch =>
      'The Intel NPU driver is incompatible. Check the driver and firmware versions.',
    LlamaCppOpenVinoStatus.deviceConflict =>
      'This process already selected a different OpenVINO device. '
          'Start a fresh process to switch devices.',
    LlamaCppOpenVinoStatus.probeFailed =>
      'The OpenVINO probe could not complete. Check the native bundle and '
          'Intel driver installation.',
    LlamaCppOpenVinoStatus.unsafeProcessPolicy =>
      'The host process does not satisfy the OpenVINO loader policy.',
    LlamaCppOpenVinoStatus.probeCrashed =>
      'The native OpenVINO probe reported a crash. Check the native bundle '
          'and Intel driver installation.',
    LlamaCppOpenVinoStatus.foreignRuntime =>
      'OpenVINO found a conflicting runtime or plugin layout. Start a fresh '
          'process with the verified sidecar and keep other consumers from '
          'loading different OpenVINO, oneTBB, OpenCL or ggml libraries.',
  };
  return message == null || detail == null ? message : '$message ($detail)';
}

final _setting = RegExp(r'^GGML_OPENVINO_[A-Z][A-Z0-9_]{0,63}$');
final _version = RegExp(
  r'^[0-9][0-9A-Za-z.+_-]{0,47}(?:-releases/[0-9]{4}/[0-9]{1,2})?$',
);
final _deviceDescription = RegExp(
  r'^[A-Za-z0-9][A-Za-z0-9 .()+_-]{0,127}(?: @ [0-9.]+[GM]Hz)?$',
);

String? _safeText(String value, RegExp pattern) =>
    pattern.stringMatch(value) == value ? value : null;

/// Returns only diagnostic details safe to forward from the native loader.
String? openVinoSafeDetail(LlamaCppOpenVinoStatus status, String detail) {
  if (status == LlamaCppOpenVinoStatus.invalidSetting) {
    return _safeText(detail, _setting);
  }
  if (openVinoRequiredFileNames.contains(detail)) return detail;
  // The loader and plugin can include filesystem names and arbitrary
  // diagnostics. Forward only known owner literals and stable object names.
  return switch (detail) {
    _ when detail.startsWith('plugin directory: ') =>
      'unexpected OpenVINO plugin directory',
    _ when detail.startsWith('plugin file: ') =>
      'symlinked OpenVINO plugin file',
    _ when detail.startsWith('foreign runtime object: ') =>
      'foreign OpenVINO library',
    'plugin list: plugins.xml' ||
    'module origin' ||
    'ggml-base instance' ||
    'runtime origin: libopenvino.so.2650' ||
    'runtime origin: libtbb.so.12' ||
    'runtime origin: libOpenCL.so.1' ||
    'runtime binding: libopenvino.so.2650' ||
    'global runtime symbol: get_openvino_version' ||
    'global runtime symbol: TBB_runtime_version' ||
    'global runtime symbol: TBB_runtime_interface_version' ||
    'build identity: owner' ||
    'build identity: llama.cpp' ||
    'build identity: ggml' ||
    'build identity: patches' ||
    'build identity: target' ||
    'shim ABI' ||
    'ggml layout' ||
    'ggml backend API' ||
    'OpenVINO runtime' ||
    'Intel ivpu kernel driver' ||
    'Intel NPU user-mode driver or firmware' ||
    'libze_loader.so.1' ||
    '/dev/accel access' => detail,
    _ => null,
  };
}
