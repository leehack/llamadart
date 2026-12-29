import 'dart:ffi';

import 'package:llamadart/src/backends/llama_cpp/loaded_module_registration.dart';

/// Stands in for kernel32 on a host that only simulates Windows: it loads the
/// host's own backend modules, which the service then registers as usual.
final class HostModuleLoader implements WindowsModuleLoader {
  /// The module paths that loaded.
  final List<String> loaded = [];
  final List<DynamicLibrary> _libraries = [];

  @override
  Pointer<Void> loadModule(String modulePath) {
    final DynamicLibrary library;
    try {
      library = DynamicLibrary.open(modulePath);
    } on ArgumentError {
      return nullptr;
    }
    loaded.add(modulePath);
    _libraries.add(library);
    return Pointer.fromAddress(_libraries.length);
  }

  @override
  Pointer<Void>? moduleSymbol(Pointer<Void> module, String symbol) {
    final library = _libraries[module.address - 1];
    return library.providesSymbol(symbol) ? library.lookup<Void>(symbol) : null;
  }

  @override
  void freeModule(Pointer<Void> module) =>
      _libraries[module.address - 1].close();
}
