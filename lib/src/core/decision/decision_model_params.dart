import '../exceptions.dart';
import '../models/config/compute_device.dart';
import '../models/inference/model_params.dart';

/// Runtime settings of a decision model: `params:` of `DecisionEngine.load`.
class DecisionModelParams {
  /// Device to run the encoder and head on, as `ModelParams.device`.
  ///
  /// [ComputeDevice.auto] offloads every layer to the best GPU the backend
  /// loads, otherwise uses the CPU; on Android and on an iOS simulator it
  /// uses the CPU. [ComputeDevice.gpu] runs on the best GPU backend that
  /// loads: Vulkan on Android, WebGPU on the Web, and on other native
  /// platforms the GPU backend the runtime provides, such as Metal on macOS
  /// and iOS devices. With none available, and always on an iOS simulator
  /// (whose GPU cannot run llama.cpp's Metal kernels),
  /// `DecisionEngine.load` throws `LlamaUnsupportedException` from the
  /// encoder load. [ComputeDevice.npu]
  /// is not supported and throws `LlamaUnsupportedException`.
  final ComputeDevice device;

  /// CPU threads of the encoder and the head. `0` uses the runtime default.
  final int threads;

  /// Maximum prompt tokens per question for a single-GGUF model, or per
  /// request for Clef-Flash.
  ///
  /// Null uses 2048. This sets the context, batch and micro-batch sizes.
  final int? maxInputTokens;

  /// Creates runtime settings.
  const DecisionModelParams({
    this.device = ComputeDevice.auto,
    this.threads = 0,
    this.maxInputTokens,
  });

  /// The encoder parameters `DecisionEngine.load` uses: a 512-token context,
  /// since decisions run in the head's own encoder context, with [device]
  /// and [threads] applied.
  ///
  /// Load the encoder with them before `DecisionEngine.attach`.
  ModelParams get encoderModelParams => ModelParams(
    contextSize: 512,
    device: device,
    numberOfThreads: threads,
    numberOfThreadsBatch: threads,
  );
}

/// The context parameters used to evaluate a single-GGUF decision model.
ModelParams ggufDecisionModelParams(DecisionModelParams params) {
  final budget = params.maxInputTokens ?? 2048;
  if (budget <= 0) {
    throw LlamaArgumentException(
      'DecisionModelParams.maxInputTokens must be greater than 0.',
      name: 'maxInputTokens',
      invalidValue: budget,
    );
  }
  return ModelParams(
    contextSize: budget,
    batchSize: budget,
    microBatchSize: budget,
    device: params.device,
    numberOfThreads: params.threads,
    numberOfThreadsBatch: params.threads,
  );
}
