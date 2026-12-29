---
title: Image upscaling (Preview)
description: Upscale RGB images with ESRGAN or PixelShuffle MoSR using the opt-in stable-diffusion.cpp runtime.
---

`ImageUpscalerEngine` upscales an existing RGB image with caller-supplied
weights. ESRGAN and PixelShuffle MoSR are in Preview on macOS arm64 CPU and
Metal and on Windows and Linux x64 CPU and Vulkan. ESRGAN requires all five
upscaler exports from stable-diffusion-native v0.5.0-2 or later. PixelShuffle
MoSR requires v0.5.0-5 or later, including when you override the bundled library.
The Linux and Windows MoSR qualification used v0.5.0-6.
The runtime probe cannot detect an older override that reports the same
source commit and upscaler exports.

[Bundle the opt-in stable_diffusion runtime](./image-generation#bundle-the-runtime).
Call `ImageUpscalerEngine.checkRuntime(device: ...)` to check support before
resolving weights. Model-family support is checked by `load()`. On macOS arm64, `ComputeDevice.auto` selects Metal when
available and CPU otherwise. On Windows x64 and Linux x64, `auto` selects CPU
even when a GPU is present. An explicit `ComputeDevice.gpu` selects Metal on
macOS arm64 or Vulkan on Windows x64 and Linux x64.
The default Linux x64 bundle requires the Vulkan loader even for CPU requests.
On Linux without the loader, set
`hooks.user_defines.llamadart.llamadart_stable_diffusion_backends` to `[cpu]`
in the app's pubspec to bundle the CPU runtime.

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
file. One example is Philip Hofmann's
[4× Nomos2 HQ MoSR checkpoint](https://huggingface.co/Phips/4xNomos2_hq_mosr/tree/f547232980f4a67ffb08bbf71d47f5d355c72a23)
(CC BY 4.0). Leave `ModelSource.format` unset. Loading checks the model header.
The first upscale reads the weight payload and can fail if the payload is
corrupt. Keep the weights file in place until disposal. If a replacement
changes the model family, the engine refuses the result with
`LlamaUnsupportedException`. Decode your input to interleaved RGB before constructing
`ImageUpscalePixels`. Its width and height can each be 1–4096 pixels.

`ImageUpscaleRequest.repeats` accepts 1–4 passes. The per-pass model scale
multiplies both axes. Output must fit within 16,384 pixels per axis and
67,108,864 pixels in total. If the native runtime runs out of memory and
reports it, the task fails with `LlamaImageOutOfMemoryException`, a subtype of
`LlamaInferenceException`. Try a smaller input image, fewer repeats, or a
smaller tile size. If the error persists, dispose the engine and reload the
model.

The engine estimates memory for the weights,
tile workspace and output, except on Windows, where no memory budget is
available. On Linux it covers system memory only, also with a Vulkan GPU. Leave `ImageUpscalerParams.tileSize` null to use
the host maximum of 128 pixels on macOS arm64, 96 on Linux x64 or 80 on
Windows x64.
Read `maxTileSize` from the capabilities before setting an explicit value
between 16 and the host maximum. An explicit value above the host maximum
throws `LlamaUnsupportedException` within the API's 16–128 range. Threads are
1–4096, or zero to use the runtime default.

The slower 96-pixel, one-thread run with the 6-block checkpoint and CPU
archive took 4.311 s on an Intel Xeon Platinum 8581C. A core more than
about 2.3 times slower could exceed 10 s. Use a smaller tile on slower
CPUs to reduce the work per tile.

Use `startUpscale` for a cancellable task with a single-subscription
`events` stream and a `done` future. Tiled passes emit tile counts from zero
through their total. An untiled pass emits no tile progress. Cancellation
is cooperative at tile or pass boundaries. A running tile cannot be
interrupted, so cancelling or disposing can take as long as one tile.
A 128-pixel tile took about 19 seconds on one CPU thread with a large
ESRGAN model on an M4 Max. Use a smaller tile to shorten the wait.
Each engine runs one task at a time. Await `dispose()` to cancel
the active task and release the worker before a native host calls C `exit()`;
see [Exiting with a model loaded](./model-lifecycle#exiting-with-a-model-loaded)
for Linux Vulkan. A Vulkan device loss makes GPU loads and upscales fail with
`LlamaGpuDeviceLostException`. Restart the app process for GPU work, or load
an upscaler with `ComputeDevice.cpu`. For Metal command-buffer failures,
dispose and reload the affected engine.

Browser and mobile runtimes, Linux arm64, macOS x64, NPUs and direct
convolution throw `LlamaUnsupportedException`. MoSR gps and dys weights
produce a `LlamaModelException` at load. The Linux and Windows Vulkan
qualification used NVIDIA L4. AMD and Intel GPUs are untested for MoSR.
