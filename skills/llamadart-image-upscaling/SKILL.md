---
name: llamadart-image-upscaling
description: Upscale RGB images with llamadart's Preview ESRGAN or PixelShuffle MoSR engine. Use for ImageUpscalerEngine setup, limits, tile progress, cancellation, and typed runtime refusals.
---

# Image upscaling

Bundle the opt-in `stable_diffusion` runtime in the app's pubspec. ESRGAN
requires stable-diffusion-native v0.5.0-2 or later on macOS arm64 CPU or
Metal, or Windows x64 or Linux x64 CPU or Vulkan. Call `ImageUpscalerEngine.checkRuntime` before
resolving model files. `ComputeDevice.auto` uses CPU on Windows
and Linux x64. Pass `ComputeDevice.gpu` for Vulkan.
PixelShuffle MoSR requires macOS arm64 CPU or Metal and stable-diffusion-native
v0.5.0-5 or later, including for runtime overrides.
The runtime probe cannot detect an older override that reports the same
source commit and upscaler exports.
Use a caller-supplied single weight file with `ModelSource.format` unset.
Keep the file in place until disposal.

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
axis and 67,108,864 pixels. Repeats are limited to 1–4. Null `tileSize` selects
the host maximum of 128 pixels on macOS arm64, 96 on Linux x64 or 80 on
Windows x64.
Read `maxTileSize` from the capabilities before choosing an explicit tile
of at least 16 pixels. The engine rejects an explicit tile above the limit.
Model payloads are read on first use, so handle a typed inference failure
even after a successful load. MoSR gps and dys fail at load with
`LlamaModelException`. Web, mobile, Linux arm64, macOS x64, NPUs and
direct convolution are refused with `LlamaUnsupportedException`.

Use `startUpscale` for tile progress and cancellation. Each tiled pass
reports its own tile counts. Untiled passes do not emit tile progress, and
cancellation is cooperative. A running tile cannot be interrupted. Use
smaller tiles for large models on a few CPU threads when cancel or dispose
latency matters. Await `dispose()` before a native host calls C `exit()`.
Run only one task per engine. Dispose and reload
after a GPU backend failure.
