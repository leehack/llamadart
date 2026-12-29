import 'dart:ffi';

import 'bindings.dart';

// GGML_BACKEND_API_VERSION of the pinned llama.cpp.
const int _backendApiVersion = 3;

/// The Windows calls around [registerLoadedBackendModule] for a module that is
/// not loaded yet.
abstract interface class WindowsModuleLoader {
  /// `LoadLibraryW` with the path as UTF-16. Returns nullptr when it fails.
  Pointer<Void> loadModule(String modulePath);

  /// The address of the export [symbol] of what [loadModule] returned, or
  /// null.
  Pointer<Void>? moduleSymbol(Pointer<Void> module, String symbol);

  /// Releases what [loadModule] returned.
  void freeModule(Pointer<Void> module);
}

/// Registers the backend of the module Windows already loaded from
/// [modulePath], with the checks of `ggml_backend_load`, which decodes a path
/// with the ANSI code page and so cannot name every user's directory.
///
/// [moduleExport] returns the address of an export of a loaded module, or null.
/// [register] returns whether llama.cpp took the backend. Returns why the
/// module was not registered, or null.
String? registerLoadedBackendModule(
  String modulePath, {
  required Pointer<Void>? Function(String module, String symbol) moduleExport,
  required bool Function(Pointer<ggml_backend_reg> reg) register,
}) {
  final score = moduleExport(modulePath, 'ggml_backend_score');
  if (score != null &&
      score
              .cast<NativeFunction<Int32 Function()>>()
              .asFunction<int Function()>()() ==
          0) {
    return 'its ggml_backend_score says this system is not supported';
  }
  final init = moduleExport(modulePath, 'ggml_backend_init');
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
