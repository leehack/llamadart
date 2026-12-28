import 'dart:ffi';
import 'dart:io';

import 'package:ffi/ffi.dart';
import 'package:path/path.dart' as path;

import '../../core/exceptions.dart';
import '../../core/runtime/llama_cpp_cuda_runtime.dart';
import '../../hook/native_release_pins.dart';
import '../../platform/io/llama_cpp_cuda_runtime_store.dart';
import '../../platform/io/windows_long_path.dart';
import 'cuda_driver_probe.dart';

const String _driverLibrary = 'nvcuda.dll';
const String _moduleLibrary = 'ggml-cuda.dll';

/// The Windows calls [CudaRuntimeLoader] makes.
abstract interface class CudaWindowsHost {
  /// Whether the process token is elevated, or cannot be read.
  bool isProcessElevated();

  /// The path of the loaded module [name], or null.
  String? loadedModulePath(String name);

  /// Loads [library], searching only its own directory and System32.
  bool loadLibrary(String library);

  /// What the loaded `nvcuda.dll` reports.
  CudaDriverReport probeDriver();
}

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

  /// Loads the libraries in [directory] and passes the path of `ggml-cuda.dll`
  /// to [register], which returns whether llama.cpp took it.
  ///
  /// [coreBuildIdentity] is what the loaded libllamadart reports. Returns the
  /// registered path. A directory that cannot be used always throws.
  String load(
    String directory, {
    required String? coreBuildIdentity,
    required bool Function(String modulePath) register,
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
    // The cache is writable without elevation, so an elevated process would
    // run whatever any program of the user put there.
    if (_host.isProcessElevated()) {
      throw LlamaUnsupportedException(
        'The downloaded CUDA runtime is not loaded into an elevated process. '
        'Run the app without administrator rights, or bundle CUDA with it.',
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
    if (tooLong != null) throw LlamaUnsupportedException(tooLong);
    final pinned = 'llamadart-native-build/1;owner=$_pinnedCommit;';
    if (_pinnedCommit.isEmpty ||
        !(coreBuildIdentity?.startsWith(pinned) ?? false)) {
      throw LlamaUnsupportedException(
        'The downloaded CUDA runtime needs the llamadart-native build this '
        'package pins ($llamaCppTag), and the loaded core is another one, for '
        'example one chosen with the llamadart_native_tag user define.',
      );
    }

    final modulePath = path.join(folder, _moduleLibrary);
    final loaded = _host.loadedModulePath(_moduleLibrary);
    if (loaded == null) {
      _loadLibraries(folder, installation.variant, onDiagnostic);
    } else if (!path.equals(loaded, modulePath)) {
      throw LlamaStateException(
        'Another ggml-cuda.dll is already loaded, and a process can hold one '
        'CUDA backend. Restart the app to use this directory.',
      );
    }
    if (!register(modulePath)) {
      throw _loadFailure(folder, 'llama.cpp did not register ggml-cuda.dll.');
    }
    return modulePath;
  }

  void _loadLibraries(
    String folder,
    LlamaCppCudaVariant variant,
    void Function(String diagnostic) onDiagnostic,
  ) {
    if (!_host.loadLibrary(_driverLibrary)) {
      throw LlamaUnsupportedException(
        'Windows cannot load nvcuda.dll from System32. Install an NVIDIA '
        'driver, or leave ModelParams.cudaRuntimeDir unset.',
      );
    }
    final warning = requireCudaDriver(_host.probeDriver(), variant);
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

const int _loadLibrarySearchDllLoadDir = 0x00000100;
const int _loadLibrarySearchSystem32 = 0x00000800;
const int _semFailCriticalErrors = 0x0001;
const int _tokenQuery = 0x0008;
const int _tokenElevationClass = 20;
const int _maxModulePath = 32768;

/// [CudaWindowsHost] over kernel32 and advapi32.
final class NativeCudaWindowsHost implements CudaWindowsHost {
  late final DynamicLibrary _kernel32 = DynamicLibrary.open('kernel32.dll');

  @override
  bool isProcessElevated() {
    final advapi32 = DynamicLibrary.open('advapi32.dll');
    final currentProcess = _kernel32
        .lookupFunction<IntPtr Function(), int Function()>('GetCurrentProcess');
    final closeHandle = _kernel32
        .lookupFunction<Int32 Function(IntPtr), int Function(int)>(
          'CloseHandle',
        );
    final openToken = advapi32
        .lookupFunction<
          Int32 Function(IntPtr, Uint32, Pointer<IntPtr>),
          int Function(int, int, Pointer<IntPtr>)
        >('OpenProcessToken');
    final tokenInformation = advapi32
        .lookupFunction<
          Int32 Function(
            IntPtr,
            Int32,
            Pointer<Uint32>,
            Uint32,
            Pointer<Uint32>,
          ),
          int Function(int, int, Pointer<Uint32>, int, Pointer<Uint32>)
        >('GetTokenInformation');
    return using((arena) {
      final token = arena<IntPtr>();
      if (openToken(currentProcess(), _tokenQuery, token) == 0) return true;
      try {
        final elevation = arena<Uint32>();
        final length = arena<Uint32>();
        final read = tokenInformation(
          token.value,
          _tokenElevationClass,
          elevation,
          sizeOf<Uint32>(),
          length,
        );
        return read == 0 || elevation.value != 0;
      } finally {
        closeHandle(token.value);
      }
    });
  }

  @override
  String? loadedModulePath(String name) {
    final moduleHandle = _kernel32
        .lookupFunction<
          IntPtr Function(Pointer<Utf16>),
          int Function(Pointer<Utf16>)
        >('GetModuleHandleW');
    final moduleFileName = _kernel32
        .lookupFunction<
          Uint32 Function(IntPtr, Pointer<Utf16>, Uint32),
          int Function(int, Pointer<Utf16>, int)
        >('GetModuleFileNameW');
    return using((arena) {
      final handle = moduleHandle(name.toNativeUtf16(allocator: arena));
      if (handle == 0) return null;
      final buffer = arena<Uint16>(_maxModulePath).cast<Utf16>();
      final length = moduleFileName(handle, buffer, _maxModulePath);
      return length == 0 ? null : buffer.toDartString(length: length);
    });
  }

  @override
  bool loadLibrary(String library) {
    final setErrorMode = _kernel32
        .lookupFunction<Uint32 Function(Uint32), int Function(int)>(
          'SetErrorMode',
        );
    final loadLibraryEx = _kernel32
        .lookupFunction<
          IntPtr Function(Pointer<Utf16>, IntPtr, Uint32),
          int Function(Pointer<Utf16>, int, int)
        >('LoadLibraryExW');
    // Windows refuses the DLL directory flag for a bare name.
    final flags = path.isAbsolute(library)
        ? _loadLibrarySearchDllLoadDir | _loadLibrarySearchSystem32
        : _loadLibrarySearchSystem32;
    return using((arena) {
      final name = library.toNativeUtf16(allocator: arena);
      final previous = setErrorMode(_semFailCriticalErrors);
      setErrorMode(previous | _semFailCriticalErrors);
      try {
        return loadLibraryEx(name, 0, flags) != 0;
      } finally {
        setErrorMode(previous);
      }
    });
  }

  @override
  CudaDriverReport probeDriver() {
    final driver = DynamicLibrary.open(loadedModulePath(_driverLibrary)!);
    return probeCudaDriver((name) => driver.lookup(name));
  }
}
