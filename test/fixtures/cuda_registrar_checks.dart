import 'dart:mirrors';

import 'package:llamadart/src/backends/llama_cpp/bindings.dart';
import 'package:llamadart/src/backends/llama_cpp/llama_cpp_service.dart';

/// Prints what the registrar of a downloaded CUDA backend returns. Run with a
/// native asset without `ggml_backend_register`, so that registration reaches
/// the fallback replaced here.
void main() {
  final service = reflect(LlamaCppService(isWindows: false));
  final library = reflectClass(LlamaCppService).owner as LibraryMirror;

  bool register(void Function(ggml_backend_reg_t reg) fallback) {
    service.setField(
      MirrorSystem.getSymbol('_ggmlBackendRegisterFallback', library),
      fallback,
    );
    return service.invoke(
          MirrorSystem.getSymbol('_registerCudaModule', library),
          [ggml_backend_reg_t.fromAddress(0x10)],
        ).reflectee
        as bool;
  }

  final taken = <int>[];
  print(register((reg) => taken.add(reg.address)));
  print(register((_) => throw StateError('refused')));
  print(taken);
}
