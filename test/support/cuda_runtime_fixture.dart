import 'dart:convert';
import 'dart:ffi';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:ffi/ffi.dart';
import 'package:llamadart/src/backends/llama_cpp/bindings.dart';
import 'package:llamadart/src/backends/llama_cpp/cuda_driver_probe.dart';
import 'package:llamadart/src/backends/llama_cpp/cuda_runtime_loader.dart';
import 'package:llamadart/src/hook/native_release_pins.dart';
import 'package:path/path.dart' as path;

/// The record file of an installation.
const String cudaRecordName = 'llamadart-runtime.json';

/// Writes a small stand-in for an installed CUDA runtime of the pinned archive.
Directory writeCudaRuntime(Directory directory, {String? nativeTag}) {
  final spec = llamaCppBackendSidecarSpecs.singleWhere(
    (spec) => spec.bundle == 'windows-x64' && spec.backend == 'cuda',
  );
  directory.createSync(recursive: true);
  final files = [
    for (final name in [
      'ggml-cuda.dll',
      'cudart64_12.dll',
      'cublas64_12.dll',
      'cublaslt64_12.dll',
    ])
      () {
        final bytes = utf8.encode('stand-in $name');
        File(path.join(directory.path, name)).writeAsBytesSync(bytes);
        return {
          'name': name,
          'size': bytes.length,
          'sha256': '${sha256.convert(bytes)}',
        };
      }(),
  ];
  File(path.join(directory.path, cudaRecordName)).writeAsStringSync(
    jsonEncode({
      'schema_version': 1,
      'variant': 'cuda12',
      'native_tag': nativeTag ?? llamaCppTag,
      'archive': spec.archive,
      'archive_sha256': spec.sha256,
      'files': files,
    }),
  );
  return directory;
}

/// A Windows host that loads nothing and records what it was asked.
final class FakeCudaHost implements CudaWindowsHost {
  bool elevated = false;
  int? freeBytes;
  final List<String> freeBytesAsked = [];
  CudaDriverReport report = (
    driverVersion: 13000,
    computeCapabilities: [(major: 7, minor: 5)],
  );
  final Map<String, String> modules = {};
  final Set<String> failing = {};
  final List<String> loaded = [];
  final List<String> calls = [];
  int probes = 0;

  /// What the stand-in module's `ggml_backend_init` returns, and what else it
  /// exports.
  final Pointer<ggml_backend_reg> registry = calloc<Int32>(8).cast();
  int apiVersion = 3;
  bool exportsInit = true;
  bool initReturnsNull = false;
  int? score;
  final List<(String, String)> exportsAsked = [];
  final List<NativeCallable<Function>> _callables = [];

  /// Runs before a library is loaded.
  void Function(String library)? beforeLoad;

  /// Releases the native stand-ins.
  void close() {
    for (final callable in _callables) {
      callable.close();
    }
    calloc.free(registry);
  }

  @override
  Pointer<Void>? moduleExport(String module, String symbol) {
    exportsAsked.add((module, symbol));
    final NativeCallable<Function> callable;
    switch (symbol) {
      case 'ggml_backend_init' when exportsInit:
        callable =
            NativeCallable<Pointer<ggml_backend_reg> Function()>.isolateLocal(
              () {
                registry.cast<Int32>().value = apiVersion;
                return initReturnsNull ? nullptr : registry;
              },
            );
      case 'ggml_backend_score' when score != null:
        callable = NativeCallable<Int32 Function()>.isolateLocal(
          () => score!,
          exceptionalReturn: 0,
        );
      default:
        return null;
    }
    _callables.add(callable);
    return callable.nativeFunction.cast();
  }

  @override
  bool isProcessElevated() {
    calls.add('elevation');
    return elevated;
  }

  @override
  String? loadedModulePath(String name) {
    calls.add('module $name');
    return modules[name];
  }

  @override
  bool loadLibrary(String library) {
    calls.add('load $library');
    beforeLoad?.call(library);
    final name = path.basename(library);
    if (failing.contains(name)) return false;
    loaded.add(library);
    modules.putIfAbsent(name, () => library);
    return true;
  }

  @override
  int? freeDiskBytes(String directory) {
    freeBytesAsked.add(directory);
    return freeBytes;
  }

  @override
  CudaDriverReport probeDriver() {
    probes += 1;
    return report;
  }
}
