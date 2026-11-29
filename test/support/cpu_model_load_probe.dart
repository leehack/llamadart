import 'package:llamadart/src/backends/llama_cpp/llama_cpp_service.dart';
import 'package:llamadart/src/core/models/config/gpu_backend.dart';
import 'package:llamadart/src/core/models/config/log_level.dart';
import 'package:llamadart/src/core/models/inference/model_params.dart';

void main(List<String> args) {
  final service = LlamaCppService();
  try {
    service.initializeBackend();
    service.setLogLevel(LlamaLogLevel.info);
    service.loadModel(
      args.single,
      const ModelParams(
        preferredBackend: GpuBackend.cpu,
        numberOfThreads: 2,
        numberOfThreadsBatch: 2,
      ),
    );
  } finally {
    service.dispose();
  }
}
