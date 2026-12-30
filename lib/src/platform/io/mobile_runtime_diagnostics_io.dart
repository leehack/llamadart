import 'dart:ffi';
import 'dart:io';
import 'dart:isolate';

import 'package:code_assets/code_assets.dart';
import 'package:ffi/ffi.dart';
import 'package:path/path.dart' as p;

import '../../backends/litert_lm/litert_lm_c_api_version.dart';
import '../../backends/llama_cpp/native_library_candidates.dart';
import '../../backends/stable_diffusion/stable_diffusion_runtime_status.dart';
import '../../core/diagnostics/runtime_setup_report.dart';
import '../../core/exceptions.dart';
import '../../hook/native_bundle_config.dart';
import '../../hook/native_release_pins.dart';
import 'android_setup_library_inventory.dart';
import 'ios_simulator.dart';
import 'mobile_runtime_devices.dart';
import 'native_diagnostics_loader_errors.dart';

/// Native operations admitted during the mobile setup report.
abstract interface class MobileSetupLibrary {
  /// Checks an export without invoking it.
  bool hasSymbol(String symbol);

  /// Reads a fixed ABI marker or the Android CPU feature score.
  int readMarker(String symbol);

  /// Reads a bounded ASCII build identity.
  String? readIdentity(String symbol);

  /// Reads the versioned LiteRT-LM C API marker.
  ({int major, int minor, int patch})? liteRtVersion();

  /// Finds the image that supplied an export, when known.
  String? pathOf(String symbol);

  /// Lists Vulkan facts using the admitted Android llama.cpp wrapper.
  MobileSetupDeviceProbe probeVulkan({
    required bool? vulkanBundled,
    required bool? openClBundled,
  });

  /// Lists Metal facts using the admitted physical-iOS llama.cpp wrapper.
  MobileSetupDeviceProbe probeLlamaMetal();

  /// Lists Metal facts using the admitted physical-iOS image wrapper.
  MobileSetupDeviceProbe probeImageMetal();

  /// Releases a reference owned by the probe.
  void close();
}

/// The app-local native loader and filesystem observations used by the report.
typedef MobileSetupHost = ({
  String os,
  String osVersion,
  Abi abi,
  String dartVersion,
  bool isIosSimulator,
  String frameworksDirectory,
  Map<String, String> environment,
  String? Function(String name) androidProperty,
  String? Function() cpuInfo,
  String? Function() procMaps,
  List<String>? Function(String directory) listFiles,
  bool Function(String path) fileExists,
  MobileSetupLibrary Function(String path) openAndroid,
  String? Function(String name) androidColdPath,
  String? Function(String name) androidPackaging,
  bool androidInventoryComplete,
  MobileSetupLibrary Function() processLibrary,
  MobileSetupLibrary? Function(String path) loadedLibrary,
});

/// Collects mobile observations away from the app's UI isolate.
Future<LlamaRuntimeSetupReport> collectMobileRuntimeSetupReport({
  bool probeDevices = false,
}) => Isolate.run(() {
  final os = Platform.operatingSystem;
  return buildMobileSetupReport(
    createMobileSetupHost(
      os: os,
      abi: Abi.current(),
      maps: Platform.isAndroid ? _readText('/proc/self/maps') : null,
      processName: Platform.isAndroid ? _readText('/proc/self/cmdline') : null,
    ),
    packageVersion: 'unknown',
    probeDevices: probeDevices,
  );
});

/// Wires the actual process loader and app inventory to the report.
MobileSetupHost createMobileSetupHost({
  required String os,
  required Abi abi,
  String? maps,
  String? processName,
}) {
  final process = DynamicLibrary.process();
  final inventory = AndroidSetupLibraryInventory(
    maps,
    abi,
    processName: processName,
  );
  return (
    os: os,
    osVersion: Platform.operatingSystemVersion,
    abi: abi,
    dartVersion: Platform.version.split(' ').first,
    isIosSimulator: isIosSimulatorProcess(),
    frameworksDirectory: p.posix.join(
      p.posix.dirname(Platform.resolvedExecutable),
      'Frameworks',
    ),
    environment: Platform.environment,
    androidProperty: (name) => _androidProperty(process, name),
    cpuInfo: () => _readText('/proc/cpuinfo'),
    procMaps: () => maps,
    listFiles: _listFiles,
    fileExists: (file) => File(file).existsSync(),
    openAndroid: (file) => _openAndroidLibrary(process, file),
    androidColdPath: inventory.coldPath,
    androidPackaging: inventory.packaging,
    androidInventoryComplete: inventory.isComplete,
    processLibrary: () => _FfiLibrary(_lookup(process), process, null),
    loadedLibrary: (file) =>
        _loadedLibrary(process, file, android: os == 'android'),
  );
}

const _runtimes =
    <
      ({
        String name,
        String tag,
        String android,
        List<String> apple,
        List<String> symbols,
      })
    >[
      (
        name: 'llama_cpp',
        tag: llamaCppTag,
        android: 'libllamadart.so',
        apple: LlamaCppLibraryCandidates.appleWrapperFrameworkNames,
        symbols: [
          'llama_dart_build_identity',
          'llama_dart_tts_api_version',
          'llama_model_load_from_file',
          'llama_decode',
          'llama_dart_model_load_from_file',
          'llama_dart_init_from_model',
          'llama_dart_exit_free',
        ],
      ),
      (
        name: 'litert_lm',
        tag: liteRtLmReleaseTag,
        android: 'libLiteRtLm.so',
        apple: ['LiteRtLm', 'litert_lm'],
        symbols: [
          'litert_lm_get_api_version',
          'litert_lm_engine_create',
          'litert_lm_engine_delete',
          'stream_proxy_create',
          'stream_proxy_delete',
          'stream_proxy_callback_abi_version',
          'stream_proxy_finish_reason_abi_version',
        ],
      ),
      (
        name: 'stable_diffusion',
        tag: stableDiffusionReleaseTag,
        android: 'libstable-diffusion.so',
        apple: ['stable_diffusion', 'stable-diffusion'],
        symbols: [
          'sd_commit',
          'sd_version',
          'sd_dart_ctx_create_v2',
          'sd_dart_generate_image_v2',
          'sd_dart_cancel_generation',
          'sd_dart_exit_free',
        ],
      ),
    ];

typedef _Runtime = ({
  String name,
  String tag,
  String android,
  List<String> apple,
  List<String> symbols,
});

/// Observes core setup and, when requested, admitted mobile GPU routes.
LlamaRuntimeSetupReport buildMobileSetupReport(
  MobileSetupHost host, {
  required String packageVersion,
  bool probeDevices = false,
}) {
  final android = host.os == 'android';
  final simulator = host.abi == Abi.iosX64 || host.isIosSimulator;
  final arch = switch (host.abi) {
    Abi.androidArm64 || Abi.iosArm64 => Architecture.arm64,
    Abi.androidX64 || Abi.iosX64 => Architecture.x64,
    Abi.androidArm => Architecture.arm,
    Abi.androidIA32 => Architecture.ia32,
    _ => null,
  };
  final spec = arch == null
      ? null
      : resolveNativeBundleSpec(
          os: android ? OS.android : OS.iOS,
          arch: arch,
          isIosSimulator: simulator,
        );
  final sdBundle = spec == null
      ? null
      : stableDiffusionBundleForNativeBundle(
          spec: spec,
          rawBackendConfig: null,
        );
  final published = [
    spec != null,
    liteRtLmBundleSpecs.any((item) => item.bundle == spec?.bundle),
    stableDiffusionBundleSpecs.any((item) => item.bundle == sdBundle),
  ];
  final rawApi = android
      ? int.tryParse(host.androidProperty('ro.build.version.sdk') ?? '')
      : null;
  final api = rawApi != null && rawApi >= 21 && rawApi <= 99 ? rawApi : null;
  return buildRuntimeSetupReport(
    os: host.os,
    osVersion: host.osVersion,
    architecture: arch?.name ?? 'unknown',
    dartVersion: host.dartVersion,
    packageVersion: packageVersion,
    environment: host.environment,
    isSimulator: android ? null : simulator,
    androidApiLevel: api,
    probeDevices: probeDevices,
    policies: [
      for (final (i, runtime) in _runtimes.indexed)
        (
          name: runtime.name,
          tag: runtime.tag,
          publication: published[i] ? 'published' : 'unavailable',
        ),
    ],
    mobileChecks: [
      for (final (i, runtime) in _runtimes.indexed)
        if (published[i])
          _probe(
            runtime,
            host,
            simulator: simulator,
            androidApi: api,
            probeDevices: probeDevices,
          )
        else
          _observation('UNPUBLISHED_ABI', gpu: 'unavailable'),
    ],
  );
}

MobileRuntimeObservation _observation(
  String code, {
  String packaging = 'unknown',
  String? backend,
  String gpu = 'unknown',
  String? variant,
  String? version,
  String? dependency,
  List<String> bundled = const [],
  List<String> limitations = const [],
  MobileSetupDeviceProbe? deviceProbe,
}) => (
  code: code,
  packaging: packaging,
  defaultBackend: backend,
  bundledBackends: List.unmodifiable(bundled),
  gpuUsability: deviceProbe?.gpu ?? gpu,
  cpuVariant: variant,
  cApiVersion: version,
  dependency: dependency,
  limitations: List.unmodifiable([
    ...limitations,
    ...?deviceProbe?.limitations,
  ]),
  devices: List.unmodifiable(deviceProbe?.devices ?? const []),
  canTryAdrenoOpenCl: deviceProbe?.canTryAdrenoOpenCl ?? false,
);

MobileRuntimeObservation _probe(
  _Runtime runtime,
  MobileSetupHost host, {
  required bool simulator,
  required int? androidApi,
  required bool probeDevices,
}) {
  final android = host.os == 'android';
  MobileSetupLibrary? library;
  var ownsReference = true;
  var packaging = 'unknown';
  String? directory;
  var artifact = runtime.android;
  try {
    if (android) {
      final installed = host.androidPackaging(artifact);
      packaging = installed ?? packaging;
      library = host.loadedLibrary(artifact);
      if (library == null &&
          installed == null &&
          host.androidInventoryComplete) {
        return _observation('NOT_INSTALLED', packaging: 'not_installed');
      }
      if (host.abi == Abi.androidArm64 && runtime.name == 'stable_diffusion') {
        if (library == null && installed == null) {
          return _observation('NOT_CHECKED');
        }
        if (!cpuInfoReportsRequiredArmFeatures(host.cpuInfo() ?? '')) {
          return _observation(
            'CPU_ISA_UNSUPPORTED',
            packaging: packaging,
            gpu: 'unavailable',
          );
        }
      }
      if (library == null) {
        final coldPath = runtime.name == 'litert_lm'
            ? null
            : host.androidColdPath(artifact);
        if (coldPath == null) {
          return _observation('NOT_CHECKED', packaging: packaging);
        }
        artifact = coldPath;
        library = host.openAndroid(artifact);
      }
      final fromSymbol = library.pathOf(runtime.symbols.first);
      final loadedPath =
          fromSymbol ?? _mappedRuntimePath(host.procMaps(), runtime.android);
      if (loadedPath?.contains('!/') ?? false) {
        packaging = 'apk_backed';
      } else if (loadedPath != null &&
          p.posix.isAbsolute(loadedPath) &&
          p.posix.basename(loadedPath) == runtime.android) {
        packaging = 'extracted_jnilibs';
        directory = p.posix.dirname(loadedPath);
      }
    } else {
      final process = host.processLibrary();
      if (process.hasSymbol(runtime.symbols.first)) {
        library = process;
        ownsReference = false;
        packaging = 'in_process';
      } else {
        var present = false;
        for (final name in runtime.apple) {
          artifact = p.posix.join(
            host.frameworksDirectory,
            '$name.framework',
            name,
          );
          library = host.loadedLibrary(artifact);
          if (library != null) break;
          present |= host.fileExists(artifact);
        }
        if (library == null) {
          return present
              ? _observation('NOT_CHECKED', packaging: 'embedded_framework')
              : _observation('NOT_INSTALLED', packaging: 'not_installed');
        }
        packaging = 'embedded_framework';
      }
    }
    if (!runtime.symbols.every(library.hasSymbol)) {
      return _observation('SYMBOL_MISSING', packaging: packaging);
    }
    final files = directory == null ? null : host.listFiles(directory);
    switch (runtime.name) {
      case 'llama_cpp':
        if (!admitsRuntimeBuildIdentity(
          library.readIdentity('llama_dart_build_identity'),
        )) {
          return _observation('IDENTITY_NOT_ADMITTED', packaging: packaging);
        }
        if (library.readMarker('llama_dart_tts_api_version') != 1) {
          return _observation('ABI_UNKNOWN', packaging: packaging);
        }
        final cpuCandidates = android
            ? LlamaCppLibraryCandidates(
                os: host.os,
                abi: host.abi,
                moduleDirectory: null,
                listFiles: (_) => const [],
                fileExists: (_) => false,
              ).backend('cpu')
            : const <String>[];
        bool? moduleBundled(Iterable<String> names) =>
            names.any(
              (name) =>
                  (files?.contains(name) ?? false) ||
                  host.androidPackaging(name) != null,
            )
            ? true
            : host.androidInventoryComplete
            ? false
            : null;
        final modules = android
            ? {
                'cpu': moduleBundled(cpuCandidates),
                for (final backend in const ['vulkan', 'opencl', 'hexagon'])
                  backend: moduleBundled(['libggml-$backend.so']),
              }
            : const <String, bool?>{};
        final String? variant;
        if (!android || modules['cpu'] == false) {
          variant = null;
        } else if (directory != null && files != null) {
          variant =
              _cpuVariant(
                host,
                directory,
                cpuCandidates.where(files.contains),
              ) ??
              'unknown';
        } else {
          variant = 'unknown';
        }
        return _observation(
          'SURFACE_OBSERVED',
          packaging: packaging,
          backend: android || simulator ? 'cpu' : 'metal',
          gpu: !android && simulator ? 'unavailable' : 'unknown',
          variant: variant,
          bundled: [
            for (final module in modules.entries)
              if (module.value == true) module.key,
          ],
          deviceProbe: probeDevices && android
              ? library.probeVulkan(
                  vulkanBundled: modules['vulkan'],
                  openClBundled: modules['opencl'],
                )
              : probeDevices && !simulator
              ? library.probeLlamaMetal()
              : null,
          limitations: [
            if (android)
              'ANDROID_DEFAULT_CPU'
            else if (simulator)
              'IOS_SIMULATOR_METAL_DISABLED',
            if (packaging == 'apk_backed') 'ANDROID_JNILIBS_NOT_EXTRACTED',
            if (modules['opencl'] == true) 'ANDROID_OPENCL_NAMESPACE_UNKNOWN',
            if (modules['hexagon'] == true) 'ANDROID_FASTRPC_NAMESPACE_UNKNOWN',
          ],
        );
      case 'litert_lm':
        final version = library.liteRtVersion();
        if (version == null ||
            library.readMarker('stream_proxy_callback_abi_version') != 2 ||
            library.readMarker('stream_proxy_finish_reason_abi_version') != 1) {
          return _observation('ABI_UNKNOWN', packaging: packaging);
        }
        return _observation(
          'SURFACE_OBSERVED',
          packaging: packaging,
          backend: 'gpu',
          version: '${version.major}.${version.minor}.${version.patch}',
          limitations: [
            if (probeDevices) 'DEVICE_PROBE_UNSUPPORTED',
            if (android && (androidApi == null || androidApi >= 31))
              'ANDROID_OPENCL_NAMESPACE_UNKNOWN',
            if (host.abi == Abi.androidArm64)
              _npuCheck(host, library, packaging, files, androidApi),
          ],
        );
      default:
        final commit = library.readIdentity('sd_commit');
        if (commit == null ||
            commit.length < 7 ||
            !stableDiffusionRuntimeCommit.startsWith(commit)) {
          return _observation('IDENTITY_NOT_ADMITTED', packaging: packaging);
        }
        return _observation(
          'SURFACE_OBSERVED',
          packaging: packaging,
          backend: android ? 'cpu' : 'metal',
          gpu: android ? 'unavailable' : 'unknown',
          deviceProbe: probeDevices && !android && !simulator
              ? library.probeImageMetal()
              : null,
          limitations: [
            if (android) 'BACKEND_NOT_BUNDLED',
            if (probeDevices && !android && simulator)
              'IOS_SIMULATOR_DEVICE_PROBE_SKIPPED',
          ],
        );
    }
  } on LlamaUnsupportedException {
    return _observation('ABI_UNKNOWN', packaging: packaging);
  } on ArgumentError catch (error) {
    if (library != null) {
      return _observation('SYMBOL_MISSING', packaging: packaging);
    }
    final failure = classifyNativeLoaderFailure(
      error,
      os: host.os,
      artifact: artifact,
    );
    return _observation(
      failure.code == 'NOT_INSTALLED' ? 'LOADER_FAILED' : failure.code,
      packaging: packaging,
      dependency: failure.dependency,
    );
  } finally {
    if (ownsReference) library?.close();
  }
}

String? _cpuVariant(
  MobileSetupHost host,
  String directory,
  Iterable<String> names,
) {
  for (final name in names) {
    MobileSetupLibrary? library;
    try {
      final candidate = p.posix.join(directory, name);
      library = host.loadedLibrary(candidate);
      if (library == null) {
        final safePath = host.androidColdPath(name);
        if (safePath != candidate) continue;
        library = host.openAndroid(candidate);
      }
      if (library.hasSymbol('ggml_backend_score') &&
          library.readMarker('ggml_backend_score') > 0) {
        return name == 'libggml-cpu.so'
            ? 'baseline'
            : name.substring(12, name.length - 3);
      }
    } on ArgumentError {
      // A sidecar failure leaves its compatibility unverified.
    } finally {
      library?.close();
    }
  }
  return null;
}

String _npuCheck(
  MobileSetupHost host,
  MobileSetupLibrary library,
  String packaging,
  List<String>? files,
  int? api,
) {
  const marker = 'litert_lm_native_npu_abi_version';
  if (!library.hasSymbol(marker) ||
      library.readMarker(marker) != 1 ||
      !library.hasSymbol(
        'litert_lm_engine_settings_set_litert_dispatch_lib_dir',
      )) {
    return 'NPU_DISPATCH_ABI_UNSUPPORTED';
  }
  if (packaging == 'apk_backed') return 'NPU_EXTRACTION_DISABLED';
  if (files == null) return 'NPU_DISPATCH_UNVERIFIED';
  final matches = files
      .where(
        RegExp(r'^libLiteRt\w*Dispatch\w*\.so$', caseSensitive: false).hasMatch,
      )
      .toList();
  if (matches.isEmpty) return 'NPU_DISPATCH_MISSING';
  if (matches.length > 1) return 'NPU_MULTIPLE_DISPATCHERS';
  if (matches.single == 'libLiteRtDispatch_GoogleTensor.so' &&
      ((api != null && api < 36) ||
          (host.androidProperty('ro.build.id')?.startsWith('BP2A') ?? false))) {
    return 'NPU_TENSOR_FIRMWARE_UNSUPPORTED';
  }
  return 'NPU_DISPATCH_UNVERIFIED';
}

String? _mappedRuntimePath(String? maps, String name) {
  final mapPath = RegExp(r'^\S+\s+\S+\s+\S+\s+\S+\s+\d+\s+(/.*)$');
  for (final line in maps?.split('\n') ?? const <String>[]) {
    final file = mapPath.firstMatch(line)?[1];
    if (file != null && p.posix.basename(file) == name) return file;
  }
  return null;
}

String? _readText(String file) {
  try {
    return File(file).readAsStringSync();
  } on FileSystemException {
    return null;
  }
}

List<String>? _listFiles(String directory) {
  try {
    return Directory(directory)
        .listSync(followLinks: false)
        .whereType<File>()
        .map((entry) => p.posix.basename(entry.path))
        .toList();
  } on FileSystemException {
    return null;
  }
}

String? _androidProperty(DynamicLibrary process, String name) => using((arena) {
  const symbol = '__system_property_get';
  if (!process.providesSymbol(symbol)) return null;
  final get = process
      .lookupFunction<
        Int Function(Pointer<Utf8>, Pointer<Utf8>),
        int Function(Pointer<Utf8>, Pointer<Utf8>)
      >(symbol);
  final value = arena<Uint8>(92).cast<Utf8>();
  final length = get(name.toNativeUtf8(allocator: arena), value);
  return length > 0 && length < 92 ? value.toDartString(length: length) : null;
});

Pointer<Void> Function(String) _lookup(DynamicLibrary library) =>
    (symbol) =>
        library.providesSymbol(symbol) ? library.lookup<Void>(symbol) : nullptr;

MobileSetupLibrary _openAndroidLibrary(DynamicLibrary process, String file) {
  final library = DynamicLibrary.open(file);
  return _FfiLibrary(_lookup(library), process, library.close);
}

/// Acquires an owned reference with RTLD_NOLOAD. A missing image returns null.
MobileSetupLibrary? openResidentMobileImage(
  String file, {
  required bool android,
  required Pointer<Void> Function(String, int) open,
  required Pointer<Void> Function(Pointer<Void>, String) lookup,
  required void Function(Pointer<Void>) close,
  required DynamicLibrary process,
}) {
  // Bionic and Darwin assign different bits to RTLD_NOLOAD.
  final handle = open(file, android ? 0x1 | 0x4 : 0x1 | 0x10);
  if (handle == nullptr) return null;
  return _FfiLibrary(
    (symbol) => lookup(handle, symbol),
    process,
    () => close(handle),
  );
}

MobileSetupLibrary? _loadedLibrary(
  DynamicLibrary process,
  String file, {
  required bool android,
}) => using((arena) {
  final open = process
      .lookupFunction<
        Pointer<Void> Function(Pointer<Utf8>, Int),
        Pointer<Void> Function(Pointer<Utf8>, int)
      >('dlopen');
  final lookup = process
      .lookupFunction<
        Pointer<Void> Function(Pointer<Void>, Pointer<Utf8>),
        Pointer<Void> Function(Pointer<Void>, Pointer<Utf8>)
      >('dlsym');
  final close = process
      .lookupFunction<Int Function(Pointer<Void>), int Function(Pointer<Void>)>(
        'dlclose',
      );
  return openResidentMobileImage(
    file,
    android: android,
    open: (path, flags) => open(path.toNativeUtf8(allocator: arena), flags),
    lookup: (handle, name) =>
        using((arena) => lookup(handle, name.toNativeUtf8(allocator: arena))),
    close: close,
    process: process,
  );
});

final class _DlInfo extends Struct {
  external Pointer<Utf8> file;
  external Pointer<Void> base;
  external Pointer<Utf8> symbol;
  external Pointer<Void> address;
}

final class _FfiLibrary implements MobileSetupLibrary {
  _FfiLibrary(this.lookup, this.process, this.release);

  final Pointer<Void> Function(String) lookup;
  final DynamicLibrary process;
  final void Function()? release;

  @override
  bool hasSymbol(String symbol) => lookup(symbol) != nullptr;

  Pointer<NativeType> _deviceSymbol(String symbol) {
    final address = lookup(symbol);
    if (address == nullptr) throw ArgumentError('Missing device probe export');
    return address;
  }

  @override
  MobileSetupDeviceProbe probeVulkan({
    required bool? vulkanBundled,
    required bool? openClBundled,
  }) => probeMobileVulkan(
    _deviceSymbol,
    vulkanBundled: vulkanBundled,
    openClBundled: openClBundled,
  );

  @override
  MobileSetupDeviceProbe probeLlamaMetal() =>
      probeMobileLlamaMetal(_deviceSymbol);

  @override
  MobileSetupDeviceProbe probeImageMetal() =>
      probeMobileImageMetal(_deviceSymbol);

  @override
  int readMarker(String symbol) => switch (symbol) {
    'llama_dart_tts_api_version' => lookup(
      symbol,
    ).cast<NativeFunction<Uint32 Function()>>().asFunction<int Function()>()(),
    _ => lookup(
      symbol,
    ).cast<NativeFunction<Int32 Function()>>().asFunction<int Function()>()(),
  };

  @override
  String? readIdentity(String symbol) => readMobileProbeIdentity(
    lookup(symbol)
        .cast<NativeFunction<Pointer<Utf8> Function()>>()
        .asFunction<Pointer<Utf8> Function()>()(),
  );

  @override
  ({int major, int minor, int patch})? liteRtVersion() =>
      readLiteRtLmCApiVersionAt(lookup('litert_lm_get_api_version'));

  @override
  String? pathOf(String symbol) => using((arena) {
    if (!hasSymbol(symbol) || !process.providesSymbol('dladdr')) return null;
    final dladdr = process
        .lookupFunction<
          Int Function(Pointer<Void>, Pointer<_DlInfo>),
          int Function(Pointer<Void>, Pointer<_DlInfo>)
        >('dladdr');
    final info = arena<_DlInfo>();
    final result = dladdr(lookup(symbol), info);
    return result == 0 || info.ref.file == nullptr
        ? null
        : info.ref.file.toDartString();
  });

  @override
  void close() => release?.call();
}

/// Copies only a bounded printable native identity into Dart.
String? readMobileProbeIdentity(Pointer<Utf8> identity) {
  if (identity == nullptr) return null;
  final bytes = identity.cast<Uint8>();
  for (var i = 0; i < 1024; i++) {
    if (bytes[i] == 0) return identity.toDartString(length: i);
    if (bytes[i] < 32 || bytes[i] > 126) return null;
  }
  return null;
}
