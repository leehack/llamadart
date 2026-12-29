import 'dart:ffi';

import 'package:ffi/ffi.dart';
import 'package:meta/meta.dart';
import 'package:path/path.dart' as path;

import '../../core/exceptions.dart';
import '../../core/runtime/llama_cpp_cuda_runtime.dart';
import 'cuda_driver_probe.dart';
import 'loaded_module_registration.dart';

const String _driverLibrary = 'nvcuda.dll';

/// The Windows calls that loading and checking a downloaded CUDA runtime make.
abstract interface class CudaWindowsHost {
  /// Whether the process token is elevated, or cannot be read.
  bool isProcessElevated();

  /// The path of the loaded module [name], or null.
  String? loadedModulePath(String name);

  /// The address of the export [symbol] of the loaded module at the path
  /// [module], or null.
  Pointer<Void>? moduleExport(String module, String symbol);

  /// Loads [library], searching only its own directory and System32.
  bool loadLibrary(String library);

  /// The bytes this user can still write to the volume of [directory], which
  /// must exist, or null when Windows does not say.
  int? freeDiskBytes(String directory);

  /// What the loaded `nvcuda.dll` reports.
  CudaDriverReport probeDriver();
}

/// Throws [LlamaUnsupportedException] in an elevated process.
void requireUnelevated(CudaWindowsHost host) {
  // The cache is writable without elevation, so an elevated process would run
  // whatever any program of the user put there.
  if (host.isProcessElevated()) {
    throw LlamaUnsupportedException(
      'The downloaded CUDA runtime is not loaded into an elevated process. '
      'Run the app without administrator rights, or bundle CUDA with it.',
    );
  }
}

/// Loads the NVIDIA driver and throws [LlamaUnsupportedException] unless it and
/// a GPU can run [variant]. Returns a diagnostic for an older driver.
String? requireCudaGpu(CudaWindowsHost host, LlamaCppCudaVariant variant) {
  if (!host.loadLibrary(_driverLibrary)) {
    throw LlamaUnsupportedException(
      'Windows cannot load nvcuda.dll from System32. Install an NVIDIA '
      'driver, or leave ModelParams.cudaRuntimeDir unset.',
    );
  }
  return requireCudaDriver(host.probeDriver(), variant);
}

const int _loadLibrarySearchDllLoadDir = 0x00000100;
const int _loadLibrarySearchSystem32 = 0x00000800;
const int _semFailCriticalErrors = 0x0001;
const int _tokenQuery = 0x0008;
const int _tokenElevationClass = 20;
const int _maxModulePath = 32768;

/// [CudaWindowsHost] and [WindowsModuleLoader] over kernel32 and advapi32.
final class NativeCudaWindowsHost
    implements CudaWindowsHost, WindowsModuleLoader {
  /// Creates a host, with `LoadLibraryExW` replaced in tests.
  NativeCudaWindowsHost({
    @visibleForTesting bool Function(String library, int flags)? loadWithFlags,
  }) : _loadWithFlags = loadWithFlags;

  final bool Function(String library, int flags)? _loadWithFlags;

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

  late final int Function(Pointer<Utf16>) _moduleHandle = _kernel32
      .lookupFunction<
        IntPtr Function(Pointer<Utf16>),
        int Function(Pointer<Utf16>)
      >('GetModuleHandleW');

  @override
  Pointer<Void>? moduleExport(String module, String symbol) {
    final handle = using(
      (arena) => _moduleHandle(module.toNativeUtf16(allocator: arena)),
    );
    return handle == 0
        ? null
        : moduleSymbol(Pointer.fromAddress(handle), symbol);
  }

  @override
  Pointer<Void>? moduleSymbol(Pointer<Void> module, String symbol) {
    final procAddress = _kernel32
        .lookupFunction<
          Pointer<Void> Function(Pointer<Void>, Pointer<Utf8>),
          Pointer<Void> Function(Pointer<Void>, Pointer<Utf8>)
        >('GetProcAddress');
    return using((arena) {
      final address = procAddress(
        module,
        symbol.toNativeUtf8(allocator: arena),
      );
      return address == nullptr ? null : address;
    });
  }

  @override
  String? loadedModulePath(String name) {
    final moduleFileName = _kernel32
        .lookupFunction<
          Uint32 Function(IntPtr, Pointer<Utf16>, Uint32),
          int Function(int, Pointer<Utf16>, int)
        >('GetModuleFileNameW');
    return using((arena) {
      final handle = _moduleHandle(name.toNativeUtf16(allocator: arena));
      if (handle == 0) return null;
      final buffer = arena<Uint16>(_maxModulePath).cast<Utf16>();
      final length = moduleFileName(handle, buffer, _maxModulePath);
      return length == 0 ? null : buffer.toDartString(length: length);
    });
  }

  @override
  bool loadLibrary(String library) {
    // Windows refuses the DLL directory flag for a bare name.
    final flags = path.isAbsolute(library)
        ? _loadLibrarySearchDllLoadDir | _loadLibrarySearchSystem32
        : _loadLibrarySearchSystem32;
    return (_loadWithFlags ?? _loadLibraryEx)(library, flags);
  }

  @override
  Pointer<Void> loadModule(String modulePath) =>
      Pointer.fromAddress(_loadLibraryHandle(modulePath, 0));

  @override
  void freeModule(Pointer<Void> module) {
    _kernel32.lookupFunction<Int32 Function(IntPtr), int Function(int)>(
      'FreeLibrary',
    )(module.address);
  }

  bool _loadLibraryEx(String library, int flags) =>
      _loadLibraryHandle(library, flags) != 0;

  int _loadLibraryHandle(String library, int flags) {
    final setErrorMode = _kernel32
        .lookupFunction<Uint32 Function(Uint32), int Function(int)>(
          'SetErrorMode',
        );
    final loadLibraryEx = _kernel32
        .lookupFunction<
          IntPtr Function(Pointer<Utf16>, IntPtr, Uint32),
          int Function(Pointer<Utf16>, int, int)
        >('LoadLibraryExW');
    return using((arena) {
      final name = library.toNativeUtf16(allocator: arena);
      final previous = setErrorMode(_semFailCriticalErrors);
      setErrorMode(previous | _semFailCriticalErrors);
      try {
        return loadLibraryEx(name, 0, flags);
      } finally {
        setErrorMode(previous);
      }
    });
  }

  @override
  int? freeDiskBytes(String directory) {
    final diskFreeSpace = _kernel32
        .lookupFunction<
          Int32 Function(
            Pointer<Utf16>,
            Pointer<Uint64>,
            Pointer<Uint64>,
            Pointer<Uint64>,
          ),
          int Function(
            Pointer<Utf16>,
            Pointer<Uint64>,
            Pointer<Uint64>,
            Pointer<Uint64>,
          )
        >('GetDiskFreeSpaceExW');
    return using((arena) {
      final available = arena<Uint64>();
      final read = diskFreeSpace(
        directory.toNativeUtf16(allocator: arena),
        available,
        nullptr,
        nullptr,
      );
      return read == 0 ? null : available.value;
    });
  }

  @override
  CudaDriverReport probeDriver() {
    final driver = DynamicLibrary.open(loadedModulePath(_driverLibrary)!);
    return probeCudaDriver((name) => driver.lookup(name));
  }
}
