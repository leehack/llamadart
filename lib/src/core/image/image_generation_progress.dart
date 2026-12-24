import 'dart:math';
import 'dart:typed_data';

import 'image_generation_events.dart';

/// Labels stable-diffusion.cpp progress callbacks with a phase.
///
/// The runtime reports every kind of progress through one
/// `(step, steps)` callback with no phase. The v0.5.0 native runtime
/// reports sampling steps; drivers can also report loading and tiles. The
/// labels are derived from the call sequence:
///
/// - Generation starts in [ImageGenerationPhase.encodingPrompt]; the runtime
///   reports nothing while it encodes the prompt.
/// - A callback whose total equals the expected sampling step count is a
///   sampling step. An edit uses the total retained by its strength and waits
///   for the `0/steps` callback before recognizing sampling. Each image's
///   pass reports `0/steps` when its first step
///   starts and `k/steps` after step `k`.
/// - When the last image's pass reports `steps/steps`, a
///   [ImageGenerationPhase.decoding] event follows with `0/imageCount`; the
///   event marks the start of decoding.
/// - Any other callback is [ImageGenerationPhase.decoding] once every image
///   is sampled (tiled VAE decode) and [ImageGenerationPhase.loading] before
///   that (lazy tensor loading, which reports tensor counts).
///
/// With a hires fix ([passCount] 2), the last first-pass step is followed by
/// the refinement pass instead of decoding: every image reports its second
/// pass with the step total of that pass's first callback, which the runtime
/// derives from the hires steps and strength, and decoding follows the last
/// image's second pass.
///
/// A driver loading report whose total equals the step count is labelled
/// as sampling.
final class ImageGenerationProgressTracker {
  /// Resolved sampling steps per image.
  final int steps;

  /// Number of images requested.
  final int imageCount;

  /// Sampling passes per image: 2 with a hires fix, otherwise 1.
  final int passCount;

  final bool _isEdit;
  late final int _expectedSteps;
  late final int? _betaDeduplicatedSteps;
  int? _firstPassSteps;
  int _completedImages = 0;
  int _pass = 0;
  int? _refineSteps;

  /// Creates a tracker for one generation.
  ImageGenerationProgressTracker({
    required this.steps,
    required this.imageCount,
    this.passCount = 1,
    double? editingStrength,
    bool allowBetaDeduplication = false,
  }) : _isEdit = editingStrength != null {
    // The native options store strength as float32. DGL promotes it to
    // double for the schedule slice, after the scheduler builds its sigmas.
    final strength = editingStrength == null
        ? 1.0
        : Float32List.fromList([editingStrength]).first;
    _expectedSteps = _retainedSteps(steps, strength);
    // Beta can round two timesteps to the same value at 139–150 steps.
    _betaDeduplicatedSteps = allowBetaDeduplication && steps >= 139
        ? _retainedSteps(steps - 1, strength)
        : null;
  }

  static int _retainedSteps(int steps, double strength) =>
      min((steps * strength).floor() + 1, steps);

  /// The event emitted when generation starts.
  ImageGenerationProgressEvent start() =>
      _event(ImageGenerationPhase.encodingPrompt, 0, steps);

  /// The events one native `(step, total)` callback maps to.
  List<ImageGenerationProgressEvent> onNativeProgress(int step, int total) {
    final allSampled = _pass == passCount - 1 && _completedImages >= imageCount;
    if (_pass == 0 &&
        _firstPassSteps == null &&
        step == 0 &&
        (total == _expectedSteps || total == _betaDeduplicatedSteps)) {
      _firstPassSteps = total;
    }
    final steps = _pass == 0
        ? _firstPassSteps ?? _expectedSteps
        : _refineSteps ??= total;
    if (total != steps ||
        step < 0 ||
        step > steps ||
        allSampled ||
        (_isEdit && _pass == 0 && _firstPassSteps == null)) {
      return [
        _event(
          allSampled
              ? ImageGenerationPhase.decoding
              : ImageGenerationPhase.loading,
          step,
          total,
        ),
      ];
    }
    final events = [_event(ImageGenerationPhase.sampling, step, steps)];
    if (step == steps) {
      _completedImages++;
      if (_completedImages == imageCount) {
        if (_pass < passCount - 1) {
          _pass++;
          _completedImages = 0;
        } else {
          events.add(_event(ImageGenerationPhase.decoding, 0, imageCount));
        }
      }
    }
    return events;
  }

  ImageGenerationProgressEvent _event(
    ImageGenerationPhase phase,
    int step,
    int total,
  ) => ImageGenerationProgressEvent(
    phase: phase,
    step: step,
    steps: total,
    imageIndex: _completedImages < imageCount
        ? _completedImages
        : imageCount - 1,
    imageCount: imageCount,
    pass: _pass,
    passCount: passCount,
  );
}
