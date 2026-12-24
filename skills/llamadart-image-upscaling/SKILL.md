---
name: llamadart-image-upscaling
description: Upscale RGB images with llamadart's Preview ESRGAN engine on macOS arm64. Use for ImageUpscalerEngine setup, limits, tile progress, cancellation, and typed runtime refusals.
---

# Image upscaling

Bundle the opt-in `stable_diffusion` runtime in the app's pubspec. ESRGAN
requires stable-diffusion-native v0.5.0-2 or later on macOS arm64 CPU or
Metal. Call `ImageUpscalerEngine.checkRuntime` before resolving model files.
Use a caller-supplied single weight file with `ModelSource.format` unset.

```dart
import 'dart:typed_data';

import 'package:llamadart/llamadart.dart';

Future<Uint8List> upscalePng(String weights, ImageUpscalePixels rgb) async {
  final engine = await ImageUpscalerEngine.load(
    ImageUpscalerModel(ModelSource.path(weights)),
  );
  try {
    final result = await engine.upscale(ImageUpscaleRequest(image: rgb));
    return result.image.toPng();
  } finally {
    await engine.dispose();
  }
}
```

Construct `ImageUpscalePixels.rgb` from decoded, row-major, interleaved RGB
bytes. Each input axis may be 1–4096 pixels. Output is limited to 16,384 per
axis and 67,108,864 pixels. Repeats are limited to 1–4 and tiles to 16–128.
Model payloads are read on first use, so handle a typed inference failure
even after a successful load. Web, mobile, Windows, Linux, non-ESRGAN models,
NPUs and direct convolution are refused.

Use `startUpscale` for tile progress and cancellation. Each tiled pass
reports its own tile counts. Untiled passes do not emit tile progress, and
cancellation is cooperative. A running tile cannot be interrupted. Use
smaller tiles for large models on a few CPU threads when cancel or dispose
latency matters. Run only one task per engine. Dispose and reload
after a Metal backend failure.
