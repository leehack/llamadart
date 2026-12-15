import 'package:llamadart/src/backends/llama_cpp/llama_cpp_service.dart';
import 'package:llamadart/src/core/exceptions.dart';
import 'package:llamadart/src/core/models/config/log_level.dart';
import 'package:llamadart/src/core/models/inference/model_params.dart';

void main(List<String> args) {
  final [validModel, invalidModel, missingLora, invalidProjector] = args;
  const params = ModelParams(
    gpuLayers: 0,
    contextSize: 64,
    numberOfThreads: 2,
    numberOfThreadsBatch: 2,
  );
  final service = LlamaCppService();
  try {
    service.initializeBackend();
    service.setLogLevel(LlamaLogLevel.info);
    final modelError = _expectLoadFailure<Exception>(
      () => service.loadModel(invalidModel, params),
    );
    if (!modelError.toString().contains('Failed to load model')) {
      throw modelError;
    }
    final model = service.loadModel(validModel, params);
    final context = service.createContext(model, params);
    _expectLoadFailure<LlamaModelException>(
      () => service.handleLora(context, missingLora, 1, 'set'),
    );
    _expectLoadFailure<LlamaModelException>(
      () => service.createMultimodalContext(model, invalidProjector),
    );
  } finally {
    service.dispose();
  }
}

T _expectLoadFailure<T extends Exception>(void Function() load) {
  try {
    load();
  } on T catch (error) {
    return error;
  }
  throw StateError('Invalid load unexpectedly succeeded');
}
