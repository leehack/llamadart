import 'dart:ffi';
import 'dart:io';

import 'package:llamadart/llamadart.dart';

import 'cuda_runtime_controller.dart';

CudaRuntimeController? createCudaRuntimeController({String? directory}) {
  if (!Platform.isWindows || Abi.current() != Abi.windowsX64) return null;
  final store = LlamaCppCudaRuntimeStore(directory: directory);
  return CudaRuntimeController(
    download: store.describe(LlamaCppCudaVariant.cuda12),
    checkHost: store.checkHost,
    find: store.find,
    install: store.install,
    remove: store.remove,
  );
}
