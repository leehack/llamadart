@TestOn('browser')
library;

import 'package:llamadart/backend.dart' as backend;
import 'package:llamadart/llama_cpp_bindings.dart' as bindings;
import 'package:llamadart/llamadart.dart' as app;
import 'package:test/test.dart';

// Compiling this file for the browser is the guard: an entrypoint that pulls
// in dart:ffi on Web fails the Chrome suite at compile time.
void main() {
  test('native setup finding types are available on Web', () {
    expect(app.LlamaRuntimeDiagnosticSeverity.unknown.name, 'unknown');
    expect(<app.LlamaRuntimeSetupIssue>[], isEmpty);
    expect(<app.LlamaRuntimeSetupDevice>[], isEmpty);
  });

  test('the CUDA runtime store is unsupported on Web', () {
    expect(
      () => app.LlamaCppCudaRuntimeStore().describe(
        app.LlamaCppCudaVariant.cuda12,
      ),
      throwsA(isA<app.LlamaUnsupportedException>()),
    );
  });

  test('desktop setup collector throws a typed unsupported error on Web', () {
    expect(
      app.collectLlamaRuntimeSetupReport,
      throwsA(isA<app.LlamaUnsupportedException>()),
    );
    expect(
      () => app.collectLlamaRuntimeSetupReport(probeDevices: true),
      throwsA(isA<app.LlamaUnsupportedException>()),
    );
  });
  test(
    'the Web setup collector is available through the app entrypoint',
    () async {
      final app.LlamaWebSetupReport report = await app
          .collectLlamaWebSetupReport();
      final app.LlamaWebRuntimeReport runtime = report.runtimes.first;
      final List<app.LlamaWebDiagnosticIssue> issues = runtime.issues;
      expect(
        issues.every(
          (issue) =>
              app.LlamaWebDiagnosticSeverity.values.contains(issue.severity),
        ),
        isTrue,
      );

      final app.LlamaWebStorageReport storage = report.storage;
      expect(report.schemaVersion, 1);
      expect(storage.toJson(), report.toJson()['storage']);
    },
  );

  test('Linux Vulkan preflight is a no-op on Web', () {
    expect(backend.probeLinuxVulkanUnavailableReason(), isNull);
  });

  test('the llama.cpp bindings entrypoint selects the throwing stubs', () {
    expect(bindings.llama_backend_init, throwsUnsupportedError);
    expect(bindings.llama_backend_free, throwsUnsupportedError);
    expect(bindings.llama_print_system_info, throwsUnsupportedError);
    expect(() => bindings.llama_dart_set_log_level(0), throwsUnsupportedError);
  });
}
