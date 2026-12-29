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
  // The Windows Flutter runner installs hook assets beside the executable.
  final bundled = File(
    path.join(path.dirname(Platform.resolvedExecutable), 'ggml-cuda.dll'),
  ).existsSync();
  return CudaRuntimeController(
    download: store.describe(LlamaCppCudaVariant.cuda12),
    bundled: bundled,
    checkHost: (variant) => _checkHost(variant, directory),
    list: store.list,
    install: store.install,
    remove: store.remove,
  );
}

Future<void> _checkHost(LlamaCppCudaVariant variant, String? directory) =>
    Isolate.run(
      () => LlamaCppCudaRuntimeStore(directory: directory).checkHost(variant),
    );
