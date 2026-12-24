import 'dart:ffi';
import 'dart:io';

import 'package:ffi/ffi.dart';
import 'package:path/path.dart' as path;

import '../../backends/litert_lm/litert_lm_c_api_version.dart';
import '../../backends/llama_cpp/runtime_admission.dart';
import '../../backends/stable_diffusion/stable_diffusion_runtime_status.dart';
import '../../backends/windows_runtime_libraries.dart';
import '../../core/exceptions.dart';
import '../../hook/native_release_pins.dart';
import 'native_diagnostics.dart';
import 'native_diagnostics_loader_errors.dart';

/// The only native operations of the isolated diagnostic child.
abstract interface class NativeDiagnosticLibrary {
  /// Resolves a symbol without invoking it.
  bool hasSymbol(String name);

  /// Calls one fixed no-argument, compile-time ABI marker.
  int marker(String name);

  /// Reads a fixed string identity export, if present.
  String? identityString(String name);

  /// Reads the LiteRT-LM C API version, or null for the legacy ABI.
  ({int major, int minor, int patch})? liteRtLmVersion();
}

final class _DynamicDiagnosticLibrary implements NativeDiagnosticLibrary {
  _DynamicDiagnosticLibrary(String file) : library = DynamicLibrary.open(file);
  final DynamicLibrary library;
  @override
  bool hasSymbol(String name) => library.providesSymbol(name);
  @override
  int marker(String name) => name == 'llama_dart_tts_api_version'
      ? library.lookupFunction<Uint32 Function(), int Function()>(name)()
      : library.lookupFunction<Int32 Function(), int Function()>(name)();

  @override
  String? identityString(String name) {
    if (!hasSymbol(name)) return null;
    final value = library
        .lookupFunction<Pointer<Char> Function(), Pointer<Char> Function()>(
          name,
        )();
    if (value == nullptr) return null;
    final chars = value.cast<Uint8>();
    for (var i = 0; i < 1024; i++) {
      if (chars[i] == 0) return value.cast<Utf8>().toDartString(length: i);
      if (chars[i] < 32 || chars[i] > 126) return null;
    }
    return null;
  }

  @override
  ({int major, int minor, int patch})? liteRtLmVersion() =>
      readLiteRtLmCApiVersion(library);
}

/// Checks explicit declared files and fixed symbols, without engine creation.
Map<String, Object?> probeNativeDiagnostic(
  String runtime,
  NativeDiagnosticTarget target, {
  NativeDiagnosticLibrary Function(String)? open,
  bool Function(String)? exists,
  void Function(String)? onPhase,
  bool Function()? cpuSupported,
  String? manifestPath,
  String? operatingSystem,
  Abi? abi,
  String Function()? readCpuInfo,
  bool Function(int)? windowsCpuFeature,
  List<String> Function(List<String>)? missingWindowsLibraries,
}) {
  final os = operatingSystem ?? Platform.operatingSystem;
  var phase = 'open';
  final missingFiles = <String>[];
  final identity = <String, Object?>{};
  NativeLoaderFailure? loader;
  Map<String, Object?> result(String code, [String marker = 'not_checked']) =>
      nativeDiagnosticObservation(
        runtime,
        code,
        phase: phase,
        marker: marker,
        details: {
          'emitted_assets': {
            'core': target.files.keys.toList()..sort(),
            'backends': target.backends,
            'missing_files': missingFiles,
          },
          'identity': identity,
          if (loader?.dependency != null)
            'missing_dependency': loader!.dependency,
          if (loader?.version != null) 'required_version': loader!.version,
          if (loader?.osError != null) 'os_error': loader!.osError,
        },
      );
  void at(String value) {
    phase = value;
    try {
      onPhase?.call(value);
    } catch (_) {
      throw const _PhaseWriteFailure();
    }
  }

  final handles = <NativeDiagnosticLibrary>[];
  try {
    if (target.linkedInProcess) {
      at('declaration');
      return result('LINKED_IN_PROCESS');
    }
    at('open');
    final onDisk = exists ?? (file) => File(file).existsSync();
    for (final entry in target.files.entries) {
      if (!onDisk(entry.value)) missingFiles.add(entry.key);
    }
    if (missingFiles.isNotEmpty ||
        !{...target.companions, target.primary, target.wrapper}.every(onDisk)) {
      return result('ARTIFACT_MISSING');
    }
    if (runtime == 'stable_diffusion' &&
        !(cpuSupported?.call() ??
            _currentStableDiffusionCpuSupported(
              abi ?? Abi.current(),
              readCpuInfo,
              windowsCpuFeature,
            ))) {
      return result('CPU_ISA_UNSUPPORTED');
    }
    NativeDiagnosticLibrary? load(String file) {
      try {
        final library = (open ?? _DynamicDiagnosticLibrary.new)(file);
        handles.add(library);
        return library;
      } catch (error) {
        final names = [
          for (final key in [
            'HOME',
            'USERPROFILE',
            'USER',
            'USERNAME',
            'LOGNAME',
          ])
            if (Platform.environment[key] case final String value) value,
          Directory.systemTemp.path,
          ?manifestPath,
          for (final file in {
            ...target.companions,
            target.primary,
            target.wrapper,
          }) ...[file, path.dirname(file), path.basename(file)],
        ];
        loader = classifyNativeLoaderFailure(
          error,
          os: os,
          artifact: file,
          privateNames: names,
          missingWindowsLibraries: os == 'windows'
              ? (missingWindowsLibraries ?? findMissingWindowsLibraries)
              : null,
          windowsDependencies: [
            for (final stem in nativeDiagnosticVcLibraries)
              if (target.files.keys.any((name) => name.endsWith(stem)) ||
                  (runtime == 'stable_diffusion' &&
                      stem != 'vcruntime140_threads'))
                '$stem.dll',
            if (runtime == 'litert_lm') ...['dxcompiler.dll', 'dxil.dll'],
            // The image hook uses the same asset name for both build variants.
            if (runtime == 'stable_diffusion' ||
                target.backends.contains('vulkan'))
              'vulkan-1.dll',
          ],
        );
        return null;
      }
    }

    for (final companion in target.companions) {
      if (load(companion) == null) return result(loader!.code);
    }
    final primary = load(target.primary);
    if (primary == null) return result(loader!.code);
    final wrapper = target.wrapper == target.primary
        ? primary
        : load(target.wrapper);
    if (wrapper == null) return result(loader!.code);
    at('symbols');
    final coreSymbols = switch (runtime) {
      'llama_cpp' => [
        'llama_model_default_params',
        'llama_model_load_from_file',
        'llama_decode',
      ],
      'litert_lm' => [
        'litert_lm_engine_settings_create',
        'litert_lm_engine_create',
        'litert_lm_engine_delete',
        'stream_proxy_create',
        'stream_proxy_free_string',
        'stream_proxy_delete',
        'stream_proxy_callback_abi_version',
        'stream_proxy_finish_reason_abi_version',
      ],
      'stable_diffusion' => [
        'sd_version',
        'sd_dart_progress_enable',
        'sd_dart_progress_read',
        'sd_dart_ctx_create_v2',
        'sd_dart_generate_image_v2',
        'sd_dart_cancel_generation',
        'sd_dart_exit_free',
      ],
      _ => throw const FormatException('Invalid runtime'),
    };
    if (!coreSymbols.every(primary.hasSymbol)) return result('SYMBOL_MISSING');
    if (runtime == 'llama_cpp' &&
        ![
          'llama_dart_model_load_from_file',
          'llama_dart_init_from_model',
          'llama_dart_sampler_sample',
          'llama_dart_tts_api_version',
          'llama_dart_exit_free',
        ].every(wrapper.hasSymbol)) {
      return result('SYMBOL_MISSING');
    }
    at('abi');
    final marker = switch (runtime) {
      'llama_cpp' =>
        wrapper.marker('llama_dart_tts_api_version') == 1
            ? 'tts_v1'
            : 'unknown',
      'litert_lm' =>
        primary.marker('stream_proxy_callback_abi_version') == 2 &&
                primary.marker('stream_proxy_finish_reason_abi_version') == 1
            ? 'callback_v2_finish_v1'
            : 'unknown',
      _ => 'not_available',
    };
    if (marker == 'unknown') return result('ABI_UNKNOWN', marker);
    final admitted = switch (runtime) {
      'llama_cpp' => _recordLlamaIdentity(wrapper, identity),
      'litert_lm' => _recordLiteRtLmIdentity(primary, identity),
      _ => _recordStableDiffusionIdentity(primary, identity),
    };
    identity['admitted'] = admitted;
    if (!admitted) return result('IDENTITY_NOT_ADMITTED', marker);
    at('complete');
    return result('SURFACE_OBSERVED', marker);
  } catch (error) {
    if (error is _PhaseWriteFailure) rethrow;
    return result('LOADER_FAILED');
  } finally {
    // Keep all dependency handles alive through the last symbol/marker read.
    _keepAlive(handles);
  }
}

void _keepAlive(Object value) {}

final class _PhaseWriteFailure implements Exception {
  const _PhaseWriteFailure();
}

bool _recordLlamaIdentity(
  NativeDiagnosticLibrary library,
  Map<String, Object?> identity,
) {
  final raw = library.identityString('llama_dart_build_identity');
  if (raw == null) return false;
  for (final field in raw.split(';')) {
    final divider = field.indexOf('=');
    if (divider == -1) continue;
    final value = field.substring(divider + 1);
    switch (field.substring(0, divider)) {
      case 'owner' when isNativeDiagnosticCommit(value):
        identity['owner_commit'] = value;
      case 'llama.cpp' when isNativeDiagnosticCommit(value):
        identity['upstream_commit'] = value;
      case 'backends':
        final names = value.split(',').toSet();
        identity['compiled_backends'] =
            names.where(nativeDiagnosticBackends.contains).toList()..sort();
    }
  }
  return admitsRuntimeBuildIdentity(raw);
}

bool _recordLiteRtLmIdentity(
  NativeDiagnosticLibrary library,
  Map<String, Object?> identity,
) {
  try {
    final version = library.liteRtLmVersion();
    if (version == null) {
      identity['c_api_version'] = 'legacy';
    } else {
      final number = '${version.major}.${version.minor}.${version.patch}';
      if (isNativeDiagnosticVersion(number)) identity['c_api_version'] = number;
    }
    const marker = 'litert_lm_native_in_process_litert_abi_version';
    if (library.hasSymbol(marker)) {
      final value = library.marker(marker);
      if (value >= 0 && value <= 65535) {
        identity['in_process_litert_abi'] = value;
      }
    }
    return true;
  } on LlamaUnsupportedException {
    return false;
  }
}

bool _recordStableDiffusionIdentity(
  NativeDiagnosticLibrary library,
  Map<String, Object?> identity,
) {
  final commit = library.identityString('sd_commit');
  final version = library.identityString('sd_version');
  if (isNativeDiagnosticCommit(commit)) identity['upstream_commit'] = commit;
  if (isNativeDiagnosticVersion(version)) {
    identity['upstream_version'] = version;
  }
  return commit != null &&
      commit.length >= 7 &&
      stableDiffusionRuntimeCommit.startsWith(commit);
}

bool _currentStableDiffusionCpuSupported(
  Abi abi,
  String Function()? readCpuInfo,
  bool Function(int)? windowsCpuFeature,
) {
  try {
    return switch (abi) {
      Abi.linuxX64 => cpuInfoReportsRequiredX86Features(
        readCpuInfo?.call() ?? File('/proc/cpuinfo').readAsStringSync(),
      ),
      Abi.windowsX64 => (windowsCpuFeature ?? _windowsCpuFeature)(40),
      _ => true,
    };
  } on FileSystemException {
    return false;
  } on ArgumentError {
    return false;
  }
}

bool _windowsCpuFeature(int feature) =>
    DynamicLibrary.open(
      'kernel32.dll',
    ).lookupFunction<Int32 Function(Uint32), int Function(int)>(
      'IsProcessorFeaturePresent',
    )(feature) !=
    0;
