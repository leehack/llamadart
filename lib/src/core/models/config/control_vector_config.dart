import 'dart:typed_data';

import '../../exceptions.dart';
import '../model_source.dart';

/// A control vector to apply with `LlamaEngine.setControlVectors`.
class ControlVectorConfig {
  /// Applies the control vector at [source], scaled by [strength].
  const ControlVectorConfig(this.source, {this.strength = 1.0});

  /// The GGUF control-vector file.
  final ModelSource source;

  /// The factor its directions are scaled by; negative reverses them.
  /// Must remain finite when converted to float32.
  final double strength;
}

/// Throws [LlamaArgumentException] for strengths or layer bounds the native
/// control-vector call cannot take.
void checkControlVectorArguments(
  Iterable<double> strengths, {
  int? layerStart,
  int? layerEnd,
}) {
  if (strengths.isEmpty && (layerStart != null || layerEnd != null)) {
    throw LlamaArgumentException(
      'layerStart and layerEnd cannot be set when clearing control vectors.',
      name: layerStart != null ? 'layerStart' : 'layerEnd',
      invalidValue: layerStart ?? layerEnd,
    );
  }
  final float32 = Float32List(1);
  for (final strength in strengths) {
    float32[0] = strength;
    if (!float32[0].isFinite) {
      throw LlamaArgumentException(
        'Control vector strength must be finite when converted to float32.',
        name: 'vectors',
        invalidValue: strength,
      );
    }
  }
  // The native bounds are int32, where larger values would wrap.
  for (final (name, bound) in [
    ('layerStart', layerStart),
    ('layerEnd', layerEnd),
  ]) {
    if (bound != null && (bound < 1 || bound > 0x7fffffff)) {
      throw LlamaArgumentException(
        '$name must be between 1 and 2147483647.',
        name: name,
        invalidValue: bound,
      );
    }
  }
  if (layerStart != null && layerEnd != null && layerStart > layerEnd) {
    throw LlamaArgumentException(
      'layerStart ($layerStart) must be less than or equal to layerEnd '
      '($layerEnd).',
      name: 'layerStart',
      invalidValue: layerStart,
    );
  }
}
