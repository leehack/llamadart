import 'dart:ffi';
import 'dart:io';
import 'dart:isolate';

import 'package:ffi/ffi.dart';
import 'package:path/path.dart' as p;

import '../../core/engine/litert_lm_npu_dispatch_report.dart';
import '../../core/engine/litert_lm_npu_placement_report.dart';
import 'litert_lm_c_api_version.dart';
import 'litert_lm_npu_placement.dart';
import 'litert_lm_runtime.dart';
import 'litert_lm_tensor_npu_guard.dart';

const _runtimeRequirement =
    'Use litert-lm-native v0.20.0-1 or newer with C API 1 and '
    'NPU placement ABI 1, or select ComputeDevice.cpu or ComputeDevice.gpu.';

/// Remediation shared by the model-free probe and the pure load check.
const liteRtLmNpuExtractionDisabledReason =
    'LiteRT-LM NPU dispatch on android_arm64 requires extracted native '
    'libraries. LiteRT cannot scan APK-backed paths. Set '
    'packaging.jniLibs.useLegacyPackaging = true in android/app/build.gradle.kts '
    'and rebuild, or select ComputeDevice.cpu or ComputeDevice.gpu.';

const _missingReason =
    'LiteRT-LM NPU dispatch on android_arm64 found no vendor dispatch library '
    '(libLiteRtDispatch_*.so) it can read in the selected native library '
    'directory. Install the Play Feature Delivery vendor split or Maven NPU '
    'runtime for this device with packaging.jniLibs.useLegacyPackaging = true, '
    'or select ComputeDevice.cpu or ComputeDevice.gpu.';

const _unresolvableReason =
    'LiteRT-LM NPU dispatch on android_arm64 could not inspect an extracted '
    'native library directory. Enable packaging.jniLibs.useLegacyPackaging = '
    'true or supply a readable dispatchLibDir with one vendor library.';

/// Facts obtained from a loaded runtime without creating an engine.
typedef LiteRtLmNpuRuntimeInspection = ({
  String? dliFname,
  String? procMaps,
  String? abiError,
  bool libraryLoaded,
  bool? hasResolvedSettingsAbi,
});

/// Inspects placement ABI support and finds the Android vendor dispatcher.
final class LiteRtLmNpuDispatchResolver {
  /// Creates a resolver, with replaceable platform, loader and directory probes.
  const LiteRtLmNpuDispatchResolver({
    bool Function()? isAndroid,
    Abi Function()? currentAbi,
    LiteRtLmNpuRuntimeInspection Function({required bool resolvePath})?
    inspectLoadedRuntime,
    bool Function(String)? directoryExists,
    List<String> Function(String)? listDirectoryFileNames,
    bool Function(String)? canReadFile,
    String? Function(String)? readAndroidProperty,
  }) : _isAndroid = isAndroid,
       _currentAbi = currentAbi,
       _inspectLoadedRuntime = inspectLoadedRuntime,
       _directoryExists = directoryExists,
       _listDirectoryFileNames = listDirectoryFileNames,
       _canReadFile = canReadFile,
       _readAndroidProperty = readAndroidProperty;

  final bool Function()? _isAndroid;
  final Abi Function()? _currentAbi;
  final LiteRtLmNpuRuntimeInspection Function({required bool resolvePath})?
  _inspectLoadedRuntime;
  final bool Function(String)? _directoryExists;
  final List<String> Function(String)? _listDirectoryFileNames;
  final bool Function(String)? _canReadFile;
  final String? Function(String)? _readAndroidProperty;

  /// Resolves [dispatchLibDir] or discovers the directory by its runtime image.
  ///
  /// [library] is borrowed from the client that will use it when supplied.
  LiteRtLmNpuDispatchReport resolve({
    String? dispatchLibDir,
    DynamicLibrary? library,
  }) {
    final abi = _currentAbi?.call() ?? Abi.current();
    if (!(_isAndroid?.call() ?? Platform.isAndroid) ||
        abi != Abi.androidArm64) {
      return LiteRtLmNpuDispatchReport(
        status: LiteRtLmNpuDispatchStatus.unsupportedPlatform,
        unsupportedReason:
            '$liteRtLmNpuDispatchPlatformRequirement '
            'Current ABI: $abi.',
      );
    }
    if (dispatchLibDir?.contains('!/') ?? false) {
      return LiteRtLmNpuDispatchReport(
        status: LiteRtLmNpuDispatchStatus.extractionDisabled,
        unsupportedReason: liteRtLmNpuExtractionDisabledReason,
      );
    }

    final resolvePath = dispatchLibDir == null;
    final inspection =
        _inspectLoadedRuntime?.call(resolvePath: resolvePath) ??
        _inspectRuntime(resolvePath: resolvePath, library: library);
    final hasResolvedSettingsAbi = inspection.hasResolvedSettingsAbi;
    if (!inspection.libraryLoaded || inspection.abiError != null) {
      final reason = inspection.abiError ?? 'could not open libLiteRtLm.so';
      return LiteRtLmNpuDispatchReport(
        status: LiteRtLmNpuDispatchStatus.runtimeUnsupported,
        hasPlacementAbi: inspection.libraryLoaded ? false : null,
        hasResolvedSettingsAbi: hasResolvedSettingsAbi,
        unsupportedReason:
            'LiteRT-LM NPU dispatch on android_arm64 $reason. '
            '$_runtimeRequirement',
      );
    }

    final (:directory, :apkBacked) = dispatchLibDir == null
        ? _classifyRuntimePath(inspection.dliFname, inspection.procMaps)
        : (directory: dispatchLibDir, apkBacked: false);
    if (apkBacked) {
      return LiteRtLmNpuDispatchReport(
        status: LiteRtLmNpuDispatchStatus.extractionDisabled,
        hasPlacementAbi: true,
        hasResolvedSettingsAbi: hasResolvedSettingsAbi,
        unsupportedReason: liteRtLmNpuExtractionDisabledReason,
      );
    }
    if (directory == null) return _unresolvable(hasResolvedSettingsAbi);
    try {
      final exists =
          _directoryExists?.call(directory) ??
          Directory(directory).existsSync();
      if (!exists) {
        return resolvePath
            ? _unresolvable(hasResolvedSettingsAbi)
            : _missing(hasResolvedSettingsAbi);
      }
      final entries = (_listDirectoryFileNames ?? _listFiles)(directory);
      final matches = entries.where(_dispatchLibraryName.hasMatch).toList()
        ..sort();
      if (matches.length > 1) {
        return LiteRtLmNpuDispatchReport(
          status: LiteRtLmNpuDispatchStatus.multipleDispatchers,
          discoveredLibraries: matches,
          hasPlacementAbi: true,
          hasResolvedSettingsAbi: hasResolvedSettingsAbi,
          unsupportedReason:
              'LiteRT-LM NPU dispatch on android_arm64 found multiple vendor '
              'dispatch libraries (${matches.join(', ')}). LiteRT loads the '
              'first match regardless of SoC (google-ai-edge/LiteRT#11250). '
              'Deliver one vendor runtime per device with Play Feature '
              'Delivery device targeting or use a single-vendor dispatchLibDir.',
        );
      }
      if (matches.isEmpty) return _missing(hasResolvedSettingsAbi);
      final basename = matches.single;
      final filePath = p.posix.join(directory, basename);
      if (!(_canReadFile ?? _canRead)(filePath)) {
        return _missing(hasResolvedSettingsAbi, matches);
      }
      if (basename == liteRtLmGoogleTensorDispatcher) {
        final reason = _tensorFirmwareRefusal(
          _readAndroidProperty ?? readLiteRtLmAndroidProperty,
        );
        if (reason != null) {
          return LiteRtLmNpuDispatchReport(
            status: LiteRtLmNpuDispatchStatus.unsupportedTensorFirmware,
            discoveredLibraries: matches,
            vendor: LiteRtLmNpuVendor.googleTensor,
            hasPlacementAbi: true,
            hasResolvedSettingsAbi: hasResolvedSettingsAbi,
            unsupportedReason: reason,
          );
        }
      }
      return LiteRtLmNpuDispatchReport(
        status: LiteRtLmNpuDispatchStatus.available,
        dispatchLibDir: directory,
        discoveredLibraries: matches,
        vendor: _dispatchVendor(basename),
        hasPlacementAbi: true,
        hasResolvedSettingsAbi: hasResolvedSettingsAbi,
      );
    } on FileSystemException {
      return resolvePath
          ? _unresolvable(hasResolvedSettingsAbi)
          : _missing(hasResolvedSettingsAbi);
    }
  }
}

/// Translates a dispatch refusal into load-report placement evidence.
LiteRtLmNpuPlacementReport liteRtLmNpuDispatchRefusalPlacement(
  LiteRtLmNpuDispatchReport report,
) => LiteRtLmNpuPlacementReport(
  compatibility: report.status == LiteRtLmNpuDispatchStatus.multipleDispatchers
      ? LiteRtLmNpuCompatibility.incompatible
      : LiteRtLmNpuCompatibility.unavailable,
);

/// Runs the Android probe away from the UI isolate.
Future<LiteRtLmNpuDispatchReport> probeLiteRtLmNpuDispatchPlatform(
  String? dispatchLibDir,
) async {
  LiteRtLmNpuDispatchReport resolve() => const LiteRtLmNpuDispatchResolver()
      .resolve(dispatchLibDir: dispatchLibDir);
  return Platform.isAndroid ? Isolate.run(resolve) : resolve();
}

String? _tensorFirmwareRefusal(String? Function(String) readProperty) {
  const requirement =
      'LiteRT-LM NPU dispatch on Android arm64 with Google Tensor requires '
      'Android 16 (API 36) or later and excludes BP2A builds.';
  final sdk = int.tryParse(readProperty('ro.build.version.sdk') ?? '');
  if (sdk != null && sdk < 36) {
    return '$requirement This device runs API $sdk.';
  }
  if (readProperty('ro.build.id')?.startsWith('BP2A') ?? false) {
    return '$requirement This device runs a BP2A build.';
  }
  return null;
}

LiteRtLmNpuDispatchReport _unresolvable(bool? hasResolvedSettingsAbi) =>
    LiteRtLmNpuDispatchReport(
      status: LiteRtLmNpuDispatchStatus.unresolvableDirectory,
      hasPlacementAbi: true,
      hasResolvedSettingsAbi: hasResolvedSettingsAbi,
      unsupportedReason: _unresolvableReason,
    );

LiteRtLmNpuDispatchReport _missing(
  bool? hasResolvedSettingsAbi, [
  List<String> matches = const [],
]) => LiteRtLmNpuDispatchReport(
  status: LiteRtLmNpuDispatchStatus.missingDispatcher,
  discoveredLibraries: matches,
  hasPlacementAbi: true,
  hasResolvedSettingsAbi: hasResolvedSettingsAbi,
  unsupportedReason: _missingReason,
);

final _dispatchLibraryName = RegExp(r'^libLiteRt.*Dispatch.*\.so$');
final _vendorSuffix = RegExp(
  r'^libLiteRtDispatch_(.+)\.so$',
  caseSensitive: false,
);

LiteRtLmNpuVendor _dispatchVendor(String basename) =>
    switch (_vendorSuffix.firstMatch(basename)?.group(1)?.toLowerCase()) {
      'googletensor' || 'googletest' => LiteRtLmNpuVendor.googleTensor,
      'qualcomm' => LiteRtLmNpuVendor.qualcomm,
      'mediatek' => LiteRtLmNpuVendor.mediaTek,
      'samsung' => LiteRtLmNpuVendor.samsung,
      _ => LiteRtLmNpuVendor.unknown,
    };

List<String> _listFiles(String directory) => [
  for (final entry in Directory(directory).listSync())
    if (entry is File) p.posix.basename(entry.path),
];

bool _canRead(String filePath) {
  try {
    File(filePath).openSync().closeSync();
    return true;
  } on FileSystemException {
    return false;
  }
}

final _mapsPath = RegExp(r'^\S+\s+\S+\s+\S+\s+\S+\s+\d+\s+(/.*)$');
final _mapsRuntime = RegExp(r'/libLiteRtLm\.so(?:\.\d+)?$');
final _mapsApk = RegExp(r'^/data/app/.+\.apk$');

({String? directory, bool apkBacked}) _classifyRuntimePath(
  String? dliFname,
  String? procMaps,
) {
  if (dliFname != null) {
    if (dliFname.contains('!/')) return (directory: null, apkBacked: true);
    if (p.posix.isAbsolute(dliFname)) {
      return (directory: p.posix.dirname(dliFname), apkBacked: false);
    }
  }
  var hasApkMapping = false;
  for (final line in procMaps?.split('\n') ?? const <String>[]) {
    final match = _mapsPath.firstMatch(line)?.group(1);
    if (match == null) continue;
    final path = match.endsWith(' (deleted)')
        ? match.substring(0, match.length - ' (deleted)'.length)
        : match;
    if (_mapsRuntime.hasMatch(path)) {
      return (directory: p.posix.dirname(path), apkBacked: false);
    }
    hasApkMapping |= _mapsApk.hasMatch(path);
  }
  // APK-backed ELF segments appear as mappings of the APK file itself.
  return (directory: null, apkBacked: hasApkMapping);
}

LiteRtLmNpuRuntimeInspection _inspectRuntime({
  required bool resolvePath,
  DynamicLibrary? library,
}) {
  final ({DynamicLibrary library, void Function() close})? probe;
  try {
    probe = library == null ? openLiteRtLmRuntimeForNpuProbe() : null;
  } on Object {
    // dlopen errors can include private paths from the app or loader.
    return (
      dliFname: null,
      procMaps: null,
      abiError: null,
      libraryLoaded: false,
      hasResolvedSettingsAbi: null,
    );
  }
  final runtime = library ?? probe!.library;
  try {
    final abiError = _checkRuntimeAbi(runtime);
    final dliFname = resolvePath ? liteRtLmLoadedLibraryPath(runtime) : null;
    final procMaps =
        resolvePath &&
            (dliFname == null ||
                (!dliFname.contains('!/') && !p.posix.isAbsolute(dliFname)))
        ? _readProcMaps()
        : null;
    return (
      dliFname: dliFname,
      procMaps: procMaps,
      abiError: abiError,
      libraryLoaded: true,
      hasResolvedSettingsAbi:
          abiError == null &&
          liteRtLmNpuResolvedSettingsAbiUnsupported(runtime) == null,
    );
  } finally {
    probe?.close();
  }
}

String? _checkRuntimeAbi(DynamicLibrary library) {
  try {
    if (readLiteRtLmCApiVersion(library) == null) {
      return 'requires a versioned runtime; the runtime uses the legacy C API';
    }
    const setter = 'litert_lm_engine_settings_set_litert_dispatch_lib_dir';
    if (!library.providesSymbol(setter)) {
      return 'requires runtime export $setter';
    }
    final reason = liteRtLmNpuPlacementAbiUnsupported(library);
    return reason == null ? null : 'is unavailable because the $reason';
  } on Object {
    return 'could not verify the runtime C API or NPU placement ABI';
  }
}

String? _readProcMaps() {
  try {
    return File('/proc/self/maps').readAsStringSync();
  } on FileSystemException {
    return null;
  }
}

final class _DlInfo extends Struct {
  external Pointer<Utf8> filename;
  external Pointer<Void> baseAddress;
  external Pointer<Utf8> symbolName;
  external Pointer<Void> symbolAddress;
}

typedef _DladdrNative = Int Function(Pointer<Void>, Pointer<_DlInfo>);
typedef _DladdrDart = int Function(Pointer<Void>, Pointer<_DlInfo>);

/// Obtains the loader's filename for a symbol of an already-open LiteRT-LM.
String? liteRtLmLoadedLibraryPath(DynamicLibrary library) {
  final info = calloc<_DlInfo>();
  DynamicLibrary? libdl;
  try {
    final address = library.lookup<Void>('litert_lm_engine_create');
    const symbol = 'dladdr';
    final process = DynamicLibrary.process();
    // Android's linker namespace may expose libdl only by soname.
    final resolver = Platform.isAndroid && !process.providesSymbol(symbol)
        ? libdl = DynamicLibrary.open('libdl.so')
        : process;
    final dladdr = resolver.lookupFunction<_DladdrNative, _DladdrDart>(symbol);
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
