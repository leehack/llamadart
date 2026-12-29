import 'dart:ffi';
import 'dart:io';
import 'dart:isolate';

import 'package:llamadart/llamadart.dart';
import 'package:path/path.dart' as path;

import 'cuda_runtime_controller.dart';

CudaRuntimeController? createCudaRuntimeController({
  String? directory,
  String? operatingSystem,
  bool? isX64,
}) {
  if ((operatingSystem ?? Platform.operatingSystem) != 'windows' ||
      !(isX64 ?? (Abi.current() == Abi.windowsX64))) {
    return null;
  }
  final store = LlamaCppCudaRuntimeStore(directory: directory);
  return CudaRuntimeController(
    download: store.describe(LlamaCppCudaVariant.cuda12),
    bundled: detectWindowsBundledCuda(
      executablePath: Platform.resolvedExecutable,
      workingDirectory: Directory.current.path,
      environment: Platform.environment,
    ),
    checkHost: (variant) => _checkHost(variant, directory),
    list: store.list,
    install: store.install,
    remove: store.remove,
  );
}

final _llamaModule = RegExp(r'^llama(?:-[^.\\/]+)*\.dll$');
final _cpuModule = RegExp(r'^ggml-cpu(?:-[^.\\/]+)*\.dll$');
final _cudaModule = RegExp(r'^ggml-cuda(?:-[^\\/]+)*\.dll$');

/// Checks the loader's explicit, packaged and working-directory locations.
/// Other loader layouts can still supply CUDA when none of these can be read.
bool? detectWindowsBundledCuda({
  required String executablePath,
  required String workingDirectory,
  required Map<String, String> environment,
}) {
  final executableDir = path.dirname(executablePath);
  final candidates = <String>{
    environment['LLAMADART_NATIVE_LIB_DIR'] ?? '',
    environment['LLAMADART_BACKEND_MODULE_DIR'] ?? '',
    executableDir,
    if (path.basename(executableDir).toLowerCase() == 'bin')
      path.normalize(path.join(executableDir, '..', 'lib')),
    workingDirectory,
  };
  for (final candidate in candidates) {
    if (candidate.isEmpty) continue;
    try {
      final directory = Directory(candidate);
      if (!directory.existsSync()) continue;
      final files = directory
          .listSync()
          .whereType<File>()
          .map((file) => path.basename(file.path))
          .toList();
      // A CPU module also satisfies the loader's ggml file check.
      if (!files.any((name) => _llamaModule.hasMatch(name.toLowerCase())) ||
          !files.any((name) => _cpuModule.hasMatch(name.toLowerCase()))) {
        continue;
      }
      return files.any(
        (name) =>
            name.toLowerCase() == 'ggml-cuda.dll' || _cudaModule.hasMatch(name),
      );
    } on FileSystemException {
      return null;
    }
  }
  return null;
}

Future<void> _checkHost(LlamaCppCudaVariant variant, String? directory) =>
    Isolate.run(
      () => LlamaCppCudaRuntimeStore(directory: directory).checkHost(variant),
    );
