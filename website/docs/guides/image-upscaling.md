---
title: Image upscaling (Preview)
description: Upscale RGB images with ESRGAN on macOS arm64 using the opt-in stable-diffusion.cpp runtime.
---

`ImageUpscalerEngine` upscales an existing RGB image with caller-supplied
ESRGAN weights. It is a Preview on macOS arm64 for CPU and Metal and requires
all five upscaler exports from `stable-diffusion-native` v0.5.0-2 or later.

[Bundle the opt-in stable_diffusion runtime](./image-generation#bundle-the-runtime).
Call `ImageUpscalerEngine.checkRuntime(device: ...)` to check support before
resolving weights. `ComputeDevice.auto` selects Metal when available and CPU
otherwise. An explicit `ComputeDevice.gpu` requires Metal.

```dart
import 'dart:typed_data';

import 'package:llamadart/llamadart.dart';

Future<Uint8List> upscale(
  String weightsPath,
  Uint8List rgb,
  int width,
  int height,
) async {
  final engine = await ImageUpscalerEngine.load(
    ImageUpscalerModel(ModelSource.path(weightsPath)),
    params: const ImageUpscalerParams(device: ComputeDevice.cpu),
  );
  try {
    final result = await engine.upscale(ImageUpscaleRequest(
      image: ImageUpscalePixels.rgb(width: width, height: height, pixels: rgb),
    ));
    return result.image.toPng();
  } finally {
    await engine.dispose();
  }
}
```

`ImageUpscalerModel` takes a local file, an HTTP(S) URL, or a Hugging Face
file. Leave `ModelSource.format` unset. Loading checks the model header.
The first upscale reads the weight payload and can fail if the payload is
corrupt. Decode your input to interleaved RGB before constructing
`ImageUpscalePixels`. Its width and height can each be 1–4096 pixels.

`ImageUpscaleRequest.repeats` accepts 1–4 passes. The per-pass model scale
multiplies both axes. Output must fit within 16,384 pixels per axis and
67,108,864 pixels in total. The engine estimates memory for the weights,
tile workspace and output. `ImageUpscalerParams.tileSize` accepts 16–128
pixels and defaults to 128. Threads are 1–4096, or zero to use the runtime default.

Use `startUpscale` for a cancellable task with a single-subscription
`events` stream and a `done` future. Tiled passes emit tile counts from zero
through their total. An untiled pass emits no tile progress. Cancellation
is cooperative at tile or pass boundaries. A running tile cannot be
interrupted, so cancelling or disposing can take as long as one tile.
A 128-pixel tile took about 19 seconds on one CPU thread with a large
ESRGAN model on an M4 Max. Use a smaller tile to shorten the wait.
Each engine runs one task at a time. Await `dispose()` to cancel
the active task and release the worker. A Metal failure can also invalidate overlapping image work on
the same runtime. Dispose and reload any session that reports such a
failure.

MoSR, browser and mobile runtimes, Windows, Linux, macOS x64, NPUs and direct
convolution throw `LlamaUnsupportedException`. The same error is thrown for
a successful native run whose refreshed model reports an unqualified or
unknown family.
