@TestOn('vm')
library;

import 'package:llamadart/llamadart.dart';
import 'package:llamadart/src/backends/stable_diffusion/stable_diffusion_upscaler_params.dart';
import 'package:test/test.dart';

import '../../../support/fake_stable_diffusion_runtime.dart';

void main() {
  test(
    'uses upscaler-specific option keys and preserves the thread default',
    () {
      final defaults = RecordingStableDiffusionOptions();
      applyStableDiffusionUpscalerParams(
        defaults,
        'weights',
        'cpu',
        const ImageUpscalerParams(tileSize: 96),
      );
      expect(defaults.values, {
        'model_path': 'weights',
        'backend': 'cpu',
        'tile_size': 96,
        'conv_direct': false,
      });
      final explicit = RecordingStableDiffusionOptions();
      applyStableDiffusionUpscalerParams(
        explicit,
        'weights',
        'MTL0',
        const ImageUpscalerParams(threads: 2, tileSize: 64),
      );
      expect(explicit.values, {
        'model_path': 'weights',
        'backend': 'MTL0',
        'tile_size': 64,
        'conv_direct': false,
        'n_threads': 2,
      });
    },
  );
}
