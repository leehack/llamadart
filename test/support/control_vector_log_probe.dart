import 'dart:io';

import 'package:llamadart/src/backends/llama_cpp/llama_cpp_service.dart';
import 'package:llamadart/src/core/exceptions.dart';
import 'package:llamadart/src/core/models/config/log_level.dart';
import 'package:llamadart/src/core/models/inference/model_params.dart';

/// Sets each control vector in `args[1..]` on the model `args[0]` and fails
/// unless every call is refused without naming its path.
Future<void> main(List<String> args) async {
  final service = LlamaCppService();
  const params = ModelParams(
    gpuLayers: 0,
    contextSize: 64,
    numberOfThreads: 2,
    numberOfThreadsBatch: 2,
  );
  try {
    service.initializeBackend();
    service.setLogLevel(LlamaLogLevel.none);
    final context = service.createContext(
      service.loadModel(args.first, params),
      params,
    );
    for (final level in [LlamaLogLevel.warn, LlamaLogLevel.debug]) {
      service.setLogLevel(level);
      for (final path in args.skip(1)) {
        try {
          service.setControlVectors(context, [(path: path, strength: 1.0)]);
          exitCode = 2;
        } on LlamaModelException catch (error) {
          if ('$error'.contains('b4-secret-marker')) exitCode = 3;
        }
      }
    }
    // Lets an asynchronous native logger drain before the process exits.
    await Future<void>.delayed(const Duration(milliseconds: 100));
  } finally {
    service.dispose();
  }
}
