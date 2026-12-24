import '../exceptions.dart';
import 'generated_image.dart';

/// An upscaler task notification.
sealed class ImageUpscaleEvent {
  const ImageUpscaleEvent();
}

/// Progress through the tiles in the current pass.
final class ImageUpscaleProgressEvent extends ImageUpscaleEvent {
  /// Completed tiles in this pass.
  final int completedTiles;

  /// Total tiles in this pass.
  final int totalTiles;

  /// Creates a tile progress event.
  const ImageUpscaleProgressEvent(this.completedTiles, this.totalTiles);
}

/// The result of a successful upscale.
final class ImageUpscaleFinalEvent extends ImageUpscaleEvent {
  /// The image and metadata.
  final ImageUpscaleResult result;

  /// Creates a final event.
  const ImageUpscaleFinalEvent(this.result);
}

/// Outcome of an upscaler task.
enum ImageUpscaleCompletionState {
  /// A result is available.
  completed,

  /// Cancellation was requested and the task has stopped.
  cancelled,

  /// Execution failed with a typed exception.
  failed,
}

/// Terminal outcome, available independently of the event stream.
final class ImageUpscaleCompletion {
  /// How the task ended.
  final ImageUpscaleCompletionState state;

  /// The result on success.
  final ImageUpscaleResult? result;

  /// The exception on failure.
  final LlamaException? error;

  const ImageUpscaleCompletion._(this.state, {this.result, this.error});

  /// Completes with an image.
  const ImageUpscaleCompletion.completed(ImageUpscaleResult result)
    : this._(ImageUpscaleCompletionState.completed, result: result);

  /// Completes after cancellation.
  const ImageUpscaleCompletion.cancelled()
    : this._(ImageUpscaleCompletionState.cancelled);

  /// Completes with a typed error.
  const ImageUpscaleCompletion.failed(LlamaException error)
    : this._(ImageUpscaleCompletionState.failed, error: error);
}

/// Owned RGB output and the model scale reported for this run.
final class ImageUpscaleResult {
  /// Output pixels, which can be encoded with [GeneratedImage.toPng].
  final GeneratedImage image;

  /// The native per-pass scale, before applying repeats.
  final int scale;

  /// Time spent executing the request, excluding initial model creation.
  final Duration elapsed;

  /// Creates a successful upscale result.
  const ImageUpscaleResult({
    required this.image,
    required this.scale,
    required this.elapsed,
  });
}
