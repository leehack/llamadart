import 'dart:mirrors';

import 'package:llamadart/src/backends/llama_cpp/bindings.dart';
import 'package:llamadart/src/backends/llama_cpp/llama_cpp_service.dart';
import 'package:llamadart/src/core/llama_logger.dart';
import 'package:llamadart/src/core/models/config/log_level.dart';

/// Prints what the registrar of a downloaded CUDA backend returns and logs.
/// Run with a native asset without the ggml registry symbols, so that it
/// reaches the fallbacks replaced here.
void main() {
  final service = reflect(LlamaCppService(isWindows: false));
  final library = reflectClass(LlamaCppService).owner as LibraryMirror;
  void replace(String field, Function fallback) =>
      service.setField(MirrorSystem.getSymbol(field, library), fallback);

  var registrations = 0;
  LlamaLogger.instance
    ..setLevel(LlamaLogLevel.info)
    ..setHandler((record) {
      if (record.message.startsWith('Registered')) registrations += 1;
    });
  final registry = <int>{};
  int count() => registry.length;
  replace('_ggmlBackendRegCountFallback', count);

  void register(void Function(ggml_backend_reg_t reg) fallback) {
    replace('_ggmlBackendRegisterFallback', fallback);
    final took = service.invoke(
      MirrorSystem.getSymbol('_registerCudaModule', library),
      [ggml_backend_reg_t.fromAddress(0x10)],
    ).reflectee;
    print('$took $registrations');
  }

  register((reg) => registry.add(reg.address));
  // ggml keeps one entry for a backend another engine registered.
  register((reg) => registry.add(reg.address));
  register((_) => throw StateError('refused'));
  print(registry.toList());
}
