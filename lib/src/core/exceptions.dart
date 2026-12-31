import 'engine/llama_cpp_openvino_report.dart';
import 'models/config/gpu_device_info.dart';
import 'models/inference/generation_params.dart';
import 'models/model_format.dart';

/// Base class for all Llama-related exceptions.
abstract class LlamaException implements Exception {
  /// A human-readable error message.
  final String message;

  /// Optional detail about the error.
  final dynamic details;

  /// Creates a new [LlamaException].
  LlamaException(this.message, [this.details]);

  @override
  String toString() =>
      'LlamaException: $message${details != null ? ' ($details)' : ''}';
}

/// Exception thrown when a model fails to load.
class LlamaModelException extends LlamaException {
  /// Creates a new [LlamaModelException].
  LlamaModelException(super.message, [super.details]);
}

/// An image model load refused because its memory estimate exceeds the budget.
class LlamaImageMemoryException extends LlamaModelException {
  /// Estimated bytes needed for the load, accounting for weight placement.
  final int requiredBytes;

  /// Memory budget in bytes used for the refusal.
  final int availableBytes;

  /// Weight bytes counted by the memory check.
  final int weightBytes;

  /// Human-readable label for the budget source. Its wording may change.
  final String source;

  /// Creates a new [LlamaImageMemoryException].
  LlamaImageMemoryException(
    super.message, {
    required this.requiredBytes,
    required this.availableBytes,
    required this.weightBytes,
    required this.source,
  });
}

/// Exception thrown before a model loads when `ModelParams.gpuMemoryFit` finds
/// no layer that fits free GPU memory under `ComputeDevice.gpu`, or the fit
/// itself fails.
class LlamaGpuMemoryFitException extends LlamaModelException {
  /// What the fit measured, or `null` when it failed before measuring.
  final GpuMemoryFitReport? report;

  /// Creates a new [LlamaGpuMemoryFitException].
  LlamaGpuMemoryFitException(String message, {this.report, Object? details})
    : super(message, details);
}

/// Exception thrown when a model file's content is in one format but its file
/// extension or an explicit `format:` names another.
///
/// The model is not handed to either runtime.
class LlamaModelFormatException extends LlamaModelException {
  /// The format read from the file header.
  final ModelFormat detected;

  /// The format named by the file extension or the explicit `format:`.
  final ModelFormat declared;

  /// Creates a new [LlamaModelFormatException].
  LlamaModelFormatException({required this.detected, required this.declared})
    : super(
        'The model file is ${detected.name} but was declared '
        '${declared.name}. Fix the file name or pass '
        'format: ModelFormat.${detected.name}.',
      );
}

/// Exception thrown when an argument or a combination of parameters is
/// invalid, such as by `ModelParams.validate`.
class LlamaArgumentException extends LlamaException {
  /// The name of the rejected argument, or `null` when a combination of
  /// arguments is at fault.
  final String? name;

  /// The rejected value of [name].
  final Object? invalidValue;

  /// Creates a new [LlamaArgumentException].
  LlamaArgumentException(super.message, {this.name, this.invalidValue});
}

/// Exception thrown when a context operation fails.
class LlamaContextException extends LlamaException {
  /// Creates a new [LlamaContextException].
  LlamaContextException(super.message, [super.details]);
}

/// A native runtime lost a GPU device, such as after a driver reset.
///
/// Restart the app process to use the GPU again, or load an explicit CPU engine
/// with `ComputeDevice.cpu`. For llama.cpp, safe disposal after a Vulkan
/// device loss requires llamadart-native v1.2.0-7 or later.
class LlamaGpuDeviceLostException extends LlamaException {
  /// Creates an error reporting a process-wide GPU device loss.
  LlamaGpuDeviceLostException(super.message, [super.details]);
}

/// Exception thrown during inference or tokenization.
class LlamaInferenceException extends LlamaException {
  /// Creates a new [LlamaInferenceException].
  LlamaInferenceException(super.message, [super.details]);
}

/// An embedding input exceeds the loaded context or single-pass budget.
///
/// Nothing is truncated. Split the input or load a larger context and batch.
/// Native llama.cpp reports exact counts, including special tokens (or expanded
/// multimodal rows). Other runtimes may not expose this structured failure.
class LlamaEmbeddingInputTooLongException extends LlamaInferenceException {
  /// Creates an overflow with the effective [maxInputTokens] and, when known,
  /// the [actualTokens] required by the complete input.
  LlamaEmbeddingInputTooLongException(
    super.message, {
    required this.maxInputTokens,
    this.actualTokens,
  });

  /// Effective input capacity, including context and one-pass constraints.
  final int maxInputTokens;

  /// Complete input size in tokens or expanded rows, when the runtime knows it.
  final int? actualTokens;
}

/// The native runtime reported an allocation failure while generating or
/// upscaling an image.
///
/// The engine keeps the model loaded. Try a smaller image. If you set
/// `ImageModelPlacement.maxGpuMemoryGiB`, dispose the engine and reload with
/// a higher limit or omit it. Reload the model if failures persist.
///
/// This error carries no byte estimates, which [LlamaImageMemoryException]
/// provides for memory checks. Metal and Vulkan allocation failures often
/// surface as generic inference errors.
class LlamaImageOutOfMemoryException extends LlamaInferenceException {
  /// Creates an error with advice for recovering from the failed request.
  LlamaImageOutOfMemoryException(super.message);
}

/// An image generation that failed because a LoRA adapter it named applied
/// no tensor to the model: stable-diffusion.cpp could not read the adapter,
/// found no LoRA tensors in it, or matched none of them to a weight of the
/// model. stable-diffusion.cpp itself would warn and generate without it.
/// An adapter that matches some weights is applied, not refused.
///
/// No image is returned and the engine stays usable.
class LlamaImageLoraException extends LlamaInferenceException {
  /// The `ImageLoraAdapter.id` of the adapter that changed nothing, or `null`
  /// when the runtime did not say which.
  final String? loraId;

  /// Creates a new [LlamaImageLoraException].
  LlamaImageLoraException(super.message, {this.loraId});
}

/// Exception thrown when a backend cannot initialize its runtime.
class LlamaBackendInitializationException extends LlamaException {
  /// Creates a new [LlamaBackendInitializationException].
  LlamaBackendInitializationException(super.message, [super.details]);
}

/// Exception thrown when speech recognition fails.
class LlamaSpeechException extends LlamaException {
  /// Creates a new [LlamaSpeechException].
  LlamaSpeechException(super.message, [super.details]);
}

/// Token limit that stopped speech recognition before the transcript ended.
enum LlamaSpeechTranscriptLimit {
  /// The transcript reached the request's `maxOutputTokens`.
  maxOutputTokens,

  /// The audio prompt and the transcript filled the model context.
  contextSize,

  /// The runtime reported truncation without identifying the limiting budget.
  runtime,
}

/// Exception thrown when speech recognition stops at a token limit before the
/// transcript ends.
class LlamaSpeechTranscriptTruncatedException extends LlamaSpeechException {
  /// The limit that stopped recognition.
  final LlamaSpeechTranscriptLimit limit;

  /// The normalized transcript produced before [limit] stopped recognition.
  final String partialTranscript;

  /// Creates a new [LlamaSpeechTranscriptTruncatedException].
  LlamaSpeechTranscriptTruncatedException(
    super.message, {
    required this.limit,
    required this.partialTranscript,
  });
}

/// Exception thrown when text-to-speech synthesis fails.
class LlamaTextToSpeechException extends LlamaSpeechException {
  /// Creates a new [LlamaTextToSpeechException].
  LlamaTextToSpeechException(super.message, [super.details]);
}

/// Exception thrown when speech audio does not satisfy an input contract.
class LlamaAudioFormatException extends LlamaSpeechException {
  /// Creates a new [LlamaAudioFormatException].
  LlamaAudioFormatException(super.message, [super.details]);
}

/// Exception thrown when an operation is not supported on the current platform.
class LlamaUnsupportedException extends LlamaException {
  /// Creates a new [LlamaUnsupportedException].
  LlamaUnsupportedException(super.message);
}

/// An explicit llama.cpp OpenVINO NPU request the runtime cannot admit.
class LlamaOpenVinoUnsupportedException extends LlamaUnsupportedException {
  /// Creates a typed refusal from the runtime diagnostics.
  LlamaOpenVinoUnsupportedException(
    super.message, {
    required this.status,
    this.detail,
    this.openvinoVersion,
    this.npuDriverVersion,
  });

  /// Why the OpenVINO request was refused.
  final LlamaCppOpenVinoStatus status;

  /// The runtime's safe diagnostic value, if available.
  final String? detail;

  /// The OpenVINO runtime version, if available.
  final String? openvinoVersion;

  /// The Intel NPU driver version, if available.
  final int? npuDriverVersion;
}

/// Native llama.cpp could not initialize a speculative-decoding session for
/// the current model and context.
///
/// The [strategies] identify the attempted speculative strategies. Unsupported
/// option combinations and a native library missing the speculative API are
/// reported as [LlamaUnsupportedException] during validation, before session
/// initialization.
class LlamaSpeculativeDecodingUnsupportedException
    extends LlamaUnsupportedException {
  /// Creates an error for a session that could not initialize.
  LlamaSpeculativeDecodingUnsupportedException(
    super.message, {
    required List<SpeculativeDecodingStrategy> strategies,
  }) : strategies = List.unmodifiable(strategies);

  /// The resolved strategies the backend attempted to initialize.
  final List<SpeculativeDecodingStrategy> strategies;
}

/// Exception thrown when the engine is in an invalid state.
class LlamaStateException extends LlamaException {
  /// Creates a new [LlamaStateException].
  LlamaStateException(super.message, [super.details]);
}

/// The Web runtime lost the current model and could not recover it.
///
/// Reload the model before retrying the operation. Reload any projector,
/// draft model, or LoRA adapters the operation needs.
final class LlamaModelUnloadedException extends LlamaStateException {
  /// Creates an error requiring a fresh model load.
  LlamaModelUnloadedException()
    : super('The Web model was unloaded. Reload the model.');
}

/// Exception thrown by `ModelDownloadManager.remove` and `clear` when they
/// leave cache entries in place because another caller is using them.
///
/// An entry is in use while a caller holds its cache entry lock or a fresh
/// verification lease. On Windows, an open or mapped model also counts.
/// Every other matching entry was removed. Retry when the active use ends.
class ModelCacheEntryInUseException extends LlamaStateException {
  /// Creates a new [ModelCacheEntryInUseException].
  ModelCacheEntryInUseException(
    super.message, {
    required List<String> entryDirectories,
  }) : entryDirectories = List<String>.unmodifiable(entryDirectories);

  /// Paths of the cache entry directories left in place.
  final List<String> entryDirectories;
}

/// Exception thrown when an image-generation request or image buffer is
/// invalid.
class LlamaImageGenerationException extends LlamaException {
  /// Creates a new [LlamaImageGenerationException].
  LlamaImageGenerationException(super.message, [super.details]);
}

/// Exception thrown when a decision-model request is invalid or cannot be answered.
class LlamaDecisionException extends LlamaException {
  /// Creates a new [LlamaDecisionException].
  LlamaDecisionException(super.message, [super.details]);
}
