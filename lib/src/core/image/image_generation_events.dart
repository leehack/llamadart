import 'dart:typed_data';

import '../exceptions.dart';
import 'generated_image.dart';
import 'png_encoder.dart';

/// Stage of an image generation.
enum ImageGenerationPhase {
  /// The driver is reporting weight loading. The v0.5.0 native runtime
  /// emits only sampling reports.
  loading,

  /// The text encoder is encoding the prompt.
  encodingPrompt,

  /// The diffusion model is denoising the latent image.
  sampling,

  /// The VAE is decoding latents into pixels.
  decoding,
}

/// Base class for image-generation events.
sealed class ImageGenerationEvent {
  /// Creates an image-generation event.
  const ImageGenerationEvent();
}

/// Progress emitted before the final images are available.
class ImageGenerationProgressEvent extends ImageGenerationEvent {
  /// Current phase.
  final ImageGenerationPhase phase;

  /// Completed units of the current phase. During
  /// [ImageGenerationPhase.sampling] these are sampling steps, and `0` means
  /// sampling of [imageIndex] has started. The engine emits
  /// [ImageGenerationPhase.decoding] at `0` of [imageCount] after sampling.
  /// The v0.5.0 native runtime emits no weight-loading or tile counts.
  final int step;

  /// Total units of the current phase.
  final int steps;

  /// Zero-based index of the image being generated.
  final int imageIndex;

  /// Number of images requested.
  final int imageCount;

  /// Zero-based sampling pass: `1` while a hires fix refines the images,
  /// `0` otherwise. Decoding follows the last pass.
  final int pass;

  /// Number of sampling passes: `2` with a hires fix, otherwise `1`.
  final int passCount;

  /// Creates a progress event.
  const ImageGenerationProgressEvent({
    required this.phase,
    required this.step,
    required this.steps,
    required this.imageIndex,
    required this.imageCount,
    this.pass = 0,
    this.passCount = 1,
  });
}

/// Final event carrying the generated images.
class ImageGenerationFinalEvent extends ImageGenerationEvent {
  /// The generation result.
  final ImageGenerationResult result;

  /// Creates a final event.
  const ImageGenerationFinalEvent(this.result);
}

/// Terminal state of an image-generation task.
enum ImageGenerationCompletionState {
  /// Generation produced images.
  completed,

  /// Generation was cancelled.
  cancelled,

  /// Generation failed.
  failed,
}

/// Terminal details of an image-generation task.
class ImageGenerationCompletion {
  /// Terminal state.
  final ImageGenerationCompletionState state;

  /// Result when [state] is [ImageGenerationCompletionState.completed].
  final ImageGenerationResult? result;

  /// Failure when [state] is [ImageGenerationCompletionState.failed].
  final LlamaException? error;

  const ImageGenerationCompletion._({
    required this.state,
    this.result,
    this.error,
  });

  /// Creates a successful completion.
  factory ImageGenerationCompletion.completed(ImageGenerationResult result) =>
      ImageGenerationCompletion._(
        state: ImageGenerationCompletionState.completed,
        result: result,
      );

  /// Creates a cancelled completion.
  const factory ImageGenerationCompletion.cancelled() =
      _CancelledImageGenerationCompletion;

  /// Creates a failed completion.
  factory ImageGenerationCompletion.failed(LlamaException error) =>
      ImageGenerationCompletion._(
        state: ImageGenerationCompletionState.failed,
        error: error,
      );
}

class _CancelledImageGenerationCompletion extends ImageGenerationCompletion {
  const _CancelledImageGenerationCompletion()
    : super._(state: ImageGenerationCompletionState.cancelled);
}

/// A provisional, low-resolution RGB projection during image sampling.
final class ImageGenerationPreview {
  /// Completed step of this sampling pass, starting at 1.
  final int step;

  /// Total steps of this sampling pass.
  final int steps;

  /// Zero-based index of the image in the result batch.
  final int imageIndex;

  /// Number of images requested for the batch.
  final int imageCount;

  /// Zero-based pass within the image. The projection recipe uses one pass.
  final int pass;

  /// Number of sampling passes per image.
  final int passCount;

  /// Monotonically increasing, one-based frame number for this task.
  final int sequence;

  /// Cumulative number of frames superseded, rejected, or skipped by native polling.
  final int droppedCount;

  /// Width of the preview in pixels.
  final int width;

  /// Height of the preview in pixels.
  final int height;

  /// Interleaved channels per pixel. Projection previews are RGB.
  final int channels = 3;

  /// Owned, row-major RGB bytes, independent of later previews.
  final Uint8List pixels;

  /// Creates an RGB preview from a pixel buffer owned by the caller.
  const ImageGenerationPreview({
    required this.step,
    required this.steps,
    required this.imageIndex,
    required this.imageCount,
    required this.pass,
    required this.passCount,
    required this.sequence,
    required this.droppedCount,
    required this.width,
    required this.height,
    required this.pixels,
  });

  /// Encodes this projection as PNG bytes.
  Uint8List toPng() => encodePng(
    width: width,
    height: height,
    channels: channels,
    pixels: pixels,
  );
}
