import 'dart:ffi';
import 'dart:io';

import 'package:path/path.dart' as path;

import '../../core/exceptions.dart';
import '../../core/runtime/llama_cpp_cuda_runtime.dart';
import '../../hook/native_release_pins.dart';
import '../../platform/io/llama_cpp_cuda_runtime_store.dart';
import '../../platform/io/windows_long_path.dart';
import 'bindings.dart';
import 'cuda_windows_host.dart';

export 'cuda_windows_host.dart';

const String _moduleLibrary = 'ggml-cuda.dll';

// GGML_BACKEND_API_VERSION of the pinned llama.cpp.
const int _backendApiVersion = 3;

/// Loads the CUDA runtime that [LlamaCppCudaRuntimeStore] installed.
final class CudaRuntimeLoader {
  /// Creates a loader, by default for this process.
  CudaRuntimeLoader({
    CudaWindowsHost? host,
    String? operatingSystem,
    Abi? abi,
    String pinnedCommit = llamaCppNativeCommit,
  }) : _host = host ?? NativeCudaWindowsHost(),
       _operatingSystem = operatingSystem ?? Platform.operatingSystem,
       _abi = abi ?? Abi.current(),
       _pinnedCommit = pinnedCommit;

  final CudaWindowsHost _host;
  final String _operatingSystem;
  final Abi _abi;
  final String _pinnedCommit;

  /// Throws [LlamaUnsupportedException] on every host but Windows x64.
  void requireHost() {
    if (_operatingSystem != 'windows' || _abi != Abi.windowsX64) {
      throw LlamaUnsupportedException(
        'ModelParams.cudaRuntimeDir needs Windows x64; this is '
        '$_operatingSystem ($_abi).',
      );
    }
  }

  /// Loads the libraries in [directory] and passes the backend that
  /// `ggml-cuda.dll` defines to [register], which returns whether llama.cpp
  /// took it.
  ///
  /// [coreBuildIdentity] is what the loaded libllamadart reports. Returns the
  /// path of `ggml-cuda.dll`. A directory that cannot be used always throws.
  String load(
    String directory, {
    required String? coreBuildIdentity,
    required bool Function(Pointer<ggml_backend_reg> reg) register,
    required void Function(String diagnostic) onDiagnostic,
  }) {
    requireHost();
    // A relative path would resolve against the current directory.
    if (!path.isAbsolute(directory)) {
      throw LlamaArgumentException(
        'ModelParams.cudaRuntimeDir must be an absolute path.',
        name: 'cudaRuntimeDir',
      );
    }
    requireUnelevated(_host);
    final pinned = 'llamadart-native-build/1;owner=$_pinnedCommit;';
    if (_pinnedCommit.isEmpty ||
        !(coreBuildIdentity?.startsWith(pinned) ?? false)) {
      throw LlamaUnsupportedException(
        'The downloaded CUDA runtime needs the llamadart-native build this '
        'package pins ($llamaCppTag), and the loaded core is another one, for '
        'example one chosen with the llamadart_native_tag user define.',
      );
    }
    final folder = Platform.isWindows
        ? normalizeWindowsDirectory(directory)
        : path.normalize(directory);
    final installation = readCudaRuntimeInstallation(folder);
    if (installation == null || !installation.isCurrent) {
      throw LlamaCppCudaRuntimeException(
        'ModelParams.cudaRuntimeDir is not a complete CUDA runtime of this '
        'package version. Call LlamaCppCudaRuntimeStore.install() and pass '
        'the directory it returns.',
        reason: LlamaCppCudaRuntimeFailure.invalidInstallation,
      );
    }
    final tooLong = cudaRuntimePathTooLong(folder, installation.variant);
    if (tooLong != null) {
      throw LlamaCppCudaRuntimeException(
        tooLong,
        reason: LlamaCppCudaRuntimeFailure.storage,
      );
    }
    final modulePath = path.join(folder, _moduleLibrary);
    var loaded = _host.loadedModulePath(_moduleLibrary);
    if (loaded == null) {
      _loadLibraries(folder, installation.variant, onDiagnostic);
      // Engines load in their own isolates, so another one may have loaded
      // its module meanwhile. Windows answers both with the same one.
      loaded = _host.loadedModulePath(_moduleLibrary);
    }
    if (loaded != null && !path.equals(loaded, modulePath)) {
      throw LlamaUnsupportedException(
        'Another ggml-cuda.dll is already loaded, and a process can hold one '
        'CUDA backend. Restart the app to use this directory.',
      );
    }
    final refusal = _register(modulePath, register);
    if (refusal != null) {
      final what = 'llama.cpp did not register ggml-cuda.dll: $refusal.';
      onDiagnostic(what);
      throw _loadFailure(folder, what);
    }
    return modulePath;
  }

  /// The steps of `ggml_backend_load` on the module Windows already loaded,
  /// because ggml decodes a path with the ANSI code page, which cannot name
  /// every user's directory. Returns why the module was not registered.
  String? _register(
    String modulePath,
    bool Function(Pointer<ggml_backend_reg> reg) register,
  ) {
    final score = _host.moduleExport(modulePath, 'ggml_backend_score');
    if (score != null &&
        score
                .cast<NativeFunction<Int32 Function()>>()
                .asFunction<int Function()>()() ==
            0) {
      return 'its ggml_backend_score says this system is not supported';
    }
    final init = _host.moduleExport(modulePath, 'ggml_backend_init');
    if (init == null) return 'it exports no ggml_backend_init';
    final reg = init
        .cast<NativeFunction<Pointer<ggml_backend_reg> Function()>>()
        .asFunction<Pointer<ggml_backend_reg> Function()>()();
    if (reg == nullptr) return 'ggml_backend_init returned null';
    // api_version is the first member of the struct, which is opaque here.
    final version = reg.cast<Int32>().value;
    if (version != _backendApiVersion) {
      return 'it has backend API version $version, not $_backendApiVersion';
    }
    return register(reg) ? null : 'ggml_backend_register is unavailable';
  }

  void _loadLibraries(
    String folder,
    LlamaCppCudaVariant variant,
    void Function(String diagnostic) onDiagnostic,
  ) {
    final warning = requireCudaGpu(_host, variant);
    if (warning != null) onDiagnostic(warning);
    for (final name in cudaRuntimeFileNames(variant)) {
      final library = path.join(folder, name);
      if (!_host.loadLibrary(library)) {
        throw _loadFailure(folder, 'Windows could not load $name.');
      }
      final used = _host.loadedModulePath(name);
      if (used != null && !path.equals(used, library)) {
        onDiagnostic(
          '$name was already loaded from another directory, and ggml-cuda.dll '
          'uses that one.',
        );
      }
    }
  }

  /// Why the libraries did not load, discarding the installation when its
  /// files changed since they were extracted.
  LlamaCppCudaRuntimeException _loadFailure(String folder, String what) {
    var intact = true;
    try {
      intact = checkCudaRuntimeDigests(folder);
    } on FileSystemException {
      // Unreadable files are not known to be damaged.
    }
    return LlamaCppCudaRuntimeException(
      intact
          ? '$what Check that the NVIDIA driver and the Microsoft Visual C++ '
                'runtime are installed.'
          : '$what Its files differ from their record, so it is no longer '
                'accepted: restart the app and call '
                'LlamaCppCudaRuntimeStore.install() again.',
      reason: intact
          ? LlamaCppCudaRuntimeFailure.loadFailed
          : LlamaCppCudaRuntimeFailure.digestMismatch,
    );
  }
}
